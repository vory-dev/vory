import XCTest

/// #799: on the closed iPhone Duo, the accessibility elements of each
/// screen the strip's root reader is mounted under, for the runner to compare between the base build and the green build.
/// Readings only: no verdict here. The runner compares the two builds' lines in plain shell.
///
/// On the 17 Pro and the iPad the same walk gives the counts and a still per screen, for the bars unchanged there.
/// The demo (`-vory-demo`), the look from HERMES_E2E_LOOK, the build's name from HERMES_E2E_BUILD (only printed). One
/// launch, screen by screen: the Chats list, a chat (keyboard down), the list again, then every other root tab in the
/// bar's order. On each, 2 s after it shows, one snapshot of the app:
///   `A11YC <build> <look> <screen> | total <n> | <type>:<n> ...` every element in the snapshot, and the counts by type
///   (sorted by type);
///   `A11YW <build> <look> <screen> <i> | type <t> id '<id>' label '<label>' hittable <yes|no>` the visible controls in the
///   snapshot's order, depth first (buttons, links, cells, text fields, text views, switches, tabs; visible: its frame
///   meets the window), which is the order XCUITest gets from the accessibility tree;
///   `A11YS <build> <look> <screen> | back <n> chatoptions <n>` the elements labeled Back and Chat options, any type;
///   `A11YN <build> <look> | VOID: <why>`;
///   `A11YX <build> <look> | window <W> x <H>` once, as the list shows (the runner's pose gate reads it).
@MainActor
final class StripA11yWalkUITests: XCTestCase {
    private var app: XCUIApplication!
    private var build = "?", look = "light"

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func byID(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func clean(_ s: String) -> String { String(s.prefix(40)).replacingOccurrences(of: "'", with: " ").replacingOccurrences(of: "|", with: " ") }

    private func walk(_ s: any XCUIElementSnapshot, into out: inout [any XCUIElementSnapshot]) {
        out.append(s)
        for c in s.children { walk(c, into: &out) }
    }

    private func readScreen(_ screen: String) {
        pause(2)
        guard let root = try? app.snapshot() else { print("A11YN \(build) \(look) | VOID: no snapshot on \(screen)"); return }
        var nodes: [any XCUIElementSnapshot] = []
        walk(root, into: &nodes)
        var byType: [UInt: Int] = [:]
        for n in nodes { byType[n.elementType.rawValue, default: 0] += 1 }
        let types = byType.keys.sorted().map { "\($0):\(byType[$0]!)" }.joined(separator: " ")
        print("A11YC \(build) \(look) \(screen) | total \(nodes.count) | \(types)")
        let win = app.windows.firstMatch.frame
        let kinds: [XCUIElement.ElementType] = [.button, .link, .cell, .textField, .textView, .switch, .tab]
        var i = 0
        for n in nodes where kinds.contains(n.elementType) && n.frame.intersects(win) {
            let e = app.descendants(matching: n.elementType).matching(identifier: n.identifier).matching(NSPredicate(format: "label == %@", n.label)).firstMatch
            let hit = n.identifier.isEmpty && n.label.isEmpty ? "unread" : (e.exists && e.isHittable ? "yes" : "no")
            print("A11YW \(build) \(look) \(screen) \(i) | type \(n.elementType.rawValue) id '\(clean(n.identifier))' label '\(clean(n.label))' hittable \(hit)")
            i += 1
        }
        let backs = nodes.filter { $0.identifier == "BackButton" || $0.label == "Back" }.count, options = nodes.filter { $0.label == "Chat options" }.count
        print("A11YS \(build) \(look) \(screen) | back \(backs) chatoptions \(options)")
        // A still per screen, `a11y-<build>-<look>-<screen>`, for the stills against the base (the 17 Pro's and the iPad's
        // bars unchanged; the closed strip with nothing of the root reader drawn).
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = "a11y-\(build)-\(look)-\(screen)"
        a.lifetime = .keepAlways
        add(a)
    }

    func testTheElementsOnEveryClosedScreen() throws {
        let e = ProcessInfo.processInfo.environment
        guard let bundle = e["HERMES_E2E_BUNDLE"], !bundle.isEmpty else { throw XCTSkip("HERMES_E2E_BUNDLE not set") }
        build = e["HERMES_E2E_BUILD"].map { $0.isEmpty ? "?" : $0 } ?? "?"
        look = e["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
        app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-vory-demo", "-companionPromptShown", "YES", "-launchTab", "chats", "-restore.openChat", "none",
                               "-colorSchemePreference", look]
        app.launch()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Packing list' AND NOT (identifier BEGINSWITH 'chat.')")).firstMatch
        guard row.waitForExistence(timeout: 30) else { print("A11YN \(build) \(look) | VOID: no demo chat row 30 s after launch"); return }
        let w = app.windows.firstMatch.frame
        print(String(format: "A11YX %@ %@ | window %.0f x %.0f", build, look, w.width, w.height))
        readScreen("list")
        row.tap()
        guard byID("chat.more").waitForExistence(timeout: 20) else { print("A11YN \(build) \(look) | VOID: no chat.more 20 s after the tap"); return }
        readScreen("chat")
        let stockBack = app.buttons.matching(identifier: "BackButton").firstMatch
        let back = stockBack.exists ? stockBack : byID("chat.back")
        guard back.exists, back.isHittable else { print("A11YN \(build) \(look) | VOID: no hittable Back"); return }
        back.tap()
        guard row.waitForExistence(timeout: 10) else { print("A11YN \(build) \(look) | VOID: no list 10 s after Back"); return }
        readScreen("list2")
        // The other tabs, from the bar in front (the app's own, the system's, or the Duo's side strip), each found again
        // by id before its tap. Chats is read already ("list"); with it, fewer than two tabs read is not a walk.
        let list = app.tabList()
        var walked = 0
        for id in list.tabs.map(\.id) where id != "chats" {
            guard let tab = app.appTab(id, title: TabTitles.byID[id] ?? id, timeout: 3), tab.isHittable else {
                print("A11YN \(build) \(look) | VOID: \(id) not hittable"); continue
            }
            tab.tap()
            walked += 1
            readScreen(id)
        }
        guard 1 + walked >= 2 else {
            print("A11YN \(build) \(look) | VOID: \(walked) tabs walked (\(list.source))")
            app.terminate()
            throw XCTSkip("NOT TESTED: \(walked) tabs walked past the list (\(list.source))")
        }
        app.terminate()
    }
}
