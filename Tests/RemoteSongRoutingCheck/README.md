# Remote song source routing check

Build the Debug `SkywaveSDR` target into `.build/song-identification-mac`, then run
`zsh Tests/RemoteSongRoutingCheck/run.sh`. Set `SKYWAVE_SONG_BUILD` to use another
derived-data folder. The check imports the built production module and links its
app objects using an alternate test entry point.

The production `IPhoneReceiverRouter.songIdentificationTarget` is exercised with
two already-running fake SDR engines. The Mac Desk uses A and the phone owns B,
including same-model, duplicate-serial and same-frequency cases. Assertions prove
the target contains B's actual engine, physical identity, frequency, generation
and HD program while the Desk remains on A. Unsupported Kenwood/direct-Radtel,
unknown receivers, stopped reception, Replay, unsupported modes and closing
routes remain unavailable. Resolving targets must issue no start/stop/tune or
audio-tap mutation and must retain existing phone ownership.

The fixture uses isolated preferences and a temporary test database. It opens no
radio, system audio output, Shazam session, network connection or UI. These
checks establish routing only; catalog matching and physical iPhone presentation
still require device testing.
