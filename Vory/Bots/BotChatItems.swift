import SwiftUI
import VoryCore

/// A bot's Bot Chat is its one ongoing chat: it keeps its name and its place, and is never closed, archived, deleted or put
/// in a project from here. The core refuses all of that (`BotChats`); the menus and rows ask this and leave those items out.
/// Until the gateway has said which chat is whose they show what every chat shows, and the core answers a tap.
extension GatewayRuntime {
    func isKnownBotChat(_ storedID: String) -> Bool { botChats.isBotChat(storedID) == true }
}

extension ChatSession {
    var isKnownBotChat: Bool { runtime.isKnownBotChat(storedID) }

    /// What VoiceOver hears at a Bot Chat's name. Its bar shows the bot's name alone: every Bot Chat is named the same, the
    /// face shows the bot at work and has the "!", and the thread says the step.
    func botChatInfo(bot: String) -> String {
        let status: String? = if let line = checkingLine { line }
            else if !cards.isEmpty { "Waiting for you" }
            else if isRunning { ChatGoals.shared.goal(for: storedID) ?? statusLine ?? "Thinking…" }
            else if showsSyncing { "Syncing…" }
            else { nil }
        return "Chat info: " + ([bot, "Bot Chat"] + [status].compactMap { $0 }).joined(separator: ", ")
    }
}

extension ChatSession {
    /// The page of this Bot Chat's bot. Nil in any other chat, and while the gateway's bots aren't known.
    var botPage: BotsView.BotRoute? {
        guard isKnownBotChat, let bot = runtime.profiles.first(where: { $0.name == profileName }) else { return nil }
        return BotsView.BotRoute(bot: bot, gateway: InUse(runtime: runtime))
    }
}

extension ChatSession {
    /// The line under the newest message: the step while the bot works, but not while its words come in. On an iPhone and an
    /// iPad a Bot Chat has there too what its bar has no second line for: the wait for a tap that changes the chat, and that the
    /// bot works while no step has come. Not while a card waits for the person: the bot isn't thinking then.
    func footLine(writing: Bool) -> String? {
        #if os(iOS)
        if isKnownBotChat, let line = checkingLine { return line }
        if isKnownBotChat, isRunning, !writing, statusLine == nil { return cards.isEmpty ? "Thinking…" : nil }
        #endif
        return isRunning && !writing ? statusLine : nil
    }
}


/// The info button in a Bot Chat's bar: the bot's page, over the chat.
struct BotPageLink: View {
    var page: BotsView.BotRoute
    /// Read so that the button's words follow a name given on this device.
    @AppStorage(BotNames.storageKey) private var namesRaw = ""

    var body: some View {
        let _ = namesRaw
        NavigationLink(value: page) { Label("Bot page", systemImage: "info.circle") }
            .accessibilityLabel("\(page.bot.label), bot page")
            .accessibilityIdentifier("chat.botPage")
    }
}

/// "Opening…" in a Bot Chat that has nothing to show after 2 seconds: its bar has no second line to say it in.
struct BotChatOpening: View {
    var chat: ChatSession
    @State private var late = false
    private var waits: Bool { chat.isKnownBotChat && chat.showsSyncing }

    var body: some View {
        // A stack, so that the task runs while there's nothing in it.
        ZStack {
            if waits, late { ProgressView("Opening…").accessibilityIdentifier("thread.opening") }
        }
        .allowsHitTesting(false)
        .task(id: waits) {
            late = false
            guard waits else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            late = true
        }
    }
}

/// The step the bot is on, under the newest message, with what it is working on in front of it where no header says that. On
/// a phone the two stand one above the other when they don't fit in a line.
struct WorkingWords: View {
    var step: String
    /// What the on-device model has written; nil leaves the step alone.
    var goal: String?

    var body: some View {
        if let goal {
            #if os(macOS)
            Label(goal, systemImage: "sparkles").font(.caption).foregroundStyle(.tint).lineLimit(1)
            dot
            stepText
            #else
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { goalText(goal); dot; stepText.lineLimit(1) }
                VStack(alignment: .leading, spacing: 2) { goalText(goal).fixedSize(horizontal: false, vertical: true); stepText }
            }
            #endif
        } else {
            stepText
        }
    }

    private var dot: some View { Text("·").font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true) }
    private var stepText: some View {
        Text(step).font(.caption).foregroundStyle(.secondary).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("thread.step")
    }
    #if os(iOS)
    /// The words in the step's color: the tint is too faint for text this small.
    private func goalText(_ goal: String) -> some View {
        Label { Text(goal).foregroundStyle(.secondary) } icon: { Image(systemName: "sparkles").foregroundStyle(.tint) }
            .font(.caption.weight(.medium))
    }
    #endif
}

/// A message on the card of a held chat, bot or group. A bot's card shows its Bot Chat as its row does.
extension TranscriptMessage {
    /// A bot's words without their Markdown, of which a card shows the beginning alone. A picture without a description would leave nothing: then as they are.
    var cardWords: String { let all = text ?? "", plain = role == "assistant" ? MarkdownPlainText.from(String(all.prefix(1000))) : all; return plain.isEmpty ? all : plain }
    /// What the row says when this is the newest one; nil for what no row shows, as the gateway's notes for the model.
    var rowWords: String? { role == "user" || role == "assistant" ? BotChats.readable(text ?? "") : nil }
    /// One from another bot has that bot's name in front, and isn't the person's. Its Markdown goes first: behind the name a heading's sign isn't one any more.
    var onBotCard: TranscriptMessage {
        role == "user" ? AgentMessage.parse(text ?? "").map { TranscriptMessage(role: "bot", text: $0.sender + ": " + TranscriptMessage(role: "assistant", text: $0.body).cardWords) } ?? self : self
    }
}

/// The long press on a chat's row on a bot's page: its preview, and Delete. `on` false: no menu at all, not an empty one.
struct BotRowMenu: ViewModifier {
    var on: Bool
    var session: StoredSession
    /// The page's bot.
    var bot: String
    var onDelete: () -> Void

    func body(content: Content) -> some View {
        if on {
            content.contextMenu {
                Button(role: .destructive, action: onDelete) { Label("Delete", systemImage: "trash") }
            } preview: { SessionPreview(session: session, owner: .bot(bot)).withAppModel() }
        } else {
            content
        }
    }
}
