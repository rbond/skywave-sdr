# Phone Digital content layout check

After a Debug Mac build into `.build/Xcode`, run `zsh Tests/RemoteDigitalLayoutCheck/run.sh` from the project root. The check extracts the production cross-platform SwiftUI Digital content, signal model and spectrum plot into ignored build files, then links them against the Mac module for an offscreen rendering. It does not open a visible preview app or use physical receivers.

The sample contains three decoded grid locations and signal history. The check renders controls, signal displays, heard rows and MapKit content, and verifies frame ordering and clearing. The image is `.build/digital-phone-layout/digital.png`.

This validates production view structure and model behavior with the macOS SwiftUI renderer. Native iPhone navigation, touch behavior and rendering still require an iOS simulator or physical iPhone; internal TestFlight supplies physical-device validation when no simulator runtime is installed. An unsigned iOS build and signed Release archive validate the complete phone target separately.
