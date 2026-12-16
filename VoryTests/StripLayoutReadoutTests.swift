#if DEBUG && os(iOS)
import SwiftUI
import Testing
import UIKit
@testable import Vory

/// The readout the UI tests go by for the Chats split view's list column (`debug.striplayout`).
@Suite @MainActor struct StripLayoutReadoutTests {
    private func openUprightWindow() throws -> (window: UIWindow, host: UIViewController) {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 669, height: 951)
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        host.view.frame = window.bounds
        host.traitOverrides.horizontalSizeClass = .regular
        return (window, host)
    }

    @Test func itSaysTheDeviceAndTheListColumnWhileItShows() throws {
        let (window, host) = try openUprightWindow()
        defer { window.isHidden = true }
        #expect(StripItemsFinder.layoutReadout(in: window, isDuo: true) == "device|duo")
        #expect(StripItemsFinder.layoutReadout(in: window, isDuo: false) == "device|phone")

        let split = UISplitViewController(style: .doubleColumn)
        split.preferredDisplayMode = .oneBesideSecondary
        split.preferredSplitBehavior = .tile
        split.setViewController(UINavigationController(rootViewController: UIViewController()), for: .primary)
        split.setViewController(UINavigationController(rootViewController: UIViewController()), for: .secondary)
        host.addChild(split)
        split.view.frame = host.view.bounds
        host.view.addSubview(split.view)
        split.didMove(toParent: host)
        window.layoutIfNeeded()
        split.view.layoutIfNeeded()
        split.show(.primary)
        split.view.layoutIfNeeded()
        try #require(!split.isCollapsed)
        try #require(split.displayMode != .secondaryOnly)

        let lines = StripItemsFinder.layoutReadout(in: window, isDuo: true).split(separator: "\n").map(String.init)
        try #require(lines.count == 2)
        #expect(lines[0] == "device|duo")
        let fields = lines[1].split(separator: "|")
        try #require(fields.count == 2)
        #expect(fields[0] == "column list")
        #expect(fields[1].split(separator: ",").count == 4)
    }

    /// In the side strip's band, with a button's trait, it still isn't one of the strip's controls.
    @Test func theStripsFinderPassesItBy() throws {
        let (window, _) = try openUprightWindow()
        defer { window.isHidden = true }
        let readout = StripItemsFinder.StripLayoutReadoutView(frame: CGRect(x: 600, y: 175, width: 44, height: 44))
        readout.isDuo = true
        readout.accessibilityTraits = .button
        window.addSubview(readout)
        #expect(readout.accessibilityIdentifier == "debug.striplayout")
        #expect(!readout.isUserInteractionEnabled)
        let controls = StripItemsFinder.controls(in: window, window: window, safe: EdgeInsets(top: 0, leading: 0, bottom: 34, trailing: 84))
        #expect(!controls.contains { $0.id == "debug.striplayout" })
    }
}
#endif
