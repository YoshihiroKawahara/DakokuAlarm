import Foundation

/// UserDefaults に置く設定。キーは SwiftUI 側の @AppStorage と共有する。
enum Settings {
    static let punchURL = URL(string: "https://ut-ppsweb.adm.u-tokyo.ac.jp/cws/srwtimerec?RelayStateRedirect=true")!
    /// このどれかを含むボタンが押されたら「打刻した」とみなす。実際の画面に合わせて調整する。
    static let punchKeywords = ["出勤", "退勤", "出社", "退社"]
    /// 選べるアラーム音。file は Sources/Sounds の wav 名、空は iPhone の標準音。
    static let sounds: [(file: String, label: String)] = [
        ("", "標準"), ("chime", "チャイム"), ("beep", "ビープ"), ("bell", "ベル"), ("soft", "やさしい"),
    ]

    private static var d: UserDefaults { .standard }

    static func registerDefaults() {
        d.register(defaults: [
            "vpnName": "",
            "leadMinutes": 10,
            "trailMinutes": 30,
            "skipWeekends": true,
            "useFallback": false,
            "fallbackStart": 8 * 60 + 50,
            "fallbackEnd": 18 * 60,
            "skipKeywords": "出張",
            "alarmSound": "",
        ])
    }

    static var alarmSound: String { d.string(forKey: "alarmSound") ?? "" }
    static var lastRefreshed: Date? {
        get { d.object(forKey: "lastRefreshed") as? Date }
        set { d.set(newValue, forKey: "lastRefreshed") }
    }
    static var vpnName: String { d.string(forKey: "vpnName") ?? "" }
    static var leadMinutes: Int { d.integer(forKey: "leadMinutes") }
    static var trailMinutes: Int { d.integer(forKey: "trailMinutes") }
    static var skipWeekends: Bool { d.bool(forKey: "skipWeekends") }
    static var useFallback: Bool { d.bool(forKey: "useFallback") }
    static var fallbackStart: Int { d.integer(forKey: "fallbackStart") }
    static var fallbackEnd: Int { d.integer(forKey: "fallbackEnd") }

    /// 終日または長時間の予定の題名にこの語があれば、その日は鳴らさない（カンマ区切り）。
    static var skipKeywords: [String] {
        (d.string(forKey: "skipKeywords") ?? "")
            .components(separatedBy: CharacterSet(charactersIn: ",、 "))
            .filter { !$0.isEmpty }
    }
    /// カレンダー名にこの語があれば祝日カレンダーとみなす。
    static let holidayCalendarWords = ["祝日", "holiday"]

    static var excludedCalendarIDs: Set<String> {
        get { Set(d.stringArray(forKey: "excludedCalendars") ?? []) }
        set { d.set(Array(newValue), forKey: "excludedCalendars") }
    }
    static var pendingPunch: Bool {
        get { d.bool(forKey: "pendingPunch") }
        set { d.set(newValue, forKey: "pendingPunch") }
    }
}

extension Notification.Name {
    static let punchRequested = Notification.Name("dakoku.punchRequested")
}
