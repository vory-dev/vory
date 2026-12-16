import XCTest

/// Every root tab's title by its id, as the app names them.
enum TabTitles {
    static let byID: [String: String] = [
        "chats": "Chats", "dashboard": "Home", "bots": "Bots", "files": "Files", "sessions": "Sessions",
        "cron": "Tasks", "kanban": "Board", "approvals": "Approvals", "system": "System",
        "projects": "Projects", "status": "Status", "settings": "Settings",
    ]
    static let all: [String] = Array(byID.values) + ["More"]
    /// The id whose title a label begins with (a system tab bar's label can carry its badge). No title begins
    /// with another.
    static func id(forLabel label: String) -> String? {
        if label.hasPrefix("More") { return "settings" }
        return byID.first { label.hasPrefix($0.value) }?.key
    }
}

/// The iPhone Duo's side strip, confirmed: the system's tab buttons in one column along one edge.
@MainActor
struct SideStrip {
    let edge: String               // "leading" or "trailing"
    let buttons: [XCUIElement]     // top to bottom
    let labels: [String]
    var frame: CGRect { buttons.map(\.frame).reduce(CGRect.null) { $0.union($1) } }
    var readout: String { "\(edge): \(labels.joined(separator: ", "))" }
}

/// What stands for the tab bar: the app's own (`tab.*`), the system's tab bar, the side strip, or nothing.
@MainActor
enum BarRead {
    case own(CGRect), system(CGRect), strip(SideStrip), none

    /// What was read, for a BARFRAME line: its kind, then its frame or the strip's edge and labels.
    var readout: String {
        switch self {
        case .own(let f): return "own \(f)"
        case .system(let f): return "system \(f)"
        case .strip(let s): return "strip \(s.readout)"
        case .none: return "none"
        }
    }
}

extension XCUIApplication {
    private var ownTabs: XCUIElementQuery { buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tab.'")) }

    /// A system tab bar's button for `title`: its label can carry the badge, so BEGINSWITH; the hidden
    /// hardware-key buttons are left out.
    static func stockTab(_ title: String) -> NSPredicate {
        NSPredicate(format: "label BEGINSWITH %@ AND NOT (identifier BEGINSWITH 'keys.')", title)
    }

    /// One read of the strip. The cheap gates first, then frames, then isHittable on what is left.
    private func stripRead() -> SideStrip? {
        let w = windows.firstMatch.frame
        guard min(w.width, w.height) < 700, tabBars.count == 0, !ownTabs.firstMatch.exists else { return nil }
        let found = buttons.matching(NSPredicate(format: "label IN %@ AND identifier == ''", TabTitles.all))
            .allElementsBoundByIndex.filter(\.exists)
        let lead = found.filter { $0.frame.midX <= w.minX + 120 }
        let trail = found.filter { $0.frame.midX >= w.maxX - 120 }
        guard lead.isEmpty != trail.isEmpty else { return nil }
        let side = (lead.isEmpty ? trail : lead).sorted { $0.frame.minY < $1.frame.minY }
        let xs = side.map(\.frame.midX)
        guard let lo = xs.min(), let hi = xs.max(), hi - lo <= 2,
              Set(side.map { Int($0.frame.minY.rounded()) }).count == side.count,
              side.allSatisfy(\.isHittable) else { return nil }
        let labels = side.map(\.label)
        guard (2...5).contains(labels.count), Set(labels).count == labels.count,
              labels.contains("Chats"), labels.contains("Settings") || labels.contains("More") else { return nil }
        return SideStrip(edge: lead.isEmpty ? "trailing" : "leading", buttons: side, labels: labels)
    }

    /// The side strip: two matching reads 0.25 s apart. Nil anywhere else, and nil when the reads differ.
    func sideStrip() -> SideStrip? {
        guard let a = stripRead() else { return nil }
        RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        guard let b = stripRead(), b.edge == a.edge, b.labels == a.labels else { return nil }
        return b
    }

    /// A root tab: the app's own `tab.<id>`, else the system tab bar's button for `title`, else the confirmed
    /// side strip's button labeled `title`. Never a single button found by its title alone.
    func appTab(_ id: String, title: String, timeout: TimeInterval = 10) -> XCUIElement? {
        let own = buttons.matching(identifier: "tab.\(id)").firstMatch
        let titles = id == "settings" ? Array(Set([title, "More", "Settings"])) : [title]
        let stocks = titles.map { tabBars.buttons.matching(Self.stockTab($0)).firstMatch }
        let end = Date().addingTimeInterval(timeout)
        repeat {
            if own.exists { return own }
            if let stock = stocks.first(where: \.exists) { return stock }
            if let s = sideStrip(), let i = s.labels.firstIndex(where: { titles.contains($0) }) { return s.buttons[i] }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        } while Date() < end
        return nil
    }

    /// The root tabs in the bar's order, by id: the app's own, else the system tab bar's (by title prefix, the
    /// `keys.` buttons left out), else the side strip's. `source` names which; "none" with no tabs.
    func tabList() -> (source: String, tabs: [(id: String, button: XCUIElement)]) {
        let own = ownTabs.allElementsBoundByIndex.filter(\.exists)
        if !own.isEmpty { return ("own", own.map { (id: String($0.identifier.dropFirst(4)), button: $0) }) }
        if tabBars.count > 0 {
            let b = tabBars.buttons.matching(NSPredicate(format: "NOT (identifier BEGINSWITH 'keys.')")).allElementsBoundByIndex
            return ("system", b.filter(\.exists).compactMap { e in TabTitles.id(forLabel: e.label).map { (id: $0, button: e) } })
        }
        if let s = sideStrip() {
            return ("strip " + s.edge, zip(s.labels, s.buttons).compactMap { l, e in
                TabTitles.id(forLabel: l).map { (id: $0, button: e) }
            })
        }
        return ("none", [])
    }

    /// What stands for the tab bar, polled up to `timeout` until one of the three reads.
    func barRead(timeout: TimeInterval = 10) -> BarRead {
        let end = Date().addingTimeInterval(timeout)
        repeat {
            let own = ownTabs.allElementsBoundByIndex.filter(\.exists)
            if !own.isEmpty { return .own(own.map(\.frame).reduce(CGRect.null) { $0.union($1) }) }
            if tabBars.firstMatch.exists { return .system(tabBars.firstMatch.frame) }
            if let s = sideStrip() { return .strip(s) }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        } while Date() < end
        return .none
    }

    /// The front Back: the app's own (`chat.back`, then `page.back`) first, else the system's (`BackButton`),
    /// which stands only where the app's own is not drawn. `ids` narrows the forms a caller accepts.
    func appBack(ids: [String] = ["chat.back", "page.back", "BackButton"], timeout: TimeInterval = 5) -> XCUIElement? {
        let forms = ids.map { buttons.matching(identifier: $0).firstMatch }
        let end = Date().addingTimeInterval(timeout)
        repeat {
            if let b = forms.first(where: \.exists) { return b }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        } while Date() < end
        return nil
    }

    /// True once none of `ids` stands, polled every 0.25 s up to `timeout`.
    func waitForAppBackGone(ids: [String] = ["chat.back", "page.back", "BackButton"], timeout: TimeInterval = 5) -> Bool {
        let forms = ids.map { buttons.matching(identifier: $0).firstMatch }
        let end = Date().addingTimeInterval(timeout)
        while true {
            if !forms.contains(where: \.exists) { return true }
            if Date() >= end { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
    }

    /// The phone's floating top bar, read with no chat shown. Skips, by name, only where the system draws the
    /// bars: the iPad, a system tab bar on a window 600 pt or more across its short side (the open Duo upright),
    /// or the side strip. Anywhere else, no morph bar is a failure.
    func requireMorphBar(timeout: TimeInterval = 5) throws {
        if descendants(matching: .any).matching(identifier: "morph.bar").firstMatch.waitForExistence(timeout: timeout) { return }
        if descendants(matching: .any).matching(identifier: "chat.header").firstMatch.exists {
            throw MorphBarMissing(why: "a chat is open at launch (chat.header)")
        }
        let w = windows.firstMatch.frame, short = Int(min(w.width, w.height))
        print("BARFRAME requireMorphBar window \(Int(w.width))x\(Int(w.height)) tab bars \(tabBars.count)")
        if short >= 700 { throw XCTSkip("NOT TESTED: no morph bar here (the iPad, short side \(short))") }
        if tabBars.firstMatch.exists, short >= 600 {
            throw XCTSkip("NOT TESTED: no morph bar here (a system tab bar, short side \(short))")
        }
        if let s = sideStrip() { throw XCTSkip("NOT TESTED: no morph bar here (the side strip, \(s.readout))") }
        throw MorphBarMissing(why: "no morph bar on a phone window \(Int(w.width))x\(Int(w.height)), tab bars \(tabBars.count)")
    }

    /// The Chats list's own row cells matching `label`, excluding `chat.*` and `chats.*` elements:
    /// `collectionViews.cells.containing(...)`, never `descendants(matching: .any)`, giving one element per row with
    /// the cell's frame (whether the row holds a button or a combined element) and never elements outside the list.
    func chatListRows(_ label: NSPredicate) -> XCUIElementQuery {
        let notBars = NSPredicate(format: "NOT (identifier BEGINSWITH 'chat.') AND NOT (identifier BEGINSWITH 'chats.')")
        return collectionViews.cells.containing(NSCompoundPredicate(andPredicateWithSubpredicates: [label, notBars]))
    }
}

/// Settings and More, its page for what the bots work on and what they can do. A row is `settings.row.<page>` on both.
extension XCUIApplication {
    /// The pages whose row is on More.
    static let pagesOnMore: Set<String> = ["projects", "cron", "kanban", "sessions", "files", "plugins", "tools", "skills", "mcp", "channels", "system"]

    private func element(_ id: String) -> XCUIElement { descendants(matching: .any).matching(identifier: id).firstMatch }

    /// With Settings in front: opens More where `row` (a page, or its row's identifier) is on it, and stays for any other. True
    /// when the page with the row is in front. The way to More is near Settings' top: the list is first brought back there, and
    /// then down to the row where the text is so large that it starts below the first screen. Short drags that rest before the
    /// finger lifts.
    @discardableResult func goToPage(with row: String, timeout: TimeInterval = 20) -> Bool {
        let page = row.hasPrefix("settings.row.") ? String(row.dropFirst("settings.row.".count)) : row
        let onMoreRoot = element("more.row.settings").exists || (element("more.row.gateways").exists && !element("settings.row.gateways").exists)
        let needPush: Bool
        let triggerID: String
        let topID: String
        let arrivalID: String
        if onMoreRoot {
            needPush = !Self.pagesOnMore.contains(page) && page != "gateways"
            triggerID = "more.row.settings"
            topID = "more.row.gateways"
            arrivalID = "settings.row.gateways"
        } else {
            needPush = Self.pagesOnMore.contains(page)
            triggerID = "settings.row.more"
            topID = "settings.row.gateways"
            arrivalID = "more.row.gateways"
        }
        guard needPush else { return true }
        let target = element(triggerID), top = element(topID)
        _ = target.waitForExistence(timeout: timeout)
        let limit = windows.firstMatch.frame.maxY - 150
        func isClear() -> Bool { target.exists && target.isHittable && target.frame.maxY < limit }
        func drag(_ points: CGFloat) {
            let from = coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: points > 0 ? 0.4 : 0.6))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: points)), withVelocity: .slow, thenHoldForDuration: 0.3)
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        }
        for _ in 0..<30 where !isClear() && !(top.exists && top.isHittable) { drag(140) }
        for _ in 0..<10 where !isClear() { drag(-140) }
        guard isClear() else { return false }
        target.tap()
        let there = element(arrivalID).waitForExistence(timeout: 10)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        return there
    }

    /// Back, one page at a time, until no Back can be tapped: from a page under More that is twice. Every tab's own bar stays in
    /// the tree, so a Back that can't be tapped is another tab's.
    func backToSettings() {
        for _ in 0..<4 {
            let backs = ["page.back", "BackButton"].flatMap { buttons.matching(identifier: $0).allElementsBoundByIndex }
            guard let back = backs.first(where: { $0.exists && $0.isHittable }) else { return }
            back.tap()
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        }
    }
}

/// A phone window with no morph bar, where one belongs.
struct MorphBarMissing: Error, CustomStringConvertible {
    let why: String
    var description: String { why }
}
