# Openheimer: notes for future sessions

Native Swift/SwiftUI iOS app that unlatches each door of the user's 2022 Tesla Model Y over **direct BLE** (Tesla vehicle-command protocol). No cloud, no server, no Tesla password.

**Start here:** [docs/PROGRESS.md](docs/PROGRESS.md) covers current status, what's verified, next steps, release workflow, and the SideStore/iOS 27 workarounds. The original brief is `D:\Tesla\Openheimer-Starter-Kit\Openheimer - Claude Code Project Prompt.txt`; its rules still apply.

## Hard rules from the brief
- 100% free: no paid Apple Developer Program, certificates, hosting, subscriptions or runtime services. The app must never depend on Claude or any AI.
- Never ask for the Apple Account password, Tesla password, private keys or recovery codes in chat. The user types credentials only into Apple, GitHub, iloader or SideStore.
- Don't install software or run scripts without explaining them and getting approval. Review every dependency (license, maintenance, security, cost). There are no runtime dependencies today; keep it that way.
- Never fabricate test results, invent Tesla protocol details, swap in a cloud implementation, or claim a door works before it's tested **on the car**.
- Don't bypass Tesla security or extract keys from other apps or devices.
- No credentials in logs, no keys in source, no analytics, no extra network permissions. Nothing secret goes in UserDefaults.
- The Windows laptop must not become a recurring requirement. Refresh happens on the iPhone through SideStore.
- Siri/Shortcuts support for each door is mandatory: confirmation plus device authentication, and honest failure reporting.
- Safety: one door field per command, the car must verify Park, single-flight, no automatic retry of uncertain results, nothing sent on launch or reconnect.

## Working environment
- Windows 11, no Mac, **no local Swift toolchain**, so GitHub Actions (`macos-26`) is the compiler and test runner. Python is not installed; use node or PowerShell for scripting.
- Commit identity is repo-local and uses the GitHub noreply address. Don't change it.
- Commit, push and tag only when the user asks. A `v*` tag publishes a release IPA that the user installs through SideStore.
- Protocol reference: teslamotors/vehicle-command (Apache-2.0) at commit `c5bdbc3`. Test vectors are in `OpenheimerTests/ProtocolVectorTests.swift`.
