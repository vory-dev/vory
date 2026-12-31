#if os(iOS)
import SwiftUI

/// The Bots tab on the open Duo: the list beside the page that's open, or over it with the Duo held upright (#725). It's there only while
/// there are two columns; `BotsView` has the one. When a column moves is decided by `ChatsSplitPage`'s rules, which say why.
struct BotsSplit<Rows: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.windowGeometry) private var windowGeometry
    @Environment(\.reservedRegions) private var regions
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.wideLayout) private var wide
    @Binding var path: NavigationPath
    @Binding var columns: NavigationSplitViewVisibility
    @ViewBuilder var rows: Rows
    /// The columns as the scene left for the background, until it's back.
    @State private var held: ChatsSplitPage.HeldColumns?
    /// Until when the split view's first answer to its columns is still to come: a moment after it was made.
    @State private var firstAnswerDue: ContinuousClock.Instant?
    @State private var leading: CGFloat = 0

    var body: some View {
        let width = ChatsSplitPage.listWidth(overlays: !wide, window: windowGeometry.bounds.width, atFold: regions.listWidth(leading: leading, range: 280...480))
        NavigationSplitView(columnVisibility: shown) {
            rows.navigationSplitViewColumnWidth(min: width.min, ideal: width.ideal, max: 480)
        } detail: {
            ChatDetailStack(path: $path, inChats: false) { NoChatPlaceholder(listOver: !wide && columns != .detailOnly, tab: .bots) }
                .modifier(TabChatPushes(tab: .bots, path: $path))
        }
        .modifier(ChatsSplitStyle(overlays: !wide))
        .modifier(OnceAsColumnsComeUp { firstAnswerDue = ContinuousClock.now + ChatsSplitPage.answerTime })
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX } action: { leading = $0 }
        .onChange(of: scenePhase) { _, phase in
            (columns, held) = ChatsSplitPage.columnsOnPhase(phase, split: true, overlays: !wide, pathEmpty: path.isEmpty, columns: columns, held: held)
        }
        .onChange(of: !wide, initial: true) { _, overlays in columns = ChatsSplitPage.columnsFor(overlays: overlays, pathEmpty: path.isEmpty) }
        // A list that stands over the page goes as one opens, also for the row that's open already. A second tap on the tab asks whether one is open.
        .onChange(of: path, initial: true) { _, path in model.tabAtRoot[.bots] = path.isEmpty; listFollows() }
        .onChange(of: DuoState.shared.pathBox(for: .bots).taps) { _, _ in listFollows() }
        // The tab was picked again: back to the list alone.
        .onChange(of: model.popToRoot[.bots]) { _, _ in path = NavigationPath() }
    }

    private func listFollows() {
        (columns, held) = ChatsSplitPage.columnsOnOpen(overlays: !wide, pathEmpty: path.isEmpty, columns: columns, held: held)
    }

    /// The columns, with what the split view writes itself. Its closures capture bindings and never `self`, as in `ChatDetailStack`.
    private var shown: Binding<NavigationSplitViewVisibility> {
        let columns = $columns, path = $path, held = $held, firstAnswerDue = $firstAnswerDue, overlays = !wide, model = self.model
        return Binding(get: { columns.wrappedValue }, set: { new in
            guard ChatsSplitPage.takesSplitWrite(held: held.wrappedValue) else { return }
            if new == .detailOnly, let due = firstAnswerDue.wrappedValue,
               ChatsSplitPage.firstHideYields(timeLeft: ContinuousClock.now.duration(to: due), overlays: overlays, pathEmpty: path.wrappedValue.isEmpty) {
                let other: NavigationSplitViewVisibility = columns.wrappedValue == .all ? .doubleColumn : .all
                Task { @MainActor in if held.wrappedValue == nil, model.chatsListOverlays, path.wrappedValue.isEmpty { ChatsSplitPage.still { columns.wrappedValue = other } } }
                return
            }
            columns.wrappedValue = new
            guard let due = firstAnswerDue.wrappedValue, new != .detailOnly else { return }
            firstAnswerDue.wrappedValue = nil
            guard ChatsSplitPage.firstAnswerYields(new, inTime: ContinuousClock.now < due, overlays: overlays, pathEmpty: path.wrappedValue.isEmpty) else { return }
            // Once the split view is through with its own change.
            Task { @MainActor in if held.wrappedValue == nil, !path.wrappedValue.isEmpty { columns.wrappedValue = .detailOnly } }
        })
    }
}
#endif
