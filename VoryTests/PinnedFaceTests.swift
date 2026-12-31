#if os(iOS)
import SwiftUI
import Testing
import UIKit
@testable import Vory
@testable import VoryCore

/// A pinned face lies in a view of UIKit, and the list measures an empty room in its place. The two have to be equally high, or a face is cut or hangs
/// over the next row.
@MainActor
@Suite(.serialized) struct PinnedFaceTests {
    /// At the accessibility sizes the pinned ones are rows.
    nonisolated static let sizes = DynamicTypeSize.allCases.filter { !$0.isAccessibilitySize }
    /// In scripts whose letters could stand higher in a line than ours.
    private let names = ["a bot with a name that has no room in one line", "ผู้ช่วย", "အကူအညီ", "مساعد", "مددگار", "རོགས་རམ།", "ជំនួយការ", "ຜູ້ຊ່ວຍ", "सहायक", "সহায়ক", "సహాయకుడు",
                         "സഹായി", "සහායක", "ረዳት", "עוזר", "助手", "비서", "Trợ lý ẨỄ", "🤖", "🤖 gizmo", "👩‍👩‍👧‍👦"]

    private func height(_ view: some View, _ size: DynamicTypeSize) -> Double {
        let host = UIHostingController(rootView: view.environment(\.dynamicTypeSize, size).withAppModel())
        host.safeAreaRegions = []
        return host.sizeThatFits(in: CGSize(width: 110, height: 2000)).height
    }

    /// One room for all names: so the list of faces needn't be measured anew when a bot is renamed.
    @Test(arguments: Self.sizes) func aFacesRoomIsAsHighAsTheFace(size: DynamicTypeSize) throws {
        let p = try TwoBots(), one = height(PinnedFace.room("gizmo"), size)
        #expect(one > 100, "a room of \(one) holds no face")
        for name in ["gizmo"] + names {
            let room = height(PinnedFace.room(name), size)
            #expect(abs(room - one) < 0.5, "\(name) needs a room of \(room), and gizmo one of \(one)")
            for state in [BotsKept.Doing.rest, .working, .needsYou] {
                let face = height(PinnedFace(entry: .bot(ProfileInfo(name: name)), runtime: p.rt, state: state), size)
                #expect(abs(face - room) < 0.5, "\(name): the face is \(face) high and its room \(room)")
            }
        }
    }

    @Test func theRoomGrowsWithTheTextSize() {
        let heights = Self.sizes.map { height(PinnedFace.room("gizmo"), $0) }
        #expect(heights == heights.sorted() && heights.first! < heights.last!, "\(heights)")
    }

    /// One window with a text size of its own, as wide as the list of the narrowest iPhone. Only one is shown at a time, so nothing ever covers it.
    private func shown(_ view: some View, _ size: UIContentSizeCategory) throws -> (window: UIWindow, host: UIHostingController<AnyView>) {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first, "NOT TESTED: no scene to show it in")
        let window = UIWindow(windowScene: scene), host = UIHostingController(rootView: AnyView(view.withAppModel()))
        host.safeAreaRegions = []
        host.view.backgroundColor = .white
        window.overrideUserInterfaceStyle = .light
        window.traitOverrides.preferredContentSizeCategory = size
        window.frame = CGRect(x: 0, y: 0, width: 343, height: 400)
        window.rootViewController = host
        window.isHidden = false
        return (window, host)
    }
    /// How wide and high the letters in a strip are, in points.
    private func letters(_ host: UIViewController, _ strip: CGRect) throws -> CGSize {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let picture = UIGraphicsImageRenderer(bounds: strip, format: format).image { _ in host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true) }
        let image = try #require(picture.cgImage), w = image.width, h = image.height
        var gray = [UInt8](repeating: 255, count: w * h)
        gray.withUnsafeMutableBytes { bytes in
            CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)?
                .draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        let dark = gray.indices.filter { gray[$0] < 128 }, columns = dark.map { $0 % w }, rows = dark.map { $0 / w }
        guard let left = columns.min(), let right = columns.max(), let top = rows.min(), let bottom = rows.max() else { return .zero }
        return CGSize(width: Double(right - left + 1) / 3, height: Double(bottom - top + 1) / 3)
    }

    /// A short name stands whole under its face in the narrowest columns: its letters are as wide and as high as those of the same words by themselves. A long
    /// name has to come out narrower, or the picture couldn't show a cut one.
    @Test(arguments: [UIContentSizeCategory.large, .extraExtraExtraLarge]) func aShortNameStandsWhole(size: UIContentSizeCategory) async throws {
        let p = try TwoBots()
        for (name, isLong) in [("a name that is far too long", true), ("sprout", false), ("gizmoy", false)] {
            let entry = BotsEntry.bot(ProfileInfo(name: name))
            let (first, alone) = try shown(Text(entry.name).font(.subheadline).foregroundStyle(.primary).fixedSize(), size)
            defer { first.rootViewController = nil; first.isHidden = true }
            try await Task.sleep(for: .milliseconds(500))
            let words = try letters(alone, alone.view.bounds)
            try #require(words.width > 10 && words.width < 340, "NOT TESTED: the words of \(name) aren't whole in their own window: \(words)")
            first.isHidden = true
            let faces = PinnedFaces(entries: [entry], runtime: p.rt, state: { _ in .rest }, chosen: nil, opening: { _ in false }, open: { _ in }, menu: { _ in [] })
            let (second, host) = try shown(faces, size)
            defer { second.rootViewController = nil; second.isHidden = true }
            try await Task.sleep(for: .milliseconds(800))
            // The face stands in the middle of the window, in one of three columns. Under it and its gap is the name's line.
            let high = host.sizeThatFits(in: CGSize(width: 343, height: 2000)).height
            let under = try letters(host, CGRect(x: host.view.bounds.midX - 54.5, y: (host.view.bounds.midY + high / 2 - (high - 100)).rounded(), width: 109, height: (high - 100).rounded()))
            if isLong {
                try #require(under.width > 10 && under.width < words.width - 10, "NOT TESTED: the long name isn't cut: \(under), and \(words) by itself")
            } else {
                #expect(abs(under.width - words.width) < 1 && abs(under.height - words.height) < 1, "\(name) is \(under) under its face, and \(words) by itself")
            }
        }
    }

    /// Another text size while the faces are in view, as Control Center gives it: the names look like those of faces that are made at that size, and as
    /// before when the old size is back. Read off as a picture of the names' strip alone, because the face over it blinks.
    @Test func aNewTextSizeCountsWhileTheFacesAreInView() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first, "NOT TESTED: no scene to show them in")
        let p = try TwoBots()
        var windows: [UIWindow] = []
        defer { for window in windows { window.rootViewController = nil; window.isHidden = true } }
        func show(_ size: UIContentSizeCategory) -> UIWindow {
            let faces = PinnedFaces(entries: [.bot(ProfileInfo(name: "sizetest"))], runtime: p.rt, state: { _ in .rest }, chosen: nil, opening: { _ in false }, open: { _ in }, menu: { _ in [] })
            let window = UIWindow(windowScene: scene), host = UIHostingController(rootView: AnyView(faces.withAppModel()))
            host.safeAreaRegions = []
            window.traitOverrides.preferredContentSizeCategory = size
            window.frame = CGRect(x: 0, y: 0, width: 360, height: 400)
            window.rootViewController = host
            window.isHidden = false
            windows.append(window)
            return window
        }
        /// The name's room is what the face's room has under the face and its gap, in the middle of the window.
        func words(_ window: UIWindow) throws -> Data {
            let host = try #require(window.rootViewController as? UIHostingController<AnyView>), all = host.view.bounds
            let high = host.sizeThatFits(in: CGSize(width: 360, height: 2000)).height
            let strip = CGRect(x: all.midX - 58, y: (all.midY + high / 2 - (high - 100)).rounded(), width: 116, height: (high - 100).rounded())
            return try #require(UIGraphicsImageRenderer(bounds: strip).image { _ in host.view.drawHierarchy(in: all, afterScreenUpdates: true) }.pngData())
        }
        func becomes(_ window: UIWindow, _ wanted: Data) async throws -> Bool {
            let end = Date().addingTimeInterval(3)
            while try words(window) != wanted { if Date() > end { return false }; try await Task.sleep(for: .milliseconds(50)) }
            return true
        }
        let live = show(.large), small = show(.large), large = show(.extraExtraExtraLarge)
        try await Task.sleep(for: .milliseconds(800))
        let smallWords = try words(small), largeWords = try words(large)
        try #require(smallWords != largeWords, "NOT TESTED: both sizes give one picture")
        try #require(try await becomes(live, smallWords), "NOT TESTED: two windows of one size don't give one picture")
        live.traitOverrides.preferredContentSizeCategory = .extraExtraExtraLarge
        #expect(try await becomes(live, largeWords), "a larger text size doesn't reach the names")
        live.traitOverrides.preferredContentSizeCategory = .large
        #expect(try await becomes(live, smallWords), "the old text size doesn't come back to the names")
    }

    /// What comes down to the faces from above their page, while nothing of the page itself changes.
    enum FromAbove: String, CaseIterable, Sendable { case darkMode, moreContrast, boldText }

    /// Dark mode, more contrast and bold text while the faces are in view: they look like faces that are made with it, and as before when it's taken back.
    /// Read off as a picture of what's under the face, because the face blinks: the name on the chosen one's ground, for the contrast also the lower half of
    /// the red "Needs you".
    @Test(arguments: FromAbove.allCases) func aChangeFromAboveCountsWhileTheFacesAreInView(change: FromAbove) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first, "NOT TESTED: no scene to show them in")
        let p = try TwoBots(), entry = BotsEntry.bot(ProfileInfo(name: "looktest"))
        var windows: [UIWindow] = []
        defer { for window in windows { window.rootViewController = nil; window.isHidden = true } }
        func set(_ isOn: Bool, _ window: UIWindow) {
            switch change {
            case .darkMode: window.traitOverrides.userInterfaceStyle = isOn ? .dark : .light
            case .moreContrast: window.traitOverrides.accessibilityContrast = isOn ? .high : .normal
            case .boldText: window.traitOverrides.legibilityWeight = isOn ? .bold : .regular
            }
        }
        func show(_ isOn: Bool) -> UIWindow {
            let faces = PinnedFaces(entries: [entry], runtime: p.rt, state: { _ in change == .moreContrast ? .needsYou : .rest }, chosen: entry.id, opening: { _ in false },
                                    open: { _ in }, menu: { _ in [] })
            let window = UIWindow(windowScene: scene), host = UIHostingController(rootView: AnyView(faces.withAppModel()))
            host.safeAreaRegions = []
            window.traitOverrides.preferredContentSizeCategory = .large
            set(isOn, window)
            window.frame = CGRect(x: 0, y: 0, width: 360, height: 400)
            window.rootViewController = host
            window.isHidden = false
            windows.append(window)
            return window
        }
        func picture(_ window: UIWindow) throws -> Data {
            let host = try #require(window.rootViewController as? UIHostingController<AnyView>), all = host.view.bounds
            let high = host.sizeThatFits(in: CGSize(width: 360, height: 2000)).height, from: CGFloat = change == .moreContrast ? 90 : 100
            let strip = CGRect(x: all.midX - 58, y: (all.midY + high / 2 - (high - from)).rounded(), width: 116, height: (high - from).rounded())
            return try #require(UIGraphicsImageRenderer(bounds: strip).image { _ in host.view.drawHierarchy(in: all, afterScreenUpdates: true) }.pngData())
        }
        func becomes(_ window: UIWindow, _ wanted: Data) async throws -> Bool {
            let end = Date().addingTimeInterval(3)
            while try picture(window) != wanted { if Date() > end { return false }; try await Task.sleep(for: .milliseconds(50)) }
            return true
        }
        // The one that changes comes last, so nothing lies over it.
        let without = show(false), with = show(true), live = show(false)
        try await Task.sleep(for: .milliseconds(800))
        let before = try picture(without), after = try picture(with)
        try #require(before != after, "NOT TESTED: \(change.rawValue): it changes nothing in a face's picture")
        try #require(try await becomes(live, before), "NOT TESTED: \(change.rawValue): two windows that are alike don't give one picture")
        set(true, live)
        let reached = try await becomes(live, after), asBefore = try picture(live) == before
        #expect(reached, "\(change.rawValue) doesn't reach the faces; their picture is \(asBefore ? "the old one" : "neither the old nor the new one")")
        set(false, live)
        #expect(try await becomes(live, before), "\(change.rawValue): the faces aren't as before once it's taken back")
    }

    /// A name given while the faces are in view, with nothing else that draws them again. The words under the face are read off as a picture of their strip
    /// alone, because the face over it blinks. Outside the demo, whose names aren't kept.
    @Test func aNewNameIsShownAtOnce() async throws {
        try #require(!DemoLooks.isOn, "NOT TESTED: the demo's names are in memory only")
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first, "NOT TESTED: no scene to show them in")
        let bot = ProfileInfo(name: "nametest"), p = try TwoBots(), window = UIWindow(windowScene: scene)
        let d = UserDefaults.standard, before = d.string(forKey: BotNames.storageKey)
        d.removeObject(forKey: BotNames.storageKey)
        defer {
            window.rootViewController = nil
            window.isHidden = true
            if let before { d.set(before, forKey: BotNames.storageKey) } else { d.removeObject(forKey: BotNames.storageKey) }
        }
        let faces = PinnedFaces(entries: [.bot(bot)], runtime: p.rt, state: { _ in .rest }, chosen: nil, opening: { _ in false }, open: { _ in }, menu: { _ in [] })
        let host = UIHostingController(rootView: faces.environment(\.dynamicTypeSize, .large).withAppModel())
        host.safeAreaRegions = []
        window.frame = CGRect(x: 0, y: 0, width: 360, height: 400)
        window.rootViewController = host
        window.isHidden = false
        try await Task.sleep(for: .milliseconds(500))

        func words() -> Data? {
            let all = host.view.bounds, high = host.sizeThatFits(in: CGSize(width: 360, height: 2000)).height
            // The face stands in the middle of the window, the name in its lowest 18 points.
            let strip = CGRect(x: all.midX - 58, y: (all.midY + high / 2 - 18).rounded(), width: 116, height: 18)
            return UIGraphicsImageRenderer(bounds: strip).image { _ in host.view.drawHierarchy(in: all, afterScreenUpdates: true) }.pngData()
        }
        let was = try #require(words(), "NOT TESTED: no picture of the name")
        for _ in 0..<5 {
            try await Task.sleep(for: .milliseconds(300))
            try #require(words() == was, "NOT TESTED: the strip changes by itself")
        }
        BotNames.set(displayName: "Scribe", title: nil, for: bot.name)
        try #require(bot.label == "Scribe", "NOT TESTED: the name wasn't kept: '\(bot.label)'")
        var end = Date().addingTimeInterval(3)
        while words() == was, Date() < end { try await Task.sleep(for: .milliseconds(20)) }
        #expect(words() != was, "the face still shows the old name")
        // The old name again: the first picture has to come back, so the change was the name's.
        BotNames.set(displayName: nil, title: nil, for: bot.name)
        end = Date().addingTimeInterval(3)
        while words() != was, Date() < end { try await Task.sleep(for: .milliseconds(20)) }
        #expect(words() == was, "the old name doesn't come back, so something else was drawn")
    }
}
#endif
