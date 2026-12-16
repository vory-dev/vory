import XCTest

/// Readings only, for the two open questions of round 210. Never lands.
/// 1. `testUprightStartsAfterAnotherPose`: the open Duo upright, the app ended, started with a chat. How often does the list stand
///    over the chat, by the window the app remembers from its last run?
/// 2. `testWhatBackIsOnTheSide`: the open Duo on its side, a chat beside the list, the list hidden. What has the id chat.back?
/// Both pass when every reading was made; the lines say what was read.
@MainActor
final class DuoColdDiagUITests: XCTestCase {
    private var app: XCUIApplication!
    private static let chatID = "20261014_081500_sprout"
    private static let title = "Packing list for the lake weekend"

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func say(_ s: String) { print("COLDDIAG \(s)"); fflush(nil) }
    private func byID(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    private func wait(_ timeout: TimeInterval, until done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while !done() {
            guard Date() < end else { return false }
            pause(0.3)
        }
        return true
    }

    private func launch(chat: Bool, seed: [Int]?, tab: String = "chats", forgets: Bool = false) {
        let e = ProcessInfo.processInfo.environment
        let bundle = (e["HERMES_E2E_BUNDLE"] ?? e["VORY_E2E_BUNDLE"]).flatMap { $0.isEmpty ? nil : $0 }
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        var args = [
            "-vory-demo", "-companionPromptShown", "YES", "-launchTab", tab, "-restore.openChat", "none",
            "-colorSchemePreference", "light", "-tabLayout", "", "-tabLayout.duo", "", "-tabLayout.homeFirstApplied", "YES",
            "-home.allBots", "NO", "-vory-path-probe", "-vory-geometry-probe", "-vory-strip-finder",
        ]
        if let seed {
            let reals = seed.map { "<real>\($0)</real>" }.joined()
            args += ["-vory.duo.detected", "YES", "-vory.duo.lastWindow", "<array>\(reals)</array>"]
        }
        if forgets { args += ["-vory.duo.detected", "NO"] }
        if chat { args += ["-vory-test-open-chat", Self.chatID] }
        app.launchArguments = args
        app.launch()
    }

    private func label(_ id: String) -> String {
        let e = byID(id)
        return e.exists ? e.label.replacingOccurrences(of: "\n", with: " / ") : "missing"
    }

    private func columns() -> String {
        let words = label("geometry.window").split(separator: " ").map(String.init)
        guard let i = words.lastIndex(of: "columns"), i + 1 < words.count else { return "unread" }
        return words[i + 1]
    }

    private func listInSight() -> Bool {
        app.chatListRows(NSPredicate(format: "label CONTAINS %@", Self.title)).allElementsBoundByIndex.contains { $0.exists && $0.isHittable }
    }

    /// The stock bar's tabs that can be tapped now.
    private func tabs() -> Int {
        ["Bots", "Chats", "Tasks", "Home", "More"].filter { name in
            let b = app.tabBars.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
            return b.exists && b.isHittable
        }.count
    }

    /// The open Duo upright. "link": the app starts on Home with its window remembered, and a link opens a chat before the Chats
    /// page has been in front. "forgot": a start with a chat and no window remembered. Does the list stand over the chat?
    func testUprightChatFromHomeAndWithNoMemory() throws {
        let ways = Array(repeating: "link", count: 6) + Array(repeating: "forgot", count: 4)
        var read: [String: Int] = [:], over: [String: Int] = [:]
        var pictured: Set<String> = []
        for (i, way) in ways.enumerated() {
            if way == "link" {
                launch(chat: false, seed: [669, 951, 20, 0, 20, 0], tab: "dashboard")
                guard byID("home.heading").waitForExistence(timeout: 30) else {
                    say("HOME \(i + 1) \(way) no Home")
                    app.terminate()
                    continue
                }
                pause(2.0)
                // Nothing of the Chats page may have been made yet: no "page appear" note.
                say("BEFORE \(i + 1) \(way) \(label("debug.chatpath"))")
                app.open(URL(string: "vory://chat/\(Self.chatID)?profile=default")!)
            } else {
                launch(chat: true, seed: nil, forgets: true)
            }
            let came = wait(30) { byID("chat.dock").exists }
            pause(1.0)
            say("EARLY \(i + 1) \(way) list=\(listInSight()) columns=\(columns()) tabs=\(tabs())")
            pause(2.0)
            let f = app.windows.firstMatch.frame
            let cols = columns(), list = listInSight(), bar = tabs()
            say("WAY \(i + 1) \(way) window=\(Int(f.width))x\(Int(f.height)) chat=\(came) list=\(list) columns=\(cols) tabs=\(bar)")
            say("NOTES \(i + 1) \(way) \(label("debug.chatpath"))")
            if pictured.insert("\(way)-\(list)").inserted {
                _ = DuoTestHelpers.capturePicture(self, name: "colddiag-\(way)-\(i + 1)-list-\(list)-tabs-\(bar)", app: app)
            }
            if came, cols != "unread", f.width >= 600, f.width < 700, f.height > 900 {
                read[way, default: 0] += 1
                if list || cols != "detailOnly" { over[way, default: 0] += 1 }
            }
            app.terminate()
            pause(0.5)
        }
        for way in ["link", "forgot"] { say("OVER way=\(way) list over the chat \(over[way, default: 0]) of \(read[way, default: 0])") }
        XCTAssertEqual(read["link", default: 0], 6, "NOT TESTED: a start with a link could not be read")
        XCTAssertEqual(read["forgot", default: 0], 4, "NOT TESTED: a start with no memory could not be read")
        if read["link"] == 6, read["forgot"] == 4 { say("DONE ways") }
    }

    func testUprightStartsAfterAnotherPose() throws {
        let closed = [466, 678, 0, 0, 0, 74], side = [951, 669, 20, 0, 20, 0], upright = [669, 951, 20, 0, 20, 0]
        // The first start is the real case: the runner's last launch was on the closed Duo.
        var starts: [(String, [Int]?)] = [("asleft", nil)]
        for _ in 1...6 { starts += [("closed", closed), ("upright", upright)] }
        for _ in 1...7 { starts += [("side", side)] }
        var read = 0
        var pictured: Set<String> = []
        var over: [String: Int] = [:], of: [String: Int] = [:]
        for (i, start) in starts.enumerated() {
            launch(chat: true, seed: start.1)
            let came = wait(30) { byID("chat.dock").exists }
            pause(1.0)
            say("EARLY \(i + 1) list=\(listInSight()) columns=\(columns()) tabs=\(tabs())")
            pause(2.0)
            let f = app.windows.firstMatch.frame
            let cols = columns(), list = listInSight(), bar = tabs()
            let uprightNow = f.width >= 600 && f.width < 700 && f.height > 900
            say("START \(i + 1) last=\(start.0) window=\(Int(f.width))x\(Int(f.height)) chat=\(came) list=\(list) columns=\(cols) tabs=\(bar)")
            if pictured.insert("\(start.0)-\(list)").inserted || (bar > 0 && !list) {
                _ = DuoTestHelpers.capturePicture(self, name: "colddiag-\(i + 1)-\(start.0)-list-\(list)-tabs-\(bar)", app: app)
            }
            say("NOTES \(i + 1) \(label("debug.chatpath"))")
            if came, uprightNow, cols != "unread" {
                read += 1
                of[start.0, default: 0] += 1
                if list { over[start.0, default: 0] += 1 }
            }
            app.terminate()
            pause(0.5)
        }
        for k in ["asleft", "closed", "side", "upright"] { say("OVER last=\(k) list over the chat \(over[k, default: 0]) of \(of[k, default: 0])") }
        XCTAssertEqual(read, starts.count, "NOT TESTED: only \(read) of \(starts.count) starts could be read")
        if read == starts.count { say("DONE starts") }
    }

    private func sayBacks(_ when: String) {
        let found = app.descendants(matching: .any).matching(identifier: "chat.back").allElementsBoundByIndex
        say("BACK \(when) count=\(found.count) columns=\(columns()) window \(label("geometry.window"))")
        for e in found where e.exists {
            let f = e.frame
            say("BACK \(when) type=\(e.elementType.rawValue) label='\(e.label)' frame=\(Int(f.minX)),\(Int(f.minY)),\(Int(f.width))x\(Int(f.height)) hittable=\(e.isHittable)")
        }
        guard !found.isEmpty else { return }
        let strip = byID("debug.stripitems")
        say("STRIP \(when) \(((strip.exists ? strip.value as? String : nil) ?? "missing").replacingOccurrences(of: "\n", with: " / "))")
        // The tree around it: the twelve lines above and the two under.
        let lines = app.debugDescription.components(separatedBy: "\n")
        for (i, line) in lines.enumerated() where line.contains("chat.back") {
            for l in lines[max(0, i - 12)...min(lines.count - 1, i + 2)] { say("TREE \(when) \(l.prefix(220))") }
        }
    }

    func testWhatBackIsOnTheSide() throws {
        var read = 0
        // Round 210's way (two rows, then Hide), and one row only.
        for (n, rows) in [["Packing list", "Soil for the raised beds"], ["Packing list"]].enumerated() {
            launch(chat: false, seed: nil)
            defer { app.terminate() }
            let f = app.windows.firstMatch.frame
            guard f.width > f.height, f.width > 900 else { throw XCTSkip("NOT TESTED: the Duo isn't open on its side (\(Int(f.width))x\(Int(f.height)))") }
            for name in rows {
                let cells = app.chatListRows(NSPredicate(format: "label CONTAINS[c] %@", name))
                guard wait(30, until: { cells.allElementsBoundByIndex.contains { $0.exists && $0.isHittable } }),
                      let row = cells.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) else { throw XCTSkip("NOT TESTED: no row \(name)") }
                row.tap()
                _ = wait(15) { byID("chat.dock").exists }
                pause(1.5)
                sayBacks("way\(n + 1)-open")
            }
            let hide = app.buttons["Hide Sidebar"].firstMatch
            guard hide.waitForExistence(timeout: 5), hide.isHittable else { throw XCTSkip("NOT TESTED: no Hide Sidebar") }
            hide.tap()
            for t in [0.5, 1.5, 4.0] {
                pause(t)
                sayBacks("way\(n + 1)-hidden-\(t)")
            }
            _ = DuoTestHelpers.capturePicture(self, name: "colddiag-side-hidden-way\(n + 1)", app: app)
            say("NOTES way\(n + 1) \(label("debug.chatpath"))")
            read += 1
        }
        XCTAssertEqual(read, 2, "NOT TESTED: a way is missing")
        say("DONE back")
    }
}
