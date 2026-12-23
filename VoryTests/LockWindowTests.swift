#if os(iOS)
import Testing
import UIKit
@testable import Vory

/// The lock's window over the app's (`LockWindow`): where it stands by the lock's two questions, and who has the keys. On
/// windows of the test's own, with a plain page in the lock's.
@MainActor @Suite(.serialized) struct LockWindowTests {
    /// What VoiceOver was told, and how the two windows stood at that moment.
    @MainActor private final class Notices {
        struct Notice {
            let field: UIView?
            let pagesAreHidden, lockIsHidden, lockHasKeys: Bool
        }

        weak var pages: UIWindow?
        weak var lock: LockWindow?
        private(set) var all: [Notice] = []

        func note(_ field: UIView?) {
            all.append(Notice(field: field, pagesAreHidden: pages?.accessibilityElementsHidden == true,
                              lockIsHidden: lock?.window?.accessibilityElementsHidden != false, lockHasKeys: lock?.window?.isKeyWindow == true))
        }
    }

    /// Stands in for the app's window: a page with two fields, the first with the keys.
    @MainActor private final class Pages {
        @MainActor final class Count { var value = 0 }

        let notices = Notices()
        let window: UIWindow
        let page = UIViewController()
        let field = UITextField(), other = UITextField()
        let lock: LockWindow
        private let count: Count
        private let previousKey: UIWindow?

        /// How many pages the lock's window was given.
        var made: Int { count.value }

        init() throws {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let count = Count()
            self.count = count
            previousKey = scene.windows.first(where: \.isKeyWindow)
            window = UIWindow(windowScene: scene)
            let notices = self.notices
            lock = LockWindow(page: { count.value += 1; return UIViewController() }, tell: { notices.note($0) })
            notices.pages = window
            notices.lock = lock
            window.rootViewController = page
            window.makeKeyAndVisible()
            for (place, field) in [field, other].enumerated() {
                field.frame = CGRect(x: 20, y: 100 + 60 * place, width: 200, height: 40)
                page.view.addSubview(field)
            }
            field.text = "a quick check"
            lock.stand(over: window)
            let ready = field.becomeFirstResponder() && window.isKeyWindow
            if !ready { close() }
            try #require(ready, "the field hasn't the keys, so there's nothing to judge")
        }

        func close() {
            lock.stand(over: nil)
            page.dismiss(animated: false)
            window.endEditing(true)
            window.isHidden = true
            previousKey?.makeKey()
        }
    }

    private struct NeverCame: Error, CustomStringConvertible { let description: String }

    private func withPages(_ body: @MainActor (Pages) async throws -> Void) async throws {
        let pages = try Pages()
        defer { pages.close() }
        try await body(pages)
    }

    private func until(_ what: String, _ there: () -> Bool) async throws {
        for _ in 0..<100 {
            if there() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw NeverCame(description: "never came: \(what)")
    }

    @Test func itsPlaceByTheLocksTwoQuestions() {
        #expect(LockWindow.Place(isLocked: false, isCovered: false) == .away)
        #expect(LockWindow.Place(isLocked: false, isCovered: true) == .over)
        #expect(LockWindow.Place(isLocked: true, isCovered: true) == .inFront)
        #expect(LockWindow.Place(isLocked: true, isCovered: false) == .inFront)
    }

    @Test func withNothingToCoverThereIsNone() async throws {
        try await withPages { pages in
            pages.lock.go(to: .away)
            #expect(pages.lock.window == nil && pages.made == 0 && pages.window.isKeyWindow && pages.field.isFirstResponder)
        }
    }

    @Test func coveredItStandsOverAllAndTakesNothing() async throws {
        try await withPages { pages in
            pages.lock.go(to: .over)
            let window = try #require(pages.lock.window)
            #expect(!window.isHidden && window.alpha == 1 && window.windowLevel.rawValue > UIWindow.Level.alert.rawValue)
            #expect(window.bounds.size == pages.window.bounds.size)
            #expect(!window.isKeyWindow && pages.window.isKeyWindow && pages.field.isFirstResponder)
            #expect(!pages.window.accessibilityElementsHidden)
        }
    }

    @Test func lockedItHasTheKeysAndThePagesAreQuiet() async throws {
        try await withPages { pages in
            pages.lock.go(to: .inFront)
            let window = try #require(pages.lock.window)
            #expect(!window.isHidden && window.windowLevel.rawValue > UIWindow.Level.alert.rawValue)
            #expect(window.isKeyWindow && window.isFirstResponder && !pages.window.isKeyWindow)
            #expect(pages.window.accessibilityElementsHidden && !window.accessibilityElementsHidden)
            #expect(pages.field.text == "a quick check")
        }
    }

    @Test func openedTheKeysGoBackToTheirField() async throws {
        try await withPages { pages in
            pages.lock.go(to: .over)
            pages.lock.go(to: .inFront)
            try #require(pages.lock.window?.isKeyWindow == true, "the lock hasn't the keys, so nothing goes back")
            pages.lock.go(to: .away)
            #expect(pages.window.isKeyWindow && pages.field.isFirstResponder && pages.field.text == "a quick check")
            #expect(!pages.window.accessibilityElementsHidden)
            try await until("the lock's window gone") { pages.lock.window == nil }
        }
    }

    /// Back within the five seconds: over the pages, and away again.
    @Test func withinFiveSecondsTheKeysNeverMove() async throws {
        try await withPages { pages in
            pages.lock.go(to: .over)
            let window = try #require(pages.lock.window)
            #expect(!window.isHidden && !window.isKeyWindow && !window.isFirstResponder)
            #expect(pages.window.isKeyWindow && pages.field.isFirstResponder)
            pages.lock.go(to: .away)
            #expect(pages.window.isKeyWindow && pages.field.isFirstResponder)
            try await until("the lock's window gone") { pages.lock.window == nil }
            #expect(pages.window.isKeyWindow && pages.field.isFirstResponder)
            #expect(pages.notices.all.isEmpty, "VoiceOver was told of a trip that never locked")
        }
    }

    /// The answer comes as the app has gone already: the pages stay out of sight, and the keys are theirs again.
    @Test func openedOutOfSightItStaysOver() async throws {
        try await withPages { pages in
            pages.lock.go(to: .inFront)
            let window = try #require(pages.lock.window)
            try #require(window.isKeyWindow && pages.window.accessibilityElementsHidden, "the lock was never in front")
            pages.lock.go(to: .over)
            #expect(pages.lock.window === window && !window.isHidden && window.alpha == 1 && !window.isKeyWindow)
            #expect(pages.window.isKeyWindow && pages.field.isFirstResponder && !pages.window.accessibilityElementsHidden)
        }
    }

    /// Something makes the app's window the key one under the lock, and no field asks.
    @Test func theAppsWindowMadeKeyGivesTheKeysBack() async throws {
        try await withPages { pages in
            pages.lock.go(to: .inFront)
            let window = try #require(pages.lock.window)
            pages.window.makeKey()
            try #require(pages.window.isKeyWindow && !window.isKeyWindow, "the app's window didn't become the key one")
            try await until("the keys back at the lock") { window.isKeyWindow }
            #expect(window.isFirstResponder && pages.window.accessibilityElementsHidden)
        }
    }

    /// A chat opened by a notification, say, whose field takes the cursor by itself.
    @Test func aFieldThatAsksUnderTheLockHasTheKeysOnceItIsOpen() async throws {
        try await withPages { pages in
            pages.lock.go(to: .inFront)
            let window = try #require(pages.lock.window)
            pages.window.makeKey()
            try #require(pages.other.becomeFirstResponder(), "the second field can't ask for the keys")
            try await until("the keys back at the lock") { window.isKeyWindow && !pages.other.isFirstResponder }
            pages.lock.go(to: .away)
            #expect(pages.window.isKeyWindow && pages.other.isFirstResponder)
        }
    }

    @Test func aSheetStaysWithItsFieldAndItsWords() async throws {
        try await withPages { pages in
            let sheet = UIViewController(), field = UITextField(frame: CGRect(x: 20, y: 80, width: 200, height: 40))
            sheet.view.addSubview(field)
            field.text = "Finch"
            pages.page.present(sheet, animated: false)
            try await until("the sheet") { field.window === pages.window && !sheet.isBeingPresented }
            try #require(field.becomeFirstResponder(), "the sheet's field hasn't the keys")

            pages.lock.go(to: .inFront)
            let window = try #require(pages.lock.window)
            #expect(window.isKeyWindow && window.windowLevel.rawValue > pages.window.windowLevel.rawValue)
            pages.lock.go(to: .away)
            #expect(pages.page.presentedViewController === sheet && !sheet.isBeingDismissed)
            #expect(pages.window.isKeyWindow && field.isFirstResponder && field.text == "Finch")
        }
    }

    @Test func leftAgainAsItFadesItIsAllThereAtOnce() async throws {
        try await withPages { pages in
            pages.lock.go(to: .inFront)
            let window = try #require(pages.lock.window)
            pages.lock.go(to: .away)
            #expect(window.accessibilityElementsHidden, "VoiceOver still finds the lock as it fades")
            pages.lock.go(to: .over)
            #expect(pages.lock.window === window && !window.isHidden && window.alpha == 1)
            #expect(window.isUserInteractionEnabled && !window.accessibilityElementsHidden && (window.layer.animationKeys() ?? []).isEmpty)
            try await Task.sleep(for: .milliseconds(600))
            #expect(pages.lock.window === window && !window.isHidden && window.alpha == 1)
        }
    }

    /// Once as the lock has the keys and the pages are quiet, however often it has to take them again.
    @Test func voiceOverIsToldOnceTheLockIsInFront() async throws {
        try await withPages { pages in
            pages.lock.go(to: .over)
            #expect(pages.notices.all.isEmpty)
            pages.lock.go(to: .inFront)
            let notice = try #require(pages.notices.all.first)
            #expect(notice.field == nil && notice.pagesAreHidden && !notice.lockIsHidden && notice.lockHasKeys)
            pages.window.makeKey()
            try await until("the keys back at the lock") { pages.lock.window?.isKeyWindow == true }
            #expect(pages.notices.all.count == 1)
        }
    }

    /// Once as the app is opened: the pages are back, the lock is out of reach, and it's sent to the field with the keys.
    @Test(arguments: [true, false]) func voiceOverIsToldOnceItIsOpen(_ withAField: Bool) async throws {
        try await withPages { pages in
            if !withAField { pages.window.endEditing(true) }
            try #require(pages.field.isFirstResponder == withAField)
            pages.lock.go(to: .inFront)
            pages.lock.go(to: .away)
            try #require(pages.notices.all.count == 2, "VoiceOver was told \(pages.notices.all.count) times")
            let notice = pages.notices.all[1]
            let field: UIView? = withAField ? pages.field : nil
            #expect(notice.field === field)
            #expect(!notice.pagesAreHidden && notice.lockIsHidden && !notice.lockHasKeys)

            // Left again at once and back within the five seconds: that trip never locked.
            pages.lock.go(to: .over)
            pages.lock.go(to: .away)
            try await until("the lock's window gone") { pages.lock.window == nil }
            #expect(pages.notices.all.count == 2)
        }
    }

    /// Opened out of sight, the pages are told of as they're seen again, and not before.
    @Test func openedOutOfSightVoiceOverIsToldOnTheWayBack() async throws {
        try await withPages { pages in
            pages.lock.go(to: .inFront)
            pages.lock.go(to: .over)
            #expect(pages.notices.all.count == 1)
            pages.lock.go(to: .away)
            try #require(pages.notices.all.count == 2, "VoiceOver was told \(pages.notices.all.count) times")
            let notice = pages.notices.all[1]
            #expect(notice.field === pages.field && !notice.pagesAreHidden && notice.lockIsHidden)
        }
    }

    /// Its page puts the question as it comes, so each time has one of its own, and one time has only one.
    @Test func eachTimeHasOnePage() async throws {
        try await withPages { pages in
            pages.lock.go(to: .over)
            pages.lock.go(to: .inFront)
            #expect(pages.made == 1)
            pages.lock.go(to: .away)
            try await until("the lock's window gone") { pages.lock.window == nil }
            pages.lock.go(to: .inFront)
            #expect(pages.made == 2)
        }
    }

    /// A launch with the lock on: it knows its place before the pages have a window.
    @Test func itIsThereAsThePagesComeIntoTheirWindow() async throws {
        try await withPages { pages in
            let lock = LockWindow(page: { UIViewController() }, tell: { _ in })
            lock.go(to: .inFront)
            #expect(lock.window == nil)
            lock.stand(over: pages.window)
            #expect(lock.window?.isHidden == false && lock.window?.isKeyWindow == true && pages.window.accessibilityElementsHidden)
            lock.stand(over: nil)
            #expect(lock.window == nil && pages.window.isKeyWindow && !pages.window.accessibilityElementsHidden)
        }
    }

    /// A field that asked under the lock keeps the keys it got back as the pages left: nothing takes them a turn later.
    @Test func thePagesLeavingLeaveTheirFieldTheKeys() async throws {
        try await withPages { pages in
            pages.lock.go(to: .inFront)
            let window = try #require(pages.lock.window)
            pages.window.makeKey()
            try #require(pages.other.becomeFirstResponder(), "the second field can't ask for the keys")
            try await until("the second field without the keys") { window.isKeyWindow && !pages.other.isFirstResponder }
            pages.lock.stand(over: nil)
            try #require(pages.other.isFirstResponder, "the second field didn't get the keys back")
            try await Task.sleep(for: .milliseconds(200))
            #expect(pages.other.isFirstResponder && pages.window.isKeyWindow && pages.lock.window == nil)
        }
    }

    /// The app's views made anew while it's locked: the next lock is there before the last one goes.
    @Test func theLastLockGoingLeavesThePagesQuietUnderTheNext() async throws {
        try await withPages { pages in
            pages.lock.go(to: .inFront)
            let next = LockWindow(page: { UIViewController() }, tell: { _ in })
            defer { next.stand(over: nil) }
            next.go(to: .inFront)
            next.stand(over: pages.window)
            let window = try #require(next.window)
            pages.lock.stand(over: nil)
            #expect(pages.lock.window == nil)
            try await until("the pages quiet under the next lock") { window.isKeyWindow && pages.window.accessibilityElementsHidden }
        }
    }

    /// The app's window has lost its scene: the lock's still goes.
    @Test func withoutASceneItStillGoes() async throws {
        try await withPages { pages in
            let lock = LockWindow(page: { UIViewController() }, tell: { _ in })
            defer { lock.stand(over: nil) }
            let own = UIWindow(windowScene: try #require(pages.window.windowScene))
            lock.stand(over: own)
            lock.go(to: .over)
            try #require(lock.window != nil, "the lock isn't over the window")
            own.windowScene = nil
            lock.go(to: .away)
            try await until("the lock's window gone") { lock.window == nil }
            #expect(own.windowScene == nil)
        }
    }

    /// The app's window is gone before its views say so: the lock's goes as they do.
    @Test func theAppsWindowGoneItGoesToo() async throws {
        try await withPages { pages in
            let lock = LockWindow(page: { UIViewController() }, tell: { _ in })
            let scene = try #require(pages.window.windowScene)
            weak var gone: UIWindow?
            autoreleasepool {
                let own = UIWindow(windowScene: scene)
                gone = own
                lock.stand(over: own)
                lock.go(to: .over)
            }
            try #require(lock.window != nil, "the lock isn't over the window")
            try await until("the app's window released") { gone == nil }
            lock.stand(over: nil)
            #expect(lock.window == nil)
        }
    }

    // MARK: The cover in the pages' own window

    private func isWhole(_ cover: LockWindow.Cover, over window: UIWindow) -> Bool {
        cover.superview === window && cover.frame == window.bounds && !cover.isHidden && cover.alpha == 1 && cover.effect != nil
            && cover.contentView.subviews.allSatisfy { $0.alpha == 1 }
    }

    private func covers(in window: UIWindow) -> Int { window.subviews.filter { $0 is LockWindow.Cover }.count }

    @Test func theCoverTakesNoTouches() async throws {
        try await withPages { pages in
            let place = CGPoint(x: pages.field.frame.midX, y: pages.field.frame.midY)
            try #require(pages.window.hitTest(place, with: nil)?.isDescendant(of: pages.field) == true, "no touch gets to the field without the cover either")
            pages.lock.go(to: .over)
            let cover = try #require(pages.lock.cover)
            #expect(isWhole(cover, over: pages.window) && cover.autoresizingMask == [.flexibleWidth, .flexibleHeight])
            #expect(pages.window.hitTest(place, with: nil)?.isDescendant(of: pages.field) == true)
            #expect(cover.accessibilityElementsHidden && pages.window.isKeyWindow && pages.field.isFirstResponder)
        }
    }

    /// Drawn over it, that is: by the layers' places, and among equal ones by the order of the views.
    @Test(arguments: [true, false]) func theCoverLiesOverASheet(_ sheetIsFirst: Bool) async throws {
        try await withPages { pages in
            let sheet = UIViewController()
            if !sheetIsFirst { pages.lock.go(to: .over) }
            pages.page.present(sheet, animated: false)
            try await until("the sheet") { sheet.viewIfLoaded?.window === pages.window && !sheet.isBeingPresented }
            if sheetIsFirst { pages.lock.go(to: .over) }
            let cover = try #require(pages.lock.cover)
            var top: UIView = sheet.view
            while let above = top.superview, above !== pages.window { top = above }
            let views = pages.window.subviews
            let sheetPlace = try #require(views.firstIndex(of: top)), coverPlace = try #require(views.firstIndex(of: cover))
            let isOver = (cover.layer.zPosition, coverPlace) > (top.layer.zPosition, sheetPlace)
            #expect(isOver, "the cover at \(cover.layer.zPosition), view \(coverPlace); the sheet at \(top.layer.zPosition), view \(sheetPlace)")
            #expect(isWhole(cover, over: pages.window))
        }
    }

    @Test func theCoverGoesOnceItIsOpen() async throws {
        try await withPages { pages in
            pages.lock.go(to: .inFront)
            let cover = try #require(pages.lock.cover)
            #expect(isWhole(cover, over: pages.window))
            pages.lock.go(to: .away)
            try await until("the cover gone") { covers(in: pages.window) == 0 }
            #expect(pages.lock.cover == nil)
        }
    }

    @Test func leftAgainAsItFadesTheCoverIsWholeAtOnce() async throws {
        try await withPages { pages in
            pages.lock.go(to: .over)
            try #require(pages.lock.cover != nil)
            pages.lock.go(to: .away)
            pages.lock.go(to: .over)
            let cover = try #require(pages.lock.cover)
            #expect(isWhole(cover, over: pages.window))
            try await Task.sleep(for: .milliseconds(600))
            #expect(pages.lock.cover === cover && isWhole(cover, over: pages.window))
            #expect(covers(in: pages.window) == 1)
        }
    }

    @Test func theCoverGoesWithThePages() async throws {
        try await withPages { pages in
            pages.lock.go(to: .inFront)
            try #require(pages.lock.cover != nil)
            pages.lock.stand(over: nil)
            #expect(pages.lock.cover == nil && covers(in: pages.window) == 0)
        }
    }
}
#endif
