# Third-party notices

Openheimer has **no third-party runtime dependencies**. It uses only Apple frameworks
(SwiftUI, CoreBluetooth, CryptoKit, Security, AppIntents).

## Tesla vehicle-command (Apache License 2.0)

Openheimer's Swift protocol implementation was written independently from the public protocol
specification and protobuf definitions in [teslamotors/vehicle-command](https://github.com/teslamotors/vehicle-command)
(commit `c5bdbc35ed54bd62d68b0db997c189b6fdffbf2f`, 2026-12-10), licensed under the Apache License,
Version 2.0. Protobuf field numbers, BLE identifiers and the test vectors in
`OpenheimerTests/ProtocolVectorTests.swift` are taken from that repository's
`pkg/protocol/protobuf/*.proto` and `pkg/protocol/protocol.md`.

    Copyright Tesla, Inc.
    Licensed under the Apache License, Version 2.0 (the "License"); you may not use this file
    except in compliance with the License. You may obtain a copy of the License at
    http://www.apache.org/licenses/LICENSE-2.0
    Unless required by applicable law or agreed to in writing, software distributed under the
    License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND.

The Teslemetry `python-tesla-fleet-api` project (Apache-2.0) was consulted as a reference for the
per-door `ClosureMoveRequest` usage; no code was copied from it.

"Tesla" and "Model Y" are trademarks of Tesla, Inc. Openheimer is an independent project, not
affiliated with or endorsed by Tesla.

## Build tooling (CI only, not shipped)

- [XcodeGen](https://github.com/yonaskolb/XcodeGen) — MIT — generates the Xcode project on CI.
- GitHub-hosted runners and `actions/checkout`, `actions/upload-artifact`, `actions/download-artifact` (MIT).
