# Building and testing

## 1. EFMeshKit self-test (any Mac, Command Line Tools are enough)

```sh
cd EFMeshKit
swift run EFMeshKitSelfTest            # unit checks + spec vectors + fake-radio session
```

Expected: `N passed, 0 failed` (1541 checks on 2026-12-30). The phone uplink checks use a fake MQTT broker
on 127.0.0.1 (never an internet broker).

Against two simulated radios (meshtasticd, no RF) from the efmesh-app repo's `sim/`:

```sh
../efmesh-app/sim/up.sh                # node A 127.0.0.1:4403, node B 127.0.0.1:4404
swift run EFMeshKitSelfTest --sim 127.0.0.1:4403,127.0.0.1:4404
../efmesh-app/sim/down.sh
```

Other vectors folder: `--vectors <dir>` (default `EFMeshKit/Vectors`, a copy of efmesh-app `spec/vectors`).

## 2. Regenerating the protobufs (only when the pin changes)

Needs `protoc` (e.g. Homebrew `protobuf`). The script builds `protoc-gen-swift` 1.44.0 (same version
as the runtime) into `tools/`, then writes `EFMeshKit/Sources/MeshtasticProtos/`.

```sh
scripts/gen-protos.sh
```

The pin is `PROTOBUF_COMMIT` in the script (the protobufs commit used by the EF firmware).

## 3. The app (Xcode 16 or later, XcodeGen)

The venue map is not in this repository: the "Sync map package" build phase runs `scripts/sync-map.sh`, which
copies `../efmesh-app/map/package` (check out efmesh-app next to this repo) into the app, the files its
`manifest.json` lists, each checked against its sha256 (the place-kind words, `place-kinds.json`, come with it). The
"Sync shared tables" phase runs `scripts/sync-tables.sh`, which copies `../efmesh-app/spec/name-suggestions.json`
(or `$EFMESH_SPEC_DIR`) into the app's `SharedTables` folder and fails the build if it is missing or not format 1.
Both tables are the ones the Android build reads; the Kit self-test checks the name vectors and the place words
against the same files. It leaves out the old landmarks files and the local
official-map overlay, and fails if a style was built with the overlay. Another checkout: set `EFMESH_MAP_DIR`
to its `map/package` (it reaches the build phase from the xcodebuild environment).

```sh
xcodegen generate
xcodebuild -project EFMesh.xcodeproj -scheme EFMesh \
  -destination "generic/platform=iOS Simulator" -derivedDataPath build/dd \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES build
```

Install and run in a simulator:

```sh
D=$(xcrun simctl list devices available | grep -m1 "iPhone" | grep -oE '[0-9A-F-]{36}')
xcrun simctl boot "$D"; xcrun simctl bootstatus "$D" -b
xcrun simctl install "$D" build/dd/Build/Products/Debug-iphonesimulator/EFMesh.app
xcrun simctl privacy "$D" grant all com.efmesh.app
xcrun simctl launch "$D" com.efmesh.app
```

The simulator has no Bluetooth: use the DEBUG launch switches (environment variables, passed with
`SIMCTL_CHILD_` in front):

| Variable | Values |
|---|---|
| `EFM_DEMO` | `fresh` (an out-of-the-box radio), `ready` (set up, squad "Glowworms", three friends, messages; looks like a real radio "9f2a") or `tryout` (the "Try without a radio" demo, with its banner) |
| `EFM_TCP` | `host:port` of a simulated radio, e.g. `127.0.0.1:4403` |
| `EFM_SCREEN` | open one screen: `welcome permissions scan scanempty confirm connecting efcheck changes squad squadstart squadjoin invite name map layers chats chat sayhi squadtab whocansee help why advanced licence radio place friend search nearestnofix meetask meetcard you meetchat notdelivered notifyask notifyaskforgood whocansee-wifi whyfailed whyfocus whyfine whocansee-off advanced-sharing advanced-off advanced-wifi maplost bcaststates busy busyplace` (`meetask` to `meetchat`: "Meet here" confirm sheet, the meeting point's card, your own dot's card, the squad chat with meet bubbles; `notdelivered`: the squad chat with an own text no radio answered; `notifyask` / `notifyaskforgood`: the "Get a ping" card, the second as if notifications were turned off in Settings; `whocansee-wifi` = `advanced-wifi`: Advanced's sharing part with a radio on its own Wi-Fi; `whyfailed`: Why can't my squad hear or see me? after that text; `whyfocus`: the same opened from the bubble's Why? (its card first); `whyfine`: the passed checks unfolded; `whocansee-off` / `advanced-off`: sharing switched off; `advanced-sharing`: forest-chat alone and the phone uplink in Advanced; `maplost`: the map with the radio out of reach (the pill, not the green dot); `busy` / `busyplace`: "How busy are the stages?" over the map and on Tripolee's card, with Android's screenshot crowd; all with `EFM_DEMO=ready`) |
| `EFM_THEME` | `day` or `night` |
| `EFM_TEXT` | `large`: accessibility text size (sheets included) |

People without a radio (and App Review) use "Try without a radio" on the welcome screen: the same demo
radio, labelled "demo radio (not real)".

```sh
SIMCTL_CHILD_EFM_DEMO=ready SIMCTL_CHILD_EFM_SCREEN=map xcrun simctl launch "$D" com.efmesh.app
```

`scripts/screenshots.sh <device-udid> <out-dir> [app-path] [prefix]` takes every screen in day and night (including
the demo as people see it: `demo-map`, `demo-chat`), plus large text. The DEBUG simulator button is hidden whenever an
`EFM_` switch is set, so screenshots never show it.
Full sets are not committed (`screenshots/` is ignored); `screenshots/README-set/` holds a few key screens
at half size.

Release builds ignore all `EFM_` switches.

## Release-only settings (not used yet)

- `EFM_BUNDLE_ID`: placeholder `com.efmesh.app` until the owner picks the real one.
- `UPLINK_AVAILABLE`: `YES` (default) builds the phone uplink ("Share network health through my phone", the MQTT
  client proxy) and its toggle in Who can see where I am; `UPLINK_AVAILABLE=NO` on the xcodebuild command line
  leaves both out, for a store build that wants "Data Not Collected" (same switch as Android's
  `-Pefmesh.uplink=false`). The uplink runs only for a Bluetooth radio, never the demo or a simulated radio.
- `EFM_MQTT_PASSWORD`: the shared EF gateway login, passed on the xcodebuild command line from a
  secret store at release time. Never commit it.
