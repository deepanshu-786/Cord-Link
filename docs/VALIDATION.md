# Release-gate checklist

Developer preview 0.8.0: 30 local automated tests passed, and native File Provider fixture materialization was verified. Physical device and public release gates remain.

1. Compile using Xcode 26; launch the native app in light/dark modes and increased contrast; use VoiceOver and a trackpad. Check memory, Main Thread stalls and energy.
2. USB-only discovery: authorized and unauthorized ADB, charge-only cable; switch MTP manually; close competing MTP clients; multi-device isolation (never transfer to a different phone after reconnect).
3. Test Android shared storage only. Use a disposable destination. Transfer 1 MB, 100 MB, 1 GB and >=4 GB files both directions. Check SHA-256 against originals with an independent tool; test file names with spaces, quotes, emoji and newline. Test SD cards when supported; test files already present, full destination, locked phone and sleep/unplug.
4. Verify cancellation leaves no final partial file. Check cleanup of staged names; on reconnect list and confirm ambiguous states before retrying. Test discontinuities during upload rename. MTP name/rename quirks vary by device.
5. Compare MacDroid ADB vs Cord Link ADB and MTP vs MTP using the same phone/port/cable/storage, same files, fresh destination, 5 repeated runs in each direction; report median and p95 duration, MB/s, CPU, peak RSS, UI hitch time and failure rates. Do not compare localhost results with wired hardware speeds.
6. Implement safe recursive folder transfers, meaningful progress for ADB uploads, optional hash verification and duplicate-conflict policies. Add trash/delete confirmations before destructive file management. Verify Finder integration, edit-back and drag-to-Finder semantics separately.
7. Package an Apple Silicon/Intel application with all redistributable dependencies and their correct license notices, Developer ID signing/notarization, updates and clean uninstall. Do not claim a single-app standalone release until verified on a clean Mac without Homebrew.

## Current evidence

- 19 C++ fixture tests and 11 native Swift tests passed on Apple Silicon macOS 27.4 using Xcode 27.3.
- Actual ADB large-file download observed on OnePlus Nord 4 at approximately 39 MB/s (not a controlled comparison).
- Native File Provider mounted fixture: verified 8 MiB SHA-256 and nested/empty folders; transfer queue recorded successful downloads.
- Physical MTP, actual handset direct drag, clean-machine installation, Intel support, notarization and independently measured comparisons remain pending.

See [historical test notes](TEST-RESULTS.txt).
