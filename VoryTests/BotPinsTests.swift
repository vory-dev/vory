import Foundation
import SwiftUI
import Testing
@testable import Vory
@testable import VoryCore

/// The pinned bots and groups on the Bots tab (#522): what's kept, which of them show, and how they reach the other devices.
@MainActor @Suite struct BotPinsTests {
    private final class Clock { var t = 1_000.0 }

    private let gw = UUID(uuidString: "6F1C2B9A-0000-4000-8000-00000000A001")!
    private let other = UUID(uuidString: "6F1C2B9A-0000-4000-8000-00000000B002")!
    private let ada = BotPin(kind: .bot, name: "ada"), gizmo = BotPin(kind: .bot, name: "gizmo"), quill = BotPin(kind: .bot, name: "quill")
    /// A group with a bot's name for its id.
    private let adaGroup = BotPin(kind: .group, name: "ada")

    private func suite() -> UserDefaults {
        let name = "pins-test-\(UUID().uuidString)", d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }
    private func bot(_ name: String) -> ProfileInfo { ProfileInfo(name: name) }
    private func room(_ id: String, ended: Double? = nil) -> Room { Room(roomId: id, name: "Room " + id, members: [], updatedAt: 0, disbandedAt: ended) }
    private func entry(_ pin: BotPin) -> BotsEntry { pin.kind == .bot ? .bot(bot(pin.name)) : .group(room(pin.name)) }

    // MARK: Kept here

    @Test func pinsKeepTheOrderAPersonGivesThem() {
        let d = suite(), pins = BotPins(defaults: d)
        for pin in [ada, adaGroup, gizmo, ada] { pins.add(pin, gw) }
        pins.add(ada, other)
        #expect(pins.list(gw) == [ada, adaGroup, gizmo], "a pin twice, or not at the end")
        pins.move(gw, from: IndexSet(integer: 2), to: 0)
        #expect(pins.list(gw) == [gizmo, ada, adaGroup])
        // The bot goes, and the group of the same word stays.
        pins.remove(ada, gw)
        #expect(pins.list(gw) == [gizmo, adaGroup])
        #expect(pins.list(other) == [ada], "another gateway's bot of the same name")
        #expect(BotPins(defaults: d).list(gw) == [gizmo, adaGroup], "not there after a start")
        for pin in [gizmo, adaGroup] { pins.remove(pin, gw) }
        pins.remove(ada, other)
        #expect(d.object(forKey: "bots.pins") == nil)
    }

    @Test func aRenamedBotKeepsItsPlaceOnItsOwnGateway() {
        let pins = BotPins(defaults: suite())
        for pin in [ada, adaGroup, gizmo] { pins.add(pin, gw) }
        pins.add(ada, other)
        pins.rename("ada", to: "bea", gw)
        #expect(pins.list(gw) == [BotPin(kind: .bot, name: "bea"), adaGroup, gizmo])
        #expect(pins.list(other) == [ada])
        // Onto the name of a bot that's gone and whose pin was left.
        pins.rename("bea", to: "gizmo", gw)
        #expect(pins.list(gw) == [gizmo, adaGroup], "two pins with one name")
        pins.rename("quill", to: "nib", gw)
        #expect(pins.list(gw) == [gizmo, adaGroup], "a pin for a bot that had none")
    }

    /// The demo's pins stay while the app runs, whatever else is written, and leave nothing behind.
    @Test func theDemoWritesNothing() {
        let d = suite(), pins = BotPins(defaults: d)
        pins.add(ada, GatewayConnection.demoID)
        #expect(d.object(forKey: "bots.pins") == nil)
        d.set(1, forKey: "something.else")
        pins.reload()
        #expect(pins.list(GatewayConnection.demoID) == [ada], "the demo's pin went with another setting")
        pins.add(gizmo, gw)
        #expect(d.string(forKey: "bots.pins")?.contains(GatewayConnection.demoID.uuidString) == false)
    }

    // MARK: Which show

    private func now(_ pins: [BotPin], bots: [String] = [], allBots: Bool = true, groups: [String] = [], allGroups: Bool = true, archived: Set<String> = []) -> PinnedNow {
        PinnedNow(pins, bots: bots.map(bot), hasAllBots: allBots, groups: groups.map { room($0) }, hasAllGroups: allGroups, archived: archived)
    }

    @Test func aPinShowsWhatTheGatewaySays() {
        let pins = [gizmo, adaGroup, ada]
        let there = now(pins, bots: ["ada", "gizmo"], groups: ["ada"])
        #expect(there.shown.map(\.id) == ["bot.gizmo", "group.ada", "bot.ada"])
        #expect(there.count == 3)
        // A whole answer without them: gone, and they don't count.
        let gone = now(pins, bots: ["gizmo"])
        #expect(gone.pins.map(\.place) == [.here(entry(gizmo)), .gone, .gone])
        #expect(gone.count == 1)
        // No answer yet, a failed one, or 50 groups: they aren't called gone, and they count.
        let waiting = now(pins, bots: ["gizmo"], allBots: false, allGroups: false)
        #expect(waiting.pins.map(\.place) == [.here(entry(gizmo)), .notKnown, .notKnown])
        #expect(waiting.count == 3)
        // Archived here: at rest, and back in its place with Unarchive.
        let archived = now(pins, bots: ["ada", "gizmo"], groups: ["ada"], archived: ["ada"])
        #expect(archived.shown.map(\.id) == ["bot.gizmo", "bot.ada"], "a bot went with a group's archive, or the group stayed")
        #expect(archived.count == 2)
    }

    @Test func sevenFromTwoDevicesAllShow() {
        let names = (1...7).map { "b\($0)" }, seven = now(names.map { BotPin(kind: .bot, name: $0) }, bots: names)
        #expect(seven.shown.count == 7)
        #expect(PinsSheet.words(.edit, count: seven.count) == "Six at most. Unpin 1 of these.")
        #expect(PinsSheet.words(.full, count: 6) == "Six at most. Unpin one first.")
        #expect(PinsSheet.words(.edit, count: 6) == nil)
        #expect(PinsSheet.words(.full, count: 5) == nil, "still said after one was unpinned")
    }

    /// Whether the answer about the groups was whole: it's asked for 50, with the ended ones among them.
    @Test func fiftyGroupsAreNotAllOfThem() throws {
        let p = try TwoBots(answers: [ProfilesAnswer.self]), kept = p.rt.botsKept
        kept.attach(p.rt)
        #expect(!kept.hasAllGroups, "known before any answer")
        kept.take(groups: (1...49).map { room("g\($0)") }, driver: nil)
        #expect(kept.hasAllGroups)
        kept.take(groups: (1...50).map { room("g\($0)", ended: $0 > 40 ? 1 : nil) }, driver: nil)
        #expect(!kept.hasAllGroups, "50 with ended ones among them")
        #expect(kept.groups?.count == 40, "an ended group is listed")
        kept.remove(room("g1"))
        #expect(!kept.hasAllGroups, "one deleted here made the answer whole")
        kept.take(groups: [], driver: nil)
        #expect(kept.hasAllGroups, "a gateway without groups")
    }

    /// Faces and rows together: every bot and every group once.
    @Test func eachIsOnThePageOnce() {
        let entries: [BotsEntry] = [ada, gizmo, quill, adaGroup, BotPin(kind: .group, name: "band")].map(entry), order = ["bot.quill", "bot.ada", "group.ada", "bot.gizmo", "group.band"]
        for pinned in [[], [adaGroup, gizmo], [ada, gizmo, quill, adaGroup, BotPin(kind: .group, name: "band")]].map({ $0.map(entry) }) {
            let ids = pinned.map(\.id)
            let page = BotsEntry.page(entries, pinned: pinned, order: order, search: "", large: false)
            #expect(page.faces == pinned)
            #expect(page.rows.map(\.id) == order.filter { !ids.contains($0) })
            let large = BotsEntry.page(entries, pinned: pinned, order: order, search: "", large: true)
            #expect(large.faces.isEmpty)
            #expect(large.rows.map(\.id) == ids + order.filter { !ids.contains($0) })
            let search = BotsEntry.page(entries, pinned: pinned, order: order, search: "ada", large: false)
            #expect(search.faces.isEmpty)
            #expect(search.rows.map(\.id) == ["bot.ada", "group.ada"], "a pinned one isn't found, or stands on top")
        }
    }

    /// The Mac's grid: the pinned ones in front, the others as they were.
    @Test func thePinnedOnesComeFirstOnTheMac() {
        let pins = now([gizmo, adaGroup, BotPin(kind: .bot, name: "gone")], bots: ["ada", "quill", "gizmo"], groups: ["band", "ada"])
        #expect(pins.first(["ada", "quill", "gizmo"].map(bot), BotsEntry.bot).map(\.name) == ["gizmo", "ada", "quill"])
        #expect(pins.first(["band", "ada"].map { room($0) }, BotsEntry.group).map(\.roomId) == ["ada", "band"])
    }

    // MARK: Between devices

    private func device(_ cloud: MemoryCloudStore, _ clock: Clock) -> (CloudMerge, BotPins, UserDefaults) {
        let d = suite()
        var merge = CloudMerge(cloud: cloud, defaults: d)
        merge.now = { clock.t += 1; return clock.t }
        return (merge, BotPins(defaults: d), d)
    }
    private func stored(_ pins: BotPins) -> [BotPin] { pins.reload(); return pins.list(gw) }

    @Test func pinsAndTheirOrderReachTheOtherDevice() {
        let cloud = MemoryCloudStore(), clock = Clock(), (phone, onPhone, _) = device(cloud, clock), (mac, onMac, _) = device(cloud, clock)
        phone.reconcile(.merge); mac.reconcile(.merge)
        for pin in [ada, adaGroup, gizmo] { onPhone.add(pin, gw) }
        onPhone.add(ada, other)
        phone.reconcile(.merge); mac.reconcile(.merge)
        #expect(stored(onMac) == [ada, adaGroup, gizmo])
        #expect(onMac.list(other) == [ada])
        onMac.move(gw, from: IndexSet(integer: 2), to: 0)
        // Unpinned on the phone meanwhile: the Mac's order still names it, and it stays gone. The bot of the same word stays.
        onPhone.remove(adaGroup, gw)
        phone.reconcile(.merge); mac.reconcile(.merge); phone.reconcile(.merge); mac.reconcile(.merge)
        #expect(stored(onPhone) == [gizmo, ada])
        #expect(stored(onMac) == [gizmo, ada])
        #expect(phone.reconcile(.merge) == CloudMerge.Outcome() && mac.reconcile(.merge) == CloudMerge.Outcome(), "never settled")
    }

    /// Pins and favourite models have entries of their own: neither reads the other's.
    @Test func pinsAndFavouritesStayApart() {
        let cloud = MemoryCloudStore(), clock = Clock(), (phone, onPhone, phoneDefaults) = device(cloud, clock), (mac, onMac, macDefaults) = device(cloud, clock)
        phone.reconcile(.merge); mac.reconcile(.merge)
        onPhone.add(ada, gw)
        let model = FavouriteModel(provider: "openrouter", model: "acme/model-0001")
        FavouriteModels(defaults: phoneDefaults).add(model, gw)
        phone.reconcile(.merge); mac.reconcile(.merge)
        #expect(stored(onMac) == [ada])
        #expect(FavouriteModels(defaults: macDefaults).list(gw) == [model])
        let prefixes = [BotPin.cloudPrefix, BotPin.cloudOrderPrefix, FavouriteModel.cloudPrefix, FavouriteModel.cloudOrderPrefix]
        for a in prefixes { #expect(prefixes.filter { $0.hasPrefix(a) } == [a], "\(a) begins another one's keys") }
        #expect(CloudMerge.key(BotPin.self, gw.uuidString, String(repeating: "n", count: 300)).utf8.count <= 64)
    }

    /// A build from before the pins erased the iCloud data and left them there: they don't come back, and a pin made after it does travel.
    @Test func whatAnOlderBuildsEraseLeftDoesNotComeBack() {
        let cloud = MemoryCloudStore(), clock = Clock(), (phone, onPhone, _) = device(cloud, clock)
        phone.reconcile(.merge)
        onPhone.add(ada, gw)
        phone.reconcile(.merge)
        #expect(cloud.values.keys.contains { $0.hasPrefix("pin.") }, "NOT TESTED: nothing was left in the cloud")
        cloud.values[CloudSync.erasedAtCloudKey] = clock.t + 1
        clock.t += 1
        // The device the pin was made on keeps it, and sends nothing up.
        #expect(phone.reconcile(.merge) == CloudMerge.Outcome(), "the erase moved something on the phone")
        #expect(stored(onPhone) == [ada], "the phone lost its own pin")
        let (mac, onMac, _) = device(cloud, clock)
        mac.reconcile(.restore)
        #expect(stored(onMac).isEmpty, "an erased pin came back")
        onMac.add(gizmo, gw)
        mac.reconcile(.merge)
        let (pad, onPad, _) = device(cloud, clock)
        pad.reconcile(.restore)
        #expect(stored(onPad) == [gizmo])
    }

    /// A new pin goes up by itself: it's part of what the sync looks at.
    @Test func aPinAloneIsAChange() {
        let d = suite(), before = CloudSync.shared.localFingerprint(in: d)
        BotPins(defaults: d).add(ada, gw)
        #expect(CloudSync.shared.localFingerprint(in: d) != before)
    }
}
