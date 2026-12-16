import Foundation
import Testing
@testable import Vory

/// Where the pages of Settings and of More stand, that the search finds each of them by the name it has and the one it had,
/// and that no sentence of the app sends anyone to a place a page has left.
@Suite struct SettingsPagesTests {
    private func rows(_ group: SettingsPage.Group, board: Bool = true) -> [SettingsPage] { SettingsPage.rows(of: group, board: board) }

    @Test func eachPageHasOneRow() {
        #expect(SettingsPage.Group.on(.more) == [.work, .abilities, .system])
        #expect(SettingsPage.Group.on(.settings) == [.hermes, .app, .help])
        #expect(rows(.work) == [.projects, .cron, .kanban, .sessions, .files])
        #expect(rows(.abilities) == [.plugins, .tools, .skills, .mcp, .channels])
        #expect(rows(.system) == [.system])
        #expect(rows(.hermes) == [.model, .config, .env, .approvals])
        // No haptics to set on a Mac.
        let app: [SettingsPage] = [.notifications, .haptics, .security, .icloud, .bots, .appearance, .home, .summaries, .voice, .siri, .companion]
        #expect(rows(.app) == app.filter { $0 != .haptics || !DeviceWords.isMac })
        #expect(rows(.help) == [.troubleshooting, .about])
        // The gateway's page has the card at the top, and a row only among what a search finds.
        #expect(rows(.gateway) == [.gateways])
        #expect(Set(SettingsPage.allCases.map(\.title)).count == SettingsPage.allCases.count)
    }

    /// The board stands there only where the gateway has its plugin.
    @Test func theBoardNeedsItsPlugin() {
        #expect(rows(.work, board: false) == [.projects, .cron, .sessions, .files])
        #expect(SettingsPage.found("Board", board: false).isEmpty)
        #expect(SettingsPage.found("Board", board: true) == [.kanban])
    }

    /// Every row Settings had, by the words it had, and the page that has taken it in.
    @Test func theSearchFindsEveryRowSettingsHad() {
        let had: [(String, SettingsPage)] = [
            ("Profile", .bots), ("Projects", .projects), ("Plugins", .plugins), ("Model", .model), ("Config", .config),
            ("API Keys & Environment", .env), ("Tools", .tools), ("Skills", .skills), ("MCP Servers", .mcp), ("Approvals", .approvals),
            ("Scheduled Tasks", .cron), ("Board", .kanban), ("Sessions", .sessions), ("Channels", .channels), ("System", .system),
            ("Status", .gateways), ("Notifications", .notifications), ("Security", .security), ("iCloud Sync", .icloud), ("Bots", .bots),
            ("Appearance", .appearance), ("Home", .home), ("Vory Summaries", .summaries), ("Voice", .voice), ("Siri", .siri),
            ("Companion", .companion), ("Troubleshooting", .troubleshooting), ("About", .about),
            // Two that moved onto another page.
            ("Try the demo", .gateways), ("Clear cached chats", .troubleshooting),
        ]
        for (words, page) in had {
            #expect(SettingsPage.found(words, board: true) == [page], "\(words)")
            #expect(SettingsPage.found(words.lowercased(), board: true) == [page], "\(words), in small letters")
        }
        for page in SettingsPage.shown(board: true) { #expect(SettingsPage.found(page.title, board: true).contains(page), "\(page.title)") }
        #expect(SettingsPage.found("nothing is called this", board: true).isEmpty)
    }

    /// The pages that read from a gateway are off without one; the app's own aren't.
    @Test func theGatewaysPagesNeedOne() {
        for page in SettingsPage.allCases { #expect(page.needsGateway == [.work, .abilities, .system, .hermes].contains(page.group), "\(page.title)") }
    }

    // MARK: The sentences

    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    /// The system's own Settings, which a few sentences are about.
    private static let systems = ["Accessibility › ", "Privacy & Security › ", "Vory."]

    /// The places after "Settings › " in a line that aren't there.
    private static func gone(in line: String) -> [String] {
        line.components(separatedBy: "Settings › ").dropFirst().filter { after in
            func names(_ text: String, on place: SettingsPage.Place) -> Bool { SettingsPage.allCases.contains { $0.place == place && text.hasPrefix($0.title) } }
            if after.hasPrefix("More › ") { return !names(String(after.dropFirst("More › ".count)), on: .more) }
            return !after.hasPrefix("More") && !names(after, on: .settings) && !systems.contains { after.hasPrefix($0) }
        }
    }

    @Test func aPlaceThatIsGoneIsSeen() {
        #expect(Self.gone(in: "see Settings › System, or Settings › Voice") == ["System, or "])
        #expect(Self.gone(in: "Settings › More › Model") == ["More › Model"])
        #expect(Self.gone(in: "Settings › \(SettingsPage.approvals.title) › Always allowed").isEmpty)
        #expect(Self.gone(in: SettingsPage.system.path).isEmpty)
        #expect(SettingsPage.system.path(isDuo: false, stockBars: false) == "Settings › More › System")
        #expect(SettingsPage.env.path(isDuo: false, stockBars: false) == "Settings › API Keys & Environment")
        #if os(macOS)
        #expect(SettingsPage.system.path == "Settings › More › System")
        #expect(SettingsPage.env.path == "Settings › API Keys & Environment")
        #else
        if StockBars.usesMore(isDuo: DuoState.isDuoCurrent) {
            #expect(SettingsPage.system.path == "More › System")
            #expect(SettingsPage.env.path == "More › Settings › API Keys & Environment")
        } else {
            #expect(SettingsPage.system.path == "Settings › More › System")
            #expect(SettingsPage.env.path == "Settings › API Keys & Environment")
        }
        #endif
    }

    @Test func noSentenceNamesAPlaceThatIsGone() throws {
        var looked = 0
        for folder in ["Vory", "VoryMac", "Shared", "Packages/VoryCore/Sources"] {
            let files = try #require(FileManager.default.enumerator(at: Self.root.appending(path: folder), includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }, "\(folder) isn't readable here")
            for file in files {
                for (i, line) in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").enumerated() where line.contains("Settings › ") {
                    looked += 1
                    let gone = Self.gone(in: line)
                    #expect(gone.isEmpty, "\(file.lastPathComponent):\(i + 1) sends to \(gone)")
                }
            }
        }
        #expect(looked > 50, "only \(looked) lines name a place in Settings: this looked in the wrong folders")
    }
}
