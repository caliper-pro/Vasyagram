import Foundation

public enum SGExteraSettings {
    private static func flag(_ key: String) -> Bool { UserDefaults.standard.bool(forKey: "sg.extera." + key) }
    private static func set(_ value: Bool, _ key: String) {
        UserDefaults.standard.set(value, forKey: "sg.extera." + key)
        NotificationCenter.default.post(name: SGPrivacySettings.changed, object: nil)
    }
    public static var hideShareButton: Bool {
        get { flag("hideShareButton") }
        set { set(newValue, "hideShareButton") }
    }
    public static var hideEditedLabel: Bool {
        get { flag("hideEditedLabel") }
        set { set(newValue, "hideEditedLabel") }
    }
}
