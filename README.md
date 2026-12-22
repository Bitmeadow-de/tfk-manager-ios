# TFK Manager for iOS

iPhone and iPad client for the TFK Manager appliance data: DHCP leases, address
range utilisation and the misuse warnings the desktop app shows. This repository
is the mobile port of [tfk-manager-rust](https://github.com/Borega/tfk-manager-rust);
the desktop app remains the reference for behaviour and API usage.

Status: connection flow with certificate trust on first use, Keychain-backed
credentials, the lease overview with utilisation, misuse warnings, peak history
and CSV export, the inventory comparison (CSV import, live snapshot, status
filters), single dynamic → static conversion with conflict review, and a System
tab with service control, a core-log reader, the live TFK Router log stream and
network activity analysis, including reviewed bulk reservation
changes (add/update/delete with precheck, dry run and stop-on-uncertain), local
run history and settings (automatic lease refresh with backoff, OPNsense API
account storage/discovery and fallback reads) are in place. The app also works
through a school's IServ ([iserv-tfk-manager](https://github.com/Stadtteilschule-Rissen/iserv-tfk-manager)
remote API): pair the device once, then IServ talks to the TFK Router.

Grünes Netz, BYOD and Peripherie are found by name after sign-in, because the
interface behind a name differs between schools (`RouterNetworks`). Networks a
router does not have are hidden. If the names are not recognised, nothing is
written until the assignment is confirmed under *Aktuelle Leases*. In remote mode
IServ does the matching. `Fixtures/networks.json` is shared with the desktop app
and the IServ package; keep the copies identical.

## Requirements

- Xcode 26 or newer (the project builds with the iOS 17 SDK and Swift 6)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) 2.49+ (`brew install xcodegen`)
- iOS 17.0+ deployment target, iPhone and iPad

## Setup

```sh
xcodegen generate            # writes TFKManager.xcodeproj from project.yml
open TFKManager.xcodeproj
```

The generated `.xcodeproj` is ignored by git; `project.yml` is the source of
truth. Re-run `xcodegen generate` after changing targets or build settings.

Run the shared unit tests in Xcode (the `TFKManager` scheme's test action
includes the package test target):

```sh
xcodebuild test -project TFKManager.xcodeproj -scheme TFKManager \
  -destination 'platform=iOS Simulator,name=iPhone 16' CODE_SIGNING_ALLOWED=NO
```

The same tests can also be run from the package directly:

```sh
cd Packages/TFKManagerCore && swift test
```

Build the app without signing:

```sh
xcodebuild -project TFKManager.xcodeproj -scheme TFKManager \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

## Layout

| Path | Contents |
|------|----------|
| `Packages/TFKManagerCore` | Platform-independent logic: origin normalisation, lease parsing, address ranges and utilisation (Swift Testing tests) |
| `TFKManager/Services` | `ApplianceBackend` protocol, `ApplianceAPI` (OPNsense session with re-login, API account discovery and fallback reads), `FirewallStream` (SSE client), `TLSChallengeDelegate` (trust on first use), `SecureStore`/`CredentialStore` (Keychain, including the API account), `RangeStore` (address ranges), `InventoryStore`/`UsageStore`/`RunLogStore` (inventory CSV, usage history, run history) |
| `TFKManager/State` | `AppModel`: connection, certificate approval, saved profile, leases, ranges |
| `TFKManager/Views` | SwiftUI screens (connection, certificate trust, leases, address ranges, inventory, conversion/bulk review, system/services, log reader, TFK Router log, network activity, run history, settings) |
| `TFKManager/Resources` | Asset catalog and string catalog (German source language, English translations) |

## Roadmap

The desktop parity plan lives in the desktop repository (`docs/PLAN.md`). On iOS
it is ported in phases:

1. ~~Connection flow with certificate trust on first use, stored in the Keychain
   and gated by Face ID / Touch ID / passcode.~~ Done.
2. ~~Lease overview: static reservations and dynamic leases per network, capacity
   and misuse warnings, peak history, CSV export, pull to refresh.~~ Done
   (address ranges are configured in the app).
3. ~~Inventory comparison (CSV import, live snapshot, status filters),
   converting dynamic leases into static reservations (conflict review, free
   IP/name suggestions, confirmation before the write) and reviewed bulk
   changes (add/update/delete, blockers, precheck, dry run, stop-on-uncertain).~~
   Done.
4. ~~Services (start, restart, stop with confirmation and protected core
   services), the core-log reader (log picker, severity, paging, search, CSV
   export, auto-refresh), the live TFK Router log (pass/block/redirect filter,
   reconnect backoff, stale-stream renewal) and network activity analysis
   (segment health, device risk scoring, unknown private addresses).~~ Done,
   direct and through IServ.
5. ~~Settings: automatic lease refresh (about two minutes, failure backoff up to
   three minutes, paused during reviews), OPNsense API account stored in the
   Keychain, discovery on the appliance, and basic-auth fallback for the
   reservation snapshot.~~ Done.

Direct connections go through `ApplianceBackend` (`ApplianceAPI`); the IServ
remote mode uses `RemoteClient` and `RemoteIntegration`.

## App Store submission

Version 1.1.0 (build 10) is prepared for App Store Connect: full-bleed 1024×1024
app icon (no alpha), privacy manifest, German/English usage descriptions and
localizations, and export-compliance declaration. Submission checklist,
metadata drafts, privacy policy text and screenshot notes live in
[`AppStore/README.md`](AppStore/README.md).

```sh
xcodebuild archive -project TFKManager.xcodeproj -scheme TFKManager \
  -configuration Release -destination 'generic/platform=iOS' \
  -archivePath build/TFKManager.xcarchive -allowProvisioningUpdates \
  DEVELOPMENT_TEAM=<TEAM_ID>
```

## Security notes

- The appliance may use a self-signed certificate. The app shows the SHA-256
  fingerprint (trust on first use) and remembers the approved certificate per
  appliance origin; it never disables TLS verification silently.
- Credentials, the OPNsense API account (key and secret) and approved
  fingerprints live in the Keychain (`WhenUnlockedThisDeviceOnly`) and are
  unlocked with biometrics or the device passcode.
- Only HTTPS origins are accepted; a missing port defaults to 81, matching the
  desktop client.

## Identifiers

`de.bitmeadow.tfkmanager` is the app's bundle identifier. Set the Apple Developer
team in Xcode (Signing & Capabilities) once known; keep the Keychain service in
`SecureStore` in sync with the bundle identifier.

## Licence

[PolyForm Noncommercial 1.0.0](LICENSE), same as the desktop client.
