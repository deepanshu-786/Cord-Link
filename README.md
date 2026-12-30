<p align="center">
  <img src="docs/assets/cord-link.svg" alt="Cord Link — Your files. Directly." width="900">
</p>

<p align="center">
  <strong>Native USB file transfers for Android and Mac.</strong><br>
  No subscription. No cloud. No phone-side app.
</p>

<p align="center">
  <img alt="Preview" src="https://img.shields.io/badge/preview-0.8.0-607d8b">
  <img alt="SwiftUI" src="https://img.shields.io/badge/SwiftUI-AppKit-1777C9">
  <img alt="C++" src="https://img.shields.io/badge/engine-C%2B%2B17-00599C">
  <img alt="USB" src="https://img.shields.io/badge/USB-ADB%20%2B%20MTP-334155">
  <img alt="Regression tests" src="https://img.shields.io/badge/local%20regressions-30%20passed-2e7d32">
</p>

**Your files. Directly.** A native macOS file manager for Android devices over USB. Free read/write transfers over ADB or MTP, native two-pane browsing, transparent Liquid Glass styling, and a compiled transfer engine. No account, no cloud service, no Android companion app.

## What makes Cord Link different

- **Free two-way transfers:** files and entire folder trees over USB ADB or MTP.
- **Safety first:** non-overwriting staged copies, cancellation, optional ADB SHA-256 verification, and live progress.
- **Native Mac experience:** two file panes, Finder-style navigation, Liquid Glass themes, favorites and search.
- **Direct drag preview:** native macOS File Provider integration, with verified on-demand fixture downloads through the same transfer queue.

## Engineering highlights

| Challenge | Implementation |
|---|---|
| Reliable large-file I/O | Streamed C++17 native helpers, staged file commitments, collision-safe names and cancellation |
| Responsive Mac interface | SwiftUI + AppKit native tables, off-main-thread I/O, immediate JSON Lines progress |
| Remote files in macOS | Replicated File Provider extension and restricted Apple XPC bridge; bounded on-demand reads |
| USB interoperability | Two explicit ADB and libmtp backends, device-scoped operations; no companion app |
| Verification | 30 local regression tests, deliberate corruption detection, and SHA-256-checked native mounted-file fixtures |

**Developer preview:** The goal is an approachable, free Android-to-Mac tool, not a claim of universal compatibility or unmatched transfer speed. The real-phone direct-drag and physical MTP test gates are tracked in [validation](docs/VALIDATION.md).

## Developer preview 0.8.0

| Feature | Status |
|---|---|
| USB ADB discovery and shared-storage read/write | Real ADB downloads observed on OnePlus Nord 4; fixture round-trip tests |
| USB MTP discovery, files and folders | Native libmtp adapter built; physical read/write and compatibility matrix pending |
| Folder trees, multiselect, queue, cancel and live rate | Implemented; fixture tests for atomic copies and intermediate progress |
| Optional pre-commit SHA-256 (ADB) | Detects same-size corruption in fixtures |
| Stop/skip/keep both; folder comparison | Non-overwriting copy only; not recursive sync |
| Finder-style navigation, selection, rename, search and favorites | Native AppKit file rows; recursive search and history |
| Finder drop into Android / inter-pane drop | Implemented; validate on target macOS versions |
| Finder/Desktop export | Native promises, on-demand file-backed representation, and explicit Prepare drag fallback using completed local copies; direct Export menu. Preparation and remote downloads report normal transfer progress; Finder owns the final local copy. |
| Liquid Glass, light/dark/custom gradients and wallpaper | Native macOS glass on supported OS; persistent settings |
| Native direct drag and Finder mount | File Provider read-only mount via restricted Apple XPC; on-demand requests use the existing transfer queue. Existing in-app read/write remains free. |
| Finder edit-in-place, write-back, byte-level resume | Not implemented |

**Release caveat:** This is a developer preview. Automated file-promise recognition and completion tests use simulated storage. Native File Provider on-demand read verified on the Mac with generated 8 MiB and nested file fixtures. Actual phone mount and right-pane drag still require hands-on confirmation; Prepare drag intentionally uses a completed local snapshot; physical MTP round trips, Intel/older macOS runtime tests, and independent comparative speed benchmarks remain pending. We do not advertise speed superiority over MacDroid.

## Quick start on macOS

Install Xcode 26 or newer (macOS 26 SDK), Homebrew's libmtp and pkgconf, and the official [Android SDK Platform-Tools](https://developer.android.com/tools/releases/platform-tools).

```sh
brew install pkgconf libmtp
brew install --cask android-platform-tools
./scripts/build-macos.sh
```

The app is built into `build/Cord Link.app`. Source supports a system-material fallback for macOS 14+, but native dylib minimum OS depends on the version installed on your build machine. Local builds are ad-hoc signed, **not Apple notarized**. A personal development DMG can be built using `./scripts/package-macos.sh`. Do not treat personal packaging as a public redistribution workflow; review third-party licenses and SDK terms first.

## Connect your Android
- **ADB:** unlock the phone, enable USB debugging in Developer Options, and approve your Mac on the phone. Only the chosen physical USB device and shared storage under `/sdcard` are targeted. No rooting or security bypass.
- **MTP:** unlock the phone and choose USB File Transfer. Close other MTP file managers that may occupy the USB interface. No USB debugging needed.
- Choose a local folder, double-click remote folders, select files or folders, and use the arrows or drag between panes.
- Click **Enable direct drag** to activate the native File Provider integration. If macOS asks, enable the Cord Link location in Finder, then return to Cord Link. Drag Android rows to Desktop or a Finder folder. The virtual drive is read-only in this preview; normal in-app uploads and downloads remain free. Alternatively use **Export…** to copy to a Mac folder. Uncached Finder requests use the regular transfer queue; subsequent Finder local copies are OS-managed.
- **Tools:** safe collision policies, SHA-256 checks for ADB, folder comparison, favorites, and local transfer history. Search subfolders using the magnifying glass.

## Architecture

```mermaid
flowchart LR
  A["SwiftUI + AppKit<br/>two-pane file manager"] --> B["Transfer queue<br/>progress · conflicts · receipts"]
  F["Finder / Desktop"] --> P["macOS File Provider<br/>on-demand read-only mount"]
  P -->|restricted Apple XPC| B
  B --> C["C++17 ADB helper"]
  B --> D["C++17 libmtp helper"]
  C -->|USB| E["Android device"]
  D -->|USB| E
```

The GUI never buffers whole gigabyte-scale transfers in memory. Native helpers transfer bytes to isolated staging files, while JSON Lines carries control metadata and progress. The File Provider extension requests mounted file content through a restricted Apple XPC service, with bounded chunk delivery and no network listener.

## Transfer safety and limitations

Files are written to a uniquely named staging object and checked before final commit. Final destination names are never silently replaced. ADB transfers have a watchdog for stalled observed byte counts and can be cancelled without killing the global ADB server. Legitimate large transfers have no overall duration cap. Optional SHA-256 mode compares the source and staged target before commit; MTP checks size, not SHA-256. Folder trees preserve empty directories. Partial folders or remote staging may remain after disconnection or cancellation; review the exact location before retrying or deleting. A retry restarts a failed item rather than resuming from a byte offset.

ADB protects the shared-storage root and refuses deeper static symbolic-link path components. These checks do not promise protection against a hostile process concurrently racing path changes. MTP object handles are scoped to a device session. Keep the phone powered, unlocked where required and connected during transfer. For hardware testing use a dedicated disposable folder and non-sensitive sample files.

Bulk I/O runs in native helper processes. Measured data rates depend on port, cable, USB link negotiation, storage, transfer protocol and workload. A real Nord 4 large-file ADB download was observed at approximately 39 MB/s; this was not a controlled benchmark.

## Tests

```sh
./scripts/test-engine.sh
swift test --package-path macos
```

Tests use isolated fixture data. Coverage includes USB-only filtering, paths and root protection, cancellation/disconnect, same-size corruption, stalls, inherited pipes, no-overwrite staging, folder trees, intermediate progress, navigation and native promise metadata/handler validation. See [validation checklist](docs/VALIDATION.md), [market feature audit](docs/MARKET-FEATURES.md) and [test notes](docs/TEST-RESULTS.txt).

The [optional CI workflow template](docs/ci-example.yml) can be enabled by placing it in `.github/workflows/ci.yml`. Local test results are documented; no hosted CI success is claimed.

## Appearance

Choose Appearance for untinted native Liquid Glass on supported macOS, Light/Dark, or custom gradients and a local wallpaper. Theme data remains local. ADB/MTP and appearance toggles support clicks and cursor drags.

## Source distribution

The repository source and third-party software have separate licensing considerations. The project owner's source license has not yet been selected. See [license notice](LICENSE-NOTICE.md). Do not include personal transfers, receipts, Xcode build products, SDK executables, third-party dynamic libraries, or personal DMGs in the public repository. Review licensing and legal notices before a public binary release.
