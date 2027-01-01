#if os(iOS)
import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// The line on Gateways when a removed gateway couldn't be told to stop notifying this device.
@MainActor @Suite(.serialized, .timeLimit(.minutes(5))) struct GatewayStillNotifiesTests {
    /// What the gateway does with the call that takes this device's file away.
    /// `runsElsewhere`: it runs from a folder that none of its bots has, and there is no file where its default bot is.
    enum Answer: Sendable, CaseIterable { case signedOut, cantDelete, namesNoFolder, deletes, hasNone, runsElsewhere }
    /// Where that one runs from. This device's file is there.
    nonisolated private static let elsewhere = "/srv/hermes"

    nonisolated private static func say(_ q: RecordedRequest, _ answer: Answer) -> String {
        if answer == .signedOut { return LoopbackHTTP.json(401, #"{"detail":"Unauthorized"}"#) }
        if q.path == "/api/profiles/active" { return LoopbackHTTP.json(200, #"{"active":"default","current":"\#(answer == .runsElsewhere ? "custom" : "default")"}"#) }
        if q.path == "/api/profiles" {
            let folder = answer == .namesNoFolder ? "" : #","path":"/home/hermes/.hermes""#
            return LoopbackHTTP.json(200, #"{"profiles":[{"name":"default","is_default":true\#(folder)}]}"#)
        }
        switch answer {
        case .cantDelete: return LoopbackHTTP.json(500, #"{"detail":"Could not delete path"}"#)
        case .runsElsewhere:
            let path = (try? JSONDecoder().decode(JSONValue.self, from: q.body))?["path"]?.stringValue ?? "no path"
            return path.hasPrefix(elsewhere + "/") ? LoopbackHTTP.json(200, #"{"ok":true}"#) : LoopbackHTTP.json(404, #"{"detail":"Path not found"}"#)
        case .hasNone: return LoopbackHTTP.json(404, #"{"detail":"Path not found"}"#)
        default: return LoopbackHTTP.json(200, #"{"ok":true}"#)
        }
    }

    /// Removes a saved gateway that answers like this. `connected`: it's in use and counts as connected, else it isn't open. `silent`:
    /// nothing it's asked is answered. `late`: its answer about the file comes only once the line is there.
    private func line(_ answer: Answer, after wait: TimeInterval = 0, token: String? = "made-up-device", on: Bool = true,
                      thenAnother: Bool = false, connected: Bool = false, silent: Bool = false, late: Bool = false) async throws -> String? {
        var line: String?
        try await SharedSessionGate.run {
        try await FirstUnlockSecretsTests.preserved {
            let domain = "dev.vory.tests.stillnotifies." + UUID().uuidString, settings = UserDefaults.standard
            let defaults = try #require(UserDefaults(suiteName: domain)), was = settings.object(forKey: PushRegistrar.enabledKey)
            let hold = GatewayGoneTests.Hold()
            let server = try LoopbackHTTP.redirector { q, _ in
                if silent || (late && q.method == "DELETE") { hold.wait() }
                if wait > 0 { Thread.sleep(forTimeInterval: wait) }
                return Self.say(q, answer)
            }
            AppModel.activateStandInForTests = { _ in }
            PushRegistrar.ownGatewaysForTests = [UUID()]
            settings.set(on, forKey: PushRegistrar.enabledKey)
            defer {
                hold.end()
                server.stop()
                AppModel.activateStandInForTests = nil
                PushRegistrar.ownGatewaysForTests = nil
                settings.set(was, forKey: PushRegistrar.enabledKey)
                defaults.removePersistentDomain(forName: domain)
            }
            let store = ConnectionStore(defaults: defaults, connections: [])
            store.remembered = RememberedSignInVault(backend: MemoryRememberedSignInBackend())
            let m = AppModel(store: store)
            m.push.deviceToken = token
            let address = try GatewayURL.normalize("http://127.0.0.1:\(server.port)")
            let saved = GatewayConnection(name: "cabin", gateway: address, authMode: .sessionToken)
            try store.upsert(saved, secrets: GatewaySecrets(sessionToken: "made-up"))
            if connected {
                let rt = GatewayRuntime(connection: saved, store: store)
                rt.socketEnabled = false
                m.useForTests(rt)
                rt.profileHome = "/home/hermes/.hermes"
                if answer == .runsElsewhere {
                    // As the opening does it with what the gateway says over its socket.
                    let bots: ProfilesResponse = try await rt.api.get("/api/profiles")
                    rt.profiles = bots.profiles
                    await rt.findCompanionHome(orElse: Self.elsewhere)
                    try #require(rt.profileHome == Self.elsewhere, "NOT TESTED: its folder is \(rt.profileHome ?? "not known")")
                }
                rt.socketState = .open
            }
            let before = server.count, start = ContinuousClock.now
            await m.deleteConnection(saved.id)
            let took = ContinuousClock.now - start
            if silent { #expect(took < .seconds(2) && store.connections.isEmpty, "the removal took \(took), \(store.connections.count) left on the list") }
            // The list of bots, the one it runs as, and then the file where the folder is known. A signed-out one or a slow one is asked
            // for the list alone. How a connected one is asked is no matter here.
            let calls = connected || answer == .signedOut || wait > 0 ? 1 : [.namesNoFolder, .runsElsewhere].contains(answer) ? 2 : 3
            let end = Date().addingTimeInterval(5)
            while server.count < before + calls, Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
            // What comes of the last answer, or of none within eight seconds.
            let over = Date().addingTimeInterval(wait > 0 || silent || late ? 11 : connected ? 3 : 0.3)
            while m.stillNotifies == nil, Date() < over { try? await Task.sleep(for: .milliseconds(20)) }
            let came = ContinuousClock.now - start
            let asked = server.count - before
            #expect(connected ? asked > 0 : asked == calls, "the gateway was asked \(server.requests.dropFirst(before).map(\.line)), not \(calls) times")
            // Such a slow one has answered nothing by then, so it's the time alone that brings the line.
            if wait > 8 { #expect(came > .seconds(6), "the line came after \(came)") }
            if late { try #require(m.stillNotifies == "cabin", "no line before the answer: it names \(m.stillNotifies ?? "nobody")") }
            if thenAnother {
                try #require(m.stillNotifies == "cabin", "no line before the next removal: it names \(m.stillNotifies ?? "nobody")")
                await m.deleteConnection(UUID())
            }
            if late {
                // It answers now. That takes the line away, or doesn't bring it back.
                hold.end()
                let settled = Date().addingTimeInterval(3)
                while (m.stillNotifies == nil) == thenAnother, Date() < settled { try? await Task.sleep(for: .milliseconds(20)) }
            }
            line = m.stillNotifies
        }
        }
        return line
    }

    @Test(arguments: Answer.allCases) func itStandsThereOnlyWhenTheFileMayStillBeThere(answer: Answer) async throws {
        let stays = [.signedOut, .cantDelete, .namesNoFolder, .runsElsewhere].contains(answer)
        let name = try await line(answer)
        #expect(name == (stays ? "cabin" : nil), "\(answer): the line names \(name ?? "nobody")")
    }

    /// Without notifications there's nothing to warn about: turned off in Vory, or never allowed on this device.
    @Test func notWithoutNotifications() async throws {
        let off = try await line(.signedOut, on: false), never = try await line(.signedOut, token: nil)
        #expect(off == nil, "turned off: the line names \(off ?? "nobody")")
        #expect(never == nil, "never allowed: the line names \(never ?? "nobody")")
    }

    @Test func itGoesWithTheNextRemoval() async throws {
        let name = try await line(.signedOut, thenAnother: true)
        #expect(name == nil, "the line names \(name ?? "nobody")")
    }

    /// The gateway takes twelve seconds over its answer, and the line is there before that: it comes after eight, not at once.
    @Test func theLineComesAfterEightSeconds() async throws {
        let name = try await line(.deletes, after: 12)
        #expect(name == "cabin", "the line names \(name ?? "nobody")")
    }

    /// It still counts as connected, and nothing comes back any more: this device has just lost its network, or that computer went to
    /// sleep. It's off the list at once, and the line is there once eight seconds are over.
    @Test func aConnectedOneThatDoesntAnswerAnyMoreIsNamedToo() async throws {
        let name = try await line(.deletes, connected: true, silent: true)
        #expect(name == "cabin", "the line names \(name ?? "nobody")")
    }

    /// Connected, a gateway says where it runs from, even if none of its bots has that folder. The file is there, and it goes.
    @Test func aConnectedOneThatRunsElsewhereIsTold() async throws {
        let name = try await line(.runsElsewhere, connected: true)
        #expect(name == nil, "the line names \(name ?? "nobody")")
    }

    /// The gateway says late that the file is gone. The line was there by then, and isn't true any more.
    @Test func theLineGoesWhenTheAnswerComesLate() async throws {
        let name = try await line(.deletes, late: true)
        #expect(name == nil, "the line names \(name ?? "nobody")")
    }

    /// The line has gone with another removal, or with this gateway added again and removed. Then the first try hears its "no".
    @Test func aLateNoDoesntBringTheLineBack() async throws {
        let name = try await line(.cantDelete, thenAnother: true, late: true)
        #expect(name == nil, "the line names \(name ?? "nobody")")
    }

    /// The person may leave the app right after a removal. The try has time of its own from iOS, and gives it back once it's over.
    @Test func theTryGoesOnWhenTheAppIsLeft() async throws {
        let held = BackgroundTimeTests.Box<TimeInterval>(), was = BackgroundTime.system
        BackgroundTime.system = { name, block in
            guard name == "vory.gateway.removed" else { return was(name, block) }
            let start = Date()
            DispatchQueue.global().async {
                block(false)
                held.append(Date().timeIntervalSince(start))
            }
        }
        defer { BackgroundTime.system = was }
        // The gateway takes a second over its answer.
        let name = try await line(.signedOut, after: 1)
        #expect(name == "cabin", "the line names \(name ?? "nobody")")
        let end = Date().addingTimeInterval(5)
        while held.all.isEmpty, Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
        let times = held.all
        #expect(times.count == 1 && (times.first ?? 0) > 0.9, "the time was held \(times.count) times: \(times) seconds")
    }

    // MARK: Which folder counts, and whose line it is

    private let device = GatewayGoneTests()

    /// Runs `body` with nothing saved. Notifications are on, and this device has a token.
    private func notified(_ body: (AppModel) async throws -> Void) async throws {
        try await device.onADevice { m in
            let settings = UserDefaults.standard, was = settings.object(forKey: PushRegistrar.enabledKey)
            settings.set(true, forKey: PushRegistrar.enabledKey)
            defer { settings.set(was, forKey: PushRegistrar.enabledKey) }
            m.push.deviceToken = "made-up-device"
            try await body(m)
        }
    }
    /// Who the line names, once it's there or the time is over.
    private func named(on m: AppModel, within seconds: TimeInterval) async -> String {
        let end = Date().addingTimeInterval(seconds)
        while m.stillNotifies == nil, Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
        return m.stillNotifies ?? "nobody"
    }

    /// The gateway doesn't say where it runs from: only that none of its bots has that folder, or nothing at all. So all that's known is
    /// its default bot's folder. That bot has a gateway of its own that's saved here too, and its file stays, or it would go quiet. The
    /// removed one may go on notifying, and the line says so.
    @Test(arguments: ["custom", ""]) func anotherGatewaysFileIsntTakenOnAGuess(runsAs bot: String) async throws {
        try await notified { m in
            let others = device.mine(in: GatewayGoneTests.own, on: m), its = device.mine(in: Self.elsewhere, on: m)
            let gateway = GatewayGoneTests.Gateway(files: [others, its], runsAs: bot)
            let server = try LoopbackHTTP.redirector { q, _ in gateway.answer(q) }
            defer { server.stop() }
            _ = try device.save("the default bot's", at: 1, on: m)
            let saved = try device.save("cabin", at: server.port, on: m)
            await m.deleteConnection(saved.id)
            let name = await named(on: m, within: 3)
            try #require(server.requests.contains { $0.path == "/api/profiles/active" }, "NOT TESTED: it was asked \(server.requests.map(\.line))")
            let there = gateway.left.map { $0 == others ? "the other one's" : "its own" }
            #expect(there == ["the other one's", "its own"], "left there: \(there)")
            #expect(name == "cabin", "the line names \(name)")
        }
    }

    /// The gateway has named its folder over its connection, and its list of bots comes back empty when it's removed. The folder counts all
    /// the same: this device's file goes, and there's no line. There's none either where the file is gone already.
    @Test(arguments: [true, false]) func theFolderItNamedCountsWithoutItsBots(hasTheFile: Bool) async throws {
        try await notified { m in
            let others = device.others(in: Self.elsewhere), mine = device.mine(in: Self.elsewhere, on: m)
            let gateway = GatewayGoneTests.Gateway(files: hasTheFile ? [mine, others] : [others], runsAs: "custom")
            let server = try LoopbackHTTP.redirector { q, _ in gateway.answer(q) }
            defer { server.stop() }
            let saved = try device.save("cabin", at: server.port, on: m), rt = device.use(saved, on: m)
            // As the opening does it with what the gateway says over its socket.
            let bots: ProfilesResponse = try await rt.api.get("/api/profiles")
            rt.profiles = bots.profiles
            await rt.findCompanionHome(orElse: Self.elsewhere)
            rt.socketState = .open
            try #require(rt.ownHome == Self.elsewhere, "NOT TESTED: its folder is \(rt.ownHome ?? "not known")")
            gateway.hasNoBots()
            let before = server.requests.count
            await m.deleteConnection(saved.id)
            func asked() -> [String] { server.requests.dropFirst(before).map(\.line) }
            let end = Date().addingTimeInterval(3)
            while !asked().contains(where: { $0.hasPrefix("DELETE ") }), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
            // What comes of that answer.
            let name = await named(on: m, within: 0.5)
            let there = gateway.left.map { $0 == mine ? "mine" : "the other device's" }
            #expect(there == ["the other device's"], "left there: \(there), after \(asked())")
            #expect(name == "nobody", "the line names \(name)")
        }
    }

    /// The first gateway is removed before this device has its token, so there's no line about that one. The second one has its line, and
    /// keeps it when the first try ends behind it: with a "no", or with the end of its eight seconds.
    @Test(arguments: ["a no", "eight seconds"]) func oneWithoutALineLeavesAnothers(ends how: String) async throws {
        try await notified { m in
            let hold = GatewayGoneTests.Hold()
            let slow = try LoopbackHTTP.redirector { _, _ in
                hold.wait()
                return LoopbackHTTP.json(401, #"{"detail":"Unauthorized"}"#)
            }
            let quick = try LoopbackHTTP.redirector { _, _ in LoopbackHTTP.json(401, #"{"detail":"Unauthorized"}"#) }
            defer { hold.end(); slow.stop(); quick.stop() }
            let first = try device.save("first", at: slow.port, on: m), second = try device.save("cabin", at: quick.port, on: m)
            m.push.deviceToken = nil
            let start = Date()
            await m.deleteConnection(first.id)
            while slow.count == 0, Date() < start.addingTimeInterval(5) { try? await Task.sleep(for: .milliseconds(20)) }
            try #require(slow.count > 0, "NOT TESTED: the first one wasn't asked")
            m.push.deviceToken = "made-up-device"
            await m.deleteConnection(second.id)
            let before = await named(on: m, within: 5)
            try #require(before == "cabin", "NOT TESTED: the line names \(before) before the first try ends")
            if how == "a no" { hold.end() }
            let end = how == "a no" ? Date().addingTimeInterval(2) : start.addingTimeInterval(10)
            while m.stillNotifies == "cabin", Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
            #expect(m.stillNotifies == "cabin", "after \(how) the line names \(m.stillNotifies ?? "nobody")")
        }
    }
}
#endif
