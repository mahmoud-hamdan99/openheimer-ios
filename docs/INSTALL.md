# Installing Openheimer: no Mac, nothing paid

Getting Openheimer onto your iPhone takes three pieces of free tooling:

| Stage | Tool | Where it runs | How often |
|---|---|---|---|
| Compile | GitHub Actions (macOS runner) | GitHub's servers | On every code change |
| Sign + install | SideStore + your free Apple Account | iPhone | Once per new version |
| Bootstrap SideStore | iloader + iTunes | Windows laptop | **Once** (and for recovery, see below) |
| Keep the app working | SideStore "Refresh" | iPhone | At least every 7 days, which can be automated |

Your passwords are only ever typed into the official login pages (GitHub, Apple) or into SideStore on your phone. Never type them into a chat, a script or this repository.

---

## A. Build on GitHub (once)

1. Create a free GitHub account and an **empty public repository** named `openheimer-ios`.
   - A public repository gets unlimited free macOS build minutes, and you can download the app from Safari without logging in.
   - The source contains no personal data, keys or VINs.
   - A private repository also works, but is limited to roughly 190 macOS minutes a month. A build takes about 10–15.
2. Push this folder to that repository. Git for Windows opens the GitHub sign-in in your browser the first time.
3. The **Build** workflow runs automatically. When it turns green, create a release by pushing a tag, for example `v1.0.0`.
4. The workflow attaches `Openheimer.ipa` and its `.sha256` to the release at `https://github.com/<you>/openheimer-ios/releases/latest`.

## B. Laptop, once: put SideStore on the iPhone

> Follow SideStore's official guide alongside this: <https://docs.sidestore.io/docs/installation/prerequisites>. It is the source of truth if anything here differs.

1. Install **iTunes from Apple's website** (not the Microsoft Store version), as SideStore's docs specify. iTunes provides the USB drivers that iloader needs.
2. Download **iloader** from its official GitHub releases page, linked from SideStore's docs.
3. Connect the iPhone by USB, unlock it and tap **Trust This Computer**.
4. In iloader, sign in with your Apple Account and install **SideStore 0.7.0-alpha or newer**. Versions 0.6.4 and older have broken Apple sign-in. iloader also places the *pairing file* SideStore needs.
5. On the iPhone, open **Settings → Privacy & Security → Developer Mode**, turn it on and restart. The toggle appears after the first sideloaded app is installed.
6. Open **Settings → General → VPN & Device Management** and trust your Apple Account's developer profile if iOS asks you to.

**The laptop is no longer needed after this,** except for the recovery cases below.

## C. On the iPhone: the loopback VPN

SideStore signs apps on-device by talking to the phone through a local "loopback" VPN. **No traffic leaves the phone through it.**

- **LocalDevVPN** was removed from the App Store around 9 December 2026. If you ever downloaded it, you can still install it from **App Store → your account → Purchased**. Use it if available.
- Otherwise use **WireGuard** (free, App Store id1441195209). SideStore's help team recommends it since LocalDevVPN was removed (SideStore issue #1826, Dec 2026):
  1. Sign in to SideStore, then *Settings → User Customizations → Export WireGuard Config* and import it into WireGuard.
  2. *Settings → User Customizations → EMProxy (WireGuard) Server*: **ON**. Fully close and reopen SideStore.
  3. *Settings → Developer Options → Start EMProxy*, then switch the WireGuard tunnel on.
  The tunnel's endpoint should be `127.0.0.1`, so it only loops back to the phone itself.

> **iOS 27 / SideStore 0.7.0 sign-in or refresh errors** (`-45063`, "could not determine this device's UDID", `DeviceEndpointNotInitialized`): see the tested fixes in [PROGRESS.md § SideStore setup: lessons learned](PROGRESS.md#sidestore-setup-lessons-learned-ios-2721-sidestore-070).

## D. Install Openheimer

1. In Safari, open your repository's latest release and download `Openheimer.ipa`. It saves to the Files app.
2. Turn the loopback VPN on, open SideStore, go to **My Apps → +** and choose `Openheimer.ipa`.
3. Open Openheimer and follow the pairing steps in [USING.md](USING.md).

**Free-account limits:** 3 sideloaded apps at once (SideStore counts as one) and 10 new app IDs per week. Openheimer uses one app ID and no extensions.

## E. Keep it alive: refresh at least every 7 days

Free signing lasts **7 days**. Refreshing re-signs everything in place and keeps your data, including the car key.

- **Manual:** turn on the VPN, open SideStore and tap **Refresh All**. This takes a few seconds.
- **Automatic (recommended):** in the **Shortcuts** app, add a *Personal Automation*:
  - **Time of Day**, daily, *Run Immediately*.
  - Actions: *Open App: SideStore* → *Wait 5 seconds* → *SideStore: Refresh All*.
  - On iOS 27, SideStore must already be running for the refresh action to work, which is why the *Open App* step comes first (SideStore issue #1584).
  - The VPN must be on. WireGuard and LocalDevVPN can be left connected.
- SideStore also shows the days remaining for each app. Glance at it occasionally.

## F. Updating Openheimer

When a new version is released:

1. Download the new `Openheimer.ipa` in Safari.
2. Install it over the old one through SideStore.

Same app, same Apple Account: the car key and settings are kept.

## G. When the laptop is needed again (recovery)

| Situation | Fix |
|---|---|
| More than 7 days passed without a refresh, and SideStore itself won't open | Redo **B** with iloader. Openheimer's data survives if the app isn't deleted. |
| An iOS update broke the pairing file (SideStore errors about pairing or the device) | In iloader, choose *Manage Pairing File* and reinstall it. |
| Apple temporarily breaks SideStore sign-in | Wait for a SideStore update. Installed apps keep working until their 7 days run out. |
| You deleted Openheimer, or re-signed it with a **different** Apple Account | The key is gone by design. Reinstall the app and re-pair with the car (about 1 minute). Remove the old key from the car under *Controls → Locks*. |

## H. What costs money? Nothing

- GitHub Free with a public repository: unlimited Actions minutes on standard runners.
- Apple Account: free, no Developer Program.
- SideStore, iloader, iTunes and WireGuard: free.
- No servers, subscriptions or hosting. Openheimer itself makes no network connections.
