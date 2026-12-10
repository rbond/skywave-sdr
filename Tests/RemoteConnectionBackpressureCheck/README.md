# Remote connection backpressure checks

Run `Tests/RemoteConnectionBackpressureCheck/run.sh` on macOS with Xcode installed.

The check compiles the unchanged production `Shared/RemoteConnection.swift`
against a small controlled `Network` test module. Its worker queue can be paused
and its send completions held, making congestion and recovery deterministic
without radio hardware, sockets, public network access, or production test hooks.
The protocol stub supplies only the message/framing types this focused transport
check needs; it does not validate the production codec or TLS. The existing
`Tests/RemoteCheck/main.swift` and `Tests/RemoteLifecycleCheck/run.sh` provide
real Network.framework/TLS and production client integration coverage.

The regression queues a large frame and an unchanged state update while the
worker is paused. Both sends are admitted, then the first frame creates more
than 16 KiB of outstanding data. The second frame must still reach the transport:
callers use a true result to cache the state and avoid resending it. Further
congested state updates must return false synchronously and become retryable
after completions drain. The check also verifies the three-task droppable cap,
128-task total cap, explicit closure at the 512 KiB outstanding-byte cap,
processed-byte accounting, and immediate rejection after close.

`SKYWAVE_REMOTE_CONNECTION_SOURCE` can select a prior transport source for a
regression comparison; the default always compiles the workspace production file.
This source is shared by macOS and iOS. SDK builds and device behavior remain
separate validation, including real slow-link audio and phone background use.
