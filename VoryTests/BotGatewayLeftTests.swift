import Foundation
import SwiftUI
import Testing
@testable import Vory
@testable import VoryCore

/// Deleting, editing or renaming a bot when Vory went to another gateway after it was asked about (#933): nothing is sent,
/// and what is kept on this device for the other gateway's bot of that name stays. The gateway's answers are made in
/// process, by this suite's own protocol.
@MainActor
@Suite(.serialized) struct BotGatewayLeftTests {
    /// Refuses everything, so that a request shows and changes nothing on this device.
    final class Refusing: URLProtocol {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var seen: [String] = []
        static func reset() { lock.withLock { seen = [] } }
        static var asked: [String] { lock.withLock { seen } }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let url = request.url!
            Self.lock.withLock { Self.seen.append("\(request.httpMethod ?? "GET") \(url.path)") }
            let r = HTTPURLResponse(url: url, statusCode: 409, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(#"{"detail":"not now"}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    /// Each test's own defaults, taken away at its end.
    private let domain = "dev.vory.tests.botgateway." + UUID().uuidString
    private func clear() { UserDefaults.standard.removePersistentDomain(forName: domain) }

    private func runtime(of gateway: UUID = GatewayConnection.demoID) -> GatewayRuntime {
        Refusing.reset()
        let store = ConnectionStore(defaults: UserDefaults(suiteName: domain)!, connections: [])
        var connection = GatewayConnection.demo
        connection.id = gateway
        let rt = GatewayRuntime(connection: connection, store: store, transport: GatewayTransport(makeHTTPSession: {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.protocolClasses = [Refusing.self]
            return URLSession(configuration: cfg)
        }, makeFramePipe: { request, session in GatewayTransport.network.makeFramePipe(request, session) }, isInProcess: true))
        rt.socketEnabled = false
        return rt
    }

    @Test func aDeleteAnsweredOnAnotherGatewayIsNotSent() async throws {
        defer { clear() }
        let asked = runtime(), now = runtime()
        // A name of its own: one bot is deleted once at a time, and other suites delete theirs meanwhile.
        #expect(try await !BotDelete.delete("surveyor", runtime: asked, inUse: now))
        #expect(try await !BotDelete.delete("surveyor", runtime: asked, inUse: nil))
        #expect(Refusing.asked.isEmpty)
        // On the gateway it was asked on it is sent, and the gateway's answer comes back.
        await #expect(throws: HermesAPIError.self) { try await BotDelete.delete("surveyor", runtime: asked, inUse: asked) }
        #expect(Refusing.asked == ["DELETE /api/profiles/surveyor"])
    }

    @Test func anEditSavedOnAnotherGatewayIsNotSent() async throws {
        defer { clear() }
        let opened = runtime(), now = runtime()
        let bot = ProfileInfo(name: "coder"), edit = BotEdit(description: "Writes code", provider: "", model: "", look: .default)
        #expect(try await !edit.save(bot, runtime: opened, inUse: now))
        #expect(Refusing.asked.isEmpty)
        await #expect(throws: HermesAPIError.self) { try await edit.save(bot, runtime: opened, inUse: opened) }
        #expect(Refusing.asked == ["PUT /api/profiles/coder/description"])
    }

    @Test func aRenameConfirmedOnAnotherGatewayIsNotSent() async throws {
        defer { clear() }
        let opened = runtime(), now = runtime()
        #expect(try await BotRename.rename("coder", to: "architect", on: opened, inUse: now) == nil)
        #expect(Refusing.asked.isEmpty)
        await #expect(throws: HermesAPIError.self) { try await BotRename.rename("coder", to: "architect", on: opened, inUse: opened) }
        #expect(Refusing.asked == ["PATCH /api/profiles/coder"])
    }

    /// Signing in to a gateway again makes a new runtime, and a chat open since before keeps the old one. The card opened from
    /// it works on the new one, as it would close with the old.
    @Test func aCardFromAChatWorksOnItsGatewayAsItIsNow() {
        defer { clear() }
        let home = UUID(), before = runtime(of: home), again = runtime(of: home), other = runtime(of: UUID())
        #expect(ProfileInfoSheet.gateway(ofChat: before, inUse: again) === again)
        #expect(ProfileInfoSheet.gateway(ofChat: before, inUse: before) === before)
        #expect(ProfileInfoSheet.gateway(ofChat: before, inUse: other) === before)
        #expect(ProfileInfoSheet.gateway(ofChat: before, inUse: nil) === before)
        #expect(ProfileInfoSheet.gateway(ofChat: nil, inUse: other) === other)
        #expect(ProfileInfoSheet.gateway(ofChat: nil, inUse: nil) == nil)
    }

    /// The bot's card: the description, the default model and the typed instructions.
    @Test func whatACardSavesOnAnotherGatewayIsNotSent() async throws {
        defer { clear() }
        let opened = runtime(), now = runtime()
        let card = BotCardSave(bot: "default", runtime: opened)
        for inUse in [now, nil] {
            #expect(try await !card.description("Writes code", inUse: inUse))
            #expect(try await !card.model("m1", provider: "p1", inUse: inUse))
            #expect(try await !card.instructions("Be brief.", inUse: inUse))
        }
        #expect(Refusing.asked.isEmpty)
        await #expect(throws: HermesAPIError.self) { try await card.description("Writes code", inUse: opened) }
        await #expect(throws: HermesAPIError.self) { try await card.model("m1", provider: "p1", inUse: opened) }
        await #expect(throws: HermesAPIError.self) { try await card.instructions("Be brief.", inUse: opened) }
        #expect(Refusing.asked == ["PUT /api/profiles/default/description", "PUT /api/profiles/default/model", "PUT /api/profiles/default/soul"])
    }

    @Test func aChatDeletedFromABotsPageOnAnotherGatewayIsNotSent() async throws {
        defer { clear() }
        let opened = runtime(), now = runtime()
        let chat = StoredSession(id: "left-behind")
        #expect(try await !BotDetailView.delete(chat, of: "default", runtime: opened, inUse: now))
        #expect(try await !BotDetailView.delete(chat, of: "default", runtime: opened, inUse: nil))
        #expect(Refusing.asked.isEmpty)
        // On its own gateway it's sent once the gateway said that it's no Bot Chat. Nothing is connected here, so that's made up.
        let list = BotChatGateway()
        opened.botChats.gateway = list.gateway
        await #expect(throws: (any Error).self) { try await BotDetailView.delete(chat, of: "default", runtime: opened, inUse: opened) }
        #expect(!Refusing.asked.isEmpty && Refusing.asked.allSatisfy { $0.contains("/api/sessions/left-behind") }, "\(Refusing.asked)")
    }

    /// The card's look and names, with Vory on another gateway by then: its bot of that name keeps its own.
    @Test func whatACardKeepsHereIsItsOwnGateways() {
        let card = UUID(), now = UUID()
        let d = UserDefaults.standard
        let keys = [BotColors.storageKey, BotAvatarStore.storageKey]
        let before = keys.map { d.string(forKey: $0) }
        let gateway = BotLookGateway.current
        let names = "dev.vory.tests.botgateway.names." + UUID().uuidString
        let own = UserDefaults(suiteName: names)!
        let mine = BotLookGateway.key("default", gateway: card), other = BotLookGateway.key("default", gateway: now)
        defer {
            for (k, v) in zip(keys, before) { if let v { d.set(v, forKey: k) } else { d.removeObject(forKey: k) } }
            BotLookGateway.current = gateway
            own.removePersistentDomain(forName: names)
            BotLooksMirror.mirror()
        }
        BotLookGateway.current = now
        BotColors.save([other: "#654321"])
        BotNames.save([other: ["n": "Grace"]], own)

        BotColors.set(hex: "#123456", for: "default", gateway: card)
        #expect(BotColors.stored() == [mine: "#123456", other: "#654321"])
        #expect(BotColors.hex(for: "default", gateway: card) == "#123456")
        BotColors.reset(for: "default", gateway: card)
        #expect(BotColors.stored() == [other: "#654321"])

        BotNames.set(displayName: "Ada", title: nil, for: "default", own, gateway: card)
        #expect(BotNames.stored(own) == [mine: ["n": "Ada"], other: ["n": "Grace"]])
        #expect(BotNames.names(for: "default", own, gateway: card)?.displayName == "Ada")
    }

    /// A photo takes a while to come. When Vory has left the card's gateway by then, nothing is kept for either.
    @Test func aPhotoPickedOnACardIsItsOwnGateways() throws {
        let card = UUID(), now = UUID()
        let gateway = BotLookGateway.current
        let mine = try #require(BotAvatarStore.photoURL(forKey: BotLookGateway.key("default", gateway: card)))
        let other = try #require(BotAvatarStore.photoURL(forKey: BotLookGateway.key("default", gateway: now)))
        defer {
            for url in [mine, other] { try? FileManager.default.removeItem(at: url) }
            BotLookGateway.current = gateway
        }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { ctx in
            ctx.cgContext.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            ctx.cgContext.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        let photo = try #require(image.jpegData(compressionQuality: 0.8))
        func kept(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

        BotLookGateway.current = now
        #expect(try !BotAvatarStore.keepPicked(photo, for: "default", gateway: card))
        #expect(!kept(mine) && !kept(other))

        BotLookGateway.current = card
        #expect(try BotAvatarStore.keepPicked(photo, for: "default", gateway: card))
        #expect(kept(mine) && !kept(other))

        // "Back to the bot" takes the card's, and leaves the other gateway's.
        try Data("other".utf8).write(to: other)
        BotLookGateway.current = now
        BotAvatarStore.removePhoto(for: "default", gateway: card)
        #expect(!kept(mine) && kept(other))
    }

    /// A rename or a save that is answered after Vory went to another gateway: the looks go by the gateway it was sent to.
    @Test func theLookMovesOnTheGatewayTheRenameWasSentTo() {
        let sent = UUID(), now = UUID()
        let d = UserDefaults.standard
        let keys = [BotColors.storageKey, BotAvatarStore.storageKey]
        let before = keys.map { d.string(forKey: $0) }
        let gateway = BotLookGateway.current
        let names = "dev.vory.tests.botgateway.names." + UUID().uuidString
        let own = UserDefaults(suiteName: names)!
        let old = BotLookGateway.key("coder", gateway: sent), new = BotLookGateway.key("architect", gateway: sent)
        let other = BotLookGateway.key("coder", gateway: now)
        defer {
            for (k, v) in zip(keys, before) { if let v { d.set(v, forKey: k) } else { d.removeObject(forKey: k) } }
            for k in [old, new, other] { if let url = BotAvatarStore.photoURL(forKey: k) { try? FileManager.default.removeItem(at: url) } }
            BotLookGateway.current = gateway
            own.removePersistentDomain(forName: names)
            BotLooksMirror.mirror()
        }
        BotLookGateway.current = now
        BotColors.save([old: "#123456", other: "#654321"])
        BotAvatarStore.save([old: "photo", other: "photo"])
        BotNames.save([old: ["n": "Ada"], other: ["n": "Grace"]], own)
        for k in [old, other] { if let url = BotAvatarStore.photoURL(forKey: k) { try? Data(k.utf8).write(to: url) } }

        BotRename.moveLocalState(from: "coder", to: "architect", gateway: sent, defaults: own)

        #expect(BotColors.stored() == [new: "#123456", other: "#654321"])
        #expect(BotAvatarStore.stored() == [new: "photo", other: "photo"])
        #expect(BotNames.stored(own) == [new: ["n": "Ada"], other: ["n": "Grace"]])
        #expect(BotAvatarStore.photoURL(forKey: new).flatMap { try? Data(contentsOf: $0) } == Data(old.utf8))
        #expect(BotAvatarStore.photoURL(forKey: other).flatMap { try? Data(contentsOf: $0) } == Data(other.utf8))

        // Edit bot's look the same way.
        let edited = BotAvatarChoice(raw: "photo")
        BotAvatarStore.save([:])
        BotAvatarStore.set(edited, for: "coder", gateway: sent)
        #expect(BotAvatarStore.stored() == [old: edited.raw])
    }
}
