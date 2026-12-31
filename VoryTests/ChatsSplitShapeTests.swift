import SwiftUI
import Testing
@testable import Vory

#if os(iOS)
/// The Chats page on the open Duo upright (#834): when it's a split view whose list stands over the chat, and where that
/// list goes as a chat is chosen or closed, the Duo is turned, or the app is away.
@Suite struct ChatsSplitShapeTests {
    typealias Page = ChatsSplitPage
    typealias H = ChatsSplitPage.HeldColumns
    private static let upright = CGSize(width: 669, height: 951)

    @Test func onlyTheOpenDuoUprightHasTheListOverTheChat() {
        #expect(RootView.isDuoOpenUpright(isDuo: true, regular: true, size: Self.upright))
        #expect(!RootView.isDuoOpenUpright(isDuo: true, regular: true, size: CGSize(width: 951, height: 669)))   // on its side
        #expect(!RootView.isDuoOpenUpright(isDuo: true, regular: false, size: CGSize(width: 466, height: 678)))  // closed
        #expect(!RootView.isDuoOpenUpright(isDuo: false, regular: true, size: Self.upright))                     // a narrow iPad window
        #expect(!RootView.isDuoOpenUpright(isDuo: false, regular: false, size: CGSize(width: 402, height: 874)))
        #expect(!RootView.isDuoOpenUpright(isDuo: true, regular: true, size: .zero))                             // not measured yet
    }

    /// A launch starts from the window the Duo had last, before its own is measured. The size class is the live one.
    @Test func aLaunchTakesTheLastWindowOnlyWhenTheSizeClassAgrees() {
        // Left open upright and still so: the split from the first frame, with no change in the middle of the start.
        #expect(RootView.isDuoOpenUpright(isDuo: true, regular: true, size: Self.upright))
        // Left open upright, folded closed since: compact, so one column, as the closed window measures too.
        #expect(!RootView.isDuoOpenUpright(isDuo: true, regular: false, size: Self.upright))
        // Left closed, opened upright since: one column until the window is measured.
        #expect(!RootView.isDuoOpenUpright(isDuo: true, regular: true, size: CGSize(width: 466, height: 678)))
        // Left on its side, upright since: wide until the window is measured, a split either way.
        #expect(RootView.isWide(regular: true, size: CGSize(width: 951, height: 669)))
    }

    @Test func theListOverTheChatStaysAwayFromAnOpenOne() {
        #expect(Page.columnsFor(overlays: true, pathEmpty: false) == .detailOnly)
        #expect(Page.columnsFor(overlays: true, pathEmpty: true) == .doubleColumn)
        #expect(Page.columnsFor(overlays: false, pathEmpty: false) == .doubleColumn)
        #expect(Page.columnsFor(overlays: false, pathEmpty: true) == .doubleColumn)
    }

    @Test func choosingAChatPutsTheListAwayAndClosingItBringsItBack() {
        let chosen = Page.columnsOnOpen(overlays: true, pathEmpty: false, columns: .doubleColumn, held: nil)
        #expect(chosen.columns == .detailOnly); #expect(chosen.held == nil)
        let closed = Page.columnsOnOpen(overlays: true, pathEmpty: true, columns: .detailOnly, held: nil)
        #expect(closed.columns == .doubleColumn); #expect(closed.held == nil)
    }

    /// A new split view writes "all" a moment after it was made. A chat that opened before that keeps the window.
    @Test func theSplitsFirstAnswerGivesWayToAnOpenChat() {
        #expect(Page.firstAnswerYields(.all, inTime: true, overlays: true, pathEmpty: false))
        #expect(!Page.firstAnswerYields(.all, inTime: true, overlays: true, pathEmpty: true))      // no chat: the list shows
        #expect(!Page.firstAnswerYields(.all, inTime: true, overlays: false, pathEmpty: false))    // beside the chat
        #expect(!Page.firstAnswerYields(.all, inTime: false, overlays: true, pathEmpty: false))    // later it's a tap on the button
        #expect(!Page.firstAnswerYields(.detailOnly, inTime: true, overlays: true, pathEmpty: false))
    }

    /// As it's made, a split view may put the list away by itself (#1145). Over a page with nothing open the list comes back, in the first second.
    @Test func theSplitsFirstHideGivesWayToAPageWithNothingOpen() {
        #expect(Page.firstHideYields(timeLeft: .seconds(2.5), overlays: true, pathEmpty: true))     // half a second after it was made
        #expect(!Page.firstHideYields(timeLeft: .seconds(2), overlays: true, pathEmpty: true))      // the second is over
        #expect(!Page.firstHideYields(timeLeft: .seconds(1.5), overlays: true, pathEmpty: true))    // a second later it's the person's
        #expect(!Page.firstHideYields(timeLeft: .seconds(2.5), overlays: true, pathEmpty: false))    // a chat is open: it keeps the window
        #expect(!Page.firstHideYields(timeLeft: .seconds(2.5), overlays: false, pathEmpty: true))    // beside the chat, on its side or an iPad
    }

    @Test func besideTheChatChoosingMovesNothing() {
        for columns in [NavigationSplitViewVisibility.doubleColumn, .detailOnly, .all] {
            let held = H(columns: .all)
            for h in [nil, held] {
                let next = Page.columnsOnOpen(overlays: false, pathEmpty: false, columns: columns, held: h)
                #expect(next.columns == columns); #expect(next.held == h)
            }
        }
    }

    /// A notification's chat opens before the app is active again: the list that stood over the last chat doesn't come back
    /// over this one, and the background's own collapse is still let go.
    @Test func aChatOpenedWhileAwayHasNoListOverIt() {
        let left = Page.columnsOnPhase(.background, split: true, overlays: true, pathEmpty: false, columns: .doubleColumn, held: nil)
        #expect(left.held == H(columns: .doubleColumn, overlays: true))
        let opened = Page.columnsOnOpen(overlays: true, pathEmpty: false, columns: left.columns, held: left.held)
        #expect(!Page.takesSplitWrite(held: opened.held))
        let back = Page.columnsOnPhase(.active, split: true, overlays: true, pathEmpty: false, columns: opened.columns, held: opened.held)
        #expect(back.columns == .detailOnly); #expect(back.held == nil)
    }

    @Test func theListOverTheChatIsThereAgainAfterATripAway() {
        let left = Page.columnsOnPhase(.background, split: true, overlays: true, pathEmpty: false, columns: .doubleColumn, held: nil)
        let back = Page.columnsOnPhase(.active, split: true, overlays: true, pathEmpty: false, columns: .detailOnly, held: left.held)
        #expect(back.columns == .doubleColumn); #expect(back.held == nil)
    }

    @Test func aTurnWhileAwayStartsTheOtherKindAnew() {
        // On its side when it left, upright now: the list would cover the open chat.
        let upright = Page.columnsOnPhase(.active, split: true, overlays: true, pathEmpty: false, columns: .doubleColumn, held: H(columns: .doubleColumn))
        #expect(upright.columns == .detailOnly); #expect(upright.held == nil)
        // Upright with the list away when it left, on its side now: the list stands beside the chat.
        let side = Page.columnsOnPhase(.active, split: true, overlays: false, pathEmpty: false, columns: .detailOnly, held: H(columns: .detailOnly, overlays: true))
        #expect(side.columns == .doubleColumn); #expect(side.held == nil)
        // Folded closed: the hold goes, and the columns are the next split's.
        let closed = Page.columnsOnPhase(.active, split: false, overlays: false, pathEmpty: false, columns: .doubleColumn, held: H(columns: .detailOnly, overlays: true))
        #expect(closed.columns == .doubleColumn); #expect(closed.held == nil)
    }

    /// The chat that had the window to itself is gone by the time the app is back (deleted elsewhere).
    @Test func uprightWithNoChatLeftTheListIsThere() {
        let back = Page.columnsOnPhase(.active, split: true, overlays: true, pathEmpty: true, columns: .detailOnly, held: H(columns: .detailOnly, overlays: true))
        #expect(back.columns == .doubleColumn); #expect(back.held == nil)
    }

    /// The highlighted row goes by the chat in the detail column, whatever opened it.
    @Test func theRowFollowsTheChatsID() {
        #expect(ChatNavigation.selection(shown: "a", was: nil) == "a")     // opened while the Duo was closed
        #expect(ChatNavigation.selection(shown: "new", was: nil) == "new") // a new chat's first message gave it an id
        #expect(ChatNavigation.selection(shown: "b", was: "a") == "b")     // the chat goes on under another id
        #expect(ChatNavigation.selection(shown: "", was: "a") == nil)      // a new chat, nothing sent yet
        #expect(ChatNavigation.selection(shown: nil, was: "a") == "a")     // still opening: the row tapped stays
    }

    /// The New Message sheet on the Chats page upright: the chat takes the open one's place, and the list is told.
    @MainActor @Test func aChatFromTheSheetReplacesTheOpenOneUpright() {
        let before = DuoState.shared.pendingComposePush
        defer { DuoState.shared.pendingComposePush = before }
        let model = AppModel()
        model.wideLayout = false
        model.chatsSplit = true
        #expect(model.chatsListOverlays)
        model.chatPath = NavigationPath([ChatRoute(storedID: "open")])
        model.chatSelectionID = "open"
        let chosen = model.chatsRowChosen
        model.stageComposedStart(.chat(profile: "default", text: "hi", attachments: [], cwd: nil, voice: false, model: nil, reasoning: nil), on: .chats)
        model.consumePendingComposePush()
        #expect(model.chatPath.count == 1)
        #expect(model.chatSelectionID == nil)
        #expect(model.chatsRowChosen == chosen &+ 1)
    }

    /// In one column the same sheet still pushes, and nothing is counted.
    @MainActor @Test func aChatFromTheSheetIsPushedInOneColumn() {
        let before = DuoState.shared.pendingComposePush
        defer { DuoState.shared.pendingComposePush = before }
        let model = AppModel()
        model.chatPath = NavigationPath([ChatRoute(storedID: "open")])
        let chosen = model.chatsRowChosen
        model.stageComposedStart(.chat(profile: "default", text: "hi", attachments: [], cwd: nil, voice: false, model: nil, reasoning: nil), on: .chats)
        model.consumePendingComposePush()
        #expect(model.chatPath.count == 2)
        #expect(model.chatsRowChosen == chosen)
    }

    /// Only an open chat with the list away has the Chats page to itself, and only where the list stands over it.
    @MainActor @Test func aChatHasThePageToItselfWithTheListAway() {
        let model = AppModel()
        model.chatsSplit = true
        #expect(!model.chatHasChatsAlone)   // no chat open
        model.chatPath = NavigationPath([ChatRoute(storedID: "open")])
        #expect(model.chatHasChatsAlone)
        model.chatsListShows = true
        #expect(!model.chatHasChatsAlone)   // the list came over it
        model.chatsListShows = false
        model.wideLayout = true
        #expect(!model.chatHasChatsAlone)   // the list is beside it
        model.wideLayout = false
        model.chatsSplit = false
        #expect(!model.chatHasChatsAlone)   // one column
    }
}
#endif
