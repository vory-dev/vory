#if os(iOS)
import SwiftUI
import Testing
import UIKit
@testable import Vory
@testable import VoryCore

/// An Approve or Deny from outside the chat is asked about once more on the chat's page. One question at a time: with it up and
/// its approval still waiting, another request leaves it as it is.
@MainActor @Suite(.serialized) struct OneQuestionTests {
    @Test func denyForTheSameApprovalLeavesTheQuestion() async throws {
        try await staysUp(first: ("once", ApprovalPage.clear), then: ("deny", ApprovalPage.clear))
    }

    @Test func approveForTheSameApprovalLeavesTheQuestion() async throws {
        try await staysUp(first: ("deny", ApprovalPage.clear), then: ("once", ApprovalPage.clear))
    }

    @Test func approveForAnotherApprovalLeavesTheQuestion() async throws {
        try await staysUp(first: ("once", ApprovalPage.clear), then: ("once", ApprovalPage.restart))
    }

    private typealias Request = (choice: String, card: PendingCard)

    private func staysUp(first: Request, then other: Request) async throws {
        try await ApprovalPage.run { p in
            try await p.open()
            try await p.put([ApprovalPage.clear, ApprovalPage.restart])
            p.ask(first.choice, first.card)
            let question = try await p.question(first.choice, for: first.card)
            p.ask(other.choice, other.card)
            let seen = await p.watch()
            #expect(seen == [[question]], "with another request made, the question went from \(question) to \(seen)")
            #expect(p.waiting == [ApprovalPage.clear.id, ApprovalPage.restart.id], "an approval went")
        }
    }
}

/// A chat's page over a gateway inside the test, with approvals waiting in the chat, and the question over it as the system has
/// it. Nothing here presses a button.
@MainActor struct ApprovalPage {
    /// What a question says.
    struct Words: Equatable, CustomStringConvertible {
        let title: String, message: String, buttons: Set<String>
        var description: String {
            "[\(title)] [\(message.replacingOccurrences(of: "\n", with: " / "))] [\(buttons.sorted().joined(separator: ", "))]"
        }
    }

    /// A question that's up. The same one is the same alert with the same words.
    struct Up: Equatable, CustomStringConvertible {
        let alert: UIAlertController
        let words: Words
        static func == (a: Up, b: Up) -> Bool { a.alert === b.alert && a.words == b.words }
        var description: String { words.description }
    }

    static let clear = card("clear", "Clear the cache", "echo clear")
    static let restart = card("restart", "Restart the web server", "echo restart")

    private static func card(_ name: String, _ about: String, _ command: String) -> PendingCard {
        PendingCard(id: "queue-\(name)", method: "approval",
                    params: ["request_id": .string(name), "session_id": "s", "description": .string(about), "command": .string(command)],
                    viaApprovalRPC: true)
    }

    let page: ChatsPage
    let chat: ChatSession

    /// `body` with a new chat that isn't open yet.
    static func run(_ body: (ApprovalPage) async throws -> Void) async throws {
        try await SharedSessionGate.run {
            guard up.isEmpty else { try Test.cancel("NOT TESTED: a question was up before: \(up)") }
            let page: ChatsPage
            do { page = try await ChatsPage(wide: false) } catch { try Test.cancel("NOT TESTED: no Chats page: \(error)") }
            do {
                try await body(ApprovalPage(page: page, chat: try await page.runtime.newChat(profile: "home")))
                #expect(page.gateway.count("approval.respond") == 0, "an answer went out")
            } catch {
                takeDown()
                await page.close()
                throw error
            }
            takeDown()
            await page.close()
        }
    }

    /// The chat on the page.
    func open() async throws {
        page.open(ChatRoute(storedID: chat.storedID, title: "Soil", profile: chat.profile))
        do {
            try await page.until("the chat on the page") { page.model.visibleChat === chat && page.isUp(.chat) }
            try await page.settle()
        } catch { try Test.cancel("NOT TESTED: the chat didn't come up: \(error)") }
    }

    /// These approvals wait in the chat.
    func put(_ cards: [PendingCard]) async throws {
        chat.cards = cards
        do { try await page.settle() } catch { try Test.cancel("NOT TESTED: \(error)") }
        guard waiting == cards.map(\.id) else { try Test.cancel("NOT TESTED: the approvals didn't stay in the chat: \(waiting)") }
    }

    var waiting: [String] { chat.cards.map(\.id) }

    /// As an answer from a notification or the Live Activity asks, once its approval was found.
    func ask(_ choice: String, _ card: PendingCard) {
        page.model.approvalConfirm = ApprovalConfirm(storedID: chat.storedID, cardID: card.id, choice: choice)
    }

    /// The one question that comes up, which has to be about this answer for this approval.
    func question(_ choice: String, for card: PendingCard) async throws -> Up {
        for _ in 0..<200 where Self.up.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        let up = Self.up
        if up.isEmpty, chat.approvalCard(named: [card.id]) == nil { try Test.cancel("NOT TESTED: the approval left the chat") }
        let one = try #require(up.first, "no question came up")
        try #require(up.count == 1, "more than one question: \(up)")
        let deny = choice == "deny"
        let wanted = Words(title: deny ? "Deny this action?" : "Allow this action?",
                           message: [card.approval?.description, card.approval?.command].compactMap { $0 }.joined(separator: "\n\n"),
                           buttons: [deny ? "Deny" : "Allow once", "Cancel"])
        try #require(one.words == wanted, "the question reads \(one), not \(wanted)")
        return one
    }

    /// What's up in the next three seconds, a new entry each time it changes: one entry if it never did.
    func watch() async -> [[Up]] {
        var seen = [Self.up]
        for _ in 0..<60 {
            try? await Task.sleep(for: .milliseconds(50))
            let now = Self.up
            if now != seen.last { seen.append(now) }
        }
        return seen
    }

    /// The questions that are up, done coming up.
    static var up: [Up] {
        func presented(over c: UIViewController) -> [UIViewController] {
            (c.presentedViewController.map { [$0] + presented(over: $0) } ?? []) + c.children.flatMap { presented(over: $0) }
        }
        // A controller also gives what's presented over one it's in, so the same alert is met many times and counted once.
        var met = Set<ObjectIdentifier>()
        return UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).compactMap(\.rootViewController)
            .flatMap { presented(over: $0) }.compactMap { $0 as? UIAlertController }
            .filter { met.insert(ObjectIdentifier($0)).inserted && !$0.isBeingPresented && !$0.isBeingDismissed }
            .map { Up(alert: $0, words: Words(title: $0.title ?? "", message: $0.message ?? "", buttons: Set($0.actions.map { $0.title ?? "" }))) }
    }

    private static func takeDown() {
        for one in up { one.alert.presentingViewController?.dismiss(animated: false) }
    }
}
#endif
