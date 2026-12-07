import SwiftUI

struct DownloadsWidget: View {
    @EnvironmentObject var downloadManager: DownloadManager
    @Environment(\.theme) private var theme
    @State private var isHovered = false

    private var hasActiveDownloads: Bool {
        !downloadManager.activeDownloads.isEmpty
    }

    var body: some View {
        Button {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.88)) {
                downloadManager.isShowingDownloadsHistory.toggle()
            }
        } label: {
            ZStack {
                // Circular progress ring behind the icon when downloading (isolated leaf observer)
                if hasActiveDownloads {
                    DownloadProgressRing(
                        progressStore: downloadManager.progressStore,
                        accentColor: theme.accent
                    )
                }

                if hasActiveDownloads {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(theme.accent)
                } else {
                    VellumIcons(icon: .downloadBox, size: .md, color: .secondary)
                }
            }
            .frame(width: 32, height: 32)
            .background(isHovered ? theme.invertedSolidWindowBackgroundColor.opacity(0.1) : .clear)
            .cornerRadius(8)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) {
                isHovered = hovering
            }
        }
    }
}

private struct DownloadProgressRing: View {
    @ObservedObject var progressStore: DownloadProgressStore
    let accentColor: Color

    var body: some View {
        ZStack {
            Circle()
                .stroke(accentColor.opacity(0.2), lineWidth: 2)
                .frame(width: 24, height: 24)

            Circle()
                .trim(from: 0, to: progressStore.aggregateProgress)
                .stroke(accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .frame(width: 24, height: 24)
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.25), value: progressStore.aggregateProgress)
        }
    }
}
