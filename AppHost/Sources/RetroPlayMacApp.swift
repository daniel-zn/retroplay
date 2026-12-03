// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import RetroPlayCore
import RetroPlayApp

@main
struct RetroPlayMacApp: App {
    /// Each system's driver, where its core is linked.
    init() {
        NativeDriverRegistry.register(.gba) { MGBANativeDriver() }
        NativeDriverRegistry.register(.psp) { PPSSPPNativeDriver() }
        NativeDriverRegistry.register(.n64) { N64NativeDriver() }
        NativeDriverRegistry.register(.nds) { MelonDSNativeDriver() }
        for system in SystemID.allCases where system.libretroCore != nil {
            NativeDriverRegistry.register(system) { LibretroNativeDriver(system: system) }
        }
    }

    var body: some Scene {
        WindowGroup {
            RetroPlayRootView()
                .retroPlayExternalDisplayAccessory()
        }
        .commands { RetroPlayCommands() }
    }
}
