import AppIntents
import SwiftUI
import WidgetKit

/// A launcher for the Lock Screen's bottom controls and Control Center.
/// iOS supplies the press-and-hold gesture and authentication flow.
@available(iOS 18.0, *)
struct OpenSkywaveControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.skywave.sdr.remote.open") {
            ControlWidgetButton(action: OpenSkywaveIntent()) {
                // The custom catalog symbol compiled and rendered on a Mac,
                // but appeared blank in the iPhone's control gallery and control.
                // A system symbol avoids that custom-asset rendering path.
                Label("Skywave", systemImage: "antenna.radiowaves.left.and.right")
                    .symbolRenderingMode(.monochrome)
            }
        }
        .displayName("Open Skywave")
        .description("Open Skywave Remote from the Lock Screen or Control Center.")
    }
}
