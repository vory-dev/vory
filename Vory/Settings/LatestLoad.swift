import Foundation

/// Numbers a page's loads, so that an answer asked for earlier isn't shown over a later one: it can come later, with the values
/// from before a save, or the rows of a search since changed. It is the page's own. A page for another bot is another page
/// (`BotPage`), with its own.
@MainActor final class LatestLoad {
    private var started = 0
    /// The earliest load whose answer is still shown.
    private var line = 0

    /// Starts a load. The ones before it have had their turn, unless it isn't `overtaking`: then each of them still counts
    /// until a later one's answer has come (`landed`). That is for a load that can take long and doesn't know more than they do.
    func next(overtaking: Bool = true) -> Turn {
        started += 1
        if overtaking { line = started }
        return Turn(loads: self, number: started)
    }

    @MainActor struct Turn {
        fileprivate let loads: LatestLoad
        fileprivate let number: Int
        /// Whether what this load brings is still to be shown. To be asked after every wait.
        var counts: Bool { number >= loads.line }
        /// Whether no other load has been started since.
        var isNewest: Bool { number == loads.started }
        /// Whether its failure is to be said. One that was called off says nothing: leaving a page ends its load, and nothing
        /// went wrong.
        var reportsFailure: Bool { counts && !Task.isCancelled }
        /// Its answer is shown now, so those before it don't count any more.
        func landed() { loads.line = max(loads.line, number) }
    }
}
