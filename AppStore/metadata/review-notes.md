# App Review Notes (for App Store Connect → App Review Information)

**Sign-in required:** No

Paste the following into the Notes field:

---

Thank you for reviewing TFK Manager. The app is a mobile client for an TFK Router appliance used by schools. Production access is restricted to a school network and cannot be shared with reviewers, so the app includes a built-in, clearly labeled **Demo Mode** that requires no account and makes no network requests.

**How to review without an appliance login**

1. On the login screen, tap **“Demo-Modus starten”** (English: **“Start demo mode”**), below the login button.
2. The app opens with local sample data (sample DHCP leases for three networks, sample inventory comparison, sample TFK Router events, sample system logs and sample update history).
3. All workspace categories are available in Demo Mode:
   - **Aktuelle Leases / Live leases** – switch between Grünes Netz, BYOD and Peripherie at the top; filter Alle / Statisch / Dynamisch; search by name, IP or MAC; utilisation summary and reservation conflict warning.
   - **Inventarabgleich / Inventory sync** – CSV target list compared with the existing reservations; status filters; “Änderungen prüfen…” opens the bulk review with a dry-run preview.
   - **TFK-Router-Log / TFK Router log** – sample pass/block/redirect events, filters and search (labeled “Demo-Daten”).
   - **Dienste / Services** – service list with start/restart/stop menus (all write actions are blocked in Demo Mode).
   - **Systemlog / System log** – sample daemon log entries.
   - **Updates** – sample OPNsense version, package changes and configuration changes.
   - **Netzwerkaktivität / Network activity** – segment health and device risk from the sample leases/events.
   - **Verlauf / Run history** – local change history.
   - **Einstellungen / Settings** – demo mode banner and “Demo beenden” to return to login.
4. In Demo Mode nothing is sent over the network and nothing is written to a TFK Router or saved. Write actions show a notice that demo mode does not write to an appliance. You can leave Demo Mode from **Einstellungen → Demo beenden** or the account menu on the Leases screen.

**Real connection (not required for review)**

TFK Manager connects directly via HTTPS to a user-supplied OPNsense appliance address (default port 81). Self-signed certificates are verified by SHA-256 fingerprint (trust on first use, shown to the user). Credentials are stored only on-device in the Keychain with Face ID/Touch ID/passcode protection. There is no cloud service, no tracking and no analytics.

**Data collection**

Data Not Collected; no tracking. All sample data in Demo Mode is bundled/local and contains no real personal information.

---
