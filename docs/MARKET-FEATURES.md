# Cord Link market research and feature audit
Research from official product and platform documentation, December 30, 2026. Scope: Android↔Mac USB, no Android companion, free full read/write. Independent implementation; no competitor source copied.
- [MacDroid](https://www.macdroid.app/): ADB/MTP, device mounting in Finder, editing, drag/drop, paid bidirectional transfer. Wireless excluded by product scope.
- [OpenMTP](https://github.com/ganeshrvel/openmtp): two panes, USB MTP, large files, grid/list, multi-selection, keyboard shortcuts, hidden files, rename/new folders. Published speed claims depend on hardware.
- [Commander One](https://commander-one.com/manual/): dual panes, tabs, queue, sorting, search, copy/paste, create/rename/delete, file info and archive features. Cloud and FTP excluded for now.
- [iDroid](https://apps.apple.com/us/app/idroid-explorer-for-android/id6746444380?mt=12): MTP/ADB, clipboard, batch operations, sorting, SD cards, multiple devices.
- [iMazing Android](https://imazing.com/guides/imazing-android-features): local USB file browsing, structured storage, photos/video import/export.
- [Apple FSKit](https://developer.apple.com/documentation/fskit) and [File Provider](https://developer.apple.com/documentation/fileprovider/replicated-file-provider-extension): potential native Finder integration routes. Neither is a drop-in Android filesystem. Need extension, identifiers, entitlements, disconnect behavior, cache coherency and conflict handling; do not weaken SIP or Gatekeeper.
## Implemented in 0.4
| Feature | Status |
|---|---|
| ADB/MTP USB and full bidirectional read/write | Existing, real-device validation ongoing |
| Multi-file selection, drag/drop, recursive folder trees | Existing; ADB simulated round-trip verifies byte content and empty folders |
| Individual and folder progress, copied/total, live Mbps/Gbps | Existing, engine test verifies actual intermediate push sizes |
| Native Liquid Glass themes; custom gradient/wallpaper | Existing native Mac UI |
| Reliable native table double-click, explicit open chevron, Back/Forward/Up | Implemented |
| Finder-style quick locations, friendly MTP breadcrumbs | Implemented |
| Name/size sorting, current-folder filter, hidden file toggle | Implemented |
| Copy/paste between panes, context menus and keyboard access | Implemented; app-local clipboard, not Finder export |
| Mac folder creation/rename; remote folder creation/rename | Implemented; no silent overwrite |
| Mac Trash, Android confirmed deletion (file/empty folder only) | Implemented; recursive deletion intentionally refused |
| Native Quick Look | Local preview, Android temporary copy limited to 200MB; no edit-back |
| Storage free space | Mac + ADB df + MTP storage metadata |
| Current device auto-detection and manual refresh | Detect while disconnected; multiple detected devices selectable |
| Clear completed, pause queue on errors, cancel | Implemented; no unsafe silent retry |
## Remaining engineering work
Finder sidebar/mounted phone and edit-back; persistent resumable transfers at byte offset; safe conflict choice (skip/keep both/replace with explicit approval); grid/thumbnail view; date/type sorting and recursive search; persistent favorites/tabs; bulk rename; SD/APK device-specific features behind explicit authorization (ADB shared storage only, MTP can expose multiple storage volumes); phone-to-phone transfers; Finder file promises; benchmarks for actual OnePlus Nord 4 over USB 2.0; checksum mode; notarization and portable older-macOS builds. These are not claimed as delivered in 0.4. Wireless, remote services, device-root bypasses and generic system features unrelated to USB file transfer are intentionally outside scope.

## 0.6 research and implementation
More sources: [Microsoft Robocopy](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/robocopy), [TeraCopy copy and verify](https://support.codesector.com/en/articles/8789942-copying-and-verifying-files), [FreeFileSync comparison](https://freefilesync.org/manual.php?topic=comparison-settings), [Finder organization](https://support.apple.com/guide/mac-help/organize-your-files-in-the-finder-mchle9f0a1b2/mac), [Everything searching](https://www.voidtools.com/support/everything/searching/), [Phone Link transfer](https://support.microsoft.com/en-gb/windows/apps/phonelink/seamlessly-transfer-content-between-your-devices), [Android Debug Bridge](https://developer.android.com/tools/adb?authuser=1).
- Native Tools sheet: persistent Stop/Skip/Keep both collision preferences; fail-closed exclusive atomic commit remains in engine. No overwrite mode.
- Optional ADB SHA-256 source/staging comparison before final commit; detects equal-size corruption (tested on both upload and download). Device must support sha256sum or verification fails safely; MTP still verifies size only. Hashing adds reading and processing time.
- Pause after current top-level item, explicitly retry failed ADB jobs, remove queued jobs, clear inactive entries. MTP session changes require reselection to avoid stale handles. Retry restarts a failed item, not byte-offset resume.
- Remaining time estimate from measured throughput; local persistent history (latest 500 entries), CSV export, clear history.
- Compare successfully loaded open folders and copy only missing top-level names, never overwrite or delete existing. Shared names are not assumed content-identical; no recursive sync or automatic deletion.
- Persist Mac and device-scoped ADB folder favorites; quick jump through menu or Tools path. MTP object IDs not persisted across connections.
- Cancellable scoped recursive searches with kind and name filtering (500 folders/results, 100k entries, depth 64); shows scan limits and inaccessible folders; open parent or copy selected results. No background index or network. Current folder type filter.
- Free space preflight for scanned folder copies. Existing size/atomic staging checks remain.
- Later high-priority engineering: native Finder mount and external drag promises, resumable byte-range transfers/crash-safe folder journals, optimized ADB small-file batching (benchmark before shipping), photo gallery and incremental verified backup, MTP readback hash option, safe batch rename, device-specific real-world ADB/MTP cable tests.
- Intentionally excluded: calls/SMS/screen mirroring, wireless/cloud services, APK installing, protected app data, system changes, root and companion-app workflows. These do not improve the core USB file manager or conflict with product scope. No claim of exceeding MacDroid speed without controlled physical-device comparison.
