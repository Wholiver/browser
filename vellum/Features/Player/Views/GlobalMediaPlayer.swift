import SwiftUI

struct GlobalMediaPlayer: View {
    @Environment(\.theme) var theme
    @EnvironmentObject var media: MediaController
    @EnvironmentObject var tabManager: TabManager

    var containerSize: CGSize = .zero

    @State private var isHovered: Bool = false
    @State private var dragStartOrigin: CGPoint?
    @State private var resizeStartWidth: CGFloat?
    @State private var resizeStartOrigin: CGPoint?
    @State private var resizeStartChromeHeight: CGFloat = 68

    /// Show up to 4 sessions when hovered (and docked), otherwise only the most recent one.
    /// Exclude the currently active tab's media session.
    private var sessionsToShow: [MediaController.Session] {
        let activeId = tabManager.activeTab?.id
        let visible = media.visibleSessions.filter { session in
            guard let activeId else { return true }
            return session.tabID != activeId
        }
        if isHovered, !media.isFloating { return Array(visible.prefix(4)) }
        return Array(visible.prefix(1))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Show older session first so the most recent appears at the bottom
            ForEach(Array(sessionsToShow.reversed()), id: \.id) { session in
                MediaPlayerCard(
                    session: session,
                    isPrimary: session.tabID == sessionsToShow.first?.tabID,
                    onDragChanged: { translation in
                        handleDragChanged(translation: translation)
                    },
                    onDragEnded: {
                        dragStartOrigin = nil
                        media.isInteracting = false
                    },
                    onResizeChanged: { translation in
                        handleResizeChanged(translation: translation)
                    },
                    onResizeEnded: {
                        resizeStartWidth = nil
                        media.isInteracting = false
                    },
                    onTopRightResizeChanged: { translation in
                        handleTopRightResizeChanged(translation: translation)
                    },
                    onTopRightResizeEnded: {
                        resizeStartWidth = nil
                        resizeStartOrigin = nil
                        media.isInteracting = false
                    }
                )
                .environmentObject(media)
                .environmentObject(tabManager)
            }
        }
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear {
                        media.measuredCardHeight = geo.size.height
                        if !media.isFloating {
                            media.measuredDockedHeight = geo.size.height
                        }
                    }
                    .onChange(of: geo.size.height) { _, newHeight in
                        media.measuredCardHeight = newHeight
                        if !media.isFloating {
                            media.measuredDockedHeight = newHeight
                        }
                    }
            }
        )
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.15), value: isHovered)
    }

    private func handleDragChanged(translation: CGSize) {
        if dragStartOrigin == nil {
            media.isInteracting = true
            if !media.isFloating {
                media.floatingWidth = max(240, media.dockedFrameInWindow.width)
                media.floatingOrigin = media.dockedFrameInWindow.origin
                media.isFloating = true
            }
            dragStartOrigin = media.floatingOrigin ?? media.dockedFrameInWindow.origin
        }
        guard let start = dragStartOrigin else { return }
        let cardWidth = media.isFloating ? media.floatingWidth : media.dockedFrameInWindow.width
        let cardHeight = max(68, media.measuredCardHeight)
        let maxX = max(8, containerSize.width - cardWidth - 8)
        let maxY = max(8, containerSize.height - cardHeight - 8)
        let newX = min(max(8, start.x + translation.width), maxX)
        let newY = min(max(8, start.y + translation.height), maxY)
        media.floatingOrigin = CGPoint(x: newX, y: newY)
    }

    private func handleResizeChanged(translation: CGSize) {
        if resizeStartWidth == nil {
            media.isInteracting = true
            if !media.isFloating {
                media.floatingWidth = max(240, media.dockedFrameInWindow.width)
                media.floatingOrigin = media.dockedFrameInWindow.origin
                media.isFloating = true
            }
            let startW = media.floatingWidth
            let aspect = currentVideoAspectRatio
            resizeStartWidth = startW
            resizeStartOrigin = media.floatingOrigin ?? media.dockedFrameInWindow.origin
            resizeStartChromeHeight = max(48, media.measuredCardHeight - (media.primary?.hasVideo == true ? startW / aspect : 0))
        }
        guard let startWidth = resizeStartWidth,
              let startOrigin = resizeStartOrigin
        else {
            return
        }
        let aspect = currentVideoAspectRatio
        let hasVideo = media.primary?.hasVideo == true
        let maxWidthByX = containerSize.width - startOrigin.x - 8
        let maxHeight = max(resizeStartChromeHeight, containerSize.height - startOrigin.y - 8)
        let maxWidthByY = hasVideo ? (maxHeight - resizeStartChromeHeight) * aspect : 720
        let maxAllowedWidth = max(240, min(720, maxWidthByX, maxWidthByY))
        media.floatingWidth = min(max(240, startWidth + translation.width), maxAllowedWidth)
    }

    private func handleTopRightResizeChanged(translation: CGSize) {
        if resizeStartWidth == nil {
            media.isInteracting = true
            if !media.isFloating {
                media.floatingWidth = max(240, media.dockedFrameInWindow.width)
                media.floatingOrigin = media.dockedFrameInWindow.origin
                media.isFloating = true
            }
            let startW = media.floatingWidth
            let aspect = currentVideoAspectRatio
            resizeStartWidth = startW
            resizeStartOrigin = media.floatingOrigin ?? media.dockedFrameInWindow.origin
            resizeStartChromeHeight = max(48, media.measuredCardHeight - (media.primary?.hasVideo == true ? startW / aspect : 0))
        }
        guard let startWidth = resizeStartWidth,
              let startOrigin = resizeStartOrigin
        else {
            return
        }
        let aspect = currentVideoAspectRatio
        let hasVideo = media.primary?.hasVideo == true
        let startHeight = resizeStartChromeHeight + (hasVideo ? startWidth / aspect : 0)
        let startBottomY = startOrigin.y + startHeight

        let maxWidthByX = containerSize.width - startOrigin.x - 8
        let maxHeight = max(resizeStartChromeHeight, startBottomY - 8)
        let maxWidthByY = hasVideo ? (maxHeight - resizeStartChromeHeight) * aspect : 720
        let maxAllowedWidth = max(240, min(720, maxWidthByX, maxWidthByY))

        let clampedWidth = min(max(240, startWidth + translation.width), maxAllowedWidth)
        let exactHeight = resizeStartChromeHeight + (hasVideo ? clampedWidth / aspect : 0)

        media.floatingWidth = clampedWidth
        media.floatingOrigin = CGPoint(
            x: startOrigin.x,
            y: max(8, startBottomY - exactHeight)
        )
    }

    private var currentVideoAspectRatio: CGFloat {
        min(max(media.primary?.videoAspectRatio ?? (16.0 / 9.0), 1.0), 2.4)
    }

    private func clampOriginToBounds(forWidth width: CGFloat) {
        guard let currentOrigin = media.floatingOrigin else { return }
        let cardHeight = max(68, media.measuredCardHeight)
        let maxX = max(8, containerSize.width - width - 8)
        let maxY = max(8, containerSize.height - cardHeight - 8)
        media.floatingOrigin = CGPoint(
            x: min(max(8, currentOrigin.x), maxX),
            y: min(max(8, currentOrigin.y), maxY)
        )
    }
}

private struct MediaPlayerCard: View {
    @Environment(\.theme) var theme
    @EnvironmentObject var media: MediaController
    @EnvironmentObject var tabManager: TabManager

    let session: MediaController.Session
    let isPrimary: Bool
    var onDragChanged: (CGSize) -> Void = { _ in }
    var onDragEnded: () -> Void = {}
    var onResizeChanged: (CGSize) -> Void = { _ in }
    var onResizeEnded: () -> Void = {}
    var onTopRightResizeChanged: (CGSize) -> Void = { _ in }
    var onTopRightResizeEnded: () -> Void = {}

    @ObservedObject private var settings = SettingsStore.shared
    @State private var showVolume: Bool = false
    @State private var showVideo: Bool = SettingsStore.shared.autoPiPEnabled
    @State private var hovered: Bool = false

    private var shouldShowVideoPreview: Bool {
        session.hasVideo && showVideo && isPrimary
    }

    private var faviconView: some View {
        if let url = session.favicon {
            return AnyView(
                AsyncImage(url: url) { image in
                    image.resizable()
                } placeholder: {
                    Image(systemName: "play.rectangle.fill")
                        .resizable()
                }
            )
        } else {
            return AnyView(
                Image(systemName: "play.rectangle.fill")
                    .resizable()
            )
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if shouldShowVideoPreview {
                videoPreview
            }

            if hovered || shouldShowVideoPreview, !session.title.isEmpty {
                HStack(spacing: 6) {
                    Text(session.title)
                        .lineLimit(1)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.9))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if media.isFloating, isPrimary {
                        Button {
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                                media.resetFloatingLayout()
                            }
                        } label: {
                            Image(systemName: "dock.rectangle")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .buttonStyle(PlayerIconButtonStyle(isEnabled: true))
                        .foregroundStyle(Color.white.opacity(0.9))
                        .help("Restore to sidebar")
                    }
                    Button { media.closeSession(session.tabID) } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(PlayerIconButtonStyle(isEnabled: true))
                    .foregroundStyle(Color.white.opacity(0.9))
                }
                .padding(.horizontal, 8)
                .padding(.top, shouldShowVideoPreview ? 2 : 6)
            }

            HStack {
                Button { tabManager.activateTab(id: session.tabID) } label: {
                    faviconView
                        .scaledToFit()
                        .frame(width: 18, height: 18)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                .buttonStyle(PlayerIconButtonStyle(isEnabled: true))
                .help("Go to playing tab")

                Spacer()

                Button(action: { media.previousTrack(session.tabID) }) {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .opacity(media.canGoPrevious(of: session.tabID) ? 1.0 : 0.35)
                }
                .buttonStyle(PlayerIconButtonStyle(isEnabled: media.canGoPrevious(of: session.tabID)))
                .disabled(!media.canGoPrevious(of: session.tabID))

                Button(action: { media.togglePlayPause(session.tabID) }) {
                    Image(systemName: session.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 14, weight: .bold))
                }
                .buttonStyle(PlayerIconButtonStyle(isEnabled: true))

                Button(action: { media.nextTrack(session.tabID) }) {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .opacity(media.canGoNext(of: session.tabID) ? 1.0 : 0.35)
                }
                .buttonStyle(PlayerIconButtonStyle(isEnabled: media.canGoNext(of: session.tabID)))
                .disabled(!media.canGoNext(of: session.tabID))

                Spacer()

                if session.hasVideo, isPrimary {
                    Button {
                        tabManager.activateTab(id: session.tabID)
                    } label: {
                        Image(systemName: "pip.fill")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .buttonStyle(PlayerIconButtonStyle(isEnabled: true))
                    .help("Back to video tab")
                }

                Button {
                    withAnimation(.easeOut(duration: 0.15)) { showVolume.toggle() }
                } label: {
                    Image(systemName: media
                        .volume(of: session.tabID) <= 0.001 ? "speaker.slash.fill" : "speaker.wave.2.fill"
                    )
                    .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(PlayerIconButtonStyle(isEnabled: true))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)

            if showVolume {
                Slider(value: Binding(
                    get: { media.volume(of: session.tabID) },
                    set: { media.setVolume(for: session.tabID, $0) }
                ), in: 0 ... 1)
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.black.opacity(0.85))
                .shadow(color: .black.opacity(0.18), radius: 8, x: 0, y: 3)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.05), lineWidth: 1)
        )
        .overlay(alignment: .bottomTrailing) {
            if isPrimary {
                Color.clear
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 2, coordinateSpace: .named("vellumBrowserRoot"))
                            .onChanged { value in
                                onResizeChanged(value.translation)
                            }
                            .onEnded { _ in
                                onResizeEnded()
                            }
                    )
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .named("vellumBrowserRoot"))
                .onChanged { value in
                    onDragChanged(value.translation)
                }
                .onEnded { _ in
                    onDragEnded()
                }
        )
        .onHover { hovered = $0 }
        .onAppear {
            showVideo = settings.autoPiPEnabled
            syncCaptureState()
        }
        .onDisappear { media.stopVideoCapture(for: session.tabID) }
        .onChange(of: settings.autoPiPEnabled) { _, newValue in
            showVideo = newValue
            if !newValue {
                media.stopVideoCapture(for: session.tabID)
            }
        }
        .onChange(of: showVideo) { _, newValue in
            if !newValue {
                media.stopVideoCapture(for: session.tabID)
            } else {
                syncCaptureState()
            }
        }
        .onChange(of: shouldShowVideoPreview) { _, _ in syncCaptureState() }
        .onChange(of: session.tabID) { oldID, _ in
            media.stopVideoCapture(for: oldID)
            syncCaptureState()
        }
        .frame(maxWidth: .infinity)
    }

    private var videoPreview: some View {
        let clampedAspect = min(max(session.videoAspectRatio, 1.0), 2.4)
        return ZStack(alignment: .topTrailing) {
            Color.black
            MediaVideoFrameCanvas(frameStore: media.videoFrameStore, tabID: session.tabID)

            if hovered || media.isInteracting {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .scaleEffect(x: -1, y: 1)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.95))
                    .padding(6)
                    .background(Circle().fill(.black.opacity(0.6)))
                    .contentShape(Circle())
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 2, coordinateSpace: .named("vellumBrowserRoot"))
                            .onChanged { value in
                                onTopRightResizeChanged(value.translation)
                            }
                            .onEnded { _ in
                                onTopRightResizeEnded()
                            }
                    )
                    .padding(6)
                    .help("Drag to resize")
            }
        }
        .aspectRatio(clampedAspect, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture {
            tabManager.activateTab(id: session.tabID)
        }
        .onDisappear {
            media.stopVideoCapture(for: session.tabID)
        }
    }

    private func syncCaptureState() {
        if shouldShowVideoPreview {
            media.startVideoCapture(for: session.tabID)
        } else {
            media.stopVideoCapture(for: session.tabID)
        }
    }
}

private struct MediaVideoFrameCanvas: View {
    @ObservedObject var frameStore: MediaVideoFrameStore
    let tabID: UUID

    var body: some View {
        if let frame = frameStore.frames[tabID] {
            Image(nsImage: frame)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Image(systemName: "play.rectangle.fill")
                .font(.system(size: 22))
                .foregroundStyle(Color.white.opacity(0.35))
        }
    }
}
