import SwiftUI

/// A local Mac preference. A layout change must never select a receiver or change its settings.
enum ReceiverDeskLayout: String, CaseIterable {
    static let preferenceKey = "ReceiverDeskLayout"
    case classic, studio

    var title: String {
        switch self {
        case .classic: "Classic"
        case .studio: "Studio"
        }
    }
}

/// The View menu and Settings observe the same preference as the open desk.
struct ReceiverDeskLayoutPicker: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic

    var body: some View {
        Picker("Receiver Layout", selection: $layout) {
            ForEach(ReceiverDeskLayout.allCases, id: \.self) { choice in
                Text(choice.title).tag(choice)
            }
        }
    }
}

// Scoped to the dark Receiver Desk during the first Studio milestone.
enum StudioDeskColors {
    static let rail = Color(.sRGB, red: 32 / 255, green: 42 / 255, blue: 56 / 255)
    static let workArea = Color(.sRGB, red: 24 / 255, green: 28 / 255, blue: 34 / 255)
    static let surface = Color(.sRGB, red: 36 / 255, green: 40 / 255, blue: 46 / 255)
    static let highlight = Color(.sRGB, red: 131 / 255, green: 205 / 255, blue: 1)
}
