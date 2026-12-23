import SwiftUI
import VoryCore

/// What is done once for a new chat and not once per page: the chat itself, and what it begins with (the New Message sheet's
/// files and first message, voice mode). A page can be made anew while its route stays on its path: the open Duo turned, an
/// iPad's window made narrow or wide, one column to two. It asked for all of it again then, so there was a second chat with
/// the same first message in it (#936). Kept here by the route for as long as it stands on a path, for the page made anew.
@MainActor final class ChatStarts {
    static let shared = ChatStarts()

    /// Each path that can outlive its pages, by its holder: the Chats page's, and on the Duo each tab's own.
    private var paths: [ObjectIdentifier: NavigationPath] = [:]
    private var chats: [ChatRoute: ChatStart] = [:]
    /// A group chat's first message, on its way or done.
    private var groups: [RoomRoute: Task<Void, Never>] = [:]

    /// `holder`'s path is `path` now. What is kept for a route that left it goes.
    func path(of holder: AnyObject, is path: NavigationPath) {
        paths[ObjectIdentifier(holder)] = path.isEmpty ? nil : path
        chats = chats.filter { stands($0.key) }
        groups = groups.filter { stands($0.key) }
    }

    /// Once, on one of the paths. A new chat's route has its token; a stored chat's can be there twice, and then neither page
    /// can be told from the other, so nothing is kept for it.
    private func stands(_ route: ChatRoute) -> Bool { paths.values.reduce(0) { $0 + ChatNavigation.count(of: route, on: $1) } == 1 }
    private func stands(_ route: RoomRoute) -> Bool { paths.values.reduce(0) { $0 + ChatNavigation.count(of: route, on: $1) } == 1 }

    /// What is kept for `route`, if anything: a new chat's from its first page on, a stored one's once New Chat put another
    /// chat into its page.
    func kept(for route: ChatRoute) -> ChatStart? { chats[route] }

    /// The same, made now if there is none. On a path that isn't known here it's only the page's own.
    func start(for route: ChatRoute, on runtime: GatewayRuntime) -> ChatStart {
        if let kept = chats[route] { return kept }
        let start = ChatStart(on: runtime)
        if stands(route) { chats[route] = start }
        return start
    }

    /// A group chat's first message, sent by whichever page asks first.
    func first(of route: RoomRoute, send: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        if let kept = groups[route] { return kept }
        let first = Task { await send() }
        if stands(route) { groups[route] = first }
        return first
    }
}

/// One route's chat. Nothing here ends with the page that asked: it goes on, and the next page waits for the same.
@MainActor final class ChatStart {
    private typealias Making = (on: GatewayRuntime, task: Task<ChatSession, any Error>)

    /// The chat on one gateway, made or being made.
    @MainActor private final class Made {
        /// The gateway's own list has it for as long as it's open there (`GatewayRuntime.chats`). Closed, or with its gateway
        /// no longer in use, it's opened again by its id.
        private(set) weak var chat: ChatSession?
        private(set) var id = ""
        /// The bot it's with, by the name that bot had.
        private(set) var bot: String?
        /// The same when nobody named one for the chat: the bot it was made with.
        private(set) var itsBot: String?
        var making: Making?

        func keep(_ chat: ChatSession) {
            self.chat = chat
            id = chat.storedID
            bot = chat.profile
            itsBot = chat.profileName
        }
    }

    /// Each gateway's own, so what comes late from one that's no longer in use stays there.
    private var chats: [UUID: Made] = [:]
    /// The gateway it was started on, the only one its first message goes to.
    private let home: UUID
    /// This New Chat, to the gateway's create (`GatewayRuntime.newChat`): its pages' asks join one create, and another New
    /// Chat's never do.
    private let intent = UUID()
    private var beginning: Task<Bool, Never>?
    private var voiceTaken = false
    /// "Start voice mode" was asked for this chat (`AppModel.takeVoiceMode`), and counts until then.
    var voiceAskedUntil: Date?

    init(on runtime: GatewayRuntime) { home = runtime.connection.id }

    /// The chat, if it's made and open on the gateway in use.
    func chat(on runtime: GatewayRuntime?) -> ChatSession? {
        guard let runtime, let chat = chats[runtime.connection.id]?.chat, runtime.chats.contains(where: { $0 === chat }) else { return nil }
        return chat
    }

    /// The bot the chat on this gateway is with, also when that chat is closed or can't be opened. Nil if it isn't known.
    func bot(on gateway: UUID?) -> String? { gateway.flatMap { chats[$0]?.itsBot } }

    /// What a page says in place of a chat whose first message belongs to another gateway.
    struct OnAnotherGateway: LocalizedError {
        var errorDescription: String? { "This chat was started on another gateway." }
    }

    /// The chat, made now if it isn't yet. Asked for again on another gateway than the one it was started on, its first message
    /// doesn't follow it there; without one it's simply a chat of that gateway's own.
    func chat(for route: ChatRoute, on runtime: GatewayRuntime) async throws -> ChatSession {
        let gateway = runtime.connection.id
        // The bot as the page has just picked it: another page on its way out may put the default one back.
        let bot = runtime.selectedProfile
        while true {
            if let open = chat(on: runtime) { return open }
            guard gateway == home || route.firstMessage == nil || chats[gateway] != nil else { throw OnAnotherGateway() }
            let made = chats[gateway] ?? Made()
            chats[gateway] = made
            let making = made.making ?? ask(for: made, of: route, bot: bot, on: runtime)
            let result = await making.task.result
            // New Chat put another chat there during the wait: that one is the route's, whatever came of this one. A page
            // that's gone by now has no use for it.
            if chats[gateway] !== made {
                try Task.checkCancellation()
                continue
            }
            // Signed in again since: what the old connection still made was waited for, or there would be a second chat, and
            // is opened here by its id. If nothing came of it, it's made here.
            if making.on !== runtime { continue }
            return try result.get()
        }
    }

    /// Made on `runtime`, or opened there again by its id.
    private func ask(for made: Made, of route: ChatRoute, bot: String?, on runtime: GatewayRuntime) -> Making {
        let id = made.id, its = made.bot, intent = self.intent
        let task = Task<ChatSession, any Error> {
            defer { made.making = nil }
            let chat: ChatSession
            if id.isEmpty { chat = try await Self.make(route, bot: bot, intent: intent, on: runtime) }
            else { chat = try await runtime.openChat(storedID: id, title: nil, profile: await Self.sameBot(its, on: runtime)) }
            made.keep(chat)
            return chat
        }
        let making: Making = (on: runtime, task: task)
        made.making = making
        return making
    }

    /// `bot`, unless the gateway has none of that name any more: then nil, and the gateway is asked whose chat it is. Not
    /// otherwise: a chat nothing was said in yet is in no bot's store, and the answer is the bot selected by then.
    private static func sameBot(_ bot: String?, on runtime: GatewayRuntime) async -> String? {
        if runtime.profiles.isEmpty { await runtime.loadProfiles() }
        return runtime.profiles.isEmpty || runtime.profiles.contains(where: { $0.name == bot }) ? bot : nil
    }

    private static func make(_ route: ChatRoute, bot: String?, intent: UUID, on runtime: GatewayRuntime) async throws -> ChatSession {
        let fresh = try await runtime.newChat(cwd: route.cwd, profile: bot, intent: intent)
        // The compose sheet's model and reasoning level (#27), set before the chat shows
        // and before its first message goes, so that message runs on them.
        if let m = route.initialModel {
            do { try await fresh.setModel(provider: m.provider, model: m.model) } catch { fresh.banner = error.localizedDescription }
        }
        if let r = route.initialReasoning {
            do { try await fresh.setReasoning(r) } catch { fresh.banner = error.localizedDescription }
        }
        return fresh
    }

    /// New Chat put a chat into the page (`put`): the route's words name the one before.
    private(set) var isNewChats = false

    /// New Chat put `chat` into the page: it's the route's from here on, and nothing of the sheet goes into it.
    func put(_ chat: ChatSession) {
        isNewChats = true
        let made = Made()
        made.keep(chat)
        chats[chat.runtime.connection.id] = made
        if beginning == nil { beginning = Task { true } }
        voiceTaken = true
        voiceAskedUntil = nil
    }

    /// What the chat begins with has been asked for.
    var hasBegun: Bool { beginning != nil }

    /// The New Message sheet's files and first message, sent once. Back once they're out; false when words came back.
    @discardableResult
    func begin(_ route: ChatRoute, in chat: ChatSession) async -> Bool {
        let first = beginning ?? Task { await Self.sendFirst(of: route, in: chat) }
        beginning = first
        return await first.value
    }

    private static func sendFirst(of route: ChatRoute, in chat: ChatSession) async -> Bool {
        guard let t = route.firstMessage else { return true }
        for a in route.initialAttachments {
            guard let u = a.localURL else { continue }
            if let data = await Task.detached(priority: .userInitiated, operation: { try? Data(contentsOf: u) }).value {
                await chat.stageAttachmentAsync(data: data, name: a.name, kind: a.kind)
                try? FileManager.default.removeItem(at: u)
            }
        }
        let went = await chat.sendFromBar(UnsentWords(t))
        NotificationCenter.default.post(name: .hermesSessionsChanged, object: nil)
        return went
    }

    /// Whether voice mode is still to start: yes once. Ended by the person, it doesn't start again with the next page.
    func takeVoice() -> Bool {
        defer { voiceTaken = true }
        return !voiceTaken
    }

    /// The same for "Start voice mode", while it still counts: a chat that couldn't be made then doesn't start it later.
    func takeVoiceAsked(now: Date = Date()) -> Bool {
        defer { voiceAskedUntil = nil }
        return voiceAskedUntil.map { now < $0 } ?? false
    }
}

extension ChatRoute {
    /// The New Message sheet's first message: its words, which can be empty beside files. Nil when there is none to send.
    var firstMessage: String? {
        guard let t = initialText, !t.isEmpty || !initialAttachments.isEmpty else { return nil }
        return t
    }
}
