import Foundation
import Testing
@testable import Vory

/// What the favourite models leave in iCloud and on the device, to the letter: builds that are out there read the same entries (#401).
/// The keys and values here are written out and not made by the app's own functions, so a change to any of them shows.
@MainActor @Suite struct FavouritesInTheCloudTests {
    private final class Clock { var t = 1_000.0 }

    private let gateway = "6F1C2B9A-0000-4000-8000-00000000A001"
    private let acme = "mf.6F1C2B9A.94ca17feadc12736", claude = "mf.6F1C2B9A.13a772e75fd38cb", borealis = "mf.6F1C2B9A.3aeef14f7eb4fe19"
    private let order = "mfo.9c58c0bb48f47799"

    private func device(_ cloud: MemoryCloudStore, _ clock: Clock, stored: String?) -> (CloudMerge, UserDefaults) {
        let name = "favourites-cloud-\(UUID().uuidString)", defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        if let stored { defaults.set(stored, forKey: "models.favourites") }
        var merge = CloudMerge(cloud: cloud, defaults: defaults)
        merge.now = { clock.t }
        return (merge, defaults)
    }

    private func same(_ cloud: MemoryCloudStore, _ key: String, _ wanted: [String: Any], _ what: String, at place: SourceLocation = #_sourceLocation) {
        #expect((cloud.values[key] as? NSDictionary) == wanted as NSDictionary, "\(what): \(String(describing: cloud.values[key]))", sourceLocation: place)
    }

    @Test func eachEntryIsAsItWas() {
        let cloud = MemoryCloudStore(), clock = Clock()
        let three = #"{"\#(gateway)":[{"m":"acme/model-0001","p":"openrouter"},{"m":"claude-sonnet-4-6","p":"anthropic"},{"m":"borealis/model-0712","p":"together"}]}"#
        let (merge, defaults) = device(cloud, clock, stored: three)
        merge.reconcile(.merge)
        #expect(Set(cloud.values.keys.filter { $0.hasPrefix("mf") }) == [acme, claude, borealis, order])
        same(cloud, acme, ["g": gateway, "p": "openrouter", "m": "acme/model-0001", "t": 1_000.0], "one")
        same(cloud, claude, ["g": gateway, "p": "anthropic", "m": "claude-sonnet-4-6", "t": 1_000.0], "another")
        same(cloud, borealis, ["g": gateway, "p": "together", "m": "borealis/model-0712", "t": 1_000.0], "the third")
        same(cloud, order, ["g": gateway, "o": ["openrouter::acme/model-0001", "anthropic::claude-sonnet-4-6", "together::borealis/model-0712"], "t": 1_000.0], "the order")
        #expect(defaults.string(forKey: "models.favourites") == three, "the device's own list was written anew")

        // One is removed: its entry stays as a marker, and the order is written without it.
        clock.t = 2_000
        defaults.set(#"{"\#(gateway)":[{"m":"acme/model-0001","p":"openrouter"},{"m":"borealis/model-0712","p":"together"}]}"#, forKey: "models.favourites")
        merge.reconcile(.merge)
        same(cloud, claude, ["g": gateway, "p": "anthropic", "m": "claude-sonnet-4-6", "gone": true, "t": 2_000.0], "the removed one")
        same(cloud, order, ["g": gateway, "o": ["openrouter::acme/model-0001", "together::borealis/model-0712"], "t": 2_000.0], "the order after it")
        same(cloud, acme, ["g": gateway, "p": "openrouter", "m": "acme/model-0001", "t": 1_000.0], "one that stayed")
    }

    /// Entries that a build from before wrote, taken by a new device with Restore: the same list, in the same order and the same words.
    @Test func whatAnOlderBuildWroteIsRead() {
        let cloud = MemoryCloudStore()
        cloud.values = [
            acme: ["g": gateway, "p": "openrouter", "m": "acme/model-0001", "t": 10.0] as [String: Any],
            claude: ["g": gateway, "p": "anthropic", "m": "claude-sonnet-4-6", "gone": true, "t": 12.0] as [String: Any],
            borealis: ["g": gateway, "p": "together", "m": "borealis/model-0712", "t": 11.0] as [String: Any],
            // Not the order of the keys, which a device without this entry would take.
            order: ["g": gateway, "o": ["openrouter::acme/model-0001", "together::borealis/model-0712"], "t": 13.0] as [String: Any],
            // An erase since: it takes the favourites' entries away itself, so those that are there count, as they did.
            "meta.erasedAt": 20.0,
        ]
        let (merge, defaults) = device(cloud, Clock(), stored: nil)
        merge.reconcile(.restore)
        #expect(defaults.string(forKey: "models.favourites")
                == #"{"\#(gateway)":[{"m":"acme\/model-0001","p":"openrouter"},{"m":"borealis\/model-0712","p":"together"}]}"#)
    }
}
