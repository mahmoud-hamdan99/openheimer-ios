# Openheimer — Phase 1 Technical Feasibility Report

Researched 2026-12-18. Every claim is tagged **VERIFIED** (seen in a primary source, URL given) or **INFERRED / UNKNOWN**. Nothing below has been tested on the vehicle or the iPhone yet.

## Summary

| Question | Verdict |
|---|---|
| 1. Build and sign a native iOS app with Windows only? | **Yes.** Compile on free GitHub Actions macOS runners; sign on the iPhone with a free Apple Account via SideStore. No Mac anywhere. |
| 2. Install and maintain it for free without a Mac? | **Yes, with real fragility.** Laptop needed once. Refresh happens on the phone every ≤7 days. Some failure modes need a computer again (see §2). |
| 3. All four Tesla BLE door commands, securely? | **Protocol: yes (verified).** Does each door physically unlatch on a 2022 Model Y? **UNKNOWN until tested on the car.** |
| 4. Siri via native App Intents / Shortcuts? | **Yes.** One limitation: Apple requires the app name in built-in phrases. "Hey Siri, open the front left door" works through a personal shortcut with that name. |
| 5. Everything without paid or external services at runtime? | **Yes.** Door control is phone ↔ car Bluetooth only. Only signing refresh touches Apple and SideStore servers. |

No non-negotiable requirement is blocked. Implementation proceeds. The limitations below are unavoidable under the free/no-Mac constraints.

---

## 1. Tesla BLE protocol

**Upstream references**
- teslamotors/vehicle-command (Go, **Apache-2.0**), HEAD `c5bdbc3` (2026-12-10). VERIFIED: https://github.com/teslamotors/vehicle-command
- Teslemetry python-tesla-fleet-api (**Apache-2.0**), v1.26.2. VERIFIED: https://github.com/Teslemetry/python-tesla-fleet-api

**Per-door unlatch**
- VCSEC `ClosureMoveRequest` has separate fields for each door. VERIFIED, `vcsec.proto`:
  - `frontDriverDoor = 1`
  - `frontPassengerDoor = 2`
  - `rearDriverDoor = 3`
  - `rearPassengerDoor = 4`
- The value for unlatching is `CLOSURE_MOVE_TYPE_OPEN = 3`. VERIFIED, same file.
- Tesla's own SDK does not wrap per-door commands; it only uses trunk, frunk and tonneau. VERIFIED.
- Teslemetry does expose per-door commands: `open_front_driver_door()` and the equivalents for the other doors. Its docs say they are "Bluetooth-only" and that they "unlatch the selected door". VERIFIED.
- Driver-door unlatch from the official Tesla app exists on Model 3/Y with firmware 2022.36+. VERIFIED: notateslaapp.com/news/1015.
- **UNKNOWN:** whether the front passenger and rear doors unlatch on a 2022 Model Y through this message. No public Model Y test log exists. Must be tested on the car.
- **UNKNOWN:** the vehicle's own preconditions (Park, unlocked, and so on). They are undocumented (vehicle-command issue #532 is still open). The error enum includes `GENERICERROR_VEHICLE_NOT_IN_PARK` (VERIFIED, `errors.proto`).

**Confirming the result**
- VCSEC `VehicleStatus.closureStatuses` reports each door as one of: CLOSED, OPEN, AJAR, UNKNOWN, FAILED_UNLATCH, OPENING, CLOSING. VERIFIED.
- The app polls this after sending a command. That lets it tell "command transmitted" apart from "door confirmed open".

**Park check**
- `CarServer.GetVehicleData{getDriveState}` over BLE returns `ShiftState`: Invalid, P, R, N, D or SNA. VERIFIED, vehicle-command `pkg/vehicle/state.go`.
- This needs the infotainment computer to be awake. The car may report `Invalid` while parked until the brake is pressed (issue #532, INFERRED).
- Openheimer allows an unlatch **only when it reads `P`**. Otherwise it refuses and explains why. This is fail-safe by design.

**Pairing**
- The app sends a whitelist `addKeyToWhitelistAndAddPermissions` request over BLE. VERIFIED.
- You then tap your Tesla key card on the center console and confirm on the screen. VERIFIED.
- No Tesla account and no cloud are involved.
- Openheimer requests `ROLE_DRIVER`, the least privilege that can operate closures (INFERRED; documented as "access to most commands" but unable to manage keys).

**Session security** (VERIFIED, vehicle-command `pkg/protocol/protocol.md`, which includes test vectors)
- ECDH on P-256.
- Session key `K = SHA1(shared_x)[:16]`.
- Commands are encrypted with AES-128-GCM. The associated data is SHA-256 of TLV metadata covering domain, VIN, epoch, expiry and counter.
- Replay protection comes from monotonic counters and 5-second command expiry.
- The session-info handshake is authenticated with HMAC-SHA256.
- Responses are AES-GCM encrypted (firmware 2024.38+).

**Compatibility**
- Only pre-2021 Model S/X are excluded. VERIFIED, README.
- A 2022 Model Y on current firmware is expected to work (INFERRED).

**Existing Swift ports**
- misakatao/TeslaBLEKeyKit and shoujiaxin/swift-tesla-ble are both MIT, tiny and unmaintained (VERIFIED).
- **Decision:** don't depend on either. Implement the protocol directly in Swift from the official proto definitions and test it against Tesla's published test vectors.

## 2. Build, sign, install, refresh (no Mac)

**Build: GitHub Actions**
- Public repos get standard macOS runners free and unmetered. VERIFIED: docs.github.com billing.
- Private repos on GitHub Free get $12/month of included compute. macOS runs at about $0.062/min, which works out to roughly 190 min/month. VERIFIED (pricing page).
- The `xcode-27` runner image has Xcode 27.0–27.3 with iOS SDKs 27.0–27.3, plus simulators. VERIFIED: github.com/actions/runner-images.
- CI produces an unsigned `.ipa`. No Apple credentials are stored in GitHub.

**Sign and install: SideStore + free Apple Account**
- Laptop, once:
  1. Install iTunes (Apple's direct installer) and **iloader**.
  2. Connect the iPhone by USB.
  3. iloader installs SideStore and its pairing file. VERIFIED: docs.sidestore.io.
- On the phone: enable Developer Mode (VERIFIED, Apple docs), then use SideStore to install the Openheimer `.ipa`. SideStore re-signs it with your own free certificate.
- Use **SideStore 0.7.0-alpha or later**. 0.6.4 and earlier have broken Apple sign-in (VERIFIED, release notes).

**Refresh: iPhone only**
- SideStore refreshes on the phone using a loopback VPN.
- ⚠️ **LocalDevVPN was removed from the App Store around 2026-12-09.** VERIFIED, its GitHub README. You can only re-download it if it is in your purchase history.
- Fallback: the WireGuard app with SideStore's config. Documented as supported but "not recommended".
- A daily Shortcuts automation can run "Refresh All". On iOS 27, SideStore must already be running for this to work (issue #1584, closed "not planned").

**Free-account limits** (VERIFIED, SideStore FAQ)
- Signatures expire after **7 days**.
- **3 active apps**, and SideStore counts as one.
- 10 new App IDs per week.
- No Push Notifications.
- Openheimer is built with **no app extensions**, so it uses one App ID and does not need push.

**Failure modes you should know about**
- **If the phone goes 7+ days without a successful refresh:** both Openheimer and SideStore stop launching. Recovery needs a computer (iloader). The exception is iOS 27's third-party "siboot" on-device installer, which is unvetted and handles your Apple ID password, so treat it as last resort only.
- **iOS updates can invalidate the pairing file:** this has happened in the past. Recovery also needs a computer.
- **Apple or anisette changes can break SideStore sign-in temporarily:** this happened in 2026. The app keeps working until its 7-day signature expires.
- **Re-installing:** if the app is deleted, or signed with a different Apple ID, its Keychain and Secure Enclave key are lost. You then re-pair with the car (about 1 minute plus a key-card tap).

Alternatives rejected:
- **Sideloadly / AltStore Classic:** refresh needs a computer.
- **AltStore PAL:** only available in the EU, Japan and Brazil.
- **Paid or enterprise certificates:** they cost money and get revoked.
- **xtool:** needs the laptop for every build.

## 3. Siri and Shortcuts

- **App Intents need no paid Siri entitlement.** `com.apple.developer.siri` is only for SiriKit Intents extensions. VERIFIED: Apple "Configuring Siri support". So the feature is available to free-account apps (INFERRED, strong).
- **Each built-in App Shortcut phrase must contain the app name.** VERIFIED: Apple DTS forum thread 799864 and the HIG. So the built-in phrases are like "Open the front left door with Openheimer".
- **Exact phrase "Hey Siri, open the front left door":**
  - Supported by creating a personal shortcut with that name that runs Openheimer's action. Siri runs user shortcuts by name. VERIFIED: Apple Support.
  - Openheimer's setup guide walks you through adding all four (about 1 minute).
- **Running without opening the app:** `supportedModes = .background` (iOS 26+). The intent gets a 30-second budget. VERIFIED.
- **Bluetooth from a background intent:** INFERRED to work with the `bluetooth-central` background mode, connecting to the car's remembered peripheral ID. Needs testing on the phone.
- **Security:**
  - `authenticationPolicy = .requiresLocalDeviceAuthentication` means the iPhone itself must be unlocked. VERIFIED.
  - `requestConfirmation(...)` (iOS 18+) asks "Open the front left door?" before anything is sent. VERIFIED.
  - Face ID prompts cannot be shown from a background intent. VERIFIED (`LAError.notInteractive`). So the device-unlock policy is the authentication gate.
- **Siri AI Developer Preview (iOS 27.3):** allows phrases without the app name only while the app is in the foreground. VERIFIED. Not relied upon.

## 4. Key protection

- **The Tesla key is a P-256 ECDH key, which is exactly what the Secure Enclave supports.** VERIFIED: CryptoKit `SecureEnclave.P256.KeyAgreement`.
- The private key is generated inside the Secure Enclave and can never be exported. Only an encrypted, device-bound reference is stored in the Keychain (`WhenUnlockedThisDeviceOnly`).
- **Access control is `.privateKeyUsage` only.** Biometric flags would make background Siri requests fail (INFERRED from `LAError.notInteractive`). The intent's device-unlock policy is the gate.

## 5. Must be tested physically (cannot be verified from documentation)

1. Front-passenger and rear door unlatch on your 2022 Model Y.
2. The car's own preconditions (locked versus unlocked, Park).
3. `ShiftState` value while parked and asleep.
4. BLE connect plus command from a background Siri intent on a locked or unlocked phone, within 30 seconds.
5. App Shortcuts appearing for a SideStore-signed build.
6. Keychain and Secure Enclave key survival across SideStore refreshes.
7. SideStore refresh on iOS 27.2.1 with WireGuard or LocalDevVPN.
