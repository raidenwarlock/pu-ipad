import Foundation
import UserNotifications

/// Android's "charge limit alert": a notification at 95% on the charger. iPadOS can't stop charging and apps only run
/// while open or playing audio, so the alert fires while the app is alive.
final class BatteryGuard: NSObject, UNUserNotificationCenterDelegate {
    static let shared = BatteryGuard()
    static let limit = 95
    private let key = "guard_on"
    private var alerted = false

    var isOn: Bool { UserDefaults.standard.bool(forKey: key) }

    override init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    /// Returns through `done` whether the alert ended up on (it needs notification permission).
    func setOn(_ on: Bool, done: @escaping (Bool) -> Void) {
        if !on {
            UserDefaults.standard.set(false, forKey: key)
            done(false)
            return
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            DispatchQueue.main.async {
                UserDefaults.standard.set(granted, forKey: self.key)
                self.alerted = false
                done(granted)
            }
        }
    }

    func check(level: Int, charging: Bool) {
        guard isOn else { return }
        if !charging || level < BatteryGuard.limit - 5 { alerted = false; return }
        if level >= BatteryGuard.limit && !alerted {
            alerted = true
            let c = UNMutableNotificationContent()
            c.title = "Battery at \(level)%"
            c.body = "Unplug the charger to keep the battery healthy."
            c.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "pu.guard", content: c, trigger: nil))
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}
