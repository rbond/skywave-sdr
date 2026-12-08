# Offline APRS symbol checks

Run `zsh Tests/APRSSymbolCheck/run.sh` from the repository. The checks compile the production shared renderer/reference, package the real asset catalog and description/notice resources in a small Mac test app, and render both full symbol tables plus overlay examples in light and dark appearances.

Assertions cover all 188 primary/alternate slots, symbol code validation, all 36 canonical overlay characters, bundled sprite dimensions and description metadata, distinct rendered glyphs, and the same honest fallback for absent or malformed symbols even when newer weather data exists. Raster comparisons allow one channel byte of colour-conversion rounding. They do not connect a radio or network service.

Settled `NSHostingView` snapshots include the complete symbol contact sheets, the actual shared navigation/type-filter controls at 320 points in light/dark appearances, a larger Dynamic Type environment, and the shared reference sheet. Files are written beneath `.build/aprs-symbol-check/`. The Mac Dynamic Type environment checks narrow layout composition; it does not establish native iPhone text sizing or accessibility behavior.

This is a native macOS rendering and resource check. The iOS target must also compile; native iPhone layout, VoiceOver, Dynamic Type and interaction require a simulator runtime or physical device.

The artwork is pinned to [hessu/aprs-symbols](https://github.com/hessu/aprs-symbols/tree/f2286a9cd43eb6ba4501250b4c39fff111e3796c); its mixed per-symbol notices and the CC BY-SA 4.0 description-index attribution are bundled in `Shared/APRSSymbols-CREDITS.txt`. No runtime download occurs.
