import CoreGraphics
import Foundation
import Testing
@testable import Vory
#if os(iOS)
import SwiftUI
import UIKit
#endif

/// Unit tests for the Duo's stock tabs: Duo pose detection (`DuoPoseRules`), strip ordering,
/// `ComposeAction` (including `.voice` and Duo Tap Default), `DuoComposeMenuModel`,
/// `DuoDeviceMemory` persistence, and `MorphTopBar.active(_:)` gating.
@Suite(.serialized) struct DuoStockTabsTests {
    // MARK: - DuoPoseRules

    @Test func detectsDuoAcrossAllThreePoses() {
        // Closed Duo (466×678): vertical bars + side status strip.
        #expect(DuoPoseRules.isDuo(barsVertical: true, statusStrip: true, hasFold: false, statusInCorner: false, remembered: false))
        // Closed Duo on frame 1 before toolbarVerticalEdge arrives (statusStrip already present).
        #expect(DuoPoseRules.isDuo(barsVertical: false, statusStrip: true, hasFold: false, statusInCorner: false, remembered: false))
        // Open Duo on its side / book (951×669): vertical bars + status strip + vertical fold.
        #expect(DuoPoseRules.isDuo(barsVertical: true, statusStrip: true, hasFold: true, statusInCorner: false, remembered: false))
        // Open Duo upright / laptop (669×951): horizontal bars, fold across window.
        #expect(DuoPoseRules.isDuo(barsVertical: false, statusStrip: false, hasFold: true, statusInCorner: false, remembered: false))
        // Open Duo upright when status sits in a top corner.
        #expect(DuoPoseRules.isDuo(barsVertical: false, statusStrip: false, hasFold: false, statusInCorner: true, remembered: false))
        // Cold launch on open Duo upright before regions arrive: remembered flag latches stock TabView on frame 1.
        #expect(DuoPoseRules.isDuo(barsVertical: false, statusStrip: false, hasFold: false, statusInCorner: false, remembered: true))
    }

    @Test func neverFlagsStandardPhonesOrIPadAsDuo() {
        #expect(!DuoPoseRules.isDuo(barsVertical: false, statusStrip: false, hasFold: false, statusInCorner: false, remembered: false))
    }

    @Test func shapeKeyMatchesPoseMetrics() {
        #expect(DuoPoseRules.shapeKey(size: CGSize(width: 466, height: 678), safeTop: 0, safeTrailing: 84) == "466x678 t0 r84")
        #expect(DuoPoseRules.shapeKey(size: CGSize(width: 669, height: 951), safeTop: 82, safeTrailing: 0) == "669x951 t82 r0")
        #expect(DuoPoseRules.shapeKey(size: CGSize(width: 951, height: 669), safeTop: 0, safeTrailing: 84) == "951x669 t0 r84")
    }

    @Test func canonicalVerticalStripOrderIsSearchBotCompose() throws {
        let order = DuoPoseRules.verticalStripOrder
        try #require(order.count == 3)
        #expect(order[0] == "chats.search")
        #expect(order[1] == "chats.profile")
        #expect(order[2] == "chats.new")
    }

    @Test func initialLaunchTabResolvesBeforeFirstLayout() throws {
        let suite = "dev.vory.tests.launchtab." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // Default when unset: Chats.
        #expect(AppModel.initialLaunchTab(defaults: defaults) == .chats)

        // Fresh install with launchTab=dashboard resolves Home even before homeFirstApplied is written.
        defaults.set(AppModel.AppTab.dashboard.rawValue, forKey: "launchTab")
        #expect(AppModel.initialLaunchTab(defaults: defaults) == .dashboard)

        // Configured bar with Home, Chats, Bots, Settings resolves each chosen launch tab cleanly.
        defaults.set(true, forKey: TabLayout.homeFirstAppliedKey)
        defaults.set("dashboard,chats,bots,settings", forKey: TabLayout.storageKey)
        for tab in [AppModel.AppTab.dashboard, .chats, .bots, .settings] {
            defaults.set(tab.rawValue, forKey: "launchTab")
            #expect(AppModel.initialLaunchTab(defaults: defaults) == tab)
        }

        // A hidden launch tab (Board without plugin) falls back to Chats until revealed.
        defaults.set("dashboard,chats,kanban,settings", forKey: TabLayout.storageKey)
        defaults.set(AppModel.AppTab.kanban.rawValue, forKey: "launchTab")
        #expect(AppModel.initialLaunchTab(defaults: defaults, hiddenTabs: [.kanban]) == .chats)
        #expect(AppModel.initialLaunchTab(defaults: defaults, hiddenTabs: []) == .kanban)
    }

    @Test func duoStripItemIdentifiersMatchAcrossRootAndChatTransitions() {
        #expect(!DuoStripItemID.search.isEmpty)
        #expect(!DuoStripItemID.leading.isEmpty)
        #expect(!DuoStripItemID.context.isEmpty)
        #expect(!DuoStripItemID.trailing.isEmpty)
        #expect(!DuoStripItemID.chatsFilter.isEmpty)
        #expect(Set([
            DuoStripItemID.search,
            DuoStripItemID.leading,
            DuoStripItemID.context,
            DuoStripItemID.trailing,
            DuoStripItemID.chatsFilter,
        ]).count == 5)
    }

    // MARK: - ComposeAction & DuoComposeMenuModel

    @Test func nonDuoTapChoicesRemainQuickAndSheetOnly() {
        #expect(ComposeAction.tapChoices == [.quick, .sheet])
        #expect(ComposeAction.tap(nil) == .quick)
        #expect(ComposeAction.tap("quick") == .quick)
        #expect(ComposeAction.tap("sheet") == .sheet)
        // Non-Duo phones keep the separate mic button; `.voice` and `.none` fall back to `.quick`.
        #expect(ComposeAction.tap("voice") == .quick)
        #expect(ComposeAction.tap("none") == .quick)
        #expect(ComposeAction.tap("unknown") == .quick)
    }

    @Test func duoTapChoicesIncludeVoiceModeAndDefaultToQuick() {
        #expect(ComposeAction.duoTapChoices == [.quick, .voice, .sheet])
        #expect(ComposeAction.duoTap(nil) == .quick)
        #expect(ComposeAction.duoTap("quick") == .quick)
        #expect(ComposeAction.duoTap("voice") == .voice)
        #expect(ComposeAction.duoTap("sheet") == .sheet)
        #expect(ComposeAction.duoTap("none") == .quick)
        #expect(ComposeAction.duoTap("bogus") == .quick)
    }

    @Test func holdChoicesRemainUnchanged() {
        #expect(ComposeAction.holdChoices == [.sheet, .quick, .none])
        #expect(ComposeAction.hold(nil) == .sheet)
        #expect(ComposeAction.hold("quick") == .quick)
        #expect(ComposeAction.hold("none") == .none)
        #expect(ComposeAction.hold("voice") == .sheet)
    }

    @Test func duoComposeMenuModelReflectsTapDefaultAndSkipMenu() {
        let quick = DuoComposeMenuModel.state(tapRaw: ComposeAction.quick.rawValue, skipMenu: false, botName: "Hermes")
        #expect(quick.tapAction == .quick)
        #expect(quick.symbol == "square.and.pencil")
        #expect(quick.accessibilityLabel == "New Chat")
        #expect(quick.accessibilityHint.contains("press and hold"))
        #expect(!quick.skipMenu)

        let voice = DuoComposeMenuModel.state(tapRaw: ComposeAction.voice.rawValue, skipMenu: false, botName: "Hermes")
        #expect(voice.tapAction == .voice)
        #expect(voice.symbol == "waveform.badge.mic")
        #expect(voice.accessibilityHint.contains("voice chat"))

        let skip = DuoComposeMenuModel.state(tapRaw: ComposeAction.sheet.rawValue, skipMenu: true, botName: "Hermes")
        #expect(skip.tapAction == .sheet)
        #expect(skip.symbol == "square.and.pencil")
        #expect(skip.skipMenu)
        #expect(!skip.accessibilityHint.contains("press and hold"))
        #expect(!skip.voiceModeReachableFromCompose)
    }

    @Test func settingsRowTurnsComposeMenuBackOn() throws {
        let suite = "dev.vory.tests.composemenu." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // Default state: Compose menu is on and Voice mode is reachable through it.
        #expect(DuoComposeMenuModel.isMenuEnabled(defaults: defaults))
        let initial = DuoComposeMenuModel.state(defaults: defaults, botName: "Hermes")
        #expect(!initial.skipMenu)
        #expect(initial.voiceModeReachableFromCompose)

        // User chooses "Skip menu (tap only)" from Compose › Tap Default: menu turns off.
        defaults.set(true, forKey: ComposeAction.duoSkipMenuKey)
        #expect(!DuoComposeMenuModel.isMenuEnabled(defaults: defaults))
        let skipped = DuoComposeMenuModel.state(defaults: defaults, botName: "Hermes")
        #expect(skipped.skipMenu)
        #expect(!skipped.accessibilityHint.contains("press and hold"))

        // Settings › Appearance › New Chat button › "Compose menu" turns the menu back on.
        DuoComposeMenuModel.setMenuEnabled(true, defaults: defaults)
        #expect(!defaults.bool(forKey: ComposeAction.duoSkipMenuKey))
        #expect(DuoComposeMenuModel.isMenuEnabled(defaults: defaults))
        let restored = DuoComposeMenuModel.state(defaults: defaults, botName: "Hermes")
        #expect(!restored.skipMenu)
        #expect(restored.accessibilityHint.contains("press and hold"))
        #expect(restored.voiceModeReachableFromCompose)
    }

    @Test func voiceModeRemainsReachableThroughMenuOrTapDefault() throws {
        let suite = "dev.vory.tests.voicereach." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // With the menu on, Voice mode is reachable through the Compose menu for every tap default.
        for choice in ComposeAction.duoTapChoices {
            defaults.set(choice.rawValue, forKey: ComposeAction.tapKey)
            DuoComposeMenuModel.setMenuEnabled(true, defaults: defaults)
            let s = DuoComposeMenuModel.state(defaults: defaults, botName: "Hermes")
            #expect(!s.skipMenu)
            #expect(s.voiceModeReachableFromCompose)
        }

        // With Skip menu on and Tap Default set to Voice mode, Voice mode is directly reachable on tap.
        defaults.set(ComposeAction.voice.rawValue, forKey: ComposeAction.tapKey)
        DuoComposeMenuModel.setMenuEnabled(false, defaults: defaults)
        let voiceTap = DuoComposeMenuModel.state(defaults: defaults, botName: "Hermes")
        #expect(voiceTap.skipMenu)
        #expect(voiceTap.tapAction == .voice)
        #expect(voiceTap.symbol == "waveform.badge.mic")
        #expect(voiceTap.voiceModeReachableFromCompose)

        // Switching Tap Default to Start a chat while menu is skipped leaves Voice mode off Compose
        // until Settings turns the Compose menu back on (or Tap Default switches back to Voice mode).
        defaults.set(ComposeAction.quick.rawValue, forKey: ComposeAction.tapKey)
        let quickTapOnly = DuoComposeMenuModel.state(defaults: defaults, botName: "Hermes")
        #expect(!quickTapOnly.voiceModeReachableFromCompose)

        DuoComposeMenuModel.setMenuEnabled(true, defaults: defaults)
        let menuRestored = DuoComposeMenuModel.state(defaults: defaults, botName: "Hermes")
        #expect(menuRestored.voiceModeReachableFromCompose)
    }

    // MARK: - iOS DuoDeviceMemory & MorphTopBar gating

    #if os(iOS)
    @MainActor
    @Test func duoDeviceMemoryPersistsDetectionAndLaunchGeometry() throws {
        let suite = "dev.vory.tests.duomemory." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let memory = DuoDeviceMemory(defaults: defaults)
        #expect(!memory.isRemembered)
        let empty = memory.launchGeometry()
        #expect(empty.bounds == .zero)
        #expect(!empty.seeded)

        memory.markDuo()
        memory.noteWindow(
            bounds: CGRect(x: 0, y: 0, width: 466, height: 678),
            safeArea: EdgeInsets(top: 0, leading: 0, bottom: 34, trailing: 84)
        )
        #expect(memory.isRemembered)

        let reloaded = DuoDeviceMemory(defaults: defaults)
        #expect(reloaded.isRemembered)
        let seeded = reloaded.launchGeometry()
        #expect(seeded.seeded)
        #expect(seeded.bounds == CGRect(x: 0, y: 0, width: 466, height: 678))
        #expect(seeded.safeArea.trailing == 84)
        #expect(seeded.safeArea.bottom == 34)
    }

    @MainActor
    @Test func morphTopBarIsOffOnDuoAndOnForStandardNarrowPhone() {
        let previous = DuoState.shared.isDuo
        defer { DuoState.shared.isDuo = previous }

        let model = AppModel()
        model.wideLayout = false

        DuoState.shared.isDuo = true
        #expect(!MorphTopBar.active(model))
        #expect(!model.tabBarReserved)
        #expect(!model.tabBarReservedAtRest)

        DuoState.shared.isDuo = false
        #expect(MorphTopBar.active(model) == MorphTopBar.on)

        model.wideLayout = true
        #expect(!MorphTopBar.active(model))
    }

    // MARK: - Duo Bots tab custom symbol (Round 24) & Strip bot picker avatar (Round 23)

    @MainActor
    @Test func duoBotsTabUsesCustomSymbolFromMainBundle() throws {
        // DuoTabView's Bots tab label uses the custom symbol "vory.bot"; other tabs keep system SF Symbols.
        let tabView = DuoTabView(tabs: [.dashboard, .chats, .bots, .settings]) { _ in EmptyView() }
        let botsLabel = tabView.tabLabel(for: .bots)
        #expect(botsLabel.tab == .bots)
        #expect(botsLabel.iconSource == .customSymbol("vory.bot"))
        #expect(DuoTabLabel.botsSymbolName == "vory.bot")
        #expect(tabView.tabLabel(for: .dashboard).iconSource == .systemSymbol(AppModel.AppTab.dashboard.symbol))
        #expect(tabView.tabLabel(for: .chats).iconSource == .systemSymbol(AppModel.AppTab.chats.symbol))
        #expect(tabView.tabLabel(for: .settings).iconSource == .systemSymbol(AppModel.AppTab.settings.symbol(isDuo: true)))

        // Confirm "vory.bot" is our custom asset symbol, not a built-in SF Symbol.
        #expect(UIImage(systemName: "vory.bot") == nil)

        // UIImage(named: "vory.bot") loads from the main bundle as a compiled custom symbol image.
        let mainSymbol = try #require(
            UIImage(named: "vory.bot", in: .main, with: nil),
            "Custom symbol 'vory.bot' must load from Bundle.main"
        )
        #expect(mainSymbol.isSymbolImage, "Custom symbol 'vory.bot' must have isSymbolImage == true")
        #expect(mainSymbol.size.width > 0 && mainSymbol.size.height > 0)

        let defaultLoaded = try #require(
            UIImage(named: "vory.bot"),
            "UIImage(named: \"vory.bot\") must load from the main bundle"
        )
        #expect(defaultLoaded.isSymbolImage, "UIImage(named: \"vory.bot\").isSymbolImage must be true")

        // Verify UIKit natively scales the compiled symbol across symbol configurations and matches
        // peer tab symbol optical proportions (shape B cloud is wider than tall and fills cap height).
        let smallCfg = UIImage.SymbolConfiguration(pointSize: 16, weight: .regular, scale: .medium)
        let largeCfg = UIImage.SymbolConfiguration(pointSize: 32, weight: .regular, scale: .medium)
        let smallImg = try #require(UIImage(named: "vory.bot", in: .main, with: smallCfg))
        let largeImg = try #require(UIImage(named: "vory.bot", in: .main, with: largeCfg))
        #expect(smallImg.isSymbolImage)
        #expect(largeImg.isSymbolImage)
        #expect(largeImg.size.width > smallImg.size.width)
        #expect(largeImg.size.height > smallImg.size.height)
        #expect(largeImg.size.width > largeImg.size.height)

        let peerHouse = try #require(UIImage(systemName: "house.fill", withConfiguration: largeCfg))
        #expect(largeImg.size.height >= peerHouse.size.height * 0.85,
                "vory.bot height (\(largeImg.size.height)) should match peer house.fill (\(peerHouse.size.height))")
        #expect(largeImg.size.width >= peerHouse.size.width * 0.85,
                "vory.bot width (\(largeImg.size.width)) should match peer house.fill (\(peerHouse.size.width))")
    }

    @MainActor
    @Test func duoAllTwelveTabIconsRenderEqualInkSizeInLightAndDark() throws {
        let allTabs = AppModel.AppTab.allCases
        try #require(allTabs.count == 12)
        // Negative control: nonexistent SF Symbol must return nil rather than a placeholder.
        #expect(UIImage(systemName: "vory.nonexistent.symbol.check") == nil)

        struct InkMeasurement {
            let tab: AppModel.AppTab
            let symbolName: String
            let pointSize: CGFloat
            let inkWidthPx: Int
            let inkHeightPx: Int
            let inkWidthPt: Double
            let inkHeightPt: Double
            let meanPt: Double
            let inkPixels: Int
            let alphaMask: [UInt8]
            let meanOpaqueLuminance: Double
        }

        let scale: CGFloat = 3.0
        let padPt: CGFloat = 10.0

        func measureAlphaInk(
            of image: UIImage,
            traits: UITraitCollection,
            canvasSize: CGSize
        ) throws -> (wPx: Int, hPx: Int, inkPx: Int, alphaMask: [UInt8], meanLum: Double) {
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = scale
            format.opaque = false
            format.preferredRange = .standard
            let tint = UIColor.label.resolvedColor(with: traits)
            let tinted = image.withTintColor(tint, renderingMode: .alwaysOriginal)
            let origin = CGPoint(
                x: (canvasSize.width - image.size.width) / 2.0,
                y: (canvasSize.height - image.size.height) / 2.0
            )
            let rendered = UIGraphicsImageRenderer(size: canvasSize, format: format).image { _ in
                traits.performAsCurrent {
                    tinted.draw(at: origin)
                }
            }
            let cg = try #require(rendered.cgImage)
            let pxW = cg.width
            let pxH = cg.height
            try #require(pxW > 0 && pxH > 0)

            var rgba = [UInt8](repeating: 0, count: pxW * pxH * 4)
            let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            let drew = rgba.withUnsafeMutableBytes { buf -> Bool in
                guard let base = buf.baseAddress,
                      let ctx = CGContext(
                          data: base,
                          width: pxW,
                          height: pxH,
                          bitsPerComponent: 8,
                          bytesPerRow: pxW * 4,
                          space: CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: bitmapInfo
                      ) else {
                    return false
                }
                ctx.clear(CGRect(x: 0, y: 0, width: pxW, height: pxH))
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: pxW, height: pxH))
                return true
            }
            try #require(drew)

            var minX = pxW
            var maxX = -1
            var minY = pxH
            var maxY = -1
            var inkPx = 0
            var opaqueCount = 0
            var lumSum = 0.0
            var alphaMask = [UInt8](repeating: 0, count: pxW * pxH)

            for y in 0..<pxH {
                let rowStart = y * pxW
                for x in 0..<pxW {
                    let idx = (rowStart + x) * 4
                    let a = rgba[idx + 3]
                    alphaMask[rowStart + x] = a
                    if a >= 8 {
                        inkPx += 1
                        if x < minX { minX = x }
                        if x > maxX { maxX = x }
                        if y < minY { minY = y }
                        if y > maxY { maxY = y }
                    }
                    if a >= 200 {
                        let aNorm = Double(a) / 255.0
                        let r = min(1.0, (Double(rgba[idx]) / 255.0) / aNorm)
                        let g = min(1.0, (Double(rgba[idx + 1]) / 255.0) / aNorm)
                        let b = min(1.0, (Double(rgba[idx + 2]) / 255.0) / aNorm)
                        lumSum += 0.2126 * r + 0.7152 * g + 0.0722 * b
                        opaqueCount += 1
                    }
                }
            }

            let wPx = maxX >= minX ? (maxX - minX + 1) : 0
            let hPx = maxY >= minY ? (maxY - minY + 1) : 0
            let meanLum = opaqueCount > 0 ? lumSum / Double(opaqueCount) : -1.0
            return (wPx, hPx, inkPx, alphaMask, meanLum)
        }

        let styles: [(name: String, style: UIUserInterfaceStyle)] = [
            ("light", .light),
            ("dark", .dark),
        ]

        for (lookName, style) in styles {
            let traits = UITraitCollection(traitsFrom: [
                UITraitCollection(userInterfaceStyle: style),
                UITraitCollection(displayScale: scale),
            ])
            let placeholderCfg = UIImage.SymbolConfiguration(pointSize: 22, weight: .regular, scale: .medium)
                .withTraitCollection(traits)
            let placeholderImage = try #require(
                UIImage(systemName: "questionmark.square.dashed", withConfiguration: placeholderCfg)
            )
            let fixedCanvas = CGSize(width: 64, height: 64)
            let placeholderInk = try measureAlphaInk(of: placeholderImage, traits: traits, canvasSize: fixedCanvas)

            var measurements: [InkMeasurement] = []
            for tab in allTabs {
                let symbolName = DuoTabLabel.tabBarSymbolName(for: tab)
                let pt = DuoTabLabel.pointSize(for: tab)
                let cfg = DuoTabLabel.symbolConfiguration(for: tab)

                if tab == .bots {
                    #expect(DuoTabLabel.iconSource(for: tab) == .customSymbol("vory.bot"))
                    #expect(symbolName == "vory.bot")
                    #expect(UIImage(systemName: "vory.bot") == nil)
                } else {
                    let duoSymbol = tab.symbol(isDuo: true)
                    #expect(DuoTabLabel.iconSource(for: tab) == .systemSymbol(duoSymbol))
                    let expectedName: String
                    if !duoSymbol.hasSuffix(".fill"), UIImage(systemName: "\(duoSymbol).fill") != nil {
                        expectedName = "\(duoSymbol).fill"
                    } else {
                        expectedName = duoSymbol
                    }
                    #expect(symbolName == expectedName,
                            "Tab '\(tab.rawValue)' must use stock tab-bar variant '\(expectedName)', got '\(symbolName)'")
                    #expect(UIImage(systemName: expectedName, withConfiguration: cfg) != nil,
                            "SF Symbol '\(expectedName)' must resolve directly without fallback")
                }

                let image = try #require(
                    DuoTabLabel.tabImage(for: tab, compatibleWith: traits),
                    "\(lookName) Duo tab image missing for '\(tab.rawValue)' (\(symbolName))"
                )
                #expect(image.isSymbolImage, "\(lookName) tab '\(tab.rawValue)' must remain a stock symbol image")
                #expect(image.renderingMode == .alwaysTemplate,
                        "\(lookName) tab '\(tab.rawValue)' must keep template rendering mode for stock tab tinting")
                #expect(image.size.width > 0 && image.size.height > 0)

                let canvas = CGSize(
                    width: max(fixedCanvas.width, ceil(image.size.width) + padPt * 2),
                    height: max(fixedCanvas.height, ceil(image.size.height) + padPt * 2)
                )
                let measured = try measureAlphaInk(of: image, traits: traits, canvasSize: canvas)
                #expect(measured.inkPx > 0, "\(lookName) tab '\(tab.rawValue)' (\(symbolName)) rendered blank")
                #expect(measured.wPx > 12 && measured.hPx > 12,
                        "\(lookName) tab '\(tab.rawValue)' (\(symbolName)) ink bounds unexpectedly tiny: \(measured.wPx)x\(measured.hPx)px")

                if canvas == fixedCanvas {
                    #expect(measured.alphaMask != placeholderInk.alphaMask,
                            "\(lookName) tab '\(tab.rawValue)' (\(symbolName)) matched placeholder glyph")
                }
                if style == .light {
                    #expect(measured.meanLum >= 0 && measured.meanLum < 0.2,
                            "Light mode ink for '\(tab.rawValue)' must resolve dark, got lum=\(measured.meanLum)")
                } else {
                    #expect(measured.meanLum > 0.8,
                            "Dark mode ink for '\(tab.rawValue)' must resolve light, got lum=\(measured.meanLum)")
                }

                let wPt = Double(measured.wPx) / Double(scale)
                let hPt = Double(measured.hPx) / Double(scale)
                let meanPt = (wPt + hPt) / 2.0
                measurements.append(InkMeasurement(
                    tab: tab,
                    symbolName: symbolName,
                    pointSize: pt,
                    inkWidthPx: measured.wPx,
                    inkHeightPx: measured.hPx,
                    inkWidthPt: wPt,
                    inkHeightPt: hPt,
                    meanPt: meanPt,
                    inkPixels: measured.inkPx,
                    alphaMask: measured.alphaMask,
                    meanOpaqueLuminance: measured.meanLum
                ))
            }

            let sortedMeans = measurements.map(\.meanPt).sorted()
            try #require(sortedMeans.count == 12)
            let median = (sortedMeans[5] + sortedMeans[6]) / 2.0
            #expect(median > 18.0 && median < 32.0, "\(lookName) 12-tab median \(median)pt out of expected tab-bar range")

            for m in measurements {
                let deltaFrac = (m.meanPt - median) / median
                let deltaPct = deltaFrac * 100.0
                print(String(
                    format: "DUO_TAB_ICON_SIZE %@ %@ symbol=%@ pt=%.1f ink=%.2fx%.2fpt (%dx%dpx@3x) mean=%.2fpt median=%.2fpt delta=%+.2f%% inkPx=%d",
                    lookName, m.tab.rawValue, m.symbolName, Double(m.pointSize),
                    m.inkWidthPt, m.inkHeightPt, m.inkWidthPx, m.inkHeightPx,
                    m.meanPt, median, deltaPct, m.inkPixels
                ))
                #expect(
                    abs(deltaFrac) <= 0.03,
                    "\(lookName) tab '\(m.tab.rawValue)' (\(m.symbolName), \(m.pointSize)pt) mean=\(String(format: "%.2f", m.meanPt))pt is \(String(format: "%+.2f%%", deltaPct)) from 12-tab median \(String(format: "%.2f", median))pt (must be within +/-3.0%)"
                )
            }
        }
    }

    @MainActor
    @Test func duoStripBotPickerShowsAvatarImageNotSystemSymbolAndKeepsBotLabel() throws {
        // Accessibility label / stock Menu title stays "Bot: <name>".
        #expect(DuoProfileMenuButton.accessibilityLabel(for: "Hermes") == "Bot: Hermes")
        #expect(DuoProfileMenuButton.accessibilityLabel(for: "Sprout") == "Bot: Sprout")
        #expect(DuoProfileMenuButton.avatarSize == 26)

        // Stock Menu label is statically a Label<Text, Image> (not a custom SwiftUI view like BarFaceCircle),
        // with the bot's own rendered original UIImage (colors & glass), NOT a system symbol.
        for scheme in [ColorScheme.light, ColorScheme.dark] {
            let label: Label<Text, Image> = DuoProfileMenuButton.menuLabel(profile: "default", botName: "Hermes", scheme: scheme)
            _ = label
            let avatar = DuoProfileMenuButton.avatarImage(profile: "default", scheme: scheme)
            #expect(!avatar.isSymbolImage, "Bot picker must show the bot avatar image, not a system symbol")
            #expect(avatar.renderingMode == .alwaysOriginal, "Bot picker avatar must preserve original colors and glass")
            #expect(avatar.cgImage != nil)
            #expect(avatar.size.width >= 25 && avatar.size.width <= 27)
            #expect(avatar.size.height >= 25 && avatar.size.height <= 27)
        }

        #if DEBUG
        // Positive & negative control for the DEBUG strip image classifier used by DuoStockTabsUITests.
        let avatarBtn = UIButton(type: .custom)
        avatarBtn.setImage(DuoProfileMenuButton.avatarImage(profile: "default", scheme: .light), for: .normal)
        avatarBtn.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        avatarBtn.layoutIfNeeded()
        #expect(DuoStripImageProbe.classify(in: avatarBtn).kind == "avatar")

        let symbolBtn = UIButton(type: .system)
        symbolBtn.setImage(UIImage(systemName: "person.crop.circle"), for: .normal)
        symbolBtn.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        symbolBtn.layoutIfNeeded()
        #expect(DuoStripImageProbe.classify(in: symbolBtn).kind == "symbol")

        // Host the stock Label<Text, Image> menu label inside a visible scene window and verify it renders
        // an original avatar image (never a system symbol).
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 120, height: 120)
        let host = UIHostingController(
            rootView: DuoProfileMenuButton.menuLabel(profile: "default", botName: "Hermes", scheme: .light)
                .labelStyle(.iconOnly)
        )
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.frame = window.bounds
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        host.view.layoutIfNeeded()

        let hostedKind = DuoStripImageProbe.classify(in: host.view).kind
        #expect(hostedKind != "symbol", "Hosted stock bot menu label must never render as a system symbol")
        #expect(hostedKind == "avatar" || hostedKind == "avatar-layer" || hostedKind == "avatar-hosted" || hostedKind == "bitmap",
                "Hosted stock bot menu label must render an avatar image, got '\(hostedKind)'")
        #endif
    }

    @MainActor
    @Test func duoStripSearchComposeAndMoreUsePrimaryTintWhileBackAndFilterKeepStockLook() throws {
        // Search, Compose, and Chat options (`chat.more`) use `.primary` (black in light mode,
        // white in dark mode), never accent blue.
        #expect(DuoStripStyle.actionTint == .primary)
        #expect(DuoSearchToolbarButton(action: {}).tint == .primary)
        #expect(DuoComposeToolbarButton().tint == .primary)
        #expect(DuoMoreToolbarButton(menuContent: { EmptyView() }).tint == .primary)

        #expect(DuoStripStyle.usesPrimaryTint(for: "chats.search"))
        #expect(DuoStripStyle.usesPrimaryTint(for: "chats.new"))
        #expect(DuoStripStyle.usesPrimaryTint(for: "chat.more"))
        #expect(!DuoStripStyle.usesPrimaryTint(for: "chat.back"))
        #expect(!DuoStripStyle.usesPrimaryTint(for: "chats.view"))

        let lightTraits = UITraitCollection(userInterfaceStyle: .light)
        let darkTraits = UITraitCollection(userInterfaceStyle: .dark)
        let resolvedLight = UIColor(DuoStripStyle.actionTint).resolvedColor(with: lightTraits)
        let resolvedDark = UIColor(DuoStripStyle.actionTint).resolvedColor(with: darkTraits)

        var lr: CGFloat = 0, lg: CGFloat = 0, lb: CGFloat = 0, la: CGFloat = 0
        try #require(resolvedLight.getRed(&lr, green: &lg, blue: &lb, alpha: &la))
        #expect(lr < 0.05 && lg < 0.05 && lb < 0.05 && la > 0.95,
                "Light mode strip Search/Compose/More tint must resolve to black, got (\(lr), \(lg), \(lb), \(la))")

        var dr: CGFloat = 0, dg: CGFloat = 0, db: CGFloat = 0, da: CGFloat = 0
        try #require(resolvedDark.getRed(&dr, green: &dg, blue: &db, alpha: &da))
        #expect(dr > 0.95 && dg > 0.95 && db > 0.95 && da > 0.95,
                "Dark mode strip Search/Compose/More tint must resolve to white, got (\(dr), \(dg), \(db), \(da))")

        // Host Search, Compose, and More in NavigationStacks under an app-wide blue tint in a visible
        // scene window and verify every UIKit bar button tintColor resolves to primary (never accent blue).
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let model = AppModel()
        func verifyNeutralBarTint<V: View>(_ content: V, style: UIUserInterfaceStyle, label: String) {
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 400, height: 600)
            window.overrideUserInterfaceStyle = style
            let host = UIHostingController(
                rootView: content
                    .environment(model)
                    .tint(AppTheme.accent("blue").color)
            )
            window.rootViewController = host
            window.isHidden = false
            defer { window.isHidden = true }
            host.view.frame = window.bounds
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            host.view.layoutIfNeeded()

            var queue: [UIViewController] = [host]
            var nav: UINavigationController?
            while !queue.isEmpty {
                let vc = queue.removeFirst()
                if let found = vc as? UINavigationController { nav = found; break }
                queue.append(contentsOf: vc.children)
            }
            if let item = nav?.topViewController?.navigationItem {
                let groups = item.leadingItemGroups + item.trailingItemGroups + (item.pinnedTrailingGroup.map { [$0] } ?? [])
                let items = groups.flatMap(\.barButtonItems) + (item.leftBarButtonItems ?? []) + (item.rightBarButtonItems ?? [])
                var seen = Set<ObjectIdentifier>()
                for barItem in items where seen.insert(ObjectIdentifier(barItem)).inserted {
                    if let tint = barItem.tintColor {
                        let resolved = tint.resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
                        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                        if resolved.getRed(&r, green: &g, blue: &b, alpha: &a) {
                            #expect(abs(r - b) < 0.1,
                                    "\(label) bar button tint must be neutral primary, not blue (\(r), \(g), \(b))")
                        }
                    }
                }
            }
        }

        for style in [UIUserInterfaceStyle.light, UIUserInterfaceStyle.dark] {
            let rootStrip = NavigationStack {
                Color.clear.toolbar {
                    ToolbarItem(id: DuoStripItemID.search, placement: .topBarLeading) {
                        DuoSearchToolbarButton {}
                    }
                    ToolbarItem(id: DuoStripItemID.trailing, placement: .topBarTrailing) {
                        DuoComposeToolbarButton()
                    }
                }
            }
            verifyNeutralBarTint(rootStrip, style: style, label: "Strip Search/Compose")

            let chatStrip = NavigationStack {
                Color.clear.toolbar {
                    ToolbarItem(id: DuoStripItemID.trailing, placement: .topBarTrailing) {
                        DuoMoreToolbarButton {
                            Button("Rename chat") {}
                        }
                    }
                }
            }
            verifyNeutralBarTint(chatStrip, style: style, label: "Strip Chat options (chat.more)")
        }
    }

    @MainActor
    @Test func interactivePopEnablerLeavesStockNavUntouchedOnDuoAndInstallsOnNonDuo() throws {
        let previous = DuoState.shared.isDuo
        defer { DuoState.shared.isDuo = previous }

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 466, height: 678)
        let rootVC = UIViewController()
        let chatVC = UIViewController()
        let nav = UINavigationController(rootViewController: rootVC)
        window.rootViewController = nav
        window.isHidden = false
        defer { window.isHidden = true }
        nav.loadViewIfNeeded()
        nav.pushViewController(chatVC, animated: false)
        nav.view.layoutIfNeeded()

        // On Duo: InteractivePopEnabler leaves UIKit's own interactivePopGestureRecognizer delegate untouched
        // and does not install a competing vory.fullScreenPop pan.
        DuoState.shared.isDuo = true
        InteractivePopEnabler.apply(to: nav)
        let duoDelegateIsFullScreenPop = nav.interactivePopGestureRecognizer?.delegate is FullScreenPop
        let duoHasPan = nav.view.gestureRecognizers?.contains { $0.name == "vory.fullScreenPop" } == true
        #expect(!duoDelegateIsFullScreenPop)
        #expect(!duoHasPan)

        // Also stays untouched whenever hosted inside a UITabBarController (Duo cold launch before DuoState latches).
        DuoState.shared.isDuo = false
        let tbc = UITabBarController()
        let tabNav = UINavigationController(rootViewController: UIViewController())
        tbc.setViewControllers([tabNav], animated: false)
        tabNav.loadViewIfNeeded()
        InteractivePopEnabler.apply(to: tabNav)
        let tabDelegateIsFullScreenPop = tabNav.interactivePopGestureRecognizer?.delegate is FullScreenPop
        #expect(!tabDelegateIsFullScreenPop)

        #if DEBUG
        // DEBUG PopProbe reports all required navigation-controller fields and ObjectIdentifier match.
        PopProbe.recordEnablerNav(nav, force: true)
        defer { PopProbe.recordEnablerNav(nil, force: true) }
        let report = PopProbe.readout(in: window)
        #expect(report.contains("vcCount=2"))
        #expect(report.contains("hidesBack=false"))
        #expect(report.contains("edgeEnabled="))
        #expect(report.contains("edgeDelegate="))
        #expect(report.contains("isFullScreenPop=false"))
        #expect(report.contains("contentPop=exists:"))
        #expect(report.contains("hasFullScreenPan=false"))
        #expect(report.contains("sameNav=true"))
        #expect(report.hasPrefix("swipesBegan=0 swipeFarthest=0.00 "))
        #endif

        // On non-Duo iPhones (not in a UITabBarController): FullScreenPop still installs as before.
        DuoState.shared.isDuo = false
        InteractivePopEnabler.apply(to: nav)
        let nonDuoDelegateIsFullScreenPop = nav.interactivePopGestureRecognizer?.delegate is FullScreenPop
        let nonDuoEdgeEnabled = nav.interactivePopGestureRecognizer?.isEnabled == true
        #expect(nonDuoDelegateIsFullScreenPop)
        #expect(nonDuoEdgeEnabled)
    }

    @MainActor
    @Test func duoStockBackButtonExposesVoiceOverLabel() throws {
        let previous = DuoState.shared.isDuo
        defer { DuoState.shared.isDuo = previous }

        // 1. Duo root with navigation title ("Chats") -> stock backBarButtonItem carries "Chats",
        //    minimal display mode, stock "BackButton" identifier, no customView, and keeps hidesBackButton false.
        DuoState.shared.isDuo = true
        let chatsRoot = UIViewController()
        chatsRoot.navigationItem.title = "Chats"
        let chatVC = UIViewController()
        let duoNav = UINavigationController(rootViewController: chatsRoot)
        duoNav.loadViewIfNeeded()
        InteractivePopEnabler.apply(to: duoNav)
        duoNav.pushViewController(chatVC, animated: false)
        InteractivePopEnabler.apply(to: duoNav)

        let chatsBack = try #require(chatsRoot.navigationItem.backBarButtonItem)
        let isPlainBarItem = type(of: chatsBack) == UIBarButtonItem.self
        #expect(isPlainBarItem)
        #expect(chatsBack.customView == nil)
        #expect(chatsBack.title == "Chats")
        #expect(chatsBack.accessibilityLabel == "Chats")
        #expect(chatsBack.accessibilityIdentifier == "BackButton")
        #expect(chatsRoot.navigationItem.backButtonTitle == "Chats")
        #expect(chatsRoot.navigationItem.backButtonDisplayMode == .minimal)
        #expect(!chatVC.navigationItem.hidesBackButton)

        // 2. Duo root with empty/nil title (e.g. after .toolbar(removing: .title)) -> falls back to "Back",
        //    and updates live if the root title later becomes "Chats".
        let untitledRoot = UIViewController()
        untitledRoot.navigationItem.title = nil
        let untitledNav = UINavigationController(rootViewController: untitledRoot)
        untitledNav.loadViewIfNeeded()
        InteractivePopEnabler.apply(to: untitledNav)

        let fallbackBack = try #require(untitledRoot.navigationItem.backBarButtonItem)
        #expect(fallbackBack.title == "Back")
        #expect(fallbackBack.accessibilityLabel == "Back")
        #expect(fallbackBack.accessibilityIdentifier == "BackButton")
        #expect(untitledRoot.navigationItem.backButtonTitle == "Back")

        untitledRoot.navigationItem.title = "Chats"
        InteractivePopEnabler.apply(to: untitledNav)
        let updatedBack = try #require(untitledRoot.navigationItem.backBarButtonItem)
        #expect(ObjectIdentifier(updatedBack) == ObjectIdentifier(fallbackBack))
        #expect(updatedBack.title == "Chats")
        #expect(updatedBack.accessibilityLabel == "Chats")
        #expect(untitledRoot.navigationItem.backButtonTitle == "Chats")

        // 3. Pre-existing custom backBarButtonItem is never overwritten.
        let customRoot = UIViewController()
        let customBack = UIBarButtonItem(title: "Custom", style: .plain, target: nil, action: nil)
        customRoot.navigationItem.backBarButtonItem = customBack
        let customNav = UINavigationController(rootViewController: customRoot)
        customNav.loadViewIfNeeded()
        InteractivePopEnabler.apply(to: customNav)
        let keptBack = try #require(customRoot.navigationItem.backBarButtonItem)
        #expect(ObjectIdentifier(keptBack) == ObjectIdentifier(customBack))
        #expect(keptBack.title == "Custom")

        // 4. Non-Duo iPhone (not inside a UITabBarController): backBarButtonItem stays untouched (nil).
        DuoState.shared.isDuo = false
        let phoneRoot = UIViewController()
        phoneRoot.navigationItem.title = "Chats"
        let phoneNav = UINavigationController(rootViewController: phoneRoot)
        phoneNav.loadViewIfNeeded()
        InteractivePopEnabler.apply(to: phoneNav)
        #expect(phoneRoot.navigationItem.backBarButtonItem == nil)
        #expect(phoneRoot.navigationItem.backButtonTitle == nil)
        #expect(phoneRoot.navigationItem.backButtonDisplayMode == .default)

        // 5. The same phone under Apple's tab bar: also nothing of ours, or the bar empties Back after each push.
        let barRoot = UIViewController()
        barRoot.navigationItem.title = "Chats"
        let barNav = UINavigationController(rootViewController: barRoot)
        let tabs = UITabBarController()
        tabs.setViewControllers([barNav], animated: false)
        barNav.loadViewIfNeeded()
        try #require(barNav.tabBarController === tabs)
        InteractivePopEnabler.apply(to: barNav)
        #expect(barRoot.navigationItem.backBarButtonItem == nil)
        #expect(barRoot.navigationItem.backButtonTitle == nil)
        #expect(barRoot.navigationItem.backButtonDisplayMode == .default)
    }

    @MainActor
    @Test func duoComposeSheetNeverChangesSelectedTabOnAnyTab() throws {
        let prevSheet = DuoState.shared.composeSheet
        let prevPending = DuoState.shared.pendingComposePush
        let prevPushes = DuoState.shared.composedPushByTab
        defer {
            DuoState.shared.composeSheet = prevSheet
            DuoState.shared.pendingComposePush = prevPending
            DuoState.shared.composedPushByTab = prevPushes
        }

        #expect(DuoComposeSheetBehavior.afterFirstMessage == .closeAndPushOnCurrentTab)

        let model = AppModel()
        model.composeProfile = "gizmo"

        for tab in [AppModel.AppTab.dashboard, .chats, .bots, .settings] {
            model.selectedTab = tab
            model.composeReturnTab = nil
            model.chatPath = NavigationPath()
            DuoState.shared.composeSheet = nil
            DuoState.shared.pendingComposePush = nil
            DuoState.shared.composedPushByTab = [:]

            // Opening Compose (tap, options, voice) keeps selectedTab unchanged and captures sourceTab.
            model.duoStartNewChat()
            #expect(model.selectedTab == tab)
            #expect(model.composeReturnTab == nil)
            let quickReq = try #require(DuoState.shared.composeSheet)
            #expect(quickReq.mode == .quick)
            #expect(quickReq.sourceTab == tab)
            if tab == .bots {
                #expect(quickReq.initialProfile == "gizmo")
            }

            // Canceling without sending consumes nothing and pushes nothing.
            DuoState.shared.composeSheet = nil
            model.consumePendingComposePush()
            #expect(model.selectedTab == tab)
            #expect(DuoState.shared.composedPushByTab.isEmpty)
            #expect(model.chatPath.isEmpty)

            model.duoStartNewChatSheet()
            #expect(model.selectedTab == tab)
            #expect(model.composeReturnTab == nil)
            let optReq = try #require(DuoState.shared.composeSheet)
            #expect(optReq.mode == .options)
            // Addressed to the bot whose page is in front on Bots, to nobody on any other tab.
            #expect(optReq.initialProfile == (tab == .bots ? "gizmo" : nil))
            #expect(optReq.sourceTab == tab)

            DuoState.shared.composeSheet = nil
            model.duoStartVoiceChat("atlas")
            #expect(model.selectedTab == tab)
            #expect(model.composeReturnTab == nil)
            let voiceReq = try #require(DuoState.shared.composeSheet)
            #expect(voiceReq.mode == .voice)
            #expect(voiceReq.initialProfile == "atlas")
            #expect(voiceReq.sourceTab == tab)

            // Sending stages the push until sheet dismissal completes (no overlapping push).
            model.stageComposedStart(
                .chat(profile: "atlas", text: "Hello from \(tab.rawValue)", attachments: [], cwd: nil, voice: false, model: nil, reasoning: nil),
                on: tab
            )
            #expect(DuoState.shared.pendingComposePush?.tab == tab)
            #expect(DuoState.shared.composedPushByTab[tab] == nil)
            #expect(model.chatPath.isEmpty)

            // After dismissal finishes, the chat pushes onto the originating tab without changing selectedTab.
            model.consumePendingComposePush()
            #expect(DuoState.shared.pendingComposePush == nil)
            #expect(model.selectedTab == tab)
            if tab == .chats {
                #expect(model.chatPath.count == 1)
                #expect(DuoState.shared.composedPushByTab[.chats] == nil)
            } else {
                #expect(model.chatPath.isEmpty)
                let pushed = try #require(DuoState.shared.composedPushByTab[tab])
                guard case .chat(let route) = pushed else {
                    Issue.record("Expected chat route pushed on \(tab.rawValue)")
                    return
                }
                #expect(route.profile == "atlas")
                #expect(route.initialText == "Hello from \(tab.rawValue)")
                #expect(!route.startVoice)
                #expect(route.token != nil)

                // Voice mode from Compose follows the same push rule once started, with a distinct token.
                let firstToken = route.token
                model.stageComposedStart(
                    .chat(profile: "atlas", text: "", attachments: [], cwd: nil, voice: true, model: nil, reasoning: nil),
                    on: tab
                )
                model.consumePendingComposePush()
                #expect(model.selectedTab == tab)
                let voicePushed = try #require(DuoState.shared.composedPushByTab[tab])
                guard case .chat(let voiceRoute) = voicePushed else {
                    Issue.record("Expected voice chat route pushed on \(tab.rawValue)")
                    return
                }
                #expect(voiceRoute.startVoice)
                #expect(voiceRoute.profile == "atlas")
                #expect(voiceRoute.token != firstToken)
            }
        }
    }

    @MainActor
    @Test func duoTabBarHiderUsesStockHidesBottomBarWhenPushed() {
        let root = UIViewController()
        let nav = UINavigationController(rootViewController: root)
        let tbc = UITabBarController()
        tbc.viewControllers = [nav]
        tbc.loadViewIfNeeded()

        let dest = UIViewController()
        dest.loadViewIfNeeded()
        let hider = DuoTabBarHider.Controller(active: true)
        dest.addChild(hider)
        dest.view.addSubview(hider.view)
        hider.didMove(toParent: dest)

        nav.pushViewController(dest, animated: false)
        hider.didMove(toParent: dest)
        #expect(dest.hidesBottomBarWhenPushed == true)

        hider.setActive(false)
        #expect(dest.hidesBottomBarWhenPushed == false)

        hider.setActive(true)
        #expect(dest.hidesBottomBarWhenPushed == true)
    }

    @Test func replyBarKeyboardMotionParsesNotificationMetadataAndCurves() {
        // Duo-only keyboard-synced reply bar motion metadata parsing and SwiftUI curve mapping.
        let userInfo: [AnyHashable: Any] = [
            UIResponder.keyboardAnimationDurationUserInfoKey: NSNumber(value: 0.25),
            UIResponder.keyboardAnimationCurveUserInfoKey: NSNumber(value: 7),
            UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: CGRect(x: 0, y: 387, width: 466, height: 291)),
        ]
        let spec = ReplyBarKeyboardMotion.parse(userInfo: userInfo)
        #expect(abs(spec.duration - 0.25) < 0.0001)
        #expect(spec.curveRaw == 7)
        #expect(abs(spec.endHeight - 291) < 0.1)

        let fallback = ReplyBarKeyboardMotion.parse(userInfo: nil)
        #expect(abs(fallback.duration - 0.25) < 0.0001)
        #expect(fallback.curveRaw == 7)
        #expect(fallback.endHeight == 0)

        for curve in [0, 1, 2, 3, 7, 99] {
            _ = ReplyBarKeyboardMotion.animation(duration: 0.25, curveRaw: curve, reduceMotion: false)
            _ = ReplyBarKeyboardMotion.animation(duration: 0.25, curveRaw: curve, reduceMotion: true)
        }
        _ = ReplyBarKeyboardMotion.fallbackAnimation(reduceMotion: false)
        _ = ReplyBarKeyboardMotion.fallbackAnimation(reduceMotion: true)
    }

    @Test func composerKeyboardSyncGatedToDuoOnly() {
        // 1. Collapse focus rule: Duo reads keyboardExpanded; non-Duo iPhones and iPad follow focused directly (74 rule).
        let duoFocusedBeforeKeyboard = ReplyBarRules.collapses(.init(
            focused: ReplyBarKeyboardMotion.effectiveFocused(isDuo: true, focused: true, keyboardExpanded: false)
        ))
        #expect(duoFocusedBeforeKeyboard == true)

        let duoExpandedWithKeyboard = ReplyBarRules.collapses(.init(
            focused: ReplyBarKeyboardMotion.effectiveFocused(isDuo: true, focused: true, keyboardExpanded: true)
        ))
        #expect(duoExpandedWithKeyboard == false)

        let nonDuoFocusedBeforeKeyboard = ReplyBarRules.collapses(.init(
            focused: ReplyBarKeyboardMotion.effectiveFocused(isDuo: false, focused: true, keyboardExpanded: false)
        ))
        #expect(nonDuoFocusedBeforeKeyboard == false)

        let nonDuoUnfocusedEvenIfKeyboardExpanded = ReplyBarRules.collapses(.init(
            focused: ReplyBarKeyboardMotion.effectiveFocused(isDuo: false, focused: false, keyboardExpanded: true)
        ))
        #expect(nonDuoUnfocusedEvenIfKeyboardExpanded == true)

        // 2. PasteTextView.didMoveToWindow rule: Duo brings keyboard when focused && !isFirstResponder
        //    (unless a resign is in progress); non-Duo iPhones and iPad bring keyboard only on explicit wantsKeyboard (74 rule).
        #expect(PasteTextView.shouldBringKeyboardOnWindowMove(wantsKeyboard: false, duoKeyboardSync: true, focused: true, isFirstResponder: false) == true)
        #expect(PasteTextView.shouldBringKeyboardOnWindowMove(wantsKeyboard: false, duoKeyboardSync: true, focused: true, isFirstResponder: false, isResigning: true) == false)
        #expect(PasteTextView.shouldBringKeyboardOnWindowMove(wantsKeyboard: false, duoKeyboardSync: true, focused: true, isFirstResponder: true) == false)
        #expect(PasteTextView.shouldBringKeyboardOnWindowMove(wantsKeyboard: false, duoKeyboardSync: true, focused: false, isFirstResponder: false) == false)
        #expect(PasteTextView.shouldBringKeyboardOnWindowMove(wantsKeyboard: true, duoKeyboardSync: true, focused: false, isFirstResponder: false) == true)

        #expect(PasteTextView.shouldBringKeyboardOnWindowMove(wantsKeyboard: false, duoKeyboardSync: false, focused: true, isFirstResponder: false) == false)
        #expect(PasteTextView.shouldBringKeyboardOnWindowMove(wantsKeyboard: true, duoKeyboardSync: false, focused: false, isFirstResponder: false) == true)

        // 3. ComposerTextView.updateUIView focus rule: Duo suppresses re-focus while resigning;
        //    non-Duo iPhones and iPad keep 74's exact rule.
        #expect(ComposerTextView.shouldBecomeFirstResponder(duoKeyboardSync: true, focused: true, isFirstResponder: false, hasWindow: true, isResigning: false) == true)
        #expect(ComposerTextView.shouldBecomeFirstResponder(duoKeyboardSync: true, focused: true, isFirstResponder: false, hasWindow: true, isResigning: true) == false)
        #expect(ComposerTextView.shouldBecomeFirstResponder(duoKeyboardSync: true, focused: false, isFirstResponder: false, hasWindow: true, isResigning: false) == false)
        #expect(ComposerTextView.shouldBecomeFirstResponder(duoKeyboardSync: true, focused: true, isFirstResponder: true, hasWindow: true, isResigning: false) == false)
        #expect(ComposerTextView.shouldBecomeFirstResponder(duoKeyboardSync: true, focused: true, isFirstResponder: false, hasWindow: false, isResigning: false) == false)
        #expect(ComposerTextView.shouldBecomeFirstResponder(duoKeyboardSync: false, focused: true, isFirstResponder: false, hasWindow: true, isResigning: true) == true)

        // 4. Pill accessibility ID rule: Duo hides the mounted field's ID under the collapsed pill;
        //    non-Duo iPhones and iPad always keep accessibilityID (74 rule).
        #expect(ComposerTextView.effectiveAccessibilityID(duoKeyboardSync: true, hiddenForPill: true, accessibilityID: "composer.text") == nil)
        #expect(ComposerTextView.effectiveAccessibilityID(duoKeyboardSync: true, hiddenForPill: false, accessibilityID: "composer.text") == "composer.text")
        #expect(ComposerTextView.effectiveAccessibilityID(duoKeyboardSync: false, hiddenForPill: true, accessibilityID: "composer.text") == "composer.text")
        #expect(ComposerTextView.effectiveAccessibilityID(duoKeyboardSync: false, hiddenForPill: false, accessibilityID: "composer.text") == "composer.text")
        #expect(ComposerTextView.effectiveAccessibilityID(duoKeyboardSync: false, hiddenForPill: false, accessibilityID: nil) == nil)
    }

    @MainActor
    @Test func duoComposerTapOutResignSuppressesStaleRefocus() throws {
        @MainActor final class FieldState {
            var text = "Keep this draft"
            var focused = true
        }

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKey = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 466, height: 678)
        let root = UIViewController()
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previousKey?.makeKey()
        }

        // Duo path: resigning clears focused + wantsKeyboard, preserves draft text, and blocks stale re-focus.
        let duoState = FieldState()
        let duoParent = ComposerTextView(
            text: Binding(
                get: { MainActor.assumeIsolated { duoState.text } },
                set: { value in MainActor.assumeIsolated { duoState.text = value } }
            ),
            placeholder: "Type / for commands",
            focused: Binding(
                get: { MainActor.assumeIsolated { duoState.focused } },
                set: { value in MainActor.assumeIsolated { duoState.focused = value } }
            ),
            duoKeyboardSync: true
        )
        let duoCoord = duoParent.makeCoordinator()
        let duoField = PasteTextView(frame: CGRect(x: 12, y: 400, width: 320, height: 44))
        duoField.text = duoState.text
        duoField.delegate = duoCoord
        duoField.coordinator = duoCoord
        root.view.addSubview(duoField)
        defer { duoField.removeFromSuperview() }

        #expect(duoField.becomeFirstResponder())
        #expect(duoField.isFirstResponder)
        duoCoord.wantsKeyboard = true

        // Simulate a stale queued re-focus from updateUIView right before transcript tap resigns the field.
        DispatchQueue.main.async { [weak duoCoord, weak duoField] in
            guard let duoCoord, let duoField,
                  ComposerTextView.shouldBecomeFirstResponder(
                      duoKeyboardSync: true,
                      focused: duoCoord.parent.focused,
                      isFirstResponder: duoField.isFirstResponder,
                      hasWindow: duoField.window != nil,
                      isResigning: duoCoord.isResigning
                  ) else { return }
            duoField.becomeFirstResponder()
        }

        let resigned = duoField.resignFirstResponder()
        #expect(resigned)
        #expect(!duoField.isFirstResponder)
        #expect(!duoState.focused)
        #expect(!duoCoord.wantsKeyboard)
        #expect(!duoCoord.isResigning)
        #expect(duoField.text == "Keep this draft")
        #expect(duoState.text == "Keep this draft")

        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        #expect(!duoField.isFirstResponder, "Stale queued re-focus must not reopen the keyboard after transcript tap")
        #expect(!duoState.focused)
        #expect(duoField.text == "Keep this draft")

        // Non-Duo path (`duoKeyboardSync == false`): resignFirstResponder goes straight to super as in 74.
        let phoneState = FieldState()
        let phoneParent = ComposerTextView(
            text: Binding(
                get: { MainActor.assumeIsolated { phoneState.text } },
                set: { value in MainActor.assumeIsolated { phoneState.text = value } }
            ),
            placeholder: "Type / for commands",
            focused: Binding(
                get: { MainActor.assumeIsolated { phoneState.focused } },
                set: { value in MainActor.assumeIsolated { phoneState.focused = value } }
            ),
            duoKeyboardSync: false
        )
        let phoneCoord = phoneParent.makeCoordinator()
        let phoneField = PasteTextView(frame: CGRect(x: 12, y: 400, width: 320, height: 44))
        phoneField.text = phoneState.text
        phoneField.delegate = phoneCoord
        phoneField.coordinator = phoneCoord
        root.view.addSubview(phoneField)
        defer { phoneField.removeFromSuperview() }

        #expect(phoneField.becomeFirstResponder())
        #expect(phoneField.resignFirstResponder())
        #expect(!phoneField.isFirstResponder)
        #expect(!phoneState.focused)
        #expect(phoneField.text == "Keep this draft")
    }

    @MainActor
    @Test func duoBotPickerLocatorIdentifiesAndMeasuresVisibility() throws {
        #expect(DuoBotPickerLocator.isBotPickerIdentity(id: "chats.profile", label: nil))
        #expect(DuoBotPickerLocator.isBotPickerIdentity(id: nil, label: "Bot: Sprout"))
        #expect(!DuoBotPickerLocator.isBotPickerIdentity(id: "chats.search", label: "Search"))
        #expect(!DuoBotPickerLocator.isBotPickerIdentity(id: "chats.new", label: "New Chat"))
        #expect(!DuoBotPickerLocator.isBotPickerIdentity(id: "chat.more", label: "Chat options"))

        // Pure Search / Compose / other-strip-control identity helpers.
        #expect(DuoBotPickerLocator.isSearchIdentity(id: "chats.search", label: nil))
        #expect(DuoBotPickerLocator.isSearchIdentity(id: nil, label: "Search"))
        #expect(!DuoBotPickerLocator.isSearchIdentity(id: "chats.profile", label: "Bot: Sprout"))
        #expect(DuoBotPickerLocator.isComposeIdentity(id: "chats.new", label: nil))
        #expect(DuoBotPickerLocator.isComposeIdentity(id: nil, label: "New Chat"))
        #expect(!DuoBotPickerLocator.isComposeIdentity(id: "chat.more", label: "Chat options"))
        #expect(DuoBotPickerLocator.isOtherStripControlIdentity(id: "chats.search", label: nil))
        #expect(DuoBotPickerLocator.isOtherStripControlIdentity(id: "chats.new", label: nil))
        #expect(DuoBotPickerLocator.isOtherStripControlIdentity(id: "BackButton", label: nil))
        #expect(DuoBotPickerLocator.isOtherStripControlIdentity(id: "chat.more", label: nil))
        #expect(!DuoBotPickerLocator.isOtherStripControlIdentity(id: "chats.profile", label: "Bot: Sprout"))

        // Pure frame-match helpers accept single-slot button/platter frames and reject multi-item bar stacks.
        let slot = CGRect(x: 399, y: 235, width: 38, height: 38)
        #if DEBUG
        #expect(DuoBotPickerLocator.matchesPickerViewFrame(slot, controlFrame: slot))
        #expect(DuoBotPickerLocator.matchesPickerViewFrame(CGRect(x: 397, y: 233, width: 42, height: 42), controlFrame: slot))
        #expect(!DuoBotPickerLocator.matchesPickerViewFrame(CGRect(x: 396, y: 170, width: 44, height: 170), controlFrame: slot))
        #expect(!DuoBotPickerLocator.matchesPickerViewFrame(CGRect(x: 0, y: 0, width: 0, height: 0), controlFrame: slot))
        #endif

        #expect(DuoBotPickerLocator.isSingleSlotFrame(slot, matching: slot))
        #expect(DuoBotPickerLocator.isSingleSlotFrame(CGRect(x: 394, y: 230, width: 48, height: 48), matching: slot))
        #expect(!DuoBotPickerLocator.isSingleSlotFrame(CGRect(x: 396, y: 175, width: 44, height: 98), matching: slot))
        #expect(!DuoBotPickerLocator.isSingleSlotFrame(CGRect(x: 399, y: 295, width: 38, height: 38), matching: slot))
        #expect(!DuoBotPickerLocator.isSingleSlotFrame(CGRect(x: 0, y: 0, width: 0, height: 0), matching: slot))

        #expect(DuoBotPickerLocator.isSingleSlotHeight(slot))
        #expect(!DuoBotPickerLocator.isSingleSlotHeight(CGRect(x: 396, y: 170, width: 44, height: 170)))
        #expect(!DuoBotPickerLocator.isSingleSlotHeight(CGRect(x: 399, y: 235, width: 38, height: 0)))

        let band: (minX: CGFloat, maxX: CGFloat) = (382, 466)
        #expect(DuoBotPickerLocator.overlapsStripBand(slot, band: band))
        #expect(DuoBotPickerLocator.overlapsStripBand(CGRect(x: 0, y: 0, width: 466, height: 678), band: band))
        #expect(!DuoBotPickerLocator.overlapsStripBand(CGRect(x: 0, y: 0, width: 382, height: 678), band: band))
        #expect(DuoBotPickerLocator.isContainedInStripBand(CGRect(x: 396, y: 170, width: 44, height: 170), band: band))
        #expect(!DuoBotPickerLocator.isContainedInStripBand(CGRect(x: 396, y: 170, width: 44, height: 0), band: band))
        #expect(!DuoBotPickerLocator.isContainedInStripBand(CGRect(x: 0, y: 0, width: 466, height: 678), band: band))

        #if DEBUG
        // Pure frameShift helper measures largest move in points (center and edges).
        let composeSlot = CGRect(x: 399, y: 295, width: 38, height: 38)
        #expect(DuoBotPickerLocator.frameShift(from: composeSlot, to: composeSlot) == 0)
        #expect(abs(DuoBotPickerLocator.frameShift(from: composeSlot, to: slot) - 60.0) < 0.001)
        #expect(abs(DuoBotPickerLocator.frameShift(from: composeSlot, to: CGRect(x: 399, y: 295.5, width: 38, height: 38)) - 0.5) < 0.001)
        #expect(abs(DuoBotPickerLocator.frameShift(from: composeSlot, to: CGRect(x: 402, y: 299, width: 38, height: 38)) - 5.0) < 0.001)
        #expect(abs(DuoBotPickerLocator.frameShift(from: composeSlot, to: CGRect(x: 399, y: 295, width: 42, height: 38)) - 4.0) < 0.001)
        #endif

        // While an opacity animation runs, effectiveOpacity reads presentation layer opacity.
        #expect(DuoBotPickerLocator.effectiveOpacity(viewAlpha: 0, layerOpacity: 0, presentationOpacity: 0.45, hasActiveAnimations: true) > 0.4)
        #expect(DuoBotPickerLocator.effectiveOpacity(viewAlpha: 0, layerOpacity: 0, presentationOpacity: 0.005, hasActiveAnimations: true) <= 0.01)
        #expect(DuoBotPickerLocator.effectiveOpacity(viewAlpha: 0, layerOpacity: 0, presentationOpacity: 0.8, hasActiveAnimations: false) == 0)
        #expect(DuoBotPickerLocator.effectiveOpacity(viewAlpha: 1, layerOpacity: 1, presentationOpacity: nil, hasActiveAnimations: false) == 1)

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 466, height: 678)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true }

        let picker = UIButton(type: .custom)
        picker.accessibilityIdentifier = "chats.profile"
        picker.accessibilityLabel = "Bot: Sprout"
        picker.frame = CGRect(x: 400, y: 120, width: 44, height: 44)
        root.view.addSubview(picker)

        // outermostUniqueViews deduplicates by ObjectIdentifier and drops descendants of included wrappers.
        let wrapper = UIView(frame: CGRect(x: 396, y: 232, width: 44, height: 44))
        let inner = UIButton(type: .custom)
        inner.frame = CGRect(x: 3, y: 3, width: 38, height: 38)
        wrapper.addSubview(inner)
        let uniqueViews = DuoBotPickerLocator.outermostUniqueViews([inner, wrapper, inner, picker])
        #expect(uniqueViews.map(ObjectIdentifier.init) == [
            ObjectIdentifier(wrapper),
            ObjectIdentifier(picker),
        ])

        #expect(DuoBotPickerLocator.isEffectivelyVisible(picker, in: window))
        picker.alpha = 0
        #expect(!DuoBotPickerLocator.isEffectivelyVisible(picker, in: window))
        picker.alpha = 1
        #expect(DuoBotPickerLocator.isEffectivelyVisible(picker, in: window))
        picker.removeFromSuperview()
        #expect(!DuoBotPickerLocator.isEffectivelyVisible(picker, in: window))
    }

    @MainActor
    @Test func duoBotPickerLocatorFindsSingleSlotViewInZeroHeightVerticalBar() throws {
        @MainActor final class TrailingStripTestWindow: UIWindow {
            override var safeAreaInsets: UIEdgeInsets {
                UIEdgeInsets(top: 0, left: 0, bottom: 34, right: 84)
            }
        }

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = TrailingStripTestWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 466, height: 678)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true }

        // Zero-height vertical bar wrapper holding a multi-item strip stack (Search, Bot platter, Compose).
        let zeroBar = UIView(frame: .zero)
        let stack = UIView(frame: CGRect(x: 396, y: 170, width: 44, height: 170))
        let search = UIButton(type: .system)
        search.accessibilityIdentifier = "chats.search"
        search.accessibilityLabel = "Search"
        search.frame = CGRect(x: 3, y: 5, width: 38, height: 38)

        let botPlatter = UIView(frame: CGRect(x: 0, y: 62, width: 44, height: 44))
        let botButton = UIButton(type: .custom)
        botButton.accessibilityIdentifier = "chats.profile"
        botButton.accessibilityLabel = "Bot: Sprout"
        botButton.frame = CGRect(x: 3, y: 3, width: 38, height: 38)
        botPlatter.addSubview(botButton)

        let compose = UIButton(type: .system)
        compose.accessibilityIdentifier = "chats.new"
        compose.accessibilityLabel = "New Chat"
        compose.frame = CGRect(x: 3, y: 125, width: 38, height: 38)

        stack.addSubview(search)
        stack.addSubview(botPlatter)
        stack.addSubview(compose)
        zeroBar.addSubview(stack)
        root.view.addSubview(zeroBar)
        window.layoutIfNeeded()

        let found = DuoBotPickerLocator.pickerViews(in: window)
        let first = try #require(found.first)
        #expect(found.count == 1)
        #expect(ObjectIdentifier(first) == ObjectIdentifier(botPlatter))
        #expect(ObjectIdentifier(first) != ObjectIdentifier(stack))
        #expect(ObjectIdentifier(first) != ObjectIdentifier(search))
        #expect(ObjectIdentifier(first) != ObjectIdentifier(compose))

        #if DEBUG
        // Ancestor animation check detects opacity fade on parent platter and clears after removal.
        #expect(!DuoBotPickerLocator.hasActiveAnimationInAncestorChain(botButton, in: window))
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = Float(1)
        fade.toValue = Float(0)
        fade.duration = DuoBotPickerLocator.pushHideDuration
        botPlatter.layer.add(fade, forKey: DuoBotPickerLocator.fadeAnimationKey)
        #expect(DuoBotPickerLocator.hasActiveAnimationInAncestorChain(botButton, in: window))
        DuoBotPickerLocator.removeOpacityAnimations(from: botPlatter.layer)
        #expect(!DuoBotPickerLocator.hasActiveAnimationInAncestorChain(botButton, in: window))

        // Fading the single-slot platter leaves Search and Compose window frames unchanged (0.0 pt shift).
        let searchBefore = search.convert(search.bounds, to: window)
        let composeBefore = compose.convert(compose.bounds, to: window)
        botPlatter.alpha = 0
        window.layoutIfNeeded()
        #expect(DuoBotPickerLocator.frameShift(from: searchBefore, to: search.convert(search.bounds, to: window)) == 0)
        #expect(DuoBotPickerLocator.frameShift(from: composeBefore, to: compose.convert(compose.bounds, to: window)) == 0)
        #endif
    }

    @MainActor
    @Test func duoBotPickerFadeNeverFadesMoreGlassOutsideFirstScanAncestors() throws {
        @MainActor final class TrailingStripTestWindow: UIWindow {
            override var safeAreaInsets: UIEdgeInsets {
                UIEdgeInsets(top: 0, left: 0, bottom: 34, right: 84)
            }
        }
        @MainActor final class AXCountingView: UIView {
            var axQueryCount = 0
            override var accessibilityElements: [Any]? {
                get {
                    axQueryCount += 1
                    return super.accessibilityElements
                }
                set { super.accessibilityElements = newValue }
            }
            override func accessibilityElementCount() -> Int {
                axQueryCount += 1
                return super.accessibilityElementCount()
            }
        }

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = TrailingStripTestWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 466, height: 678)
        let rootVC = UIViewController()
        let nav = UINavigationController(rootViewController: rootVC)
        window.rootViewController = nav
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()

        // Content outside the strip band must never be asked for accessibility children.
        let outsideContent = AXCountingView(frame: CGRect(x: 0, y: 0, width: 382, height: 678))
        rootVC.view.addSubview(outsideContent)

        // Mount a strip container inside nav.navigationBar holding two sibling bar groups:
        // 1) pickerGroup with Search, Bot platter (single-slot), Compose
        // 2) incomingBarGroup with a stand-in for More's glass at the picker's exact slot (399, 235, 38, 38)
        let stripContainer = UIView(frame: nav.navigationBar.convert(CGRect(x: 382, y: 0, width: 84, height: 678), from: window))
        let pickerGroup = UIView(frame: CGRect(x: 14, y: 170, width: 44, height: 170))
        let search = UIButton(type: .system)
        search.accessibilityIdentifier = "chats.search"
        search.accessibilityLabel = "Search"
        search.frame = CGRect(x: 3, y: 5, width: 38, height: 38)

        let botPlatter = UIView(frame: CGRect(x: 0, y: 62, width: 44, height: 44))
        let botButton = UIButton(type: .custom)
        botButton.accessibilityIdentifier = "chats.profile"
        botButton.accessibilityLabel = "Bot: Sprout"
        botButton.frame = CGRect(x: 3, y: 3, width: 38, height: 38)
        botPlatter.addSubview(botButton)

        let compose = UIButton(type: .system)
        compose.accessibilityIdentifier = "chats.new"
        compose.accessibilityLabel = "New Chat"
        compose.frame = CGRect(x: 3, y: 125, width: 38, height: 38)

        pickerGroup.addSubview(search)
        pickerGroup.addSubview(botPlatter)
        pickerGroup.addSubview(compose)

        // Stand-in for chat's More glass sitting at the picker's exact slot (399, 235, 38, 38)
        // in another parent inside the same tall strip container.
        let incomingBarGroup = UIView(frame: CGRect(x: 14, y: 170, width: 44, height: 170))
        let moreGlass = UIView(frame: CGRect(x: 3, y: 65, width: 38, height: 38))
        incomingBarGroup.addSubview(moreGlass)

        stripContainer.addSubview(pickerGroup)
        stripContainer.addSubview(incomingBarGroup)
        nav.navigationBar.addSubview(stripContainer)
        window.layoutIfNeeded()

        let firstScan = DuoBotPickerLocator.scanPicker(in: window, nav: nav)
        #expect(outsideContent.axQueryCount == 0)
        #expect(firstScan.targets.map(ObjectIdentifier.init) == [ObjectIdentifier(botPlatter)])
        #expect(!firstScan.targets.contains { ObjectIdentifier($0) == ObjectIdentifier(moreGlass) })
        #expect(firstScan.singleSlotAncestors.allSatisfy {
            DuoBotPickerLocator.isSingleSlotHeight($0.convert($0.bounds, to: window))
        })

        // Simulate UIKit inserting a second More glass stand-in right before the alongside block runs,
        // even inside pickerGroup at the exact picker slot. Because the first scan found the picker,
        // resolveAlongsideTargets does not re-scan and never fades either More glass view.
        let lateMoreGlass = UIView(frame: CGRect(x: 3, y: 65, width: 38, height: 38))
        pickerGroup.addSubview(lateMoreGlass)
        window.layoutIfNeeded()

        let alongsideTargets = DuoBotPickerLocator.resolveAlongsideTargets(initialScan: firstScan, in: window)
        #expect(alongsideTargets.map(ObjectIdentifier.init) == [ObjectIdentifier(botPlatter)])

        let bridge = DuoChatsRootBarBridge.Controller(active: true)
        bridge.fadeBotPickerViews(alongsideTargets, animated: false, in: window, nav: nav)
        #expect(botPlatter.alpha == 0)
        #expect(moreGlass.alpha == 1)
        #expect(lateMoreGlass.alpha == 1)
        bridge.restoreHiddenBotPicker()
        #expect(botPlatter.alpha == 1)

        // Fallback path: even when targets is empty, tall ancestors (> 1 slot) are rejected and
        // single-slot views at the picker's slot outside the first scan's single-slot ancestors are never returned.
        let fallbackScan = DuoBotPickerLocator.PickerScan(
            targets: [],
            singleSlotAncestors: [botPlatter, pickerGroup, stripContainer]
        )
        let filtered = DuoBotPickerLocator.filterUnderSingleSlotAncestors(
            [botButton, moreGlass, lateMoreGlass],
            allowedAncestors: fallbackScan.singleSlotAncestors,
            in: window
        )
        #expect(filtered.map(ObjectIdentifier.init) == [ObjectIdentifier(botButton)])
        let fallbackTargets = DuoBotPickerLocator.resolveAlongsideTargets(initialScan: fallbackScan, in: window)
        #expect(fallbackTargets.map(ObjectIdentifier.init) == [ObjectIdentifier(botPlatter)])
        #expect(!fallbackTargets.contains { ObjectIdentifier($0) == ObjectIdentifier(moreGlass) })
        #expect(!fallbackTargets.contains { ObjectIdentifier($0) == ObjectIdentifier(lateMoreGlass) })

        // Real original alpha restore: a partially faded view restores to its real alpha, not 1.
        botPlatter.alpha = 0.25
        bridge.fadeBotPickerViews([botPlatter], animated: false, in: window, nav: nav)
        #expect(botPlatter.alpha == 0)
        bridge.restoreHiddenBotPicker()
        #expect(abs(botPlatter.alpha - 0.25) < 0.001)

        // Screen-coordinate conversion for UIAccessibilityElement.accessibilityFrame resolves picker view.
        botPlatter.removeFromSuperview()
        let axSlotHost = UIView(frame: CGRect(x: 14, y: 170, width: 44, height: 170))
        let unlabeledSlot = UIView(frame: CGRect(x: 3, y: 65, width: 38, height: 38))
        axSlotHost.addSubview(unlabeledSlot)
        let axElement = UIAccessibilityElement(accessibilityContainer: axSlotHost)
        axElement.accessibilityIdentifier = "chats.profile"
        axElement.accessibilityLabel = "Bot: Sprout"
        axElement.accessibilityFrame = UIAccessibility.convertToScreenCoordinates(
            CGRect(x: 399, y: 235, width: 38, height: 38),
            in: window
        )
        axSlotHost.accessibilityElements = [axElement]
        stripContainer.addSubview(axSlotHost)
        window.layoutIfNeeded()

        let axScan = DuoBotPickerLocator.scanPicker(in: window, nav: nav)
        #expect(axScan.targets.map(ObjectIdentifier.init) == [ObjectIdentifier(unlabeledSlot)])
    }

    #if DEBUG
    @Test func duoMotionProbeFormatsRecordsAccurately() {
        let push = DuoMotionProbe.MotionRecord(
            caseName: "push",
            start: 100.0,
            end: 100.350,
            firstItems: 100.017,
            firstTabBar: nil,
            tabBarExpected: false,
            cancelled: false
        )
        #expect(push.formatted == "push|start=0.000|end=0.350|items=0.017|tabbar=hidden|canceled=false")

        let pushWithEpoch = DuoMotionProbe.MotionRecord(
            caseName: "push",
            start: 100.0,
            end: 100.350,
            firstItems: 100.017,
            firstTabBar: nil,
            tabBarExpected: false,
            cancelled: false,
            startEpoch: 1796456534.742
        )
        #expect(pushWithEpoch.formatted == "push|start=0.000|end=0.350|items=0.017|tabbar=hidden|canceled=false|startEpoch=1796456534.742")

        let pushDetail = DuoMotionProbe.PushDetailRecord(
            start: 100.0,
            firstNavItemSet: 100.0,
            firstBarLayout: 100.140,
            lastPickerVisible: 100.080,
            pickerSeen: 5,
            pickerFound: 1,
            faded: 1,
            maxSearchShift: 0.0,
            maxComposeShift: 0.4
        )
        #expect(pushDetail.formatted == "push-detail|navItemSet=0.000|barLayout=0.140|pickerGone=0.080|pickerSeen=5|pickerFound=1|faded=1|searchShift=0.0|composeShift=0.4")

        let pushDetailGoneAtStart = DuoMotionProbe.PushDetailRecord(
            start: 100.0,
            firstNavItemSet: 100.0,
            firstBarLayout: 100.140,
            lastPickerVisible: nil
        )
        #expect(pushDetailGoneAtStart.formatted == "push-detail|navItemSet=0.000|barLayout=0.140|pickerGone=0.000|pickerSeen=0|pickerFound=0|faded=0|searchShift=missing|composeShift=missing")

        let pop = DuoMotionProbe.MotionRecord(
            caseName: "pop-swipe",
            start: 200.0,
            end: 200.410,
            firstItems: 200.120,
            firstTabBar: 200.033,
            tabBarExpected: true,
            cancelled: false
        )
        #expect(pop.formatted == "pop-swipe|start=0.000|end=0.410|items=0.120|tabbar=0.033|canceled=false")

        let kb = DuoMotionProbe.KeyboardExpandRecord(
            seq: 1,
            kbStart: 300.0000,
            kbDuration: 0.25,
            kbCurve: 7,
            kbHeight: 291,
            barStart: 300.0002,
            barDuration: 0.25,
            barCurve: 7,
            pillHeight: 50,
            cardHeight: 96
        )
        #expect(kb.deltaMs < 1.0)
        #expect(kb.formatted.contains("seq=1|"))
        #expect(kb.formatted.contains("kbDur=0.2500|kbCurve=7|"))
        #expect(kb.formatted.contains("barDur=0.2500|barCurve=7|"))
    }
    #endif
    #endif
}
