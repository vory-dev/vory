import SwiftUI
import VoryCore

/// The chat list beside the open chat (the Mac today; the iPad and the open iPhone Duo in 1.5):
/// what selecting a chat does to the detail column, shared by every root that has one.
///
/// On the phone the list owns a stack and pushes. Beside a detail column, a selection
/// replaces whatever the column shows, the way picking a conversation does in Messages, and
/// a fresh "new chat" is told apart from the last one (two such routes are otherwise equal, and
/// the second would change nothing). No AppKit or UIKit here: it compiles in every target.
enum ChatNavigation {
    /// Shows `route` in the detail column in place of what it shows now.
    static func select(_ route: some Hashable, in path: inout NavigationPath) {
        if let chat = route as? ChatRoute {
            path = NavigationPath([tokened(chat)])
        } else {
            path = NavigationPath([route])
        }
    }

    /// A fresh chat (no stored id) with a token of its own, so it differs from the last fresh
    /// one; a stored chat is itself. One that has its token keeps it: the chat made for it is found by it (`ChatStarts`).
    static func tokened(_ chat: ChatRoute) -> ChatRoute {
        guard chat.storedID == nil, chat.token == nil else { return chat }
        var fresh = chat
        fresh.token = UUID()
        return fresh
    }

    /// Pushes `route` onto the list's own stack (the phone), a fresh chat with its token here too.
    static func push(_ route: some Hashable, onto path: inout NavigationPath) {
        func named<R: Hashable>(_ route: R) -> R { (route as? ChatRoute).flatMap { tokened($0) as? R } ?? route }
        path.append(named(route))
    }

    /// How often `route` is on `path`, at its end or under what was opened over it. A row's link and `push` may put it there in
    /// two forms, and a Duo tab's own stack has it wrapped, so it's compared in all three.
    static func count(of route: ChatRoute, on path: NavigationPath) -> Int {
        count(on: path) { [linked($0, route), pushed($0, route), pushed($0, DuoState.ComposedChatRoute(route: route))] }
    }
    static func count(of route: RoomRoute, on path: NavigationPath) -> Int {
        count(on: path) { [linked($0, route), pushed($0, route), pushed($0, DuoState.ComposedRoomRoute(route: route))] }
    }
    private static func count(on path: NavigationPath, _ ends: (NavigationPath) -> [NavigationPath]) -> Int {
        var rest = path, found = 0
        while !rest.isEmpty {
            let whole = rest
            rest.removeLast()
            if ends(rest).contains(whole) { found += 1 }
        }
        return found
    }
    private static func pushed(_ path: NavigationPath, _ route: some Hashable) -> NavigationPath {
        var path = path
        push(route, onto: &path)
        return path
    }
    private static func linked(_ path: NavigationPath, _ route: some Hashable & Codable) -> NavigationPath {
        var path = path
        path.append(route)
        return path
    }

    /// Whether `path` ends with `route`. A row's link and the list's own push may put a route on a path in two forms, so it's
    /// compared in both.
    static func ends(_ path: NavigationPath, with route: ChatRoute) -> Bool {
        guard !path.isEmpty else { return false }
        var pushed = path
        pushed.removeLast()
        var linked = pushed
        push(route, onto: &pushed)
        linked.append(route)
        return path == pushed || path == linked
    }

    /// The row to highlight for `route`: a stored chat's id, or a group chat's room.
    static func selectionID(of route: some Hashable) -> String? {
        if let chat = route as? ChatRoute { return chat.storedID }
        if let room = route as? RoomRoute { return "room:" + room.room.roomId }
        return nil
    }

    /// The highlight id of a row, to compare with `selectionID(of:)`.
    static func selectionID(ofRoom roomId: String) -> String { "room:" + roomId }

    /// The row to highlight as the chat in the detail column says its stored id: none for a new chat, which gets its id with
    /// the first message, and the row as it was while no chat is there yet.
    static func selection(shown storedID: String?, was: String?) -> String? {
        guard let storedID else { return was }
        return storedID.isEmpty ? nil : storedID
    }

    /// Whether the detail column's stack takes a write of its path (#831, #834). While it settles (on iOS from mount,
    /// including one made empty; on the Mac when made with a chat open, until it has shown a chat), a write that empties
    /// a path holding a chat is let go; every other write is taken.
    static func takesDetailWrite(from old: Int, to new: Int, settling: Bool) -> Bool {
        !(settling && old > 0 && new == 0)
    }

    /// Whether `route`'s page stands over another one beside the Bots tab's list. With two on the path by the first of them, not by how many there
    /// are: a page brings its Back along when the one over it goes, so it's told while that one still covers it. Compared in both forms, as in `count`.
    static func isOver(_ route: some Hashable, in path: NavigationPath) -> Bool {
        func ends(_ path: NavigationPath) -> Bool {
            var rest = path
            rest.removeLast()
            return pushed(rest, route) == path || (route as? any Hashable & Codable).map { linked(rest, $0) == path } ?? false
        }
        guard path.count == 2 else { return path.count > 1 }
        var first = path
        first.removeLast()
        return !ends(first) || ends(path)
    }

    /// Whether a detail stack settles when it's made (#831, #834): on iOS every stack settles, also one made empty;
    /// on the Mac only one made with a chat open.
    static func settlesAtMount(pathCount: Int) -> Bool {
        #if os(iOS)
        return true
        #else
        return pathCount > 0
        #endif
    }
}

/// The detail column's stack: the placeholder until a chat is chosen, and the chat or group
/// chat the list selected. A chat is identified by its route, so choosing another replaces
/// the open one instead of updating it in place; no back chevron, the list beside it is the
/// way between chats.
///
/// Made with a chat open (the Chats page going from one column to two, as the Duo opens or turns onto its side), the
/// stack emptied the path in the moment it went in, before it had shown the chat, and the chat closed (#831). On iOS a
/// stack made empty did the same upright on the open Duo when its first chat opened while the list left (#834). So on
/// iOS every stack settles from the moment it's made (on the Mac only one made with a chat open): until it has shown a
/// chat, a write that empties a path holding a chat is let go, and the stack is made again, once, on the next turn, from
/// the path the model still holds. A person closes a chat only once it's shown, so a close is always taken; an emptying
/// write after the stack was made again is taken too, as before.
///
/// Made with nothing open and then given its first chat as the app starts, the stack sometimes read the path and went on
/// showing the placeholder, with the chat's row selected in the list (#897). So on iOS its body runs once more after that
/// first read, on the main thread's next turn: once the update that read the path is over. Why the stack needs it isn't
/// known. A stack made with a chat open is still left out: it settles too, and an extra run there could show the chat
/// before a mount-time emptying write comes, turning the guard off early so that write would be taken.
struct ChatDetailStack<Placeholder: View>: View {
    @Binding var path: NavigationPath
    /// False beside the Bots tab's list: a page there says nothing about Chats, and one over another has a Back.
    private let inChats: Bool
    @ViewBuilder var placeholder: () -> Placeholder
    /// Set on iOS whenever the stack is made, and on the Mac when made with a chat open; cleared once it shows a chat or
    /// is made again (#831, #834).
    @State private var settling: Bool
    /// Bumped to make the stack again after a let-go write (#831).
    @State private var made = 0
    /// Whether the stack has read its first chat (#897).
    @State private var firstChat: FirstChatRead
    /// Set once, after that read. The body reads it, so it runs again (#897).
    @State private var ranAgain = false

    init(path: Binding<NavigationPath>, inChats: Bool = true, @ViewBuilder placeholder: @escaping () -> Placeholder) {
        _path = path
        self.inChats = inChats
        self.placeholder = placeholder
        let count = path.wrappedValue.count
        _settling = State(initialValue: ChatNavigation.settlesAtMount(pathCount: count))
        #if os(iOS)
        _firstChat = State(initialValue: FirstChatRead(madeWithChat: count > 0))
        #else
        // Left out here: the fault hasn't been seen on the Mac.
        _firstChat = State(initialValue: FirstChatRead(madeWithChat: true))
        #endif
    }

    /// The holder's binding, with the settle's let-go; a taken write keeps its own transaction (#831). The read of the
    /// first chat asks for the body's one more run (#897). Its closures capture the wrappers, never `self`, which holds
    /// the placeholder's non-Sendable closure.
    private var settledPath: Binding<NavigationPath> {
        let path = _path, settling = _settling, made = $made, firstChat = _firstChat, ranAgain = $ranAgain
        return Binding(get: {
            let now = path.wrappedValue
            if firstChat.wrappedValue.take(pathCount: now.count) {
                Task { @MainActor [ranAgain] in ranAgain.wrappedValue = true }
            }
            return now
        }, set: { new, transaction in
            guard ChatNavigation.takesDetailWrite(from: path.wrappedValue.count, to: new.count, settling: settling.wrappedValue) else {
                #if DEBUG
                ChatPathProbe.shared.note("detail drop \(path.wrappedValue.count)->\(new.count)")
                #endif
                Task { @MainActor [settling, made] in
                    guard settling.wrappedValue else { return }
                    settling.wrappedValue = false
                    made.wrappedValue += 1
                    #if DEBUG
                    ChatPathProbe.shared.note("detail made again")
                    #endif
                }
                return
            }
            withTransaction(transaction) { path.wrappedValue = new }
        })
    }

    var body: some View {
        let settling = _settling
        // Read for the run it brings (#897).
        let _ = ranAgain
        NavigationStack(path: settledPath) {
            placeholder()
                .navigationDestination(for: ChatRoute.self) { route in
                    let isOver = !inChats && ChatNavigation.isOver(route, in: path)
                    ConversationView(route: route, inChats: inChats, inDetailColumn: true, overAPage: isOver).id(route).navigationBarBackButtonHidden(!isOver)
                        .onAppear { settling.wrappedValue = false }
                        #if DEBUG
                        .onAppear { ChatPathProbe.shared.note("shown split \(route.title ?? "-")") }
                        #endif
                }
                .navigationDestination(for: RoomRoute.self) { r in
                    RoomView(room: r.room, initialText: r.initialText, inDetailColumn: true).id(r).navigationBarBackButtonHidden(true)
                        .onAppear { settling.wrappedValue = false }
                }
                .navigationDestination(for: BotsView.BotRoute.self) { r in besideBots(r, BotDetailView(profile: r.bot, runtime: r.gateway.runtime).pushedPage()) }
                .navigationDestination(for: BotsView.BotSettingsRoute.self) { r in besideBots(r, ProfileCardView(profileName: r.profile, runtime: r.gateway.runtime).untitledPage()) }
                .navigationDestination(for: Room.self) { besideBots($0, RoomView(room: $0, inDetailColumn: true, onBots: true).pushedPage()) }
                .navigationDestination(for: DuoState.ComposedChatRoute.self) { besideBots($0, ConversationView(route: $0.route, inDetailColumn: true, overAPage: ChatNavigation.isOver($0, in: path)).leaves(withBot: $0.route.profile)) }
                .navigationDestination(for: DuoState.ComposedRoomRoute.self) { besideBots($0, RoomView(room: $0.route.room, initialText: $0.route.initialText, inDetailColumn: true, onBots: true)) }
        }
        .id(made)
    }

    /// A page beside the Bots tab's list: anew for each route, without a Back where it's the only one, and shown, it ends the settling.
    @ViewBuilder private func besideBots(_ route: some Hashable, _ page: some View) -> some View {
        if inChats { page } else { page.id(route).navigationBarBackButtonHidden(!ChatNavigation.isOver(route, in: path)).onAppear { settling = false } }
    }
}

/// The one-column stack of a tab that has two columns on the open Duo (Bots, Chats). A fold makes it with the page that was open already on
/// its path, while the window still turns. SwiftUI empties such a path by itself now and then, and a stack that keeps its page can be left
/// with a half-made bar and a Back that does nothing. So a write that empties the path is let go until the stack has been made once more, from
/// the path as it is by then: on the next pass, or once it can be seen, behind another tab or with the app away. Made out of sight it would be
/// as half-made as the first. Made in any other way than out of two columns (a start, a phone) it stays as it is.
struct FoldedStack<Root: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Binding var path: NavigationPath
    private let tab: AppModel.AppTab
    private let root: Root
    /// From a fold with a page open until the stack is made once more.
    @State private var settling: Bool
    @State private var made = 0

    init(path: Binding<NavigationPath>, tab: AppModel.AppTab, folded: Bool, @ViewBuilder root: () -> Root) {
        _path = path
        self.tab = tab
        self.root = root()
        _settling = State(initialValue: folded && !path.wrappedValue.isEmpty && !DeviceWords.isMac)
    }

    var body: some View {
        let path = _path, settling = $settling, last = $made, this = made, model = model, tab = tab
        NavigationStack(path: Binding(get: { path.wrappedValue }, set: { new, transaction in
            #if DEBUG
            if new.isEmpty { ChatPathProbe.shared.note("folded \(this != last.wrappedValue ? "late" : settling.wrappedValue ? "drop" : "write") \(path.wrappedValue.count)->0") }
            #endif
            // The stack that was made anew says no more.
            guard this == last.wrappedValue else { return }
            guard ChatNavigation.takesDetailWrite(from: path.wrappedValue.count, to: new.count, settling: settling.wrappedValue) else { return }
            withTransaction(transaction) { path.wrappedValue = new }
        })) { root }
            .id(made)
            #if DEBUG
            .onAppear {
                guard settling.wrappedValue else { return }
                ChatPathProbe.shared.note("folded appear \(path.wrappedValue.count) front \(model.selectedTab == tab ? "yes" : "no") active \(scenePhase == .active ? "yes" : "no")")
            }
            .onChange(of: scenePhase) { _, phase in if settling.wrappedValue { ChatPathProbe.shared.note("folded phase \(phase)") } }
            #endif
            .onChange(of: self.settling && model.selectedTab == tab && scenePhase == .active, initial: true) { _, isSeen in
                guard isSeen else { return }
                // What SwiftUI writes as it makes the first one usually comes before the next pass. What comes later is let go above.
                Task { @MainActor in
                    guard settling.wrappedValue, model.selectedTab == tab else { return }
                    (settling.wrappedValue, last.wrappedValue) = (false, last.wrappedValue + 1)
                    #if DEBUG
                    ChatPathProbe.shared.note("folded made again")
                    #endif
                }
            }
    }
}

/// Whether a detail stack has read its first chat (#897). A plain class the stack keeps: the read comes while SwiftUI
/// draws, when a view's state can't be written, and no view follows what is noted here.
@MainActor final class FirstChatRead {
    private var taken: Bool

    init(madeWithChat: Bool) { taken = madeWithChat }

    /// True once: at the first read of a path with a chat, in a stack made without one.
    func take(pathCount: Int) -> Bool {
        guard !taken, pathCount > 0 else { return false }
        taken = true
        return true
    }
}

#if DEBUG
/// `-vory-path-probe` (#831): what happened to the Chats path, for the turn and fold tests. Each write through the
/// Chats page's bindings, tagged with the binding's holder ("split-list" and "split-detail": the two columns' list and
/// detail stack; "stack": one column), each branch the page's body picks, each chat a branch showed, each time the
/// page or its split view appeared (the page with its state's name), each pop to the root the list was asked for, and
/// each tap or write of the tab already selected. The last 32, oldest first. Kept in a plain buffer as they happen
/// (some come from inside a view update) and published to the readout after it. Not in Release.
@MainActor @Observable final class ChatPathProbe {
    static let shared = ChatPathProbe()
    static let isOn = DemoMode.given.contains("-vory-path-probe")
    private(set) var lines: [String] = []
    /// The Chats split view's columns by name, for the window readout (`-vory-geometry-probe`).
    var columns = "-"
    @ObservationIgnored private var buffer: [String] = []
    @ObservationIgnored private var publishing = false
    @ObservationIgnored private var lastBody: Bool?
    @ObservationIgnored private let start = Date()
    /// `-vory-thread-notes` as well (#1031): each move of the open Duo's list, the thread, the dock and the page's
    /// bottom inset, the last 600.
    static let hearsMoves = isOn && DemoMode.given.contains("-vory-thread-notes")

    /// One of those moves: what moved, from where to where, if it's a point or more; and where it first stood (twice the same).
    func moved(_ what: String, _ was: CGFloat, _ now: CGFloat) {
        guard Self.hearsMoves, was == now || abs(now - was) >= 1 else { return }
        note(String(format: "%@ %.0f %.0f", what, was, now))
    }

    func note(_ s: String) {
        guard Self.isOn else { return }
        buffer.append(String(format: "%.3f ", Date().timeIntervalSince(start)) + s)
        let most = Self.hearsMoves ? 600 : 32
        if buffer.count > most { buffer.removeFirst(buffer.count - most) }
        guard !publishing else { return }
        publishing = true
        Task { @MainActor in self.publishing = false; self.lines = self.buffer }
    }

    /// The branch the Chats page's body picked, noted only when it changes.
    func body(split: Bool) {
        guard Self.isOn, lastBody != split else { return }
        lastBody = split
        note("body \(split ? "split" : "stack")")
    }
}
#endif
