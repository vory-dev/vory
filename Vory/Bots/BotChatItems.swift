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
