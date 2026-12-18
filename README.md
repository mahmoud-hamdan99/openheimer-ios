<p align="center"><img src="docs/Openheimer-Logo.svg" width="120" alt="Openheimer"></p>

# Openheimer

*Now I am become Door, opener of worlds.*

Openheimer is a native SwiftUI app for iPhone. It unlatches each of the four doors of a Tesla Model Y individually, talking **directly to the car over Bluetooth** with Tesla's official vehicle-command protocol. It has:

- no Tesla account, no cloud and no server
- no analytics and no network access at runtime
- Siri and Shortcuts actions for every door

> **Status:** the code is written and covered by unit tests, but it has **not yet been compiled, installed or tried on a car**. See [docs/USING.md § Vehicle test plan](docs/USING.md#vehicle-test-plan). Unlatching the front-passenger and rear doors through Bluetooth on a 2022 Model Y is unverified until it is tested.

## What it does

- **Four doors, one at a time.** Each command contains exactly one `ClosureMoveRequest` field, chosen by the door you tapped and your car's steering side.
- **Hold to open.** You tap a door and then hold the button for 0.75 s. Nothing is ever sent automatically when the app launches, reconnects or returns to the foreground.
- **Park check.** Before unlatching, the app reads the gear from the car over an authenticated session and refuses unless it reads **P**. An optional setting lets it continue when the gear reads *inactive* and the speed is zero. That setting is off by default.
- **Honest feedback.** The app distinguishes:
  - *Door is open*: the car reported the door as open afterwards.
  - *Command accepted*: the car accepted the command, but did not report the door as open.
  - *Refused*: the car rejected the command.
  - *Uncertain*: the connection dropped or timed out after sending. The app **never retries automatically**; you check the door.
- **No duplicates.** Only one command runs at a time. There is a 5 s cooldown per door and a 1.5 s cooldown between any two commands.
- **Siri and Shortcuts.** There are four separate actions plus one action that takes the door as a parameter. Each one requires the iPhone to be unlocked and asks for confirmation before sending. Each reports failure as failure.
- **Key in the Secure Enclave.** The Tesla key is a P-256 key generated inside the iPhone's Secure Enclave. It cannot be exported.

## How it fits together

```
SwiftUI (Features/*)        App Intents (Intents/)
          \                     /
           VehicleController (@MainActor, UI state)
                     |
           DoorCommandService (actor)   ← safety rules: single-flight, cooldowns,
                     |                    park check, no auto-retry, confirmation
           VehicleLink (actor)          ← sessions, routing, response authentication
                     |
   DomainSession / SessionCrypto        ← ECDH, HMAC, AES-GCM, counters, anti-replay
   Messages (VCSEC, CarServer, UniversalMessage) + ProtoWire (hand-written protobuf)
                     |
           BLETransport (CoreBluetooth) + MessageFramer
```

| Folder | Contents |
|---|---|
| `Openheimer/Protocol` | Swift implementation of Tesla's protocol from the public spec. No generated code, no dependencies. |
| `Openheimer/Bluetooth` | CoreBluetooth transport and length-prefixed framing. |
| `Openheimer/Vehicle` | Protocol engine, the door orchestrator and result types. |
| `Openheimer/Security` | Keychain wrapper and Secure Enclave key store. |
| `Openheimer/Intents` | Siri and Shortcuts (App Intents). |
| `Openheimer/Features`, `DesignSystem` | UI. |
| `OpenheimerTests` | Tests: Tesla's published test vectors, message encoding, door routing, orchestrator safety rules with a scripted fake car, and an end-to-end simulated vehicle that verifies the real cryptography. |

**Runtime dependencies:** none, only Apple frameworks. CI uses XcodeGen (MIT). See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Documents

- [docs/FEASIBILITY.md](docs/FEASIBILITY.md): what is verified, what is inferred, and what is unknown.
- [docs/INSTALL.md](docs/INSTALL.md): building on GitHub Actions and installing with SideStore, with no Mac and nothing paid. Also covers weekly refresh and recovery.
- [docs/USING.md](docs/USING.md): pairing, Siri phrases, troubleshooting and the vehicle test plan.
- [docs/SECURITY.md](docs/SECURITY.md): threat model and an honest list of limitations.

## Building

Every push builds on GitHub Actions (`.github/workflows/build.yml`), which:

1. generates the Xcode project with XcodeGen;
2. runs the unit tests on an iPhone simulator;
3. produces an **unsigned** `Openheimer.ipa` as a downloadable artifact.

Pushing a tag `v*` also attaches the IPA to a GitHub Release. SideStore signs it on the phone with your free Apple Account.

If you have a Mac, `brew install xcodegen && xcodegen generate && open Openheimer.xcodeproj` also works, but no Mac is required.

## Disclaimer

Openheimer is an independent project, not affiliated with or endorsed by Tesla, Inc. You use it at your own risk. Never open a door into traffic, and never rely on any phone app as your only way into the car.
