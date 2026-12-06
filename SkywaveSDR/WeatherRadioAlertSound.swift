import AppKit

enum WeatherRadioAlertSound {
    @MainActor
    static func play() {
        // Play separately from receiver audio so WX mute and volume do not silence alerts.
        guard let sound = NSSound(named: NSSound.Name("Glass")) else {
            NSSound.beep()
            return
        }
        sound.play()
    }
}
