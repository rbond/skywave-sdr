@testable import SkywaveSDR

// Resolve the unchanged phone Foundation/Combine sources against the actual
// shared types in the native Mac build. These are aliases, not alternate models
// or UIKit stubs; the phone service/coordinator are compiled from their own files.
typealias APRSISSession = SkywaveSDR.APRSISSession
typealias APRSISSettings = SkywaveSDR.APRSISSettings
typealias APRSISFeedPresetStore = SkywaveSDR.APRSISFeedPresetStore
typealias APRSISConfiguration = SkywaveSDR.APRSISConfiguration
typealias APRSISConfigurationError = SkywaveSDR.APRSISConfigurationError
typealias APRSISCallsign = SkywaveSDR.APRSISCallsign
typealias APRSOperationError = SkywaveSDR.APRSOperationError
typealias APRSWatchlist = SkywaveSDR.APRSWatchlist
typealias APRSISWatchlist = SkywaveSDR.APRSISWatchlist
typealias APRSMessageInbox = SkywaveSDR.APRSMessageInbox
typealias APRSLocalToolsStore = SkywaveSDR.APRSLocalToolsStore
typealias APRSPacket = SkywaveSDR.APRSPacket
typealias APRSStationHistory = SkywaveSDR.APRSStationHistory
typealias APRSMapFilter = SkywaveSDR.APRSMapFilter
typealias APRSMapOverlay = SkywaveSDR.APRSMapOverlay
