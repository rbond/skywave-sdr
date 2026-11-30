import ActivityKit
import Foundation

struct SkywaveAPRSActivity: ActivityAttributes {
    typealias ContentState = APRSActivityState
    let sessionID: UUID
}
