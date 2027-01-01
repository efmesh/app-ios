# AGENTS.md: efmesh-app-ios (EF Mesh for iPhone)

For people and AI agents. Contributing rules for every EF Mesh repo: `CONTRIBUTING.md` in the `efmesh/.github`
repo. Exact build steps: `BUILD.md` here (it wins over this file).

## What this repo is

The iPhone EF Mesh app: `EFMeshKit` (a Swift package: Meshtastic protobufs, BLE and TCP transports,
`RadioSession`, the EF rules, the phone uplink, the on-phone stage busy estimate) and a SwiftUI app in `App/`
(first run, one-tap festival setup, squads by QR, chat, offline map, "Why can't my squad hear or see me?").

## How it fits

- The Android app (`efmesh-app-android`) has the same screens, flow and words; keep them in step.
- `efmesh-app` must be checked out next to this repo: build phases copy `../efmesh-app/map/package`
  (`scripts/sync-map.sh`, sha256-checked) and `../efmesh-app/spec/name-suggestions.json`
  (`scripts/sync-tables.sh`). `EFMeshKit/Vectors/` is a copy of efmesh-app `spec/vectors/` (rules from
  `efmesh-setup`).
- The phone uplink publishes to the EF broker (`efmesh-broker`) with the shared write-only gateway login.

## Commands

```sh
cd EFMeshKit && swift run EFMeshKitSelfTest     # verified 2026-12-30: "1553 passed, 0 failed" (Command Line Tools only)
swift run EFMeshKitSelfTest --sim 127.0.0.1:4403,127.0.0.1:4404   # after ../efmesh-app/sim/up.sh; writes to the sim radios
xcodegen generate                               # the app: needs Xcode 16+ and XcodeGen
xcodebuild -project EFMesh.xcodeproj -scheme EFMesh -destination "generic/platform=iOS Simulator" \
  -derivedDataPath build/dd ARCHS=arm64 ONLY_ACTIVE_ARCH=YES build
scripts/screenshots.sh                          # simulator screenshots (EFM_SCREEN launch switch, BUILD.md)
scripts/gen-protos.sh                           # only when the protobuf pin changes (needs protoc)
```

The app build (`xcodegen`/`xcodebuild`, screenshots) was not run for this file: it needs a Mac with Xcode,
which the machine that wrote this file lacks. Real iPhone + real radio checks are not automated (efmesh-app
`docs/HANDOVER.md`, "What needs a real phone and radio"). Build headless (`xcrun simctl`), and grant simulator
privacy (`xcrun simctl privacy <id> grant all com.efmesh.app`) before launch.

## Rules that must not break

- EF rules are ported from `efmesh-setup`, never invented here: change setup, regenerate vectors in
  efmesh-app, copy them into `EFMeshKit/Vectors/`, then port (efmesh-app `docs/HANDOVER.md` section 4).
- Privacy: `EFMeshKit/Sources/EFMeshKit/Uplink/PhoneUplink.swift` uplinks only the three EF public channels
  matched by name and key (`efPublic`), never a squad or a DM; one switch turns it off; `UPLINK_AVAILABLE=NO`
  builds it out. Public positions at most 19 bits. The busy estimate (`EF/Busy.swift`) stays on the phone.
- The real gateway login is never in git: release builds set `EFM_MQTT_PASSWORD` from outside; empty = the
  test placeholder `EF-TEST-NOT-REAL`. Release builds ignore the `EFM_` debug launch switches.
- Plain words on screens (`EFMeshKit/.../Util/AppWords.swift`); same words as Android.
- The official map artwork never ships (`sync-map.sh` refuses it). Protobufs stay as generated from the pin.
- No real radio, no transmissions in tests: simulated radios over TCP or the in-kit fake radio only.

## Taking a contribution

`main` is the public history: it tracks `main` of https://github.com/efmesh/app-ios (remote `efmesh`; in a fresh clone
`origin` plays that role). A pull request merges like any other branch:

```sh
git fetch efmesh pull/<n>/head:pr-<n>   # the pull request's commits, as local branch pr-<n>
git switch pr-<n>                       # then run the tests: the EFMeshKit self-test above
git switch main && git merge --no-ff pr-<n>
sh ../efmesh-app/scripts/prepush-scan.sh .   # maintainers, before every push: scans the tree and the new commits
git push efmesh main                    # maintainer step
```

Keep the contributor's commits (no squash or rebase unless they ask). Files the maintainers keep out of git stay
out: nothing merged may add home paths, personal names or e-mail addresses, or the official map artwork.

## Where to start reading

1. `README.md`, `BUILD.md`.
2. efmesh-app `docs/HANDOVER.md` and `docs/PRODUCT.md`.
3. `EFMeshKit/Sources/EFMeshKit/Session/RadioSession.swift`, `EF/`, `Uplink/PhoneUplink.swift`.
4. `App/AppModel.swift`, `App/RadioController.swift`, `App/Screens/`, `App/Map/`.
5. Tests: `EFMeshKit/Sources/EFMeshKitSelfTest/`.
