# APRS map camera checks

Run `zsh Tests/APRSMapCameraCheck/run.sh` on a Mac with Xcode. The 33 assertions compile the production map-camera and station-selection policy with Swift 6 and MapKit, without a map server, location request, radio or transmitter.

Coverage includes useful framing for one station; north/south and east/west bounds; shortest-arc framing across the date line and prime meridian; invalid and polar coordinates; independent radio/Internet map state; the 20-station tracked-list bound; fitting only filtered/rendered tracked positions; stopping when a followed position is hidden; and preventing an incoming report from re-arming following during a user pan.

Selection coverage checks first activation, repeated activation clearing focus, switching stations, separate SSIDs, packet rows sharing station focus, distinct submitted-marker IDs, independent map selections and preserved received history. It does not simulate native annotation taps; those require the shared button/offline MapKit interaction checks.

The shared navigation controls are compiled in both app targets. Native rendering covers narrow layouts separately. This suite does not establish MapKit gesture scheduling on a physical iPhone, VoiceOver focus, Dynamic Type presentation or live reception behavior.
