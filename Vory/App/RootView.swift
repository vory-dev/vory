import os
import SwiftUI
#if os(iOS)
import UIKit
#endif
import VoryCore

#if os(iOS)
/// Hands the Chats page's shape to the pages and the model, and keeps the last one read outside the background.
private struct ChatsSplitShape: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    let split: Bool
    let live: Bool
    @Binding var shown: Bool?

    func body(content: Content) -> some View {
        content
            .environment(\.chatsSplit, split)
            .onChange(of: live, initial: true) { _, s in if scenePhase != .background { shown = s } }
            .onChange(of: scenePhase) { _, phase in if phase != .background { shown = live } }
            .onChange(of: split, initial: true) { _, s in model.chatsSplit = s }
            // The same value again once the layout has settled, as for `wideLayout`.
            .task(id: split) { model.chatsSplit = split }
    }
}
#endif

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    /// Two columns and the wide chat layout: see `wideLayout` below. Held while the scene is in the background (`shownWide`).
    private var wide: Bool { WindowGeometry.held(live: liveWide, holding: scenePhase == .background, last: shownWide) }
    private var liveWide: Bool { Self.isWide(regular: sizeClass == .regular, size: windowGeometry.bounds.size) }
    nonisolated static func isWide(regular: Bool, size: CGSize) -> Bool {
        guard size.width > 0, size.height > 0 else { return regular }   // not measured yet
        return regular && (size.width > size.height || size.width >= 700)
    }
    #if os(iOS)
    /// The Chats page as a split view: a wide window, or the open Duo upright. Held in the background as `wide` is.
    private var chatsSplit: Bool { WindowGeometry.held(live: liveChatsSplit, holding: scenePhase == .background, last: shownChatsSplit) }
    private var liveChatsSplit: Bool {
        liveWide || Self.isDuoOpenUpright(isDuo: DuoState.shared.isDuo, regular: sizeClass == .regular, size: windowGeometry.bounds.size)
    }
    /// The open Duo held upright (669 x 951). By the size class too, as `isWide` goes: a launch starts from the window the
    /// Duo had last, and a Duo folded closed since then is compact, so it starts in one column.
    nonisolated static func isDuoOpenUpright(isDuo: Bool, regular: Bool, size: CGSize) -> Bool {
        isDuo && regular && size.width >= 600 && size.height > size.width
    }
    @State private var shownChatsSplit: Bool?
    #endif
    /// `wide` as last read outside the background. There the system lays the scene out again for its snapshot, at
    /// another size class and shape (on the open Duo on its side: compact, then 466 × 678); read live, that took the
    /// Chats page to one column and back on every trip and left its header shifted (#537). The window's geometry and
    /// reserved regions hold the same way, and all of it is read again as the scene leaves the background. A scene
    /// that is only inactive (the switcher, an unfocused window still on screen) is never held.
    @State private var shownWide: Bool?
    /// The window's geometry for this scene, read from the window on every layout (see
    /// `WindowGeometry`); every view that lays out against the window reads it from the environment. On the Duo a launch
    /// starts from the last settled window until the first read (`DuoDeviceMemory.launchGeometry`).
    @State private var windowGeometry = DuoDeviceMemory.shared.launchGeometry()
    /// DEBUG: `-vory-show-tour` shows the first-run tour over a configured app.
    static let forceTour: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-vory-show-tour")
        #else
        return false
        #endif
    }()
    /// DEBUG: `-vory-show-welcome` shows the first screen (Get Started / Restore from iCloud)
    /// over a configured app.
    static let forceWelcome: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-vory-show-welcome")
        #else
        return false
        #endif
    }()
    /// Shown once, right after the first gateway is saved: install the Companion now or later.
    @AppStorage("companionPromptShown") private var companionPromptShown = false
    @AppStorage("notificationsSetupCardDone") private var setupCardDone = false
    @State private var showCompanionPrompt = false
    /// The first gateway was just saved: the Companion prompt is owed once the gateway is
    /// signed in and nothing else is asking.
    @State private var companionDue = false
    @State private var showInstaller = false
    /// The Companion's version when the gateway already runs one: the prompt then only asks to allow notifications.
    @State private var companionFound: String?

    var body: some View {
        ZStack {
            if model.store.isUnreadable {
                // The saved gateways can't be read yet (a phone still locked after a restart). Not the first-run tour,
                // whose first gateway would be saved over them.
                ContentUnavailableView("Waiting for Unlock", systemImage: "lock",
                                       description: Text("Vory reads your saved gateways once \(DeviceWords.this) is unlocked."))
                    .modifier(LockAccessibilityHidden())
            } else if !model.hasConnections || Self.forceTour || Self.forceWelcome {
                OnboardingView(skipWelcome: Self.forceTour)
                    .modifier(LockAccessibilityHidden())
            } else {
                MainTabView()
            }
            LockOverlay()
        }
        .background { DuoDetector() }
        #if os(iOS)
        // The welcome tour again, over the app as it is (#487, Settings › Troubleshooting, test builds only).
        .fullScreenCover(isPresented: Binding(get: { model.replayingTour }, set: { model.replayingTour = $0 })) {
            TourReplayView().withAppModel()
        }
        #endif
        .background { WindowGeometryReader(geometry: windowGeometry).ignoresSafeArea() }
        .background { TouchSignpostProbe().frame(width: 0, height: 0) }
        // The fold and the camera, for every floating piece below (Step D).
        .modifier(ReservedRegionsEnvironment())
        #if DEBUG && os(iOS)
        // `-vory-ax-oracle`: what VoiceOver would stop on, for UI tests (`VoiceOverOracle`, #409).
        .overlay(alignment: .topLeading) {
            if VoiceOverOracle.isOn { VoiceOverOracle.Probe().frame(width: 1, height: 1).allowsHitTesting(false) }
            // `-vory-card-probe`: where a toggled card's top was at each frame, for the card checks (#437).
            if CardMotionProbe.isOn { CardMotionProbe.Readout().frame(width: 1, height: 1).allowsHitTesting(false) }
            // `-vory-app-fingerprint`: what a tour replay must leave as it was, for its no-trace test (#487).
            if AppFingerprint.isOn { AppFingerprint.Readout().frame(width: 1, height: 1).allowsHitTesting(false) }
            // `-vory-coldopen-probe`: how the thread moved as the last chat opened, for the open checks (#449).
            if ColdOpenProbe.isOn { ColdOpenProbe.Readout().frame(width: 1, height: 1).allowsHitTesting(false) }
            if DemoDeliveredReadout.isOn { DemoDeliveredReadout().frame(width: 1, height: 1).allowsHitTesting(false) }
            // `-vory-morph-frames`: the top bar's capsules as drawn, for the headings and search fields checks (#516).
            if MorphFramesProbe.isOn { MorphFramesProbe.Readout().frame(width: 1, height: 1).allowsHitTesting(false) }
            if MorphFramesProbe.isOn && MorphFramesProbe.logs { MorphFramesProbe.LogReadout().frame(width: 1, height: 1).allowsHitTesting(false) }
            // `-vory-strip-finder`: the system's bar controls standing in the side strip on the page in front (#792).
            if StripItemsFinder.isOn {
                StripItemsFinder.Readout().frame(width: 1, height: 1).allowsHitTesting(false)
                StripItemsFinder.LayoutReadout(isDuo: model.isDuo).frame(width: 1, height: 1).allowsHitTesting(false)
            }
            // `-vory-live-activity-count`: Vory's own active Live Activity count on demand, for UI tests.
            if LiveActivityCountProbe.isOn { LiveActivityCountProbe.Readout().frame(width: 1, height: 1).allowsHitTesting(false) }
            // `-vory-pop-probe`: interactive-pop state of the navigation controller holding the open chat, for UI tests.
            if PopProbe.isOn { PopProbe.Readout().frame(width: 1, height: 1).allowsHitTesting(false) }
            // `-vory-path-probe`: the Chats path's count and what wrote it, for the turn and fold tests (#831).
            if ChatPathProbe.isOn {
                Text((["count \(model.chatPath.count)"] + ChatPathProbe.shared.lines).joined(separator: "\n"))
                    .frame(width: 1, height: 1).allowsHitTesting(false)
                    .accessibilityIdentifier("debug.chatpath")
            }
            // `-vory-lock-test`: how often the lock asked, and whether it and its cover are up.
            if LockTest.isOn {
                Text("asked \(LockTest.shared.asked) locked \(model.lock.isLocked ? "yes" : "no") covered \(model.lock.isCovered ? "yes" : "no")")
                    .frame(width: 1, height: 1).allowsHitTesting(false)
                    .accessibilityIdentifier("debug.lock")
            }
            // `-vory-motion-probe`: push/pop transition and reply-bar/keyboard timing readouts, for UI tests.
            if DuoMotionProbe.isOn {
                DuoMotionProbe.MotionReadout().frame(width: 1, height: 1).allowsHitTesting(false)
                DuoMotionProbe.KeyboardReadout().frame(width: 1, height: 1).allowsHitTesting(false)
                if DuoState.shared.composeSheet == nil {
                    DuoMotionProbe.TabReadout(tab: model.selectedTab).frame(width: 1, height: 1).allowsHitTesting(false)
                }
            }
        }
        #endif
        #if DEBUG
        // `-vory-geometry-probe`: the window's numbers in the corner, for reading a pose off a
        // screenshot (the Duo simulator has no other way to report its insets).
        .overlay(alignment: .topLeading) {
            if ProcessInfo.processInfo.arguments.contains("-vory-geometry-probe") {
                VerticalBarEdge { edge in
                    let g = windowGeometry
                    Text(String(format: "%.0fx%.0f  safe t%.0f l%.0f b%.0f r%.0f  bar %@  wide %@  hidden %@ kb %@ open %@ hiders %d mw %@ v %@ row %.0f room %.0f  split %@ overlay %@ columns %@", g.bounds.width, g.bounds.height, g.safeArea.top, g.safeArea.leading, g.safeArea.bottom, g.safeArea.trailing, edge.map { $0 == .leading ? "leading" : "trailing" } ?? "bottom", wide ? "yes" : "no", model.tabBarHidden ? "yes" : "no", model.keyboardUp ? "yes" : "no", model.chatsPathOpen ? "yes" : "no", model.tabBarHiders[model.selectedTab] ?? 0, model.wideLayout ? "yes" : "no", model.tabBarVertical ? "yes" : "no", MorphState.shared.rootRowBottom, TopBarRoom.lastRoom, model.chatsSplit ? "yes" : "no", model.chatsListOverlays ? "yes" : "no", ChatPathProbe.shared.columns))
                        .font(.caption2.monospaced()).padding(4).background(.yellow.opacity(0.9)).foregroundStyle(.black)
                        .accessibilityIdentifier("geometry.window")
                        // Below the morph bar's chat row (its capsules sit 30 pt lower since
                        // 2026-10-12): at 40 the probe sat over Back and a UI test's tap missed.
                        .padding(.top, 150).allowsHitTesting(false)
                        .overlay(alignment: .bottomLeading) {
                            Text("root \(model.tabAtRoot[model.selectedTab].map { $0 ? "yes" : "no" } ?? "nil")  probe \(RootArrivalProbe.last)")
                                .font(.caption2.monospaced()).padding(4).background(.orange.opacity(0.9)).foregroundStyle(.black)
                                .offset(y: 22).allowsHitTesting(false)
                        }
                }
            }
        }
        // `-vory-geometry-probe`, the Duo's fold (stage 2): every reserved region the window reports, active or not, in
        // window space, and the margins the system gives each, read straight from the geometry; and the keyboard's overlap.
        .overlay {
            if ProcessInfo.processInfo.arguments.contains("-vory-geometry-probe") {
                #if os(iOS)
                if #available(iOS 27.1, *) { RegionsProbe(keyboard: windowGeometry.keyboardOverlap).ignoresSafeArea().allowsHitTesting(false) }
                #endif
            }
        }
        #if os(iOS)
        // `-vory-hinge-probe`: every hinge change the window reports (Duo stage 4, the blink as it opens).
        .modifier(HingeProbe.IfOn())
        #endif
        #endif
        #if os(iOS)
        // The faces blink once as a foldable phone opens (Duo stage 4).
        .modifier(HingeOpenBlink())
        #endif
        .environment(\.windowGeometry, windowGeometry)
        // Wide on a regular-width window that is wider than tall or at least 700 pt wide (any
        // iPad, the open Duo in landscape); the phone layout otherwise, which includes the open
        // Duo upright (669 pt) and a narrow Stage Manager or Split View window. The window's shape
        // decides, never the device or a pose. The Chats page alone has two columns on the open Duo
        // upright too, its list over the chat (`chatsSplit`).
        .environment(\.wideLayout, wide)
        #if os(iOS)
        .modifier(ChatsSplitShape(split: chatsSplit, live: liveChatsSplit, shown: $shownChatsSplit))
        #endif
        .onChange(of: liveWide, initial: true) { _, w in if scenePhase != .background { shownWide = w } }
        .onChange(of: scenePhase) { _, phase in
            if phase != .background { shownWide = liveWide }
            // Back in front: a chat's push or pop the app left in the middle of ends where the Chats stack stands, so
            // the bar draws where it is heading (#780).
            if phase == .active, MorphTopBar.on { MorphState.shared.cameToFront() }
        }
        .onChange(of: wide, initial: true) { _, w in model.wideLayout = w }
        // Belt and braces: the same value again once the layout has settled after a change of
        // shape (the Duo's turn from one column to two).
        .task(id: wide) { model.wideLayout = wide }
        // The bar steps aside for the keyboard (a name field in Settings had it floating on top).
        // A keyboard is up when its frame overlaps the window now (`WindowGeometry`), not when a
        // will-show was seen: a turn of the open Duo took the keyboard away without a will-hide
        // and the bar stayed hidden behind it; the iPad's hardware-keyboard bar counts the same way.
        .onChange(of: windowGeometry.keyboardOverlap > 0, initial: true) { _, up in model.keyboardUp = up }
        .onAppear {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-vory-show-companion-prompt") { showCompanionPrompt = true }
            if ProcessInfo.processInfo.arguments.contains("-vory-show-setup") { showInstaller = true }
            if AppModel.forceSignIn, let c = model.store.active { model.signInPrompt = [c] }
            // The intents' work without Siri: `-vory-start-voice` does what "Start voice mode" does;
            // `-vory-ask <question>` runs "Ask Vory" and logs the answer (subsystem dev.vory).
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-vory-start-voice") { model.requestVoiceMode() }
            if let i = args.firstIndex(of: "-vory-ask"), i + 1 < args.count {
                let question = args[i + 1]
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1))
                    let answer = await SiriAsk.ask(question)
                    UtteranceListener.log.notice("Ask Vory → \(answer, privacy: .public)")
                }
            }
            #endif
        }
        .onChange(of: model.hasOwnGateway) { had, has in
            if !had, has, !companionPromptShown { companionDue = true; offerCompanion() }
        }
        // One sheet at a time, and none over the lock: the sign-in a restore owes comes first,
        // the Companion prompt once that is settled (its check needs a signed-in gateway).
        .onChange(of: model.signInPrompt.isEmpty) { _, _ in offerCompanion() }
        .onChange(of: model.needsSignIn == nil) { _, _ in offerCompanion() }
        .onChange(of: model.lock.isLocked) { _, _ in offerCompanion() }
        .sheet(isPresented: Binding(get: { !model.signInPrompt.isEmpty && !model.lock.isLocked && !showCompanionPrompt && !showInstaller },
                                    set: { if !$0 { model.signInPrompt = [] } })) {
            GatewaySignInSheet(connections: model.signInPrompt).withAppModel()
        }
        .sheet(isPresented: $showCompanionPrompt) {
            CompanionPromptSheet(found: companionFound, install: {
                // Installed from here: the Settings suggestion never needs to show.
                setupCardDone = true
                showCompanionPrompt = false
                showInstaller = true
            }, allow: {
                // Allowed: the token arrives, the device file goes up, the Companion sends here.
                setupCardDone = true
                showCompanionPrompt = false
                Task { _ = await model.push.requestAuthorization() }
            }, later: {
                setupCardDone = false
                showCompanionPrompt = false
            })
            .withAppModel()
        }
        .sheet(isPresented: $showInstaller) {
            NavigationStack {
                SetupWizardHost()
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showInstaller = false } } }
            }
            .withAppModel()
        }
    }
}

extension RootView {
    /// Shows the Companion prompt when it is owed and nothing stands in its way.
    private func offerCompanion() {
        guard companionDue, !companionPromptShown, model.hasOwnGateway, model.signInPrompt.isEmpty, model.needsSignIn == nil, !model.lock.isLocked else { return }
        companionDue = false
        companionPromptShown = true
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            // A gateway set up from another device already has the Companion: no install to offer.
            var found: String?, read = false
            if let rt = await CompanionPromptSheet.gatewayToAsk({ model.runtime }) {
                do { found = try await CompanionPromptSheet.installedVersion(on: rt); read = model.runtime === rt } catch {}
            }
            // Not known, or the gateway went or something came up meanwhile: no prompt now, and it stays owed (#901).
            guard read, model.hasOwnGateway, !model.isInDemo, !showInstaller,
                  model.signInPrompt.isEmpty, model.needsSignIn == nil, !model.lock.isLocked else {
                companionDue = true; companionPromptShown = false
                return
            }
            companionFound = found
            showCompanionPrompt = true
        }
    }
}

/// Hosts the lock cover in its own view so cover changes animate the cover alone and never invalidate or animate
/// `MainTabView` behind it. Hit-testing stops the moment the cover begins to fade out.
private struct LockOverlay: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack {
            if model.lock.isCovered {
                LockScreenView()
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(model.lock.isCovered)
        // There at once, for the picture the app switcher keeps as the app leaves; it fades only as it goes.
        .animation(model.lock.isCovered ? nil : .default, value: model.lock.isCovered)
    }
}

/// Hides a view from VoiceOver while the app is locked without making its enclosing view depend on `model.lock.isLocked`.
private struct LockAccessibilityHidden: ViewModifier {
    @Environment(AppModel.self) private var model
    var hidden = false

    func body(content: Content) -> some View {
        content.accessibilityHidden(hidden || model.lock.isLocked)
    }
}

/// The lock's cover over the pages. Its words, its button and the question come once the app is locked: a cover that only
/// hides the pages from the app switcher goes by itself.
struct LockScreenView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack {
            Rectangle().fill(.regularMaterial).ignoresSafeArea()
            VStack(spacing: 20) {
                Image(systemName: "lock.fill").font(.system(size: 44)).foregroundStyle(.secondary).accessibilityHidden(true)
                Group {
                    Text("Vory is locked").font(.title2.weight(.semibold))
                    if let e = model.lock.lastError { Text(e).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                    Button("Unlock with \(model.lock.biometryName)") { Task { await model.lock.unlock() } }
                        .buttonStyle(.glassProminent)
                }
                .opacity(model.lock.isLocked ? 1 : 0)
                .accessibilityHidden(!model.lock.isLocked)
            }
            .padding()
        }
        .task(id: model.lock.isLocked) { if model.lock.isLocked { await model.lock.unlock() } }
        .onChange(of: model.lock.isLocked, initial: true) { _, locked in
            guard locked else { return }
            putKeyboardAway()
            UIAccessibility.post(notification: .screenChanged, argument: nil)
        }
        // No field behind the lock takes the keyboard while it's up.
        .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { _ in keepKeyboardAway() }
        .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidBeginEditingNotification)) { _ in keepKeyboardAway() }
    }

    /// From whichever field has it, one in a sheet too.
    private func putKeyboardAway() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    /// A turn later, once the field is through with taking it.
    private func keepKeyboardAway() {
        DispatchQueue.main.async { if model.lock.isLocked { putKeyboardAway() } }
    }
}

#if os(iOS)
/// The iPad hardware keys (#816): hidden buttons carry the Cmd-N and Cmd-Shift-P shortcuts at the app's root, where
/// they answer from any page. A view of their own, so the chat on screen is read here and MainTabView's body doesn't
/// depend on it. Zero-sized and clipped, they stay out of the layout, the screen-reader order and the taps; their
/// titles are what the iPad's list of shortcuts (hold Cmd) shows. The identifiers let tests tell them from the real
/// New Chat controls, since XCUITest still lists a hidden button. Off under the lock's cover.
private struct HardwareKeys: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack {
            Button("New Chat") { model.isDuo ? model.duoStartNewChat() : model.nonDuoStartNewChat() }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(model.runtime == nil || model.lock.isCovered)
                .accessibilityIdentifier("keys.newChat")
            Button("Pin or Unpin Chat") { Task { await togglePin() } }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(model.runtime == nil || model.visibleChatID?.isEmpty != false || model.lock.isCovered)
                .accessibilityIdentifier("keys.pinChat")
        }
        .frame(width: 0, height: 0)
        .clipped()
        .accessibilityHidden(true)
    }

    /// Cmd-Shift-P (#816): pin or unpin the chat on screen. The row is read first (the app holds no
    /// pin state for the open chat, it lives on the list's row, and guessing would unpin one that
    /// is already pinned), then the same patch the list's row menu sends; the list reloads by
    /// notification, all its pages being alive in the tab tree. A gateway whose Hermes is too old
    /// to pin is told so at once, as the row menu does, and a refusal is remembered as there.
    private func togglePin() async {
        guard let runtime = model.runtime, let chat = model.visibleChat, !chat.storedID.isEmpty else { return }
        if PinSupport.refused(runtime.connection.id) { chat.banner = PinSupport.tooOld; return }
        let profile = chat.profile ?? runtime.selectedProfile
        let pinned: Bool
        do {
            let row: JSONValue = try await runtime.api.get("/api/sessions/\(chat.storedID)", profile: profile)
            pinned = row["pinned"]?.boolValue ?? ((row["pinned"]?.doubleValue ?? 0) != 0)
        } catch {
            chat.banner = "Could not read the chat: \(PinSupport.reason(error))"
            return
        }
        do {
            try await SessionMutation.patch(runtime.api, id: chat.storedID, profile: profile, fields: ["pinned": .bool(!pinned)])
            NotificationCenter.default.post(name: .refreshChats, object: nil)
        } catch {
            if PinSupport.isOldGatewayRefusal(error) {
                PinSupport.noteRefused(runtime.connection.id)
                chat.banner = PinSupport.tooOld
            } else {
                chat.banner = "Could not \(pinned ? "unpin" : "pin") the chat: \(PinSupport.reason(error))"
            }
        }
    }
}
#endif

/// Latches Duo recognition as soon as the window's reserved regions or vertical bar edge arrive,
/// even during onboarding before `MainTabView` mounts.
private struct DuoDetector: View {
    @Environment(\.windowGeometry) private var windowGeometry
    @Environment(\.reservedRegions) private var regions

    var body: some View {
        VerticalBarEdge { edge in
            let isDuoLive = DuoPoseRules.isDuo(
                barsVertical: edge != nil,
                statusStrip: StatusStrip.side(of: windowGeometry.safeArea) != nil,
                hasFold: regions.reported.contains { $0.kind == .fold },
                statusInCorner: regions.statusInCorner(width: windowGeometry.bounds.width),
                remembered: DuoDeviceMemory.shared.isRemembered
            )
            Color.clear
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
                .onChange(of: isDuoLive, initial: true) { _, now in
                    if now {
                        if !DuoState.shared.isDuo { DuoState.shared.isDuo = true }
                        DuoDeviceMemory.shared.markDuo()
                    }
                }
        }
    }
}

struct MainTabView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.windowGeometry) private var windowGeometry
    @Environment(\.reservedRegions) private var regions
    @AppStorage("launchTab") private var launchTab = "chats"
    @AppStorage(TabLayout.storageKey) private var layoutRaw = ""
    @AppStorage(TabLayout.duoStorageKey) private var duoLayoutRaw = ""
    /// The chosen first screen while its page is still hidden: the Board is off the bar until
    /// the plugin's probe answers, so "Open Vory on: Board" opened on Chats. It waits for the
    /// answer, a few seconds at most, as the Mac's launch page does.
    @State private var launchTabPending: AppModel.AppTab?

    var body: some View {
        VerticalBarEdge { edge in
            let vertical = edge != nil
            let isDuoLive = DuoPoseRules.isDuo(
                barsVertical: vertical,
                statusStrip: StatusStrip.side(of: windowGeometry.safeArea) != nil,
                hasFold: regions.reported.contains { $0.kind == .fold },
                statusInCorner: regions.statusInCorner(width: windowGeometry.bounds.width),
                remembered: DuoDeviceMemory.shared.isRemembered
            )
            let useStockDuo = model.isDuo || isDuoLive
            let tabs = TabLayout.resolved(raw: layoutRaw, duoRaw: duoLayoutRaw, isDuo: useStockDuo).visible(hiding: model.hiddenTabs)
            Group {
                if useStockDuo {
                    // iPhone Duo in every pose: Apple's stock TabView (vertical at the foot of
                    // the side strip when closed or on its side/book; bottom tab bar when open upright) and stock
                    // navigation bars. Never swapped back across pose transitions, and isolated from non-Duo
                    // `tabBarHidden` / `popProgress` state so push and pop animations run uninterrupted.
                    DuoTabView(tabs: tabs, content: content(for:))
                } else {
                    // Every non-Duo iPhone and iPad: Vory's own bottom tab bar and MorphTopBar, unchanged.
                    NonDuoTabHost(
                        tabs: tabs,
                        compose: { compose() },
                        composeFull: { composeFull() },
                        voice: { voiceChat($0) },
                        content: content(for:)
                    )
                }
            }
            .onChange(of: vertical, initial: true) { _, v in
                if model.tabBarVertical != v { model.tabBarVertical = v }
            }
            .onChange(of: isDuoLive, initial: true) { _, now in
                if now {
                    if !DuoState.shared.isDuo { DuoState.shared.isDuo = true }
                    DuoDeviceMemory.shared.markDuo()
                }
            }
            .onChange(of: windowGeometry.bounds.width > 0, initial: true) { _, measured in
                // Once per non-Duo phone: the bar becomes Home, Chats, Bots, Settings. Never written on a Duo.
                guard measured, !useStockDuo, !UserDefaults.standard.bool(forKey: TabLayout.homeFirstAppliedKey) else { return }
                layoutRaw = TabLayout.default.encoded
                UserDefaults.standard.set(true, forKey: TabLayout.homeFirstAppliedKey)
                applyLaunchTab(isDuo: false)
            }
            .onChange(of: useStockDuo, initial: true) { _, duo in
                applyLaunchTab(isDuo: duo)
            }
            // The probe answered and the chosen page is on the bar now: open on it, unless the
            // person has already gone somewhere else or a chat was asked for meanwhile.
            .onChange(of: model.hiddenTabs) { was, hidden in
                guard let tab = launchTabPending, was.contains(tab), !hidden.contains(tab) else { return }
                launchTabPending = nil
                let visible = TabLayout.resolved(raw: layoutRaw, duoRaw: duoLayoutRaw, isDuo: useStockDuo).visible(hiding: hidden)
                if model.selectedTab == visible.first || model.selectedTab == .chats { model.openOnLaunchTab(tab) }
            }
            .onChange(of: tabs) { _, now in
                // The selected tab was removed from the layout: fall back to Chats instead of a blank pane.
                if !now.contains(model.selectedTab) { model.selectedTab = .chats }
            }
            .onChange(of: windowGeometry.bounds) { _, b in
                if DuoState.shared.isDuo, !windowGeometry.seeded, !windowGeometry.holding {
                    DuoDeviceMemory.shared.noteWindow(bounds: b, safeArea: windowGeometry.safeArea)
                }
            }
            .onChange(of: windowGeometry.safeArea) { _, s in
                if DuoState.shared.isDuo, !windowGeometry.seeded, !windowGeometry.holding {
                    DuoDeviceMemory.shared.noteWindow(bounds: windowGeometry.bounds, safeArea: s)
                }
            }
        }
        // No blank band under the bar at the top of any page: the first card sits right there.
        .contentMargins(.top, 0, for: .scrollContent)
        // "Read replies aloud" listens for finished replies in the chat in front.
        .task { VoiceCoordinator.shared.observeReplies() }
        // The back swipe's progress reaches the bar through FullScreenPop; the finish animates
        // over what is left of the transition, the scrub itself does not animate.
        // On the Duo, UIKit's stock TabView and vertical navigation bar own the pop transition,
        // so we skip mutating `model.popProgress` inside a `disablesAnimations` transaction.
        .onAppear {
            FullScreenPop.onProgress = { fraction, ended, duration in
                guard !model.isDuo else { return }
                if ended {
                    Perf.stamp("pop: progress ended fraction=\(fraction) over \(duration)")
                    withAnimation(.easeOut(duration: duration)) { model.popProgress = fraction }
                    // The morph prototype's controls finish with the bar, over the same remainder.
                    if MorphTopBar.active(model) { MorphState.shared.release(fraction, over: duration) }
                    // After the transition the path has changed and the bar is shown by its own
                    // state again; the progress goes back to zero for the next chat, unanimated.
                    DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.05) { var t = Transaction(); t.disablesAnimations = true; withTransaction(t) { model.popProgress = 0 } }
                } else {
                    var t = Transaction(); t.disablesAnimations = true
                    withTransaction(t) { model.popProgress = fraction }
                    // The morph prototype's controls follow the finger (2026-10-12).
                    if MorphTopBar.active(model) { MorphState.shared.scrub(fraction) }
                }
            }
        }
        #if os(iOS)
        // iPad hardware keys (#816): hidden buttons carry the Cmd-N and Cmd-Shift-P shortcuts at the
        // app's root, where they answer from any page. The Mac's own menu (VoryMacApp) holds its Cmd-N;
        // these are the iPad's. The buttons answer to the keys, never to a touch.
        .background { HardwareKeys() }
        #endif
        // Stock New Message sheet presented over whichever tab is active without ever changing `selectedTab`.
        // Pushing the started chat waits until `onDismiss` (after sheet dismissal finishes) so transitions never overlap.
        .sheet(item: Bindable(DuoState.shared).composeSheet, onDismiss: {
            DispatchQueue.main.async {
                model.consumePendingComposePush()
            }
        }) { request in
            DuoComposeSheetHost(request: request).withAppModel()
        }
    }

    private func applyLaunchTab(isDuo: Bool) {
        // The chosen first screen (Settings › Home), when it is still on the bar.
        // A page the gateway cannot show (the Board without its plugin) is not opened on: it drew blank.
        // `AppModel.init()` already resolves `launchTab` before the first `TabView` mounts so
        // `UITabBarController` lands on the right tab from frame 0 with no post-layout flip.
        guard let tab = AppModel.AppTab(rawValue: launchTab),
              TabLayout.resolved(raw: layoutRaw, duoRaw: duoLayoutRaw, isDuo: isDuo).visible().contains(tab) else { return }
        if !model.hiddenTabs.contains(tab) {
            model.openOnLaunchTab(tab)
        } else {
            launchTabPending = tab
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(8))
                launchTabPending = nil
            }
        }
    }


    /// The non-Duo compose circle: quick chat with the front/current bot on Chats; long-press / options sheet
    /// opens New Message as a stock sheet over the current tab without switching tabs.
    private func compose() { model.nonDuoStartNewChat() }
    private func composeFull() { model.presentComposeSheet(mode: .options, initialProfile: nil) }
    /// The non-Duo mic circle: a fresh chat with the bot named under it, else the front/selected bot, straight into voice mode (#237).
    private func voiceChat(_ profile: String?) { model.nonDuoStartVoiceChat(profile) }

    @ViewBuilder private func content(for tab: AppModel.AppTab) -> some View {
        switch tab {
        // The list beside the open chat on a wide window; the list with the chat pushed over it
        // on a narrow one. One view for both, so a fold or a resize keeps the open chat.
        case .chats: ChatsSplitPage()
        case .bots: BotsView()
        case .files: GatewayPage { FilesView(rt: $0) }
        case .settings: SettingsView()
        case .sessions: DuoTabNavigationStack(tab: .sessions) { BotPage(.more) { SessionsView(bot: $0) }.navigationTitle("Sessions").tabRoot(.sessions) }
        case .cron: DuoTabNavigationStack(tab: .cron) { GatewayPage { CronView(rt: $0) }.navigationTitle("Scheduled Tasks").tabRoot(.cron) }
        case .kanban: DuoTabNavigationStack(tab: .kanban) { GatewayPage { KanbanView(rt: $0) }.tabRoot(.kanban) }
        case .approvals: DuoTabNavigationStack(tab: .approvals) { ApprovalsView().navigationTitle("Approvals").tabRoot(.approvals) }
        case .system: DuoTabNavigationStack(tab: .system) { GatewayPage { SystemView(rt: $0) }.navigationTitle("System").tabRoot(.system) }
        case .dashboard: DuoTabNavigationStack(tab: .dashboard) { DashboardView().tabRoot(.dashboard) }
        case .projects: DuoTabNavigationStack(tab: .projects) { GatewayPage { ProjectsView(rt: $0) }.tabRoot(.projects) }
        case .status: DuoTabNavigationStack(tab: .status) { StatusView().tabRoot(.status) }
        }
    }
}

/// Non-Duo iPhone and iPad tab host: keeps `VoryTabBar`, `MorphBarHost`, and `TabPageAccessibility`
/// unchanged while isolating `model.tabBarHidden` / `model.popProgress` / `model.tabBarReserved`
/// observations from `MainTabView` and `DuoTabView`.
private struct NonDuoTabHost<Content: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.windowGeometry) private var windowGeometry
    var tabs: [AppModel.AppTab]
    var compose: () -> Void
    var composeFull: () -> Void
    var voice: (String?) -> Void
    @ViewBuilder var content: (AppModel.AppTab) -> Content

    var body: some View {
        let barHeight = VoryTabBar.reservedHeight(in: windowGeometry)
        let hiddenFraction: CGFloat = model.tabBarHidden ? max(0, 1 - model.popProgress) : 0
        let pages = ZStack {
            // Every page stays alive (its navigation stack, scroll position, drafts); only the
            // selected one is visible and touchable, which is what the system TabView does too.
            ForEach(tabs, id: \.self) { tab in
                content(tab)
                    .opacity(model.selectedTab == tab ? 1 : 0)
                    // The morph prototype's "cut" variant: the page swap is not animated. Only
                    // the swap: unscoped, this took the animation out of every change inside
                    // every page, and a page's own moves (a pinned chat going up, #372) jumped.
                    .transaction(value: model.selectedTab) { if MorphTopBar.cutsPages { $0.animation = nil } }
                    .allowsHitTesting(model.selectedTab == tab)
                    .modifier(LockAccessibilityHidden(hidden: model.selectedTab != tab))
                    // A hidden page's faces hold still: at opacity 0 they kept their
                    // timelines running (the Bots grid's fourteen behind the Chats list).
                    .environment(\.botsLive, model.selectedTab == tab)
                    .environment(\.pageTab, tab)
            }
        }
        #if os(iOS)
        // A hidden page's navigation and split controllers stay mounted at opacity 0, and the hiding above stops at
        // their edge: their bars, search fields, banners and pushed pages stayed in the accessibility tree (#792).
        .background {
            NonDuoAccessibilityHost(tabs: tabs)
        }
        #endif
        // The morph prototype's top controls, over every page and outside the stacks.
        .overlay(alignment: .top) {
            if MorphTopBar.active(model) {
                MorphBarHost()
                    .modifier(LockAccessibilityHidden())
            }
        }
        // Reserves the bar's height so lists end before it; the bar itself is hidden (slid off the
        // bottom edge) inside a chat and the setup wizard, and the pages then use the full height.
        let bar = VoryTabBar(tabs: tabs, compose: compose, composeFull: composeFull, voice: voice)
            // Hidden for an open chat, the bar comes back by the back swipe's progress (the
            // finger scrubs it, a cancelled swipe sends it out again); the button Back and
            // the push keep the snappy slide below.
            .offset(y: 140 * hiddenFraction)
            .opacity(1 - hiddenFraction)
            // The slide and fade animate; the reserved size below does not. Animating the
            // safe-area inset while a chat opened made its thread bounce up and down. The
            // size comes back only after a popped chat has gone (`tabBarReserved`).
            .animation(.snappy(duration: 0.3), value: model.tabBarHidden)
            .frame(height: model.tabBarReserved ? barHeight : 0, alignment: .bottom)
            // Not tappable while it slides away: a tap then switched tabs under an open chat.
            .allowsHitTesting(!model.tabBarHidden)
            .modifier(LockAccessibilityHidden(hidden: model.tabBarHidden))
        pages
            .safeAreaInset(edge: .bottom, spacing: 0) { bar }
            // Lists on every page (roots and the pages pushed over them) do not pick up the bar's
            // inset on this iOS (their last rows ended under the bar), so their scroll content gets
            // the bar's height plus a breath of room. Inside a chat the bar is hidden and this is 0;
            // the thread measures its own margin against the composer.
            .contentMargins(.bottom, model.tabBarReserved ? barHeight + 16 : 0, for: .scrollContent)
            .onChange(of: model.tabBarHidden) { _, h in Perf.stamp("pop: tabBarHidden=\(h)") }
    }
}

#if os(iOS)
/// Reads `model.lock.isLocked` in a view of its own so locking and unlocking do not re-evaluate `NonDuoTabHost` or `VoryTabBar`.
private struct NonDuoAccessibilityHost: View {
    @Environment(AppModel.self) private var model
    var tabs: [AppModel.AppTab]

    var body: some View {
        TabPageAccessibility.Host(selected: model.selectedTab, locked: model.lock.isLocked, tabs: tabs, wide: model.wideLayout)
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
#endif


#if os(iOS)
/// The hinge's last reading (iOS 27.1, a foldable phone), kept from launch for Settings › Troubleshooting › Screen layout
/// (#516); nil before one has come, and always on a phone that doesn't fold.
@MainActor @Observable final class DevicePosture {
    static let shared = DevicePosture()
    struct Reading: Equatable { var status: String; var degrees: Double }
    var last: Reading?
}

/// The faces blink once as a foldable phone opens (Duo stage 4): the root watches the hinge and the window and stamps
/// `BotAmbient.opened` when `HingeOpenRule` says (the later of 0.3 s after the hinge leaves closed and the open
/// display's window; none if that window doesn't come within 2 s). Nothing on a phone that doesn't fold, where no hinge
/// reading comes, or before iOS 27.1.
struct HingeOpenBlink: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) { content.modifier(Watch()) } else { content }
    }

    @available(iOS 27.1, *)
    private struct Watch: ViewModifier {
        @Environment(\.windowGeometry) private var windowGeometry
        @State private var rule = HingeOpenRule()
        /// Bumped whenever the waiting opening changes: an earlier wait that wakes to a newer one does nothing.
        @State private var generation = 0

        private static var now: Double { Date().timeIntervalSinceReferenceDate }

        private static func status(_ s: DeviceHinge.Status) -> HingeOpenRule.Status {
            s == .closed ? .closed : s == .fullyOpen ? .open : .partly
        }

        func body(content: Content) -> some View {
            content
                .onHingeChange { old, new in
                    guard let n = new.hinge else { return }
                    DevicePosture.shared.last = .init(status: n.status == .closed ? "Closed" : n.status == .fullyOpen ? "Open" : n.status == .partiallyOpen ? "Partly open" : "Other",
                                                      degrees: n.angle.degrees)
                    let before = (rule.leftClosedAt, rule.windowAt)
                    rule.hinge(from: old.hinge.map { Self.status($0.status) }, to: Self.status(n.status), at: Self.now)
                    if before != (rule.leftClosedAt, rule.windowAt) { schedule() }
                }
                .onChange(of: windowGeometry.bounds.size, initial: true) { _, size in
                    let before = (rule.leftClosedAt, rule.windowAt)
                    rule.window(size, at: Self.now)
                    if before != (rule.leftClosedAt, rule.windowAt) { schedule() }
                    #if DEBUG
                    BotAmbient.blinkLog(String(format: "BLINKWIN %.0fx%.0f", size.width, size.height))
                    #endif
                }
                #if DEBUG
                // For the hinge legs: a second appearance means the root was made again (its rule with it), not resized.
                .onAppear { BotAmbient.blinkLog("BLINKWATCH appear") }
                #endif
        }

        /// Waits for the opening's blink and stamps it, or gives the opening up when no open window came in time.
        private func schedule() {
            generation += 1
            let g = generation
            if let at = rule.blinkAt {
                Task { @MainActor in
                    let wait = at - Self.now
                    if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                    guard g == generation, rule.blinkAt != nil else { return }
                    #if DEBUG
                    BotAmbient.blinkLog(String(format: "BLINKSTAMP left %.3f window %.3f due %.3f", rule.leftClosedAt ?? 0, rule.windowAt ?? 0, at))
                    #endif
                    rule.done()
                    BotAmbient.shared.opened = Date()
                }
            } else if let left = rule.leftClosedAt {
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(max(0, left + HingeOpenRule.windowWait - Self.now) + 0.05))
                    guard g == generation, rule.gaveUp(at: Self.now) else { return }
                    #if DEBUG
                    BotAmbient.blinkLog(String(format: "BLINKGIVEUP left %.3f", left))
                    #endif
                    rule.done()
                }
            }
        }
    }
}
#endif

#if DEBUG && os(iOS)
/// DEBUG, `-vory-geometry-probe`: the window's reserved regions as the system reports them (stage 2 of the Duo work):
/// division (the fold) and occlusion (a camera), each with its frame in window space, its margins and whether it is
/// active, included inactive ones; printed in a band the fold doesn't cover.
@available(iOS 27.1, *)
private struct RegionsProbe: View {
    var keyboard: CGFloat
    var body: some View {
        GeometryReader { proxy in
            let line: (ReservedRegion) -> String = { r in
                let f = r.frame, m = r.margins
                return String(format: "%@ %@ x%.0f y%.0f w%.0f h%.0f m%.0f/%.0f/%.0f/%.0f", r.kind == .division ? "fold" : "occl",
                              r.isActive ? "ON" : "off", f.minX, f.minY, f.width, f.height, m.top, m.leading, m.bottom, m.trailing)
            }
            let all = proxy.reservedRegions(kind: .division, options: .includeInactive) + proxy.reservedRegions(kind: .occlusion, options: .includeInactive)
            Text((all.isEmpty ? ["no regions"] : all.map(line)).joined(separator: "\n") + String(format: "\nwin %.0fx%.0f kb %.0f", proxy.size.width, proxy.size.height, keyboard))
                .font(.caption2.monospaced()).padding(4).background(.mint.opacity(0.9)).foregroundStyle(.black)
                // The fold's frame for the pose tests (FoldPoseUITests), read off this text.
                .accessibilityIdentifier("geometry.regions")
                .position(x: min(proxy.size.width - 130, 160), y: 250)
        }
    }
}

/// DEBUG, `-vory-hinge-probe`: every hinge change the window reports, oldest first (the time, the old and the new
/// status, the new angle), in a band at the foot of the window and in the log as `HINGE` lines; the UI tests read
/// `hinge.probe`'s value. It tells whether the simulator sends them for Device Hub's posture buttons (Duo stage 4,
/// the blink as the phone opens).
private enum HingeProbe {
    static let isOn = ProcessInfo.processInfo.arguments.contains("-vory-hinge-probe")

    struct IfOn: ViewModifier {
        func body(content: Content) -> some View {
            if #available(iOS 27.1, *), HingeProbe.isOn { content.modifier(Readout()) } else { content }
        }
    }

    @available(iOS 27.1, *)
    struct Readout: ViewModifier {
        @State private var lines: [String] = []

        func body(content: Content) -> some View {
            content
                .onHingeChange { old, new in
                    let angle = new.hinge.map { String(format: "%.0f", $0.angle.degrees) } ?? "-"
                    let line = "\(Date().formatted(.dateTime.hour().minute().second().secondFraction(.fractional(2)))) \(Self.name(old)) > \(Self.name(new)) \(angle)"
                    // Written straight to standard output, unbuffered: to a file (simctl launch --stdout) print's output is
                    // block-buffered, so the lines could come late, or be lost when the app is stopped.
                    FileHandle.standardOutput.write(Data("HINGE \(line)\n".utf8))
                    lines.append(line)
                }
                .overlay(alignment: .bottomLeading) {
                    Text(lines.isEmpty ? "hinge: none yet" : lines.suffix(8).joined(separator: "\n"))
                        .font(.caption2.monospaced()).padding(4).background(.mint.opacity(0.9)).foregroundStyle(.black)
                        .accessibilityIdentifier("hinge.probe")
                        .accessibilityValue(lines.joined(separator: " | "))
                        .padding(.bottom, 140).allowsHitTesting(false)
                }
        }

        private static func name(_ c: DeviceHingeContext) -> String {
            guard let h = c.hinge else { return "nil" }
            if h.status == .closed { return "closed" }
            if h.status == .partiallyOpen { return "partly" }
            if h.status == .fullyOpen { return "open" }
            return "other"
        }
    }
}
#endif

#if os(iOS)
/// #792: a tab that isn't selected stays mounted at opacity 0 (its stack, scroll place and drafts live on), and the
/// accessibilityHidden on its page stops at its UIKit navigation or split controller: the bars, search fields, top banners
/// and pushed pages inside stayed in the accessibility tree, for VoiceOver and for XCUITest's queries. This mutes each
/// hidden tab's container views (hidden, with an empty element list, which XCUITest's snapshot follows too): the
/// controller's own view and each navigation controller's view in it, plain UIKit containers that everything else of the
/// tab sits inside. Pages, bars and search fields are never written: their element lists are computed, and a list read and
/// set back would freeze the tree. When the tab is selected again, each container's hidden flag comes back as it was and
/// its list goes back to nil, the default, never a saved one. A container that has a list of its own at its first mute is
/// left alone. A tab's controller is the outermost navigation or split controller above the `TopBarRoomProbe` its root page
/// carries; nothing without one is touched (the strip readers, the tab bar, sheets).
///
/// With the app locked no tab is in front (`selected` nil), and every page is muted, whether or not it has a probe, with
/// the system's tab bar. One ledger for both: a tab chosen while it's locked comes back as any other.
@MainActor
enum TabPageAccessibility {
    /// A container view muted here (or left alone), and its hidden flag before.
    struct Muted {
        weak var view: UIView?
        var wasHidden: Bool
        /// It had an element list of its own at its first mute: never written.
        var leftAlone: Bool
    }

    private static func isContainer(_ vc: UIViewController) -> Bool {
        vc is UINavigationController || vc is UISplitViewController
    }

    /// Each mounted tab's outermost navigation or split controller under `host`, found through its root page's probe.
    /// A controller that two tabs lead to stands above the tabs, not in one of them, and is left out: muting it would mute
    /// the tab in front as well.
    static func tabContainers(under host: UIViewController) -> [AppModel.AppTab: UIViewController] {
        var found: [AppModel.AppTab: UIViewController] = [:]
        var tabsByContainer: [ObjectIdentifier: Set<AppModel.AppTab>] = [:]
        var queue: [(vc: UIViewController, top: UIViewController?)] = host.children.map { ($0, nil) }
        var visited: Set<ObjectIdentifier> = [ObjectIdentifier(host)]
        var steps = 0
        while !queue.isEmpty, steps < 512 {
            let (current, above) = queue.removeFirst()
            guard visited.insert(ObjectIdentifier(current)).inserted else { continue }
            steps += 1
            let top = above ?? (isContainer(current) ? current : nil)
            if let probe = current as? TopBarRoomProbe.Probe {
                if let top {
                    if found[probe.rootTab] == nil { found[probe.rootTab] = top }
                    tabsByContainer[ObjectIdentifier(top), default: []].insert(probe.rootTab)
                }
                continue
            }
            var next = current.children
            if let split = current as? UISplitViewController { next += split.viewControllers }
            for child in next { queue.append((child, top)) }
        }
        return found.filter { (tabsByContainer[ObjectIdentifier($0.value)]?.count ?? 0) == 1 }
    }

    /// Every page there is, for the app's lock: each outermost tab bar, navigation or split controller under `host`.
    static func outermost(under host: UIViewController) -> [UIViewController] {
        var found: [UIViewController] = []
        var queue = host.children
        while !queue.isEmpty {
            let current = queue.removeFirst()
            if isContainer(current) || current is UITabBarController { found.append(current) } else { queue += current.children }
        }
        return found
    }

    /// The container views of a tab's controller: its own view, and in a split each column's navigation controller's view.
    /// Everything else of the tab (pages, bars, search fields, the strip's items) sits inside these, so it leaves the tree
    /// with them without being written.
    static func targetViews(for container: UIViewController) -> [UIView] {
        guard isContainer(container) || container is UITabBarController, let root = container.viewIfLoaded, !(root is UIWindow) else { return [] }
        var seen: Set<ObjectIdentifier> = []
        var views: [UIView] = []
        func add(_ candidate: UIView?) {
            guard let v = candidate, !(v is UIWindow), v === root || v.isDescendant(of: root),
                  seen.insert(ObjectIdentifier(v)).inserted else { return }
            views.append(v)
        }
        add(root)
        if let split = container as? UISplitViewController {
            for column in split.children + split.viewControllers {
                if let nav = column as? UINavigationController { add(nav.viewIfLoaded) }
            }
        }
        return views
    }

    /// Mutes every hidden tab's container views under `host`, every page's with no tab in front, and gives back each muted
    /// view that is no longer one (its tab selected, or its controller gone or shared). Returns how many views stand muted
    /// (not counting any left alone).
    @discardableResult
    static func apply(selected: AppModel.AppTab?, under host: UIViewController, muted: inout [ObjectIdentifier: Muted]) -> Int {
        var want: [ObjectIdentifier: UIView] = [:]
        let hidden = selected == nil ? outermost(under: host) : tabContainers(under: host).filter { $0.key != selected }.map(\.value)
        for container in hidden {
            for view in targetViews(for: container) { want[ObjectIdentifier(view)] = view }
        }
        for (id, entry) in muted {
            guard let view = entry.view else { muted[id] = nil; continue }
            if want[id] == nil { if !entry.leftAlone { restore(view, entry) }; muted[id] = nil }
        }
        var count = 0
        for (id, view) in want {
            if muted[id] == nil {
                // A list of its own here is computed or owned by someone else: never overwritten.
                let own = view.accessibilityElements != nil
                muted[id] = Muted(view: view, wasHidden: view.accessibilityElementsHidden, leftAlone: own)
                #if DEBUG
                if own { print("TabPageAccessibility: left alone, a container with an element list of its own: \(type(of: view))") }
                #endif
            }
            guard muted[id]?.leftAlone == false else { continue }
            // Set again only when changed: the steady state writes nothing.
            if !view.accessibilityElementsHidden { view.accessibilityElementsHidden = true }
            if view.accessibilityElements?.isEmpty != true { view.accessibilityElements = [] }
            count += 1
        }
        return count
    }

    /// The hidden flag as it was; the list back to nil, the default (never a saved list: a saved one would freeze the tree).
    static func restore(_ view: UIView, _ entry: Muted) {
        view.accessibilityElementsHidden = entry.wasHidden
        view.accessibilityElements = nil
    }

    static func restoreAll(_ muted: inout [ObjectIdentifier: Muted]) {
        for entry in muted.values where !entry.leftAlone { if let view = entry.view { restore(view, entry) } }
        muted.removeAll()
    }

    final class Controller: UIViewController {
        /// What the Host last passed: the tabs' controllers are looked for again only when one of these changes, not on
        /// every evaluation of the tab view's body (a streaming reply re-evaluates it many times a second).
        struct Inputs: Equatable {
            var selected: AppModel.AppTab
            var locked: Bool
            var tabs: [AppModel.AppTab]
            var wide: Bool
        }
        var inputs: Inputs?
        /// Nil with the app locked: no tab is in front.
        var selected: AppModel.AppTab? = .chats
        private var shown: AppModel.AppTab?
        private var hasSynced = false
        /// Its Host is gone: an update that was still on its way mutes nothing.
        private var isDown = false
        private var muted: [ObjectIdentifier: Muted] = [:]

        override func loadView() {
            let v = UIView()
            v.isUserInteractionEnabled = false
            v.accessibilityElementsHidden = true
            view = v
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            sync()
        }

        /// From the window's root, never across a presented sheet; the parent when not in a window yet.
        func sync() {
            guard !isDown, let host = viewIfLoaded?.window?.rootViewController ?? parent else { return }
            let switched = hasSynced && shown != selected
            hasSynced = true
            shown = selected
            TabPageAccessibility.apply(selected: selected, under: host, muted: &muted)
            if switched, UIAccessibility.isVoiceOverRunning { UIAccessibility.post(notification: .layoutChanged, argument: nil) }
        }

        /// The Host goes (on the Duo as the app is opened): every view as it was, and VoiceOver looks again.
        func takeDown() {
            isDown = true
            guard !muted.isEmpty else { return }
            TabPageAccessibility.restoreAll(&muted)
            if UIAccessibility.isVoiceOverRunning { UIAccessibility.post(notification: .layoutChanged, argument: nil) }
        }
    }

    struct Host: UIViewControllerRepresentable {
        var selected: AppModel.AppTab
        /// The app is locked: no tab is in front. The one selected meanwhile is still looked at, as its page may be new.
        var locked: Bool
        /// Read only as a change: either changes when the tabs' controllers do (a tab added or removed, the Chats split
        /// and stack swapped on a resize), so the controllers are looked for again.
        var tabs: [AppModel.AppTab]
        var wide: Bool

        func makeUIViewController(context: Context) -> Controller {
            let c = Controller()
            c.selected = locked ? nil : selected
            return c
        }

        func updateUIViewController(_ c: Controller, context: Context) {
            let now = Controller.Inputs(selected: selected, locked: locked, tabs: tabs, wide: wide)
            guard c.inputs != now else { return }
            c.inputs = now
            c.selected = locked ? nil : selected
            c.sync()
            // The controllers SwiftUI puts up for this change are in place a turn later.
            DispatchQueue.main.async { [weak c] in c?.sync() }
        }

        static func dismantleUIViewController(_ c: Controller, coordinator: ()) {
            c.takeDown()
        }
    }
}
#endif

#if DEBUG && os(iOS)
/// DEBUG, for UI tests (`-vory-strip-finder`, #792): the system's bar controls standing in the side strip on the page in
/// front. There UIKit lays a page's bar items out in its navigation/split/tab controller's view or a separate strip
/// container in the window, outside the bar's zero-height frame, where XCUITest's navigationBars query finds none. A 1 pt
/// element ("debug.stripitems") whose value lists "label|id|x,y,w,h" top to bottom (window points, tenths), or
/// "none: <reason>". Off a side strip it reads "none: no strip (...)". Muted controllers (a hidden tab's), unselected
/// stock tabs, and the readout itself are left out.
@MainActor
enum StripItemsFinder {
    nonisolated static let isOn = ProcessInfo.processInfo.arguments.contains("-vory-strip-finder")

    struct Item: Equatable {
        var label: String
        var id: String
        var frame: CGRect
    }

    struct FoundControl {
        var item: Item
        var view: UIView?
        var ownerView: UIView?
    }

    struct ScanResult {
        var controls: [FoundControl]
        var emptyReason: String?
    }

    enum StripSide: Equatable {
        case leading(width: CGFloat)
        case trailing(width: CGFloat)

        var description: String {
            switch self {
            case .leading(let w): return "leading(\(Int(w.rounded())))"
            case .trailing(let w): return "trailing(\(Int(w.rounded())))"
            }
        }
    }

    /// Whether a frame (window space) stands in the window's side strip: its middle inside the safe area's inset on the
    /// strip's side.
    nonisolated static func inStrip(_ frame: CGRect, windowWidth: CGFloat, safeLeading: CGFloat, safeTrailing: CGFloat) -> Bool {
        guard frame.width > 0, frame.height > 0 else { return false }
        if safeTrailing >= safeLeading { return frame.midX > windowWidth - safeTrailing && frame.midX < windowWidth }
        return frame.midX > 0 && frame.midX < safeLeading
    }

    nonisolated static func inStrip(_ frame: CGRect, windowWidth: CGFloat, side: StripSide) -> Bool {
        switch side {
        case .trailing(let w):
            return inStrip(frame, windowWidth: windowWidth, safeLeading: 0, safeTrailing: w)
        case .leading(let w):
            return inStrip(frame, windowWidth: windowWidth, safeLeading: w, safeTrailing: 0)
        }
    }

    /// Resolves which side of `window` carries a vertical strip (if any):
    /// 1. `StatusStrip.side(of: safe)` from `overrideSafe` or `window.safeAreaInsets`.
    /// 2. On iOS 27.1+ when no `overrideSafe` is forced, falls back to `verticalBarEdge` on the window or root VC
    ///    so a stock `DuoTabView` vertical strip is still recognized even if safe-area insets differ from the custom bar's check.
    static func stripSide(in window: UIWindow, safeArea overrideSafe: EdgeInsets? = nil) -> (side: StripSide?, safe: EdgeInsets, edgeDesc: String) {
        let insets = window.safeAreaInsets
        let safe = overrideSafe ?? EdgeInsets(top: insets.top, leading: insets.left, bottom: insets.bottom, trailing: insets.right)
        var edgeDesc = "unspecified"
        if #available(iOS 27.1, *) {
            let winEdge = window.traitCollection.verticalBarEdge
            let vcEdge = window.rootViewController?.traitCollection.verticalBarEdge ?? .unspecified
            let effective = winEdge != .unspecified ? winEdge : vcEdge
            switch effective {
            case .leading: edgeDesc = "leading"
            case .trailing: edgeDesc = "trailing"
            default: edgeDesc = "unspecified"
            }
            if let status = StatusStrip.side(of: safe) {
                return (status == .leading ? .leading(width: safe.leading) : .trailing(width: safe.trailing), safe, edgeDesc)
            }
            if overrideSafe == nil {
                if effective == .trailing {
                    return (.trailing(width: max(safe.trailing, 84)), safe, edgeDesc)
                }
                if effective == .leading {
                    return (.leading(width: max(safe.leading, 84)), safe, edgeDesc)
                }
            }
            return (nil, safe, edgeDesc)
        } else {
            if let status = StatusStrip.side(of: safe) {
                return (status == .leading ? .leading(width: safe.leading) : .trailing(width: safe.trailing), safe, edgeDesc)
            }
            return (nil, safe, edgeDesc)
        }
    }

    static func scanStrip(in window: UIWindow, safeArea overrideSafe: EdgeInsets? = nil) -> ScanResult {
        let (side, safe, edgeDesc) = stripSide(in: window, safeArea: overrideSafe)
        guard let side else {
            let s = String(format: "t%.0f l%.0f b%.0f r%.0f", safe.top, safe.leading, safe.bottom, safe.trailing)
            return ScanResult(controls: [], emptyReason: "none: no strip (safe \(s) edge \(edgeDesc))")
        }
        guard var front = window.rootViewController else {
            return ScanResult(controls: [], emptyReason: "none: no rootViewController")
        }
        while let presented = front.presentedViewController, !presented.isBeingDismissed { front = presented }

        let active = activeStripRoots(under: front, in: window)
        guard !active.roots.isEmpty else {
            return ScanResult(controls: [], emptyReason: "none: no roots (front \(className(front)) vcs \(active.vcSummary))")
        }

        let walker = StripWalker(window: window, side: side, excluded: active.excluded)
        for root in active.roots {
            walker.walkView(root, level: 0, ownerButton: nil)
        }

        var found = walker.found
        found.sort {
            abs($0.item.frame.minY - $1.item.frame.minY) > 0.5
                ? $0.item.frame.minY < $1.item.frame.minY
                : $0.item.frame.minX < $1.item.frame.minX
        }

        if found.isEmpty {
            let sourceCounts = walker.stripClassCounts.isEmpty ? walker.allClassCounts : walker.stripClassCounts
            let tag = walker.stripClassCounts.isEmpty ? "top classes" : "strip classes"
            let topClasses = sourceCounts
                .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .prefix(5)
                .map { "\($0.key):\($0.value)" }
                .joined(separator: ",")
            let reason = "none: 0 controls in \(walker.viewsWalked) views (\(walker.axWalked) ax) across \(active.roots.count) roots (strip \(side.description) \(tag) \(topClasses.isEmpty ? "-" : topClasses))"
            return ScanResult(controls: [], emptyReason: reason)
        }
        return ScanResult(controls: found, emptyReason: nil)
    }

    static func findStripControls(in window: UIWindow, safeArea overrideSafe: EdgeInsets? = nil) -> [Item] {
        scanStrip(in: window, safeArea: overrideSafe).controls.map(\.item)
    }

    static func readout(in window: UIWindow, safeArea overrideSafe: EdgeInsets? = nil) -> String {
        let scan = scanStrip(in: window, safeArea: overrideSafe)
        guard !scan.controls.isEmpty else { return scan.emptyReason ?? "none: 0 controls" }
        return scan.controls.map { found in
            let item = found.item
            let f = item.frame
            let numbers = [f.minX, f.minY, f.width, f.height].map { String(format: "%.1f", Double($0)) }.joined(separator: ",")
            return "\(item.label.isEmpty ? "-" : item.label)|\(item.id.isEmpty ? "-" : item.id)|\(numbers)"
        }.joined(separator: "\n")
    }

    private struct ActiveRoots {
        var roots: [UIView]
        var excluded: Set<ObjectIdentifier>
        var vcSummary: String
    }

    private static func className(_ obj: AnyObject) -> String {
        String(describing: type(of: obj))
    }

    private static func isMuted(_ v: UIView) -> Bool {
        v.isHidden || v.alpha <= 0.01 || v.layer.opacity <= 0.01 || v.accessibilityElementsHidden
    }

    private static func shown(_ view: UIView?, in window: UIWindow) -> Bool {
        guard let start = view, start.window === window else { return false }
        var cursor: UIView? = start
        while let v = cursor, v !== window {
            if isMuted(v) { return false }
            cursor = v.superview
        }
        return true
    }

    /// Collects the visible views that host UIKit strip items under `front` and in `window`:
    /// - Stock `UITabBarController` (both iOS 18+ `tabs`/`selectedTab` and legacy `viewControllers`/`selectedViewController`):
    ///   includes `tbc.view` (for UIKit's vertical/floating tab and bar chrome) and `tbc.tabBar` (when not hidden),
    ///   excludes every unselected tab's view, and traverses the selected tab's controller(s).
    /// - `UINavigationController` and `UISplitViewController`: includes their views, `navigationBar`, and active `toolbar`.
    /// - Any separate visible container in `window.subviews` outside `front.view` (e.g. a window-level strip container).
    private static func activeStripRoots(under front: UIViewController, in window: UIWindow) -> ActiveRoots {
        var rawRoots: [UIView] = []
        var rootIDs: Set<ObjectIdentifier> = []
        var excluded: Set<ObjectIdentifier> = []
        var visitedVCs: Set<ObjectIdentifier> = []
        var vcNames: [String] = []

        func addRoot(_ view: UIView?) {
            guard let v = view, shown(v, in: window) else { return }
            let id = ObjectIdentifier(v)
            guard !excluded.contains(id), rootIDs.insert(id).inserted else { return }
            rawRoots.append(v)
        }

        var queue: [(vc: UIViewController, depth: Int)] = [(front, 0)]
        while !queue.isEmpty {
            let (current, depth) = queue.removeFirst()
            guard visitedVCs.insert(ObjectIdentifier(current)).inserted else { continue }
            if vcNames.count < 8 { vcNames.append(className(current)) }

            if let tbc = current as? UITabBarController {
                var selectedVCs: [UIViewController] = []
                if let svc = tbc.selectedViewController { selectedVCs.append(svc) }
                if #available(iOS 18.0, *) {
                    if let stvc = tbc.selectedTab?.viewController { selectedVCs.append(stvc) }
                    if let mnav = tbc.selectedTab?.managingTabGroup?.managingNavigationController { selectedVCs.append(mnav) }
                }
                let selectedVCIDs = Set(selectedVCs.map(ObjectIdentifier.init))
                let selectedViews = selectedVCs.compactMap(\.viewIfLoaded)

                let allTabCandidates = (tbc.viewControllers ?? []) + tbc.children
                for child in allTabCandidates {
                    let cid = ObjectIdentifier(child)
                    if selectedVCIDs.contains(cid) { continue }
                    if let cv = child.viewIfLoaded,
                       selectedViews.contains(where: { $0 === cv || $0.isDescendant(of: cv) }) {
                        continue
                    }
                    var isOtherTab = (tbc.viewControllers ?? []).contains(where: { $0 === child })
                    if #available(iOS 18.0, *), !isOtherTab,
                       let activeTab = tbc.selectedTab, let childTab = child.tab, childTab !== activeTab {
                        isOtherTab = true
                    }
                    if isOtherTab, let cv = child.viewIfLoaded {
                        excluded.insert(ObjectIdentifier(cv))
                    }
                }

                var tabBarHidden = false
                if #available(iOS 18.0, *) {
                    tabBarHidden = tbc.isTabBarHidden
                }
                if tabBarHidden {
                    excluded.insert(ObjectIdentifier(tbc.tabBar))
                } else {
                    addRoot(tbc.tabBar)
                }
                addRoot(tbc.viewIfLoaded)
                if let hostView = tbc.viewIfLoaded?.superview, hostView !== window {
                    for sibling in hostView.subviews where sibling !== tbc.viewIfLoaded {
                        if sibling is StripItemsReadoutView
                            || sibling is StripLayoutReadoutView
                            || sibling is DuoStripImageProbe.ReadoutView
                            || sibling is PopProbe.ReadoutView
                            || sibling is DuoMotionProbe.MotionReadoutView
                            || sibling is DuoMotionProbe.KeyboardReadoutView
                            || sibling is DuoMotionProbe.TabReadoutView { continue }
                        addRoot(sibling)
                    }
                }

                if depth < 24 {
                    if !selectedVCs.isEmpty {
                        for svc in selectedVCs { queue.append((svc, depth + 1)) }
                    } else {
                        for child in tbc.children {
                            if let cv = child.viewIfLoaded, excluded.contains(ObjectIdentifier(cv)) { continue }
                            queue.append((child, depth + 1))
                        }
                    }
                }
                continue
            }

            if let nav = current as? UINavigationController {
                addRoot(nav.viewIfLoaded)
                addRoot(nav.navigationBar)
                if !nav.isToolbarHidden { addRoot(nav.toolbar) }
                if depth < 24 {
                    if let top = nav.topViewController { queue.append((top, depth + 1)) }
                    if let vis = nav.visibleViewController { queue.append((vis, depth + 1)) }
                }
                continue
            }

            if let split = current as? UISplitViewController {
                addRoot(split.viewIfLoaded)
                if depth < 24 {
                    for col in split.viewControllers + split.children {
                        queue.append((col, depth + 1))
                    }
                }
                continue
            }

            if depth < 24 {
                for child in current.children {
                    queue.append((child, depth + 1))
                }
            }
        }

        // Separate vertical-bar / overlay containers directly in the window (outside front.view).
        let frontView = front.viewIfLoaded
        for sub in window.subviews where sub !== frontView {
            if sub is StripItemsReadoutView
                || sub is StripLayoutReadoutView
                || sub is DuoStripImageProbe.ReadoutView
                || sub is PopProbe.ReadoutView
                || sub is DuoMotionProbe.MotionReadoutView
                || sub is DuoMotionProbe.KeyboardReadoutView
                || sub is DuoMotionProbe.TabReadoutView { continue }
            addRoot(sub)
        }

        // Fallback if no navigation/split/tab controller was found under front: walk front.view directly.
        if rawRoots.isEmpty {
            addRoot(frontView)
        }

        // Drop roots that are already excluded or strictly inside another kept root without an excluded barrier.
        let kept = rawRoots.filter { candidate in
            let cid = ObjectIdentifier(candidate)
            guard !excluded.contains(cid) else { return false }
            for other in rawRoots where other !== candidate {
                guard !excluded.contains(ObjectIdentifier(other)), candidate.isDescendant(of: other) else { continue }
                var blocked = false
                var cursor = candidate.superview
                while let v = cursor, v !== other {
                    if excluded.contains(ObjectIdentifier(v)) { blocked = true; break }
                    cursor = v.superview
                }
                if !blocked { return false }
            }
            return true
        }

        return ActiveRoots(roots: kept, excluded: excluded, vcSummary: vcNames.joined(separator: ","))
    }

    private static func near(_ a: CGRect, _ b: CGRect, tol: CGFloat = 2) -> Bool {
        abs(a.minX - b.minX) <= tol && abs(a.minY - b.minY) <= tol && abs(a.width - b.width) <= tol && abs(a.height - b.height) <= tol
    }

    private static func sameSlot(_ a: CGRect, _ b: CGRect) -> Bool {
        if near(a, b, tol: 4) { return true }
        let aCenter = CGPoint(x: a.midX, y: a.midY)
        let bCenter = CGPoint(x: b.midX, y: b.midY)
        return a.contains(bCenter) && b.contains(aCenter)
            && abs(aCenter.x - bCenter.x) <= 12
            && abs(aCenter.y - bCenter.y) <= 12
    }

    private static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "|", with: " ").replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Known UIKit bar/tab button view classes (non-container) that may not subclass `UIControl`
    /// on iOS 26/27 Liquid Glass vertical bars.
    private static func isKnownBarButtonClass(_ view: UIView) -> Bool {
        let name = className(view)
        if name.contains("Container") || name.contains("Stack") || name.contains("Group") || name.contains("Background") || name.contains("Backdrop") {
            return false
        }
        return name.contains("ButtonBarButton")
            || name.contains("TabBarButton")
            || name.contains("TabButton")
            || name.contains("BarButtonItemView")
            || name.contains("BarButton")
            || name.contains("PlatterButton")
            || name.contains("NavigationButton")
    }

    private static func isButtonSized(_ frame: CGRect, in window: UIWindow) -> Bool {
        frame.width >= 10 && frame.height >= 10
            && frame.width <= min(140, window.bounds.width * 0.5)
            && frame.height <= min(140, window.bounds.height * 0.4)
    }

    private static func isVisibleThroughClips(_ view: UIView, frame: CGRect, in window: UIWindow) -> Bool {
        guard frame.intersects(window.bounds),
              frame.midY > window.bounds.minY, frame.midY < window.bounds.maxY else { return false }
        var cursor = view.superview
        while let v = cursor, v !== window {
            if v.clipsToBounds {
                let clip = v.convert(v.bounds, to: window)
                if !frame.intersects(clip) { return false }
            }
            cursor = v.superview
        }
        return true
    }

    private static func isAccessibleButton(_ obj: NSObject) -> Bool {
        obj.isAccessibilityElement && obj.accessibilityTraits.contains(.button)
    }

    private static func identifier(of obj: NSObject) -> String {
        if let view = obj as? UIView {
            return clean(view.accessibilityIdentifier ?? "")
        }
        if let element = obj as? UIAccessibilityElement {
            return clean(element.accessibilityIdentifier ?? "")
        }
        if let item = obj as? UIBarItem {
            return clean(item.accessibilityIdentifier ?? "")
        }
        if let identifiable = obj as? UIAccessibilityIdentification,
           let id = identifiable.accessibilityIdentifier {
            return clean(id)
        }
        return ""
    }

    private static func firstAccessibilityLabel(in obj: NSObject, depth: Int = 0) -> String? {
        if let spoken = obj.accessibilityLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !spoken.isEmpty {
            return spoken
        }
        guard depth < 8 else { return nil }
        if let elements = obj.accessibilityElements, !elements.isEmpty {
            for case let child as NSObject in elements where child !== obj {
                if let found = firstAccessibilityLabel(in: child, depth: depth + 1) { return found }
            }
        } else if !obj.isAccessibilityElement {
            let n = obj.accessibilityElementCount()
            if n != NSNotFound, n > 0 {
                for i in 0..<min(n, 32) {
                    if let child = obj.accessibilityElement(at: i) as? NSObject, child !== obj,
                       let found = firstAccessibilityLabel(in: child, depth: depth + 1) {
                        return found
                    }
                }
            }
        }
        if let view = obj as? UIView {
            for sub in view.subviews where !isMuted(sub) {
                if let found = firstAccessibilityLabel(in: sub, depth: depth + 1) { return found }
            }
        }
        return nil
    }

    private static func firstIdentifier(in obj: NSObject, depth: Int = 0) -> String? {
        let own = identifier(of: obj)
        if !own.isEmpty {
            if depth > 0, let iv = obj as? UIImageView, !iv.isAccessibilityElement,
               let imgID = iv.image?.accessibilityIdentifier, own == clean(imgID) {
                // Skip UIImageView's implicit UIImage symbol/asset name fallback when searching a control's children.
            } else {
                return own
            }
        }
        guard depth < 8 else { return nil }
        if let elements = obj.accessibilityElements, !elements.isEmpty {
            for case let child as NSObject in elements where child !== obj {
                if let found = firstIdentifier(in: child, depth: depth + 1) { return found }
            }
        } else if !obj.isAccessibilityElement {
            let n = obj.accessibilityElementCount()
            if n != NSNotFound, n > 0 {
                for i in 0..<min(n, 32) {
                    if let child = obj.accessibilityElement(at: i) as? NSObject, child !== obj,
                       let found = firstIdentifier(in: child, depth: depth + 1) {
                        return found
                    }
                }
            }
        }
        if let view = obj as? UIView {
            for sub in view.subviews where !isMuted(sub) {
                if let found = firstIdentifier(in: sub, depth: depth + 1) { return found }
            }
        }
        return nil
    }

    private static func firstLabelText(in view: UIView, depth: Int = 0) -> String? {
        if let label = view as? UILabel, let text = label.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text
        }
        guard depth < 8 else { return nil }
        for sub in view.subviews where !isMuted(sub) {
            if let found = firstLabelText(in: sub, depth: depth + 1) { return found }
        }
        return nil
    }

    private static func appendOrMerge(_ candidate: FoundControl, into list: inout [FoundControl]) {
        if let idx = list.firstIndex(where: { existing in
            let a = existing.item
            let b = candidate.item
            if !a.label.isEmpty, !b.label.isEmpty, a.label != b.label {
                return near(a.frame, b.frame, tol: 2)
            }
            if !a.id.isEmpty, !b.id.isEmpty, a.id != b.id {
                return near(a.frame, b.frame, tol: 2)
            }
            return sameSlot(a.frame, b.frame)
        }) {
            var existing = list[idx]
            if existing.item.label.isEmpty, !candidate.item.label.isEmpty {
                existing.item.label = candidate.item.label
            }
            if existing.item.id.isEmpty, !candidate.item.id.isEmpty {
                existing.item.id = candidate.item.id
            }
            if existing.view == nil, let v = candidate.view {
                existing.view = v
            }
            if existing.ownerView == nil, let ov = candidate.ownerView {
                existing.ownerView = ov
            }
            list[idx] = existing
        } else {
            list.append(candidate)
        }
    }

    @MainActor
    private final class StripWalker {
        let window: UIWindow
        let side: StripSide
        let excluded: Set<ObjectIdentifier>
        var visitedObjects: Set<ObjectIdentifier> = []
        var found: [FoundControl] = []
        var viewsWalked = 0
        var axWalked = 0
        var allClassCounts: [String: Int] = [:]
        var stripClassCounts: [String: Int] = [:]

        init(window: UIWindow, side: StripSide, excluded: Set<ObjectIdentifier>) {
            self.window = window
            self.side = side
            self.excluded = excluded
        }

        private func makeControl(for view: UIView, frame: CGRect, ownerView: UIView?) -> FoundControl {
            let ownSpoken = StripItemsFinder.clean(view.accessibilityLabel ?? "")
            let label: String
            if !ownSpoken.isEmpty {
                label = ownSpoken
            } else if let text = StripItemsFinder.firstLabelText(in: view) {
                label = StripItemsFinder.clean(text)
            } else {
                label = StripItemsFinder.clean(StripItemsFinder.firstAccessibilityLabel(in: view) ?? "")
            }
            let ownID = StripItemsFinder.clean(view.accessibilityIdentifier ?? "")
            let id = ownID.isEmpty ? (StripItemsFinder.firstIdentifier(in: view) ?? "") : ownID
            return FoundControl(item: Item(label: label, id: id, frame: frame), view: view, ownerView: ownerView)
        }

        @discardableResult
        func walkAX(_ obj: NSObject, ownerView: UIView, level: Int) -> Int {
            guard level < 120, found.count < 200 else { return 0 }
            if let v = obj as? UIView {
                return walkView(v, level: level, ownerButton: nil)
            }
            guard visitedObjects.insert(ObjectIdentifier(obj)).inserted else { return 0 }
            guard !obj.accessibilityElementsHidden else { return 0 }
            axWalked += 1

            if StripItemsFinder.isAccessibleButton(obj) {
                let f = window.convert(obj.accessibilityFrame, from: nil)
                if StripItemsFinder.isButtonSized(f, in: window),
                   StripItemsFinder.inStrip(f, windowWidth: window.bounds.width, side: side),
                   StripItemsFinder.isVisibleThroughClips(ownerView, frame: f, in: window) {
                    let label = StripItemsFinder.clean(obj.accessibilityLabel ?? "")
                    let id = StripItemsFinder.identifier(of: obj)
                    StripItemsFinder.appendOrMerge(
                        FoundControl(item: Item(label: label, id: id, frame: f), view: nil, ownerView: ownerView),
                        into: &found
                    )
                    return 1
                }
                return 0
            }

            var added = 0
            if let elements = obj.accessibilityElements, !elements.isEmpty {
                for case let child as NSObject in elements {
                    added += walkAX(child, ownerView: ownerView, level: level + 1)
                }
                return added
            }
            let n = obj.accessibilityElementCount()
            if n != NSNotFound, n > 0 {
                for i in 0..<min(n, 200) {
                    if let child = obj.accessibilityElement(at: i) as? NSObject {
                        added += walkAX(child, ownerView: ownerView, level: level + 1)
                    }
                }
            }
            return added
        }

        @discardableResult
        func walkView(_ view: UIView, level: Int, ownerButton: UIView?) -> Int {
            guard level < 120, found.count < 200 else { return 0 }
            let oid = ObjectIdentifier(view)
            guard !excluded.contains(oid),
                  !StripItemsFinder.isMuted(view),
                  !(view is StripItemsReadoutView),
                  !(view is StripLayoutReadoutView),
                  !(view is DuoStripImageProbe.ReadoutView),
                  !(view is PopProbe.ReadoutView),
                  !(view is DuoMotionProbe.MotionReadoutView),
                  !(view is DuoMotionProbe.KeyboardReadoutView),
                  !(view is DuoMotionProbe.TabReadoutView),
                  visitedObjects.insert(oid).inserted else { return 0 }

            viewsWalked += 1
            let cname = StripItemsFinder.className(view)
            allClassCounts[cname, default: 0] += 1

            let f = view.convert(view.bounds, to: window)
            let inBand = StripItemsFinder.inStrip(f, windowWidth: window.bounds.width, side: side)
            if inBand && f.intersects(window.bounds) {
                stripClassCounts[cname, default: 0] += 1
            }

            let buttonLikeView = (view is UIControl) || StripItemsFinder.isKnownBarButtonClass(view)
            let buttonSized = StripItemsFinder.isButtonSized(f, in: window)
            let visibleInStrip = inBand && buttonSized && StripItemsFinder.isVisibleThroughClips(view, frame: f, in: window)

            // Leaf button (accessibility element with button trait, or button view acting as an accessibility element):
            // record once and do not descend into its own internal subviews.
            if visibleInStrip && (StripItemsFinder.isAccessibleButton(view) || (buttonLikeView && view.isAccessibilityElement)) {
                StripItemsFinder.appendOrMerge(makeControl(for: view, frame: f, ownerView: ownerButton ?? view), into: &found)
                return 1
            }

            // Non-leaf view: descend into subviews first, then any accessibilityElements it exposes.
            let nextOwner = (buttonLikeView && buttonSized) ? view : ownerButton
            var childAdded = 0
            for sub in view.subviews {
                childAdded += walkView(sub, level: level + 1, ownerButton: nextOwner)
            }

            if let elements = view.accessibilityElements, !elements.isEmpty {
                for case let child as NSObject in elements {
                    childAdded += walkAX(child, ownerView: nextOwner ?? view, level: level + 1)
                }
            } else {
                let n = view.accessibilityElementCount()
                if n != NSNotFound, n > 0 {
                    for i in 0..<min(n, 200) {
                        if let child = view.accessibilityElement(at: i) as? NSObject {
                            childAdded += walkAX(child, ownerView: nextOwner ?? view, level: level + 1)
                        }
                    }
                }
            }

            if visibleInStrip && childAdded > 0 {
                let outerID = StripItemsFinder.clean(view.accessibilityIdentifier ?? "")
                let outerSpoken = StripItemsFinder.clean(view.accessibilityLabel ?? "")
                let outerLabel = outerSpoken.isEmpty
                    ? StripItemsFinder.clean(StripItemsFinder.firstLabelText(in: view) ?? "")
                    : outerSpoken
                for i in found.indices where StripItemsFinder.sameSlot(found[i].item.frame, f) {
                    if found[i].item.id.isEmpty, !outerID.isEmpty { found[i].item.id = outerID }
                    if found[i].item.label.isEmpty, !outerLabel.isEmpty { found[i].item.label = outerLabel }
                    if buttonLikeView && found[i].ownerView == nil { found[i].ownerView = view }
                }
            }

            if childAdded == 0 && buttonLikeView && visibleInStrip {
                StripItemsFinder.appendOrMerge(makeControl(for: view, frame: f, ownerView: ownerButton ?? view), into: &found)
                return 1
            }

            return childAdded
        }
    }

    /// The shown strip controls under `root` whose window frames stand in the strip.
    static func controls(in root: UIView, window: UIWindow, safe: EdgeInsets) -> [Item] {
        guard let status = StatusStrip.side(of: safe) else { return [] }
        let side: StripSide = status == .leading ? .leading(width: safe.leading) : .trailing(width: safe.trailing)
        let walker = StripWalker(window: window, side: side, excluded: [])
        walker.walkView(root, level: 0, ownerButton: nil)
        return walker.found.map(\.item)
    }

    final class StripItemsReadoutView: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            accessibilityRespondsToUserInteraction = false
        }
        required init?(coder: NSCoder) { nil }
        override var isAccessibilityElement: Bool { get { true } set {} }
        override var accessibilityIdentifier: String? { get { "debug.stripitems" } set {} }
        override var accessibilityLabel: String? { get { "Debug strip items" } set {} }
        /// Read when asked: the walk runs only when a test reads the value.
        override var accessibilityValue: String? {
            get { window.map { StripItemsFinder.readout(in: $0) } ?? "none: no window" }
            set {}
        }
    }

    struct Readout: UIViewRepresentable {
        func makeUIView(context: Context) -> StripItemsReadoutView { StripItemsReadoutView() }
        func updateUIView(_ uiView: StripItemsReadoutView, context: Context) {}
    }

    /// The visible primary column view's frame in window points for the frontmost active
    /// `UISplitViewController`, or `nil` when no split is showing its primary column.
    static func primaryColumnFrame(in window: UIWindow) -> CGRect? {
        guard var front = window.rootViewController else { return nil }
        while let presented = front.presentedViewController, !presented.isBeingDismissed { front = presented }

        var visited: Set<ObjectIdentifier> = []
        var queue: [(vc: UIViewController, depth: Int)] = [(front, 0)]
        while !queue.isEmpty {
            let (current, depth) = queue.removeFirst()
            guard visited.insert(ObjectIdentifier(current)).inserted else { continue }

            if let tbc = current as? UITabBarController {
                guard depth < 24 else { continue }
                var selectedVCs: [UIViewController] = []
                if let svc = tbc.selectedViewController { selectedVCs.append(svc) }
                if #available(iOS 18.0, *) {
                    if let stvc = tbc.selectedTab?.viewController { selectedVCs.append(stvc) }
                    if let mnav = tbc.selectedTab?.managingTabGroup?.managingNavigationController { selectedVCs.append(mnav) }
                }
                if !selectedVCs.isEmpty {
                    for svc in selectedVCs { queue.append((svc, depth + 1)) }
                } else {
                    for child in tbc.children { queue.append((child, depth + 1)) }
                }
                continue
            }

            if let split = current as? UISplitViewController {
                let primary: UIViewController? = split.style == .unspecified
                    ? split.viewControllers.first
                    : split.viewController(for: .primary)
                if shown(split.viewIfLoaded, in: window),
                   !split.isCollapsed,
                   split.displayMode != .secondaryOnly,
                   let primaryView = primary?.viewIfLoaded,
                   shown(primaryView, in: window) {
                    let frame = primaryView.convert(primaryView.bounds, to: window)
                    let visible = frame.intersection(window.bounds)
                    if !visible.isNull, visible.width > 1, visible.height > 1 {
                        return frame
                    }
                }
                continue
            }

            if depth < 24 {
                if let nav = current as? UINavigationController {
                    if let top = nav.topViewController { queue.append((top, depth + 1)) }
                    if let vis = nav.visibleViewController { queue.append((vis, depth + 1)) }
                }
                for child in current.children {
                    queue.append((child, depth + 1))
                }
            }
        }
        return nil
    }

    /// Readout for the sibling `debug.striplayout` element: prints `device|duo` or `device|phone`,
    /// followed by `column list|x,y,w,h` (two fields, window points) whenever a split's primary column is shown.
    static func layoutReadout(in window: UIWindow, isDuo: Bool) -> String {
        var lines = ["device|\(isDuo ? "duo" : "phone")"]
        if let frame = primaryColumnFrame(in: window) {
            let numbers = [frame.minX, frame.minY, frame.width, frame.height]
                .map { String(format: "%.1f", Double($0)) }
                .joined(separator: ",")
            lines.append("column list|\(numbers)")
        }
        return lines.joined(separator: "\n")
    }

    /// Sibling read-only element carrying the device and split-column lines so `debug.stripitems` stays unchanged.
    final class StripLayoutReadoutView: UIView {
        var isDuo = false
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            accessibilityRespondsToUserInteraction = false
        }
        required init?(coder: NSCoder) { nil }
        override var isAccessibilityElement: Bool { get { true } set {} }
        override var accessibilityIdentifier: String? { get { "debug.striplayout" } set {} }
        override var accessibilityLabel: String? { get { "Debug strip layout" } set {} }
        override var accessibilityValue: String? {
            get {
                let deviceLine = "device|\(isDuo ? "duo" : "phone")"
                guard let window else { return deviceLine }
                return StripItemsFinder.layoutReadout(in: window, isDuo: isDuo)
            }
            set {}
        }
    }

    struct LayoutReadout: UIViewRepresentable {
        var isDuo: Bool
        func makeUIView(context: Context) -> StripLayoutReadoutView {
            let view = StripLayoutReadoutView()
            view.isDuo = isDuo
            return view
        }
        func updateUIView(_ uiView: StripLayoutReadoutView, context: Context) {
            uiView.isDuo = isDuo
        }
    }
}

/// DEBUG-only readout (`-vory-pop-probe`) reporting the interactive-pop state of the `UINavigationController`
/// holding the open chat through an invisible 1 pt element (`debug.popprobe`) whose `accessibilityLabel` computes
/// the snapshot on demand. Excluded from Release builds (`relgrep` verifies zero hits).
@MainActor enum PopProbe {
    nonisolated static let isOn = ProcessInfo.processInfo.arguments.contains("-vory-pop-probe")
    private static weak var lastEnablerNav: UINavigationController?

    static func recordEnablerNav(_ nav: UINavigationController?, force: Bool = false) {
        guard isOn || force else { return }
        lastEnablerNav = nav
    }

    static func readout(in window: UIWindow) -> String {
        guard let nav = findChatNav(in: window) else {
            let enablerID = lastEnablerNav.map { String(describing: ObjectIdentifier($0)) } ?? "nil"
            return "nav=none enablerID=\(enablerID)"
        }
        let vcCount = nav.viewControllers.count
        let top = nav.topViewController
        let hidesBack = top.map { $0.navigationItem.hidesBackButton ? "true" : "false" } ?? "nil"
        let barHidden = nav.isNavigationBarHidden ? "true" : "false"
        let edge = nav.interactivePopGestureRecognizer
        let edgeEnabled = edge.map { $0.isEnabled ? "true" : "false" } ?? "nil"
        let edgeDelegateType: String
        let isFullScreenPop: Bool
        if let del = edge?.delegate {
            edgeDelegateType = String(describing: type(of: del))
            isFullScreenPop = del is FullScreenPop
        } else {
            edgeDelegateType = "nil"
            isFullScreenPop = false
        }
        let contentExists: Bool
        let contentEnabled: String
        if #available(iOS 26.0, *), let content = nav.interactiveContentPopGestureRecognizer {
            contentExists = true
            contentEnabled = content.isEnabled ? "true" : "false"
        } else {
            contentExists = false
            contentEnabled = "nil"
        }
        let hasFullScreenPan = nav.view.gestureRecognizers?.contains { $0.name == "vory.fullScreenPop" } == true
        let navOID = ObjectIdentifier(nav)
        let enablerOID = lastEnablerNav.map(ObjectIdentifier.init)
        let sameNav = enablerOID == navOID
        return "vcCount=\(vcCount) hidesBack=\(hidesBack) barHidden=\(barHidden) edgeEnabled=\(edgeEnabled) edgeDelegate=\(edgeDelegateType) isFullScreenPop=\(isFullScreenPop) contentPop=exists:\(contentExists),enabled:\(contentEnabled) hasFullScreenPan=\(hasFullScreenPan) sameNav=\(sameNav) navID=\(navOID) enablerID=\(enablerOID.map(String.init(describing:)) ?? "nil")"
    }

    private static func findChatNav(in window: UIWindow) -> UINavigationController? {
        guard let root = window.rootViewController else { return MorphState.shared.chatsNav }
        var candidates: [UINavigationController] = []
        func collect(_ vc: UIViewController, depth: Int) {
            guard depth < 32 else { return }
            if let nav = vc as? UINavigationController {
                if nav.viewIfLoaded?.window === window,
                   nav.view.isHidden == false,
                   nav.view.alpha > 0.01 {
                    candidates.append(nav)
                }
            }
            if let tbc = vc as? UITabBarController, let selected = tbc.selectedViewController {
                collect(selected, depth: depth + 1)
                return
            }
            for child in vc.children {
                collect(child, depth: depth + 1)
            }
        }
        collect(root, depth: 0)
        if let pushed = candidates.last(where: { $0.viewControllers.count > 1 }) {
            return pushed
        }
        if let chatsNav = MorphState.shared.chatsNav, candidates.contains(where: { $0 === chatsNav }) {
            return chatsNav
        }
        return candidates.last ?? MorphState.shared.chatsNav
    }

    final class ReadoutView: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            accessibilityRespondsToUserInteraction = false
        }
        required init?(coder: NSCoder) { nil }
        override var isAccessibilityElement: Bool { get { true } set {} }
        override var accessibilityIdentifier: String? { get { "debug.popprobe" } set {} }
        override var accessibilityLabel: String? {
            get { window.map { PopProbe.readout(in: $0) } ?? "nav=no-window" }
            set {}
        }
    }

    struct Readout: UIViewRepresentable {
        func makeUIView(context: Context) -> ReadoutView { ReadoutView() }
        func updateUIView(_ uiView: ReadoutView, context: Context) {}
    }
}
#endif

/// Publishes the window's reserved regions (the fold, the camera) into the environment.
private struct ReservedRegionsEnvironment: ViewModifier {
    func body(content: Content) -> some View {
        ReservedRegionsReader { content }
    }
}
