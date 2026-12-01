import ActivityKit
import AlarmKit
import AppIntents
import BackgroundTasks
import SwiftUI
import UserNotifications

struct PunchMetadata: AlarmMetadata {}

/// 全画面アラームの「打刻する」ボタン。アプリを開いて打刻フローを始める。
struct OpenPunchIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "打刻する"
    static var openAppWhenRun = true

    /// "start"（出勤）か "end"（退勤）
    @Parameter(title: "種類") var kind: String

    init() { self.kind = PunchTime.Kind.start.rawValue }
    init(kind: PunchTime.Kind) { self.kind = kind.rawValue }

    func perform() async throws -> some IntentResult {
        await AlarmScheduler.punchChosen(PunchTime.Kind(rawValue: kind) ?? PunchLog.suggested)
        return .result()
    }
}

enum AlarmScheduler {
    /// マナーモードに従う設定のときに使う、通知の種類とボタン。
    static let noteCategory = "dakoku.alarm"
    static let notePrefix = "dakoku.alarm."
    static let punchAction = "punch"
    static let snoozeAction = "snooze"

    /// アラームや通知で「打刻する」が選ばれたとき。今日のその種類の再通知をやめて、打刻画面を開く。
    @MainActor
    static func punchChosen(_ kind: PunchTime.Kind) async {
        Settings.suppressRetry(kind)
        Settings.pendingPunch = kind.rawValue
        NotificationCenter.default.post(name: .punchRequested, object: nil)
        await Refresher.reschedule()
    }

    private static func title(_ time: PunchTime) -> String {
        time.isArrival ? String(localized: "職場に到着・\(time.label)の打刻")
            : time.isRetry ? String(localized: "\(time.label)の打刻がまだです") : String(localized: "\(time.label)の打刻")
    }

    static func authorize() async -> Bool {
        if Settings.followSilent {
            return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
        }
        let manager = AlarmManager.shared
        switch manager.authorizationState {
        case .authorized: return true
        case .notDetermined: return (try? await manager.requestAuthorization()) == .authorized
        default: return false
        }
    }

    /// 予約済みのアラームを全部消して入れ直す。
    static func replaceAll(with times: [PunchTime]) async {
        let manager = AlarmManager.shared
        for alarm in (try? manager.alarms) ?? [] { try? manager.cancel(id: alarm.id) }
        let center = UNUserNotificationCenter.current()
        let old = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(notePrefix) }
        center.removePendingNotificationRequests(withIdentifiers: old)

        if Settings.followSilent {
            for time in times {
                let content = UNMutableNotificationContent()
                content.title = title(time)
                content.body = String(localized: "長押しで「打刻する」か「スヌーズ」を選べます。")
                content.sound = Settings.soundFile(Settings.alarmSound, kind: time.kind, retry: time.isRetry)
                    .map { UNNotificationSound(named: UNNotificationSoundName("\($0).wav")) } ?? .default
                content.categoryIdentifier = noteCategory
                content.userInfo = ["kind": time.kind.rawValue]
                let trigger = UNTimeIntervalNotificationTrigger(
                    timeInterval: max(1, time.date.timeIntervalSinceNow), repeats: false)
                try? await center.add(
                    UNNotificationRequest(identifier: notePrefix + time.id, content: content, trigger: trigger))
            }
            return
        }

        for time in times {
            let sound: AlertConfiguration.AlertSound =
                Settings.soundFile(Settings.alarmSound, kind: time.kind, retry: time.isRetry)
                    .map { .named("\($0).wav") } ?? .default
            // 止めても、あとで再通知が鳴るアラームは「スヌーズ」と出す。「打刻する」を選ぶと再通知は鳴らない。
            let snoozes = Settings.repeatAlarm && !time.isRetry && !time.isArrival
            let alert = AlarmPresentation.Alert(
                title: LocalizedStringResource(stringLiteral: title(time)),
                stopButton: AlarmButton(text: snoozes ? "スヌーズ" : "あとで", textColor: .white,
                                        systemImageName: snoozes ? "zzz" : "xmark"),
                secondaryButton: AlarmButton(text: "打刻する", textColor: .white, systemImageName: "clock.badge.checkmark"),
                secondaryButtonBehavior: .custom)
            let attributes = AlarmAttributes<PunchMetadata>(
                presentation: AlarmPresentation(alert: alert, countdown: nil, paused: nil),
                metadata: PunchMetadata(),
                tintColor: .blue)
            let config: AlarmManager.AlarmConfiguration<PunchMetadata> = .alarm(
                schedule: .fixed(time.date),
                attributes: attributes,
                stopIntent: nil,
                secondaryIntent: OpenPunchIntent(kind: time.kind),
                sound: sound)
            _ = try? await manager.schedule(id: UUID(), configuration: config)
        }
    }
}

/// 予定を読み直してアラームを入れ直す。起動時、予定の変更時、バックグラウンド更新時に呼ぶ。
enum Refresher {
    static let taskID = "dakoku.refresh"

    @MainActor private static var current: Task<[PunchTime], Never>?

    /// 同時に走ると二重に予約されるので、前の実行が終わってから順に行う。
    @MainActor @discardableResult
    static func reschedule() async -> [PunchTime] {
        let previous = current
        let task = Task { @MainActor () -> [PunchTime] in
            _ = await previous?.value
            guard await Planner.requestAccess(), await AlarmScheduler.authorize() else { return [] }
            if PunchLog.time(.end) != nil { Geofence.shared.cancelExitPrompt() }
            let times = Planner.plan()
            await AlarmScheduler.replaceAll(with: times)
            Settings.lastRefreshed = Date()
            return times
        }
        current = task
        return await task.value
    }

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskID, using: nil) { task in
            submitNext()
            Task {
                await reschedule()
                task.setTaskCompleted(success: true)
            }
        }
    }

    static func submitNext() {
        let request = BGAppRefreshTaskRequest(identifier: taskID)
        request.earliestBeginDate = Date().addingTimeInterval(6 * 3600)
        try? BGTaskScheduler.shared.submit(request)
    }
}
