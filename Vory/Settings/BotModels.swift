import Foundation
import Observation
import VoryCore

/// What the Model page shows and saves: one bot's models, what the gateway said to the last pick, and the loads' own trouble.
/// The page is made anew for another bot (`BotPage`), and this with it.
@MainActor @Observable final class BotModels {
    /// What a model is picked for: the main one, or one of the auxiliary tasks.
    struct Row: Hashable { var scope: String; var task: String? }
    struct Pick { var row: Row; var provider: String; var model: String }

    private(set) var options: ModelOptionsResult?
    private(set) var auxiliary: JSONValue?
    private(set) var loadError: String?
    /// A pick the gateway refused. No load clears it, as it isn't about one; the next pick does.
    private(set) var refusal: String?
    /// The gateway wants a yes before it takes this pick.
    var confirm: (message: String, pick: Pick)?
    /// The providers are being asked for their lists, which takes 15 s or more.
    private(set) var refreshing = false
    private let loads = LatestLoad()
    /// How many picks each row has had.
    @ObservationIgnored private var picks: [Row: Int] = [:]

    /// `refresh`: the gateway asks every provider again. What a load before it brings is still shown meanwhile.
    func load(_ bot: PageBot?, refresh: Bool = false) async {
        guard let bot else { return }
        let turn = loads.next(overtaking: !refresh)
        // A load that isn't a refresh ends the one on its way.
        refreshing = refresh
        defer { if refresh, turn.isNewest { refreshing = false } }
        do {
            let answer: ModelOptionsResult = try await bot.runtime.api.get("/api/model/options", query: refresh ? [URLQueryItem(name: "refresh", value: "true")] : [], profile: bot.name)
            guard turn.counts else { return }
            turn.landed()
            options = answer
            let tasks: JSONValue? = try? await bot.runtime.api.get("/api/model/auxiliary", profile: bot.name)
            guard turn.counts else { return }
            auxiliary = tasks; loadError = nil
        } catch { if turn.reportsFailure { loadError = error.localizedDescription } }
    }

    /// Saves a pick and reads the models again. What the gateway says to it is shown unless its row has been picked again since.
    func save(_ pick: Pick, confirmed: Bool = false, for bot: PageBot?) async {
        guard let bot else { return }
        let number = (picks[pick.row] ?? 0) + 1
        picks[pick.row] = number
        refusal = nil
        var body: [String: JSONValue] = ["scope": .string(pick.row.scope), "provider": .string(pick.provider), "model": .string(pick.model)]
        if let task = pick.row.task { body["task"] = .string(task) }
        if confirmed { body["confirm_expensive_model"] = true }
        do {
            let r: JSONValue = try await bot.runtime.api.send("POST", "/api/model/set", profile: bot.name, json: .object(body))
            if r["confirm_required"]?.boolValue == true {
                if picks[pick.row] == number { confirm = (r["confirm_message"]?.stringValue ?? "This model may be expensive.", pick) }
                return
            }
            await load(bot)
        } catch { if picks[pick.row] == number { refusal = error.localizedDescription } }
    }
}
