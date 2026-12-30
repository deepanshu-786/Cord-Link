# Cord Link research and competitive scope

## MacDroid reference (official vendor information)

Research: 29 December 2026. MacDroid's public documentation describes USB ADB, USB MTP, Wi-Fi and Finder-style file access, including Android-to-Mac copying on the free plan. Its Pro edition unlocks writing to Android and direct on-device editing. ADB requires authorization and MTP requires unlocked File Transfer mode. The vendor describes copying folders, dragging files and connectivity for multiple Android devices; these are product functions, not evidence of a particular implementation.

Sources:
- [MacDroid General Info / FAQ](https://www.macdroid.app/faq/macdroid-general-info/)
- [Android file transfer](https://www.macdroid.app/transfer-files-from-android-to-mac/)
- [MTP setup](https://www.macdroid.app/faq/connect-and-mount-android-device-using-mtp/)
- [MacDroid product page](https://www.macdroid.app/)

Cord Link is an independent implementation: free two-way data transfer; no subscription, no account, no companion app, no copying proprietary MacDroid code or bypassing its licensing. Android USB only, as the updated project scope.

## Architecture

SwiftUI/AppKit window for a native experience. macOS 26 uses Apple's clear glass material without a custom color tint; older systems use native material. Buttons and file tables remain responsive while transfer work happens in separate compiled C++ processes. Direct file-descriptor I/O and native ADB/libmtp move the bytes. JSON Lines carries metadata, end results and throttled progress only. Every operation is device-scoped. ADB/MTP are explicit choices, not automatically switched during a write.

- [Apple SwiftUI clear glass variant](https://developer.apple.com/documentation/swiftui/glass/clear)
- [Google Android Debug Bridge](https://developer.android.com/tools/adb)
- [Official Platform Tools](https://developer.android.com/tools/releases/platform-tools)
- [libmtp public API](https://github.com/libmtp/libmtp/blob/master/src/libmtp.h.in)

### Finder integration (0.8.0 read-only preview)

MacDroid's Finder-volume workflow is an important parity goal. Evaluate Apple's user-space FSKit/File Provider suitability for object-based, non-block devices; test how Finder rename, read, write, close, eviction and disconnect behave on real hardware. Do not rely on a kernel extension or disable SIP by default. The native File Provider extension now exposes remote placeholders and materializes their contents via the existing queue using restricted Apple XPC. The mount is deliberately read-only; physical device compatibility and safe write-back are future release gates.

- [Apple FSKit](https://developer.apple.com/documentation/fskit/)

## Throughput engineering

ADB is the likely first high-speed path on supported devices. It is not always faster: USB negotiation, phone UFS/eMMC, internal storage, daemon/host build, MTP responder behavior and cable quality matter. For compressed photos/videos/ZIP, avoid wasting CPU on compression. Benchmark optional ADB compression on compressible test data; benchmark MTP per device. MTP sessions are serialized to avoid concurrent transactions; one active long-running transfer per phone is the conservative baseline. File transfers stream to disk; don't read entire gigabyte files into RAM. Distinguish accepted USB link rate (e.g., theoretical bits/s) from sustained verified payload MB/s.

Large-file and many-small-file tests should be separate. ADB's eventual optimized batch path may amortize process startup and per-file round trips; protocol-specific resume requires explicit device support and careful integrity validation. No fake speed claims.
