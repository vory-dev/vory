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

    /// Strict match for stock tab labels (exact title, `"Title, <badge>"`, or `"Title <digits>"`),
    /// excluding toolbar actions like `"More options"` or `"More actions"`.
    static func exactOrBadgedID(forLabel label: String) -> String? {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        func matches(_ title: String) -> Bool {
            if trimmed == title { return true }
            if trimmed.hasPrefix(title + ",") { return true }
            if trimmed.hasPrefix(title + " "),
               let next = trimmed.dropFirst(title.count + 1).first,
               next.isNumber {
                return true
            }
            return false
        }
        if matches("More") { return "settings" }
        return byID.first { matches($0.value) }?.key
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
        let found = buttons.matching(NSPredicate(format: "identifier == ''"))
            .allElementsBoundByIndex.filter { $0.exists && TabTitles.id(forLabel: $0.label) != nil }
        let lead = found.filter { $0.frame.midX <= w.minX + 120 }
        let trail = found.filter { $0.frame.midX >= w.maxX - 120 }
        guard lead.isEmpty != trail.isEmpty else { return nil }
        let side = (lead.isEmpty ? trail : lead).sorted { $0.frame.minY < $1.frame.minY }
        let xs = side.map(\.frame.midX)
        guard let lo = xs.min(), let hi = xs.max(), hi - lo <= 2,
              Set(side.map { Int($0.frame.minY.rounded()) }).count == side.count,
              side.allSatisfy(\.isHittable) else { return nil }
        let labels = side.map(\.label)
        let ids = labels.compactMap(TabTitles.id(forLabel:))
        guard (2...5).contains(labels.count), Set(ids).count == labels.count,
              ids.contains("chats"), ids.contains("settings") else { return nil }
        return SideStrip(edge: lead.isEmpty ? "trailing" : "leading", buttons: side, labels: labels)
    }

    /// The side strip: two matching reads 0.25 s apart. Nil anywhere else, and nil when the reads differ.
    func sideStrip() -> SideStrip? {
        guard let a = stripRead() else { return nil }
        RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        guard let b = stripRead(), b.edge == a.edge, b.labels == a.labels else { return nil }
        return b
    }

    /// Floating top tab pill on a regular-width iPad (never on iPhone / open Duo, never with own tabs or a
    /// non-empty bottom tab bar). Back (`BackButton`, `page.back`) and the toolbar's overflow
    /// (`BottomOverflowBarButtonItem`) are left out by their identifiers, never by label: the pill's own More tab counts.
    private func topTabPillRead() -> [(id: String, button: XCUIElement)]? {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return nil }
        let w = windows.firstMatch.frame
        guard min(w.width, w.height) >= 600, !ownTabs.firstMatch.exists else { return nil }
        let bottomBar = tabBars.firstMatch
        if bottomBar.exists, !bottomBar.frame.isEmpty, bottomBar.frame.minY > w.midY { return nil }
        let excludedNavFrames = navigationBars.buttons.allElementsBoundByIndex.compactMap { b -> CGRect? in
            guard b.exists, !b.frame.isEmpty else { return nil }
            // By identifier only: the five-tab pill's own last tab is labeled More, so a label can't tell them apart.
            let id = b.identifier
            if id == "BackButton" || id == "page.back" || id == "BottomOverflowBarButtonItem" {
                return b.frame
            }
            return nil
        }
        let candidates = buttons.matching(
            NSPredicate(format: "identifier != 'BackButton' AND identifier != 'page.back' AND identifier != 'BottomOverflowBarButtonItem' AND NOT (identifier BEGINSWITH 'keys.') AND NOT (identifier BEGINSWITH 'tab.') AND NOT (identifier BEGINSWITH 'chat.') AND NOT (identifier BEGINSWITH 'chats.') AND NOT (identifier BEGINSWITH 'settings.') AND NOT (identifier BEGINSWITH 'more.') AND NOT (identifier BEGINSWITH 'files.')")
        ).allElementsBoundByIndex.filter { e in
            guard e.exists, e.isHittable else { return false }
            let f = e.frame
            guard !f.isEmpty, f.minY >= w.minY, f.maxY <= w.minY + 120 else { return false }
            if excludedNavFrames.contains(where: {
                abs($0.minX - f.minX) <= 2 && abs($0.minY - f.minY) <= 2
                    && abs($0.width - f.width) <= 2 && abs($0.height - f.height) <= 2
            }) {
                return false
            }
            return TabTitles.exactOrBadgedID(forLabel: e.label) != nil
        }
        guard candidates.count >= 2 else { return nil }
        var best: [(id: String, button: XCUIElement)] = []
        for anchor in candidates {
            let y = anchor.frame.midY
            let row = candidates.filter { abs($0.frame.midY - y) <= 10 }
                .sorted { $0.frame.minX < $1.frame.minX }
            var seen: Set<String> = []
            var mapped: [(id: String, button: XCUIElement)] = []
            for e in row {
                if let id = TabTitles.exactOrBadgedID(forLabel: e.label), seen.insert(id).inserted {
                    mapped.append((id: id, button: e))
                }
            }
            if (2...5).contains(mapped.count),
               seen.contains("chats"), seen.contains("settings"),
               mapped.count > best.count {
                best = mapped
            }
        }
        return best.isEmpty ? nil : best
    }

    /// A hittable root tab: the app's own `tab.<id>`, else the system tab bar's button for `title`, else the
    /// iPad's top floating tab pill, else the confirmed side strip's button for `id`. Never returns a hidden or
    /// minimized tab button.
    func appTab(_ id: String, title: String, timeout: TimeInterval = 10) -> XCUIElement? {
        let own = buttons.matching(identifier: "tab.\(id)").firstMatch
        let titles = id == "settings" ? Array(Set([title, "More", "Settings"])) : [title]
        let stocks = titles.map { tabBars.buttons.matching(Self.stockTab($0)).firstMatch }
        let end = Date().addingTimeInterval(timeout)
        repeat {
            if own.exists, own.isHittable { return own }
            if let stock = stocks.first(where: { $0.exists && $0.isHittable && !$0.frame.isEmpty }) { return stock }
            if let top = topTabPillRead(), let found = top.first(where: { $0.id == id && $0.button.isHittable }) { return found.button }
            if let s = sideStrip(), let i = s.labels.firstIndex(where: { TabTitles.id(forLabel: $0) == id }), s.buttons[i].isHittable { return s.buttons[i] }
            if Date() >= end { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        } while Date() < end
        return nil
    }

    /// The root tabs in the bar's order, by id: the app's own, else the system tab bar's (by title prefix, the
    /// `keys.` buttons left out), else the iPad top tab pill's, else the side strip's. `source` names which.
    func tabList() -> (source: String, tabs: [(id: String, button: XCUIElement)]) {
        let own = ownTabs.allElementsBoundByIndex.filter(\.exists)
        if !own.isEmpty { return ("own", own.map { (id: String($0.identifier.dropFirst(4)), button: $0) }) }
        if tabBars.count > 0 {
            let b = tabBars.buttons.matching(NSPredicate(format: "NOT (identifier BEGINSWITH 'keys.')")).allElementsBoundByIndex
            let visible = b.filter { $0.exists && !$0.frame.isEmpty }.compactMap { e in
                TabTitles.id(forLabel: e.label).map { (id: $0, button: e) }
            }
            if !visible.isEmpty { return ("system", visible) }
        }
        if let top = topTabPillRead() {
            return ("system top", top)
        }
        if tabBars.count > 0 {
            let b = tabBars.buttons.matching(NSPredicate(format: "NOT (identifier BEGINSWITH 'keys.')")).allElementsBoundByIndex
            let any = b.filter(\.exists).compactMap { e in TabTitles.id(forLabel: e.label).map { (id: $0, button: e) } }
            if !any.isEmpty { return ("system", any) }
        }
        if let s = sideStrip() {
            return ("strip " + s.edge, zip(s.labels, s.buttons).compactMap { l, e in
                TabTitles.id(forLabel: l).map { (id: $0, button: e) }
            })
        }
        return ("none", [])
    }

    /// What stands for the tab bar, polled up to `timeout` until one of the forms reads.
    func barRead(timeout: TimeInterval = 10) -> BarRead {
        let end = Date().addingTimeInterval(timeout)
        repeat {
            let own = ownTabs.allElementsBoundByIndex.filter(\.exists)
            if !own.isEmpty { return .own(own.map(\.frame).reduce(CGRect.null) { $0.union($1) }) }
            if tabBars.firstMatch.exists, !tabBars.firstMatch.frame.isEmpty { return .system(tabBars.firstMatch.frame) }
            if let top = topTabPillRead() {
                return .system(top.map(\.button.frame).reduce(CGRect.null) { $0.union($1) })
            }
            if let s = sideStrip() { return .strip(s) }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        } while Date() < end
        return .none
    }

    /// The front Back button: returns the first hittable match across `ids` (stock `BackButton`, `chat.back`,
    /// `page.back`), or nil when `timeout` expires so another tab's off-screen Back is never returned.
    func appBack(ids: [String] = ["BackButton", "chat.back", "page.back"], timeout: TimeInterval = 5) -> XCUIElement? {
        let end = Date().addingTimeInterval(timeout)
        while true {
            for id in ids {
                if let b = buttons.matching(identifier: id).allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) {
                    return b
                }
            }
            if Date() >= end { return nil }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
    }

    /// True once none of `ids` stands hittable in the front hierarchy, polled every 0.25 s up to `timeout`.
    func waitForAppBackGone(ids: [String] = ["BackButton", "chat.back", "page.back"], timeout: TimeInterval = 5) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while true {
            let visible = ids.contains { id in
                buttons.matching(identifier: id).allElementsBoundByIndex.contains { $0.exists && $0.isHittable }
            }
            if !visible { return true }
            if Date() >= end { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
    }

    /// The open chat's own header frame: live `chat.header` (custom or wide), else the stock navigation bar that
    /// belongs to the open chat (identified by a hittable `chat.titlePill`, `chat.more`, or `chat.context` inside
    /// or overlapping that navigation bar), else the hittable `chat.titlePill` itself. Never matches the chat list's
    /// navigation bar on stock or split layouts; returns nil if no open chat bar appears within `timeout`.
    func chatHeaderFrame(timeout: TimeInterval = 5) -> CGRect? {
        let chatMarkers = NSPredicate(format: "identifier == 'chat.titlePill' OR identifier == 'chat.more' OR identifier == 'chat.context'")
        let end = Date().addingTimeInterval(timeout)
        repeat {
            let win = windows.firstMatch.frame
            let headers = descendants(matching: .any).matching(identifier: "chat.header").allElementsBoundByIndex
            if let custom = headers.first(where: { h in
                guard h.exists, !h.frame.isEmpty, h.frame.intersects(win) else { return false }
                if h.isHittable { return true }
                return h.descendants(matching: .any).matching(chatMarkers).allElementsBoundByIndex.contains { $0.exists && $0.isHittable }
            }) {
                return custom.frame
            }

            let liveMarkers = descendants(matching: .any).matching(chatMarkers).allElementsBoundByIndex.filter {
                $0.exists && $0.isHittable && !$0.frame.isEmpty && $0.frame.intersects(win)
            }
            if !liveMarkers.isEmpty {
                let navs = navigationBars.allElementsBoundByIndex.filter {
                    $0.exists && !$0.frame.isEmpty && $0.frame.maxY > win.minY && $0.frame.intersects(win)
                }
                if let chatNav = navs.first(where: { nav in
                    if nav.descendants(matching: .any).matching(chatMarkers).allElementsBoundByIndex.contains(where: {
                        $0.exists && $0.isHittable && !$0.frame.isEmpty
                    }) {
                        return true
                    }
                    return liveMarkers.contains { nav.frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
                }) {
                    return chatNav.frame
                }
                if let pill = liveMarkers.first(where: { $0.identifier == "chat.titlePill" }) {
                    return pill.frame
                }
            }
            if Date() >= end { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        } while Date() < end
        return nil
    }

    /// The Chats bar's filter/sort control: combined `chats.view` under stock bars, else `chats.filters` or
    /// `chats.sort` under custom bars.
    func chatsFilterButton(timeout: TimeInterval = 5) -> XCUIElement? {
        let ids = ["chats.view", "chats.filters", "chats.sort"]
        let end = Date().addingTimeInterval(timeout)
        repeat {
            for id in ids {
                if let b = buttons.matching(identifier: id).allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) {
                    return b
                }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        } while Date() < end
        for id in ids {
            let b = buttons.matching(identifier: id).firstMatch
            if b.exists { return b }
        }
        return nil
    }

    /// Starts Voice mode: taps `chats.voice` when custom bars show it, else holds `chats.new` and taps the
    /// named `"Voice mode"` item in the compose menu. Never taps an arbitrary unnamed button.
    @discardableResult
    func openVoiceFromComposeMenu(timeout: TimeInterval = 10) -> Bool {
        let voice = buttons.matching(identifier: "chats.voice").firstMatch
        let compose = buttons.matching(identifier: "chats.new").firstMatch
        let voiceItemPredicate = NSPredicate(format: "label ==[c] 'Voice mode' AND NOT (identifier BEGINSWITH 'keys.')")
        let end = Date().addingTimeInterval(timeout)
        repeat {
            if voice.exists, voice.isHittable {
                voice.tap()
                return true
            }
            if compose.exists, compose.isHittable {
                compose.press(forDuration: 0.7)
                let menuEnd = Date().addingTimeInterval(4)
                repeat {
                    if let direct = buttons.matching(voiceItemPredicate).allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) {
                        direct.tap()
                        return true
                    }
                    RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                } while Date() < menuEnd
                return false
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        } while Date() < end
        return false
    }

    /// True when the window is running Apple's stock bars (no custom `tab.*` or `morph.bar`).
    var hasStockBars: Bool {
        guard !ownTabs.firstMatch.exists,
              !descendants(matching: .any).matching(identifier: "morph.bar").firstMatch.exists else { return false }
        return tabBars.firstMatch.exists
            || topTabPillRead() != nil
            || sideStrip() != nil
            || navigationBars.allElementsBoundByIndex.contains { $0.exists && !$0.frame.isEmpty }
    }

    /// The phone's floating top bar, read with no chat shown. When `allowStock` is true, returns on Apple's stock
    /// bars as well. Otherwise skips with `NOT TESTED` where the system draws the bars, and fails if no bar exists.
    func requireMorphBar(timeout: TimeInterval = 5, allowStock: Bool = false) throws {
        if descendants(matching: .any).matching(identifier: "morph.bar").firstMatch.waitForExistence(timeout: timeout) { return }
        if descendants(matching: .any).matching(identifier: "chat.header").firstMatch.exists {
            throw MorphBarMissing(why: "a chat is open at launch (chat.header)")
        }
        let w = windows.firstMatch.frame, short = Int(min(w.width, w.height))
        let stock = hasStockBars
        if allowStock, stock { return }
        print("BARFRAME requireMorphBar window \(Int(w.width))x\(Int(w.height)) tab bars \(tabBars.count) stock \(stock)")
        if short >= 700 { throw XCTSkip("NOT TESTED: no morph bar here (the iPad, short side \(short))") }
        if tabBars.firstMatch.exists, short >= 600 {
            throw XCTSkip("NOT TESTED: no morph bar here (a system tab bar, short side \(short))")
        }
        if let s = sideStrip() { throw XCTSkip("NOT TESTED: no morph bar here (the side strip, \(s.readout))") }
        if stock { throw XCTSkip("NOT TESTED: no morph bar here (stock bars active, window \(Int(w.width))x\(Int(w.height)))") }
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

    /// Waits for either the Settings root (`settings.row.gateways`) or the More root (`more.row.gateways` /
    /// `more.row.settings`) to appear.
    @discardableResult
    func waitForSettingsRoot(timeout: TimeInterval = 30) -> Bool {
        let ids = ["settings.row.gateways", "more.row.gateways", "more.row.settings"]
        let end = Date().addingTimeInterval(timeout)
        repeat {
            if ids.contains(where: { element($0).exists }) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        } while Date() < end
        return false
    }

    /// Returns the Gateways row on whichever root (`settings.row.gateways` or `more.row.gateways`) is shown.
    func gatewaysRow(timeout: TimeInterval = 10) -> XCUIElement? {
        let ids = ["settings.row.gateways", "more.row.gateways"]
        let end = Date().addingTimeInterval(timeout)
        repeat {
            for id in ids {
                let row = element(id)
                if row.exists { return row }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        } while Date() < end
        return nil
    }

    /// With Settings or More in front: opens the partner page when `row` (a page, or its row's identifier) lives
    /// there, and stays otherwise. True when the page holding the row is in front.
    @discardableResult func goToPage(with row: String, timeout: TimeInterval = 20) -> Bool {
        _ = waitForSettingsRoot(timeout: min(timeout, 10))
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
