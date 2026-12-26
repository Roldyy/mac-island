// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Roldy Management

import Foundation
import struct ShellKit.SearchShortcut

/// The live global shortcuts, for the island's search. Reads the saved combinations and the same switches the shortcuts
/// page reads; it registers nothing.
public enum PortSearchShortcuts {
    @MainActor public static func all() -> [SearchShortcut] {
        GlobalShortcutRole.allCases.compactMap { role in
            // Each radial menu wheel has its own combination; the upload and the ported notch never run here: none of
            // these keys would be true.
            guard role != .radialMenu, role != .screenshotUpload, role != .notch,
                  !role.isKeyboardBrightness || BrightnessService.keyboardLightIsSupported else { return nil }
            return SearchShortcut(id: role.storageKey, title: role.title(L10n.shared.s), keys: role.savedShortcut.displayString,
                                  isActive: isActive(role), pageID: pageID(role), commandIDs: commandIDs(role))
        }
    }

    @MainActor private static func isActive(_ role: GlobalShortcutRole) -> Bool {
        let defaults = PortHost.defaults
        switch role {
        case .keepAwake:
            return AppFeature.keepAwake.isAvailable && PortShortcutOwnership.keepAwakeDisplay(in: defaults) != nil
        case .clipboard, .pastePlain:  // run by our Clipboard module, not by the ported services
            return PortDockCommands.clipboardIsOn() && role.requiredEnableKeys.allSatisfy { defaults.bool(forKey: $0) }
        default:
            return role.isAvailable { PortShortcutOwnership.isRunning($0) }
                && role.requiredEnableKeys.allSatisfy { defaults.bool(forKey: $0) }
        }
    }

    private static func pageID(_ role: GlobalShortcutRole) -> String {
        switch role {
        case .keepAwake: return "general"
        case .clipboard: return "clipboard"
        case .pastePlain: return "pasteplain"
        case .shelf: return "shelf"
        case .commandBar: return "commandbar"
        default: return "shortcuts"
        }
    }

    /// The catalog commands (`ShellContext.dockCatalog`) that do what the key does.
    static func commandIDs(_ role: GlobalShortcutRole) -> [String] {
        switch role {
        case .keepAwake: return ["quick.keepawake"]
        case .commandBar: return ["quick.commands"]
        case .screenshot: return ["quick.capture"]
        case .recentCaptures: return ["port.capture.recent"]
        case .screenRecorder: return ["port.record"]
        case .screenOCR: return ["port.ocr"]
        case .colorPicker: return ["port.color"]
        case .pastePlain: return ["port.pasteplain"]
        case .micMute: return ["port.micmute"]
        case .quickLauncher: return ["port.launcher"]
        case .clipboard: return ["tab.clipboard"]
        case .shelf: return ["tab.shelf"]
        default: return []
        }
    }
}
