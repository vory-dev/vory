#if os(iOS)
import SwiftUI
import Testing
import UIKit
import Vision
@testable import Vory
@testable import VoryCore

/// #936: a page is made anew while its route stays on the path (the open Duo turned, an iPad's window made narrow or wide).
/// A new chat's page then asked for its chat again and sent its first message again. The Chats page stands here on a wire that
/// counts, and goes from one column to two and back: what counts is how many chats were made and how many messages went.
@MainActor @Suite(.serialized) struct NewChatOnceTests {
    static let words = "Plan the week"
    static let elsewhere = "This chat was started on another gateway"

    private static func newMessage(voice: Bool = false, with file: URL? = nil) -> ChatRoute {
        var route = ChatRoute(storedID: nil, title: nil, initialText: words, startVoice: voice)
        if let file { route.initialAttachments = [AttachmentPreview(id: "picked", name: "picked.png", kind: .image, localURL: file)] }
        return route
    }

    private static func pickedFile() throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("picked-\(UUID().uuidString).png")
        try Data("not a picture".utf8).write(to: file)
        return file
    }

    /// `body` with the Chats page up, starting wide or narrow, over a gateway of its own.
    private func onThePage(wide: Bool, _ body: (ChatsPage) async throws -> Void) async throws {
        try await SharedSessionGate.run {
            let page = try await ChatsPage(wide: wide)
            do { try await body(page) } catch { await page.close(); throw error }
            await page.close()
        }
    }

    /// What the others go by: with no page up a turn isn't judged, and a page that's up is found, has its words read, and is the
    /// same one until it's turned.
    @Test(arguments: [true, false]) func aPageIsFoundWhileItsUp(wide: Bool) async throws {
        try await onThePage(wide: wide) { page in
            var stopped = ""
            do { try await page.turnToAPageMadeAnew() } catch let stop as ChatsPage.NeverCame { stopped = stop.description }
            #expect(stopped.hasPrefix("never came: a page to turn, by a chat's thread; in the window: a chat's thread 0"), "it was judged without a page: \(stopped)")
            page.open(Self.newMessage())
            try await page.until("the first message") { page.gateway.sends == [Self.words] }
            try await page.until("the chat on the page") { page.isUp(.chat) }
            let up = page.signs(of: .chat)
            try await page.settle()
            let later = page.signs(of: .chat)
            #expect(up.count == 1 && later.count == 1 && up.first === later.first, "another page without a turn: \(up.count), then \(later.count)")
            let said = try page.words()
            #expect(said.contains(Self.words), "the message isn't read off the page: \(said)")
        }
    }

    @Test(arguments: [true, false]) func turnedAfterTheFirstMessage(wide: Bool) async throws {
        try await onThePage(wide: wide) { page in
            page.open(Self.newMessage())
            try await page.until("the first message") { page.gateway.sends == [Self.words] }
            let chat = try #require(page.model.visibleChat)
            for _ in 0..<2 {
                try await page.turnToAPageMadeAnew()
                #expect(page.gateway.made == 1, "another chat was made")
                #expect(page.gateway.sends == [Self.words], "the first message went again")
                #expect(page.model.visibleChat === chat, "the page shows another chat")
            }
        }
    }

    @Test(arguments: [true, false]) func turnedWhileTheChatIsBeingMade(wide: Bool) async throws {
        try await onThePage(wide: wide) { page in
            page.gateway.hold("session.create")
            page.open(Self.newMessage())
            try await page.until("the ask for a chat") { page.gateway.made == 1 }
            try await page.turn()
            page.gateway.release()
            try await page.until("the chat on the page") { page.isUp(.chat) }
            try await page.settle()
            #expect(page.gateway.made == 1, "another chat was made")
            #expect(page.gateway.sends == [Self.words], "the first message didn't go once")
        }
    }

    @Test(arguments: [true, false]) func turnedWhileItsFileIsOnTheWay(wide: Bool) async throws {
        let file = try Self.pickedFile()
        defer { try? FileManager.default.removeItem(at: file) }
        try await onThePage(wide: wide) { page in
            page.gateway.hold("image.attach_bytes")
            page.open(Self.newMessage(with: file))
            try await page.until("the file on its way") { page.gateway.count("image.attach_bytes") == 1 }
            try await page.turnToAPageMadeAnew()
            page.gateway.release()
            try await page.until("the first message") { !page.gateway.sends.isEmpty }
            try await page.settle()
            #expect(page.gateway.made == 1, "another chat was made")
            #expect(page.gateway.count("image.attach_bytes") == 1, "the file didn't go once")
            #expect(page.gateway.sends == [Self.words], "the first message didn't go once")
        }
    }

    @Test(arguments: [true, false]) func aGroupsFirstMessageGoesOnce(wide: Bool) async throws {
        try await onThePage(wide: wide) { page in
            page.open(RoomRoute(room: ChatsPage.room, initialText: Self.words))
            try await page.until("the group's first message") { page.gateway.count("groups.send") == 1 && page.field != nil }
            for _ in 0..<2 {
                try await page.turnToAPageMadeAnew(.group)
                #expect(page.gateway.count("groups.send") == 1, "the group's first message went again")
            }
        }
    }

    @Test func wordsTypedToAGroupAreThereAfterATurn() async throws {
        try await onThePage(wide: true) { page in
            page.open(RoomRoute(room: ChatsPage.room, initialText: nil))
            try await page.until("the group") { page.field != nil }
            page.field?.insertText("Half a thought")
            try await page.settle()
            try await page.turnToAPageMadeAnew(.group)
            #expect(page.field?.text == "Half a thought")
        }
    }

    /// Ended by the person, voice mode doesn't start again with the page. (On this wire it's the demo's: no microphone.)
    @Test(arguments: [true, false]) func voiceModeStartsOnce(wide: Bool) async throws {
        try await onThePage(wide: wide) { page in
            page.open(Self.newMessage(voice: true))
            try await page.until("voice mode") { HandsFreeSession.shared.isActive }
            HandsFreeSession.shared.end()
            try await page.until("voice mode's end") { !HandsFreeSession.shared.isActive }
            let sends = page.gateway.sends
            try await page.turnToAPageMadeAnew()
            #expect(!HandsFreeSession.shared.isActive, "voice mode started again")
            #expect(page.gateway.made == 1, "another chat was made")
            #expect(page.gateway.sends == sends, "something was sent again")
        }
    }

    /// Another gateway in use, then a turn: the chat and its message stay where they were, and are there again with theirs.
    @Test(arguments: [true, false]) func anotherGatewayGetsNeitherTheChatNorTheMessage(wide: Bool) async throws {
        try await onThePage(wide: wide) { page in
            page.open(Self.newMessage())
            try await page.until("the first message") { page.gateway.sends == [Self.words] }
            let chat = try #require(page.model.visibleChat)
            let first = page.runtime
            let (other, theirs) = try await ChatsPage.gateway("second")
            page.model.takeForTests(other)
            try await page.turn()
            try await page.settle()
            #expect(theirs.made == 0, "a chat was made on the other gateway")
            #expect(theirs.sends.isEmpty, "the message went to the other gateway")
            let said = try page.words()
            #expect(said.contains(Self.elsewhere), "the page doesn't say where the chat is: \(said)")
            page.model.takeForTests(first)
            try await page.turn()
            try await page.until("the chat on the page") { page.model.visibleChat === chat && page.isUp(.chat) }
            try await page.settle()
            #expect(page.gateway.made == 1 && page.gateway.sends == [Self.words])
            let back = try page.words()
            #expect(!back.contains(Self.elsewhere), "the page still says the chat is elsewhere: \(back)")
            await other.stop()
        }
    }

    @Test(arguments: [true, false]) func twoNewMessagesStayTwo(wide: Bool) async throws {
        try await onThePage(wide: wide) { page in
            page.open(Self.newMessage())
            try await page.until("the first one's message") { page.gateway.sends.count == 1 }
            let first = try #require(page.model.visibleChat)
            page.open(Self.newMessage())
            try await page.until("the second one's message") { page.gateway.sends.count == 2 }
            try await page.until("the second one") { page.model.visibleChat.map { $0 !== first } ?? false }
            let second = try #require(page.model.visibleChat)
            try await page.turnToAPageMadeAnew()
            #expect(page.model.visibleChat === second)
            // One column: the second stands over the first, whose page is made anew as well.
            if !wide {
                page.model.chatPath.removeLast()
                try await page.until("the first one again") { page.model.visibleChat.map { $0 !== second } ?? false }
                try await page.settle()
                #expect(page.model.visibleChat === first)
            }
            #expect(page.gateway.made == 2)
            #expect(page.gateway.sends == [Self.words, Self.words])
        }
    }

    /// The gateway's question about the model, met with a turn: nothing goes before the answer, and then it goes once.
    @Test(arguments: [true, false]) func turnedBeforeAnAnswerAboutTheModel(wide: Bool) async throws {
        try await onThePage(wide: wide) { page in
            let chat = try await openAskedAboutTheModel(on: page)
            try await page.turnToAPageMadeAnew()
            #expect(page.gateway.made == 1, "another chat was made")
            #expect(page.gateway.sends.isEmpty, "the message didn't wait for the answer")
            #expect(chat.pendingModelConfirmation != nil, "the question went")
            chat.cancelModelConfirmation()
            try await page.until("the first message") { !page.gateway.sends.isEmpty }
            try await page.settle()
            #expect(page.gateway.sends == [Self.words])
        }
    }

    /// Left with the question up. The system drops a change of the path that meets a page or an alert still coming up, so both
    /// have to stand before it's left.
    @Test(arguments: [true, false]) func leftBeforeAnAnswerAboutTheModelNothingGoes(wide: Bool) async throws {
        try await onThePage(wide: wide) { page in
            let chat = try await openAskedAboutTheModel(on: page)
            try await page.until("the question on the screen") { page.isAsking }
            try await page.settle()
            try #require(page.isUp(.chat) && page.isAsking && chat.pendingModelConfirmation != nil, "the question wasn't up when the page was left")
            page.model.chatPath = NavigationPath()
            try await page.until("the page gone") { !page.isUp(.chat) }
            try await page.settle()
            #expect(chat.pendingModelConfirmation != nil, "the question went")
            #expect(page.gateway.made == 1 && page.gateway.sends.isEmpty, "something went without an answer")
        }
    }

    /// Signed in again while the question is up: after the answer the page goes on with the chat as the new connection opens it,
    /// and what was written goes there, once.
    @Test(arguments: [true, false]) func signedInAgainBeforeAnAnswerAboutTheModel(wide: Bool) async throws {
        try await onThePage(wide: wide) { page in
            let chat = try await openAskedAboutTheModel(on: page)
            let (again, its) = try await ChatsPage.gateway("first", as: page.runtime.connection)
            page.model.takeForTests(again)
            try await page.settle()
            #expect(page.gateway.sends.isEmpty && its.sends.isEmpty, "the message didn't wait for the answer")
            chat.cancelModelConfirmation()
            try await page.until("the first message over the new connection") { !its.sends.isEmpty }
            try await page.settle()
            #expect(page.gateway.made == 1 && its.made == 0, "another chat was made")
            #expect(its.sends == [Self.words] && page.gateway.sends.isEmpty, "the message didn't go once, over the new connection")
            #expect(page.model.visibleChat?.runtime === again, "the page has the chat of the connection before")
            await again.stop()
        }
    }

    /// The sheet's new chat up on the page, with the gateway's question about its model.
    private func openAskedAboutTheModel(on page: ChatsPage) async throws -> ChatSession {
        page.gateway.hold("config.set")
        var route = Self.newMessage()
        route.initialModel = ChatSession.ModelPick(provider: "unit", model: "dear")
        page.open(route)
        try await page.until("the model's pick") { page.gateway.count("config.set") == 1 }
        let chat = try #require(page.runtime.chats.first)
        chat.offerModelConfirmation(.init(model: "dear", provider: "unit", message: "Sure?"), provider: "unit", model: "dear", token: "t")
        page.gateway.release()
        try await page.until("the chat on the page") { page.isUp(.chat) }
        return chat
    }

    /// "Start voice mode", then Back while its chat is being made: the request goes with that chat, and the next one opened
    /// doesn't find it waiting.
    @Test(arguments: [true, false]) func voiceModeAskedForAChatThatWasLeftIsntTheNextOnes(wide: Bool) async throws {
        try await onThePage(wide: wide) { page in
            page.gateway.hold("session.create")
            page.model.requestVoiceMode()
            try await page.until("the ask for the chat with voice mode") { page.gateway.made == 1 }
            try await page.settle()
            page.model.chatPath = NavigationPath()
            try await page.settle()
            page.gateway.release()
            page.open(ChatRoute(storedID: nil))
            try await page.until("the next chat") { page.gateway.made == 2 && page.isUp(.chat) }
            try await page.settle()
            #expect(!HandsFreeSession.shared.isActive, "voice mode started in a chat nobody asked it for")
        }
    }

    /// Turned while that chat is being made, the page made anew has the request.
    @Test(arguments: [true, false]) func voiceModeAskedForStartsAfterATurn(wide: Bool) async throws {
        try await onThePage(wide: wide) { page in
            page.gateway.hold("session.create")
            page.model.requestVoiceMode()
            try await page.until("the ask for the chat with voice mode") { page.gateway.made == 1 }
            try await page.turn()
            #expect(!HandsFreeSession.shared.isActive)
            page.gateway.release()
            try await page.until("voice mode") { HandsFreeSession.shared.isActive }
            try await page.settle()
            #expect(page.gateway.made == 1, "another chat was made")
            #expect(page.model.visibleChat.map { HandsFreeSession.shared.isActive(for: $0) } == true, "voice mode is on in another chat")
        }
    }

    /// Another gateway in use while the chat is being made. What comes late from the first one stays there: a page that's made
    /// anew says so, or has a blank chat of the second one's own, and back on the first one it has the first one's. What was
    /// written, and its file, wait for that.
    @Test(arguments: [true, false], [true, false]) func aChatStillBeingMadeStaysOnItsGateway(wide: Bool, written: Bool) async throws {
        let file = try Self.pickedFile()
        defer { try? FileManager.default.removeItem(at: file) }
        try await onThePage(wide: wide) { page in
            page.gateway.hold("session.create")
            page.open(written ? Self.newMessage(with: file) : ChatRoute(storedID: nil))
            try await page.until("the ask for a chat") { page.gateway.made == 1 }
            let first = page.runtime, sent = written ? [Self.words] : []
            let (other, theirs) = try await ChatsPage.gateway("second")
            page.model.takeForTests(other)
            try await page.turn()
            if !written {
                try? await page.until("a chat on the second gateway") { theirs.made == 1 && page.isUp(.chat) }
                #expect(theirs.made == 1, "the page waited for the first gateway's chat")
            }
            page.gateway.release()
            try await page.until("the first gateway's chat") { first.chats.count == 1 }
            try await page.settle()
            #expect(page.model.visibleChat?.runtime !== first, "the page on the second gateway has the first one's chat")
            if written {
                #expect(page.gateway.sends.isEmpty, "the message went while another gateway was in use")
                #expect(page.gateway.count("image.attach_bytes") == 0 && FileManager.default.fileExists(atPath: file.path), "the file didn't wait")
                let said = try page.words()
                #expect(said.contains(Self.elsewhere), "the page doesn't say where the chat is: \(said)")
            } else {
                let own = page.model.visibleChat
                try await page.turnToAPageMadeAnew()
                #expect(own != nil && page.model.visibleChat === own, "the second gateway's chat was lost")
            }
            #expect(theirs.made == (written ? 0 : 1) && theirs.sends.isEmpty)
            page.model.takeForTests(first)
            try await page.turn()
            try await page.until("the first gateway's chat on the page") { page.model.visibleChat?.runtime === first && page.isUp(.chat) }
            if written { try await page.until("the first message") { !page.gateway.sends.isEmpty } }
            try await page.settle()
            #expect(page.gateway.made == 1, "another chat was made")
            #expect(page.gateway.sends == sent && page.gateway.count("image.attach_bytes") == sent.count)
            await other.stop()
        }
    }

    /// Signed in again while the chat is being made, and the connection before still answers: the chat is opened on the new one
    /// by its id, and what was written goes there, once. `turned`: by a page made anew; otherwise by the same page.
    @Test(arguments: [true, false], [true, false]) func signedInAgainTheMessageGoesOverTheNewConnection(wide: Bool, turned: Bool) async throws {
        let file = try Self.pickedFile()
        defer { try? FileManager.default.removeItem(at: file) }
        try await onThePage(wide: wide) { page in
            page.gateway.hold("session.create")
            page.open(Self.newMessage(with: file))
            try await page.until("the ask for a chat") { page.gateway.made == 1 }
            let (again, its) = try await ChatsPage.gateway("first", as: page.runtime.connection)
            page.model.takeForTests(again)
            if turned { try await page.turn() }
            #expect(its.made == 0 && FileManager.default.fileExists(atPath: file.path))
            page.gateway.release()
            try await page.until("the first message over the new connection") { !its.sends.isEmpty }
            try await page.settle()
            #expect(page.gateway.made == 1 && its.made == 0, "another chat was made")
            #expect(its.sends == [Self.words] && its.count("image.attach_bytes") == 1, "the message and its file didn't go once")
            #expect(page.gateway.sends.isEmpty && page.gateway.count("image.attach_bytes") == 0, "something went over the connection before")
            #expect(page.model.visibleChat?.runtime === again, "the page has the chat of the connection before")
            await again.stop()
        }
    }

    /// A group's first message that fails while the person types is in front of what's typed, on a line of its own, once.
    @Test(arguments: [true, false]) func aGroupsFirstMessageThatFailsIsInFrontOfWhatsTyped(wide: Bool) async throws {
        try await onThePage(wide: wide) { page in
            page.gateway.refuseOnce("groups.send")
            page.gateway.hold("groups.send")
            page.open(RoomRoute(room: ChatsPage.room, initialText: Self.words))
            try await page.until("the group's first message") { page.gateway.count("groups.send") == 1 && page.field != nil }
            page.field?.insertText("Half a thought")
            try await page.settle()
            try #require(page.field?.text == "Half a thought", "nothing was typed")
            page.gateway.release()
            try await page.settle()
            #expect(page.field?.text == Self.words + "\nHalf a thought", "the first message is gone, and nothing is said")
            try await page.turnToAPageMadeAnew(.group)
            #expect(page.field?.text == Self.words + "\nHalf a thought", "the turn changed what's in the field")
            #expect(page.gateway.count("groups.send") == 1)
        }
    }

    /// Back before the chat is there: what was written in the sheet still goes, and voice mode doesn't start behind the list.
    @Test(arguments: [true, false]) func leftWhileTheChatIsBeingMadeTheMessageGoes(wide: Bool) async throws {
        try await onThePage(wide: wide) { page in
            page.gateway.hold("session.create")
            page.open(Self.newMessage(voice: true))
            try await page.until("the ask for a chat") { page.gateway.made == 1 }
            page.model.chatPath = NavigationPath()
            try await page.settle()
            page.gateway.release()
            try await page.until("the first message") { !page.gateway.sends.isEmpty }
            try await page.settle()
            #expect(page.gateway.made == 1 && page.gateway.sends == [Self.words])
            #expect(!HandsFreeSession.shared.isActive, "voice mode started on a page that was left")
        }
    }
}

/// The Chats page in a window of its own, its layout the test's to turn, over a gateway inside the test.
@MainActor final class ChatsPage {
    @MainActor @Observable final class Layout {
        var wide: Bool
        init(wide: Bool) { self.wide = wide }
    }

    private struct Host: View {
        let model: AppModel
        let layout: Layout
        let geometry: WindowGeometry
        var body: some View {
            ChatsSplitPage()
                .environment(\.wideLayout, layout.wide)
                .environment(\.chatsSplit, layout.wide)
                .environment(\.windowGeometry, geometry)
                .environment(model)
                .onChange(of: layout.wide, initial: true) { _, wide in
                    model.wideLayout = wide
                    model.chatsSplit = wide
                }
        }
    }

    static let room = Room(roomId: "ops", name: "Ops", members: [], updatedAt: 0)

    let model = AppModel()
    let runtime: GatewayRuntime
    let gateway: CountingGateway
    private let layout: Layout
    private let window: UIWindow
    private let previousKey: UIWindow?

    /// A gateway of its own, or `connection`'s signed in again. Nothing of it is in the store, so nothing is written there.
    static func gateway(_ name: String, as connection: GatewayConnection? = nil) async throws -> (GatewayRuntime, CountingGateway) {
        let suite = "dev.vory.tests.newchat." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let url = try GatewayURL.normalize("https://\(name).example.test")
        let conn = connection ?? GatewayConnection(name: name, gateway: url, authMode: .sessionToken)
        let gateway = CountingGateway(name)
        let transport = GatewayTransport(makeHTTPSession: {
            let c = URLSessionConfiguration.ephemeral
            c.protocolClasses = [NothingThere.self]
            return URLSession(configuration: c)
        }, makeFramePipe: { _, _ in gateway.pipe() }, isInProcess: true)
        let runtime = GatewayRuntime(connection: conn, store: ConnectionStore(defaults: defaults, connections: []), transport: transport)
        await runtime.start()
        try #require(runtime.socketState.isOpen, "the gateway inside the test isn't connected")
        return (runtime, gateway)
    }

    init(wide: Bool) async throws {
        (runtime, gateway) = try await Self.gateway("first")
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        model.takeForTests(runtime)
        model.selectedTab = .chats
        layout = Layout(wide: wide)
        let geometry = WindowGeometry()
        geometry.bounds = CGRect(x: 0, y: 0, width: 1024, height: 768)
        previousKey = scene.windows.first(where: \.isKeyWindow)
        window = UIWindow(windowScene: scene)
        window.frame = geometry.bounds
        // A regular width on a phone's simulator too, where the split view would have one column otherwise.
        window.traitOverrides.horizontalSizeClass = .regular
        window.rootViewController = UIHostingController(rootView: Host(model: model, layout: layout, geometry: geometry))
        window.makeKeyAndVisible()
        try await until("the Chats page") { self.hasTwoColumns == wide }
        try await settle()
    }

    func close() async {
        if HandsFreeSession.shared.isActive { HandsFreeSession.shared.end() }
        gateway.release()
        model.chatPath = NavigationPath()
        window.rootViewController = nil
        window.isHidden = true
        previousKey?.makeKey()
        await runtime.stop()
    }

    /// As the list opens it: beside the list in place of what's there, in one column over it.
    func open(_ route: some Hashable) {
        if layout.wide { ChatNavigation.select(route, in: &model.chatPath) } else { ChatNavigation.push(route, onto: &model.chatPath) }
    }

    /// One column to two, or back.
    func turn() async throws {
        layout.wide.toggle()
        try await until("the other layout") { self.hasTwoColumns == self.layout.wide }
        try await settle()
    }

    /// The same with a chat or a group up, whose sign is another one after it and the one from before gone: the page was made
    /// anew, or there's nothing to judge.
    func turnToAPageMadeAnew(_ kind: Kind = .chat) async throws {
        try await until("a page to turn, by \(kind.rawValue)") { self.isUp(kind) }
        let before = signs(of: kind)
        try await turn()
        try await until("a page made anew, by \(kind.rawValue) that's another one") {
            let now = self.signs(of: kind)
            return !now.isEmpty && !now.contains { view in before.contains { $0 === view } }
        }
        try await settle()
    }

    /// What a page that's up is known by. A chat's has the view its thread keeps behind the rows, a chat nothing was said in
    /// too; not its field, which a resting reply bar doesn't have. A group's has its field.
    enum Kind: String { case chat = "a chat's thread", group = "a group's field" }

    func isUp(_ kind: Kind) -> Bool { !signs(of: kind).isEmpty }

    func signs(of kind: Kind) -> [UIView] {
        func found(in view: UIView) -> [UIView] {
            let isSign = switch kind {
            case .chat: String(describing: type(of: view)) == "ProbeView"
            case .group: (view as? UITextView)?.isEditable == true
            }
            return (isSign ? [view] : []) + view.subviews.flatMap { found(in: $0) }
        }
        return found(in: window)
    }

    /// The field of the group that's up.
    var field: UITextView? { signs(of: .group).first as? UITextView }

    /// The words on the page, read off its picture: in two columns the chat's, without the list's.
    func words() throws -> String {
        let list: CGFloat = layout.wide ? 480 : 0
        let page = CGRect(x: list, y: 0, width: window.bounds.width - list, height: window.bounds.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let picture = UIGraphicsImageRenderer(bounds: page, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let image = try #require(picture.cgImage)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }

    /// The question's alert stands over the page, done coming up. Nothing else is presented here but voice mode.
    var isAsking: Bool {
        func asks(_ c: UIViewController) -> Bool {
            if let over = c.presentedViewController, !over.isBeingPresented, !over.isBeingDismissed { return true }
            return c.children.contains(where: asks)
        }
        return window.rootViewController.map(asks) ?? false
    }

    private var hasTwoColumns: Bool {
        func split(_ c: UIViewController) -> Bool { c is UISplitViewController || c.children.contains(where: split) }
        return window.rootViewController.map(split) ?? false
    }

    struct NeverCame: Error, CustomStringConvertible { let description: String }

    func until(_ what: String, _ there: () -> Bool) async throws {
        for _ in 0..<200 {
            if there() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        let seen = [Kind.chat, .group].map { "\($0.rawValue) \(signs(of: $0).count)" }.joined(separator: ", ")
        throw NeverCame(description: "never came: \(what); in the window: \(seen); asked of the gateway: \(gateway.methods.joined(separator: " "))")
    }

    /// Until the gateway hasn't been asked anything for a second. A group's page asks for what's new every 1.2 seconds, which
    /// isn't counted: it would hardly ever be quiet.
    func settle() async throws {
        var last = -1, quiet = 0
        for _ in 0..<200 {
            let now = gateway.methods.filter { $0 != "groups.log" }.count
            quiet = now == last ? quiet + 1 : 0
            last = now
            if quiet == 20 { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw NeverCame(description: "never quiet: \(gateway.methods.suffix(12).joined(separator: " "))")
    }
}

/// A gateway inside the test: answers every call, keeps the answers it's told to hold back, and knows what it was asked.
final class CountingGateway: @unchecked Sendable {
    private let name: String
    private let lock = NSLock()
    private var calls: [(method: String, text: String?, bot: String?)] = []
    private var chats = 0
    private var holding: Set<String> = []
    private var held: [(pipe: Pipe, answer: String)] = []
    private var refusing: String?

    init(_ name: String) { self.name = name }

    var methods: [String] { lock.withLock { calls.map(\.method) } }
    func count(_ method: String) -> Int { methods.filter { $0 == method }.count }
    /// The chats made, and the messages sent to them.
    var made: Int { count("session.create") }
    var sends: [String] { lock.withLock { calls.filter { $0.method == "prompt.submit" }.map { $0.text ?? "" } } }

    /// The bot each of these calls named, in their order.
    func bots(of method: String) -> [String] { lock.withLock { calls.filter { $0.method == method }.map { $0.bot ?? "" } } }

    func refuseOnce(_ method: String) { lock.withLock { refusing = method } }
    func hold(_ method: String) { lock.withLock { _ = holding.insert(method) } }
    func release() {
        let out = lock.withLock { () -> [(pipe: Pipe, answer: String)] in
            defer { held = []; holding = [] }
            return held
        }
        for h in out { h.pipe.push(h.answer) }
    }

    func pipe() -> Pipe { Pipe(self) }

    fileprivate func take(_ frame: String, on pipe: Pipe) {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(frame.utf8)) as? [String: Any],
              let id = obj["id"] as? Int, let method = obj["method"] as? String else { return }
        let params = obj["params"] as? [String: Any], text = params?["text"] as? String, bot = params?["profile"] as? String
        let answer = lock.withLock { () -> String? in
            calls.append((method, text, bot))
            let said: String
            switch method {
            case _ where refusing == method:
                refusing = nil
                said = #""error":{"code":5000,"message":"not now"}"#
            case "session.create":
                chats += 1
                said = #""result":{"session_id":"live-\#(name)-\#(chats)","stored_session_id":"kept-\#(name)-\#(chats)"}"#
            case "prompt.submit": said = #""result":{"status":"streaming"}"#
            case "groups.log": said = #""result":{"events":[],"cursor":0,"latest_seq":0,"has_more":false}"#
            default: said = #""result":{}"#
            }
            let line = #"{"jsonrpc":"2.0","id":\#(id),\#(said)}"#
            guard holding.contains(method) else { return line }
            held.append((pipe, line))
            return nil
        }
        if let answer { pipe.push(answer) }
    }

    final class Pipe: GatewayFramePipe, @unchecked Sendable {
        private let gateway: CountingGateway
        private let lock = NSLock()
        private var inbox: [String] = []
        private var waiting: CheckedContinuation<String, Error>?
        private var closed = false

        init(_ gateway: CountingGateway) { self.gateway = gateway }

        func resume() { push(#"{"jsonrpc":"2.0","method":"event","params":{"type":"gateway.ready","session_id":"","payload":{}}}"#) }
        func send(_ text: String) async throws { gateway.take(text, on: self) }

        func receive() async throws -> String {
            try await withCheckedThrowingContinuation { c in
                lock.lock()
                if !inbox.isEmpty { let t = inbox.removeFirst(); lock.unlock(); c.resume(returning: t); return }
                if closed { lock.unlock(); c.resume(throwing: URLError(.networkConnectionLost)); return }
                waiting = c
                lock.unlock()
            }
        }

        func close() {
            lock.lock()
            closed = true
            let w = waiting
            waiting = nil
            lock.unlock()
            w?.resume(throwing: URLError(.networkConnectionLost))
        }

        var closeInfo: (code: Int, reason: String) { (0, "") }

        func push(_ text: String) {
            lock.lock()
            if let w = waiting { waiting = nil; lock.unlock(); w.resume(returning: text); return }
            inbox.append(text)
            lock.unlock()
        }
    }
}

/// Its HTTP side: nothing there. Of a chat it says so in Hermes's words, as a chat's row can ask whether another bot has it (#1065).
private final class NothingThere: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let r = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
        let isAChat = url.pathComponents.count == 4 && url.path.hasPrefix("/api/sessions/")
        client?.urlProtocol(self, didLoad: Data((isAChat ? #"{"detail":"Session not found"}"# : "{}").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
#endif
