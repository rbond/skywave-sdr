import ActivityKit
import Foundation

struct SkywaveRadioActivity: ActivityAttributes {
    typealias ContentState = RadioActivityState
    let sessionID: UUID
}
