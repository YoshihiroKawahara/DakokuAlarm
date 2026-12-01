import AVFoundation
import EventKit
import MapKit
import SwiftUI
import UserNotifications

/// 画面の向き。ふだんは縦だけ。アプリ内ブラウザを出している間だけ横向きも許す。
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    /// 職場への出入りは、アプリが裏で起こされて届く。受け取る側を起動のたびに用意する。
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        Geofence.registerNotificationActions()
        Geofence.shared.sync()
        return true
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let action = response.actionIdentifier
        let category = response.notification.request.content.categoryIdentifier
        let kind = response.notification.request.content.userInfo["kind"] as? String
        DispatchQueue.main.async {
            if action != UNNotificationDismissActionIdentifier {
                Geofence.shared.handleNotification(action: action, category: category, kind: kind)
            }
            completionHandler()
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    static var allowLandscape = false {
        didSet {
            guard allowLandscape != oldValue else { return }
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                var top = scene.keyWindow?.rootViewController
                while let vc = top {
                    vc.setNeedsUpdateOfSupportedInterfaceOrientations()
                    top = vc.presentedViewController
                }
                if !allowLandscape { scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) }
            }
        }
    }

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Self.allowLandscape ? .allButUpsideDown : .portrait
    }
}

@main
struct DakokuAlarmApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var flow = PunchFlow()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        Settings.registerDefaults()
        Refresher.register()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(flow)
                .onOpenURL { flow.handleCallback($0) }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { flow.appBecameActive() }
                    if phase == .background { Refresher.submitNext() }
                }
        }
    }
}

private func timeText(_ date: Date) -> String {
    date.formatted(date: .omitted, time: .shortened)
}

private func dayLabel(_ date: Date) -> String {
    let cal = Calendar.current
    if cal.isDateInToday(date) { return String(localized: "今日") }
    if cal.isDateInTomorrow(date) { return String(localized: "明日") }
    return date.formatted(.dateTime.month().day().weekday())
}

private func minutesOfDay(_ date: Date) -> Int {
    let cal = Calendar.current
    return cal.component(.hour, from: date) * 60 + cal.component(.minute, from: date)
}

private let cardBackground = Color(.secondarySystemGroupedBackground)

// MARK: - ホーム

/// ホーム。上から「今日の打刻の状態」「今後の日ごとの予定」「打刻できなかったとき」。
/// いちばん使う打刻ボタンは、親指の届く下端に固定する。
struct ContentView: View {
    @EnvironmentObject private var flow: PunchFlow
    @Environment(\.scenePhase) private var scenePhase
    @State private var week: [DayInfo] = []
    @State private var ready = true
    @State private var lastRefreshed = Settings.lastRefreshed
    @State private var showSettings = false
    @State private var editing: DayInfo?
    @State private var showRangeOff = false
    @AppStorage("vpnName") private var vpnName = ""
    @AppStorage("introShown") private var introShown = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if !ready {
                        notice("カレンダーとアラームの許可が必要です", icon: "exclamationmark.triangle.fill", action: "設定アプリを開く") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }
                    }
                    if vpnName.isEmpty {
                        notice("VPN の接続名が未設定です", icon: "network", action: "設定する") { showSettings = true }
                    }
                    if let today = week.first { todayCard(today) }
                    if week.count > 1 { weekCard }
                    linksCard
                    Text("アラームはアプリを開いたときに7日先まで決め直します。最終更新 \(lastRefreshed?.formatted(.dateTime.month().day().hour().minute()) ?? String(localized: "なし"))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            // 最初に一度だけ、打刻の記録は自分で付ける必要があることを伝える。
            .alert("打刻したら、自分で「打刻済み」にしてください",
                   isPresented: Binding(get: { !introShown && !flow.isPresented }, set: { if !$0 { introShown = true } })) {
                Button("分かった") { introShown = true }
            } message: {
                Text("このアプリは、就労管理システムに打刻できたかどうかを確かめられません。打刻画面を閉じるときの確認か、ホームの「…」で「打刻済み」にしてください。印を付けないと、打刻していてもアラームや職場の出入りの通知が続きます。")
            }
            .navigationTitle("打刻アラーム")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("設定")
                }
            }
            .refreshable { await refresh() }
            .safeAreaInset(edge: .bottom) {
                Button { flow.start() } label: {
                    Label("\(PunchLog.suggested.label)を打刻", systemImage: "clock.badge.checkmark")
                        .font(.title3.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.bar)
            }
            .sheet(isPresented: $showSettings, onDismiss: { Task { await refresh() } }) {
                SettingsView()
            }
            .sheet(item: $editing, onDismiss: { Task { await refresh() } }) { info in
                DaySheet(day: info.day)
            }
            .sheet(isPresented: $showRangeOff, onDismiss: { Task { await refresh() } }) {
                RangeOffSheet()
            }
        }
        .task { await refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refresh() } }
        }
        .onChange(of: flow.isPresented) { _, presented in
            if presented {
                showSettings = false
                editing = nil
                showRangeOff = false
            } else {
                Task { await refresh() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
            Task { await refresh() }
        }
        .fullScreenCover(isPresented: .constant(flow.isPresented)) {
            PunchScreen().environmentObject(flow)
        }
        .alert("打刻アラーム", isPresented: .constant(flow.message != nil)) {
            Button("OK") { flow.message = nil }
        } message: {
            Text(flow.message ?? "")
        }
    }

    // MARK: 今日

    private func todayCard(_ today: DayInfo) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("今日").font(.title2.bold())
                    Text("\(today.day.formatted(.dateTime.month().day().weekday()))・\(today.reason)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("変更") { editing = today }.font(.subheadline.bold())
            }
            statusRow(.start, alarm: today.start, icon: "sunrise.fill")
            Divider()
            statusRow(.end, alarm: today.end, icon: "sunset.fill")
        }
        .padding(20)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 20))
    }

    /// 出勤・退勤それぞれの今日の状態。打刻済み / アラーム待ち / 未打刻 / アラームなし。
    private func statusRow(_ kind: PunchTime.Kind, alarm: Date?, icon: String) -> some View {
        let logged = PunchLog.time(kind)
        let missed = logged == nil && (alarm.map { $0 < Date() } ?? false)
        return HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(Color.orange).frame(width: 28)
            Text(kind.label).font(.headline)
            Spacer()
            if let logged {
                Label("\(timeText(logged)) 打刻済み", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Color.green)
            } else if missed {
                Button("自己申告") {
                    flow.open(kind == .start ? Settings.selfReportStart : Settings.selfReportEnd)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Label("未打刻", systemImage: "exclamationmark.circle.fill").foregroundStyle(Color.orange)
            } else if let alarm {
                Label(timeText(alarm), systemImage: "bell").foregroundStyle(Color.secondary).monospacedDigit()
            } else {
                Text("アラームなし").foregroundStyle(Color.secondary)
            }
            Menu {
                if logged == nil {
                    Button("打刻済みにする（PC などで打刻した）", systemImage: "checkmark") {
                        PunchLog.set(kind, Date())
                        Task { await refresh() }
                    }
                } else {
                    Button("打刻済みの印を消す", systemImage: "arrow.uturn.backward", role: .destructive) {
                        PunchLog.set(kind, nil)
                        Task { await refresh() }
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle").frame(width: 32, height: 32)
            }
            .accessibilityLabel("\(kind.label)の記録を変更")
        }
        .font(.subheadline)
    }

    // MARK: 今後

    private var weekCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("今後の予定").font(.headline)
                Spacer()
                Button("まとめてオフ", systemImage: "airplane") { showRangeOff = true }
                    .font(.subheadline.bold())
            }
            .padding(.top, 16)
            .padding(.bottom, 4)
            Text("日をタップすると、勤務・休みや時刻を変えられます。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.bottom, 6)
            ForEach(Array(week.dropFirst())) { day in
                Divider()
                Button { editing = day } label: { dayRow(day) }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("勤務にする", systemImage: "briefcase") { quickSet(day, work: true) }
                        Button("休みにする", systemImage: "moon.zzz") { quickSet(day, work: false) }
                        if day.manual != nil {
                            Button("自動に戻す", systemImage: "arrow.uturn.backward") { quickSet(day, work: nil) }
                        }
                    }
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 6)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 20))
    }

    private func dayRow(_ day: DayInfo) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(dayLabel(day.day)).font(.body.weight(.medium))
                HStack(spacing: 4) {
                    if day.manual != nil { Image(systemName: "hand.point.up.left.fill") }
                    Text(day.reason).lineLimit(1)
                }
                .font(.caption)
                .foregroundStyle(day.manual != nil ? Color.accentColor : Color.secondary)
            }
            Spacer()
            if day.rings {
                timeChip("出勤", day.start)
                timeChip("退勤", day.end)
            } else {
                Text("休み").foregroundStyle(.secondary)
            }
            Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    private func timeChip(_ label: LocalizedStringKey, _ date: Date?) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(date.map(timeText) ?? "—").monospacedDigit()
        }
        .frame(width: 58, alignment: .trailing)
        .accessibilityElement(children: .combine)
    }

    /// 長押しメニューからの切り替え。勤務にするときは、自動の時刻か「いつもの時刻」で始める。
    private func quickSet(_ day: DayInfo, work: Bool?) {
        switch work {
        case .some(true):
            Overrides.setDay(day.day, DayOverride(
                work: true,
                start: day.autoStart.map(minutesOfDay) ?? Settings.fallbackStart,
                end: day.autoEnd.map(minutesOfDay) ?? Settings.fallbackEnd))
        case .some(false):
            Overrides.setDay(day.day, DayOverride(work: false))
        case .none:
            Overrides.setDay(day.day, nil)
        }
        Task { await refresh() }
    }

    // MARK: 打刻できなかったとき

    private var linksCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("打刻できなかったとき・確認").font(.headline).padding(.top, 16).padding(.bottom, 6)
            ForEach(Settings.otherPages) { page in
                Divider()
                Button { flow.open(page.url) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: page.icon).frame(width: 28).foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(page.title)
                            Text(page.detail).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 11)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 6)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 20))
    }

    private func notice(_ text: LocalizedStringKey, icon: String, action: LocalizedStringKey, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(.orange)
            Text(text).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
            Button(action, action: perform).font(.subheadline.bold())
        }
        .padding(14)
        .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 14))
    }

    private func refresh() async {
        await Refresher.reschedule()
        let alarmOK = await AlarmScheduler.authorize()
        ready = Planner.hasAccess && alarmOK
        week = Planner.week()
        lastRefreshed = Settings.lastRefreshed
    }
}

// MARK: - 1日の設定

/// その日を「自動 / 勤務 / 休み」から選び、時刻と、数える予定を変える。変更はすぐ保存する。
struct DaySheet: View {
    enum Mode: Hashable { case auto, work, off }

    let day: Date
    @Environment(\.dismiss) private var dismiss
    @State private var info: DayInfo
    @State private var mode: Mode
    @State private var start: Date
    @State private var end: Date

    init(day: Date) {
        self.day = day
        let info = Planner.dayInfo(day)
        _info = State(initialValue: info)
        _mode = State(initialValue: info.manual == nil ? .auto : (info.manual == true ? .work : .off))
        _start = State(initialValue: info.start ?? info.autoStart ?? day.addingTimeInterval(Double(Settings.fallbackStart) * 60))
        _end = State(initialValue: info.end ?? info.autoEnd ?? day.addingTimeInterval(Double(Settings.fallbackEnd) * 60))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("この日の扱い", selection: $mode) {
                        Text("自動").tag(Mode.auto)
                        Text("勤務").tag(Mode.work)
                        Text("休み").tag(Mode.off)
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    switch mode {
                    case .auto: Text("カレンダーの予定から決めます。")
                    case .work: Text("予定がなくても、下の時刻に鳴らします。")
                    case .off: Text("出張や休暇など。この日は鳴らしません。")
                    }
                }

                Section("アラーム") {
                    switch mode {
                    case .auto:
                        if let s = info.autoStart, let e = info.autoEnd {
                            LabeledContent("出勤", value: timeText(s))
                            LabeledContent("退勤", value: timeText(e))
                        } else {
                            Text("鳴らしません（\(info.autoReason)）").foregroundStyle(.secondary)
                        }
                    case .work:
                        DatePicker("出勤", selection: $start, displayedComponents: .hourAndMinute)
                        DatePicker("退勤", selection: $end, displayedComponents: .hourAndMinute)
                    case .off:
                        Text("鳴らしません").foregroundStyle(.secondary)
                    }
                }

                if !info.events.isEmpty {
                    Section {
                        ForEach(info.events) { event in
                            Toggle(isOn: Binding(
                                get: { event.counted },
                                set: { on in
                                    var all = Overrides.events
                                    all[event.id] = on
                                    Overrides.events = all
                                    info = Planner.dayInfo(day)
                                })) {
                                HStack(spacing: 10) {
                                    Circle().fill(Color(cgColor: event.color)).frame(width: 10, height: 10)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(event.title).lineLimit(2)
                                        Text("\(timeText(event.start))〜\(timeText(event.end))")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .monospacedDigit()
                                    }
                                }
                            }
                        }
                    } header: {
                        Text("勤務として数える予定")
                    } footer: {
                        Text("オフにした予定は、出勤・退勤の時刻の計算から外します（兼業など）。毎回外したい予定は、設定の「数えない予定」に題名の語を登録します。")
                    }
                }
            }
            .navigationTitle(day.formatted(.dateTime.month().day().weekday(.wide)))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完了") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .onChange(of: mode) { _, _ in save() }
        .onChange(of: start) { _, _ in save() }
        .onChange(of: end) { _, _ in save() }
    }

    private func save() {
        switch mode {
        case .auto: Overrides.setDay(day, nil)
        case .work: Overrides.setDay(day, DayOverride(work: true, start: minutesOfDay(start), end: minutesOfDay(end)))
        case .off: Overrides.setDay(day, DayOverride(work: false))
        }
        info = Planner.dayInfo(day)
    }
}

// MARK: - 設定

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVAudioPlayer?

    @AppStorage("vpnName") private var vpnName = ""
    @AppStorage("leadMinutes") private var leadMinutes = 10
    @AppStorage("trailMinutes") private var trailMinutes = 30
    @AppStorage("skipWeekends") private var skipWeekends = true
    @AppStorage("skipHolidays") private var skipHolidays = true
    @AppStorage("useFallback") private var useFallback = false
    @AppStorage("fallbackStart") private var fallbackStart = 8 * 60 + 50
    @AppStorage("fallbackEnd") private var fallbackEnd = 18 * 60
    @AppStorage("excludeKeywords") private var excludeKeywords = "兼業"
    @AppStorage("repeatAlarm") private var repeatAlarm = true
    @AppStorage("alarmSound") private var alarmSound = ""
    @AppStorage("followSilent") private var followSilent = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Stepper("出勤: 最初の予定の \(leadMinutes) 分前", value: $leadMinutes, in: 0...60, step: 5)
                    Stepper("退勤: 最後の予定の \(trailMinutes) 分後", value: $trailMinutes, in: 0...120, step: 5)
                    Toggle("スヌーズ: \(Settings.retryMinutes) 分後にもう一度", isOn: $repeatAlarm)
                } header: {
                    Text("鳴らす時刻")
                } footer: {
                    Text("アラームで「スヌーズ」を選ぶと、\(Settings.retryMinutes) 分後にもう一度鳴ります。「打刻する」を選ぶと、もう鳴りません。日ごとの変更は、ホームでその日をタップします。")
                }
                Section {
                    Toggle("マナーモードに従う", isOn: $followSilent)
                        .onChange(of: followSilent) { _, _ in Task { _ = await AlarmScheduler.authorize() } }
                } footer: {
                    Text("オフのときは全画面のアラームで、マナーモードや集中モードでも音が鳴ります。オンにすると、アラームの代わりに通知で知らせ、音は iPhone の設定に従います。")
                }
                Section {
                    NavigationLink("対象のカレンダー") { CalendarPicker() }
                    LabeledContent("数えない予定") {
                        TextField("兼業", text: $excludeKeywords).multilineTextAlignment(.trailing)
                    }
                } header: {
                    Text("勤務として数える予定")
                } footer: {
                    Text("題名にこの語を含む予定は、時刻の計算から外します。カンマ区切りで複数指定できます。")
                }
                Section {
                    Toggle("予定がない日も鳴らす", isOn: $useFallback)
                    DatePicker("いつもの出勤", selection: minutesBinding($fallbackStart), displayedComponents: .hourAndMinute)
                    DatePicker("いつもの退勤", selection: minutesBinding($fallbackEnd), displayedComponents: .hourAndMinute)
                } header: {
                    Text("予定がない日")
                } footer: {
                    Text("「いつもの時刻」は、日ごとに手動で「勤務」にしたときの初期値にも使います。")
                }
                Section {
                    Toggle("土日", isOn: $skipWeekends)
                    Toggle("祝日", isOn: $skipHolidays)
                } header: {
                    Text("鳴らさない日")
                } footer: {
                    Text("オンにした日は、予定があっても鳴らしません。題名に「出張」を含む終日の予定がある日も鳴らしません。")
                }
                Section {
                    NavigationLink("職場の位置") { WorkplaceSettings() }
                } footer: {
                    Text("職場に出入りしたときに打刻を促します。")
                }
                Section("アラーム音") {
                    Picker("音", selection: $alarmSound) {
                        ForEach(Settings.sounds, id: \.file) { Text($0.label).tag($0.file) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    .onChange(of: alarmSound) { _, name in preview(name, .start) }
                    if Settings.soundsByKind.contains(alarmSound) {
                        // 出勤・退勤・再通知で音が違うので、それぞれ試聴できるようにする。
                        HStack {
                            Text("試聴")
                            Spacer()
                            Button("出勤") { preview(alarmSound, .start) }
                            Button("退勤") { preview(alarmSound, .end) }
                            Button("再通知") { preview(alarmSound, .end, retry: true) }
                        }
                        .buttonStyle(.bordered)
                    }
                }
                Section {
                    TextField("接続名", text: $vpnName)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } header: {
                    Text("VPN")
                } footer: {
                    Text("Cisco Secure Client の接続一覧に出ている名前を、そのまま入力します。")
                }
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完了") { dismiss() } }
            }
        }
        .onDisappear { player?.stop() }
    }

    /// 選んだ音を試聴する。標準音はアプリからは再生できない。
    private func preview(_ name: String, _ kind: PunchTime.Kind, retry: Bool = false) {
        player?.stop()
        guard let file = Settings.soundFile(name, kind: kind, retry: retry),
              let url = Bundle.main.url(forResource: file, withExtension: "wav") else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        player = try? AVAudioPlayer(contentsOf: url)
        player?.play()
    }

    private func minutesBinding(_ minutes: Binding<Int>) -> Binding<Date> {
        let cal = Calendar.current
        return Binding(
            get: { cal.startOfDay(for: Date()).addingTimeInterval(Double(minutes.wrappedValue) * 60) },
            set: { minutes.wrappedValue = minutesOfDay($0) })
    }
}

/// 始業・終業の推定に使うカレンダーを選ぶ。
struct CalendarPicker: View {
    @State private var excluded = Settings.excludedCalendarIDs
    private let calendars = Planner.store.calendars(for: .event).sorted { $0.title < $1.title }

    var body: some View {
        List(calendars, id: \.calendarIdentifier) { cal in
            Toggle(isOn: Binding(
                get: { !excluded.contains(cal.calendarIdentifier) },
                set: { on in
                    if on { excluded.remove(cal.calendarIdentifier) } else { excluded.insert(cal.calendarIdentifier) }
                    Settings.excludedCalendarIDs = excluded
                })) {
                Label {
                    Text(cal.title)
                } icon: {
                    Image(systemName: "circle.fill").foregroundStyle(Color(cgColor: cal.cgColor))
                }
            }
        }
        .navigationTitle("対象のカレンダー")
    }
}

// MARK: - 職場の位置

/// 職場への出入りで打刻を促す設定。
struct WorkplaceSettings: View {
    @ObservedObject private var geo = Geofence.shared
    @AppStorage("geoEnabled") private var enabled = false
    @AppStorage("geoExitAfter") private var exitAfter = 16 * 60
    @AppStorage("geoEnterDelay") private var enterDelay = 0
    @AppStorage("geoExitDelay") private var exitDelay = 15
    @State private var places = Settings.workplaces
    @State private var editing: Workplace?

    var body: some View {
        Form {
            Section {
                Toggle("職場への出入りで促す", isOn: $enabled)
                if enabled && geo.status != .authorizedAlways {
                    Label("位置情報の許可を「常に」にしてください", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Button("設定アプリを開く") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }
            } footer: {
                Text("職場に入ったとき、出勤がまだならアラームで知らせます（1日1回）。職場を出たまま戻らず、退勤がまだなら通知で知らせます。出勤済みなら入っても、退勤済みなら出ても、何もしません。休みの日も何もしません。\n打刻したかどうかは、このアプリでの打刻と「打刻済み」の印で判断します。パソコンで打刻した日は促されます。\n位置は出入りの判定にだけ使います。測位を続けることはなく、記録も送信もしません。")
            }
            Section("職場") {
                ForEach(places) { place in
                    Button { editing = place } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(place.name).foregroundStyle(Color.primary)
                                Text("半径 \(Int(place.radius)) m").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                        }
                    }
                }
                .onDelete { offsets in
                    places.remove(atOffsets: offsets)
                    save()
                }
                Button("職場を追加", systemImage: "plus") {
                    // 初期位置は本郷キャンパス。地図で動かす。
                    editing = Workplace(name: places.isEmpty ? String(localized: "職場") : String(localized: "職場 \(places.count + 1)"),
                                        latitude: 35.7127, longitude: 139.7621, radius: 200)
                }
            }
            Section {
                Stepper(enterDelay == 0 ? "入ったら: すぐ" : "入ったら: \(enterDelay) 分後", value: $enterDelay, in: 0...30, step: 1)
                Stepper(exitDelay == 0 ? "出たら: すぐ" : "出たら: \(exitDelay) 分後", value: $exitDelay, in: 0...60, step: 5)
            } header: {
                Text("促すまでの時間")
            } footer: {
                Text("この時間がたつ前に出たり戻ったりしたときは、促しません。iPhone が出入りに気づくまでに、これとは別に数分かかることがあります。")
            }
            Section {
                DatePicker("退勤を促し始める時刻", selection: Binding(
                    get: { Calendar.current.startOfDay(for: Date()).addingTimeInterval(Double(exitAfter) * 60) },
                    set: { exitAfter = minutesOfDay($0) }), displayedComponents: .hourAndMinute)
            } footer: {
                Text("この時刻より前に職場を出ても、退勤は促しません（昼の外出など）。")
            }
        }
        .navigationTitle("職場の位置")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: enabled) { _, on in
            if on { geo.requestAccess() }
            geo.sync()
        }
        .sheet(item: $editing) { place in
            WorkplaceEditor(place: place) { saved in
                if let index = places.firstIndex(where: { $0.id == saved.id }) {
                    places[index] = saved
                } else {
                    places.append(saved)
                }
                save()
            }
        }
    }

    private func save() {
        Settings.workplaces = places
        geo.sync()
    }
}

/// 職場1件の編集。地図をタップして中心を決め、スライダーで半径を決める。
struct WorkplaceEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var place: Workplace
    @State private var camera: MapCameraPosition
    private let onSave: (Workplace) -> Void

    init(place: Workplace, onSave: @escaping (Workplace) -> Void) {
        _place = State(initialValue: place)
        _camera = State(initialValue: .region(MKCoordinateRegion(
            center: place.coordinate, latitudinalMeters: place.radius * 5, longitudinalMeters: place.radius * 5)))
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                MapReader { proxy in
                    Map(position: $camera) {
                        UserAnnotation()
                        MapCircle(center: place.coordinate, radius: place.radius)
                            .foregroundStyle(Color.accentColor.opacity(0.2))
                            .stroke(Color.accentColor, lineWidth: 2)
                        Marker(place.name, coordinate: place.coordinate)
                    }
                    .mapControls {
                        MapUserLocationButton()
                        MapCompass()
                    }
                    .onTapGesture(coordinateSpace: .local) { point in
                        guard let c = proxy.convert(point, from: .local) else { return }
                        place.latitude = c.latitude
                        place.longitude = c.longitude
                    }
                }
                Form {
                    Section {
                        TextField("名前", text: $place.name)
                        VStack(alignment: .leading) {
                            Text("半径 \(Int(place.radius)) m")
                            Slider(value: $place.radius, in: 100...1000, step: 50)
                        }
                    } footer: {
                        Text("地図をタップして、職場の中心を決めます。建物単位の判定はできないので、半径は広めにしてください。")
                    }
                }
                .frame(height: 250)
            }
            .navigationTitle("職場")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(place)
                        dismiss()
                    }
                }
            }
        }
    }
}

// MARK: - まとめてオフ

/// 出張などで、続けて何日かのアラームをまとめて止める。7日より先の日も指定できる。
struct RangeOffSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var from = Calendar.current.startOfDay(for: Date())
    @State private var to = Calendar.current.startOfDay(for: Date())
    @State private var offDays = Overrides.offDays

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("最初の日", selection: $from, in: Calendar.current.startOfDay(for: Date())...,
                               displayedComponents: .date)
                    DatePicker("最後の日", selection: $to, in: from..., displayedComponents: .date)
                } footer: {
                    Text("この期間は、予定があってもアラームを鳴らしません。")
                }
                Section {
                    Button("この期間のアラームをオフにする") {
                        Overrides.setDays(from: from, to: to, DayOverride(work: false))
                        dismiss()
                    }
                    Button("この期間を自動に戻す") {
                        Overrides.setDays(from: from, to: to, nil)
                        offDays = Overrides.offDays
                    }
                }
                if !offDays.isEmpty {
                    Section("オフにしている日") {
                        ForEach(offDays, id: \.self) { day in
                            HStack {
                                Text(day.formatted(.dateTime.month().day().weekday()))
                                Spacer()
                                Button("自動に戻す") {
                                    Overrides.setDay(day, nil)
                                    offDays = Overrides.offDays
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }
            }
            .navigationTitle("まとめてオフ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } }
            }
            .onChange(of: from) { _, value in
                if to < value { to = value }
            }
        }
    }
}

// MARK: - 打刻画面

/// アラームから開く全画面。上に「出勤 / 退勤」と今の時刻、下（親指の届く範囲）に3つの手順。
/// 次に押すべき手順だけを色で強調する。どの手順もいつでも押せる。
struct PunchScreen: View {
    @EnvironmentObject private var flow: PunchFlow
    @StateObject private var web = PunchWebModel()
    @State private var countdown: Task<Void, Never>?
    /// 閉じる前に「打刻済みにしていいか」を聞いているか。answer で pendingEnd の終わり方へ進む。
    @State private var asking = false
    @State private var pendingEnd = Ending.close

    private enum Ending { case close, disconnect }

    var body: some View {
        Group {
            if flow.showWeb { webPage } else { panel }
        }
        .alert("\(flow.kind.label)を打刻済みにしていいですか？", isPresented: $asking) {
            Button("打刻済みにする") { answer(true) }
            Button("まだ打刻していない", role: .cancel) { answer(false) }
        } message: {
            Text("打刻できたかどうかは、このアプリからは確かめられません。打刻済みにすると、今日の\(flow.kind.label)のアラームと通知を止めます。")
        }
        .onChange(of: flow.request, initial: true) { _, _ in
            if flow.showWeb { web.load(flow.page) }
        }
        .onChange(of: flow.showWeb, initial: true) { _, show in AppDelegate.allowLandscape = show }
        .onChange(of: web.punched) { _, kind in
            guard let kind else { return }
            flow.kind = kind
            PunchLog.set(kind, Date())
            Task { await Refresher.reschedule() }       // 今日の残りのアラームと再通知を消す
            countdown = Task {
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { finish() }
            }
        }
        .sensoryFeedback(.success, trigger: web.punched) { _, kind in kind != nil }
        .onDisappear {
            AppDelegate.allowLandscape = false
            web.teardown()
        }
    }

    // MARK: 手順

    private var panel: some View {
        VStack(spacing: 0) {
            HStack {
                Button { end(.close) } label: {
                    Image(systemName: "xmark")
                        .font(.headline)
                        .frame(width: 44, height: 44)
                        .background(.thinMaterial, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("閉じる")
                Spacer()
                vpnPill
            }
            Spacer()
            Picker("種類", selection: $flow.kind) {
                Text("出勤").tag(PunchTime.Kind.start)
                Text("退勤").tag(PunchTime.Kind.end)
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 220)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(timeText(context.date))
                    .font(.system(size: 80, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
            }
            if let logged = PunchLog.time(flow.kind) {
                Label("\(flow.kind.label)は \(timeText(logged)) に打刻済み", systemImage: "checkmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(Color.green)
            }
            Spacer()
            VStack(spacing: 12) {
                step(1, "VPN に接続",
                     flow.vpnUp ? "接続済み" : "UTokyo Wi-Fi なら不要です。Cisco アプリが開くので、つながったら自分でこのアプリに戻ってください。",
                     done: flow.vpnUp, highlight: !flow.vpnUp) { flow.connectVPN() }
                step(2, "打刻ページを開く", "「\(flow.kind.siteLabel)」のボタンを押します。",
                     done: false, highlight: flow.vpnUp) { flow.open(Settings.punchURL) }
                step(3, "VPN を切断", "打刻を検知すると自動で切断します。",
                     done: false, highlight: false) { end(.disconnect) }
                Button("打刻できなかった場合は、自己申告で登録") { flow.open(flow.selfReportURL) }
                    .font(.footnote)
                    .padding(.top, 4)
            }
        }
        .padding(20)
    }

    // MARK: アプリ内ブラウザ

    private var webPage: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    Task { await web.saveCookies() }
                    flow.showWeb = false
                } label: {
                    Label("戻る", systemImage: "chevron.left").frame(minHeight: 44)
                }
                Spacer()
                Menu {
                    ForEach([Settings.punchPage] + Settings.otherPages) { page in
                        Button(page.title, systemImage: page.icon) { flow.open(page.url) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(pageTitle).font(.headline)
                        Image(systemName: "chevron.down").font(.caption.bold())
                    }
                    .frame(minHeight: 44)
                }
                Spacer()
                vpnPill
            }
            .padding(.horizontal, 16)

            if let kind = web.punched {
                VStack(alignment: .leading, spacing: 8) {
                    Label(flow.vpnUp ? "\(kind.label)を打刻しました。5秒後に VPN を切断します。" : "\(kind.label)を打刻しました。5秒後に閉じます。",
                          systemImage: "checkmark.circle.fill")
                        .font(.footnote)
                    HStack {
                        // 休憩や中抜けの時間は、退勤のあとに毎日登録する。
                        if kind == .end {
                            Button("勤務外時間数を登録") {
                                countdown?.cancel()
                                flow.open(Settings.nonWorkHours)
                            }
                        }
                        Spacer()
                        Button("このまま開いておく") {
                            countdown?.cancel()
                            web.punched = nil
                        }
                    }
                    .font(.footnote.bold())
                }
                .padding(12)
                .background(Color.green.opacity(0.2))
            }
            if web.retrying || web.loadError != nil {
                VStack(spacing: 8) {
                    if web.retrying {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("つながりません。もう一度試しています…").font(.subheadline)
                        }
                    } else {
                        Text("ページを開けませんでした").font(.headline)
                    }
                    Text("学外では VPN が必要です。").font(.footnote).foregroundStyle(.secondary)
                    HStack {
                        if !flow.vpnUp { Button("VPN に接続") { flow.connectVPN() }.buttonStyle(.borderedProminent) }
                        Button("再読み込み") { web.reload() }.buttonStyle(.bordered)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding()
                .background(Color.orange.opacity(0.12))
            }
            WebViewHost(webView: web.webView)
                .overlay(alignment: .bottomTrailing) {
                    if web.shrunk {
                        Button { web.zoomed.toggle() } label: {
                            Image(systemName: web.zoomed ? "minus.magnifyingglass" : "plus.magnifyingglass")
                                .font(.title3)
                                .frame(width: 48, height: 48)
                                .background(.thinMaterial, in: Circle())
                        }
                        .accessibilityLabel(web.zoomed ? "全体を表示" : "拡大して表示")
                        .padding(12)
                    }
                }
            Button { finish() } label: {
                Text(flow.vpnUp ? "VPN を切断して終了" : "閉じる")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    private var pageTitle: String {
        ([Settings.punchPage] + Settings.otherPages).first { $0.url == flow.page }?.title ?? String(localized: "ページ")
    }

    private var vpnPill: some View {
        Label(flow.vpnUp ? "VPN 接続中" : "VPN 未接続", systemImage: flow.vpnUp ? "lock.fill" : "lock.open")
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .foregroundStyle(flow.vpnUp ? Color.green : Color.secondary)
            .background((flow.vpnUp ? Color.green : Color.gray).opacity(0.18), in: Capsule())
    }

    private func step(_ number: Int, _ title: LocalizedStringKey, _ detail: LocalizedStringKey,
                      done: Bool, highlight: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: done ? "checkmark.circle.fill" : "\(number).circle.fill")
                    .font(.title)
                    .foregroundStyle(highlight ? Color.white : (done ? Color.green : Color.secondary))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.title3.bold())
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(highlight ? Color.white.opacity(0.85) : Color.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.bold()).opacity(0.5)
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 72)
            .foregroundStyle(highlight ? Color.white : Color.primary)
            .background(highlight ? Color.accentColor : Color(.secondarySystemBackground),
                        in: RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
    }

    /// 終わり方。VPN がつながっていれば切断し、そうでなければ（UTokyo Wi-Fi など）そのまま閉じる。
    private func finish() {
        end(flow.vpnUp ? .disconnect : .close)
    }

    /// 打刻ページを開いたのに記録がまだなら、終える前に「打刻済みにしていいか」を聞く。
    private func end(_ how: Ending) {
        countdown?.cancel()
        if flow.openedPunch && PunchLog.time(flow.kind) == nil {
            pendingEnd = how
            asking = true
        } else {
            perform(how)
        }
    }

    private func answer(_ punched: Bool) {
        if punched {
            PunchLog.set(flow.kind, Date())
            Task { await Refresher.reschedule() }
        }
        perform(pendingEnd)
    }

    private func perform(_ how: Ending) {
        if how == .close { close() } else { disconnect() }
    }

    private func close() {
        countdown?.cancel()
        web.punched = nil
        Task {
            await web.saveCookies()
            flow.close()
        }
    }

    private func disconnect() {
        countdown?.cancel()
        web.punched = nil
        Task {
            await web.saveCookies()
            flow.disconnectVPN()
        }
    }
}
