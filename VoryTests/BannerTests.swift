import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// What stands above the message box, when two have something to say. What came of something just done here is about the
/// person's own words or files, so nothing else writes over it: the connection's words and the gateway's own notices wait
/// behind it. And the gateway takes back only its own.
@MainActor @Suite struct BannerTests {
    typealias Gateway = ReclaimingGateway
    static let cameBack = "Your message wasn't sent. The gateway didn't answer in time."
    static let lowDisk = "Low disk space on the gateway"

    private func show(_ c: ChatSession, _ text: String, key: String?) {
        var p: [String: JSONValue] = ["text": .string(text), "level": "warn", "kind": "sticky"]
        if let key { p["key"] = .string(key) }
        c.handle(event: GatewayEvent(type: "notification.show", sessionID: c.runtimeID, payload: .object(p)))
    }

    private func clear(_ c: ChatSession, key: String?) {
        c.handle(event: GatewayEvent(type: "notification.clear", sessionID: c.runtimeID, payload: .object(key.map { ["key": .string($0)] } ?? [:])))
    }

    private func isLetGo(_ words: String?) -> Bool { words?.contains("reclaimed this session") == true }

    // MARK: The gateway's own notices

    @Test func theGatewayTakesBackOnlyItsOwn() async throws {
        let (c, _) = try await Gateway.attachedChat()
        c.banner = Self.cameBack
        clear(c, key: "agent.build_slow")
        #expect(c.banner == Self.cameBack, "why a message came back was taken away: \(c.banner ?? "none")")
    }

    @Test func aNoticeGoesByItsKey() async throws {
        let (c, _) = try await Gateway.attachedChat()
        show(c, Self.lowDisk, key: "sessions.auto_prune")
        clear(c, key: "agent.build_slow")
        #expect(c.banner == Self.lowDisk, "another notice's end took it away: \(c.banner ?? "none")")
        clear(c, key: "sessions.auto_prune")
        #expect(c.banner == nil)
    }

    /// Where one of the two names no key, it's taken as that notice's.
    @Test(arguments: [("a", nil), (nil, "a"), (nil, nil)] as [(String?, String?)])
    func withoutAKeyTheLastOneGoes(shown: String?, cleared: String?) async throws {
        let (c, _) = try await Gateway.attachedChat()
        show(c, Self.lowDisk, key: shown)
        #expect(c.banner == Self.lowDisk)
        clear(c, key: cleared)
        #expect(c.banner == nil)
    }

    /// `cleared`: the key of the notice the gateway takes back meanwhile, if it does.
    @Test(arguments: [nil, "a", "b"] as [String?]) func aNoticeWaitsBehindWhatCameBack(cleared: String?) async throws {
        let (c, _) = try await Gateway.attachedChat()
        c.banner = Self.cameBack
        show(c, Self.lowDisk, key: "a")
        #expect(c.banner == Self.cameBack, "a notice wrote over it: \(c.banner ?? "none")")
        if let cleared { clear(c, key: cleared) }
        #expect(c.banner == Self.cameBack, "a notice's end took it away: \(c.banner ?? "none")")
        // The person closes it.
        c.banner = nil
        #expect(c.banner == (cleared == "a" ? nil : Self.lowDisk))
        c.banner = nil
        #expect(c.banner == nil)
    }

    // MARK: The connection

    @Test func thatItWasLetGoWaitsBehindWhatCameBack() async throws {
        let (c, gateway) = try await Gateway.attachedChat()
        c.banner = Self.cameBack
        gateway.letsGo(c)
        #expect(c.banner == Self.cameBack, "the connection's words wrote over it: \(c.banner ?? "none")")
        c.banner = nil
        #expect(isLetGo(c.banner), "nothing says that the chat was let go: \(c.banner ?? "none")")
    }

    /// Attached again, there's nothing left to say about the connection. Why the earlier message came back still holds.
    @Test func onceAttachedOnlyWhatCameBackIsLeft() async throws {
        let (c, gateway) = try await Gateway.attachedChat()
        c.banner = Self.cameBack
        gateway.letsGo(c)
        #expect(await c.send("hello") == nil, "\(gateway.soFar)")
        #expect(c.banner == Self.cameBack, "\(gateway.soFar)")
        c.banner = nil
        #expect(c.banner == nil, "it still says that the chat was let go")
    }

    @Test func thatItIsGoneWaitsBehindWhatCameBack() async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        c.banner = Self.cameBack
        gateway.refusesAttach = true
        gateway.refusal = "session not found"
        #expect(await c.send("hello") == .notSent(ChatSession.goneBanner), "\(gateway.soFar)")
        #expect(c.banner == Self.cameBack, "\(gateway.soFar)")
        c.banner = nil
        #expect(c.banner == ChatSession.goneBanner)
    }

    /// The box says why the message came back, and that's that the chat is gone: closed once, it's closed.
    @Test func whatWasSaidWithItIsNotSaidAgain() async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        c.banner = Self.cameBack
        gateway.refusesAttach = true
        gateway.refusal = "session not found"
        guard case .notSent(let why)? = await c.send("hello") else { Issue.record("CASE NOT MADE: it went. \(gateway.soFar)"); return }
        c.banner = ChatSession.notSentLine(why)
        #expect(c.banner == "Your message wasn't sent. " + ChatSession.goneBanner)
        c.banner = nil
        #expect(c.banner == nil, "said twice: \(c.banner ?? "none")")
    }

    // MARK: A Stop, and a model

    /// A refused Stop's words go with the reply, by themselves. What waited comes up then.
    @Test func whatWaitedComesUpOnceTheStopIsOver() async throws {
        let (c, _) = try await Gateway.attachedChat()
        #expect(await c.send("hello") == nil)
        let gateway = try #require(c.gatewayStandIn)
        c.gatewayStandIn = { method, params in
            if method == "session.interrupt" { throw RPCError(code: 5000, message: "not now") }
            return try await gateway(method, params)
        }
        let refused = await c.stop()
        try #require(refused != nil && c.banner == refused, "CASE NOT MADE: the Stop wasn't refused")
        show(c, Self.lowDisk, key: "a")
        #expect(c.banner == refused, "a notice wrote over it: \(c.banner ?? "none")")
        c.handle(event: GatewayEvent(type: "message.complete", sessionID: c.runtimeID, payload: .object(["status": .string("complete")])))
        #expect(c.banner == Self.lowDisk)
    }

    /// Nothing came back there, so it gives way to the connection at once.
    @Test func aModelsLineGivesWay() async throws {
        let (c, gateway) = try await Gateway.attachedChat()
        let stand = try #require(c.gatewayStandIn)
        c.gatewayStandIn = { method, params in
            method == "config.set" ? .object(["deferred": .bool(true)]) : try await stand(method, params)
        }
        try await c.setModel(provider: nil, model: "other")
        #expect(c.banner == "Model change applies at the next turn.")
        gateway.letsGo(c)
        #expect(isLetGo(c.banner), "\(c.banner ?? "none")")
    }

    /// The question's token is for the live id that's over: a yes would be refused. So it goes, and the line says so.
    @Test func aModelsQuestionGoesWithTheLiveID() async throws {
        let (c, gateway) = try await Gateway.attachedChat()
        c.offerModelConfirmation(ChatSession.ModelConfirmation(model: "big", provider: nil, message: "Sure?"), provider: nil, model: "big", token: "t")
        let asked = try #require(c.pendingModelConfirmation)
        let wait = Task { await c.modelConfirmationAnswer(asked) }
        await Task.yield()
        gateway.letsGo(c)
        #expect(c.pendingModelConfirmation == nil, "it still asks")
        #expect(!c.acceptModelConfirmation(asked), "a yes went out for the old live id")
        #expect(await wait.value == false)
        #expect(c.banner == "The model wasn't changed. The gateway closed this chat in the meantime.")
        c.banner = nil
        #expect(isLetGo(c.banner))
    }

    /// A message had come back, and nobody has read that yet: the model's line waits behind it. That the chat was let go doesn't push it out.
    @Test func aModelsLineWaitsBehindWhatCameBack() async throws {
        let (c, gateway) = try await Gateway.attachedChat()
        c.offerModelConfirmation(ChatSession.ModelConfirmation(model: "big", provider: nil, message: "Sure?"), provider: nil, model: "big", token: "t")
        try #require(c.pendingModelConfirmation != nil, "NOT TESTED: nothing was asked")
        c.banner = Self.cameBack
        gateway.letsGo(c)
        #expect(c.banner == Self.cameBack, "\(c.banner ?? "none")")
        c.banner = nil
        #expect(c.banner == "The model wasn't changed. The gateway closed this chat in the meantime.", "\(c.banner ?? "none")")
        c.banner = nil
        #expect(c.banner == nil, "\(c.banner ?? "none")")
    }

    // MARK: As it was

    @Test func aNewerWordTakesTheOldersPlace() async throws {
        let (c, _) = try await Gateway.attachedChat()
        show(c, "one", key: "a")
        show(c, "two", key: "b")
        #expect(c.banner == "two")
        c.banner = Self.cameBack
        #expect(c.banner == Self.cameBack)
        c.banner = "Nothing to paste."
        #expect(c.banner == "Nothing to paste.")
        c.banner = nil
        #expect(c.banner == nil)
    }
}
