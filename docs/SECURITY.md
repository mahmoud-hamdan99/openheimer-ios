# Openheimer: security review

This document describes what Openheimer protects, how, and where its protection stops. It is based on the code as written. **Nothing in it has been tested on a real device or car yet**, and claims that depend on testing are marked as such. Storing a key in the Keychain does not by itself make an app secure, so this document does not argue that way.

## Assets

1. **The vehicle key.** This P-256 private key is enrolled on the car's whitelist. Anyone holding it can send whatever commands its role permits.
2. **Physical safety.** No door should open when you did not intend it, while the car is moving, or on the wrong side.
3. **Privacy.** The VIN, when and where you use the car, and your door usage.

## Threats and mitigations

| Threat | Mitigation | Residual risk |
|---|---|---|
| Key theft from the phone (backup, file copy, malware) | The key is generated inside the **Secure Enclave** (`SecureEnclave.P256.KeyAgreement`) and can never be exported. The Keychain holds only an encrypted, device-bound blob (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, not synchronized to iCloud, not restored to another device). | Code running in the app on an unlocked phone can still *use* the key. Since iOS forbids that for other apps, the practical risk is a compromised OS or someone who has your unlocked phone. |
| Someone with your unlocked phone | Opening a door needs a deliberate tap plus a 0.75 s hold. Siri and Shortcuts require the device to be unlocked (`.requiresLocalDeviceAuthentication`) **and** a spoken or tapped confirmation. | There is no Face ID prompt per command. Biometric-gated key usage would make the key unusable from background Siri requests (`LAError.notInteractive`). Unlocking the device is the gate, just as it is for the Tesla app. |
| A locked or stolen phone | The key's accessibility is `WhenUnlocked`, so it is unusable while the phone is locked. Intents require unlock. | None beyond iOS's own guarantees. |
| Radio eavesdropping and replay | All commands use Tesla's session protocol: ECDH session key, AES-128-GCM with authenticated metadata (VIN, domain, epoch, counter, 5-second expiry). The car rejects replayed or expired commands. | Bluetooth LE metadata such as timing and packet sizes is visible to nearby receivers. |
| Forged replies (a nearby attacker answering instead of the car) | The app requests encrypted responses (`FLAG_ENCRYPT_RESPONSE`). Encrypted replies are authenticated with the session key and an anti-replay window. Forged ones are **dropped silently** (tested in `SimulatedVehicleTests.testForgedReplyIsDroppedAndTimesOut`). **The gear (Park) check accepts only an authenticated reply**; an unauthenticated one means "Park not verified" and nothing is sent. | See "Unauthenticated status" below. |
| Wrong door | Each command carries **exactly one** door field. Mapping from screen door to `frontDriverDoor` and the others goes through your steering side, covered by tests for all 8 combinations. Trunk, frunk and charge port are not representable in the app's types. | Choosing the wrong steering side in Settings would swap left and right. The app shows the setting during pairing and in Settings. |
| Unlatching while driving | The app requires an authenticated gear reading of **P**. The optional "inactive gear + zero speed" setting is off by default. The car also enforces its own rules (`GENERICERROR_VEHICLE_NOT_IN_PARK`). | The car's own interlocks are not documented. Testing will show them. |
| Duplicate or unintended commands | Only one command runs at a time, checked before any suspension point. There is a per-door cooldown of 5 s and a global one of 1.5 s. There is **no automatic retry** after an uncertain result. The single exception is one resend after the car *definitively rejected* the command for a session desync, which means it did not execute it. Nothing is sent on launch, reconnect or foreground. Opening the app only reads status, and never wakes the car. | — |
| Over-privileged key | The key is paired as **Driver** by default. Driver keys cannot add or remove keys. Owner is available behind an explicit toggle. | Driver can still unlock and drive. That is inherent to a phone key. |
| Credentials | The app never asks for a Tesla account or password. There is no network code, no `NSAppTransportSecurity` exceptions and no analytics SDKs. | Signing uses your Apple Account inside **SideStore**, not Openheimer. See INSTALL.md. |
| Logs | Diagnostics stay on the device in memory (200 entries, cleared on quit). The VIN is masked to its last 6 characters, and no key material is ever logged. The `os_log` mirror is marked `.private`. | — |

## Unauthenticated status

The car's `GET_STATUS` reply (lock state, door states, sleep state) is **not** cryptographically authenticated in Tesla's protocol. The reference client also reads it without authentication. Openheimer uses it for three things:

- **Display.** A forged reply could show the wrong door or lock state.
- **"Already open" pre-check.** A forged "open" makes the app skip sending. This fails *safe*: the door simply doesn't open.
- **Confirmation after sending.** A forged reply could turn "Command accepted" into "Door is open", or the reverse. This is the one place where feedback could mislead. An attacker would need to be within Bluetooth range, actively injecting at the right moment. The car itself still only acts on authenticated commands.

It is **never** used to decide whether moving is safe. Only the authenticated gear reading decides that.

## Pairing

Pairing sends an add-key request over Bluetooth. **The car adds nothing until someone taps an existing Tesla key card in the car and confirms on the touchscreen.** No Tesla credentials are involved. Each phone key can be removed from the car's *Controls → Locks* screen at any time. Do that if you lose the phone.

## Signing and distribution trust

- The IPA is built from this source on GitHub-hosted runners. The workflow uses only GitHub's own actions and XcodeGen from Homebrew, and stores no secrets.
- Each build publishes a SHA-256 checksum alongside the IPA.
- SideStore re-signs the app on the phone with your free Apple certificate.
- Your Apple Account password is entered only into SideStore, which is third-party open-source software (AGPL-3.0). That is a trust decision you make, and it is documented in INSTALL.md.

## Known limitations (honest list)

1. Nothing has been verified on hardware yet. See [USING.md § Vehicle test plan](USING.md#vehicle-test-plan).
2. Status replies are unauthenticated (above).
3. There is no per-command biometric check, for the Siri background reason explained above.
4. If the free signing certificate lapses (7 days without a refresh), the app won't launch until it is re-signed. Your key survives only if the app is not deleted and is re-signed with the **same** Apple Account. Otherwise you re-pair.
5. The app has not had an independent security audit. The protocol code was written from Tesla's public specification and checked against Tesla's published test vectors and a simulated vehicle.
