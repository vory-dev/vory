import PhotosUI
import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// What stands in for a bot: its initial in a coloured circle, a photo the user picked, or one of
/// the animated Vory avatars. Stored per profile in UserDefaults (`botAvatars`, `{profile: raw}`)
/// with photos under Application Support/BotAvatars; both stay on this device.
enum BotAvatarChoice: Equatable {
    case photo
    /// `glass`: the Liquid Glass finish (beta), stored as a fourth part of the raw string.
    case studio(shape: String, eyes: String, glass: Bool = false)
    /// Older stored values ("initial", "animated:<style>"); they draw as a studio bot.
    case legacy(String)

    var raw: String {
        switch self {
        case .photo: return "photo"
        case .studio(let shape, let eyes, let glass): return "studio:\(shape):\(eyes)" + (glass ? ":glass" : "")
        case .legacy(let r): return r
        }
    }

    init(raw: String) {
        if raw == "photo" { self = .photo; return }
        let spec = BotLookSpec.from(choice: raw, hex: "")
        if raw.hasPrefix("studio:") { self = .studio(shape: spec.shape, eyes: spec.eyes, glass: spec.isGlass) }
        else if raw.isEmpty || raw == "initial" { self = .studio(shape: BotLookSpec.defaultShape, eyes: BotLookSpec.defaultEyes) }
        else { self = .legacy(raw) }
    }

    /// The look this choice draws, for a given colour.
    func spec(hex: String) -> BotLookSpec { BotLookSpec.from(choice: raw, hex: hex) }
    static let `default` = BotAvatarChoice.studio(shape: BotLookSpec.defaultShape, eyes: BotLookSpec.defaultEyes)

    var isGlass: Bool { if case .studio(_, _, let g) = self { return g } else { return false } }
}

enum BotAvatarStore {
    static let storageKey = "botAvatars"
    /// NSCache is thread-safe; the wrapper just says so to the compiler.
    private struct Cache: @unchecked Sendable { let store = NSCache<NSString, UIImage>() }
    private static let cache = Cache()
    private static var photoCache: NSCache<NSString, UIImage> { cache.store }

    /// Moves on whenever a photo is written, removed or moved, so a face drawn from the old one is not
    /// shown again (BotAvatarImage keeps its faces across the background, by look).
    private final class Generation: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        var value: Int { lock.lock(); defer { lock.unlock() }; return n }
        func bump() { lock.lock(); n += 1; lock.unlock() }
    }
    private static let photoGen = Generation()
    static var photoGeneration: Int { photoGen.value }

    static func stored() -> [String: String] {
        BotLookMaps.map(UserDefaults.standard.string(forKey: storageKey))
    }

    @MainActor static func save(_ map: [String: String]) {
        if let data = try? JSONEncoder().encode(map), let s = String(data: data, encoding: .utf8) {
            UserDefaults.standard.set(s, forKey: storageKey)
        }
        BotLooksMirror.mirror()
    }

    /// A bot's avatar on a gateway (#573: the gateway in use unless one is named): its own, else the one from before.
    static func choice(for profile: String, overrides: [String: String]? = nil, gateway: UUID? = BotLookGateway.current) -> BotAvatarChoice {
        // The demo's bots wear the demo's looks while it runs (`DemoLooks`), whatever is stored.
        if let demo = DemoLooks.avatar(for: profile) { return BotAvatarChoice(raw: effective(demo)) }
        return BotAvatarChoice(raw: effective(BotLookGateway.value(in: overrides ?? stored(), for: profile, gateway: gateway) ?? ""))
    }

    /// Settings › Bots › "Liquid Glass for all bots": every studio bot draws as glass, whatever
    /// its own switch says.
    static let glassAllKey = "bots.glassAll"
    static var glassAll: Bool { UserDefaults.standard.bool(forKey: glassAllKey) }

    /// The raw choice with the all-bots glass setting applied.
    static func effective(_ raw: String, glassAll: Bool = glassAll) -> String {
        guard glassAll else { return raw }
        let c = BotAvatarChoice(raw: raw)
        if case .studio(let shape, let eyes, _) = c { return BotAvatarChoice.studio(shape: shape, eyes: eyes, glass: true).raw }
        return raw
    }
    /// A pick as it's drawn, the all-bots setting included. What's kept for the bot stays the pick itself.
    static func drawn(_ choice: BotAvatarChoice, glassAll: Bool = glassAll) -> BotAvatarChoice {
        BotAvatarChoice(raw: effective(choice.raw, glassAll: glassAll))
    }

    /// `gateway`: the one the bot is on (the gateway in use unless one is named).
    @MainActor static func set(_ choice: BotAvatarChoice, for profile: String, gateway: UUID? = BotLookGateway.current) {
        // A look picked in the demo is the demo's only.
        if DemoLooks.keep(avatar: choice.raw, for: profile) { return }
        var map = stored()
        map[BotLookGateway.key(profile, gateway: gateway)] = choice.raw
        save(map)
    }

    #if DEBUG && os(macOS)
    /// #708: set by the Mac unit-test host's guard (VoryMacApp.checkTestHost) before anything reads a photo. The host's photos
    /// are in its run's own temporary folder: built unsigned it has no sandbox, and Application Support is then the one in the
    /// home folder. Never set in a normal launch.
    nonisolated(unsafe) static var photosForTestHost: URL?
    #endif

    /// Where the photos are kept.
    static var photoFolder: URL? {
        #if DEBUG && os(macOS)
        if let photosForTestHost { return photosForTestHost }
        #endif
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appending(path: "BotAvatars", directoryHint: .isDirectory)
    }

    /// A photo's file, by its key in the look maps: a bot's name, or "@<gateway>/<name>" for a gateway's own (#573).
    static func photoURL(forKey key: String) -> URL? {
        guard let dir = photoFolder else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = key.map { $0.isLetter || $0.isNumber ? String($0) : "_" }.joined()
        return dir.appending(path: "\(safe).jpg")
    }

    /// The photo a bot shows on the gateway in use: its own when its look is its own there, else the one from before.
    static func photoURL(for profile: String) -> URL? { photoURL(forKey: BotLookGateway.readKey(in: stored(), for: profile)) }

    /// A bot's photo, kept as its gateway's own (the gateway in use unless one is named).
    static func savePhoto(_ data: Data, for profile: String, gateway: UUID? = BotLookGateway.current) throws {
        try savePhoto(data, forKey: BotLookGateway.key(profile, gateway: gateway))
    }

    /// Keeps a photo picked for a bot of `gateway`, which can take a while to come. False, and nothing is kept, when another
    /// gateway or the demo is in use by then: the page it was picked on has closed (#933).
    static func keepPicked(_ data: Data, for profile: String, gateway: UUID?) throws -> Bool {
        guard BotLookGateway.current == gateway else { return false }
        try savePhoto(data, for: profile, gateway: gateway)
        return true
    }

    /// Downscales to 320 px and writes a JPEG; the same key's cached image is dropped.
    static func savePhoto(_ data: Data, forKey key: String) throws { try write(squared(data), forKey: key) }

    /// A picked photo as it's kept: a JPEG, 320 px square.
    static func squared(_ data: Data) throws -> Data {
        guard let image = UIImage(data: data) else { throw CocoaError(.fileWriteUnknown) }
        let side: CGFloat = 320
        let scale = max(side / image.size.width, side / image.size.height)
        let target = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side))
        let squared = renderer.image { _ in
            image.draw(in: CGRect(x: (side - target.width) / 2, y: (side - target.height) / 2, width: target.width, height: target.height))
        }
        guard let jpeg = squared.jpegData(compressionQuality: 0.85) else { throw CocoaError(.fileWriteUnknown) }
        return jpeg
    }

    /// Keeps a photo that's squared already.
    static func write(_ jpeg: Data, forKey key: String) throws {
        guard let url = photoURL(forKey: key) else { throw CocoaError(.fileWriteUnknown) }
        try jpeg.write(to: url, options: .atomic)
        photoCache.removeObject(forKey: key as NSString)
        photoGen.bump()
    }

    /// The photo a bot shows on the gateway in use (see `photoURL(for:)`).
    static func photo(for profile: String) -> UIImage? { photo(forKey: BotLookGateway.readKey(in: stored(), for: profile)) }

    static func photo(forKey key: String) -> UIImage? {
        if let cached = photoCache.object(forKey: key as NSString) { return cached }
        guard let url = photoURL(forKey: key), let data = try? Data(contentsOf: url), let image = UIImage(data: data) else { return nil }
        photoCache.setObject(image, forKey: key as NSString)
        return image
    }

    /// Every bot's photo, for a full reset.
    static func removeAllPhotos() {
        if let dir = photoURL(forKey: "x")?.deletingLastPathComponent() { try? FileManager.default.removeItem(at: dir) }
        photoCache.removeAllObjects()
        photoGen.bump()
    }

    /// A bot's own photo on its gateway (the one in use unless one is named) goes; one from before, which other gateways may
    /// show, stays.
    static func removePhoto(for profile: String, gateway: UUID? = BotLookGateway.current) {
        let key = BotLookGateway.key(profile, gateway: gateway)
        if let url = photoURL(forKey: key) { try? FileManager.default.removeItem(at: url) }
        photoCache.removeObject(forKey: key as NSString)
        photoGen.bump()
    }

    /// A renamed bot's photo follows it (#315): the file at `fromKey` goes to `toKey`, both caches are dropped. With
    /// `keep`, it's copied, not moved: a photo from before, which other gateways may still show (#573).
    static func movePhoto(fromKey: String, toKey: String, keep: Bool = false) {
        guard let from = photoURL(forKey: fromKey), let to = photoURL(forKey: toKey), from != to,
              FileManager.default.fileExists(atPath: from.path) else { return }
        try? FileManager.default.removeItem(at: to)
        if keep { try? FileManager.default.copyItem(at: from, to: to) } else { try? FileManager.default.moveItem(at: from, to: to) }
        photoCache.removeObject(forKey: fromKey as NSString)
        photoCache.removeObject(forKey: toKey as NSString)
        photoGen.bump()
    }
}

/// The Creator Studio: pick the bot's body, its eyes and its colour, and watch it come alive.
struct CreatorStudio: View {
    @Environment(\.colorScheme) private var colorScheme
    var profile: String
    /// The bot's gateway: what is picked here is kept for its bot, and never for one of the same name on another (#933).
    let gateway: UUID?
    @Binding var choice: BotAvatarChoice
    /// For a bot that isn't made yet: its color and photo are kept here, and nowhere else (#943).
    var draft: Binding<BotLookDraft>? = nil
    @AppStorage(BotColors.storageKey) private var colorsRaw = ""
    @State private var custom: Color = .accentColor
    @State private var photoItem: PhotosPickerItem?
    @State private var photoError: String?
    @State private var photoVersion = 0
    /// Counts the looks picked, so that a photo that comes late doesn't take the place of a later pick.
    @State private var picks = 0
    @State private var tab: StudioTab = .body
    @AppStorage(BotAvatarStore.glassAllKey) private var glassAll = false

    enum StudioTab: String, CaseIterable { case body, eyes, colour }

    private var hex: String { draft?.wrappedValue.hex(for: profile) ?? BotColors.hex(for: profile, gateway: gateway) }
    private var current: BotLookSpec { choice.spec(hex: hex) }
    private var shape: String { current.shape }
    private var eyes: String { current.eyes }
    private var glass: Bool { current.isGlass }
    /// The look as the bot will show it, under "Liquid Glass for all bots" too. Only for the faces: `glass` is what's picked.
    private var drawn: BotLookSpec { BotAvatarStore.drawn(choice, glassAll: glassAll).spec(hex: hex) }

    var body: some View {
        VStack(spacing: 14) {
            Picker("", selection: $tab) {
                Label("Body", systemImage: "circle.hexagongrid.fill").tag(StudioTab.body)
                Label("Eyes", systemImage: "eyes").tag(StudioTab.eyes)
                Label("Color", systemImage: "paintpalette.fill").tag(StudioTab.colour)
            }
            .pickerStyle(.segmented)
            .labelStyle(.iconOnly)
            switch tab {
            case .body:
                grid(BotLookSpec.shapes, selected: shape, name: BotLookSpec.name(ofShape:)) { s in
                    tile(BotLookSpec(shape: s, eyes: eyes, hex: hex, finish: drawn.finish), live: shape == s)
                } pick: { choose(.studio(shape: $0, eyes: eyes, glass: glass)) }
                photoRow
            case .eyes:
                grid(BotLookSpec.eyeStyles, selected: eyes, name: BotLookSpec.name(ofEyes:)) { e in
                    tile(BotLookSpec(shape: shape, eyes: e, hex: hex, finish: drawn.finish), live: eyes == e)
                } pick: { choose(.studio(shape: shape, eyes: $0, glass: glass)) }
            case .colour:
                colourRow
            }
            glassRow
            HStack {
                Button("Reset to default") {
                    choose(.default)
                    if let draft { draft.wrappedValue = BotLookDraft(); return }
                    BotColors.reset(for: profile, gateway: gateway)
                    colorsRaw = String(data: (try? JSONEncoder().encode(BotColors.stored())) ?? Data(), encoding: .utf8) ?? ""
                }
                .font(.subheadline)
                .buttonStyle(.borderless)
                Spacer()
                if let photoError { Text(photoError).font(.caption).foregroundStyle(.red) }
            }
        }
        .padding(.vertical, 6)
        .animation(.snappy, value: tab)
        .onAppear { custom = Color(hex: hex) ?? .accentColor }
    }

    /// A tile's face: the picked one lives and moves, the others are cached stills. Eighteen
    /// live faces (a canvas, a shadow pass and a timeline each) made the Look tab scroll in
    /// jerks (2026-10-11: "load only when clicked on").
    @ViewBuilder private func tile(_ spec: BotLookSpec, live: Bool) -> some View {
        if live {
            BotFaceView(spec: spec, size: 58, active: true)
        } else {
            Image(uiImage: BotAvatarImage.cached(spec: spec, size: 58, scheme: colorScheme))
                .resizable().frame(width: 58, height: 58)
        }
    }

    private func grid<V: View>(_ ids: [String], selected: String, name: @escaping (String) -> String, @ViewBuilder preview: @escaping (String) -> V, pick: @escaping (String) -> Void) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 12) {
            ForEach(ids, id: \.self) { id in
                Button { pick(id) } label: {
                    VStack(spacing: 6) {
                        // The face carries its own tap (the small turn); here the tap is the pick,
                        // so the face is not a hit target and the button gets it.
                        preview(id)
                            .allowsHitTesting(false)
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(.tertiarySystemFill).opacity(selected == id ? 1 : 0)))
                            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(selected == id ? Color.vory : .clear, lineWidth: 2))
                        Text(name(id)).font(.caption2).foregroundStyle(selected == id ? .primary : .secondary)
                    }
                    // The face is not hit-testable (above), which would leave a hole in the button
                    // exactly where people tap; the whole tile is the target.
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var colourRow: some View {
        let swatches = BotColors.palette + ["#FFFFFF", "#8E8E93", "#A2845E"]
        return VStack(spacing: 12) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 7), spacing: 12) {
                ForEach(swatches, id: \.self) { h in
                    Button { setColour(h) } label: {
                        Circle().fill(Color(hex: h) ?? .gray)
                            .frame(width: 34, height: 34)
                            // A hairline so the white swatch shows on a white card.
                            .overlay(Circle().stroke(Color.primary.opacity(0.18), lineWidth: 1))
                            .overlay(Circle().stroke(Color.primary.opacity(hex.uppercased() == h.uppercased() ? 0.9 : 0), lineWidth: 2.5).padding(-4))
                    }
                    .buttonStyle(.plain)
                }
                ColorPicker("", selection: $custom, supportsOpacity: false)
                    .labelsHidden()
                    .frame(width: 34, height: 34)
                    .onChange(of: custom) { _, c in
                        // The color set as the row appears again isn't a pick: a draft without one goes by the name.
                        if draft != nil, c.hexString.uppercased() == hex.uppercased() { return }
                        setColour(c.hexString)
                    }
            }
            HStack(spacing: 14) {
                BotFaceView(spec: drawn, size: 44, active: true)
                Text("Color, body and eyes are used everywhere this bot appears: chats, the Island, notifications.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// Beta: the bot as Liquid Glass, like the app icon. Real glass in the app; the Island and
    /// notifications get a painted version of it.
    private var glassRow: some View {
        Toggle(isOn: Binding(get: { glass || glassAll }, set: { choose(.studio(shape: shape, eyes: eyes, glass: $0)) })) {
            HStack(spacing: 10) {
                BotFaceView(spec: BotLookSpec(shape: shape, eyes: eyes, hex: hex, finish: "glass"), size: 30, active: false)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text("Liquid Glass").font(.subheadline)
                        Text("BETA").font(.caption2.weight(.bold)).padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().fill(Color.vory.opacity(0.15))).foregroundStyle(Color.vory)
                    }
                    Text(glassAll ? "On for every bot in \(SettingsPage.bots.path)." : "The bot as a piece of glass, like the app icon.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .disabled(choice == .photo || glassAll)
        .accessibilityIdentifier("studio.glass")
    }

    private var photoRow: some View {
        HStack {
            PhotosPicker(selection: $photoItem, matching: .images) {
                Label(choice == .photo ? "Change photo" : "Use a photo instead", systemImage: "photo")
                    .font(.subheadline)
            }
            .buttonStyle(.plain).foregroundStyle(.tint)
            Spacer()
            if choice == .photo {
                Button("Back to the bot") {
                    if let draft { draft.wrappedValue.photo = nil } else { BotAvatarStore.removePhoto(for: profile, gateway: gateway) }
                    choose(.studio(shape: shape, eyes: eyes, glass: glass))
                }
                    .font(.subheadline)
                    .buttonStyle(.borderless)
            }
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            picks += 1
            let mine = picks
            Task {
                // Cleared for the same photo to be picked again, unless another one is loading by now.
                defer { if mine == picks { photoItem = nil } }
                do {
                    let loaded = try await item.loadTransferable(type: Data.self)
                    guard mine == picks, let data = loaded else { return }
                    if let draft {
                        draft.wrappedValue.photo = try BotAvatarStore.squared(data)
                    } else {
                        guard try BotAvatarStore.keepPicked(data, for: profile, gateway: gateway) else { return }
                    }
                    photoVersion += 1
                    photoError = nil
                    choice = .photo
                } catch { if mine == picks { photoError = error.localizedDescription } }
            }
        }
    }

    /// A look picked by hand: a photo that is still loading is dropped for it. A color isn't one of these, it goes with any look.
    private func choose(_ look: BotAvatarChoice) {
        picks += 1
        photoItem = nil
        choice = look
    }

    private func setColour(_ h: String) {
        if let draft { draft.wrappedValue.color = h; return }
        BotColors.set(hex: h, for: profile, gateway: gateway)
        colorsRaw = String(data: (try? JSONEncoder().encode(BotColors.stored())) ?? Data(), encoding: .utf8) ?? ""
    }
}
