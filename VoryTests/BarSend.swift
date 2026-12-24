import Foundation
@testable import VoryCore

extension ChatSession {
    /// Sends these words as the reply bar does: with the files that stand in it.
    @discardableResult func barSend(_ words: String) async -> SendLeft? { await send(words, takingFiles: true) }

    /// A file picked for the bar whose bytes are still coming: staged, or given up on, when the test says so.
    func barPicks(_ name: String) -> @MainActor (_ came: Bool) -> Void {
        let staging = stagingBegan()
        return { [self] came in
            if came { stageAttachment(data: Data(name.utf8), name: name, kind: .file, within: staging) }
            stagingEnded(staging)
        }
    }
}
