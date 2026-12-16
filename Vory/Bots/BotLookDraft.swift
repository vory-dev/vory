import Foundation

/// The color and the photo picked for a bot that isn't made yet. They stay in the New Bot sheet until Create gives them to the
/// bot: kept nowhere before that, they reach no other device and no other bot, whatever name is being typed, and nothing is
/// left to clean up (#943).
struct BotLookDraft {
    /// Nil until one is picked.
    var color: String?
    /// Squared, as `BotAvatarStore.squared` makes it.
    var photo: Data?

    /// The color the bot will have under this name. With none picked that's the palette's for the name.
    func hex(for name: String) -> String {
        color ?? BotColors.defaultHex(for: name.isEmpty ? "new-bot" : name)
    }

    /// The bot is made: the look becomes its own on its gateway. What a deleted bot of the same name had there doesn't come back.
    @MainActor func give(_ choice: BotAvatarChoice, to name: String, gateway: UUID?) {
        var look = choice
        if look == .photo, !keepPhoto(for: name, gateway: gateway) { look = .default }
        BotAvatarStore.set(look, for: name, gateway: gateway)
        if let color { BotColors.set(hex: color, for: name, gateway: gateway) } else { BotColors.reset(for: name, gateway: gateway) }
    }

    private func keepPhoto(for name: String, gateway: UUID?) -> Bool {
        guard let photo else { return false }
        return (try? BotAvatarStore.write(photo, forKey: BotLookGateway.key(name, gateway: gateway))) != nil
    }
}
