# APRS map camera checks

Run `zsh Tests/APRSMapCameraCheck/run.sh` on a Mac with Xcode. The 79 assertions compile the production map-camera and station-selection policy with Swift 6 and MapKit, without a map server, location request, radio or transmitter.

Coverage includes useful framing for one station; north/south and east/west bounds; shortest-arc framing across the date line and prime meridian; invalid and polar coordinates; independent radio/Internet map state; the 20-station tracked-list bound; fitting only filtered/rendered tracked positions; stopping when a followed position is hidden; and preventing an incoming report from re-arming following during a user pan.

Selection coverage checks first activation, repeated activation clearing focus, switching stations, separate SSIDs, packet rows sharing station focus, distinct submitted-marker IDs, independent map selections and preserved received history. It does not simulate native annotation taps; those require the shared button/offline MapKit interaction checks.

Mac location/zoom camera policy coverage checks preserving the viewed center and zoom, local context for an automatic viewport, invalid coordinates/spans/factors, date-line and polar centers, repeated zoom limits, extreme finite factors without overflow or underflow, and independent viewport values. Zoom never reverses direction, including at a full-world or subminimum native viewport. The button floor is 0.0005 degrees; a tighter valid native viewport remains unchanged on zoom-in and is preserved exactly on centering. Output latitude/longitude spans are bounded at 180/360 degrees. These pure helpers do not request location or alter following, feed settings, selection or any radio state.

The shared navigation controls are compiled in both app targets. Native rendering covers narrow layouts separately. This suite does not establish MapKit gesture scheduling on a physical iPhone, VoiceOver focus, Dynamic Type presentation or live reception behavior.
