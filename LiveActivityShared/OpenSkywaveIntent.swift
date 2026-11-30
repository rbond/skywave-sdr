import AppIntents

/// This file belongs to both the app and its widget extension. OpenIntent
/// brings the app forward without URL handling or starting a radio session.
@available(iOS 18.0, *)
struct OpenSkywaveIntent: OpenIntent {
    static var title: LocalizedStringResource = "Open Skywave"
    static var description = IntentDescription("Open Skywave Remote.")
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "App")
    var target: SkywaveLaunchDestination

    init() { target = .skywave }
}

@available(iOS 18.0, *)
enum SkywaveLaunchDestination: String, AppEnum {
    case skywave

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "App")
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .skywave: DisplayRepresentation(title: "Skywave Remote")
    ]
}
