import Foundation
import Testing
@testable import Vory
@testable import VoryCore

extension DemoNoTraceTests {
    /// A message whose chat isn't attached (#924): its words and the message they answer go back into the reply bar, the banner
    /// says why, and what was written there meanwhile stays. What a command gives back goes into the bar the same way. Inside
    /// DemoNoTraceTests and under its gate: these chats' drafts are the demo's, and a demo that ends elsewhere takes them away.
    @MainActor
    @Suite struct UnsentMessage {
        @MainActor private final class Calls { var names: [String] = [] }

        /// A chat with messages of its own. `attached` false: its attach has failed. `command` is what a slash command gives
        /// back, and with `refuses` the gateway doesn't take a message.
        private func chat(attached: Bool, command: String = "", refuses: Bool = false, _ calls: Calls = Calls()) throws -> ChatSession {
            // On the demo's connection: its drafts are in memory only, and its store keeps nothing.
            let rt = GatewayRuntime(connection: .demo, store: .demoOnly())
            try #require(rt.isEphemeral)
            let c = ChatSession(runtime: rt, storedID: "unsent-" + UUID().uuidString, title: nil)
            c.items = [
                TranscriptItem(id: "u1", kind: .user(text: "Clear the old logs", attachments: [])),
                TranscriptItem(id: "a1", kind: .assistant(text: "Done.", reasoning: nil, streaming: false)),
            ]
            if !attached { c.resumeError = "not now" }
            c.gatewayStandIn = { method, _ in
                calls.names.append(method)
                switch method {
                case "session.steer": return ["status": "rejected"]
                case "slash.exec": throw RPCError(code: 4018, message: "skill command: use command.dispatch for /plan")
                case "command.dispatch": return ["type": "prefill", "message": .string(command)]
                case "prompt.submit" where refuses: throw RPCError(code: 5000, message: "not now")
                default: return .object([:])
                }
            }
            return c
        }
        private let sent = UnsentWords("And the cache?", quote: "Done.")

        @Test func aMessageWhoseChatIsNotAttachedGoesBackIntoTheBar() async throws {
            try await SharedSessionGate.run {
                let calls = Calls(), c = try chat(attached: false, calls)
                c.cameOnScreen()
                #expect(await !c.sendFromBar(sent))
                #expect(c.unsent == [sent])
                #expect(ComposerDrafts.load(for: c) == sent.message, "gone if the app goes before its page takes them")
                let why = try #require(c.banner, "nothing says why")
                #expect(why.hasPrefix("Your message wasn't sent. ") && why.contains("not now"), "\(why)")
                #expect(!calls.names.contains("prompt.submit") && c.items.count == 2, "sent after all")
            }
        }

        /// The page went while the send waited, or a new chat's isn't up yet: the words are the chat's draft, before one that's
        /// there already.
        @Test func withNoPageUpTheWordsBecomeTheChatsDraft() async throws {
            try await SharedSessionGate.run {
                for written in ["", "Never mind"] {
                    let c = try chat(attached: false)
                    ComposerDrafts.save(written, for: c)
                    #expect(await !c.sendFromBar(sent))
                    let draft = "> Done.\n\nAnd the cache?" + (written.isEmpty ? "" : "\n\n" + written)
                    #expect(ComposerDrafts.load(for: c) == draft)
                    #expect(c.unsent.isEmpty, "they'd come twice")
                    #expect(c.takeUnsent(into: "", quote: "", comingUp: true) == UnsentWords(draft), "the page comes up without them")
                }
            }
        }

        /// A plain failed Send, its page up: the bar is empty, and the message they answer is picked again, not text.
        @Test func wordsThatComeBackToAPageThatIsUpKeepWhatTheyAnswer() async throws {
            try await SharedSessionGate.run {
                let c = try chat(attached: false)
                c.cameOnScreen()
                c.putBack(sent)
                try #require(c.unsent == [sent])
                #expect(c.takeUnsent(into: "", quote: "", comingUp: false) == sent, "the message they answer is only text now")
                #expect(c.unsent.isEmpty, "they'd come twice")
            }
        }

        /// The page that was told is gone, and the draft holds more than the words that wait, as after an edit that was being
        /// sent.
        @Test func aPageThatComesUpTakesTheDraftWithTheWordsInIt() async throws {
            try await SharedSessionGate.run {
                let c = try chat(attached: false), draft = sent.message + "\n\nClear the old logs today"
                ComposerDrafts.save(draft, for: c)
                c.unsent = [sent]
                #expect(c.takeUnsent(into: "", quote: "", comingUp: true) == UnsentWords(draft), "what was written there is gone")
                #expect(ComposerDrafts.load(for: c) == draft && c.unsent.isEmpty)
                // Something in its bar stays there.
                c.unsent = [sent]
                #expect(c.takeUnsent(into: "Never mind", quote: "", comingUp: true).words == "And the cache?\n\nNever mind")
            }
        }

        /// A page on its way out after the demo ended, and words that come back by then.
        @Test func theDemoThatEndedKeepsNoDraft() async throws {
            try await SharedSessionGate.run {
                let c = try chat(attached: false)
                ComposerDrafts.save("Never mind", for: c)
                try #require(ComposerDrafts.load(for: c) == "Never mind")
                ComposerDrafts.forgetDemo(c.runtime)
                #expect(ComposerDrafts.load(for: c) == nil)
                ComposerDrafts.save("Never mind", for: c)
                #expect(ComposerDrafts.load(for: c) == nil, "its page left a draft")
                c.putBack(sent)
                #expect(ComposerDrafts.load(for: c) == nil, "words that came back left a draft")
            }
        }

        @Test func aMessageThatGoesLeavesTheBarAlone() async throws {
            try await SharedSessionGate.run {
                let calls = Calls(), c = try chat(attached: true, calls)
                c.cameOnScreen()
                #expect(await c.sendFromBar(sent))
                #expect(calls.names.contains("prompt.submit"))
                #expect(c.unsent.isEmpty && c.banner == nil)
            }
        }

        /// Asked for and refused: it's in the chat with its error under it. In the bar as well, it could go out twice.
        @Test func aMessageTheGatewayRefusesDoesNotComeBack() async throws {
            try await SharedSessionGate.run {
                let calls = Calls(), c = try chat(attached: true, refuses: true, calls)
                c.cameOnScreen()
                #expect(await c.sendFromBar(sent))
                #expect(calls.names.filter { $0 == "prompt.submit" }.count == 1, "\(calls.names)")
                #expect(c.unsent.isEmpty && ComposerDrafts.load(for: c) == nil)
                #expect(c.items.contains { if case .error = $0.kind { return true }; return false }, "nothing says so")
            }
        }

        @Test func aCommandsWordsGoIntoTheBarWithNoBanner() async throws {
            try await SharedSessionGate.run {
                let calls = Calls(), c = try chat(attached: true, command: "Plan the week", calls)
                c.cameOnScreen()
                #expect(await !c.sendFromBar(UnsentWords("/plan")))
                try #require(calls.names.contains("command.dispatch"), "\(calls.names)")
                #expect(c.unsent == [UnsentWords("Plan the week")])
                #expect(c.banner == nil)
            }
        }

        /// Steer now, whose turn had ended: the words go as the next message, and that can't go either.
        @Test func aSteerThatCannotGoAsAMessageGivesItsOwnWordsBack() async throws {
            try await SharedSessionGate.run {
                let c = try chat(attached: false)
                #expect(await c.steer("only the old ones") == "only the old ones")
                #expect(c.banner?.hasPrefix("Your message wasn't sent. ") == true, "\(c.banner ?? "no banner")")
            }
        }

        @Test func whatWasWrittenMeanwhileStays() {
            #expect(sent.back(into: "", quote: "") == sent)
            #expect(sent.back(into: "Never mind", quote: "") == UnsentWords("And the cache?\n\nNever mind", quote: "Done."))
            // Another message was picked to answer: it stays picked, and the words carry theirs.
            #expect(sent.back(into: "Never mind", quote: "Hello") == UnsentWords("> Done.\n\nAnd the cache?\n\nNever mind", quote: "Hello"))
            // Only files were sent.
            #expect(UnsentWords("").back(into: "Never mind", quote: "") == UnsentWords("Never mind"))
            // Two messages waited.
            #expect(UnsentWords.back([UnsentWords("one"), UnsentWords("two")], into: "three", quote: "") == UnsentWords("one\n\ntwo\n\nthree"))
        }
    }
}
