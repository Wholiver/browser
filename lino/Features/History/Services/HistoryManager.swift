import Foundation
import os.log
import SwiftData

private let logger = Logger(subsystem: "com.vellumbrowser.lino", category: "HistoryManager")

@MainActor
class HistoryManager: ObservableObject {
    let modelContainer: ModelContainer
    let modelContext: ModelContext
    private var lastRecordedEntry: (containerId: UUID, urlString: String, title: String, time: Date)?
    private var deferredSaveWorkItem: DispatchWorkItem?

    init(modelContainer: ModelContainer, modelContext: ModelContext) {
        self.modelContainer = modelContainer
        self.modelContext = modelContext
    }

    func record(
        title: String,
        url: URL,
        faviconURL: URL? = nil,
        faviconLocalFile: URL? = nil,
        container: TabContainer
    ) {
        let urlString = url.absoluteString
        let containerId = container.id
        let now = Date()

        if let last = lastRecordedEntry,
           last.containerId == containerId,
           last.urlString == urlString,
           last.title == title,
           now.timeIntervalSince(last.time) < 5.0
        {
            return
        }
        lastRecordedEntry = (containerId: containerId, urlString: urlString, title: title, time: now)

        // Keep history entries scoped to a space so visits from different spaces
        // do not overwrite each other or become unreachable from space filters.
        var descriptor = FetchDescriptor<History>(
            predicate: #Predicate { history in
                history.urlString == urlString && history.container?.id == containerId
            },
            sortBy: [.init(\.lastAccessedAt, order: .reverse)]
        )
        descriptor.fetchLimit = 1

        if let existing = try? modelContext.fetch(descriptor).first {
            existing.visitCount += 1
            existing.lastAccessedAt = now // update last visited time
            if !title.isEmpty, existing.title != title {
                existing.title = title
            }
        } else {
            let defaultFaviconURL = FaviconService.shared.faviconURL(for: url.host ?? "")
            let resolvedFaviconURL = faviconURL ?? defaultFaviconURL ?? url
            modelContext.insert(History(
                url: url,
                title: title,
                faviconURL: resolvedFaviconURL,
                faviconLocalFile: faviconLocalFile,
                createdAt: now,
                lastAccessedAt: now,
                visitCount: 1,
                container: container
            ))
        }

        scheduleDeferredSave()
    }

    private func scheduleDeferredSave() {
        deferredSaveWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            try? self?.modelContext.save()
        }
        deferredSaveWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: workItem)
    }

    func search(_ text: String, activeContainerId: UUID, limit: Int = 50) -> [History] {
        let trimmedText = text.trimmingCharacters(in: .whitespaces)
        var descriptor: FetchDescriptor<History>
        if trimmedText.isEmpty {
            descriptor = FetchDescriptor<History>(
                predicate: #Predicate { $0.container?.id == activeContainerId },
                sortBy: [SortDescriptor(\.lastAccessedAt, order: .reverse)]
            )
        } else {
            descriptor = FetchDescriptor<History>(
                predicate: #Predicate { history in
                    history.container?.id == activeContainerId && (
                        history.urlString.localizedStandardContains(trimmedText) ||
                            history.title.localizedStandardContains(trimmedText)
                    )
                },
                sortBy: [SortDescriptor(\.lastAccessedAt, order: .reverse)]
            )
        }
        descriptor.fetchLimit = limit

        do {
            return try modelContext.fetch(descriptor)
        } catch {
            logger.error("Error fetching history: \(String(describing: error), privacy: .public)")
            return []
        }
    }

    func clearContainerHistory(_ container: TabContainer) {
        let containerId = container.id
        Task { @MainActor in
            await clearHistoryInBatches(for: containerId)
        }
    }

    func clearHistoryInBatches(for containerId: UUID, batchSize: Int = 400) async {
        do {
            while !Task.isCancelled {
                var descriptor = FetchDescriptor<History>(
                    predicate: #Predicate { $0.container?.id == containerId }
                )
                descriptor.fetchLimit = batchSize
                let batch = try modelContext.fetch(descriptor)
                guard !batch.isEmpty else { return }

                for history in batch {
                    modelContext.delete(history)
                }
                try modelContext.save()
                await Task.yield()
            }
        } catch {
            logger.error("Failed to clear history for container \(containerId): \(error.localizedDescription)")
        }
    }
}
