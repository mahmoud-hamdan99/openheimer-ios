# Openheimer: project progress and handoff notes

Last updated: **2026-12-18**. This file is the single place to resume work from: what's done, what's verified, what's next, and what we learned the hard way. Read it first, together with the original brief at `D:\Tesla\Openheimer-Starter-Kit\Openheimer - Claude Code Project Prompt.txt`.

## Where things stand

| Phase | Status |
|---|---|
| 1. Feasibility | ✅ Done: [FEASIBILITY.md](FEASIBILITY.md) |
| 2. Environment | ✅ GitHub repo and CI; SideStore on the iPhone |
| 3. Development | ✅ v0.1.0: all features written (protocol, BLE, door service, UI, Siri) |
| 4. Testing | ✅ CI green: unit tests on the iOS simulator, including Tesla's published vectors and the simulated vehicle. ❌ Not yet tested on the vehicle |
| 5. Installation | ✅ **Openheimer v0.1.0 installed via SideStore and launches on the iPhone (iOS 27.2.1)**; the pairing screen appears |
| 6. Vehicle integration | ⏳ **Next: pairing at the car**, then the door test plan |
| 7. Delivery | ⏳ After the vehicle tests, plus the refresh automation |

## Verified on real hardware (2026-12-18)
- iloader v2.4.5 installed SideStore on the iPhone. Developer Mode is on.
- SideStore sign-in works, after the anisette and UDID workarounds below.
- The WireGuard loopback tunnel works. SideStore Health Check: Network, VPN Tunnel, Device Reachability and Pairing file are all green.
- SideStore **Refresh** works on-device, so no laptop is needed.
- Openheimer.ipa v0.1.0 installs through SideStore and opens on the pairing screen.

## Not yet verified (do these next)
1. **Pairing at the car.** You need the iPhone, the car (awake), a **physical Tesla key card** (the Tesla-app phone key can't approve), and the VIN. Use the Driver role (leave Owner off). Tap the card on the console reader, then confirm on the touchscreen. The window is 120 s.
2. **Door tests,** one at a time, starting with the driver's door, in Park. Follow the 15-step plan in [USING.md § Vehicle test plan](USING.md#vehicle-test-plan) and record the results there.
3. **Siri phrases and personal shortcuts** (the test plan covers these).
4. **Key survival across a SideStore refresh** (test plan step 15).
5. **A daily Shortcuts automation to refresh SideStore.** See "Refresh routine" below. It still has to be built and tested on iOS 27.2.1.

If something fails on the car, ask the user for screenshots and the contents of **Openheimer → Settings → Diagnostics**. That log contains no keys and shows a masked VIN.

## Key facts and locations

| Item | Value |
|---|---|
| Repository | https://github.com/mahmoud-hamdan99/openheimer-ios (public, branch `main`) |
| Local clone | `D:\Tesla\openheimer-ios` |
| Commit identity (repo-local `git config`) | `Mahmoud Hamdan <mahmoud-hamdan99@users.noreply.github.com>`. This keeps the user's work email out of public history. Keep it this way. |
| Current release | `v0.1.0`. IPA: https://github.com/mahmoud-hamdan99/openheimer-ios/releases/download/v0.1.0/Openheimer.ipa (sha256 `b5f5fb128d963a19945ad85c2a93fed5e866543fc15f1e4551c1e08a0603f8fc`) |
| CI | `.github/workflows/build.yml` on `macos-26` (Xcode 26.x). Every push runs XcodeGen, simulator tests and the unsigned IPA. A `v*` tag also creates a GitHub Release with the IPA. A run takes about 10–15 min. The first run passed on the first try. |
| Bundle ID | `com.openheimer.app` (deployment target iOS 26.0) |
| Laptop installers | `D:\Tesla\Openheimer-Installers`: iTunes 12.13.12.3 (signed by Apple Inc., verified) and iloader v2.4.5 MSI (sha256 `362226d3…5b45ec9`, matched GitHub; unsigned) |
| Apple Account | The user signs with their **main** Apple Account. A separate account failed: Apple wouldn't send an SMS code to their number. The key in the Secure Enclave is tied to this signing account and app install. Switching accounts means a reinstall and re-pairing. |
| Free-account limits | 7-day signature; 3 active apps (SideStore + Openheimer = 2); 10 App IDs a week (9 were left after installing) |

## How to ship a change
1. Edit the code in `D:\Tesla\openheimer-ios`. There is no local Swift compiler on the Windows laptop, so **CI is the compiler**.
2. Commit, push to `main`, and wait for the green **Build** run. Read the job steps through `https://api.github.com/repos/mahmoud-hamdan99/openheimer-ios/actions/runs/<id>/jobs`. Logs need GitHub sign-in to view.
3. Bump `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` in `project.yml`. Then tag `vX.Y.Z` and push the tag, and CI publishes the release.
4. On the iPhone: in Safari, download the new IPA from the release, then go to SideStore → My Apps → **+** and install it over the old one. Same Apple Account and same bundle ID means the car key and settings are kept.
5. **Never** change the bundle ID or the signing account casually; either one wipes the car key.

## SideStore setup: lessons learned (iOS 27.2.1, SideStore 0.7.0)
These are community workarounds from SideStore's GitHub issues, not official docs. They worked for this user on 2026-12-18.

1. **LocalDevVPN is gone from the App Store** (removed around 2026-12-09) and isn't in the user's purchase history. **Use WireGuard instead** ([SideStore #1826](https://github.com/SideStore/SideStore/issues/1826)):
   - In SideStore, go to **Settings → User Customizations → Export WireGuard Config** and import it into WireGuard.
   - In **User Customizations**, turn **EMProxy (WireGuard) Server ON**, then force-quit and reopen SideStore.
   - Go to **Settings → Developer Options → Start EMProxy**, then switch the WireGuard tunnel on.
   - The verified tunnel looks like this: endpoint `127.0.0.1:51820`, Allowed IPs `10.7.0.1/32`, interface `10.7.0.10/24`. It is purely local.
2. **Sign-in error `ADI native error (-45063) … Pending ADI session`** ([#1765](https://github.com/SideStore/SideStore/issues/1765)):
   - In **User Customizations**, turn **On-Device Anisette OFF**, then force-quit SideStore.
   - Under **Anisette Servers**, choose `https://mac-ani.jkcoxson.com`.
   - Go to **Anisette Client Configuration → Remote Server Sync → Fetch → Save as Overrides**.
   - In **User Customizations**, tap **Reset adi.pb** with "keep headers" ticked, then **Reset & Sign Out**. Force-quit and sign in.
   - Editing *Client Info* by hand was **not possible and not needed**.
   - Never tap **Reset to Defaults** there. Decline any "revoke certificates" offer.
3. **"SideStore could not determine this device's UDID. Please replace your pairing using iloader."** Fixed by restarting the iPhone and re-handling the pairing file in iloader ([#1287](https://github.com/SideStore/SideStore/issues/1287)).
4. **Refresh error `DeviceEndpointNotInitialized`** ([#1790](https://github.com/SideStore/SideStore/issues/1790), [#1703](https://github.com/SideStore/SideStore/issues/1703)):
   - Check that Wi-Fi is on and that **iOS Settings → Apps → SideStore → Local Network** is ON.
   - **Restart the iPhone.**
   - Turn WireGuard on, then **Start EMProxy**.
   - In **Connection Config**, leave Device IP and RemotePair Port empty and tap **Confirm**.
   - If it recurs: open **Experimental Features → Network Discovery → Local**, copy the `_remotepairing._tcp.` IPv4 port and enter it as **RemotePair Port**.
5. Health Check's orange **"Developer Disk Image not mounted (JIT unavailable)"** can be **ignored**. JIT isn't needed for installing or refreshing apps.
6. At first, Windows didn't see the iPhone over USB, even though the Apple Mobile Device Service was running. Restarting fixed it. To check from PowerShell, run `Get-PnpDevice -PresentOnly | ? FriendlyName -match 'Apple|iPhone'`.

## Refresh routine (until an automation is set up)
Openheimer was installed on **2026-12-18**, so it expires around **2026-12-25** unless refreshed. To refresh:
1. Turn WireGuard on.
2. Open SideStore. If needed, go to Developer Options → Start EMProxy.
3. Go to My Apps → **Refresh All**.

If SideStore itself ever expires, recovery needs the laptop: iloader reinstalls SideStore in place with the same Apple Account, and app data survives.

## Open questions and risks
- Do the front-passenger and rear doors unlatch over Bluetooth on a 2022 Model Y? This is unknown until tested.
- What does the car require: unlocked or locked, and will the gear read P or "Invalid" while parked and asleep?
- Does a background Siri intent reach the car within the 30 s budget? This needs testing.
- **Shortcuts automation for refresh.** It must probably also turn on the WireGuard VPN (the "Set VPN" action) and may need EMProxy started. To be designed and tested.
- `openAppWhenRun` is deprecated in the iOS 26 SDK. It's a warning only, but migrate to `supportedModes` sometime.
- `docs/INSTALL.md` describes the *generic* path. The iOS 27 workarounds above live here; fold them into INSTALL.md once they're stable.
