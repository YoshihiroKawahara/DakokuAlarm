import Foundation

/// UserDefaults に置く設定。キーは SwiftUI 側の @AppStorage と共有する。
enum Settings {
    static let punchURL = URL(string: "https://ut-ppsweb.adm.u-tokyo.ac.jp/cws/srwtimerec")!

    // 就労管理システムの各ページ。打刻ページ以外は @SID=null の直リンクで、開けるかは実機で未確認。
    // 開けない場合は「就労メインページ」からたどる。
    private static let cws = "https://ut-ppsweb.adm.u-tokyo.ac.jp/cws/cws?"
    private static func page(_ sub: String, _ form: String) -> URL {
        URL(string: "\(cws)@SID=null&@SUB=\(sub)&@SN=\(sub)&@FN=\(form)")!
    }
    static let selfReportStart = page("root.cws.shuro.application.srw_app_gi02", "form_srw_app")
    static let selfReportEnd = page("root.cws.shuro.application.srw_app_gi03", "form_srw_app")
    static let nonWorkHours = page("root.cws.shuro.application.srw_app_gi07", "form_srw_app")
    static let timesheet = page("root.cws.shuro.personal.term_kinmu_input", "form_shuro")
    static let requests = page("root.cws.shuro.personal.srw_app", "form_shuro")
    static let mainPage = URL(string: "\(cws)%40SC=sr")!

    struct Page: Identifiable {
        let title: String
        let detail: String
        let icon: String
        let url: URL
        var id: URL { url }
    }
    static let punchPage = Page(title: String(localized: "打刻"), detail: String(localized: "出勤・退勤を記録する"), icon: "clock.badge.checkmark", url: punchURL)
    /// 打刻できなかったときと、確認に使うページ。
    static let otherPages = [
        Page(title: String(localized: "自己申告記録（出勤）"), detail: String(localized: "打刻できなかった日の出勤時刻を登録"), icon: "sunrise", url: selfReportStart),
        Page(title: String(localized: "自己申告記録（退勤）"), detail: String(localized: "打刻できなかった日の退勤時刻を登録"), icon: "sunset", url: selfReportEnd),
        Page(title: String(localized: "勤務外時間数"), detail: String(localized: "休憩・中抜け・兼業の合計時間を登録"), icon: "cup.and.saucer", url: nonWorkHours),
        Page(title: String(localized: "勤務表"), detail: String(localized: "記録を確認。打刻の反映は約10分後"), icon: "tablecells", url: timesheet),
        Page(title: String(localized: "就労申請"), detail: String(localized: "休暇、在宅勤務、取消など"), icon: "doc.text", url: requests),
        Page(title: String(localized: "就労メインページ"), detail: String(localized: "上のページが開けないときの入口"), icon: "house", url: mainPage),
    ]
    /// アラームの再通知までの分数
    static let retryMinutes = 15
    /// 選べるアラーム音。file は Sources/Sounds の wav 名、空は iPhone の標準音。
    static let sounds: [(file: String, label: String)] = [
        ("", String(localized: "標準")), ("school", String(localized: "学校のチャイム")), ("chime", String(localized: "チャイム")), ("beep", String(localized: "ビープ")), ("bell", String(localized: "ベル")), ("soft", String(localized: "やさしい")),
    ]

    private static var d: UserDefaults { .standard }

    static func registerDefaults() {
        d.register(defaults: [
            "vpnName": "",
            "leadMinutes": 10,
            "trailMinutes": 30,
            "skipWeekends": true,
            "skipHolidays": true,
            "geoEnabled": false,
            "geoExitAfter": 16 * 60,
            "geoEnterDelay": 0,
            "geoExitDelay": 15,
            "followSilent": false,
            "useFallback": false,
            "fallbackStart": 8 * 60 + 50,
            "fallbackEnd": 18 * 60,
            "skipKeywords": "",
            "alarmSound": "",
            "repeatAlarm": true,
            "webZoomed": true,
            "excludeKeywords": String(localized: "兼業"),
        ])
    }

    static var repeatAlarm: Bool { d.bool(forKey: "repeatAlarm") }
    /// マナーモードや集中モードに従うか。AlarmKit のアラームは消音中でも必ず鳴るので、
    /// 従う場合は全画面のアラームをやめて、ふつうの通知で知らせる。
    static var followSilent: Bool { d.bool(forKey: "followSilent") }
    /// アラームで「打刻する」を選んだ日は、その種類の再通知（スヌーズ）を鳴らさない。
    static func retrySuppressed(_ kind: PunchTime.Kind) -> Bool {
        d.string(forKey: "retryOff.\(kind.rawValue)") == Overrides.key(Date())
    }
    static func suppressRetry(_ kind: PunchTime.Kind) {
        d.set(Overrides.key(Date()), forKey: "retryOff.\(kind.rawValue)")
    }
    /// パソコン用のページを、画面幅に縮めずに等倍で見せるか。
    static var webZoomed: Bool {
        get { d.bool(forKey: "webZoomed") }
        set { d.set(newValue, forKey: "webZoomed") }
    }
    static var alarmSound: String { d.string(forKey: "alarmSound") ?? "" }
    /// 出勤・退勤・再通知で別の wav を持つ音。ファイル名は「school_start」「school_end_retry」の形。
    static let soundsByKind: Set<String> = ["school"]
    /// そのアラームで鳴らす wav 名。nil は iPhone の標準音。
    static func soundFile(_ name: String, kind: PunchTime.Kind, retry: Bool) -> String? {
        if name.isEmpty { return nil }
        return soundsByKind.contains(name) ? "\(name)_\(kind.rawValue)\(retry ? "_retry" : "")" : name
    }
    static var lastRefreshed: Date? {
        get { d.object(forKey: "lastRefreshed") as? Date }
        set { d.set(newValue, forKey: "lastRefreshed") }
    }
    static var vpnName: String { d.string(forKey: "vpnName") ?? "" }
    static var leadMinutes: Int { d.integer(forKey: "leadMinutes") }
    static var trailMinutes: Int { d.integer(forKey: "trailMinutes") }
    static var skipWeekends: Bool { d.bool(forKey: "skipWeekends") }
    static var skipHolidays: Bool { d.bool(forKey: "skipHolidays") }
    static var useFallback: Bool { d.bool(forKey: "useFallback") }
    static var fallbackStart: Int { d.integer(forKey: "fallbackStart") }
    static var fallbackEnd: Int { d.integer(forKey: "fallbackEnd") }

    private static func words(_ key: String) -> [String] {
        (d.string(forKey: key) ?? "")
            .components(separatedBy: CharacterSet(charactersIn: ",、 "))
            .filter { !$0.isEmpty }
    }
    /// 終日または長時間の予定の題名にこの語があれば、その日は鳴らさない。
    /// 予定の題名は画面の言語と関係なく書かれるので、対応する言語の語をすべて見る。
    static let tripWords = ["出張", "business trip", "出差", "출장"]
    static var skipKeywords: [String] { tripWords + words("skipKeywords") }
    /// 題名にこの語がある予定は、始業・終業の計算に数えない（兼業など）。
    static var excludeKeywords: [String] { words("excludeKeywords") }
    // MARK: 職場への出入り（Geofence）

    static var geoEnabled: Bool { d.bool(forKey: "geoEnabled") }
    /// この時刻（0時からの分）より前に職場を出ても、退勤は促さない。
    static var geoExitAfter: Int { d.integer(forKey: "geoExitAfter") }
    /// 職場に入ってから促すまでの分数。その間に出れば促さない。
    static var geoEnterDelay: Int { d.integer(forKey: "geoEnterDelay") }
    /// 職場を出てから促すまでの分数。その間に戻れば促さない。
    static var geoExitDelay: Int { d.integer(forKey: "geoExitDelay") }
    static var workplaces: [Workplace] {
        get { d.data(forKey: "workplaces").flatMap { try? JSONDecoder().decode([Workplace].self, from: $0) } ?? [] }
        set { d.set(try? JSONEncoder().encode(newValue), forKey: "workplaces") }
    }
    /// いま中にいる職場の id。
    static var geoInside: [String] {
        get { d.stringArray(forKey: "geoInside") ?? [] }
        set { d.set(newValue, forKey: "geoInside") }
    }
    /// 職場に着いたときのアラームを鳴らす時刻。
    static var geoPrompt: Date? {
        get { d.object(forKey: "geoPrompt") as? Date }
        set { d.set(newValue, forKey: "geoPrompt") }
    }
    /// 着いたときのアラームを最後に出した日（1日1回にするため）。
    static var geoPromptedDay: String? {
        get { d.string(forKey: "geoPromptedDay") }
        set { d.set(newValue, forKey: "geoPromptedDay") }
    }

    /// カレンダー名にこの語があれば祝日カレンダーとみなす。
    static let holidayCalendarWords = ["祝日", "holiday", "节假日", "假日", "공휴일", "휴일"]

    static var excludedCalendarIDs: Set<String> {
        get { Set(d.stringArray(forKey: "excludedCalendars") ?? []) }
        set { d.set(Array(newValue), forKey: "excludedCalendars") }
    }
    /// アラームのボタンから渡される「出勤 / 退勤」。アプリが前面に来たら打刻画面を開く合図。
    static var pendingPunch: String? {
        get { d.string(forKey: "pendingPunchKind") }
        set { d.set(newValue, forKey: "pendingPunchKind") }
    }
}

extension Notification.Name {
    static let punchRequested = Notification.Name("dakoku.punchRequested")
}
