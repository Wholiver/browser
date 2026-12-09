import AppKit
@testable import Lino
import Testing

@MainActor
struct BrowserPageHostViewTests {
    @Test func attachingFirstContentViewAddsSubview() {
        let host = makeHost()
        let contentView = TrackingContentView()

        host.host(contentView: contentView)

        #expect(host.subviews.count == 1)
        #expect(host.subviews.first === contentView)
        #expect(host.hostedContentView === contentView)
        #expect(contentView.frame == host.bounds)
    }

    @Test func switchingContentViewsKeepsSiblingMountedAndHidesOldView() {
        let host = makeHost()
        let firstContentView = TrackingContentView()
        let secondContentView = TrackingContentView()

        host.host(contentView: firstContentView)
        host.host(contentView: secondContentView)

        #expect(host.subviews.count == 2)
        #expect(host.hostedContentView === secondContentView)
        #expect(firstContentView.superview === host)
        #expect(firstContentView.isHidden == true)
        #expect(firstContentView.removeFromSuperviewCalls == 0)
        #expect(secondContentView.superview === host)
        #expect(secondContentView.isHidden == false)

        // Switching back reuses the mounted sibling with zero superview transitions
        let transitionsBeforeReturn = firstContentView.superviewTransitions
        host.host(contentView: firstContentView)
        #expect(host.hostedContentView === firstContentView)
        #expect(firstContentView.isHidden == false)
        #expect(secondContentView.isHidden == true)
        #expect(firstContentView.superviewTransitions == transitionsBeforeReturn)
    }

    @Test func updatingWithSameContentViewIsANoOp() {
        let host = makeHost()
        let contentView = TrackingContentView()

        host.host(contentView: contentView)
        let transitionCountAfterFirstAttach = contentView.superviewTransitions

        host.host(contentView: contentView)

        #expect(host.subviews.count == 1)
        #expect(host.subviews.first === contentView)
        #expect(contentView.superviewTransitions == transitionCountAfterFirstAttach)
    }

    @Test func clearingContentViewHidesHostedSubviewAndDetachRemovesIt() {
        let host = makeHost()
        let contentView = TrackingContentView()

        host.host(contentView: contentView)
        host.host(contentView: nil)

        #expect(host.hostedContentView == nil)
        #expect(contentView.isHidden == true)

        host.detach(contentView: contentView)
        #expect(host.subviews.isEmpty)
        #expect(contentView.superview == nil)
    }

    @Test func attachingContentViewFromAnotherHostReparentsItCleanly() {
        let firstHost = makeHost()
        let secondHost = makeHost()
        let contentView = TrackingContentView()

        firstHost.host(contentView: contentView)
        secondHost.host(contentView: contentView)

        #expect(firstHost.subviews.isEmpty)
        #expect(firstHost.hostedContentView == nil)
        #expect(secondHost.subviews.count == 1)
        #expect(secondHost.subviews.first === contentView)
        #expect(secondHost.hostedContentView === contentView)
        #expect(contentView.superview === secondHost)
        #expect(contentView.removeFromSuperviewCalls == 1)
    }

    @Test func switchingToAStaleSubviewAlreadyAttachedToTheSameHostDoesNotReparentIt() {
        let host = makeHost()
        let firstContentView = TrackingContentView()
        let staleContentView = TrackingContentView()

        host.host(contentView: firstContentView)
        host.addSubview(staleContentView)

        let staleSuperviewTransitions = staleContentView.superviewTransitions

        host.host(contentView: staleContentView)

        #expect(host.subviews.count == 2)
        #expect(host.hostedContentView === staleContentView)
        #expect(firstContentView.superview === host)
        #expect(firstContentView.isHidden == true)
        #expect(staleContentView.superview === host)
        #expect(staleContentView.isHidden == false)
        #expect(staleContentView.superviewTransitions == staleSuperviewTransitions)
        #expect(staleContentView.removeFromSuperviewCalls == 0)
    }

    @Test func linkPreviewPillIsHitTestTransparentAndUpdatesVisibility() {
        let preview = LinkPreviewPillNSView(frame: NSRect(x: 0, y: 0, width: 480, height: 34))
        #expect(preview.hitTest(NSPoint(x: 16, y: 12)) == nil)
        #expect(preview.subviews.isEmpty)
        #expect(preview.isShowingPill == false)

        preview.update(text: "https://example.com/article")
        #expect(preview.hitTest(NSPoint(x: 16, y: 12)) == nil)
        #expect(preview.subviews.isEmpty)
        #expect(preview.isShowingPill == true)
        #expect(preview.pillLayer.opacity == 1.0)

        preview.update(text: nil)
        #expect(preview.isShowingPill == false)
        #expect(preview.pillLayer.opacity == 0.0)
    }

    @Test func cardShadowViewUsesDedicatedSublayerMatchingSwiftUIShadowSpec() {
        let shadowView = CardShadowNSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        shadowView.updateShadow(cornerRadius: 13)

        #expect(shadowView.hitTest(NSPoint(x: 400, y: 300)) == nil)
        #expect(shadowView.shadowLayer.superlayer === shadowView.layer)
        #expect(shadowView.shadowLayer.shadowOpacity == 0.15)
        #expect(shadowView.shadowLayer.shadowRadius == 13)
        #expect(shadowView.shadowLayer.shadowOffset == CGSize(width: 0, height: -2))
        #expect(shadowView.shadowLayer.shadowPath != nil)

        shadowView.updateShadow(cornerRadius: 0)
        #expect(shadowView.shadowLayer.shadowOpacity == 0)
        #expect(shadowView.shadowLayer.shadowPath == nil)
    }

    @Test func resizingHostOnlyResizesVisibleActiveViewNotHiddenSiblings() {
        let host = makeHost()
        let first = TrackingContentView()
        let second = TrackingContentView()

        host.host(contentView: first)
        host.host(contentView: second)

        let originalFirstFrame = first.frame
        host.frame = NSRect(x: 0, y: 0, width: 1200, height: 800)
        host.layoutSubtreeIfNeeded()

        #expect(second.frame == host.bounds)
        #expect(first.frame == originalFirstFrame)

        // Switching back to the hidden sibling lazily resizes it to the new host bounds
        host.host(contentView: first)
        #expect(first.frame == host.bounds)
    }

    private func makeHost() -> BrowserPageHostView {
        BrowserPageHostView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    }
}

private final class TrackingContentView: NSView {
    var superviewTransitions = 0
    var removeFromSuperviewCalls = 0

    override func removeFromSuperview() {
        removeFromSuperviewCalls += 1
        super.removeFromSuperview()
    }

    override func viewWillMove(toSuperview newSuperview: NSView?) {
        superviewTransitions += 1
        super.viewWillMove(toSuperview: newSuperview)
    }
}
