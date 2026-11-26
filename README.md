# 打刻アラーム

カレンダーの最初の予定の10分前と、最後の予定の30分後に全画面アラームを出す。
「打刻する」を押すと Cisco Secure Client で VPN に接続し、就労管理システムの打刻ページをアプリ内で開く。
打刻ボタンを押したことを検知すると VPN を切断する。

## 必要なもの

- Xcode 26 の入った Mac、iOS 26 以降の iPhone
- iPhone に Cisco Secure Client（設定で「外部制御」を「有効」にする）

## ビルド

```bash
brew install xcodegen
```

```bash
xcodegen
```

```bash
open DakokuAlarm.xcodeproj
```

Xcode で Signing の Team を選び、iPhone をつないで実行する。

## 初回の設定

1. カレンダーとアラームの許可を出す。
2. 「Cisco アプリの接続名」に、Cisco Secure Client の接続一覧に出ている名前をそのまま入れる。
3. 「対象のカレンダー」で私用のカレンダーを外す。
4. 「今すぐ打刻する」で一連の流れを試す。

## 実機で確認して調整するところ

- 打刻の検知語: `Sources/Settings.swift` の `punchKeywords`。打刻ボタンの表記に合わせる。
- VPN から戻らない場合: 「接続できたので進む」で手動で進められる。
