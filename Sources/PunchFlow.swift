import SwiftUI
import UIKit

/// 打刻画面の進行管理。VPN 接続・ページを開く・VPN 切断は、それぞれ別の操作で行う。
/// 自動では先へ進まない。VPN の状態は表示用に1秒おきに確認するだけ。
@MainActor
final class PunchFlow: ObservableObject {
    @Published var isPresented = false
    @Published var showWeb = false
    @Published var vpnUp = false
    @Published var message: String?
    /// いま打刻しようとしている種類（出勤 / 退勤）
    @Published var kind: PunchTime.Kind = .start
    /// アプリ内ブラウザで開くページ。request が増えるたびに読み込み直す。
    @Published var page: URL = Settings.punchURL
    @Published var request = 0
    /// この打刻画面を出してから、打刻ページを開いたか。閉じるときに「打刻済みにするか」を聞くのに使う。
    @Published var openedPunch = false

    private var timer: Timer?
    private var closeWhenDown = false

    init() {
        NotificationCenter.default.addObserver(forName: .punchRequested, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.startPending() }
        }
    }

    /// VPN のトンネルが張られているか。システムのネットワーク設定に VPN 用の経路があるかで判定する。
    static var vpnIsUp: Bool {
        guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any],
              let scoped = settings["__SCOPED__"] as? [String: Any] else { return false }
        return scoped.keys.contains { key in
            ["utun", "ipsec", "ppp", "tap", "tun"].contains { key.hasPrefix($0) }
        }
    }

    /// 打刻画面を出す。kind を省くと、今日の記録と時刻から出勤か退勤かを決める。
    func start(kind: PunchTime.Kind? = nil) {
        Settings.pendingPunch = nil
        if isPresented {
            if let kind { self.kind = kind }
            return
        }
        self.kind = kind ?? PunchLog.suggested
        showWeb = false
        openedPunch = false
        closeWhenDown = false
        vpnUp = Self.vpnIsUp
        isPresented = true
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    /// アプリ内ブラウザでページを開く。打刻画面が出ていなければ出す。
    func open(_ url: URL) {
        if !isPresented { start() }
        page = url
        if url == Settings.punchURL { openedPunch = true }
        showWeb = true
        request += 1
    }

    /// 打刻できなかったときに使う自己申告のページ
    var selfReportURL: URL { kind == .start ? Settings.selfReportStart : Settings.selfReportEnd }

    func connectVPN() {
        guard !Settings.vpnName.isEmpty else {
            message = String(localized: "設定で VPN の接続名を入力してください。")
            return
        }
        closeWhenDown = false
        // 接続では onsuccess も onerror も付けない。付けると Cisco は接続が終わる前に
        // このアプリへ戻してしまう。接続できたら利用者が自分で戻る。
        callCisco("connect", items: [("name", Settings.vpnName)])
    }

    /// VPN を切る。切れたのを確認したら打刻画面も閉じる。
    func disconnectVPN() {
        showWeb = false
        closeWhenDown = true
        callCisco("disconnect", items: [("onsuccess", "dakoku://vpn-ok"), ("onerror", "dakoku://vpn-error")])
    }

    func close() {
        isPresented = false
        showWeb = false
        closeWhenDown = false
        timer?.invalidate()
        timer = nil
    }

    /// Cisco アプリからの戻り。
    func handleCallback(_ url: URL) {
        tick()
        guard url.host == "vpn-error" else { return }
        // Cisco は切断できていてもエラーを返すことがある。少し待って、まだつながっているときだけ知らせる。
        Task {
            try? await Task.sleep(for: .seconds(3))
            tick()
            if vpnUp { message = String(localized: "VPN を切断できていないようです。Cisco アプリで状態を確認してください。") }
        }
    }

    func appBecameActive() {
        startPending()
        tick()
    }

    private func startPending() {
        guard let raw = Settings.pendingPunch else { return }
        start(kind: PunchTime.Kind(rawValue: raw))
    }

    private func tick() {
        vpnUp = Self.vpnIsUp
        if isPresented && closeWhenDown && !vpnUp { close() }
    }

    private func callCisco(_ action: String, items: [(String, String)]) {
        func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s }
        let query = items.map { "\($0.0)=\(enc($0.1))" }.joined(separator: "&")
        guard let url = URL(string: "anyconnect://\(action)?\(query)") else { return }
        UIApplication.shared.open(url) { [weak self] ok in
            guard !ok else { return }
            Task { @MainActor in
                self?.message = String(localized: "Cisco Secure Client を開けませんでした。インストールと「外部制御」の設定を確認してください。")
            }
        }
    }
}
