import Foundation
import Testing
@testable import Vory
#if os(iOS)
import SwiftUI
import UIKit
#endif

/// Unit tests for five tabs, `tabLayout.duo`, More names/paths, and the More tab badge on the iPhone Duo.
@Suite(.serialized) struct DuoFiveTabsTests {
    #if os(iOS)
    @Test func duoDefaultHasFiveTabsInExactOrderAndCapsAtFive() {
        let layout = TabLayout.duoDefault
        #expect(layout.tabs == [.bots, .chats, .cron, .dashboard, .settings])
        #expect(TabLayout.maxTabs(isDuo: true) == 5)
        #expect(layout.maxTabs == 5)
        #expect(layout.isFull)

        var edited = layout
        edited.set(.files, enabled: true)
        #expect(edited.tabs == [.bots, .chats, .cron, .dashboard, .settings])

        edited.set(.cron, enabled: false)
        #expect(!edited.isFull)
        edited.set(.files, enabled: true)
        #expect(edited.tabs == [.bots, .chats, .dashboard, .files, .settings])
        #expect(edited.tabs.last == .settings)

        // Required tabs stay even on Duo.
        edited.set(.chats, enabled: false)
        edited.set(.settings, enabled: false)
        #expect(edited.contains(.chats) && edited.contains(.settings))
    }

    @Test func normalIPhoneKeepsFourTabsAndIgnoresDuoKey() throws {
        let suite = "dev.vory.tests.duofive.phone." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set("bots,chats,cron,dashboard,settings", forKey: TabLayout.duoStorageKey)
        let layout = TabLayout.load(from: defaults, isDuo: false, stockBars: false)
        #expect(layout.tabs == [.dashboard, .chats, .bots, .settings])
        #expect(TabLayout.maxTabs(isDuo: false, stockBars: false) == 4)
        #expect(layout.maxTabs == 4)
        #expect(layout.isFull)

        var edited = layout
        edited.set(.cron, enabled: true)
        #expect(edited.tabs.count == 4 && !edited.contains(.cron))

        defaults.set("bots,chats,cron,dashboard,settings", forKey: TabLayout.storageKey)
        let trimmed = TabLayout.load(from: defaults, isDuo: false, stockBars: false)
        #expect(trimmed.tabs.count == 4)
        #expect(trimmed.tabs == [.bots, .chats, .cron, .settings])

        let stock = TabLayout.load(from: defaults, isDuo: false, stockBars: true)
        #expect(stock.tabs == [.bots, .chats, .cron, .dashboard, .settings])
        #expect(stock.maxTabs == 5)
    }

    @Test func duoUnsetGetsNewFiveWhenLegacyUnsetOrExactOldDefault() throws {
        let suite = "dev.vory.tests.duofive.default." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // Both unset: fresh Duo gets the new five.
        let fresh = TabLayout.load(from: defaults, isDuo: true)
        #expect(fresh.tabs == [.bots, .chats, .cron, .dashboard, .settings])
        #expect(fresh.maxTabs == 5)
        #expect(defaults.object(forKey: TabLayout.storageKey) == nil)
        #expect(defaults.object(forKey: TabLayout.duoStorageKey) == nil)

        // Empty legacy string: still treated as unset -> new five.
        defaults.set("", forKey: TabLayout.storageKey)
        #expect(TabLayout.load(from: defaults, isDuo: true).tabs == [.bots, .chats, .cron, .dashboard, .settings])

        // Exact old default in its old order -> new five.
        defaults.set("dashboard,chats,bots,settings", forKey: TabLayout.storageKey)
        #expect(TabLayout.load(from: defaults, isDuo: true).tabs == [.bots, .chats, .cron, .dashboard, .settings])
    }

    @Test func duoUnsetKeepsCustomPicksAndReorderedOldDefault() throws {
        let suite = "dev.vory.tests.duofive.custom." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // Same four in a different order -> keep the person's order with More in Settings' place.
        defaults.set("chats,dashboard,bots,settings", forKey: TabLayout.storageKey)
        let reordered = TabLayout.load(from: defaults, isDuo: true)
        #expect(reordered.tabs == [.chats, .dashboard, .bots, .settings])
        #expect(reordered.maxTabs == 5 && !reordered.isFull)

        // Other picks in another order -> keep them.
        defaults.set("chats,projects,settings,bots", forKey: TabLayout.storageKey)
        let picks = TabLayout.load(from: defaults, isDuo: true)
        #expect(picks.tabs == [.chats, .projects, .settings, .bots])
        #expect(picks.maxTabs == 5 && !picks.isFull)

        // Fewer than four -> keep them.
        defaults.set("chats,settings", forKey: TabLayout.storageKey)
        #expect(TabLayout.load(from: defaults, isDuo: true).tabs == [.chats, .settings])

        // Five legacy picks starting with the old four -> keep all five instead of replacing with default.
        defaults.set("dashboard,chats,bots,settings,files", forKey: TabLayout.storageKey)
        #expect(TabLayout.load(from: defaults, isDuo: true).tabs == [.dashboard, .chats, .bots, .settings, .files])
    }

    @Test func duoOwnKeyOverridesLegacyAndCapsAtFive() throws {
        let suite = "dev.vory.tests.duofive.own." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set("chats,projects,bots,settings", forKey: TabLayout.storageKey)
        defaults.set("bots,chats,files,dashboard,settings", forKey: TabLayout.duoStorageKey)
        #expect(TabLayout.load(from: defaults, isDuo: true).tabs == [.bots, .chats, .files, .dashboard, .settings])

        // Explicit old four saved in tabLayout.duo stays those four.
        defaults.set("dashboard,chats,bots,settings", forKey: TabLayout.duoStorageKey)
        let explicitFour = TabLayout.load(from: defaults, isDuo: true)
        #expect(explicitFour.tabs == [.dashboard, .chats, .bots, .settings])
        #expect(explicitFour.maxTabs == 5 && !explicitFour.isFull)

        // Six tabs in tabLayout.duo trim optional tabs from the end to five, keeping Chats and Settings.
        defaults.set("bots,chats,cron,dashboard,files,settings", forKey: TabLayout.duoStorageKey)
        let trimmed = TabLayout.load(from: defaults, isDuo: true)
        #expect(trimmed.tabs == [.bots, .chats, .cron, .dashboard, .settings])
        #expect(trimmed.tabs.count == 5)
    }

    @Test func duoNeverWritesTabLayout() throws {
        let suite = "dev.vory.tests.duofive.nowrite." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // With tabLayout unset, saving on Duo writes only tabLayout.duo.
        let five = TabLayout(tabs: [.bots, .chats, .cron, .dashboard, .settings], maxTabs: TabLayout.duoMaxTabs)
        TabLayout.save(five, to: defaults, isDuo: true)
        #expect(defaults.object(forKey: TabLayout.storageKey) == nil)
        #expect(defaults.string(forKey: TabLayout.duoStorageKey) == "bots,chats,cron,dashboard,settings")

        // With tabLayout set from build 80, saving on Duo leaves tabLayout untouched.
        defaults.set("chats,projects,bots,settings", forKey: TabLayout.storageKey)
        let edited = TabLayout(tabs: [.bots, .chats, .files, .dashboard, .settings], maxTabs: TabLayout.duoMaxTabs)
        TabLayout.save(edited, to: defaults, isDuo: true)
        #expect(defaults.string(forKey: TabLayout.storageKey) == "chats,projects,bots,settings")
        #expect(defaults.string(forKey: TabLayout.duoStorageKey) == "bots,chats,files,dashboard,settings")

        // AppStorage helper writes only duoRaw on Duo and only raw on non-Duo.
        var raw = "chats,projects,bots,settings"
        var duoRaw = ""
        TabLayout.store(edited, raw: &raw, duoRaw: &duoRaw, isDuo: true)
        #expect(raw == "chats,projects,bots,settings")
        #expect(duoRaw == "bots,chats,files,dashboard,settings")

        let four = TabLayout(tabs: [.chats, .bots, .files, .settings])
        TabLayout.store(four, raw: &raw, duoRaw: &duoRaw, isDuo: false)
        #expect(raw == "chats,bots,files,settings")
        #expect(duoRaw == "bots,chats,files,dashboard,settings")
    }

    @Test func duoLaunchTabAndHomeLinkReadDuoLayout() throws {
        let suite = "dev.vory.tests.duofive.launch." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // Fresh Duo and fresh stock-bars iPhone both have Tasks (.cron) on the bar, so launchTab=cron resolves directly.
        defaults.set(AppModel.AppTab.cron.rawValue, forKey: "launchTab")
        #expect(AppModel.initialLaunchTab(defaults: defaults, isDuo: true) == .cron)
        #expect(AppModel.initialLaunchTab(defaults: defaults, isDuo: false) == (StockBars.enabled ? .cron : .chats))

        // Remembered Duo flag automatically picks Duo layout when isDuo is omitted.
        defaults.set(true, forKey: DuoDeviceMemory.detectedKey)
        #expect(AppModel.initialLaunchTab(defaults: defaults) == .cron)

        // Custom build-80 picks without Tasks fall back to Chats while tabLayout.duo is unset.
        defaults.set("chats,projects,bots,settings", forKey: TabLayout.storageKey)
        #expect(AppModel.initialLaunchTab(defaults: defaults, isDuo: true) == .chats)
        #expect(AppModel.homeURLTarget(defaults: defaults, isDuo: true) == .chats)

        // Old default in tabLayout gives the new five (includes Tasks and Home).
        defaults.set("dashboard,chats,bots,settings", forKey: TabLayout.storageKey)
        #expect(AppModel.initialLaunchTab(defaults: defaults, isDuo: true) == .cron)
        #expect(AppModel.homeURLTarget(defaults: defaults, isDuo: true) == .dashboard)

        // Removing Home in tabLayout.duo sends vory://home to Chats even while tabLayout still has dashboard.
        defaults.set("bots,chats,cron,files,settings", forKey: TabLayout.duoStorageKey)
        #expect(AppModel.homeURLTarget(defaults: defaults, isDuo: true) == .chats)
        #expect(AppModel.homeURLTarget(defaults: defaults, isDuo: false) == .dashboard)
    }

    @Test func moreTabBadgeMatchesSettingsReasons() {
        #expect(AppModel.AppTab.settings.title(isDuo: true) == "More")
        #expect(AppModel.AppTab.settings.badgeCount(chatsWaiting: 3, settingsReasons: []) == 0)
        #expect(AppModel.AppTab.settings.badgeCount(chatsWaiting: 3, settingsReasons: [.restartNeeded]) == 1)
        #expect(AppModel.AppTab.settings.badgeCount(chatsWaiting: 3, settingsReasons: [.companionUpdate]) == 1)
        #expect(AppModel.AppTab.settings.badgeCount(chatsWaiting: 3, settingsReasons: [.restartNeeded, .companionUpdate]) == 2)
        #expect(AppModel.AppTab.cron.badgeCount(chatsWaiting: 3, settingsReasons: [.restartNeeded, .companionUpdate]) == 0)
        #expect(AppModel.AppTab.dashboard.badgeCount(chatsWaiting: 3, settingsReasons: [.restartNeeded, .companionUpdate]) == 0)
    }
    #endif

    @Test func duoNamesAndPathsUseMoreAndKeepSettingsElsewhere() {
        #expect(AppModel.AppTab.settings.title == "Settings")
        #expect(AppModel.AppTab.settings.symbol == "gear")
        #expect(AppModel.AppTab.settings.title(isDuo: false, stockBars: false) == "Settings")
        #expect(AppModel.AppTab.settings.symbol(isDuo: false, stockBars: false) == "gear")
        #expect(AppModel.AppTab.settings.title(isDuo: true) == "More")
        #expect(AppModel.AppTab.settings.symbol(isDuo: true) == "ellipsis.circle")

        for tab in AppModel.AppTab.allCases where tab != .settings {
            #expect(tab.title(isDuo: true) == tab.title)
            #expect(tab.symbol(isDuo: true) == tab.symbol)
        }

        // Paths on non-Duo (custom bars) vs Duo.
        #expect(SettingsPage.system.path(isDuo: false, stockBars: false) == "Settings › More › System")
        #expect(SettingsPage.system.path(isDuo: true) == "More › System")
        #expect(SettingsPage.projects.path(isDuo: false, stockBars: false) == "Settings › More › Projects")
        #expect(SettingsPage.projects.path(isDuo: true) == "More › Projects")
        #expect(SettingsPage.gateways.path(isDuo: false, stockBars: false) == "Settings › Gateways and Status")
        #expect(SettingsPage.gateways.path(isDuo: true) == "More › Gateways and Status")
        #expect(SettingsPage.approvals.path(isDuo: false, stockBars: false) == "Settings › Approval rules")
        #expect(SettingsPage.approvals.path(isDuo: true) == "More › Settings › Approval rules")
        #expect(SettingsPage.env.path(isDuo: false, stockBars: false) == "Settings › API Keys & Environment")
        #expect(SettingsPage.env.path(isDuo: true) == "More › Settings › API Keys & Environment")
        #expect(SettingsPage.companion.path(isDuo: false, stockBars: false) == "Settings › Companion")
        #expect(SettingsPage.companion.path(isDuo: true) == "More › Settings › Companion")
        #expect(SettingsPage.notifications.path(isDuo: true) == "More › Settings › Notifications")
        #expect(SettingsPage.appearance.path(isDuo: true) == "More › Settings › Appearance")
        #expect(SettingsPage.voice.path(isDuo: true) == "More › Settings › Voice")
        #expect(SettingsPage.model.path(isDuo: true) == "More › Settings › Model")
        #expect(SettingsPage.security.path(isDuo: true) == "More › Settings › Security")
        #expect(SettingsPage.bots.path(isDuo: true) == "More › Settings › Bots")
        #expect(SettingsPage.summaries.path(isDuo: true) == "More › Settings › Vory Summaries")
    }

    @MainActor
    @Test func duoStatePathFollowsLiveDuoFlag() {
        #expect(DuoState.isDuoCurrent == DuoState.shared.isDuo)
        #expect(ConfigSetting.whereToChange("command_allowlist", isDuo: true) == "Change this in More › Settings › Approval rules.")
        let setup = PushSetupModel()
        #expect(CompanionStatusLine.of(setup, isDuo: true).contains("More › Settings › Companion"))
        #if os(macOS)
        #expect(ConfigSetting.whereToChange("command_allowlist", isDuo: false) == "Change this in Settings › Approval rules.")
        #expect(CompanionStatusLine.of(setup, isDuo: false).contains("Settings › Companion"))
        #expect(!CompanionStatusLine.of(setup, isDuo: false).contains("More › Settings"))
        #else
        if StockBars.enabled {
            #expect(ConfigSetting.whereToChange("command_allowlist", isDuo: false) == "Change this in More › Settings › Approval rules.")
            #expect(CompanionStatusLine.of(setup, isDuo: false).contains("More › Settings › Companion"))
        } else {
            #expect(ConfigSetting.whereToChange("command_allowlist", isDuo: false) == "Change this in Settings › Approval rules.")
            #expect(CompanionStatusLine.of(setup, isDuo: false).contains("Settings › Companion"))
            #expect(!CompanionStatusLine.of(setup, isDuo: false).contains("More › Settings"))
        }
        #endif
    }
}
