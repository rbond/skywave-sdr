# Skywave TV display checks

Run `zsh Tests/TVDisplaysCheck/run.sh` on a Mac with Xcode. The harness uses the macOS SDK, local fixtures and the production Swift models. It needs no Apple account, paired receiver or network connection.

The checks exercise satellite propagation, stale and missing observations, pass timing across a peak and rollover, Radio Globe distances, APRS date-line framing and zoom bounds, tuning input validation, and indexed waterfall data before and after retuning. The script extracts the production tuning functions, plot, dashboard and palette without the tvOS navigation or remote client.

Review `.build/tv/displays/` for sample Mac renders of the satellite dashboard, synthetic spectrum and globe at four longitudes. Render assertions cover successful generation and dimensions. They do not test remote focus, MapKit tiles, on-device performance, real reception or tvOS layout. Run `zsh Tests/TVClientCheck/run.sh` separately for the client connection tests.
