# solstone-photos-swift

Shared Swift package for Apple photo library sync for [solstone-swift](https://github.com/solpbc/solstone-swift) and [solstone-macos](https://github.com/solpbc/solstone-macos). It provides two library targets:

- **`SolstonePhotosCore`**: wire types, photo-collection contract structures, persistent local sync state, deterministic hashing and raster-only JPEG encoding via `ImageIO`/`CoreGraphics`, view-state resolution, outbox primitives, and the sync coordinator. No `Photos`, `UIKit`, `AppKit`, or `SwiftUI` imports.
- **`SolstonePhotoKit`**: `PHPhotoLibrary` wrapper for metadata-only full and incremental scanning (`PHPersistentChangeToken`), chunked `PHCloudIdentifier` mapping, library availability observation, local-only unmodified original SHA-256 hashing, and upright raster-only JPEG export (clamped 64 to 1024 px; `PhotosLibraryEngine` defaults to 512 px).

## Status

Active development. Intended to be consumed by `solstone-swift` and `solstone-macos` at pinned revisions and tags.

## Requirements

- Swift 6.2+ toolchain (Swift 6 language mode)
- macOS 15+ / iOS 26+ (OS 27 `Photos` metadata APIs are gated behind runtime availability checks and remain optional)
- External dependencies: none (Apple system frameworks only)

## Build and test

```sh
make install   # resolve package manifest
make test      # run unit tests on macOS
make ci        # run hygiene checks, strict macOS build/tests, and iOS Simulator tests
make format    # format Swift sources when swift format is installed
make clean     # remove build artifacts
```

Tests run offline against wholly synthetic fixtures with no network access and no real photo libraries.

## Layout

- `Sources/SolstonePhotosCore/`: shared Apple wire types, store, outbox protocol, image encoder, view-state resolver, and `PhotosLibraryEngine`
- `Sources/SolstonePhotoKit/`: `Photos.framework` adapter (`PhotoKitLibrary`, persistent change history, availability observer, raster-only JPEG export)
- `Tests/SolstonePhotosCoreTests/`: unit tests for wire contracts, image encoding, and `PhotosLibraryEngine` plus synthetic fixtures
- `Tests/SolstonePhotoKitTests/`: unit tests for PhotoKit authorization, availability, change history, and identifier helpers

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

AGPL-3.0-only. See [LICENSE](LICENSE).
