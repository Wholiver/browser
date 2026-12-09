import AppKit
import Foundation
import SwiftData
import SwiftUI

enum OnboardingStep: Int, CaseIterable, Identifiable {
    case cover = 0
    case language
    case appearance
    case searchEngine
    case importData
    case privacyAndAgent
    case ready

    var id: Int { rawValue }

    /// Steps shown in the top dot indicator (excludes the standalone Cover page).
    static var setupSteps: [OnboardingStep] {
        allCases.filter { $0 != .cover }
    }
}

enum ImportDestinationOption: String, CaseIterable, Identifiable {
    case separateSpaces
    case mergedNewSpace
    case existingSpace

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .separateSpaces: return "New Space per browser"
        case .mergedNewSpace: return "Combine into one Space"
        case .existingSpace: return "Merge into existing Space"
        }
    }
}

enum OnboardingBootstrapPhase: Equatable {
    case idle
    case importing
    case initializing
}

@MainActor
final class OnboardingViewModel: ObservableObject {
    @Published var currentStep: OnboardingStep = .cover
    @Published var highestVisitedStepIndex: Int = 0

    // Import state
    @Published var detectionStatuses: [ImportBrowserSource: BrowserDetectionStatus] = [:]
    @Published var selectedSources: Set<ImportBrowserSource> = []
    @Published var safariCustomFileURL: URL?
    @Published var safariCustomItemCount: Int?
    @Published var destinationOption: ImportDestinationOption = .separateSpaces
    @Published var mergedSpaceName: String = "Imported"
    @Published var mergedSpaceEmoji: String = "📦"
    @Published var selectedExistingContainerID: UUID?
    @Published var existingContainers: [TabContainer] = []
    @Published var isDetectingBrowsers: Bool = false
    @Published var isImporting: Bool = false
    @Published var importProgress: Double = 0
    @Published var importSummary: BrowserImportSummary?
    @Published var importErrorMessage: String?

    // Post-continue bootstrap (import → initialize)
    @Published var bootstrapPhase: OnboardingBootstrapPhase = .idle
    @Published var bootstrapProgress: Double = 0

    var primaryImportedContainerID: UUID? {
        importSummary?.primaryTargetContainerID
    }

    var isBootstrapping: Bool {
        bootstrapPhase != .idle
    }

    private var hasScannedOnce = false
    private var didImportSucceed = false
    private var importGeneration = 0
    private var bootstrapTask: Task<Void, Never>?
    private let onComplete: (UUID?) -> Void

    init(onComplete: @escaping (UUID?) -> Void) {
        self.onComplete = onComplete
    }

    var isCoverPage: Bool {
        currentStep == .cover
    }

    var canGoBack: Bool {
        currentStep.rawValue > 0 && !isBootstrapping
    }

    var isLastStep: Bool {
        currentStep == .ready
    }

    var primaryButtonTitleKey: String {
        switch currentStep {
        case .cover: return "Get Started"
        case .ready: return "Start Browsing"
        case .importData where isBootstrapping:
            return bootstrapPhase == .initializing ? "Initializing..." : "Importing..."
        default: return "Continue"
        }
    }

    var isPrimaryActionDisabled: Bool {
        if isBootstrapping { return true }
        if currentStep == .importData, isDetectingBrowsers { return true }
        return false
    }

    func goNext() {
        if currentStep == .importData {
            if isBootstrapping { return }
            if shouldBootstrapOnContinue {
                startBootstrapThenAdvance()
                return
            }
        }

        advanceToNextStep()
    }

    func goBack() {
        guard canGoBack, let prev = OnboardingStep(rawValue: currentStep.rawValue - 1) else { return }
        withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.24)) {
            currentStep = prev
        }
    }

    func jumpTo(step: OnboardingStep) {
        guard !isBootstrapping else { return }
        guard step.rawValue <= highestVisitedStepIndex, step != currentStep else { return }
        withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.24)) {
            currentStep = step
        }
        if step == .importData {
            prepareImportStepIfNeeded()
        }
    }

    func complete() {
        OnboardingManager.shared.markCompleted()
        onComplete(primaryImportedContainerID)
    }

    // MARK: - Import Helpers

    private var shouldBootstrapOnContinue: Bool {
        !didImportSucceed && !selectedSources.isEmpty
    }

    func prepareImportStepIfNeeded() {
        refreshExistingContainers()
        guard !hasScannedOnce else { return }
        hasScannedOnce = true
        scanBrowsers()
    }

    func refreshExistingContainers() {
        if let container = try? ModelConfiguration.createLinoContainer(isPrivate: false) {
            let context = ModelContext(container)
            let fetched = (try? context.fetch(
                FetchDescriptor<TabContainer>(sortBy: [SortDescriptor(\.lastAccessedAt, order: .reverse)])
            )) ?? []
            existingContainers = fetched
            if selectedExistingContainerID == nil || !fetched.contains(where: { $0.id == selectedExistingContainerID }) {
                selectedExistingContainerID = fetched.first?.id
            }
        }
    }

    func scanBrowsers() {
        isDetectingBrowsers = true
        Task.detached(priority: .userInitiated) {
            let importer = BrowserImporterService.shared
            var results: [ImportBrowserSource: BrowserDetectionStatus] = [:]
            for source in ImportBrowserSource.allCases {
                results[source] = importer.detectStatus(for: source)
            }
            await MainActor.run {
                self.detectionStatuses = results
                self.isDetectingBrowsers = false
                if self.selectedSources.isEmpty {
                    for source in ImportBrowserSource.allCases {
                        if case .available(let bookmarks, let history, _) = results[source],
                           bookmarks > 0 || history > 0
                        {
                            self.selectedSources.insert(source)
                        }
                    }
                }
            }
        }
    }

    func toggleSource(_ source: ImportBrowserSource) {
        guard !isBootstrapping else { return }
        let status = detectionStatuses[source] ?? .notInstalled
        if source == .safari, case .needsPermission = status, safariCustomFileURL == nil {
            authorizeSafariBookmarks()
            return
        }
        guard status.isImportable else { return }
        if selectedSources.contains(source) {
            selectedSources.remove(source)
        } else {
            selectedSources.insert(source)
        }
        // Selection changed before a successful continue-import — allow a fresh run.
        if didImportSucceed {
            didImportSucceed = false
            importSummary = nil
        }
        importErrorMessage = nil
    }

    func authorizeSafariBookmarks() {
        let importer = BrowserImporterService.shared
        guard let url = importer.requestSafariBookmarkAccess() else { return }
        do {
            let payload = try importer.loadPayload(for: .safari, customFileURL: url)
            safariCustomFileURL = url
            safariCustomItemCount = payload.totalItemCount
            if payload.totalItemCount == 0 {
                detectionStatuses[.safari] = .empty
                selectedSources.remove(.safari)
            } else {
                detectionStatuses[.safari] = .available(
                    bookmarks: payload.bookmarkCount,
                    history: payload.historyCount,
                    spaceCount: nil
                )
                selectedSources.insert(.safari)
            }
            importErrorMessage = nil
            didImportSucceed = false
            importSummary = nil
        } catch {
            importErrorMessage = error.localizedDescription
        }
    }

    private func startBootstrapThenAdvance() {
        importGeneration += 1
        let generation = importGeneration
        bootstrapTask?.cancel()
        bootstrapTask = Task { [weak self] in
            guard let self else { return }
            let succeeded = await self.runBootstrap(generation: generation)
            guard generation == self.importGeneration, !Task.isCancelled else { return }
            if succeeded {
                self.advanceToNextStep()
            }
        }
    }

    private func runBootstrap(generation: Int) async -> Bool {
        bootstrapPhase = .importing
        bootstrapProgress = 0
        importErrorMessage = nil

        let importOK = await performSelectedImport(generation: generation)
        guard generation == importGeneration, !Task.isCancelled else { return false }
        guard importOK, let summary = importSummary else {
            bootstrapPhase = .idle
            bootstrapProgress = 0
            return false
        }

        bootstrapPhase = .initializing
        await runInitializationProgress(summary: summary, generation: generation)

        guard generation == importGeneration, !Task.isCancelled else { return false }
        bootstrapPhase = .idle
        bootstrapProgress = 1
        return true
    }

    private func runInitializationProgress(summary: BrowserImportSummary, generation: Int) async {
        NotificationCenter.default.post(
            name: .browserDataDidImport,
            object: nil,
            userInfo: summary.primaryTargetContainerID.map { ["preferredContainerId": $0] }
        )

        for target in [0.28, 0.58, 0.86, 1.0] {
            guard generation == importGeneration, !Task.isCancelled else { return }
            await animateBootstrapProgress(to: target)
            try? await Task.sleep(nanoseconds: 220_000_000)
        }
    }

    private func animateBootstrapProgress(to target: Double) async {
        let start = bootstrapProgress
        let steps = 8
        for step in 1 ... steps {
            guard !Task.isCancelled else { return }
            let t = Double(step) / Double(steps)
            bootstrapProgress = start + (target - start) * t
            try? await Task.sleep(nanoseconds: 28_000_000)
        }
        bootstrapProgress = target
    }

    private func advanceToNextStep() {
        guard let next = OnboardingStep(rawValue: currentStep.rawValue + 1) else {
            complete()
            return
        }
        withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.28)) {
            currentStep = next
            highestVisitedStepIndex = max(highestVisitedStepIndex, next.rawValue)
        }
        if next == .importData {
            prepareImportStepIfNeeded()
        }
    }

    @discardableResult
    private func performSelectedImport(generation: Int) async -> Bool {
        guard !selectedSources.isEmpty else { return false }
        guard generation == importGeneration else { return false }

        isImporting = true
        importErrorMessage = nil
        importSummary = nil
        importProgress = 0

        let orderedSources = ImportBrowserSource.allCases.filter { selectedSources.contains($0) }
        let safariURL = safariCustomFileURL
        let destination = resolvedDestinationMode()

        do {
            let payloads: [BrowserImportPayload] = try await Task.detached(priority: .userInitiated) {
                let importer = BrowserImporterService.shared
                var loaded: [BrowserImportPayload] = []
                for source in orderedSources {
                    try Task.checkCancellation()
                    if source == .safari, let customURL = safariURL {
                        let payload = try importer.loadPayload(for: .safari, customFileURL: customURL)
                        if payload.totalItemCount > 0 {
                            loaded.append(payload)
                        }
                        continue
                    }

                    do {
                        let payload = try importer.loadPayload(for: source)
                        if payload.totalItemCount > 0 {
                            loaded.append(payload)
                        }
                    } catch BrowserImporterError.permissionDenied where source == .safari {
                        continue
                    }
                }
                return loaded
            }.value

            guard generation == importGeneration, !Task.isCancelled else { return false }

            guard !payloads.isEmpty else {
                isImporting = false
                importProgress = 0
                importErrorMessage = L10n.string("No importable data was found in the selected browsers.")
                return false
            }

            importProgress = 0.05
            bootstrapProgress = 0.05

            let container = try ModelConfiguration.createLinoContainer(isPrivate: false)
            let context = ModelContext(container)
            let summary = try await BrowserImporterService.shared.applyImport(
                payloads: payloads,
                destination: destination,
                in: context
            ) { [weak self] fraction in
                guard let self, generation == self.importGeneration else { return }
                let mapped = 0.08 + (fraction * 0.92)
                self.importProgress = mapped
                self.bootstrapProgress = mapped * 0.72
            }

            guard generation == importGeneration, !Task.isCancelled else { return false }

            importSummary = summary
            importProgress = 1
            didImportSucceed = true
            refreshExistingContainers()
            isImporting = false
            return true
        } catch is CancellationError {
            return false
        } catch {
            guard generation == importGeneration else { return false }
            isImporting = false
            importProgress = 0
            importErrorMessage = error.localizedDescription
            return false
        }
    }

    private func resolvedDestinationMode() -> ImportDestinationMode {
        switch destinationOption {
        case .separateSpaces:
            return .separateSpaces
        case .mergedNewSpace:
            return .mergedNewSpace(name: mergedSpaceName, emoji: mergedSpaceEmoji)
        case .existingSpace:
            if let id = selectedExistingContainerID {
                return .existingSpace(containerID: id)
            }
            return .separateSpaces
        }
    }
}
