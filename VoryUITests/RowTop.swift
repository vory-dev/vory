import XCTest

extension XCUIApplication {
    /// The open chat on a Duo, scrolled to its top: the first row stands clear of what is above it in the chat's column
    /// (the title pill, or the navigation bar across that column) within 0.5 pt. Fails with NOT TESTED where the chrome,
    /// a row, or the scrolling a longer thread needs isn't there to judge. `log` starts each printed line, `pose` names the
    /// Duo's pose and look in it, and `beside` is true where the list can stand beside the chat (the open Duo on its side).
    func assertRowTopClearsChrome(log: String, pose: String, beside: Bool, file: StaticString = #filePath, line: UInt = #line) {
        func fmt(_ v: CGFloat) -> String { String(format: "%.1f", Double(v)) }
        func pause(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
        func byID(_ id: String) -> XCUIElement { descendants(matching: .any).matching(identifier: id).firstMatch }
        func notTested(_ why: String) {
            print("\(log) ROWTOP NOT TESTED \(pose) | \(why)")
            XCTFail("NOT TESTED: ROWTOP \(pose): \(why)", file: file, line: line)
        }

        let win = windows.firstMatch
        let winFrame = win.frame
        guard winFrame.width > 0, winFrame.height > 0 else { return notTested("empty window frame") }

        let pill = byID("chat.titlePill")
        let pillFrame: CGRect? = pill.exists ? pill.frame : nil
        let hasPill = pillFrame.map { !$0.isEmpty } ?? false
        let dock = byID("chat.dock")
        let dockMidX: CGFloat? = (dock.exists && !dock.frame.isEmpty) ? dock.frame.midX : nil
        let fallbackChatX = beside ? (winFrame.minX + winFrame.width * 0.65) : winFrame.midX
        let chatX = (hasPill ? pillFrame?.midX : nil) ?? dockMidX ?? fallbackChatX

        // Only the horizontal navigation bars across the chat's column (`chatX`): the list's own, beside the chat, holds
        // the search field and doesn't cover the chat.
        let chatNavbars = navigationBars.allElementsBoundByIndex.compactMap { bar -> CGRect? in
            guard bar.exists else { return nil }
            let f = bar.frame
            guard !f.isEmpty, f.width > f.height else { return nil }
            guard f.minX <= chatX && f.maxX >= chatX else { return nil }
            return f
        }
        let hasNavbar = !chatNavbars.isEmpty
        let pillBottom: CGFloat? = hasPill ? pillFrame?.maxY : nil
        let navbarBottom: CGFloat? = chatNavbars.map(\.maxY).max()
        guard let chromeBottom = [pillBottom, navbarBottom].compactMap({ $0 }).max() else {
            return notTested("neither chat.titlePill nor chat navigation bar exists")
        }

        func readFirstRow() -> (row: (id: String, minY: CGFloat)?, hasOlder: Bool) {
            var root = try? snapshot()
            if root == nil {
                pause(0.25)
                root = try? snapshot()
            }
            guard let root else { return (nil, false) }
            var best: (id: String, minY: CGFloat)?
            var hasOlder = false
            func walk(_ node: any XCUIElementSnapshot) {
                if node.elementType == .keyboard { return }
                let id = node.identifier, r = node.frame
                if id.hasPrefix("thread.row.") || id == "thread.older", !r.isEmpty, r.intersects(winFrame) {
                    if id == "thread.older" { hasOlder = true }
                    if let current = best {
                        if r.minY < current.minY || (r.minY == current.minY && id < current.id) { best = (id, r.minY) }
                    } else {
                        best = (id, r.minY)
                    }
                }
                for child in node.children { walk(child) }
            }
            walk(root)
            return (best, hasOlder)
        }

        var restRead = readFirstRow()
        if restRead.row == nil {
            let deadline = Date().addingTimeInterval(3.0)
            while restRead.row == nil && Date() < deadline {
                pause(0.25)
                restRead = readFirstRow()
            }
        }
        guard let restRow = restRead.row else {
            return notTested("no on-screen thread.row.* or thread.older element at rest")
        }

        // Offsets in the window, not the screen: on its side the window is turned against the screen.
        let nx = min(0.88, max(0.12, (chatX - winFrame.minX) / winFrame.width))
        let chromeNormY = max(0, min(0.65, (chromeBottom - winFrame.minY) / winFrame.height))
        let nyStart = max(0.28, chromeNormY + 0.12)
        let nyEnd = min(0.80, max(nyStart + 0.34, 0.76))
        let dragStart = win.coordinate(withNormalizedOffset: CGVector(dx: nx, dy: nyStart))
        let dragEnd = win.coordinate(withNormalizedOffset: CGVector(dx: nx, dy: nyEnd))
        let transcriptScroll = scrollViews.allElementsBoundByIndex.first { sv in
            guard sv.exists else { return false }
            let f = sv.frame
            return !f.isEmpty && f.minX <= chatX && f.maxX >= chatX && f.height > 180
        }

        // A thread that starts past its first message (on its side, or closed) has to move to reach its top.
        let requiresScroll = beside || (restRow.id != "thread.row.user" && !restRead.hasOlder)
        var currentRow = restRow
        var hasOlderAtTop = restRead.hasOlder
        var swipes = 0
        var everMoved = false
        var reachedTop = false

        for step in 1...10 {
            if step % 2 == 0, !everMoved, let transcriptScroll {
                transcriptScroll.swipeDown()
            } else {
                dragStart.press(forDuration: 0.05, thenDragTo: dragEnd)
            }
            swipes = step
            pause(0.8)
            var nextRead = readFirstRow()
            if nextRead.row == nil {
                pause(0.25)
                nextRead = readFirstRow()
            }
            guard let nextRow = nextRead.row else {
                return notTested("no on-screen thread.row.* or thread.older element after swipe \(step)")
            }
            hasOlderAtTop = nextRead.hasOlder
            if nextRow.id != currentRow.id || abs(nextRow.minY - currentRow.minY) > 0.5 {
                everMoved = true
            } else if !requiresScroll || everMoved {
                currentRow = nextRow
                reachedTop = true
                break
            }
            currentRow = nextRow
        }

        if requiresScroll && !everMoved {
            return notTested("swipe gestures did not scroll thread from \(restRow.id) minY \(fmt(restRow.minY))")
        }
        guard reachedTop else {
            return notTested("top not reached within \(swipes) swipes (last \(currentRow.id) minY \(fmt(currentRow.minY)))")
        }

        print("\(log) ROWTOP \(pose) | chrome bottom \(fmt(chromeBottom)) (pill \(hasPill), navbar \(navigationBars.firstMatch.exists) counted \(hasNavbar)) | at rest \(restRow.id) minY \(fmt(restRow.minY)) | at top \(currentRow.id) minY \(fmt(currentRow.minY)) | swipes \(swipes) | moved \(everMoved) | older \(hasOlderAtTop)")
        XCTAssertGreaterThanOrEqual(
            currentRow.minY,
            chromeBottom - 0.5,
            "ROWTOP \(pose): first row '\(currentRow.id)' at top minY \(fmt(currentRow.minY)) is more than 0.5 pt above chrome bottom \(fmt(chromeBottom))",
            file: file,
            line: line
        )
    }
}
