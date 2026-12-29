import Foundation

/// The context fill this device last read from the gateway for a chat, kept so a reopened chat draws "about" that
/// figure before the gateway gives one again. With it, the model it was read under and the compressions Hermes had
/// counted then: a later read with more compressions, or another model, makes it out of date.
public struct RememberedFill: Codable, Equatable, Sendable {
    public var percent: Int
    public var used: Int
    public var maximum: Int
    public var model: String?
    public var compressions: Int?

    public init(percent: Int, used: Int, maximum: Int, model: String? = nil, compressions: Int? = nil) {
        self.percent = percent; self.used = used; self.maximum = maximum; self.model = model; self.compressions = compressions
    }
}

/// The last transcript this device saw for a session, so reopening a chat draws instantly while
/// the live `session.resume` runs. One JSON file per session under Caches; capped at 200 rows.
public enum TranscriptCache {
    static let cap = 200
    /// Encoding and writing happen here, in order, off the main thread: a save came with every
    /// finished reply and every snapshot, and a long chat's 200 rows took the main thread's time
    /// when the app came back and re-read its chats.
    private static let writer = DispatchQueue(label: "dev.vory.transcript-cache", qos: .utility)

    /// Tests only: the cache's root for the task that sets it, in place of Caches/transcripts. A task-local, so a test's
    /// folder never reaches another test or the app.
    @TaskLocal static var testRoot: URL?

    /// The cache's root: Caches/transcripts, or the test's own folder.
    static func root() -> URL? {
        if let testRoot { return testRoot }
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appending(path: "transcripts", directoryHint: .isDirectory)
    }

    /// One gateway's folder.
    private static func folder(connection: UUID) -> URL? {
        root()?.appending(path: connection.uuidString, directoryHint: .isDirectory)
    }

    /// Where the session's file goes. Asking makes nothing: the folder is made by a save (#493: a read made a folder
    /// named after the gateway, the demo's too).
    static func url(connection: UUID, storedID: String) -> URL? {
        guard !storedID.isEmpty, let dir = folder(connection: connection) else { return nil }
        let safe = storedID.replacingOccurrences(of: "/", with: "_")
        return dir.appending(path: "\(safe).json")
    }

    public static func load(connection: UUID, storedID: String) -> [TranscriptMessage]? {
        guard let u = url(connection: connection, storedID: storedID), let data = try? Data(contentsOf: u) else { return nil }
        return try? JSONDecoder().decode([TranscriptMessage].self, from: data)
    }

    public static func save(_ items: [TranscriptItem], connection: UUID, storedID: String) {
        guard let u = url(connection: connection, storedID: storedID) else { return }
        let rows = items.suffix(cap).compactMap { item -> TranscriptMessage? in
            let ts = item.timestamp.timeIntervalSince1970
            switch item.kind {
            case .user(let t, _): return TranscriptMessage(role: "user", text: t, timestamp: ts, rowId: item.rowID)
            // A step that only thought keeps its card, marked as asking for tools: reloaded, its
            // reasoning is never taken for the turn's answer (`TranscriptItem.promotedAnswer`).
            case .assistant(let t, let r, _) where item.isThinkingOnly:
                return TranscriptMessage(role: "assistant", text: t, timestamp: ts, rowId: item.rowID, reasoning: r, finishReason: "tool_calls", hasToolCalls: true)
            case .assistant(let t, let r, _): return t.isEmpty ? nil : TranscriptMessage(role: "assistant", text: t, timestamp: ts, rowId: item.rowID, reasoning: r)
            case .tool(let a): return TranscriptMessage(role: "tool", text: a.resultText, timestamp: ts, rowId: item.rowID, name: a.name, context: a.context)
            case .system(let t, _): return TranscriptMessage(role: "system", text: t, timestamp: ts, rowId: item.rowID)
            case .steer(let t, _): return TranscriptMessage(role: "user", text: t, timestamp: ts, rowId: item.rowID)
            case .error, .subagent: return nil
            }
        }
        writer.async {
            try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(rows) { try? data.write(to: u, options: .atomic) }
        }
    }

    /// The session's last known settings (its model above all), kept beside the transcript so a
    /// chat reopens with its model's name on the chip, not "Model" until the attach answers.
    static func infoURL(connection: UUID, storedID: String) -> URL? {
        url(connection: connection, storedID: storedID)?.deletingPathExtension().appendingPathExtension("info.json")
    }

    public static func loadInfo(connection: UUID, storedID: String) -> SessionLiveInfo? {
        guard let u = infoURL(connection: connection, storedID: storedID), let data = try? Data(contentsOf: u) else { return nil }
        return try? JSONDecoder().decode(SessionLiveInfo.self, from: data)
    }

    public static func saveInfo(_ info: SessionLiveInfo, connection: UUID, storedID: String) {
        guard let u = infoURL(connection: connection, storedID: storedID) else { return }
        writer.async {
            try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(info) { try? data.write(to: u, options: .atomic) }
        }
    }

    /// The session's last read context fill, beside its info: one entry per bot, so two bots' chats with the same
    /// stored id on one gateway never share a figure.
    static func fillURL(connection: UUID, storedID: String) -> URL? {
        url(connection: connection, storedID: storedID)?.deletingPathExtension().appendingPathExtension("fill.json")
    }

    /// The bot part of a fill's key: the profile, with no profile the default bot's, "default", as Hermes names it.
    public static func fillBot(_ profile: String?) -> String {
        (profile?.isEmpty == false ? profile : nil) ?? "default"
    }

    /// Every bot's entry for the session, or nil when nothing is kept.
    public static func loadFill(connection: UUID, storedID: String) -> [String: RememberedFill]? {
        guard let u = fillURL(connection: connection, storedID: storedID), let data = try? Data(contentsOf: u) else { return nil }
        return try? JSONDecoder().decode([String: RememberedFill].self, from: data)
    }

    /// One bot's entry for the session.
    public static func loadFill(connection: UUID, storedID: String, bot: String?) -> RememberedFill? {
        loadFill(connection: connection, storedID: storedID)?[fillBot(bot)]
    }

    /// Keeps one bot's entry for the session, or with nil takes it away (the file goes with the last entry). Read and
    /// written behind the other saves, so two saves in a row never lose one another's entry.
    public static func saveFill(_ fill: RememberedFill?, connection: UUID, storedID: String, bot: String?) {
        guard let u = fillURL(connection: connection, storedID: storedID) else { return }
        let key = fillBot(bot)
        writer.async {
            var all = (try? Data(contentsOf: u)).flatMap { try? JSONDecoder().decode([String: RememberedFill].self, from: $0) } ?? [:]
            all[key] = fill
            if all.isEmpty { try? FileManager.default.removeItem(at: u); return }
            try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(all) { try? data.write(to: u, options: .atomic) }
        }
    }

    /// What the list of bots had last on a gateway (`BotsKept`), beside its chats' copies, so that it goes with them.
    static func botsURL(connection: UUID) -> URL? { folder(connection: connection)?.appending(path: "bots.json") }

    static func loadBots(connection: UUID) -> BotsKept.File? {
        guard let u = botsURL(connection: connection), let data = try? Data(contentsOf: u) else { return nil }
        return try? JSONDecoder().decode(BotsKept.File.self, from: data)
    }

    /// Written only where it says something else, or is gone since the chats' copies were cleared.
    static func saveBots(_ file: BotsKept.File, connection: UUID) {
        guard let u = botsURL(connection: connection) else { return }
        writer.async {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            guard let data = try? encoder.encode(file), (try? Data(contentsOf: u)) != data else { return }
            try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: u, options: .atomic)
        }
    }

    /// Waits for the saves already asked for (tests, and a clear that must come after them).
    public static func flush() { writer.sync {} }

    public static func clearAll() {
        guard let root = root() else { return }
        // After any save still on its way, which would otherwise put a file back.
        writer.sync { try? FileManager.default.removeItem(at: root) }
    }

    /// One gateway's cached chats, when the gateway is removed; other gateways' stay.
    public static func clear(connection: UUID) {
        guard let dir = folder(connection: connection) else { return }
        writer.sync { try? FileManager.default.removeItem(at: dir) }
    }

    /// One chat's cached files (its transcript, settings and context fill), when the chat is deleted.
    public static func remove(connection: UUID, storedID: String) {
        let files = [url(connection: connection, storedID: storedID),
                     infoURL(connection: connection, storedID: storedID),
                     fillURL(connection: connection, storedID: storedID)].compactMap { $0 }
        writer.sync { for f in files { try? FileManager.default.removeItem(at: f) } }
    }
}
