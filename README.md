# EF Mesh for iPhone

The EF Mesh phone app for iPhone: connect your Meshtastic radio, set it up for Electric Forest in one
tap, start or join a squad, chat, and find your friends on an offline festival map. Plain words
everywhere ("radio", "squad", "nearby"); the radio jargon lives under Help, Advanced.

Status (2026-12-26): simulator builds only (no signing, no TestFlight yet), never run on a real iPhone with a real
radio. EFMeshKit self-test: **1383 passed, 0 failed** (2026-12-27). The app was last built (simulator) at `3dce25a`;
the parity-review work after it (uplink gates, DMs on the squad slot, shared tables, the copy and map changes, the
squad-text delivery states) is parse-checked only and NOT YET BUILT; the screenshots predate it.

## What the app does

- First run: one permissions screen, "Which one does your radio's screen show?" (the 4-character code; named radios
  show name + code), PIN, "Is this your radio?".
- EF check and "Set up for Electric Forest": what will change in plain words, then EF settings + squad + name in one
  edit transaction and one restart; each write waits for the radio's answer, and a refused one says "not saved".
- Squad: start one, or join by scanning a friend's code ("Join Glowworms?" first); invite with the setup page's two
  QR codes. A friend is in the squad once the radio heard them on the squad chat in the last 7 days (`SquadRoster`);
  their dot is their last squad position, never the rough forest-chat copy.
- Name: "What should your squad call you?" with the suggestion as a one-tap chip; renames reach friends with one
  announce and one retry 65 s later.
- Map: the offline package with layer chips, search, Nearest Water / Toilets / Medical, friend cards with Find, the GPS
  accuracy circle explained.
- Chat: squad first, forest-chat, direct messages; sends paced to the radio's limits (2.2 s texts, 10.5 s positions).
- Squad tab > Who can see where I am, saved to the radio at once, ending with "Share network health through my phone".
- Help > Why can't I talk? (efmesh-app docs/TROUBLESHOOT-AUDIT.md P1-P5), with the same squad check code as Android.
- Local notifications for squad and direct messages in the background; "Try without a radio" demo; Advanced with
  "Source code and licence".

## What's here

| Path | What |
|---|---|
| `EFMeshKit/` | Swift package (iOS + macOS): Meshtastic protobufs, TCP and Bluetooth transports, `RadioSession`, the EF rules (checker, profile, squad) ported from efmesh-setup, and a demo radio |
| `EFMeshKit/Sources/EFMeshKitSelfTest` | `swift run` self-test: unit checks, the shared spec vectors, a fake-radio session test, and an integration test against two simulated radios |
| `App/` | The SwiftUI app |
| `scripts/sync-map.sh` | Copies the offline venue map from efmesh-app `map/package` into the app at build time (the "Sync map package" build phase): the files its manifest lists, checked against their sha256, without the old landmarks files or the local official-map overlay. Nothing is vendored here, so the map can't go stale |
| `project.yml` | XcodeGen spec (the `.xcodeproj` is generated, not committed) |
| `scripts/gen-protos.sh` | Regenerates the Swift protobufs from the pinned Meshtastic protobufs commit |
| `screenshots/` | `README-set/`: a few key simulator screens at half size. Full sets (every screen, day and night, small and large phone, large text) come from `scripts/screenshots.sh` and are not committed |

See [BUILD.md](BUILD.md) to build and test.
The shared spec, rule vectors, map and simulator live in the `efmesh-app` repository; its
`docs/HANDOVER.md` explains how the three repositories fit together.

## How it talks to the radio

Bluetooth (CoreBluetooth): Meshtastic's phone API, FromNum notify then read FromRadio until empty.
TCP (port 4403, 0x94C3 framing) is used for simulated radios (meshtasticd) in testing; the DEBUG build
has a "connect to the simulator" button. Settings changes go through admin messages with the session
passkey, in one edit transaction, so the radio restarts once.

In the background: the Bluetooth background mode keeps the radio link while EF Mesh isn't on screen (and
CoreBluetooth state restoration brings it back if iOS relaunched the app). Squad messages and direct messages then
show as local notifications (one per conversation, the last 5 lines, tap opens the chat; forest-chat, the radio
default chat and your own messages never do). The notification permission is asked in the app the first time
messages came in that couldn't be shown, not at setup (same moment as Android).

Phone uplink: when the radio's MQTT is set to go "via phone" (the EF profile), the app passes on what the radio
would send over Wi-Fi to EF Mesh's broker (Meshtastic's MQTT client proxy, `EFMeshKit/Sources/EFMeshKit/Uplink`):
only its public uplink channels, never a squad or a direct message, over system TLS (Network.framework, no
dependency), and only to EF Mesh's broker. On by default, with a switch in Who can see where I am; off when the radio is set up on its own Wi-Fi. `UPLINK_AVAILABLE=NO` builds leave it out.

The EF settings rules are not invented here: `EFMeshKit/Sources/EFMeshKit/EF` is a port of efmesh-setup's
`checker.js`, `profile.js` and `squad.js`, and the self-test runs the shared spec vectors against it.

The shared EF gateway login is never in this repository. A release build passes it in from outside
(`EFM_MQTT_PASSWORD` build setting, see BUILD.md); otherwise the app uses a test placeholder.

## Still to do

- **Needs a real phone and radio** (efmesh-app's bench plan, working repository only): Bluetooth pairing and the PIN,
  the single restart on real EF firmware, reconnect after a reboot or the background, squad messages and
  notifications with the screen off, the forced "Why can't I talk?" diagnoses, Nearest and the compass, battery drain,
  and the phone uplink to the real broker.
- **Waiting for the owner:** the final app id (placeholder `com.efmesh.app`), store accounts and name, whether the
  phone uplink ships in the store build, and the yes to publish the source (then the "Source code" link goes live).
  See efmesh-app `docs/HANDOVER.md` section 6 and `docs/STORE-READINESS.md` section 0.

## Licence

GPL-3.0-or-later ([LICENSE](LICENSE), plain GPL text; attributions in [NOTICE](NOTICE)). Copyright (C) 2026 EF Mesh contributors. The Meshtastic
protobufs are GPL-3.0. Map data © OpenStreetMap contributors (ODbL); fonts Noto Sans (SIL OFL 1.1).
Not made by or affiliated with Electric Forest or Meshtastic.
