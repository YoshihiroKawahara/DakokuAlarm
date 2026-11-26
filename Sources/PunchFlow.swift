import SwiftUI
import UIKit

/// 打刻画面の進行管理。VPN 接続・打刻ページ・VPN 切断は、それぞれ別のボタンで行う。
/// 自動では先へ進まない。VPN の状態は表示用に1秒おきに確認するだけ。
@MainActor
final class PunchFlow: ObservableObject {
    @Published var isPresented = false
    @Published var showWeb = false
    @Published var vpnUp = false
    @Published var message: String?
    private var timer: Timer?
    private var closeWhenDown = false

    init() {
        NotificationCenter.default.addObserver(forName: .punchRequested, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.start() }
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

    /// 打刻画面を出す。
    func start() {
        Settings.pendingPunch = false
        guard !isPresented else { return }
        showWeb = false
        closeWhenDown = false
        vpnUp = Self.vpnIsUp
        isPresented = true
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func connectVPN() {
        guard !Settings.vpnName.isEmpty else {
            message = "設定で VPN の接続名を入力してください。"
            return
        }
        closeWhenDown = false
        callCisco("connect", items: [("name", Settings.vpnName)])
    }

    /// VPN を切る。切れたのを確認したら打刻画面も閉じる。
    func disconnectVPN() {
        showWeb = false
        closeWhenDown = true
        callCisco("disconnect", items: [])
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
        if url.host == "vpn-error" { message = "Cisco アプリがエラーを返しました。Cisco アプリで状態を確認してください。" }
        tick()
    }

    func appBecameActive() {
        if Settings.pendingPunch { start() }
        tick()
    }

    private func tick() {
        vpnUp = Self.vpnIsUp
        if isPresented && closeWhenDown && !vpnUp { close() }
    }

    private func callCisco(_ action: String, items: [(String, String)]) {
        func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s }
        let all = items + [("onsuccess", "dakoku://vpn-ok"), ("onerror", "dakoku://vpn-error")]
        let query = all.map { "\($0.0)=\(enc($0.1))" }.joined(separator: "&")
        guard let url = URL(string: "anyconnect://\(action)?\(query)") else { return }
        UIApplication.shared.open(url) { [weak self] ok in
            guard !ok else { return }
            Task { @MainActor in
                self?.message = "Cisco Secure Client を開けませんでした。インストールと「外部制御」の設定を確認してください。"
            }
        }
    }
}
