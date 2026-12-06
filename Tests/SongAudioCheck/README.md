# Song recognition audio checks

Build the Debug `SkywaveSDR` target into `.build/song-identification-mac`, then run `zsh Tests/SongAudioCheck/run.sh`. Set `SKYWAVE_SONG_BUILD` to use a different derived-data folder. The check links the built production app objects and imports its testable module, following the existing native architecture checks.

The fake I/Q backend generates a 1.2 kHz tone on broadcast FM and AM carriers. Those samples pass through the actual `ReceiverRadio` acquisition, demodulator and listening filters. Checks cover correctly scoped 48 kHz stereo song PCM before volume/mute, identical remote-relay PCM, preserved software notch and hardware filter settings, one hardware connection, generation invalidation for retuning/program selection/stop, suppression during scanning/RF measurement, and continued remote audio after the song tap is removed.

These checks open no radio, system audio output, Shazam session, HTTP request or UI. They do not establish real-radio song-matching accuracy, HD decoder audio behavior, actual playback/replay transitions, or audible playback quality. Playback/replay and HD song identification still need the corresponding runtime and listening checks.
