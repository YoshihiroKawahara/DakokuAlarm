# 打刻アラーム（DakokuAlarm）

東大の就労管理システムへの打刻を忘れないための、自分用 iPhone アプリ（iOS 26 以降、SwiftUI）。

## 動き

- カレンダーの最初の予定の10分前と、最後の予定の30分後に、AlarmKit の全画面アラームを出す。
- アラームの「打刻する」で打刻画面を開く。手順は3つの別々のボタン: VPN に接続 → 打刻ページを開く → VPN を切断。自動では先へ進まない（Cisco の接続完了を待つ自動進行はうまくいかなかったので、利用者の判断でやめた）。
- VPN は Cisco Secure Client を `anyconnect://connect` / `anyconnect://disconnect` の URL スキームで呼ぶ。
- 打刻ページはアプリ内の WKWebView で開く。UTokyo アカウントの再ログインを減らすため、セッション Cookie をキーチェーンに退避して復元する。
- 「出勤」「退勤」などのボタンのクリックを検知すると、5秒後に VPN を切断する。
- 祝日（名前に「祝日」「holiday」を含むカレンダーの終日予定）、土日、題名に「出張」などを含む終日・8時間以上の予定がある日は鳴らさない。
- アラームの予約は、アプリを開いたとき・予定が変わったとき・バックグラウンド更新時に、7日先まで入れ直す。

## 構成

- `project.yml`: XcodeGen の定義。ファイルを増減したら `xcodegen` をやり直す。
- `Sources/Settings.swift`: 設定値と定数（打刻 URL、検知語、音の一覧）。
- `Sources/Planner.swift`: カレンダーからアラーム時刻を決める。
- `Sources/Alarms.swift`: AlarmKit の予約、アラームのボタン用インテント、バックグラウンド更新。
- `Sources/PunchFlow.swift`: 打刻画面の状態と Cisco アプリの呼び出し。
- `Sources/PunchWeb.swift`: WKWebView、Cookie の退避、打刻の検知。
- `Sources/Views.swift`: ホーム、設定、打刻画面。
- `Sources/Sounds/*.wav`: アラーム音。`python3 Tools/make_sounds.py` で作り直せる。

## 未確認のこと

- 打刻ページの実際のボタン表記（`punchKeywords` は仮）。
- Cookie の退避でログイン回数が実際に減るか。
- VPN 状態の表示（`PunchFlow.vpnIsUp`）が Cisco の接続を正しく拾うか。
- 合成したアラーム音の聴感。
- TestFlight へのアップロード。

## 書き方

- コメントと画面の文言は日本語。
- Swift 5 モード。
