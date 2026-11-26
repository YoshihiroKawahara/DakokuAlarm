import AVFoundation
import EventKit
import SwiftUI

@main
struct DakokuAlarmApp: App {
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

// MARK: - ホーム

/// ホーム。次のアラームを大きく見せ、打刻ボタンを親指の届く下端に置く。設定は歯車の奥。
struct ContentView: View {
    @EnvironmentObject private var flow: PunchFlow
    @Environment(\.scenePhase) private var scenePhase
    @State private var times: [PunchTime] = []
    @State private var ready = true
    @State private var lastRefreshed = Settings.lastRefreshed
    @State private var showSettings = false
    @AppStorage("vpnName") private var vpnName = ""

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
                    nextCard
                    if days.count > 0 { upcomingCard }
                    Text("アプリを開いたときに7日先まで決め直します。最終更新 \(lastRefreshed?.formatted(.dateTime.month().day().hour().minute()) ?? "なし")")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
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
                    Label("打刻する", systemImage: "clock.badge.checkmark")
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
        }
        .task { await refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refresh() } }
        }
        .onChange(of: flow.isPresented) { _, presented in
            if presented { showSettings = false }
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

    private var nextCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("次のアラーム").font(.subheadline).foregroundStyle(.secondary)
            if let next = times.first {
                Text(next.date.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 60, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text("\(dayLabel(next.date))・\(next.label)の打刻").font(.headline)
            } else {
                Text("予定なし").font(.largeTitle.bold()).padding(.vertical, 4)
                Text("今後7日間に、対象になる予定がありません。").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
        .accessibilityElement(children: .combine)
    }

    private var upcomingCard: some View {
        VStack(spacing: 0) {
            ForEach(Array(days.enumerated()), id: \.element.day) { index, d in
                if index > 0 { Divider() }
                HStack {
                    Text(dayLabel(d.day)).frame(maxWidth: .infinity, alignment: .leading)
                    timeChip("出勤", d.start)
                    timeChip("退勤", d.end)
                }
                .padding(.vertical, 12)
            }
        }
        .padding(.horizontal, 20)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }

    private func timeChip(_ label: String, _ date: Date?) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(date?.formatted(date: .omitted, time: .shortened) ?? "—").monospacedDigit()
        }
        .frame(width: 64, alignment: .trailing)
        .accessibilityElement(children: .combine)
    }

    private func notice(_ text: String, icon: String, action: String, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(.orange)
            Text(text).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
            Button(action, action: perform).font(.subheadline.bold())
        }
        .padding(14)
        .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 14))
    }

    /// 日ごとにまとめた出勤・退勤のアラーム時刻。
    private var days: [(day: Date, start: Date?, end: Date?)] {
        let cal = Calendar.current
        let groups = Dictionary(grouping: times) { cal.startOfDay(for: $0.date) }
        return groups.keys.sorted().map { day in
            let list = groups[day] ?? []
            return (day, list.first { $0.kind == .start }?.date, list.first { $0.kind == .end }?.date)
        }
    }

    private func dayLabel(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "今日" }
        if cal.isDateInTomorrow(date) { return "明日" }
        return date.formatted(.dateTime.month().day().weekday())
    }

    private func refresh() async {
        times = await Refresher.reschedule()
        let alarmOK = await AlarmScheduler.authorize()
        ready = Planner.hasAccess && alarmOK
        lastRefreshed = Settings.lastRefreshed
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
    @AppStorage("useFallback") private var useFallback = false
    @AppStorage("fallbackStart") private var fallbackStart = 8 * 60 + 50
    @AppStorage("fallbackEnd") private var fallbackEnd = 18 * 60
    @AppStorage("skipKeywords") private var skipKeywords = "出張"
    @AppStorage("alarmSound") private var alarmSound = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("鳴らす時刻") {
                    Stepper("出勤: 最初の予定の \(leadMinutes) 分前", value: $leadMinutes, in: 0...60, step: 5)
                    Stepper("退勤: 最後の予定の \(trailMinutes) 分後", value: $trailMinutes, in: 0...120, step: 5)
                    NavigationLink("対象のカレンダー") { CalendarPicker() }
                }
                Section {
                    Toggle("予定がない日も鳴らす", isOn: $useFallback)
                    if useFallback {
                        DatePicker("出勤", selection: minutesBinding($fallbackStart), displayedComponents: .hourAndMinute)
                        DatePicker("退勤", selection: minutesBinding($fallbackEnd), displayedComponents: .hourAndMinute)
                    }
                }
                Section {
                    Toggle("土日", isOn: $skipWeekends)
                    LabeledContent("祝日", value: "常に鳴らさない")
                    LabeledContent("予定の題名") {
                        TextField("出張, 休暇", text: $skipKeywords).multilineTextAlignment(.trailing)
                    }
                } header: {
                    Text("鳴らさない日")
                } footer: {
                    Text("終日または8時間以上の予定の題名にこの語を含む日は鳴らしません。カンマ区切りで複数指定できます。")
                }
                Section("アラーム音") {
                    Picker("音", selection: $alarmSound) {
                        ForEach(Settings.sounds, id: \.file) { Text($0.label).tag($0.file) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    .onChange(of: alarmSound) { _, name in preview(name) }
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
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") { dismiss() }
                }
            }
        }
        .onDisappear { player?.stop() }
    }

    /// 選んだ音を試聴する。標準音はアプリからは再生できない。
    private func preview(_ name: String) {
        player?.stop()
        guard let url = Bundle.main.url(forResource: name, withExtension: "wav") else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        player = try? AVAudioPlayer(contentsOf: url)
        player?.play()
    }

    private func minutesBinding(_ minutes: Binding<Int>) -> Binding<Date> {
        let cal = Calendar.current
        return Binding(
            get: { cal.startOfDay(for: Date()).addingTimeInterval(Double(minutes.wrappedValue) * 60) },
            set: { minutes.wrappedValue = cal.component(.hour, from: $0) * 60 + cal.component(.minute, from: $0) })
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

// MARK: - 打刻画面

/// アラームから開く全画面。上に今の時刻、下（親指の届く範囲）に3つの手順を置く。
/// 次に押すべき手順だけを色で強調する。
struct PunchScreen: View {
    @EnvironmentObject private var flow: PunchFlow
    @StateObject private var web = PunchWebModel()
    @State private var countdown: Task<Void, Never>?

    var body: some View {
        Group {
            if flow.showWeb { webPage } else { panel }
        }
        .onChange(of: flow.showWeb) { _, show in
            if show { web.load() }
        }
        .onChange(of: web.punchDetected) { _, detected in
            guard detected else { return }
            countdown = Task {
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { disconnect() }
            }
        }
        .sensoryFeedback(.success, trigger: web.punchDetected) { _, detected in detected }
        .onDisappear { web.teardown() }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            HStack {
                Button { flow.close() } label: {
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
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(spacing: 2) {
                    Text(context.date.formatted(.dateTime.month().day().weekday()))
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    Text(context.date.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 80, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                }
            }
            Spacer()
            VStack(spacing: 12) {
                step(1, "VPN に接続",
                     flow.vpnUp ? "接続済み" : "Cisco アプリが開きます。つながったら、ここに戻ります。",
                     done: flow.vpnUp, highlight: !flow.vpnUp) { flow.connectVPN() }
                step(2, "打刻ページを開く", "出勤・退勤のボタンを押します。",
                     done: false, highlight: flow.vpnUp) { flow.showWeb = true }
                step(3, "VPN を切断", "打刻を検知すると自動で切断します。",
                     done: false, highlight: false) { disconnect() }
            }
        }
        .padding(20)
    }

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
                vpnPill
            }
            .padding(.horizontal, 16)
            if web.punchDetected {
                HStack {
                    Label("打刻を検知しました。5秒後に VPN を切断します。", systemImage: "checkmark.circle.fill")
                        .font(.footnote)
                    Spacer()
                    Button("切断しない") {
                        countdown?.cancel()
                        web.punchDetected = false
                    }
                    .font(.footnote.bold())
                }
                .padding(12)
                .background(Color.green.opacity(0.2))
            }
            if let error = web.loadError {
                VStack(spacing: 8) {
                    Text("ページを開けませんでした").font(.headline)
                    Text("VPN がつながっているか確認してください。").font(.subheadline)
                    Text(error).font(.footnote).foregroundStyle(.secondary)
                    Button("再読み込み") { web.load() }.buttonStyle(.bordered)
                }
                .padding()
            }
            WebViewHost(webView: web.webView)
            Button { disconnect() } label: {
                Text("VPN を切断して終了").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    private var vpnPill: some View {
        Label(flow.vpnUp ? "VPN 接続中" : "VPN 未接続", systemImage: flow.vpnUp ? "lock.fill" : "lock.open")
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .foregroundStyle(flow.vpnUp ? Color.green : Color.secondary)
            .background((flow.vpnUp ? Color.green : Color.gray).opacity(0.18), in: Capsule())
    }

    private func step(_ number: Int, _ title: String, _ detail: String,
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

    private func disconnect() {
        countdown?.cancel()
        web.punchDetected = false
        Task {
            await web.saveCookies()
            flow.disconnectVPN()
        }
    }
}
