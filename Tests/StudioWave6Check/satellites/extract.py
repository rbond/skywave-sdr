"""Select the iPhone satellite layouts for the hidden Mac SwiftUI test host."""

from pathlib import Path
import sys


out = Path(sys.argv[1])
out.mkdir(parents=True, exist_ok=True)


def replace_block(source, start, end, replacement):
    left = source.index(start)
    right = source.index(end, left)
    return source[:left] + replacement + source[right:]


for name in ("SatellitePlannerView", "SatelliteRecommendationsView", "SatellitePassView",
             "SatelliteVisibilityView", "SatelliteOperatingView", "SatellitePassAlertSettings",
             "PlanningWeatherView"):
    source = (Path("Shared") / (name + ".swift")).read_text()
    # Keep Swift's own conditional compilation, including nested phone branches.
    source = source.replace("os(macOS)", "false").replace("os(iOS)", "true")
    source = source.replace("SatellitePassAlerts.shared", "PhoneSatelliteFixtures.alerts")
    source = source.replace("import UIKit\n", "")
    if name == "SatellitePlannerView":
        # The draft uses a saved site and explicit time zone. No CLLocationManager
        # is created, even when SwiftUI initializes the editor's StateObject.
        source = replace_block(source, "@MainActor private final class SatelliteLocationProvider",
                               "struct SatelliteLocationDraft", """
@MainActor private final class SatelliteLocationProvider: ObservableObject {
    @Published var fix: CLLocation?
    let message = ""
    func request() { preconditionFailure("Unexpected location request") }
    func cancel() {}
}

""")
        source = source.replace("SatelliteTimeZone.resolve(", "PhoneSatelliteFixtures.resolve(")
    elif name == "SatellitePassView":
        source = source.replace(".fullScreenCover(", ".sheet(")
    elif name == "SatelliteVisibilityView":
        # The cross-platform illumination properties are already in SkywaveSDR.
        source = replace_block(source, "extension SatelliteIllumination", "struct SatelliteVisibilityIndicator", "")
    elif name == "SatelliteOperatingView":
        source = replace_block(source, "import AVFoundation", "#endif", """
@MainActor private final class SatelliteFieldFeedback: ObservableObject {
    func cue(_ text: String, spoken: Bool, haptics: Bool) {}
    func stop() {}
}
""")
        source = source.replace("UIApplication.shared.isIdleTimerDisabled", "PhoneSatelliteFixtures.idleTimerDisabled")
        source = source.replace(".navigationBarTitleDisplayMode(.inline)", "").replace(".keyboardType(.decimalPad)", "")
    elif name == "SatellitePassAlertSettings":
        source = source.replace("if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }",
                                'preconditionFailure("Unexpected notification settings request")')
    elif name == "PlanningWeatherView":
        source = "import SwiftUI\n" + source[source.index("struct SatellitePassWeatherView:"):]
        source = source.replace("weather ?? .shared", "weather ?? PhoneSatelliteFixtures.weather")
        name = "SatellitePassWeatherView"

    for forbidden in ("UIApplication", "CLLocationManager(", "SatellitePassAlerts.shared", "weather ?? .shared"):
        if forbidden in source:
            raise ValueError(f"{name}: fixture requires isolation of {forbidden}")
    (out / (name + ".swift")).write_text("@testable import SkywaveSDR\n" + source)
