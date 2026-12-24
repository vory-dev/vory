import Foundation
import Testing

/// A row's action that takes something off the gateway only asks, on every page that has one. It's the same button behind the
/// phone's swipe and in the Mac's right-click menu, and a view's button can't be pressed from here, so the check reads the sources.
@Suite struct RowActionAsksTests {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    /// A page, the state its row's button sets, and what does the work once the question is answered.
    private static let pages = [(view: "SessionsView", file: "Vory/Settings/HermesSettingsViews.swift", asked: "pendingDelete", work: "delete("),
                                (view: "EnvView", file: "Vory/Settings/HermesSettingsViews.swift", asked: "pendingClear", work: "clear("),
                                (view: "MCPView", file: "Vory/Settings/HermesSettingsViews.swift", asked: "pendingDelete", work: "remove("),
                                (view: "GatewaysView", file: "Vory/Settings/SettingsView.swift", asked: "pendingDelete", work: "deleteConnection(")]

    private static func read(_ file: String) throws -> String { try String(contentsOf: root.appending(path: file), encoding: .utf8) }

    /// What stands between the braces that open first after `mark`, once for each time `mark` is there.
    private static func blocks(after mark: String, in text: String) -> [String] {
        var found: [String] = [], from = text.startIndex
        while let at = text.range(of: mark, range: from..<text.endIndex) {
            from = at.upperBound
            guard let open = text[from...].firstIndex(of: "{") else { break }
            var depth = 0, i = open
            while i < text.endIndex {
                if text[i] == "{" { depth += 1 } else if text[i] == "}" { depth -= 1 }
                if depth == 0 { break }
                i = text.index(after: i)
            }
            found.append(String(text[open..<i]))
        }
        return found
    }

    @Test func theRowsButtonOnlySetsWhatIsAskedAbout() throws {
        for page in Self.pages {
            let view = try #require(Self.blocks(after: "\nstruct \(page.view): View", in: Self.read(page.file)).first, "no \(page.view)")
            let rows = Self.blocks(after: ".rowActions", in: view)
            #expect(rows.count == 1, "\(page.view) has \(rows.count) rows with actions")
            for row in rows {
                #expect(row.contains("Button(role: .destructive) { \(page.asked) = "), "\(page.view)'s row doesn't ask")
                #expect(!row.contains(page.work), "\(page.view)'s row does it by itself")
            }
            // The question is there, and the work is done from its answer.
            #expect(view.contains("isPresented: Binding(get: { \(page.asked) != nil }"), "\(page.view) has no question")
            #expect(view.contains(" = \(page.asked) { Task { await "), "\(page.view)'s question does nothing")
        }
    }

    /// A full swipe does the first of a row's actions at once.
    @Test func aFullSwipeOnlyShowsTheButtons() throws {
        let helper = try Self.read("Vory/App/MacAdaptations.swift")
        #expect(helper.contains("func rowActions<Actions: View>(allowsFullSwipe: Bool = false,"))
        for file in Set(Self.pages.map(\.file)) {
            #expect(try !Self.read(file).contains("allowsFullSwipe: true"), "\(file) has a full swipe that acts")
        }
    }
}
