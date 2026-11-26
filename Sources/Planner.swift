import EventKit

struct PunchTime: Identifiable {
    enum Kind { case start, end }
    let date: Date
    let kind: Kind
    var id: Date { date }
    var label: String { kind == .start ? "出勤" : "退勤" }
}

/// カレンダーから「始業10分前」「終業30分後」を求める。
enum Planner {
    static let store = EKEventStore()

    static var hasAccess: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    static func requestAccess() async -> Bool {
        if hasAccess { return true }
        return (try? await store.requestFullAccessToEvents()) ?? false
    }

    static func plan(days: Int = 7, now: Date = Date()) -> [PunchTime] {
        let cal = Calendar.current
        let excluded = Settings.excludedCalendarIDs
        var out: [PunchTime] = []

        for offset in 0..<days {
            guard let dayStart = cal.date(byAdding: .day, value: offset, to: cal.startOfDay(for: now)),
                  let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart) else { continue }
            if Settings.skipWeekends && cal.isDateInWeekend(dayStart) { continue }

            let predicate = store.predicateForEvents(withStart: dayStart, end: dayEnd, calendars: nil)
            let all = store.events(matching: predicate)
            if all.contains(where: { isHoliday($0) || isTrip($0) }) { continue }
            let events = all.filter { e in
                guard !e.isAllDay, e.status != .canceled,
                      !excluded.contains(e.calendar.calendarIdentifier),
                      e.startDate >= dayStart,                                  // 前日から続く予定は除く
                      e.endDate.timeIntervalSince(e.startDate) < 12 * 3600     // 出張など長い予定は除く
                else { return false }
                let me = e.attendees?.first { $0.isCurrentUser }
                return me?.participantStatus != .declined
            }

            var start: Date?
            var end: Date?
            if let first = events.map({ $0.startDate as Date }).min(),
               let last = events.map({ $0.endDate as Date }).max() {
                start = first.addingTimeInterval(-Double(Settings.leadMinutes) * 60)
                end = last.addingTimeInterval(Double(Settings.trailMinutes) * 60)
            } else if Settings.useFallback {
                start = dayStart.addingTimeInterval(Double(Settings.fallbackStart) * 60)
                end = dayStart.addingTimeInterval(Double(Settings.fallbackEnd) * 60)
            }
            if let start, start > now { out.append(PunchTime(date: start, kind: .start)) }
            if let end, end > now { out.append(PunchTime(date: end, kind: .end)) }
        }
        return out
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
