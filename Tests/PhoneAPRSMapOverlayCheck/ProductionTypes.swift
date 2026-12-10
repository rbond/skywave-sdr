@testable import SkywaveSDR

// Resolve the unchanged phone Foundation/Combine sources against the actual
// shared types in the native Mac build. These are aliases, not alternate models
// or UIKit stubs; the phone service/coordinator are compiled from their own files.
typealias APRSISSession = SkywaveSDR.APRSISSession
typealias APRSISSettings = SkywaveSDR.APRSISSettings
typealias APRSISFeedPresetStore = SkywaveSDR.APRSISFeedPresetStore
typealias APRSISConfiguration = SkywaveSDR.APRSISConfiguration
typealias APRSISSubscription = SkywaveSDR.APRSISSubscription
typealias APRSISConfigurationError = SkywaveSDR.APRSISConfigurationError
typealias APRSISCallsign = SkywaveSDR.APRSISCallsign
typealias APRSISAccessMode = SkywaveSDR.APRSISAccessMode
typealias APRSISPasscode = SkywaveSDR.APRSISPasscode
typealias APRSISCredentialStore = SkywaveSDR.APRSISCredentialStore
typealias APRSOperationError = SkywaveSDR.APRSOperationError
typealias APRSWatchlist = SkywaveSDR.APRSWatchlist
typealias APRSISWatchlist = SkywaveSDR.APRSISWatchlist
typealias APRSMessageInbox = SkywaveSDR.APRSMessageInbox
typealias APRSLocalToolsStore = SkywaveSDR.APRSLocalToolsStore
typealias APRSPacket = SkywaveSDR.APRSPacket
typealias APRSStationHistory = SkywaveSDR.APRSStationHistory
typealias APRSMapFilter = SkywaveSDR.APRSMapFilter
typealias APRSMapOverlay = SkywaveSDR.APRSMapOverlay
typealias APRSISTransmitController = SkywaveSDR.APRSISTransmitController
typealias APRSSubmittedBeacon = SkywaveSDR.APRSSubmittedBeacon

typealias APRSDevicePosition = SkywaveSDR.APRSDevicePosition
