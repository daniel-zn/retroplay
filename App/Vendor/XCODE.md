# Xcode project

The Xcode project is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen)
and isn't committed.

```bash
./AppHost/bootstrap-xcode.sh     # installs XcodeGen if needed, generates and opens the project
```

Build the cores first (`App/Vendor/*.md`); `project.yml` expects them in `App/Vendor/Output/`:

| Framework | Driver |
|---|---|
| `mGBA.xcframework` | `MGBANativeDriver` |
| `melonDS.xcframework` | `BridgeDriver.melonDS` |
| `mupen64plus.xcframework` (embedded framework) | `BridgeDriver.libretro(.n64)` |
| `PPSSPP.xcframework` | `PPSSPPNativeDriver` |

The app target links the local `App/` Swift package (`RetroPlayCore`, `RetroPlayApp`) and uses the
bridging header `AppHost/Supporting/RetroPlay-Bridging-Header.h`. `RetroPlayMacApp.init` registers
every driver at launch.

Tests: `xcodebuild test -project RetroPlay.xcodeproj -scheme RetroPlay -destination "platform=iOS Simulator,id=$MERCURIUS_SIM"`
inside a `sim-retroplay` turn (MERCURIUS_SIM is the UDID of the Simulator the turn is leased; mercurius-agent
docs/RESOURCES.md "The shared Simulators"), or `id=<udid>` / `name=<device>` by hand. `Scripts/app-tests.sh` does this.

## Save states and fast-forward

- Quick saves live under `Documents/States/<system>/<game UUID>/`: `quick.state` is the latest and
  `quick-1.state` … `quick-4.state` are older ones (pause menu → Saves). Saves → Reset removes them.
- Save and load run on the emulation thread between frames.
- Fast-forward runs three emulated frames per tick (`docs/PLAY-RUNTIME.md`).
