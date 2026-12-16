# App Store submission – TFK Manager (`de.bitmeadow.tfkmanager`)

Version **1.0.0** (build **1**), minimum iOS 17.0, iPhone + iPad, German primary
language with English localization.

## Already prepared in the repo

| Item | State |
|------|-------|
| App icon | `AppIcon.png` in `TFKManager/Resources/Assets.xcassets/AppIcon.appiconset` – full-bleed 1024×1024 RGB PNG, **no alpha**, derived from the desktop icon (`assets/icon.png` in the Rust repo) and drawn without the transparent rounded tile because iOS applies its own mask |
| Privacy manifest | `TFKManager/Resources/PrivacyInfo.xcprivacy` – no tracking, no collected data, UserDefaults reason `CA92.1` |
| Usage descriptions | `NSFaceIDUsageDescription`, `NSLocalNetworkUsageDescription` in `Info.plist` plus German/English translations in `TFKManager/Resources/InfoPlist.xcstrings` |
| Localizations | `Localizable.xcstrings` German source + English translations (delivered as `de.lproj` and `en.lproj`) |
| Export compliance | `ITSAppUsesNonExemptEncryption = false` in `Info.plist` |
| Version | `MARKETING_VERSION = 1.0.0`, `CURRENT_PROJECT_VERSION = 1` in `project.yml` |
| Orientations / devices | iPhone portrait + landscape, iPad all orientations, `TARGETED_DEVICE_FAMILY = 1,2` |
| Tests | `TFKManager` scheme runs the package tests; final run via Xcode: 44 tests in 10 suites passed |

## Archive and IPA (built on this Mac, gitignored)

- Archive: `build/TFKManager.xcarchive`
- App Store IPA: `build/export/TFKManager.ipa`
- Export options used: `build/ExportOptions.plist` (`method = app-store-connect`, automatic signing, team `8XDPQH7A52`)

The export succeeded with **Apple Distribution: Sören Schröder (8XDPQH7A52)**
and the Xcode-managed profile **iOS Team Store Provisioning Profile:
de.bitmeadow.tfkmanager**. Entitlements are minimal (`application-identifier`,
`beta-reports-active`, `get-task-allow = false`) and the IPA contains the
compiled icon (no alpha), `PrivacyInfo.xcprivacy`, `de.lproj` and `en.lproj`.

If the App Store team should not be `8XDPQH7A52`, select the correct team in
Xcode and archive/export again.

## Remaining steps (need your Apple account / App Store Connect access)

1. **Upload the build**
   - Easiest: open **Xcode → Window → Organizer**, select the `TFKManager`
     archive, **Distribute App → App Store Connect → Upload**, or open
     `build/export/TFKManager.ipa` with **Transporter**.
   - Command line alternative with an App Store Connect API key (Admin or App
     Manager role):
     ```sh
     xcrun altool --upload-app -f build/export/TFKManager.ipa -t ios \
       --apiKey <KEY_ID> --apiIssuer <ISSUER_ID>
     ```
   - Wait until the build appears in App Store Connect with processing
     complete.

2. **Check / create the App Store Connect app record**
   - Bundle ID: `de.bitmeadow.tfkmanager`
   - Primary language: German
   - Name: `TFK Manager`, subtitle `OPNsense-Leases für Schulen`
   - Category: Dienstprogramme / Utilities, age rating 4+
   - Copy-paste descriptions, promotional text and keywords are in
     `AppStore/metadata/` (`de-DE.md`, `en-US.md`, `listing.json`).
   - Add English localization if you want the English listing text/screenshots.

3. **Legal pages (already published)**
   - **Privacy Policy URL:** https://bitmeadow-de.github.io/tfk-manager-legal/privacy/
   - **Support URL:** https://bitmeadow-de.github.io/tfk-manager-legal/support/
   - Source repo: https://github.com/Bitmeadow-de/tfk-manager-legal (public,
     GitHub Pages from `docs/`). Contact is via GitHub Issues; edit and push
     there if you want a different contact address or wording.

4. **Capture final screenshots**
   - App Store Connect requires at least one set for **iPhone 6.9"**
     (1320×2868 portrait) and one for **iPad 13"** (2064×2752 portrait).
   - Draft iPhone captures (1206×2622, German, demo fixtures) are in
     `AppStore/screenshots/drafts-iphone-6.3/`; they show real app screens but
     are not yet the required dimensions/devices.
   - Capture final sets in Xcode with **iPhone 18 Pro Max** and
     **iPad Pro 13-inch** simulators. The app has debug launch arguments for
     deterministic demo data:
     - `-demoLeases` → leases overview
     - `-demoLeases -demoInventory` → inventory comparison
     - `-demoLeases -demoInventory -demoBulk` → bulk review sheet
     - `-demoLeases -demoSystem` → system tab
     - `-demoLeases -demoSystem -demoFirewall` → live firewall log
     - `-demoLeases -demoSystem -demoActivity` → network activity
     - `-demoLeases -demoSystem -demoLog` → core log reader
   - In Simulator: `Device → Trigger Screenshot` (or
     `xcrun simctl io <UDID> screenshot file.png`), status bar can be set to
     9:41 via Simulator features.

5. **App Privacy answers** (App Store Connect → App Privacy)
   - Data collection: **Data Not Collected**
   - Tracking: **No**
   - This matches `PrivacyInfo.xcprivacy`.

6. **Submit**
   - Attach the processed build to version 1.0.0, fill "What's New"
     (`Erste Veröffentlichung.` / `Initial release.`), answer the export
     compliance question (already declared non-exempt encryption = false),
     and submit for review. Consider TestFlight internal testing first.

## Security / review notes to keep in mind

- The app only connects to a user-entered HTTPS appliance address; self-signed
  certificates are pinned by SHA-256 fingerprint (trust on first use, shown to
  the user), never silently accepted.
- Passwords, API credentials and certificate fingerprints stay in the Keychain
  (`WhenUnlockedThisDeviceOnly` + user presence).
- No third-party SDKs, no analytics, no ads.
