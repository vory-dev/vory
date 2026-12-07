import CoreGraphics
import Foundation
import Testing
@testable import Vory
@testable import VoryCore
#if os(iOS)
import SwiftUI
import UIKit
#endif

/// Unit tests for context ring placement across devices and postures, ring threshold and
/// label rules, and context usage panel layout calculations.
@Suite struct ContextRingAndPanelTests {
    @Test func placementTableCoversAllDevicesAndPostures() {
        let table: [(name: String, posture: ContextRingPlacement.Posture, expected: ContextRingPlacement)] = [
            (
                "Closed iPhone Duo",
                .init(isMac: false, isPhone: true, isDuo: true, barsVertical: true),
                .strip
            ),
            (
                "Open iPhone Duo upright",
                .init(isMac: false, isPhone: true, isDuo: true, barsVertical: false),
                .topBar
            ),
            (
                "Open iPhone Duo sideways",
                .init(isMac: false, isPhone: true, isDuo: true, barsVertical: true),
                .strip
            ),
            (
                "Standard iPhone",
                .init(isMac: false, isPhone: true, isDuo: false, barsVertical: false),
                .topBar
            ),
            (
                "iPad",
                .init(isMac: false, isPhone: false, isDuo: false, barsVertical: false),
                .messageBar
            ),
            (
                "Mac",
                .init(isMac: true, isPhone: false, isDuo: false, barsVertical: false),
                .messageBar
            ),
        ]

        for entry in table {
            let actual = ContextRingPlacement.forPosture(entry.posture)
            #expect(actual == entry.expected, "Unexpected placement for \(entry.name)")
        }
    }

    @Test func duoPostureTransitionsKeepRingInABarWithNoGap() {
        let closed = ContextRingPlacement.Posture(isMac: false, isPhone: true, isDuo: true, barsVertical: true)
        let openUpright = ContextRingPlacement.Posture(isMac: false, isPhone: true, isDuo: true, barsVertical: false)
        let sideways = ContextRingPlacement.Posture(isMac: false, isPhone: true, isDuo: true, barsVertical: true)

        let sequence = [closed, openUpright, sideways, openUpright, closed].map(ContextRingPlacement.forPosture)
        #expect(sequence == [.strip, .topBar, .strip, .topBar, .strip])
        #expect(!sequence.contains(.messageBar))
    }

    @Test func ringStyleThresholdsClampingAndCopy() {
        #expect(ContextRingStyle.level(for: 0) == .quiet)
        #expect(ContextRingStyle.level(for: 79) == .quiet)
        #expect(ContextRingStyle.level(for: 80) == .warning)
        #expect(ContextRingStyle.level(for: 94) == .warning)
        #expect(ContextRingStyle.level(for: 95) == .critical)
        #expect(ContextRingStyle.level(for: 100) == .critical)
        #expect(ContextRingStyle.level(for: 120) == .critical)

        #expect(ContextRingStyle.clampedPercent(-5) == 0)
        #expect(ContextRingStyle.clampedPercent(42) == 42)
        #expect(ContextRingStyle.clampedPercent(140) == 100)
        #expect(abs(ContextRingStyle.fillFraction(for: 50) - 0.5) < 0.0001)
        #expect(ContextRingStyle.diameter == 15)
        #expect(ContextRingStyle.barButtonSide >= 44)
        #expect(ContextRingStyle.accessibilityLabel(for: 37) == "Context 37 percent used")
        #expect(ContextRingStyle.largeContentTitle(for: 37) == "Context 37%")
    }

    @Test func conversationChatSwapPreventsDepartedAndOverlappingNewChatRaces() {
        let normal = ConversationChatSwap.decide(pageOnScreen: true, currentAfterAwait: "A", fresh: "B")
        #expect(normal == ConversationChatSwap(offScreen: "A", onScreen: "B"))

        // Page disappeared while runtime.newChat() was awaiting: no double teardown, fresh stays off screen.
        let departed = ConversationChatSwap.decide(pageOnScreen: false, currentAfterAwait: "A", fresh: "B")
        #expect(departed == ConversationChatSwap(offScreen: nil, onScreen: nil))

        // Two overlapping New Chat taps: second completion reads the post-await chat ("B") and takes it off screen.
        var current: String? = "A"
        var onScreen: Set<String> = ["A"]
        var offScreenLog: [String] = []
        for fresh in ["B", "C"] {
            let swap = ConversationChatSwap.decide(pageOnScreen: true, currentAfterAwait: current, fresh: fresh)
            if let out = swap.offScreen {
                offScreenLog.append(out)
                onScreen.remove(out)
            }
            if let incoming = swap.onScreen {
                current = incoming
                onScreen.insert(incoming)
            }
        }
        #expect(current == "C")
        #expect(onScreen == ["C"])
        #expect(offScreenLog == ["A", "B"])

        // No prior chat or same-chat identity does not emit a bogus off-screen transition.
        let fromNil = ConversationChatSwap.decide(pageOnScreen: true, currentAfterAwait: nil, fresh: "B")
        #expect(fromNil == ConversationChatSwap(offScreen: nil, onScreen: "B"))

        let same = ConversationChatSwap.decide(pageOnScreen: true, currentAfterAwait: "A", fresh: "A")
        #expect(same == ConversationChatSwap(offScreen: nil, onScreen: "A"))
    }

    @Test func duoStripTrailingGateKeepsTrailingItemsFixedDuringPushAndPopBack() {
        // Horizontal bars (open Duo upright and every non-Duo iPhone) keep today's behavior.
        #expect(DuoStripTrailingGate.showsContextRing(
            barsVertical: false, hasUsage: true, transitionSettled: false, hadUsageAtTransitionStart: false
        ))
        #expect(DuoStripTrailingGate.showsContextRing(
            barsVertical: false, hasUsage: true, transitionSettled: false, hadUsageAtTransitionStart: true
        ))
        #expect(!DuoStripTrailingGate.showsContextRing(
            barsVertical: false, hasUsage: false, transitionSettled: true, hadUsageAtTransitionStart: true
        ))
        #expect(DuoStripTrailingGate.showsContextRing(
            barsVertical: false, hasUsage: true, transitionSettled: true, hadUsageAtTransitionStart: false, disappearTransitionActive: true
        ))

        // Vertical strip, warm chat (usage already present at push/pop start): [ring, More] from frame 0.
        #expect(DuoStripTrailingGate.showsContextRing(
            barsVertical: true, hasUsage: true, transitionSettled: false, hadUsageAtTransitionStart: true
        ))
        #expect(DuoStripTrailingGate.showsContextRing(
            barsVertical: true, hasUsage: true, transitionSettled: true, hadUsageAtTransitionStart: true
        ))
        // Usage dropping mid-push no longer removes the ring frame 0 showed: the set stays fixed both
        // ways while unsettled, and the held ring draws the last known percent.
        #expect(DuoStripTrailingGate.showsContextRing(
            barsVertical: true, hasUsage: false, transitionSettled: false, hadUsageAtTransitionStart: true
        ))
        // With no live percent and no last known percent there is nothing to draw, so it is not held.
        #expect(!DuoStripTrailingGate.showsContextRing(
            barsVertical: true, hasUsage: false, transitionSettled: false, hadUsageAtTransitionStart: true,
            heldPercentKnown: false
        ))
        #expect(DuoStripTrailingGate.showsContextRing(
            barsVertical: true, hasUsage: true, transitionSettled: false, hadUsageAtTransitionStart: true,
            heldPercentKnown: false
        ))
        // Once settled, a cleared usage removes the ring.
        #expect(!DuoStripTrailingGate.showsContextRing(
            barsVertical: true, hasUsage: false, transitionSettled: true, hadUsageAtTransitionStart: true
        ))

        // Vertical strip, composed/cold chat (no usage at start): stays [More] even if usage lands mid-push,
        // then joins once the transition settles.
        #expect(!DuoStripTrailingGate.showsContextRing(
            barsVertical: true, hasUsage: false, transitionSettled: false, hadUsageAtTransitionStart: false
        ))
        #expect(!DuoStripTrailingGate.showsContextRing(
            barsVertical: true, hasUsage: true, transitionSettled: false, hadUsageAtTransitionStart: false
        ))
        #expect(DuoStripTrailingGate.showsContextRing(
            barsVertical: true, hasUsage: true, transitionSettled: true, hadUsageAtTransitionStart: false
        ))

        // Vertical strip, in-flight disappear transition (interactive swipe-back): trailing set stays fixed.
        #expect(!DuoStripTrailingGate.showsContextRing(
            barsVertical: true, hasUsage: true, transitionSettled: true, hadUsageAtTransitionStart: false, disappearTransitionActive: true
        ))
        #expect(DuoStripTrailingGate.showsContextRing(
            barsVertical: true, hasUsage: true, transitionSettled: true, hadUsageAtTransitionStart: true, disappearTransitionActive: true
        ))
        #expect(DuoStripTrailingGate.showsContextRing(
            barsVertical: true, hasUsage: false, transitionSettled: true, hadUsageAtTransitionStart: true, disappearTransitionActive: true
        ))
    }

    @Test func duoStripKnownUsageKeepsTheLastPercentThroughAUsageGap() {
        var known = DuoStripTrailingGate.KnownUsage()
        #expect(!known.hasUsage)
        #expect(known.lastPercent == nil)
        known.record(percent: 42)
        #expect(known.hasUsage)
        #expect(known.lastPercent == 42)
        known.record(percent: nil)
        #expect(!known.hasUsage)
        #expect(known.lastPercent == 42)
        known.record(percent: 57)
        #expect(known.hasUsage)
        #expect(known.lastPercent == 57)
        // A chat never seen with a percent has none to hold.
        var never = DuoStripTrailingGate.KnownUsage()
        never.record(percent: nil)
        #expect(!never.hasUsage)
        #expect(never.lastPercent == nil)
    }

    @Test func duoStripKnownUsageKeysFollowTheRouteForFrameZeroAndTheDrawnChatForTheHeldPercent() {
        let both = DuoStripTrailingGate.knownUsageKeys(routeStoredID: "route", drawnStoredID: "drawn")
        #expect(both.frameZero == "route")
        #expect(both.heldPercent == "drawn")
        // No drawn chat: the held percent has no key, and never falls back to the route's.
        let noDrawn = DuoStripTrailingGate.knownUsageKeys(routeStoredID: "route", drawnStoredID: nil)
        #expect(noDrawn.frameZero == "route")
        #expect(noDrawn.heldPercent == nil)
        // An empty stored id (a chat not yet saved) has no key either way.
        let empty = DuoStripTrailingGate.knownUsageKeys(routeStoredID: "", drawnStoredID: "")
        #expect(empty.frameZero == nil)
        #expect(empty.heldPercent == nil)
        let noRoute = DuoStripTrailingGate.knownUsageKeys(routeStoredID: nil, drawnStoredID: "drawn")
        #expect(noRoute.frameZero == nil)
        #expect(noRoute.heldPercent == "drawn")
    }

    @Test func duoStripTransitionStateSettlesOnlyAfterCompletionAndHandlesCancelledSwipeAndPopBack() {
        // 1. Animated push (coordinator completes before viewDidAppear): never settles mid-push.
        var pushA = DuoStripTrailingGate.TransitionState()
        #expect(!pushA.settled)
        let result1 = pushA.settleIfReady(hasActiveCoordinator: false, isTopInStack: true, hasWindow: true)
        #expect(!result1)
        pushA.willAppear(hasScheduledCoordinator: true)
        #expect(!pushA.settled)
        let result2 = pushA.settleIfReady(hasActiveCoordinator: true, isTopInStack: true, hasWindow: true)
        #expect(!result2)
        let result3 = pushA.settleIfReady(hasActiveCoordinator: false, isTopInStack: true, hasWindow: true)
        #expect(!result3)
        pushA.appearanceCoordinatorCompleted(cancelled: false)
        let result4 = pushA.settleIfReady(hasActiveCoordinator: false, isTopInStack: true, hasWindow: true)
        #expect(!result4)
        pushA.didAppear()
        let result5 = pushA.settleIfReady(hasActiveCoordinator: true, isTopInStack: true, hasWindow: true)
        #expect(!result5)
        let result6 = pushA.settleIfReady(hasActiveCoordinator: false, isTopInStack: false, hasWindow: true)
        #expect(!result6)
        let result7 = pushA.settleIfReady(hasActiveCoordinator: false, isTopInStack: true, hasWindow: false)
        #expect(!result7)
        let result8 = pushA.settleIfReady(hasActiveCoordinator: false, isTopInStack: true, hasWindow: true)
        #expect(result8)
        #expect(pushA.settled)
        let result9 = pushA.settleIfReady(hasActiveCoordinator: false, isTopInStack: true, hasWindow: true)
        #expect(!result9)

        // 2. Animated push (viewDidAppear before coordinator completion): still waits for coordinator.
        var pushB = DuoStripTrailingGate.TransitionState()
        pushB.willAppear(hasScheduledCoordinator: true)
        pushB.didAppear()
        let result10 = pushB.settleIfReady(hasActiveCoordinator: false, isTopInStack: true, hasWindow: true)
        #expect(!result10)
        pushB.appearanceCoordinatorCompleted(cancelled: false)
        let result11 = pushB.settleIfReady(hasActiveCoordinator: false, isTopInStack: true, hasWindow: true)
        #expect(result11)
        #expect(pushB.settled)

        // 3. Non-animated appearance (no coordinator): never settles in willAppear, settles after didAppear.
        var nonAnimated = DuoStripTrailingGate.TransitionState()
        nonAnimated.willAppear(hasScheduledCoordinator: false)
        let result12 = nonAnimated.settleIfReady(hasActiveCoordinator: false, isTopInStack: true, hasWindow: true)
        #expect(!result12)
        nonAnimated.didAppear()
        let result13 = nonAnimated.settleIfReady(hasActiveCoordinator: false, isTopInStack: true, hasWindow: true)
        #expect(result13)

        // 4. Another view pushed over this chat -> covered reset -> canceled swipe-back -> completed pop-back.
        // Modal/tab cover keeps settled true; in-flight transition keeps settled true.
        let result14 = pushA.didDisappear(stillInStack: true, isTopInStack: true, hasActiveCoordinator: false)
        #expect(!result14)
        #expect(pushA.settled)
        let result15 = pushA.didDisappear(stillInStack: true, isTopInStack: false, hasActiveCoordinator: true)
        #expect(!result15)
        #expect(pushA.settled)
        // Finished push of another controller over this chat resets settled for the future pop back.
        let result16 = pushA.didDisappear(stillInStack: true, isTopInStack: false, hasActiveCoordinator: false)
        #expect(result16)
        #expect(!pushA.settled)

        // Canceled interactive swipe-back toward this chat never flips settled.
        pushA.willAppear(hasScheduledCoordinator: true)
        pushA.appearanceCoordinatorCompleted(cancelled: true)
        #expect(!pushA.settled)
        let result17 = pushA.settleIfReady(hasActiveCoordinator: false, isTopInStack: false, hasWindow: true)
        #expect(!result17)
        let result18 = pushA.settleIfReady(hasActiveCoordinator: false, isTopInStack: true, hasWindow: true)
        #expect(!result18)

        // Completed pop-back into this chat stays unsettled during the pop, then settles once done.
        pushA.willAppear(hasScheduledCoordinator: true)
        let result19 = pushA.settleIfReady(hasActiveCoordinator: true, isTopInStack: true, hasWindow: true)
        #expect(!result19)
        pushA.appearanceCoordinatorCompleted(cancelled: false)
        pushA.didAppear()
        let result20 = pushA.settleIfReady(hasActiveCoordinator: false, isTopInStack: true, hasWindow: true)
        #expect(result20)
        #expect(pushA.settled)

        // Popping this chat off the stack does not emit a reset callback.
        let result21 = pushA.didDisappear(stillInStack: false, isTopInStack: false, hasActiveCoordinator: false)
        #expect(!result21)
    }

    @Test func duoStripVerticalUsageStateDefersMidPushAndPreservesLatestAtSettle() {
        // 1. Composed/cold chat: no usage at frame 0 or transition start; usage lands mid-push ->
        //    no refresh mid-push, trailing stays [More], and settle redraw immediately uses latestHasUsage.
        var cold = DuoStripTrailingGate.VerticalUsageState()
        let coldFrame0 = cold.showsContextRingInBody(settled: false, cachedKnownHasUsage: nil)
        #expect(!coldFrame0)
        cold.recordTransitionStart(hasUsage: false)
        let coldMidPushBump = cold.recordObservedUsage(hasUsage: true, barsVertical: true, settled: false)
        #expect(!coldMidPushBump)
        let coldDuringPush = cold.showsContextRingInBody(settled: false, cachedKnownHasUsage: nil)
        #expect(!coldDuringPush)
        // Even if settlement passes currentHasUsage: nil, the mid-push latestHasUsage drives settle.
        cold.noteSettlementChanged(settled: true, currentHasUsage: nil)
        let coldAtSettle = cold.showsContextRingInBody(settled: true, cachedKnownHasUsage: nil)
        #expect(coldAtSettle)
        // Same hasUsage after settle (e.g. 9% -> 12%) does not bump refresh token.
        let coldPercentTickBump = cold.recordObservedUsage(hasUsage: true, barsVertical: true, settled: true)
        #expect(!coldPercentTickBump)
        // Usage clearing after settle bumps refresh token and hides the ring.
        let coldClearedBump = cold.recordObservedUsage(hasUsage: false, barsVertical: true, settled: true)
        #expect(coldClearedBump)
        let coldAfterClear = cold.showsContextRingInBody(settled: true, cachedKnownHasUsage: nil)
        #expect(!coldAfterClear)

        // 2. Warm chat: cached known usage lets frame 0 mount [ring, More] before viewWillAppear,
        //    and mid-push usage updates never bump refresh token.
        var warm = DuoStripTrailingGate.VerticalUsageState()
        let warmFrame0 = warm.showsContextRingInBody(settled: false, cachedKnownHasUsage: true)
        #expect(warmFrame0)
        warm.recordTransitionStart(hasUsage: true)
        let warmMidPushBump = warm.recordObservedUsage(hasUsage: true, barsVertical: true, settled: false)
        #expect(!warmMidPushBump)
        warm.noteSettlementChanged(settled: true, currentHasUsage: true)
        let warmAtSettle = warm.showsContextRingInBody(settled: true, cachedKnownHasUsage: true)
        #expect(warmAtSettle)

        // 3. Uncached warm chat: frame 0 latches [More] and holds it fixed through the push even
        //    after viewWillAppear records live usage, then adds the ring at settle.
        var uncachedWarm = DuoStripTrailingGate.VerticalUsageState()
        let uncachedFrame0 = uncachedWarm.showsContextRingInBody(settled: false, cachedKnownHasUsage: nil)
        #expect(!uncachedFrame0)
        uncachedWarm.recordTransitionStart(hasUsage: true)
        let uncachedMidPush = uncachedWarm.showsContextRingInBody(settled: false, cachedKnownHasUsage: nil)
        #expect(!uncachedMidPush)
        uncachedWarm.noteSettlementChanged(settled: true, currentHasUsage: nil)
        let uncachedAtSettle = uncachedWarm.showsContextRingInBody(settled: true, cachedKnownHasUsage: nil)
        #expect(uncachedAtSettle)

        // 4. Canceled interactive disappear swipe defers usage arrival until swipe completes cancel.
        var swipe = DuoStripTrailingGate.VerticalUsageState()
        swipe.recordTransitionStart(hasUsage: false)
        swipe.noteSettlementChanged(settled: true, currentHasUsage: false)
        let swipeSettledBefore = swipe.showsContextRingInBody(settled: true, cachedKnownHasUsage: nil)
        #expect(!swipeSettledBefore)
        swipe.disappearTransitionActive = true
        let swipeMidBump = swipe.recordObservedUsage(hasUsage: true, barsVertical: true, settled: true)
        #expect(!swipeMidBump)
        let swipeDuringDisappear = swipe.showsContextRingInBody(settled: true, cachedKnownHasUsage: nil)
        #expect(!swipeDuringDisappear)
        swipe.disappearTransitionActive = false
        let swipeNeedsRefresh = swipe.consumeCancelledDisappearRefresh(currentHasUsage: nil)
        #expect(swipeNeedsRefresh)
        let swipeAfterCancel = swipe.showsContextRingInBody(settled: true, cachedKnownHasUsage: nil)
        #expect(swipeAfterCancel)

        // 5. Horizontal bars never bump the vertical-strip refresh token.
        var horiz = DuoStripTrailingGate.VerticalUsageState()
        let horizBump = horiz.recordObservedUsage(hasUsage: true, barsVertical: false, settled: true)
        #expect(!horizBump)

        // 6. Warm chat whose usage drops mid-push: frame 0 mounted [ring, More], and the ring stays
        //    through the push (the cache now reads no usage, but the frame-0 decision stands), then
        //    the settle catches up and removes it.
        var drop = DuoStripTrailingGate.VerticalUsageState()
        let dropFrame0 = drop.showsContextRingInBody(settled: false, cachedKnownHasUsage: true)
        #expect(dropFrame0)
        drop.recordTransitionStart(hasUsage: true)
        let dropMidPushBump = drop.recordObservedUsage(hasUsage: false, barsVertical: true, settled: false)
        #expect(!dropMidPushBump)
        let dropDuringPush = drop.showsContextRingInBody(settled: false, cachedKnownHasUsage: false)
        #expect(dropDuringPush)
        // With no last known percent to draw, the ring is not held.
        var dropNoPercent = drop
        let dropNoPercentDuringPush = dropNoPercent.showsContextRingInBody(
            settled: false, cachedKnownHasUsage: false, heldPercentKnown: false
        )
        #expect(!dropNoPercentDuringPush)
        drop.noteSettlementChanged(settled: true, currentHasUsage: false)
        let dropAtSettle = drop.showsContextRingInBody(settled: true, cachedKnownHasUsage: false)
        #expect(!dropAtSettle)

        // 7. Held ring during a disappear transition: usage clears mid-swipe, the ring stays while
        //    the swipe is in flight, and a canceled swipe catches up and removes it.
        var held = DuoStripTrailingGate.VerticalUsageState()
        held.recordTransitionStart(hasUsage: true)
        held.noteSettlementChanged(settled: true, currentHasUsage: true)
        let heldSettledBefore = held.showsContextRingInBody(settled: true, cachedKnownHasUsage: true)
        #expect(heldSettledBefore)
        held.disappearTransitionActive = true
        let heldMidBump = held.recordObservedUsage(hasUsage: false, barsVertical: true, settled: true)
        #expect(!heldMidBump)
        let heldDuringDisappear = held.showsContextRingInBody(settled: true, cachedKnownHasUsage: false)
        #expect(heldDuringDisappear)
        held.disappearTransitionActive = false
        let heldNeedsRefresh = held.consumeCancelledDisappearRefresh(currentHasUsage: false)
        #expect(heldNeedsRefresh)
        let heldAfterCancel = held.showsContextRingInBody(settled: true, cachedKnownHasUsage: false)
        #expect(!heldAfterCancel)
    }

    @Test func presentationUsesPopoverOnlyWhenAnchoredOnWideOrMac() {
        #expect(ContextPanelLayout.usePopover(asPopover: true, horizontalCompact: false, verticalCompact: false, isMac: false))
        #expect(ContextPanelLayout.usePopover(asPopover: true, horizontalCompact: true, verticalCompact: true, isMac: true))
        #expect(!ContextPanelLayout.usePopover(asPopover: true, horizontalCompact: true, verticalCompact: false, isMac: false))
        #expect(!ContextPanelLayout.usePopover(asPopover: true, horizontalCompact: false, verticalCompact: true, isMac: false))
        #expect(!ContextPanelLayout.usePopover(asPopover: false, horizontalCompact: false, verticalCompact: false, isMac: false))
        #expect(!ContextPanelLayout.usePopover(asPopover: false, horizontalCompact: false, verticalCompact: false, isMac: true))
    }

    @Test func barSegmentsExcludeFreeAndZeroAndClampOverflow() {
        let categories = [
            ContextCategory(id: "system", label: "System prompt", tokens: 5_000),
            ContextCategory(id: "tools", label: "Tools", tokens: 0),
            ContextCategory(id: "conversation", label: "Conversation", tokens: 15_000),
            ContextCategory(id: "free", label: "Free", tokens: 80_000),
        ]
        let segments = ContextPanelLayout.barSegments(from: categories, contextMax: 100_000)
        #expect(segments.map(\.id) == ["system", "conversation"])
        #expect(abs(segments[0].share - 0.05) < 0.0001)
        #expect(abs(segments[1].share - 0.15) < 0.0001)

        let overflow = ContextPanelLayout.barSegments(from: [
            ContextCategory(id: "system", label: "System prompt", tokens: 60_000),
            ContextCategory(id: "conversation", label: "Conversation", tokens: 60_000),
        ], contextMax: 100_000)
        let totalShare = overflow.reduce(CGFloat(0)) { $0 + $1.share }
        #expect(abs(totalShare - 1.0) < 0.0001)
        #expect(ContextPanelLayout.barSegments(from: [ContextCategory(id: "free", label: "Free", tokens: 100)], contextMax: 100).isEmpty)
    }

    @Test func summaryFallsBackToUsageUntilBreakdownLoads() {
        let usage = Usage(model: "demo/model", contextUsed: 18_400, contextMax: 200_000, contextPercent: 9, contextEstimated: true)
        let beforeLoad = ContextPanelLayout.summary(breakdown: nil, usage: usage, fallbackModel: "fallback/model")
        #expect(beforeLoad == ContextPanelLayout.Summary(used: 18_400, maximum: 200_000, percent: 9, model: "demo/model", estimated: true))

        let breakdown = ContextBreakdown(categories: [], contextMax: 200_000, contextPercent: 12, contextUsed: 24_000, model: "demo/model-v2")
        let afterLoad = ContextPanelLayout.summary(breakdown: breakdown, usage: usage, fallbackModel: "fallback/model")
        #expect(afterLoad == ContextPanelLayout.Summary(used: 24_000, maximum: 200_000, percent: 12, model: "demo/model-v2", estimated: true))

        #expect(ContextPanelLayout.summary(breakdown: nil, usage: nil, fallbackModel: "") == nil)
    }

    @Test func heightsClampToPopoverAndSheetBounds() {
        #expect(ContextPanelLayout.popoverHeight(forContent: 120) == ContextPanelLayout.minPopoverHeight)
        #expect(ContextPanelLayout.popoverHeight(forContent: 360) == 360)
        #expect(ContextPanelLayout.popoverHeight(forContent: 900) == ContextPanelLayout.maxPopoverHeight)
        #expect(ContextPanelLayout.popoverHeight(forContent: 900, accessibilityType: true) == ContextPanelLayout.maxAccessibilityPopoverHeight)
        #expect(ContextPanelLayout.sheetHeight(forContent: 120) == ContextPanelLayout.minSheetHeight)
        #expect(ContextPanelLayout.sheetHeight(forContent: 420) == 420)
        #expect(ContextPanelLayout.sheetHeight(forContent: 900) == ContextPanelLayout.maxSheetHeight)
    }

    @Test func popoverWidensAtAccessibilityTextSizes() {
        #expect(ContextPanelLayout.popoverWidth(accessibilityType: false) == ContextPanelLayout.standardPopoverWidth)
        #expect(ContextPanelLayout.popoverWidth(accessibilityType: true) == ContextPanelLayout.accessibilityPopoverWidth)
        #expect(ContextPanelLayout.accessibilityPopoverWidth > ContextPanelLayout.standardPopoverWidth)
    }

    @Test func sheetChromeTapSideClears44PointsUnderFloatingSheetScale() {
        #expect(ContextPanelLayout.sheetChromeTapSide >= 44)
        #expect(ContextPanelLayout.sheetChromeTapSide * (386.0 / 402.0) >= 44)
        #expect(ContextPanelLayout.sheetChromeTapSide * (359.0 / 375.0) >= 44)
    }

    @Test func ringPercentIsAbsentWhenUsageIsMissingAndPresentWhenPopulated() {
        let missing: Usage? = nil
        #expect(missing?.computedContextPercent == nil)

        let empty = Usage(model: nil, contextUsed: nil, contextMax: nil, contextPercent: nil, contextEstimated: nil)
        #expect(empty.computedContextPercent == nil)

        let populated = Usage(model: "demo/assistant", contextUsed: 18_400, contextMax: 200_000, contextPercent: 9, contextEstimated: false)
        #expect(populated.computedContextPercent == 9)
    }

    #if os(iOS)
    @MainActor @Test func duoContextButtonDrawsTheHeldPercentInItsImageSpokenLabelAndLargeContentTitle() {
        let held = 42
        let drawn = DuoContextToolbarButton.drawnPercent(live: nil, held: held)
        #expect(drawn == held)
        // The body builds all three from the drawn percent; each must carry the held percent, not 0.
        #expect(ContextRingStyle.accessibilityLabel(for: drawn) == "Context 42 percent used")
        #expect(ContextRingStyle.largeContentTitle(for: drawn) == "Context 42%")
        for scheme in [ColorScheme.light, .dark] {
            for highContrast in [false, true] {
                let isDark = scheme == .dark
                let image = ContextRingImage.image(percent: drawn, scheme: scheme, highContrast: highContrast)
                let atHeld = ContextRingImage.render(percent: held, isDark: isDark, highContrast: highContrast)
                let atZero = ContextRingImage.render(percent: 0, isDark: isDark, highContrast: highContrast)
                #expect(image.pngData() != nil)
                #expect(image.pngData() == atHeld.pngData())
                #expect(image.pngData() != atZero.pngData())
            }
        }
    }

    @Test func duoContextButtonDrawsTheLivePercentOverTheHeldPercent() {
        #expect(DuoContextToolbarButton.drawnPercent(live: 9, held: 42) == 9)
        #expect(DuoContextToolbarButton.drawnPercent(live: 0, held: 42) == 0)
        #expect(DuoContextToolbarButton.drawnPercent(live: 57, held: nil) == 57)
    }

    @Test func duoContextButtonDrawsZeroWithNoLiveOrHeldPercent() {
        #expect(DuoContextToolbarButton.drawnPercent(live: nil, held: nil) == 0)
    }

    @MainActor @Test func stripRingImageRendersOriginalCanvasForAllThresholds() {
        for pct in [0, 9, 80, 95, 100] {
            for isDark in [false, true] {
                let img = ContextRingImage.render(percent: pct, isDark: isDark)
                #expect(img.renderingMode == .alwaysOriginal)
                #expect(img.size == ContextRingImage.canvasSize)
            }
        }
    }

    @MainActor @Test func highContrastThresholdColorsMeetWCAGAAOnLightCardFill() {
        func relativeLuminance(_ color: UIColor) -> CGFloat {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.getRed(&r, green: &g, blue: &b, alpha: &a)
            func linear(_ c: CGFloat) -> CGFloat {
                c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }
        let lightHigh = UITraitCollection(mutations: { traits in
            traits.userInterfaceStyle = .light
            traits.accessibilityContrast = .high
        })
        for base in [UIColor.systemOrange, UIColor.systemRed] {
            let resolved = base.resolvedColor(with: lightHigh)
            let contrastOnWhite = 1.05 / (relativeLuminance(resolved) + 0.05)
            #expect(contrastOnWhite >= 4.5)
        }
    }
    #endif
}
