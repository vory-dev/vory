import Foundation
import VoryCore

/// What a bot's card writes on the gateway: the description, the default model and the instructions. It goes to the gateway
/// the card was opened on, and only while Vory is on it: the one in use then can have a bot of the same name (#933).
struct BotCardSave {
    let bot: String
    let runtime: GatewayRuntime

    /// `inUse`, in each: the gateway Vory is on as it is saved. When it isn't the card's any more, nothing is sent, and this
    /// is false.
    @discardableResult
    @MainActor func description(_ text: String, inUse: GatewayRuntime?) async throws -> Bool {
        try await put("description", ["description": .string(text)], inUse: inUse)
    }

    @discardableResult
    @MainActor func model(_ model: String, provider: String, inUse: GatewayRuntime?) async throws -> Bool {
        try await put("model", ["provider": .string(provider), "model": .string(model)], inUse: inUse)
    }

    /// The whole of SOUL.md.
    @discardableResult
    @MainActor func instructions(_ text: String, inUse: GatewayRuntime?) async throws -> Bool {
        try await put("soul", ["content": .string(text)], inUse: inUse)
    }

    @MainActor private func put(_ part: String, _ values: [String: JSONValue], inUse: GatewayRuntime?) async throws -> Bool {
        guard inUse === runtime else { return false }
        let _: JSONValue = try await runtime.api.send("PUT", "/api/profiles/\(bot)/\(part)", json: .object(values))
        return true
    }
}
