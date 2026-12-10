# HD Weather checks

Run from the repository root with:

```sh
zsh Tests/HDWeatherCheck/run.sh
```

These checks exercise the production weather history and C/Swift decoder bridge without a receiver. Generated PNG fixtures cover fully transparent overlays, sparse visible pixels (including faint alpha), translucent images, opaque RGBA, and opaque RGB. Visible coverage describes nonzero alpha only; it does not identify precipitation or other weather conditions. The original image bytes remain unchanged, and duplicate frames retain their cached coverage.

The checks also cover image validation, bounded chronological weather history, stale timestamps, traffic isolation, UTC timestamp conversion, bounds, and copying borrowed image data before the decoder callback returns. Traffic checks verify distinct tiles with the same timestamp, newest-image replacement for matching bounds, ignoring older/repeated tiles, validation failures, the received counter, and bounded tile storage. They do not verify live reception, map alignment, or SwiftUI layout.
