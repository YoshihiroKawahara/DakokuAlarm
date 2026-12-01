import EventKit

struct PunchTime: Identifiable {
    enum Kind: String {
        case start, end
        var label: String { self == .start ? String(localized: "出勤") : String(localized: "退勤") }
        /// 打刻ページのボタンの表記。ページは日本語なので、画面の言語が何でも訳さない。
        var siteLabel: String { self == .start ? "出勤" : "退勤" }
    }
    let date: Date
    let kind: Kind
    /// 打刻しないまま過ぎたときの再通知
    var isRetry = false
    /// 職場に着いたことによるアラーム
    var isArrival = false
    var id: String { "\(kind.rawValue)-\(date.timeIntervalSince1970)" }
    var label: String { kind.label }
}

/// このアプリで打刻した時刻の控え（今日の分だけ有効）。正式な記録は勤務表にある。
enum PunchLog {
    private static func key(_ kind: PunchTime.Kind) -> String { "punch.\(kind.rawValue)" }

    static func time(_ kind: PunchTime.Kind) -> Date? {
        guard let date = UserDefaults.standard.object(forKey: key(kind)) as? Date,
              Calendar.current.isDateInToday(date) else { return nil }
        return date
    }

    static func set(_ kind: PunchTime.Kind, _ date: Date?) {
        UserDefaults.standard.set(date, forKey: key(kind))
    }

    /// いま打刻するならどちらか。出勤済みなら退勤、未出勤なら午後1時を境に決める。
    static var suggested: PunchTime.Kind {
        if time(.start) != nil { return .end }
        return Calendar.current.component(.hour, from: Date()) < 13 ? .start : .end
    }
}

/// 手で決めた、その日の扱い。work が false なら休み。start / end は0時からの分。
struct DayOverride: Codable {
    var work: Bool
    var start: Int?
    var end: Int?
}

/// 利用者が手で変えた内容の保存先。日ごとの扱いと、予定ごとの「数える / 数えない」。
enum Overrides {
    private static var d: UserDefaults { .standard }

    static func key(_ day: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static var days: [String: DayOverride] {
        get { (d.data(forKey: "dayOverrides")).flatMap { try? JSONDecoder().decode([String: DayOverride].self, from: $0) } ?? [:] }
        set { d.set(try? JSONEncoder().encode(newValue), forKey: "dayOverrides") }
    }

    static func day(_ day: Date) -> DayOverride? { days[key(day)] }

    static func setDay(_ day: Date, _ value: DayOverride?) {
        let today = key(Date())
        var all = days.filter { $0.key >= today }      // 過ぎた日の分は捨てる
        all[key(day)] = value
        days = all
    }

    /// from から to までの毎日を、まとめて同じ扱いにする（出張など）。nil で自動に戻す。
    static func setDays(from: Date, to: Date, _ value: DayOverride?) {
        let cal = Calendar.current
        let today = key(Date())
        var all = days.filter { $0.key >= today }
        var day = cal.startOfDay(for: from)
        let last = cal.startOfDay(for: to)
        while day <= last {
            all[key(day)] = value
            guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        days = all
    }

    /// 手動で休みにしている、今日以降の日（古い順）。
    static var offDays: [Date] {
        let today = key(Date())
        return days.filter { $0.key >= today && !$0.value.work }.keys.sorted().compactMap { key in
            let parts = key.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3 else { return nil }
            return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
        }
    }

    /// 予定ごとの手動指定。true = 数える、false = 数えない。
    static var events: [String: Bool] {
        get { (d.dictionary(forKey: "eventOverrides") as? [String: Bool]) ?? [:] }
        set { d.set(newValue, forKey: "eventOverrides") }
    }

    static func eventKey(_ e: EKEvent) -> String {
        "\(e.eventIdentifier ?? e.title ?? "")|\(Int(e.startDate.timeIntervalSince1970))"
    }
}

/// 画面に出す、その日の予定1件。
struct DayEvent: Identifiable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let color: CGColor
    /// 始業・終業の計算に数えるか
    let counted: Bool
}

/// その日のアラームと、そうなった理由。
struct DayInfo: Identifiable {
    let day: Date
    /// 実際に使う時刻（手動の指定を反映したもの）。nil は鳴らさない。
    var start: Date?
    var end: Date?
    var reason: String
    /// nil = 自動、true = 手動で勤務、false = 手動で休み
    var manual: Bool?
    /// カレンダーから自動で決めた場合の時刻と理由
    var autoStart: Date?
    var autoEnd: Date?
    var autoReason: String
    var events: [DayEvent]
    /// 土日・祝日・出張・手動の休みなど、打刻しない日か。予定がないだけの日は含めない。
    var dayOff = false
    var id: Date { day }
    var rings: Bool { start != nil || end != nil }
}

/// カレンダーと手動の指定から、日ごとのアラーム時刻を決める。
enum Planner {
    static let store = EKEventStore()

    static var hasAccess: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    static func requestAccess() async -> Bool {
        if hasAccess { return true }
        return (try? await store.requestFullAccessToEvents()) ?? false
    }

    /// 今日から days 日分。
    static func week(days: Int = 7) -> [DayInfo] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        return (0..<days).compactMap { cal.date(byAdding: .day, value: $0, to: today) }.map(dayInfo)
    }

    /// これから鳴らすアラーム。今日すでに打刻した種類は入れない。
    static func plan(now: Date = Date()) -> [PunchTime] {
        var out: [PunchTime] = []
        // 職場に着いたときのアラーム（Geofence が時刻を入れる）。
        if let at = Settings.geoPrompt, at > now, PunchLog.time(.start) == nil {
            out.append(PunchTime(date: at, kind: .start, isArrival: true))
        }
        for (offset, day) in week().enumerated() {
            for (kind, date) in [(PunchTime.Kind.start, day.start), (.end, day.end)] {
                guard let date else { continue }
                if offset == 0 && PunchLog.time(kind) != nil { continue }
                if date > now { out.append(PunchTime(date: date, kind: kind)) }
                // 再通知は直近2日分だけ予約する（打刻すれば消える）。
                let retry = date.addingTimeInterval(Double(Settings.retryMinutes) * 60)
                if Settings.repeatAlarm && offset < 2 && retry > now
                    && !(offset == 0 && Settings.retrySuppressed(kind)) {
                    out.append(PunchTime(date: retry, kind: kind, isRetry: true))
                }
            }
        }
        return out.sorted { $0.date < $1.date }
    }

    static func dayInfo(_ dayStart: Date) -> DayInfo {
        let cal = Calendar.current
        let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86400)
        let all = hasAccess
            ? store.events(matching: store.predicateForEvents(withStart: dayStart, end: dayEnd, calendars: nil))
            : []

        // 時間の決まった、その日に始まる予定だけを候補にする。
        let manualEvents = Overrides.events
        let events: [DayEvent] = all
            .filter { e in
                !e.isAllDay && e.status != .canceled
                    && e.startDate >= dayStart
                    && e.endDate.timeIntervalSince(e.startDate) < 12 * 3600
            }
            .map { e in
                let key = Overrides.eventKey(e)
                return DayEvent(id: key, title: e.title ?? String(localized: "（無題）"), start: e.startDate, end: e.endDate,
                                color: e.calendar.cgColor, counted: manualEvents[key] ?? countsByDefault(e))
            }
            .sorted { $0.start < $1.start }
        let counted = events.filter(\.counted)

        // カレンダーから自動で決める。
        var autoStart: Date?
        var autoEnd: Date?
        var dayOff = false
        let autoReason: String
        if Settings.skipWeekends && cal.isDateInWeekend(dayStart) {
            autoReason = String(localized: "土日")
            dayOff = true
        } else if Settings.skipHolidays, let holiday = all.first(where: isHoliday) {
            autoReason = String(localized: "祝日（\(holiday.title ?? "")）")
            dayOff = true
        } else if let trip = all.first(where: isTrip) {
            autoReason = trip.title ?? String(localized: "出張")
            dayOff = true
        } else if let first = counted.map(\.start).min(), let last = counted.map(\.end).max() {
            autoStart = first.addingTimeInterval(-Double(Settings.leadMinutes) * 60)
            autoEnd = last.addingTimeInterval(Double(Settings.trailMinutes) * 60)
            autoReason = String(localized: "予定から自動")
        } else if Settings.useFallback {
            autoStart = dayStart.addingTimeInterval(Double(Settings.fallbackStart) * 60)
            autoEnd = dayStart.addingTimeInterval(Double(Settings.fallbackEnd) * 60)
            autoReason = String(localized: "予定なし・いつもの時刻")
        } else {
            autoReason = String(localized: "予定なし")
        }

        var info = DayInfo(day: dayStart, start: autoStart, end: autoEnd, reason: autoReason, manual: nil,
                           autoStart: autoStart, autoEnd: autoEnd, autoReason: autoReason, events: events,
                           dayOff: dayOff)

        // 手動の指定があれば、それを優先する。
        if let manual = Overrides.day(dayStart) {
            info.manual = manual.work
            info.dayOff = !manual.work
            if manual.work {
                info.start = manual.start.map { dayStart.addingTimeInterval(Double($0) * 60) }
                info.end = manual.end.map { dayStart.addingTimeInterval(Double($0) * 60) }
                info.reason = String(localized: "手動で勤務")
            } else {
                info.start = nil
                info.end = nil
                info.reason = String(localized: "手動で休み")
            }
        }
        return info
    }

    /// 手動の指定がないときに、その予定を勤務の予定として数えるか。
    private static func countsByDefault(_ e: EKEvent) -> Bool {
        if Settings.excludedCalendarIDs.contains(e.calendar.calendarIdentifier) { return false }
        if e.attendees?.first(where: { $0.isCurrentUser })?.participantStatus == .declined { return false }
        let title = e.title ?? ""
        return !Settings.excludeKeywords.contains { title.localizedCaseInsensitiveContains($0) }
    }

    /// 祝日カレンダーの終日予定。
    private static func isHoliday(_ e: EKEvent) -> Bool {
        guard e.isAllDay else { return false }
        let name = e.calendar.title.lowercased()
        return Settings.holidayCalendarWords.contains { name.contains($0) }
    }

    /// 終日または8時間以上の予定で、題名に出張などの語を含むもの。
    private static func isTrip(_ e: EKEvent) -> Bool {
        guard e.status != .canceled,
              e.isAllDay || e.endDate.timeIntervalSince(e.startDate) >= 8 * 3600,
              let title = e.title else { return false }
        return Settings.skipKeywords.contains { title.localizedCaseInsensitiveContains($0) }
    }
}
