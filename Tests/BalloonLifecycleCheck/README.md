# Balloon helper pipeline lifecycle

Build the macOS SkywaveSDR Debug target, then run `zsh Tests/BalloonLifecycleCheck/run.sh`. Set `SKYWAVE_DERIVED_DATA` when using a build folder other than `.build/Xcode`.

The harness links the actual production objects and injects a simulated RTL-SDR inventory plus three local Python helper fixtures. It checks that a sparse RS41 report arrives before the helpers close, even after the tuner writes 512 KB of diagnostics; only the final diagnostic tail appears in the result. Normal EOF, explicit Stop and launch failure must settle the receiver, release its reservation and reap every launched helper. No physical discovery, receiver driver, installed app or RF operation is used.

Weather Balloon Tracker and its helper chain are macOS-only. The change has no shared model or remote command impact and requires no iPhone UI change. Live RS41 reception and physical receiver disconnect/recovery remain hardware checks.
