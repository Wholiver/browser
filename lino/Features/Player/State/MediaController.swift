import Foundation
import SwiftUI

/// Isolated frame publisher so 10 Hz PiP video preview updates only redraw the video leaf view.
@MainActor
final class MediaVideoFrameStore: ObservableObject {
    @Published var frames: [UUID: NSImage] = [:]
}

@MainActor
final class MediaController: ObservableObject {
    struct Session: Identifiable, Equatable {
        var id: UUID {
            tabID
        }

        var tabID: UUID
        var title: String
        var pageURL: URL
        var favicon: URL?
        var isPlaying: Bool
        var volume: Double
        var canGoNext: Bool
        var canGoPrevious: Bool
        var lastActive: Date
        var wasPlayed: Bool
        var hasVideo: Bool = false
        var videoAspectRatio: CGFloat = 16.0 / 9.0
    }

    // Published list of sessions ordered by recency (most recent first)
    @Published private(set) var sessions: [Session] = []
    let videoFrameStore = MediaVideoFrameStore()
    var videoFrames: [UUID: NSImage] {
        videoFrameStore.frames
    }
    @Published var isVisible: Bool = false

    // Floating PiP layout state (nil floatingOrigin = docked in sidebar)
    @Published var isFloating: Bool = false
    @Published var floatingOrigin: CGPoint?
    @Published var floatingWidth: CGFloat = 280
    @Published var dockedFrameInWindow: CGRect = .zero
    @Published var measuredDockedHeight: CGFloat = 68
    @Published var measuredCardHeight: CGFloat = 200
    @Published var isInteracting: Bool = false

    func resetFloatingLayout() {
        isFloating = false
        floatingOrigin = nil
        floatingWidth = 280
    }

    /// Weak references to tabs by id so we can run JS in the right webview
    private final class WeakTab { weak var value: Tab?
        init(_ value: Tab?) {
            self.value = value
        }
    }

    private var tabRefs: [UUID: WeakTab] = [:]
    private var dismissedTabIDs: Set<UUID> = []
    private var titleSyncTimer: Timer?
    private var videoCaptureTimer: Timer?
    /// Tabs whose canvas capture failed (CORS/DRM) — skip the always-failing path and snapshot slowly.
    private var snapshotFallbackTabIDs: Set<UUID> = []
    private var activeVideoCaptureTabIDs: Set<UUID> = []
    private var inFlightCaptures: Set<UUID> = []

    init() {}

    deinit {
        titleSyncTimer?.invalidate()
        videoCaptureTimer?.invalidate()
    }

    // MARK: - Public accessors

    var primary: Session? {
        visibleSessions.first
    }

    var visibleSessions: [Session] {
        sessions.filter(\.wasPlayed)
    }

    // MARK: - Receive events from JS bridge

    func receive(event: MediaEventPayload, from tab: Tab) {
        let id = tab.id
        if dismissedTabIDs.contains(id) {
            // Only un-dismiss when media actively starts playing again
            if event.type == "state", event.state == "playing" {
                dismissedTabIDs.remove(id)
            } else {
                return
            }
        }

        tabRefs[id] = WeakTab(tab)

        func ensureSession() -> Int {
            if let idx = sessions.firstIndex(where: { $0.tabID == id }) { return idx }
            let session = Session(
                tabID: id,
                title: tab.title,
                pageURL: tab.url,
                favicon: tab.faviconLocalFile ?? tab.favicon,
                isPlaying: false,
                volume: 1.0,
                canGoNext: false,
                canGoPrevious: false,
                lastActive: Date(),
                wasPlayed: false
            )
            sessions.insert(session, at: 0)
            return 0
        }

        switch event.type {
        case "state":
            var targetIdx = ensureSession()
            let playing = (event.state == "playing")
            sessions[targetIdx].isPlaying = playing
            // Update tab's isPlayingMedia property
            tabRefs[tab.id]?.value?.isPlayingMedia = playing
            if let vol = event.volume { sessions[targetIdx].volume = clamp(vol) }
            // Update recency when it starts playing
            if playing {
                sessions[targetIdx].lastActive = Date()
                moveToFront(index: targetIdx)
                targetIdx = 0
            }
            if let wasPlayed = event.wasPlayed { sessions[targetIdx].wasPlayed = wasPlayed }
            if let hasVideo = event.hasVideo { sessions[targetIdx].hasVideo = hasVideo }
            if let vw = event.videoWidth, let vh = event.videoHeight, vw > 0, vh > 0 {
                sessions[targetIdx].videoAspectRatio = CGFloat(vw / vh)
            }
//        case "ready":
            // Session is already ensured in other cases

        case "volume":
            if let idx = sessions.firstIndex(where: { $0.tabID == id }), let vol = event.volume {
                sessions[idx].volume = clamp(vol)
            }

        case "caps":
            if let idx = sessions.firstIndex(where: { $0.tabID == id }) {
                sessions[idx].canGoNext = event.hasNext ?? sessions[idx].canGoNext
                sessions[idx].canGoPrevious = event.hasPrevious ?? sessions[idx].canGoPrevious
            }

        case "ended":
            if let idx = sessions.firstIndex(where: { $0.tabID == id }) {
                sessions[idx].isPlaying = false
                // Update tab's isPlayingMedia property
                tabRefs[tab.id]?.value?.isPlayingMedia = false
            }

        case "removed":
            if let idx = sessions.firstIndex(where: { $0.tabID == id }) {
                sessions.remove(at: idx)
            }
            // Update tab's isPlayingMedia property
            tabRefs[tab.id]?.value?.isPlayingMedia = false
            self.removeSession(for: tab.id)

        default:
            break
        }

        let nextVisible = !sessions.isEmpty
        if isVisible != nextVisible {
            isVisible = nextVisible
        }
        syncTitleTimerState()
    }

    // MARK: - Controls (per session, default to primary)

    func togglePlayPause(_ tabID: UUID? = nil) {
        guard let id = tabID ?? primary?.tabID else { return }
        eval(id, "window.__linoMedia && window.__linoMedia.toggle && window.__linoMedia.toggle()")
        if let idx = sessions.firstIndex(where: { $0.tabID == id }) {
            sessions[idx].isPlaying.toggle()
        }
    }

    func nextTrack(_ tabID: UUID? = nil) {
        guard let id = tabID ?? primary?.tabID else { return }
        eval(id, "window.__linoMedia && window.__linoMedia.next && window.__linoMedia.next()")
        scheduleTitleSync(for: id)
    }

    func previousTrack(_ tabID: UUID? = nil) {
        guard let id = tabID ?? primary?.tabID else { return }
        eval(id, "window.__linoMedia && window.__linoMedia.previous && window.__linoMedia.previous()")
        scheduleTitleSync(for: id)
    }

    func setVolume(for tabID: UUID? = nil, _ value: Double) {
        guard let id = tabID ?? primary?.tabID else { return }
        let clampedVolume = clamp(value)
        if let idx = sessions.firstIndex(where: { $0.tabID == id }) { sessions[idx].volume = clampedVolume }
        eval(id, "window.__linoMedia && window.__linoMedia.setVolume && window.__linoMedia.setVolume(\(clampedVolume))")
    }

    func volumeDelta(for tabID: UUID? = nil, _ delta: Double) {
        guard let id = tabID ?? primary?.tabID else { return }
        if let idx = sessions.firstIndex(where: { $0.tabID == id }) {
            sessions[idx].volume = clamp(sessions[idx].volume + delta)
        }
        eval(id, "window.__linoMedia && window.__linoMedia.deltaVolume && window.__linoMedia.deltaVolume(\(delta))")
    }

    func closeSession(_ tabID: UUID? = nil) {
        guard let id = tabID ?? primary?.tabID else { return }
        dismissedTabIDs.insert(id)
        eval(id, "window.__linoMedia && window.__linoMedia.pause && window.__linoMedia.pause()")
        if let idx = sessions.firstIndex(where: { $0.tabID == id }) {
            sessions.remove(at: idx)
        }
        // Update tab's isPlayingMedia property
        tabRefs[id]?.value?.isPlayingMedia = false
        tabRefs[id] = nil
        videoFrameStore.frames.removeValue(forKey: id)
        stopVideoCapture(for: id)
        isVisible = !visibleSessions.isEmpty
        syncTitleTimerState()
        if !isVisible {
            resetFloatingLayout()
        }
    }

    func removeSession(for tabID: UUID) {
        dismissedTabIDs.remove(tabID)
        if let idx = sessions.firstIndex(where: { $0.tabID == tabID }) {
            sessions.remove(at: idx)
        }
        // Update tab's isPlayingMedia property
        tabRefs[tabID]?.value?.isPlayingMedia = false
        tabRefs[tabID] = nil
        videoFrameStore.frames.removeValue(forKey: tabID)
        stopVideoCapture(for: tabID)
        isVisible = !visibleSessions.isEmpty
        syncTitleTimerState()
        if !isVisible {
            resetFloatingLayout()
        }
    }

    /// Helpers
    func contentView(for tabID: UUID) -> NSView? {
        tabRefs[tabID]?.value?.browserPage?.contentView
    }

    func startVideoCapture(for tabID: UUID) {
        activeVideoCaptureTabIDs.insert(tabID)
        ensureVideoCaptureTimer()
        captureVideoFrame(for: tabID)
    }

    func stopVideoCapture(for tabID: UUID) {
        activeVideoCaptureTabIDs.remove(tabID)
        inFlightCaptures.remove(tabID)
        snapshotFallbackTabIDs.remove(tabID)
        if activeVideoCaptureTabIDs.isEmpty {
            videoCaptureTimer?.invalidate()
            videoCaptureTimer = nil
        }
    }

    private func ensureVideoCaptureTimer() {
        guard videoCaptureTimer == nil else { return }
        // 1 Hz is enough for PiP preview; 5 Hz was thrashing WebContent + compositor on CORS videos.
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tickVideoCapture()
            }
        }
        timer.tolerance = 0.25
        videoCaptureTimer = timer
    }

    private func tickVideoCapture() {
        guard !activeVideoCaptureTabIDs.isEmpty else {
            videoCaptureTimer?.invalidate()
            videoCaptureTimer = nil
            return
        }
        if !NSApp.isActive, !NSApp.windows.contains(where: { $0.isVisible && !$0.isMiniaturized }) {
            return
        }
        for tabID in activeVideoCaptureTabIDs {
            guard let session = sessions.first(where: { $0.tabID == tabID }),
                  session.hasVideo,
                  session.isPlaying || videoFrames[tabID] == nil
            else {
                continue
            }
            captureVideoFrame(for: tabID)
        }
    }

    private func captureVideoFrame(for tabID: UUID) {
        guard !inFlightCaptures.contains(tabID),
              let page = tabRefs[tabID]?.value?.browserPage
        else {
            return
        }
        inFlightCaptures.insert(tabID)

        if snapshotFallbackTabIDs.contains(tabID) {
            captureVideoFrameViaSnapshot(for: tabID, page: page)
            return
        }

        // Fast path: lightweight JPEG canvas capture decoded off the main actor
        let canvasJS = "window.__linoMedia && window.__linoMedia.captureFrame ? window.__linoMedia.captureFrame(360) : null"
        page.evaluateJavaScript(canvasJS) { [weak self, weak page] dataURLResult, _ in
            if let dataURL = dataURLResult as? String,
               let commaRange = dataURL.range(of: ",")
            {
                let encoded = String(dataURL[commaRange.upperBound...])
                Task.detached(priority: .userInitiated) { [weak self] in
                    let image = Data(base64Encoded: encoded).flatMap { NSImage(data: $0) }
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        self.inFlightCaptures.remove(tabID)
                        if let image, self.activeVideoCaptureTabIDs.contains(tabID) {
                            if image.size.width > 0, image.size.height > 0,
                               let idx = self.sessions.firstIndex(where: { $0.tabID == tabID })
                            {
                                let aspect = image.size.width / image.size.height
                                if abs(self.sessions[idx].videoAspectRatio - aspect) > 0.01 {
                                    self.sessions[idx].videoAspectRatio = aspect
                                }
                            }
                            self.videoFrameStore.frames[tabID] = image
                        }
                    }
                }
                return
            }

            // Fallback (e.g. CORS-tainted or DRM video): remember and stop retrying canvas forever.
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.snapshotFallbackTabIDs.insert(tabID)
                guard let page, self.activeVideoCaptureTabIDs.contains(tabID) else {
                    self.inFlightCaptures.remove(tabID)
                    return
                }
                self.captureVideoFrameViaSnapshot(for: tabID, page: page)
            }
        }
    }

    private func captureVideoFrameViaSnapshot(for tabID: UUID, page: BrowserPage) {
        let infoJS = "window.__linoMedia && window.__linoMedia.videoInfo ? window.__linoMedia.videoInfo() : null"
        page.evaluateJavaScript(infoJS) { [weak self, weak page] result, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard let page,
                      self.activeVideoCaptureTabIDs.contains(tabID),
                      let info = result as? [String: Any]
                else {
                    self.inFlightCaptures.remove(tabID)
                    return
                }

                if let vw = info["videoWidth"] as? Double,
                   let vh = info["videoHeight"] as? Double,
                   vw > 0, vh > 0,
                   let idx = self.sessions.firstIndex(where: { $0.tabID == tabID })
                {
                    let aspect = CGFloat(vw / vh)
                    if abs(self.sessions[idx].videoAspectRatio - aspect) > 0.01 {
                        self.sessions[idx].videoAspectRatio = aspect
                    }
                }

                guard info["hasRect"] as? Bool == true,
                      let x = info["x"] as? Double,
                      let y = info["y"] as? Double,
                      let width = info["width"] as? Double,
                      let height = info["height"] as? Double
                else {
                    self.inFlightCaptures.remove(tabID)
                    return
                }

                let zoom = page.pageZoom
                let rawRect = CGRect(
                    x: x * zoom,
                    y: y * zoom,
                    width: width * zoom,
                    height: height * zoom
                )
                let clampedRect = rawRect.intersection(page.contentView.bounds)
                guard clampedRect.width >= 10, clampedRect.height >= 10 else {
                    self.inFlightCaptures.remove(tabID)
                    return
                }

                let config = BrowserSnapshotConfiguration(
                    rect: clampedRect,
                    afterScreenUpdates: false,
                    snapshotWidth: 360
                )
                page.takeSnapshot(configuration: config) { [weak self] image, _ in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.inFlightCaptures.remove(tabID)
                        if let image, self.activeVideoCaptureTabIDs.contains(tabID) {
                            self.videoFrameStore.frames[tabID] = image
                        }
                    }
                }
            }
        }
    }
    func volume(of tabID: UUID) -> Double {
        sessions.first(where: { $0.tabID == tabID })?.volume ?? 1.0
    }

    func canGoNext(of tabID: UUID) -> Bool {
        sessions.first(where: { $0.tabID == tabID })?.canGoNext ?? false
    }

    func canGoPrevious(of tabID: UUID) -> Bool {
        sessions.first(where: { $0.tabID == tabID })?.canGoPrevious ?? false
    }

    // MARK: - Private

    private func moveToFront(index: Int) {
        guard index > 0, index < sessions.count else { return }
        let session = sessions.remove(at: index)
        sessions.insert(session, at: 0)
    }

    private func eval(_ tabID: UUID, _ javaScript: String) {
        tabRefs[tabID]?.value?.evaluateJavaScript(javaScript)
    }

    private func clamp(_ value: Double) -> Double {
        max(0, min(1, value))
    }

    private func syncTitleTimerState() {
        let hasPlaying = sessions.contains(where: \.isPlaying)
        if hasPlaying {
            guard titleSyncTimer == nil else { return }
            let timer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.syncTitlesForPlayingSessions()
                }
            }
            timer.tolerance = 2.0
            titleSyncTimer = timer
        } else {
            titleSyncTimer?.invalidate()
            titleSyncTimer = nil
        }
    }

    private func syncTitlesForPlayingSessions() {
        let playingSessions = sessions.filter(\.isPlaying)
        for session in playingSessions {
            if let tab = tabRefs[session.tabID]?.value,
               let idx = sessions.firstIndex(where: { $0.tabID == session.tabID }),
               !tab.title.isEmpty,
               tab.title != sessions[idx].title
            {
                sessions[idx].title = tab.title
            }
        }
    }

    // MARK: - Title sync helpers

    func syncTitleForTab(_ tabID: UUID, newTitle: String) {
        if let idx = sessions.firstIndex(where: { $0.tabID == tabID }) {
            sessions[idx].title = newTitle
        }
    }

    private func scheduleTitleSync(for tabID: UUID, attempts: Int = 6, delay: TimeInterval = 0.25) {
        guard attempts > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            if let tab = self.tabRefs[tabID]?.value,
               let idx = self.sessions.firstIndex(where: { $0.tabID == tabID }),
               !tab.title.isEmpty,
               tab.title != self.sessions[idx].title
            {
                self.sessions[idx].title = tab.title
            } else if attempts > 1 {
                self.scheduleTitleSync(for: tabID, attempts: attempts - 1, delay: delay)
            }
        }
    }
}

/// Payload from injected JS
struct MediaEventPayload: Codable {
    let type: String
    let wasPlayed: Bool?
    let state: String?
    let volume: Double?
    let title: String?
    let hasNext: Bool?
    let hasPrevious: Bool?
    let hasVideo: Bool?
    let videoWidth: Double?
    let videoHeight: Double?
}
