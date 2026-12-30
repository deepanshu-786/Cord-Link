# Cord Link 0.2 — Appearance
- Light: neutral silver background, dark native text.
- Dark: charcoal background, native light text.
- Custom: choose an editable three-color gradient, any of five presets, four directions, or one imported personal wallpaper. Adjust background light/dark readability and contrast. Theme changes persist in the user's local preferences.
- Wallpaper is copied into Cord Link's app-support directory as a single bounded JPEG (2560px longest side) without network calls. Replace/remove affects only that copy, not the source.
- No tinted glass. Actual SwiftUI `glassEffect(.clear)`, `GlassEffectContainer`, and `buttonStyle(.glass(.clear))` on macOS 26 and above, standard materials on older systems. The custom backdrop receives a readability layer, not the glass itself.
- Theme settings and transfers use separate observable models; changing appearance does not create a new transfer queue or device connection.
- Reproducible package script builds a local DMG with relocatable native helpers, notices and ad-hoc signing. Public distribution and notarization remain separate release work.
- Original system effect references: https://developer.apple.com/documentation/swiftui/glass/clear and https://developer.apple.com/documentation/swiftui/applying-liquid-glass-to-custom-views.
## Native acceptance checks
1. Build on the intended Mac using `./scripts/package-macos.sh`; verify image and open app.
2. Change Light → Dark → Custom while idle and during a disposable transfer. Check transfer remains active and UI remains readable.
3. Select each gradient preset; edit all three colors and direction; verify window updates immediately. Toggle dark/light text and dimming.
4. Select one local JPEG/PNG/HEIC; verify aspect-fill and no original photo change. Replace it, remove it, and confirm gradient fallback.
5. Relaunch app and verify color settings and wallpaper persistence. Invalid photo should report error and preserve previous valid wallpaper.
6. Check macOS accessibility settings such as Reduce Transparency and Increase Contrast. No custom shader or global system appearance override.
7. Run `./scripts/test-engine.sh` and real physical ADB/MTP round-trip on a non-sensitive sample file.
The current cloud checkpoint has not been compiled against SwiftUI because the authorized Mac is offline. Do not claim the native visual checks have passed until observed.
