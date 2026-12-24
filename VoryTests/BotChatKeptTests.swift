import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// A bot's Bot Chat (#725) is where other bots write to it, so it isn't deleted, renamed or moved from here, and the person is
/// told. In the demo, whose bot Gizmo has one, through what the screens call.
@MainActor
@Suite(.serialized) struct BotChatKeptTests {
    private let botChat = "20261013_221000_gizmo1"
    /// Two others of Gizmo's.
    private let nas = "20261013_203000_gizmo0", photos = "20261014_091500_gizmo"

    /// A chat as the gateway has it.
    private struct Kept: Equatable { var title: String, cwd: String }

    private func kept(_ gateway: DemoGateway) async throws -> [String: Kept] {
        let a = await gateway.rest(method: "GET", url: URL(string: "http://\(DemoGateway.host)/api/sessions?archived=include")!, body: Data(), contentType: "")
        let list = try #require((try JSONSerialization.jsonObject(with: a.body) as? [String: Any])?["sessions"] as? [[String: Any]])
        return Dictionary(uniqueKeysWithValues: list.compactMap { r in
            (r["id"] as? String).map { ($0, Kept(title: r["title"] as? String ?? "", cwd: r["cwd"] as? String ?? "")) }
        })
    }

    private func inTheDemo(_ body: @MainActor (GatewayRuntime, DemoGateway) async throws -> Void) async throws {
        let gateway = DemoGateway(pace: .quick), suite = "dev.vory.tests.botchat." + UUID().uuidString
        let store = ConnectionStore(defaults: try #require(UserDefaults(suiteName: suite)), connections: [])
        let rt = GatewayRuntime(connection: .demo, store: store, transport: .demo(gateway))
        await rt.start()
        var failure: Error?
        do { try await body(rt, gateway) } catch { failure = error }
        await rt.stop()
        if let failure { throw failure }
    }

    private func row(_ id: String) throws -> StoredSession {
        let c = try #require(DemoContent.chats.first { $0.id == id })
        return StoredSession(id: c.id, title: c.title, profile: c.bot)
    }

    private func lines(_ c: ChatSession) -> [String] {
        c.items.compactMap { if case .system(let t, _) = $0.kind { return t }; return nil }
    }

    // MARK: Delete

    /// From the bot's own page, with the chat open: it isn't closed either.
    @Test func theBotsPageDoesNotDeleteIt() async throws {
        try await inTheDemo { rt, gateway in
            let chat = try await rt.openChat(storedID: botChat, title: "Bot Chat", profile: "gizmo", waitForResume: true)
            _ = try? await BotDetailView.delete(try row(botChat), of: "gizmo", runtime: rt, inUse: rt)
            #expect(try await kept(gateway)[botChat] != nil, "the Bot Chat was deleted")
            #expect(rt.chatForStored(botChat) === chat, "the Bot Chat was closed")
            // The control: another chat of the bot's does go.
            _ = try await BotDetailView.delete(try row(nas), of: "gizmo", runtime: rt, inUse: rt)
            #expect(try await kept(gateway)[nas] == nil)
        }
    }

    // MARK: Move to a project

    /// Three chats of one bot, the Bot Chat in the middle: the other two go, and what's said names the one that stayed.
    @Test func aMoveOfSeveralLeavesItWhereItIs() async throws {
        try await inTheDemo { rt, gateway in
            await rt.projects.refresh()
            let letter = try #require(rt.projects.projects.first { $0.id == "p_letter" })
            let was = try #require(try await kept(gateway)[botChat])
            let said = await ProjectMover.move([try row(nas), try row(botChat), try row(photos)], to: letter, runtime: rt)
            #expect(said == "\u{201C}Bot Chat\u{201D} stayed where it is. A Bot Chat can't be moved to a project.")
            let now = try await kept(gateway)
            #expect(now[nas]?.cwd == "/home/demo/writing" && now[photos]?.cwd == "/home/demo/writing")
            #expect(now[botChat] == was, "the Bot Chat was moved")
        }
    }

    /// Out of their project, the Bot Chat first. It stays in its project, and that isn't taken for a move that didn't work.
    @Test func aMoveOutOfAProjectLeavesItThere() async throws {
        try await inTheDemo { rt, gateway in
            await rt.projects.refresh()
            let was = try #require(try await kept(gateway)[botChat])
            let said = await ProjectMover.move([try row(botChat), try row(nas), try row(photos)], to: nil, runtime: rt)
            #expect(said == "\u{201C}Bot Chat\u{201D} stayed where it is. A Bot Chat can't be moved to a project.")
            let now = try await kept(gateway)
            #expect(now[nas]?.cwd == "/home/demo" && now[photos]?.cwd == "/home/demo")
            #expect(now[botChat] == was, "the Bot Chat was moved")
        }
    }

    /// Alone, as the chat's own menu moves it.
    @Test func itsOwnMenuDoesNotMoveIt() async throws {
        try await inTheDemo { rt, gateway in
            await rt.projects.refresh()
            let letter = try #require(rt.projects.projects.first { $0.id == "p_letter" })
            let was = try #require(try await kept(gateway)[botChat])
            let said = await ProjectMover.move([try row(botChat)], to: letter, runtime: rt)
            #expect(said == "A Bot Chat can't be moved to a project.")
            #expect(try await kept(gateway)[botChat] == was, "the Bot Chat was moved")
        }
    }

    // MARK: Rename

    /// From the title's field, as a command with a name, and as a bare one, which has the gateway find a name. It's said in the
    /// chat's banner, each time: a line in the chat isn't seen with "Show system notes" off.
    @Test func itKeepsItsName() async throws {
        try await inTheDemo { rt, gateway in
            let chat = try await rt.openChat(storedID: botChat, title: "Bot Chat", profile: "gizmo", waitForResume: true)
            try #require(chat.resumeError == nil)
            let sent = Methods()
            chat.gatewayStandIn = { [weak rt] method, params in
                sent.all.append(method)
                guard let rt else { throw SocketError.notConnected }
                return try await rt.rpc(method, params, owner: "gizmo")
            }
            let why = "A Bot Chat keeps its name."
            chat.banner = nil
            await chat.rename("Old notes")
            #expect(chat.banner == why, "the title's field")
            // A tab or a line break ends the command's name, too: past the app, the gateway would rename it.
            for command in ["/title Old notes", "/title", "/rename Old notes", "/title\tOld notes", "/rename\nOld notes"] {
                chat.banner = nil
                _ = await chat.send(command)
                #expect(chat.banner == why, "\(command.debugDescription)")
            }
            #expect(chat.title == "Bot Chat")
            #expect(try await kept(gateway)[botChat]?.title == "Bot Chat", "the Bot Chat was renamed")
            #expect(sent.all.filter { ["session.title", "session.mutate", "slash.exec", "command.dispatch"].contains($0) } == [])
            #expect(!lines(chat).contains("Renamed to Old notes"))
            #expect(!lines(chat).contains(why), "said twice")
        }
    }
    @MainActor private final class Methods { var all: [String] = [] }

    /// Any chat: a new name the gateway refuses isn't said to be there.
    @Test func aRefusedNameIsNotSaidToBeThere() async throws {
        try await inTheDemo { rt, _ in
            let chat = try await rt.openChat(storedID: nas, title: nil, profile: "gizmo", waitForResume: true)
            try #require(chat.resumeError == nil)
            let was = chat.title
            chat.gatewayStandIn = { [weak rt] method, params in
                if method == "session.title" { throw RPCError(code: 5000, message: "not now") }
                guard let rt else { throw SocketError.notConnected }
                return try await rt.rpc(method, params, owner: "gizmo")
            }
            _ = await chat.send("/title Slow disks")
            #expect(chat.title == was)
            #expect(!lines(chat).contains("Renamed to Slow disks"), "a refused name is said to be there")
            #expect(chat.banner == "The chat couldn't be renamed.")
            #expect(!lines(chat).contains("The chat couldn't be renamed."), "said twice")
        }
    }
}

#if os(iOS)
extension DemoNoTraceTests {
    /// The Watch only reads chats. A change of one that it hands to this iPhone isn't passed on: the check for a Bot Chat stands
    /// where the iPhone makes the change (#725). On the app's own model in the demo. Inside DemoNoTraceTests, whose tests run
    /// one at a time.
    @MainActor
    @Suite struct WatchChatChanges {
        private let botChat = "20261013_221000_gizmo1", budget = "20261011_090000_sprout"

        @Test func aChangeOfAChatIsNotPassedOn() async throws {
            try await SharedSessionGate.run {
                AppModel.demoNotificationsAskForTests = {}
                AppModel.activateStandInForTests = nil
                let model = AppModel.shared
                var failure: Error?
                do {
                    await model.startDemo()
                    let rt = try #require(model.runtime)
                    try #require(model.isInDemo)
                    let before = try await chats(rt)
                    try #require(before[botChat] != nil && before[budget]?.archived != true)
                    try await expectRefused("DELETE", botChat, body: nil, rt)
                    try await expectRefused("PATCH", budget, body: Data(#"{"archived": true}"#.utf8), rt)
                    let after = try await chats(rt)
                    #expect(Set(after.keys) == Set(before.keys), "the Watch's delete was passed on")
                    #expect(after[budget]?.archived == before[budget]?.archived, "the Watch's archive was passed on")
                    // The control: a read is.
                    let read = await WatchSync.handle(message("GET", "/api/sessions", nil, rt))
                    #expect(read["status"] as? Int == 200)
                } catch { failure = error }
                AppModel.activateStandInForTests = { _ in }
                await model.endDemo()
                AppModel.activateStandInForTests = nil
                AppModel.demoNotificationsAskForTests = nil
                if let failure { throw failure }
            }
        }

        private func chats(_ rt: GatewayRuntime) async throws -> [String: StoredSession] {
            let r: SessionListResponse = try await rt.api.get("/api/sessions", query: [URLQueryItem(name: "archived", value: "include")])
            return Dictionary(uniqueKeysWithValues: r.sessions.map { ($0.id, $0) })
        }

        private func message(_ method: String, _ path: String, _ body: Data?, _ rt: GatewayRuntime) -> [String: Any] {
            RelayWire.message(RelayedRequest(method: method, path: path, query: [], body: body, contentType: body == nil ? nil : "application/json", authenticated: true),
                              gateway: rt.connection.id.uuidString, inlineBody: body.map(RelayWire.compress))
        }

        private func expectRefused(_ method: String, _ id: String, body: Data?, _ rt: GatewayRuntime) async throws {
            let r = await WatchSync.handle(message(method, "/api/sessions/\(id)", body, rt))
            // An answer, not "the iPhone couldn't": the Watch would try its own way to the gateway then.
            #expect(r["ok"] as? Bool == true)
            #expect(r["status"] as? Int == 403, "\(method) got \(r["status"] ?? "no status")")
            let said = String(decoding: RelayWire.decompress(try #require(r["body"] as? Data)) ?? Data(), as: UTF8.self)
            #expect(said.contains("A chat can't be changed from the Watch. Use your iPhone."), "\(method) got \(said)")
        }
    }
}
#endif
