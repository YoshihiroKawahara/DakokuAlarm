import ActivityKit
import AlarmKit
import AppIntents
import BackgroundTasks
import SwiftUI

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
        Settings.pendingPunch = kind
        await MainActor.run { NotificationCenter.default.post(name: .punchRequested, object: nil) }
        return .result()
    }
}

enum AlarmScheduler {
    static func authorize() async -> Bool {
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

        for time in times {
            let sound: AlertConfiguration.AlertSound =
                Settings.soundFile(Settings.alarmSound, kind: time.kind, retry: time.isRetry)
                    .map { .named("\($0).wav") } ?? .default
            let alert = AlarmPresentation.Alert(
                title: time.isArrival ? "職場に到着・\(time.label)の打刻"
                    : time.isRetry ? "\(time.label)の打刻がまだです" : "\(time.label)の打刻",
                stopButton: AlarmButton(text: "あとで", textColor: .white, systemImageName: "xmark"),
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
