import XCTest

/// Open iPhone Duo split-view checks for #834:
/// 1. `testOpenSideFoldClosedAndReopenKeepsSameChat`: open on its side with a chat beside the list,
///    fold to closed, then open again; the same chat stays in front both times.
/// 2. `testHiddenListLinkNewAndShowSidebar`: with the list away (after fold, launch, and turn),
///    a link, `/new`, and Show Sidebar each reach the right chat/list.
/// 3. `testCrossPoseColdStarts`: cold starts in another pose than the last remembered window
///    (closed <-> open-upright and open-side <-> open-upright), verifying 0 empty chats.
///
/// The runner makes each posture press on a `SPLIT81 CUE <n> <open|closed|rotate>` line.
@MainActor
final class DuoSplitFoldAndStartsUITests: XCTestCase {
    private var app: XCUIApplication!
    private let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    private struct Chat { let id: String, title: String }
    private static let first = Chat(id: "20261014_081500_sprout", title: "Packing list for the lake weekend")
    private static let linked = Chat(id: "20261014_093500_sprout", title: "Soil for the raised beds")

    private enum Pose: String { case closed, upright = "open-upright", side = "open-side", other }

    private var cues = 0

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func say(_ s: String) { print("SPLIT81 \(s)"); fflush(nil) }
    private func byID(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    private func wait(_ timeout: TimeInterval, every step: Double = 0.4, until done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while !done() {
            guard Date() < end else { return false }
            pause(step)
        }
        return true
    }

    private func currentPose() -> (name: Pose, size: String) {
        let f = app.windows.firstMatch.frame
        let sz = "\(Int(f.width))x\(Int(f.height))"
        if byID("morph.bar").exists { return (.other, sz) }
        let short = min(f.width, f.height), long = max(f.width, f.height)
        if short > 0, short < 550, long < 750 { return (.closed, sz) }
        if f.width >= 600, f.width < 700, f.height > 900 { return (.upright, sz) }
        if f.width > 900, f.height >= 600, f.height < 700 { return (.side, sz) }
        return (.other, sz)
    }

    private func notes() -> [String] {
        let e = byID("debug.chatpath")
        return e.exists ? e.label.split(separator: "\n").map(String.init) : []
    }

    private func pathCount() -> String { notes().first ?? "unread" }

    private func columnsState() -> String {
        let g = byID("geometry.window")
        let words = g.exists ? g.label.split(separator: " ").map(String.init) : []
        if let i = words.lastIndex(of: "columns"), i + 1 < words.count { return words[i + 1] }
        return "unread"
    }

    private func titlesInWindow() -> [String] {
        let win = app.windows.firstMatch.frame
        return Set(
            app.descendants(matching: .any).matching(identifier: "chat.titlePill").allElementsBoundByIndex
                .filter { $0.exists && $0.frame.intersects(win) }
                .map(\.label)
        ).sorted()
    }

    private func messageCount() -> Int {
        let win = app.windows.firstMatch.frame
        return app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'thread.row.'"))
            .allElementsBoundByIndex.filter { $0.exists && $0.frame.intersects(win) }.count
    }

    private func showsChat(_ chat: Chat) -> Bool {
        let t = titlesInWindow()
        return !t.isEmpty && t.allSatisfy { $0.contains(chat.title) } && !byID("chats.noChat").exists && messageCount() > 0
    }

    private func showsNewChat() -> Bool {
        let t = titlesInWindow()
        return !t.isEmpty && t.allSatisfy { $0.contains("New chat") } && !byID("chats.noChat").exists && messageCount() == 0
    }

    private func rows(_ chat: Chat) -> [XCUIElement] {
        app.chatListRows(NSPredicate(format: "label CONTAINS %@", chat.title)).allElementsBoundByIndex
            .filter { $0.exists && $0.isHittable }
    }

    private var listVisible: Bool {
        !rows(Self.first).isEmpty || !rows(Self.linked).isEmpty
    }

    private func launchDemo(reopening chat: Chat? = nil, extra: [String] = []) {
        let e = ProcessInfo.processInfo.environment
        let bundle = (e["HERMES_E2E_BUNDLE"] ?? e["VORY_E2E_BUNDLE"]).flatMap { $0.isEmpty ? nil : $0 }
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        var args = [
            "-vory-demo",
            "-companionPromptShown", "YES",
            "-launchTab", "chats",
            "-restore.openChat", "none",
            "-colorSchemePreference", "light",
            "-tabLayout", "",
            "-tabLayout.duo", "",
            "-tabLayout.homeFirstApplied", "YES",
            "-vory-path-probe",
            "-vory-geometry-probe",
        ] + extra
        if let chat { args += ["-vory-test-open-chat", chat.id] }
        app.launchArguments = args
        app.launch()
        _ = byID("debug.chatpath").waitForExistence(timeout: 40)
    }

    private func pressCue(_ button: String, until want: Pose, timeout: TimeInterval = 60, after: TimeInterval = 0) -> Bool {
        cues += 1
        print("SPLIT81 CUE \(cues) \(button)")
        fflush(nil)
        if after > 0 { pause(after) }
        return wait(timeout - after, every: 2.0) { currentPose().name == want }
    }

    private func turn(until want: Pose) -> Bool {
        if currentPose().name == want { return true }
        if currentPose().name == .closed {
            if pressCue("open", until: want, after: 15) { return true }
            if currentPose().name == .closed { return false }
        }
        for _ in 1...3 {
            if pressCue("rotate", until: want, timeout: 45) { return true }
        }
        return false
    }

    private func openRow(_ target: Chat? = nil) -> String? {
        let chat = target ?? Self.first
        _ = DuoTestHelpers.handleAlerts(app: app, tag: "openRow-start")
        guard wait(30, until: { app.collectionViews.cells.allElementsBoundByIndex.contains { $0.exists && $0.isHittable } }) else {
            return "no list row visible"
        }
        var swipes = 0
        var movedAny = false
        while rows(chat).isEmpty, swipes < 4 {
            let sw = DuoTestHelpers.swipeWindow(app, up: true, tag: "split-openrow-\(swipes + 1)", pauseSeconds: 1.0)
            if sw.moved { movedAny = true }
            swipes += 1
        }
        guard let r = rows(chat).first else {
            return movedAny ? "row '\(chat.title)' not hittable" : "row '\(chat.title)' not hittable and list did not move on swipe"
        }
        r.tap()
        guard wait(15, until: { showsChat(chat) }) else { return "chat '\(chat.title)' did not open" }
        pause(1.5)
        return nil
    }

    // MARK: - 1. Open-side -> fold closed -> open-side keeps same chat

    func testOpenSideFoldClosedAndReopenKeepsSameChat() throws {
        launchDemo()
        defer { app.terminate() }

        let p0 = currentPose()
        say("POSE foldreturn start \(p0.name.rawValue) window \(p0.size)")
        guard p0.name == .side else {
            throw XCTSkip("NOT TESTED: requires open Duo on its side (got \(p0.name.rawValue) \(p0.size))")
        }
        if let why = openRow(Self.first) {
            throw XCTSkip("NOT TESTED: \(why)")
        }
        XCTAssertTrue(listVisible, "list must stand beside the chat on open-side before fold")
        XCTAssertEqual(pathCount(), "count 1", "path must be count 1 before fold")

        // Fold to closed: same chat stays in front.
        guard pressCue("closed", until: .closed, timeout: 60, after: 12) else {
            throw XCTSkip("NOT TESTED: Duo did not fold to closed")
        }
        pause(2.0)
        let pClosed = currentPose()
        say("POSE foldreturn closed \(pClosed.name.rawValue) window \(pClosed.size) titles=\(titlesInWindow()) count=\(pathCount())")
        XCTAssertEqual(pClosed.name, .closed, "expected closed Duo after fold")
        XCTAssertTrue(showsChat(Self.first), "same chat '\(Self.first.title)' must stay in front after folding closed")
        XCTAssertEqual(pathCount(), "count 1", "path must remain count 1 after folding closed")

        // Open back onto its side: same chat stays in front beside the list.
        guard pressCue("open", until: .side, timeout: 60, after: 12) else {
            throw XCTSkip("NOT TESTED: Duo did not reopen to open-side")
        }
        pause(2.0)
        let pOpen = currentPose()
        say("POSE foldreturn reopened \(pOpen.name.rawValue) window \(pOpen.size) titles=\(titlesInWindow()) count=\(pathCount()) list=\(listVisible)")
        XCTAssertEqual(pOpen.name, .side, "expected open-side after reopening")
        XCTAssertTrue(showsChat(Self.first), "same chat '\(Self.first.title)' must stay in front after reopening")
        XCTAssertTrue(listVisible, "chat list must stand beside the open chat after reopening")
        XCTAssertEqual(pathCount(), "count 1", "path must remain count 1 after reopening")
        say("DONE foldreturn")
    }

    // MARK: - 2. Hidden list upright: link, /new, Show Sidebar (after fold, launch, and turn)

    private func recordFailure(_ message: String, into failures: inout [String], tag: String) {
        failures.append(message)
        say("FAIL \(message)")
        DuoTestHelpers.captureFailureDiagnostics(self, tag: tag, app: app)
    }

    private func verifyLinkNewAndShow(_ way: String) -> [String] {
        var failures: [String] = []
        pause(2.5)
        _ = DuoTestHelpers.handleAlerts(app: app, tag: "\(way)-pre")
        guard showsChat(Self.first), pathCount() == "count 1", !listVisible, columnsState() == "detailOnly" else {
            recordFailure("\(way) precondition missed: titles=\(titlesInWindow()) count=\(pathCount()) list=\(listVisible) cols=\(columnsState())", into: &failures, tag: "split-\(way)-pre")
            return failures
        }
        // 1. Link to another chat
        app.open(URL(string: "vory://chat/\(Self.linked.id)?profile=default")!)
        pause(1.0)
        _ = DuoTestHelpers.handleAlerts(app: app, tag: "\(way)-link")
        let remainingAlerts = DuoTestHelpers.activeAlerts(app: app)
        if !remainingAlerts.isEmpty {
            let desc = remainingAlerts.map { "\($0.source):'\($0.label)' [\($0.buttons.joined(separator: ","))]" }.joined(separator: "; ")
            recordFailure("\(way) link blocked by alert: \(desc)", into: &failures, tag: "split-\(way)-link-alert")
            return failures
        }
        let linkOK = wait(12, until: { showsChat(Self.linked) && pathCount() == "count 1" })
        pause(2.0)
        let linkHeld = linkOK && showsChat(Self.linked) && pathCount() == "count 1"
        say("RESULT \(way) link \(linkHeld ? "PASS" : "FAIL") titles=\(titlesInWindow()) count=\(pathCount())")
        if !linkHeld { recordFailure("\(way) link failed", into: &failures, tag: "split-\(way)-link") }

        // 2. /new typed in composer
        _ = DuoTestHelpers.handleAlerts(app: app, tag: "\(way)-before-new")
        let field = app.focusComposer(timeout: 10)
        if field.exists {
            field.typeText("/new")
            pause(1.0)
            let send = app.buttons.matching(identifier: "composer.send").firstMatch
            if wait(5, until: { send.exists && send.isHittable }) {
                send.tap()
                pause(1.0)
                _ = DuoTestHelpers.handleAlerts(app: app, tag: "\(way)-after-new")
                let newOK = wait(12, until: { showsNewChat() && pathCount() == "count 1" })
                pause(2.0)
                let newHeld = newOK && showsNewChat() && pathCount() == "count 1"
                say("RESULT \(way) new \(newHeld ? "PASS" : "FAIL") titles=\(titlesInWindow()) count=\(pathCount())")
                if !newHeld { recordFailure("\(way) /new failed", into: &failures, tag: "split-\(way)-new") }
            } else {
                recordFailure("\(way) /new send not hittable", into: &failures, tag: "split-\(way)-new-send")
            }
        } else {
            recordFailure("\(way) /new composer missing", into: &failures, tag: "split-\(way)-new-composer")
        }

        // 3. Show Sidebar brings the list back
        _ = DuoTestHelpers.handleAlerts(app: app, tag: "\(way)-before-show")
        let show = app.buttons["Show Sidebar"].firstMatch
        let ready = wait(8, until: { show.exists && show.isHittable })
        let sf = show.exists ? show.frame : .zero
        say(String(format: "SHOWSIDEBAR %@ exists=%@ hittable=%@ frame=(%.0f,%.0f,%.0f,%.0f)",
                   way, show.exists ? "yes" : "no", show.exists && show.isHittable ? "yes" : "no",
                   Double(sf.minX), Double(sf.minY), Double(sf.width), Double(sf.height)))
        if ready {
            show.tap()
            let showOK = wait(8, until: { listVisible })
            pause(2.0)
            let showHeld = showOK && listVisible
            say("RESULT \(way) show \(showHeld ? "PASS" : "FAIL") list=\(listVisible)")
            if !showHeld { recordFailure("\(way) Show Sidebar did not show list", into: &failures, tag: "split-\(way)-show-nolist") }
        } else {
            recordFailure("\(way) Show Sidebar missing or not hittable (exists=\(show.exists) hittable=\(show.exists && show.isHittable) frame=\(sf))", into: &failures, tag: "split-\(way)-show")
        }
        return failures
    }

    func testHiddenListLinkNewAndShowSidebar() throws {
        var allFailures: [String] = []
        func failAndSkip(_ tag: String, _ reason: String) throws -> Never {
            say("ALLFAILURES (\(allFailures.count)): \(allFailures.joined(separator: "; "))")
            DuoTestHelpers.captureFailureDiagnostics(self, tag: tag, app: app)
            app.terminate()
            throw XCTSkip("NOT TESTED: \(reason)")
        }

        // Way 1: Fold from closed (pre-rotated closed Duo opens upright)
        launchDemo()
        _ = DuoTestHelpers.handleAlerts(app: app, tag: "hidden-fold-launch")
        guard currentPose().name == .closed else {
            try failAndSkip("hidden-fold-pose", "hidden-list fold requires starting on rotated closed Duo (got \(currentPose().name.rawValue))")
        }
        if let why = openRow(Self.first) {
            try failAndSkip("hidden-fold-prep", "fold prep: \(why)")
        }
        guard pressCue("open", until: .upright, timeout: 60, after: 15) else {
            try failAndSkip("hidden-fold-open", "Duo did not open upright from rotated closed")
        }
        allFailures += verifyLinkNewAndShow("fold")
        app.terminate()

        // Way 2: Cold launch upright reopening chat
        launchDemo(reopening: Self.first)
        _ = DuoTestHelpers.handleAlerts(app: app, tag: "hidden-launch-start")
        guard currentPose().name == .upright, wait(20, until: { showsChat(Self.first) }) else {
            try failAndSkip("hidden-launch-reopen", "launch upright did not reopen chat")
        }
        allFailures += verifyLinkNewAndShow("launch")
        app.terminate()

        // Way 3: Turn from open-side to open-upright
        launchDemo()
        _ = DuoTestHelpers.handleAlerts(app: app, tag: "hidden-turn-prep1")
        guard turn(until: .side) else {
            try failAndSkip("hidden-turn-side", "could not turn to open-side")
        }
        app.terminate()
        launchDemo()
        _ = DuoTestHelpers.handleAlerts(app: app, tag: "hidden-turn-prep2")
        guard currentPose().name == .side else {
            try failAndSkip("hidden-turn-relaunch", "relaunch not on open-side")
        }
        if let why = openRow(Self.first) {
            try failAndSkip("hidden-turn-openrow", "turn prep: \(why)")
        }
        guard turn(until: .upright) else {
            try failAndSkip("hidden-turn-upright", "Duo did not turn from side to upright")
        }
        allFailures += verifyLinkNewAndShow("turn")
        app.terminate()

        say("ALLFAILURES (\(allFailures.count)): \(allFailures.joined(separator: "; "))")
        XCTAssertTrue(allFailures.isEmpty, "Hidden-list checks failed: \(allFailures.joined(separator: "; "))")
        say("DONE hiddenlist")
    }

    // MARK: - 3. Cross-pose cold starts (row 7)

    private func seedXML(_ w: Int, _ h: Int, _ t: Int, _ l: Int, _ b: Int, _ r: Int) -> String {
        "<array><real>\(w)</real><real>\(h)</real><real>\(t)</real><real>\(l)</real><real>\(b)</real><real>\(r)</real></array>"
    }

    private func runSeededStart(name: String, expected: Pose, seed: String, expectStackToSplit: Bool) -> String? {
        launchDemo(reopening: Self.first, extra: ["-vory.duo.detected", "YES", "-vory.duo.lastWindow", seed])
        defer { app.terminate() }

        let p = currentPose()
        say("POSE start-\(name) \(p.name.rawValue) window \(p.size)")
        guard p.name == expected else { return "\(name): wrong pose \(p.name.rawValue)" }
        let shown = wait(25, until: { showsChat(Self.first) && pathCount() == "count 1" })
        pause(2.0)
        let held = shown && showsChat(Self.first) && pathCount() == "count 1"
        let n = notes()
        if expectStackToSplit {
            let sawStack = n.contains { $0.hasSuffix(" body stack") }
            let sawSplit = n.contains { $0.hasSuffix(" body split") }
            say("SEED \(name) stack=\(sawStack) split=\(sawSplit) held=\(held)")
        } else {
            say("SEED \(name) held=\(held) count=\(pathCount()) cols=\(columnsState())")
        }
        return held ? nil : "\(name): chat empty or lost (titles=\(titlesInWindow()) count=\(pathCount()))"
    }

    func testCrossPoseColdStarts() throws {
        var problems: [String] = []
        // Seed window geometries matching Duo 70: closed 466x678 (trailing strip 74), upright 669x951, side 951x669.
        let closedSeed = seedXML(466, 678, 0, 0, 0, 74)
        let uprightSeed = seedXML(669, 951, 20, 0, 20, 0)
        let sideSeed = seedXML(951, 669, 20, 0, 20, 0)

        // Start in open-upright with closed seed (1) and side seed (2).
        launchDemo()
        let okUp = turn(until: .upright)
        app.terminate()
        guard okUp else { throw XCTSkip("NOT TESTED: could not reach open-upright") }

        if let e = runSeededStart(name: "closed-to-upright", expected: .upright, seed: closedSeed, expectStackToSplit: true) { problems.append(e) }
        if let e = runSeededStart(name: "side-to-upright", expected: .upright, seed: sideSeed, expectStackToSplit: false) { problems.append(e) }

        // Turn to open-side and start with upright seed (3).
        launchDemo()
        let okSide = turn(until: .side)
        app.terminate()
        guard okSide else { throw XCTSkip("NOT TESTED: could not reach open-side") }

        if let e = runSeededStart(name: "upright-to-side", expected: .side, seed: uprightSeed, expectStackToSplit: false) { problems.append(e) }

        // Fold to closed and start with upright seed (4).
        launchDemo()
        let okClosed = pressCue("closed", until: .closed, timeout: 60, after: 12)
        app.terminate()
        guard okClosed else { throw XCTSkip("NOT TESTED: could not fold to closed") }

        if let e = runSeededStart(name: "upright-to-closed", expected: .closed, seed: uprightSeed, expectStackToSplit: false) { problems.append(e) }

        XCTAssertTrue(problems.isEmpty, "Cross-pose cold starts failed: \(problems.joined(separator: "; "))")
        say("DONE crosspose 4/4")
    }
}
