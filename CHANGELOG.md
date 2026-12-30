# Changelog

## 0.8.0 — Developer preview
- Native macOS File Provider on-demand reads via restricted Apple XPC, with the original two-pane interface retained.
- Direct drag control, real transfer queue integration and cached file URL handoff; read-only mounted view.
- 19 C++ transport and 11 native Swift regression tests passed on the development Mac.
- Verified actual OS fixture materialization (8 MiB plus nested folders). Physical phone direct drag and MTP still require validation.

## 0.7.x
- Live transfer progress, no-overwrite folder staging, ADB idle watchdog, static path guards and native file promise/export compatibility.
- Native AppKit table navigation and safer multi-selection.

## 0.6.x and earlier
- ADB/MTP file manager, themes and Liquid Glass, folder transfer, search, history, comparison, checksums and collision policies.
