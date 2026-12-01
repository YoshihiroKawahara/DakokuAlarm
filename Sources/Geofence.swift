import CoreLocation
import SwiftUI
import UserNotifications

/// 登録した職場。中心と半径（m）で円を決める。
struct Workplace: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var latitude: Double
    var longitude: Double
    var radius: Double
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}

/// 職場への出入りで打刻を促す。
/// - 入ったとき: 出勤がまだなら、全画面のアラームを出す（1日1回まで）。
/// - 出たとき: 決めた時刻を過ぎていて退勤がまだなら、設定した分数（初期値15分）のあとに通知する。その間に戻れば取り消す。
/// 打刻したかどうかは、このアプリでの打刻と手動の印からしか分からない。分からないときは促す。
/// 位置は iOS の領域監視（円への出入りの通知）だけを使い、測位を続けることはしない。
@MainActor
final class Geofence: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    static let shared = Geofence()
    static let exitNoteID = "dakoku.geo.exit"
    static let exitCategory = "dakoku.geo.exit"
    static let punchAction = "punch"
    static let doneAction = "done"

    @Published var status: CLAuthorizationStatus = .notDetermined
    private let manager = CLLocationManager()

    override init() {
        super.init()
        manager.delegate = self
        status = manager.authorizationStatus
    }

    /// 通知のボタンを登録する。起動のたびに呼ぶ。
    static func registerNotificationActions() {
        let punch = UNNotificationAction(identifier: punchAction, title: String(localized: "打刻する"), options: [.foreground])
        let done = UNNotificationAction(identifier: doneAction, title: String(localized: "打刻済み"), options: [])
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: exitCategory, actions: [punch, done], intentIdentifiers: []),
            UNNotificationCategory(identifier: AlarmScheduler.noteCategory, actions: [
                UNNotificationAction(identifier: AlarmScheduler.punchAction, title: String(localized: "打刻する"), options: [.foreground]),
                UNNotificationAction(identifier: AlarmScheduler.snoozeAction, title: String(localized: "スヌーズ"), options: []),
            ], intentIdentifiers: []),
        ])
    }

    /// 通知と位置情報の許可を求める。位置は「使用中のみ」を得てから「常に」を求める。
    func requestAccess() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse: manager.requestAlwaysAuthorization()
        default: break
        }
    }

    /// 監視する円を、設定の内容に合わせる。起動時と設定の変更時に呼ぶ。
    func sync() {
        let wanted = Settings.geoEnabled ? Settings.workplaces : []
        let ids = Set(wanted.map(\.id.uuidString))
        for region in manager.monitoredRegions where !ids.contains(region.identifier) {
            manager.stopMonitoring(for: region)
        }
        for place in wanted {
            let region = CLCircularRegion(center: place.coordinate,
                                          radius: min(place.radius, manager.maximumRegionMonitoringDistance),
                                          identifier: place.id.uuidString)
            region.notifyOnEntry = true
            region.notifyOnExit = true
            manager.startMonitoring(for: region)     // 同じ identifier の円は置き換わる
        }
        Settings.geoInside = Settings.geoInside.filter(ids.contains)
        if wanted.isEmpty { cancelExitPrompt() }
    }

    func cancelExitPrompt() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.exitNoteID])
    }

    // MARK: CLLocationManagerDelegate

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        status = manager.authorizationStatus
        if status == .authorizedWhenInUse && Settings.geoEnabled { manager.requestAlwaysAuthorization() }
        sync()
    }

    func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        // 職場を複数登録していて円が重なる場合に備え、どれかに入っている間は「中」とみなす。
        var inside = Set(Settings.geoInside)
        let wasOutside = inside.isEmpty
        inside.insert(region.identifier)
        Settings.geoInside = Array(inside)
        if wasOutside { arrived() }
    }

    func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        var inside = Set(Settings.geoInside)
        inside.remove(region.identifier)
        Settings.geoInside = Array(inside)
        if inside.isEmpty { left() }
    }

    // MARK: 出入りの扱い

    private var todayIsOff: Bool {
        Planner.dayInfo(Calendar.current.startOfDay(for: Date())).dayOff
    }

    private func arrived() {
        cancelExitPrompt()
        let today = Overrides.key(Date())
        // 出勤か退勤のどちらかでも済んでいれば、入っても何もしない。
        guard Settings.geoEnabled, !todayIsOff, PunchLog.time(.start) == nil, PunchLog.time(.end) == nil,
              Settings.geoPromptedDay != today else { return }
        Settings.geoPromptedDay = today
        // アラームは予約の入れ直しでまとめて作るので、すぐ鳴らす場合も少し先の時刻を渡す。
        Settings.geoPrompt = Date().addingTimeInterval(max(20, Double(Settings.geoEnterDelay) * 60))
        Task { await Refresher.reschedule() }
    }

    private func left() {
        // 着いたときのアラームが鳴る前に出たら、取り消す（通り抜けただけ）。次に入ったときにまた促す。
        if let at = Settings.geoPrompt, at > Date() {
            Settings.geoPrompt = nil
            Settings.geoPromptedDay = nil
            Task { await Refresher.reschedule() }
        }
        let cal = Calendar.current
        let fire = Date().addingTimeInterval(Double(Settings.geoExitDelay) * 60)
        let minutes = cal.component(.hour, from: fire) * 60 + cal.component(.minute, from: fire)
        guard Settings.geoEnabled, !todayIsOff, PunchLog.time(.end) == nil,
              cal.isDateInToday(fire), minutes >= Settings.geoExitAfter else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "退勤の打刻")
        content.body = String(localized: "職場を出ました。まだなら退勤を打刻してください。")
        content.sound = .default
        content.categoryIdentifier = Self.exitCategory
        let trigger = UNTimeIntervalNotificationTrigger(
            timeInterval: max(5, Double(Settings.geoExitDelay) * 60), repeats: false)
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: Self.exitNoteID, content: content, trigger: trigger))
    }

    /// 通知のボタンや本体が押されたとき。
    func handleNotification(action: String, category: String, kind: String?) {
        if category == AlarmScheduler.noteCategory {
            // マナーモードに従う設定のときの、アラーム代わりの通知。スヌーズは再通知に任せる。
            guard action != AlarmScheduler.snoozeAction else { return }
            Task { await AlarmScheduler.punchChosen(PunchTime.Kind(rawValue: kind ?? "") ?? PunchLog.suggested) }
            return
        }
        if action == Self.doneAction {
            PunchLog.set(.end, Date())
            Task { await Refresher.reschedule() }
        } else {
            Settings.pendingPunch = PunchTime.Kind.end.rawValue
            NotificationCenter.default.post(name: .punchRequested, object: nil)
        }
    }
}
