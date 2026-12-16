import AppKit
import SwiftUI
import VoryCore

@main
struct VoryMacApp: App {
    #if DEBUG
    /// #708: the first stored property, so the test-host check runs before every other one (the delegate adaptor, the
    /// shared boards at 9, 34-36) and before init's Keychain work (18-19).
    private let testHostChecked: Void = VoryMacApp.checkTestHost()
    #endif
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var delegate
    @State private var model: AppModel
    @State private var board = TurnBoard.shared
    @AppStorage("colorSchemePreference") private var scheme = "system"

    init() {
        #if DEBUG
        // The demo copy (its own bundle id): credentials in memory, iCloud a dictionary.
        DemoMode.prepare()
        #endif
        // The notification service extension reads the same Keychain group; existing items move over once.
        Keychain.accessGroup = Keychain.sharedGroupFromBundle()
        Keychain.migrateToAccessGroupIfNeeded()
        BotFace.liveGlass = true
        // The 1.5 motion: painted bots run on the model (#304), the same rule as the iPhone's
        // VoryApp; `-vory-motion-engine NO` leaves the 1.4 drawing on for a comparison. Until
        // 2026-10-11 nothing on the Mac set this, so every Mac face kept the 1.4 yaw turn and
        // the Style picker scaled nothing. The rule since: every bot uses the new motion, on iOS
        // and on macOS alike.
        BotFace.motionEngine = UserDefaults.standard.object(forKey: "vory-motion-engine") == nil || UserDefaults.standard.bool(forKey: "vory-motion-engine")
        // Settings › Bots › Style, as the iPhone applies it at launch (the Mac has no gyroscope
        // part); the 1.4 "Animate bots" switch folds into it first.
        MacBotMotion.migrateAnimateSwitch()
        MacBotMotion.apply()
        _model = State(initialValue: AppModel.shared)
        _voiceAtTheLock = State(initialValue: VoiceAtTheLock(lock: AppModel.shared.lock, session: HandsFreeSession.shared) {
            if VoiceCoordinator.shared.isSpeaking { VoiceCoordinator.shared.stop() }
        })
    }

    @State private var voiceAtTheLock: VoiceAtTheLock

    @State private var boardCommands = BoardCommands.shared
    @State private var voice = VoiceCoordinator.shared
    @State private var voiceSession = HandsFreeSession.shared
    @Environment(\.openWindow) private var openWindow

    private var menus: MacMenus { MacMenus(model: model) }
    private var chatMenu: MacChatMenu { MacChatMenu(model: model) }
    private var frontChat: ChatSession? { chatMenu.chat }

    /// Voice mode on the open chat; with none open, a new chat with the default bot, and the
    /// loop starts on it as soon as it is in front. The main window may be closed (the app
    /// lives on in the menu bar): it comes back first, or the new chat would have no list to open in.
    private func toggleVoiceMode() {
        if voiceSession.isActive { voiceSession.end(); return }
        guard chatMenu.startsVoice else { return }
        if let chat = frontChat { voiceSession.start(chat: chat); return }
        openWindow(id: MacWindow.main)
        NSApp.activate()
        model.requestVoiceMode()
    }
    /// The newest finished reply in the open chat, for Chat › Copy and Speak Last Reply. While a
    /// turn runs it is the one kept from before the turn: reading the chat's items here made the
    /// whole app scene (the main menu, the windows' bars) update on every streamed token.
    private var lastReply: String? {
        guard let chat = frontChat else { return nil }
        let key = ObjectIdentifier(chat)
        if chat.isRunning { return Self.keptReply[key] }
        let reply = VoiceCoordinator.lastReply(in: chat.items)
        Self.keptReply[key] = reply
        return reply
    }
    /// The last finished reply read for each chat, for `lastReply` while a turn runs.
    @MainActor private static var keptReply: [ObjectIdentifier: String] = [:]

    var body: some Scene {
        // One window: the app has one gateway, one selection, one open chat. Closing it leaves
        // the menu bar item; the Dock icon, the Window menu or the menu bar item bring it back.
        Window("Vory", id: MacWindow.main) {
            MacRootView()
                // Bots move only while this window is visible and in front (#248).
                .botWindowLiveness(needsKey: true)
                .environment(model)
                .preferredColorScheme(scheme == "light" ? .light : scheme == "dark" ? .dark : nil)
                .onOpenURL { url in model.open(url) }
                .continuesHandoff(model)
                .task {
                    await model.activateSavedConnection()
                    await model.refreshCompanionUpdateFlag()
                    ActivationRecheck.companion.noteRun()
                }
                // Foreground on the Mac is "the frontmost app": local notifications only while not.
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    LocalNotifier.isForeground = true
                    Task { await model.push.refreshAuthorization() }
                    // Anything changed on another device since: take it.
                    CloudSync.shared.syncNow()
                    // Which gateways have a remembered sign-in, read again: the list cannot be
                    // read while the Mac is locked, and the app may have started then.
                    model.store.remembered.reload()
                    // A session that ran out while another app was in front: a remembered
                    // sign-in signs it in again now.
                    Task { await model.signInAgainIfExpired() }
                    // A Companion installed from another device while the Mac ran: noticed
                    // within a few minutes, not at the next relaunch (#243). Throttled, since
                    // the Mac comes to the front at every app switch.
                    ActivationRecheck.companion.runIfDue { await model.refreshCompanionUpdateFlag() }
                }
                .onChange(of: model.lock.isLocked) { _, locked in
                    if !locked { model.lockOpened(); Task { await model.signInAgainIfExpired() } }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                    LocalNotifier.isForeground = false
                }
                // The lock arms when the Mac sleeps or the screen locks, not on every app switch.
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in model.lock.didEnterBackground() }
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in model.lock.didEnterBackground(); BotAmbient.shared.displayAsleep = true }
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in model.lock.willEnterForeground() }
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidWakeNotification)) { _ in model.lock.willEnterForeground(); BotAmbient.shared.displayAsleep = false }
        }
        .defaultSize(width: 980, height: 700)
        // Opening Vory always shows its window (#328: a window closed before quitting meant a
        // launch from Finder, Spotlight or Launchpad could show only the menu bar item). A launch at
        // login shows it too. Restoration stays on, so the window keeps its
        // size and place.
        .defaultLaunchBehavior(.presented)
        .commands {
            // Settings… (⌘,) is the Settings tab of the window; the app has one state, not two windows.
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { menus.ask { model.selectedTab = .settings } }.keyboardShortcut(",", modifiers: .command)
                    .disabled(!menus.isOpen)
                // In the demo (#392), the way out is in the app's menu too, as Settings' Leave demo.
                if model.isInDemo { Button("Leave Demo") { menus.ask { Task { await model.endDemo() } } }.disabled(!menus.isOpen) }
            }
            // File › Import from iPhone or iPad: Continuity Camera into the composer.
            ImportFromDevicesCommands()
            CommandMenu("Chat") {
                // ⌘N is New Task while the Board is in front (the Board menu has it there). On a bot's page it's a chat with it.
                Button("New Chat") {
                    menus.ask {
                        let bot = model.botInFront
                        model.selectedTab = .chats
                        model.newChatRequest = .init(profile: bot)
                    }
                }
                    .keyboardShortcut("n", modifiers: .command)
                    .disabled(menus.runtime == nil || menus.boardInFront)
                Button("New Chat With…") { menus.ask { model.selectedTab = .chats; model.newChatSheetRequest = UUID() } }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(menus.runtime == nil)
                Divider()
                Button("Next Chat") { menus.ask { model.selectedTab = .chats; model.chatStepRequest = .init(direction: 1) } }
                    .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                    .disabled(menus.runtime == nil)
                Button("Previous Chat") { menus.ask { model.selectedTab = .chats; model.chatStepRequest = .init(direction: -1) } }
                    .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                    .disabled(menus.runtime == nil)
                Button("Refresh Chats") { menus.ask { NotificationCenter.default.post(name: .refreshChats, object: nil) } }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(menus.runtime == nil || menus.boardInFront)
                Button("Find Chats") { menus.ask { model.selectedTab = .chats; model.focusSearchRequest = UUID() } }
                    .keyboardShortcut("f", modifiers: .command)
                    .disabled(menus.runtime == nil)
                Divider()
                // The open chat's turn: stop it, or answer the approval it waits on.
                Button("Stop") { if let c = chatMenu.ownChat { Task { await c.stop() } } }
                    .keyboardShortcut(".", modifiers: .command)
                    .disabled(chatMenu.ownChat?.isRunning != true)
                let asked = chatMenu.approval
                Button("Allow Once") { Task { await chatMenu.answer(asked, "once") } }
                    .keyboardShortcut("y", modifiers: [.command, .shift])
                    .disabled(asked == nil)
                Button("Deny") { Task { await chatMenu.answer(asked, "deny") } }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
                    .disabled(asked == nil)
                Divider()
                // The open chat's newest reply as markdown on the pasteboard (#255): the keyboard and
                // VoiceOver way to the hover button's Copy.
                Button("Copy Last Reply") { if let text = lastReply { UIPasteboard.general.string = TranscriptMedia.copyText(text) } }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .disabled(lastReply == nil)
                // The open chat's newest reply, read aloud by the Speech setting; again stops it.
                Button(voice.isSpeaking ? "Stop Speaking" : "Speak Last Reply") {
                    if voice.isSpeaking { voice.stop() } else if let text = lastReply { voice.speak(text) }
                }
                .keyboardShortcut("s", modifiers: [.command, .option])
                // Not while voice mode runs: the window's own speech has the player.
                .disabled((!voice.isSpeaking && lastReply == nil) || voiceSession.isActive)
                // Voice mode: the open chat by voice, in the floating window; ⇧⌘V again ends it.
                Button(voiceSession.isActive ? "End Voice Mode" : "Voice Mode") { toggleVoiceMode() }
                    .keyboardShortcut("v", modifiers: [.command, .shift])
                    .disabled(!voiceSession.isActive && (menus.runtime == nil || !chatMenu.startsVoice))
            }
            // The Board page's commands; they do nothing unless it is in front.
            CommandMenu("Board") {
                Button("New Task") { menus.ask { boardCommands.newTaskRequest = UUID() } }
                    .keyboardShortcut("n", modifiers: .command)
                    .disabled(menus.board == nil)
                Button("Open Card") { menus.ask { boardCommands.openRequest = UUID() } }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!menus.boardInFront || boardCommands.selectedID == nil)
                Divider()
                Button("Move Card Left") { menus.ask { boardCommands.move(-1) } }
                    .keyboardShortcut("[", modifiers: .command)
                    .disabled(!menus.boardInFront || boardCommands.selectedID == nil)
                Button("Move Card Right") { menus.ask { boardCommands.move(1) } }
                    .keyboardShortcut("]", modifiers: .command)
                    .disabled(!menus.boardInFront || boardCommands.selectedID == nil)
                Divider()
                Button("Nudge Dispatcher") { let board = menus.board; Task { await board?.nudge() } }
                    .disabled(menus.board == nil)
                Button("Refresh Board") { let board = menus.board; Task { await board?.refresh() } }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(menus.board == nil)
            }
        }

        // The Live Activity's job on the Mac: the turns in flight and the approvals waiting, up
        // in the menu bar, with a badge on the Dock for what needs you.
        MenuBarExtra {
            TurnMenu().environment(model)
                .botWindowLiveness(needsKey: false)
        } label: {
            // A waveform while a voice session is live, else the turns and approvals.
            Image(systemName: voiceSession.isActive ? "waveform.badge.mic" : board.attention > 0 ? "exclamationmark.bubble.fill" : (board.running > 0 ? "ellipsis.message.fill" : "cloud.fill"))
                // VoiceOver read the symbol's own name ("Mostly Cloudy" for the cloud): the app's
                // name instead, with what is going on, in the words the panel and the rail use (a
                // separate value does not reach the status item, so it rides in the name).
                .accessibilityLabel(voiceSession.isActive ? "Vory, voice mode" : board.attention > 0 ? "Vory, \(board.attention) need\(board.attention == 1 ? "s" : "") you" : board.running > 0 ? "Vory, \(board.running) working" : "Vory")
        }
        .menuBarExtraStyle(.window)

        // Voice mode's window: small, above the others, opened by the main window when a
        // session starts and closed when it ends.
        Window("Voice Mode", id: MacWindow.voice) {
            MacVoiceHUD()
                .botWindowLiveness(needsKey: false)
                .environment(model)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .windowLevel(.floating)
        .windowBackgroundDragBehavior(.enabled)
        .restorationBehavior(.disabled)
        .defaultSize(width: MacVoiceHUD.size.width, height: MacVoiceHUD.size.height)
    }
}

/// What the menus and their keys may act on. While the app is locked that is nothing: its pages stay mounted behind the lock
/// (MacRootView). Each item asks as it's chosen too, not only as it's drawn.
@MainActor struct MacMenus {
    let model: AppModel
    /// The gateway in use (tests give their own).
    private let gateway: GatewayRuntime?

    init(model: AppModel, gateway: GatewayRuntime? = nil) {
        self.model = model
        self.gateway = gateway ?? model.runtime
    }

    var isOpen: Bool { !model.lock.isLocked }
    var runtime: GatewayRuntime? { isOpen ? gateway : nil }
    /// The Board page is the one showing: its menu's keys apply, the Chat menu's ⌘N and ⌘R do not.
    var boardInFront: Bool { isOpen && model.selectedTab == .kanban }
    /// That page's board, when the gateway has one.
    var board: KanbanStore? {
        guard boardInFront, let board = runtime?.kanban, board.isPresent else { return nil }
        return board
    }

    func ask(_ request: () -> Void) { if isOpen { request() } }
}

/// What the Chat menu acts on: the chat beside the list, and the approval it waits on. The window's pages stay mounted behind
/// the one on show (MacRootView), so a chat left open on another page is still up, and the menu leaves it alone.
@MainActor struct MacChatMenu {
    struct Approval {
        let chat: ChatSession
        let card: PendingCard
    }

    let model: AppModel

    var chat: ChatSession? { !model.lock.isLocked && model.selectedTab == .chats ? model.chatInFront : nil }
    /// The same chat, unless its page is there only to be read: another bot's is left to its owner.
    var ownChat: ChatSession? { model.chatInFrontIsReadOnly ? nil : chat }
    /// Voice mode may start: on the open chat, or on a new one when none is open.
    var startsVoice: Bool { !model.lock.isLocked && (chat == nil || ownChat != nil) }

    /// Only the card that's on screen, which is the first. One behind it waits its turn.
    var approval: Approval? {
        guard let chat = ownChat, let card = chat.firstCard, card.method == "approval" else { return nil }
        return Approval(chat: chat, card: card)
    }

    /// Answers the approval the menu was showing. With the app locked by now, another chat in front or that card no longer up,
    /// nothing is sent.
    func answer(_ asked: Approval?, _ choice: String) async {
        guard let asked, let now = approval, asked.chat === now.chat, asked.card.id == now.card.id else { return }
        await asked.chat.respond(card: asked.card, result: ["choice": .string(choice)])
    }
}

enum MacWindow {
    static let main = "main"
    static let voice = "voice"

    /// Opens the main window from outside a view (an App Intent, say): the window's own open
    /// action, kept from the root view when it first appeared. Nil until then, which only
    /// happens before the window has ever shown.
    @MainActor static var openMain: (() -> Void)?

    /// The main window in front, by the kept action; before one exists, the app is activated
    /// and the window scene restores itself.
    @MainActor static func bringMainForward() {
        openMain?()
        NSApp.activate()
    }
}
