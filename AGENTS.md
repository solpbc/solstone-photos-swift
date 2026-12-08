# Agent guide for solstone-photos-swift

This repository is a shared Swift library package for `solstone-swift` and `solstone-macos`, intended to be consumed at pinned commits and version tags. Read this guide before modifying code.

## Engineering rules

1. **Follow the wire contract.** Types and payload shapes match `solstone-journal`'s `client_ingest_authority.json` and generated fixtures under `docs/openapi/client-ingest-contract/`. Verify wire changes against the synthetic fixture tests rather than editing fields by assumption.
2. **Two consumers only.** Export `public` API strictly for `solstone-swift` and `solstone-macos`. Avoid speculative abstractions, unused options, and compatibility shims.
3. **Preserve deployment floors.** The package targets macOS 15+ and iOS 26+. Guard newer OS APIs behind runtime `#available` checks (`macOS 15.2+` / `iOS 18.2+` for `PHCloudIdentifier.archivalStringValue` with `stringValue` fallback; `macOS 27+` / `iOS 27+` for `PHAssetExtendedMetadata`, `PHAsset.rating`, and `prefetchAssetExtendedMetadata`). Newer OS features remain optional and never raise the package floor.
4. **Configuration over platform conditionals.** Pass platform identity, logger subsystems, download policies, and transport/outbox implementations through initializers and protocols. Keep `#if os(...)` / `#if canImport(...)` strictly limited to framework type differences (`UIImage` vs `NSImage` in `SolstonePhotoKit`, `FileProtectionType` where needed).
5. **Strict Swift 6 concurrency.** Both targets compile with `.swiftLanguageMode(.v6)` and without implicit `@MainActor` default isolation so the package works under both SwiftPM and XcodeGen consumers. Annotate `@MainActor`, `nonisolated`, and `Sendable` explicitly. Never add `nonisolated(unsafe)` or `DispatchQueue.main.async` (enforced by `make hygiene`). Only use `@unchecked Sendable` for lock-guarded framework callback bridges or immutable thread-safe framework values (such as `CGImage`), with an inline `// why:` comment.
6. **Zero external dependencies and zero telemetry.** Use Apple system frameworks only; do not add external packages to `Package.swift` without updating `README.md`. Never add analytics, telemetry, crash reporting, or outbound calls to any host outside the caller-supplied transport.
7. **Raster-only reduced JPEG copies.** Keep exported reduced JPEG previews free of EXIF, GPS, XMP, IPTC, and comment metadata. Validate encoder output with the JPEG marker tests.
8. **No real personal data, ever.** Do not place photos, names, locations, real asset identifiers, live device logs, credentials, or any other data about a real person into this repository at any stage (collection, input, processing, storage, fixtures, tests, output, logs, telemetry, analytics, or observability), including de-identified, anonymized, aggregated, pseudonymized, encrypted, or otherwise-transformed forms. Every test fixture and identifier in this repository must be wholly synthetic.
9. **Maintain sole-authored provenance.** Do not copy outside-authored code into this repository. See [CONTRIBUTING.md](CONTRIBUTING.md).
10. **Never log private metadata or payload bytes.** Log lifecycle and error states through `os.Logger` with explicit privacy annotations; never use `print()` in `Sources/`.

## Build and verification

- `make install`: resolve package manifest
- `make test`: run macOS unit tests (`swift test --no-parallel`)
- `make ci`: run `hygiene`, strict macOS build (`-warnings-as-errors`) and tests, and iOS Simulator tests (`xcodebuild`)
- `make format`: run `swift format` when available
- `make clean`: delete `.build` and `DerivedData`

Every Swift file in `Sources/` carries:

```swift
// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc
```

## Safety rails

- Do not weaken `make hygiene`, remove `-warnings-as-errors`, or skip failing tests.
- Do not force-push `main` or move/retag an existing release tag. New code requires a new tag.
- Do not add `.github/workflows/`; CI runs locally.
- Keep `SolstonePhotosCore` free of `Photos`, `UIKit`, `AppKit`, and `SwiftUI` imports.
- Do not parse or split opaque `PHCloudIdentifier` archival strings.
- Never fetch a cloud-only original asset solely to compute a hash (`isNetworkAccessAllowed = false` on original resource reads).
