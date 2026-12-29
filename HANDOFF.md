# 引き継ぎメモ（小役カウンター / SlotCounter）

最終更新：2026-12-29

このリポジトリを次に触る人（人間・AI どちらでも）向けのメモです。**作業を始める前に、このファイルと [CLAUDE.md](CLAUDE.md)（セキュリティのルール）を必ず読んでください。** 使い方の詳細は [README.md](README.md) にあります。

---

## 1. これは何か

パチスロ（主にジャグラー）の小役・ボーナスを数える iPhone アプリ。

- 置き場所：`D:\projects\active\slot-counter`（GitHub：`VaLoNIKI/slot-counter`、**公開リポジトリ**）
- 利用者は **Windows しか持っておらず Mac は使えない**。Xcode はローカルで使わない
- ビルドは GitHub Actions（macOS ランナー）で署名なしの `.ipa` を作り、利用者が Windows の **Sideloadly + 無料 Apple ID** で署名してインストールする
- iOS 18 以上（ビルドは Xcode 26 / iOS 26 SDK）

## 2. 開発の流れ（Mac なし）

1. コードを編集（XcodeGen の [project.yml](project.yml) が正。`.xcodeproj` はコミットしない）
2. **push の前に CLAUDE.md の確認（秘密情報・メールアドレス）をして、結果を利用者に報告してから push**
3. push すると 2 つのワークフローが走る
   - [build.yml](.github/workflows/build.yml)：`macos-26` で XcodeGen → 署名なしビルド → `Payload/` 形式の `SlotCounter.ipa` を Artifacts `SlotCounter-ipa` に上げる。ウィジェット拡張が入っているかも確認する
   - [secret-scan.yml](.github/workflows/secret-scan.yml)：gitleaks で全履歴を検査
4. ビルド結果の確認（Windows の bash から）
   ```bash
   gh run list --limit 2
   gh run view <run-id> --log | grep -E "error:|warning:|BUILD (SUCCEEDED|FAILED)"
   ```
   エラーが出たら直して push を繰り返す。**警告ゼロを維持している**
5. 利用者は次のコマンドで ipa を取り、Sideloadly で入れる
   ```bash
   gh run download <run-id> --repo VaLoNIKI/slot-counter --name SlotCounter-ipa --dir .\ipa
   ```
6. ipa の中身の確認は `unzip` して `Metadata.appintents/extract.actionsdata`（Intent の設定）や `Info.plist` を Python で読むと確実

**注意（開発の進め方）**
- 実機で試せるのは利用者だけ。**推測で作って実機テストを何往復もさせると疲れさせる**（実際に「ちゃんと検索してから作って」と言われた）。新しい仕組みは Apple のドキュメントや実例を調べてから作り、実機テストは 1 回で結論が出る形にする
- 返答・説明は日本語。専門用語には説明を添える

## 3. ファイル構成

```
project.yml                  XcodeGen 定義（アプリ本体 + ウィジェット拡張、iOS 18、Swift 5 モード）
AppIcon.icon/                iOS 26 の Liquid Glass アイコン（Icon Composer 形式を手書き。resources に入れないと反映されない）
App/                         アプリ本体だけに入るコード
  SlotCounterApp.swift       起動。AppDelegate と OrientationController（画面ごとの向き：通常は縦固定、動画モードだけ横も可）
  ContentView.swift          実戦画面（デザイン案 D：上の帯・設定推測・大きな4ボタン・取消）
  PlayOverlays.swift         重ねて出す画面（BIG/REG の重複選択、総回転数入力、音量用の MPVolumeView）
  MenuView.swift             メニュー（再生ボタン方式・音量ボタン・ライブアクティビティ・保存/リセット・ボーナス履歴・詳しい集計）
  VideoModeView.swift        動画を見ながら数える画面（アプリ内ブラウザ + 広告ブロック + ブックマーク + カウンター、横向き、大画面）
  VideoAdBlocker.swift       動画モード用の広告ブロック（WKContentRuleListStore + YouTube 広告スキップ/非表示 + 広告ポップアップ抑止）
  NowPlayingCounter.swift    ロック画面の再生ボタン方式と、音量ボタン/背面タップで数える仕組み
  SessionArchive.swift       実戦の保存（sessions.json）、PlayStats（集計）、FeatureAccess（将来の課金の入口）
  SessionViews.swift         履歴の一覧・詳細、スペック表
  SettingEstimator.swift     設定推測（ベイズ推定の簡易版）
  BonusViews.swift           集計の行、ボーナス履歴の行と編集、設定推測の表示
  Theme.swift                色と文字（落ち着いた配色。小役ごとの面・枠・文字色）
  LiveActivityController.swift  ライブアクティビティの開始・停止
  AppShortcuts.swift         ショートカットアプリ / Siri 用の登録
Shared/                      アプリとウィジェット拡張の両方に入るコード
  CounterModel.swift         カウントの保存と操作（唯一の保存先）
  CounterIntents.swift       小役ごとの +1 Intent と取消 Intent（LiveActivityIntent）
  JugglerSpec.swift          ジャグラー 9 機種のスペック表
  Role.swift                 小役・機種の定義、確率の文字列
  SlotCounterAttributes.swift ライブアクティビティの表示データ
Widget/                      ウィジェット拡張
  CounterLiveActivity.swift  ロック画面・Dynamic Island の表示とボタン
  CounterControls.swift      iOS 18 のコントロール（コントロールセンター等）
```

## 4. データ

- 保存先：`Application Support/counter.json`（`CounterStore`：選択中の機種 + 機種ごとの `CounterData`）
  - 保護レベル `completeFileProtectionUntilFirstUserAuthentication`（再起動後に一度ロック解除すればロック中も読み書き可）
  - 読めないとき（初回ロック解除前）は空で上書きしないよう書き込みを止める
  - `schemaVersion` あり。後から足した項目は全部 Optional（古いデータも読める）。旧形式・UserDefaults 保存からの引き継ぎ処理あり
- 実戦の履歴：`Application Support/sessions.json`
- **App Groups は使っていない**（無料 Apple ID + Sideloadly では付与されないため）。ウィジェット拡張からはアプリのデータを読めない。Intent は `LiveActivityIntent` にしてアプリのプロセスで実行させている

## 5. 機能と実機での確認状況

| 機能 | 状態 |
|---|---|
| 機種プリセット（汎用・ジャグラー・ハナハナ）、機種ごとの保存 | 動作確認済み |
| ジャグラーの台選択（現行 6 号機 9 機種。5 号機とアイム EX(6 号機) は除外）とスペック表 | 実装済み |
| ボーナス履歴（BIG/REG を押すと「単独・チェリー・判別不能」が重なって出る）、ハマり、データカウンター連動の G 数 | 動作確認済み |
| 設定推測（BIG・REG・単独/重複・ぶどう・チェリー） | 実装済み |
| 実戦の保存と履歴 | 実装済み |
| 実戦画面の GUI（案 D、落ち着いた配色） | 利用者が気に入っている |
| **ロック中に数える：再生ボタン方式**（無音の音声を流し、ロック画面の ⏮ ⏯ ⏭ で数える） | **実機で成功**（「めちゃいい」） |
| **背面タップ・音量ボタンで数える**（再生ボタン方式の間、音量の変化を受け取る） | **実機で成功**。画面消灯中も動く |
| 音量はユーザーの元の音量に戻す。アプリ前面の音量ボタンは調整扱い | 実機で直ったことを確認 |
| **動画を見ながら数える**（アプリ内ブラウザ + 広告ブロック ON/OFF + ブックマーク + G 数入力 + カウンター、分割/重ねる、横向き） | 実装済み（広告ブロック・ブックマーク追加） |
| **大画面で数える**（サイトの全画面要求を横取りしてページ内の動画を広げ、半透明ボタンを重ねる） | **実機で成功** |
| **設定推測・期待機械割・履歴書き出し**（帯タップで詳細直行、推定機械割/1000G期待差枚、ボーナス記録時のG数入力、CSV/JSON書き出し） | 実装済み |
| コントロール（コントロールセンター等）・ライブアクティビティのボタン・ショートカット | 解除中は動く。**ロック中は Face ID を求められる** |
| アプリアイコン（スラッシュ S：マット黒＋面取り紫 S＋アンバー一閃、2層 PNG） | 差し替え済み |

### 効かなかったこと（再挑戦しない）

- **ロック中のコントロール / ショートカット / ライブアクティビティのボタン**：実機で Face ID を求められる。`authenticationPolicy = .alwaysAllowed`、パラメータなしの Intent、`supportedModes = .background` を全部試したが変わらない
- **ウィジェット拡張の中で動く Intent**：App Groups がないとアプリとデータを共有できない（Sideloadly + 無料 Apple ID は App Groups を付与しないことが他プロジェクトの実機ログで確認されている）
- **音楽（Spotify 等）と同時に背面タップで数える**：本体の音量が一瞬上下して厄介、と利用者が判断して見送り

### 気をつけること

- 再生ボタン方式・背面タップは「無音の音声を流し続ける」仕組み。**App Store の審査基準 2.5.4 で禁止**されている。App Store に出す場合は外す必要がある
- 他のアプリで音を流すと再生ボタン方式は止まる（自動では戻らない）
- 動画モードの大画面はサイトの作りに依存する。うまく広がらないサイトがあり得る
- 無料 Apple ID は 7 日で署名が切れる

## 6. 保留中・次の候補

- 不要と言われて保留：ドット文字フォント（DotGothic16）の同梱、再生ボタン方式が止まったときの通知
- 以前出した候補：収支の記録、ハナハナの設定推測、データカウンターの写真読み取り
- 将来の課金：`FeatureAccess.isUnlocked` を StoreKit の購入状態に差し替える想定。App 内課金には有料の Developer Program と正式な配布が必要
- 友達へのシェア：保留中。選択肢は Sideloadly（無料）、有料登録 + Ad Hoc、有料登録 + TestFlight。GitHub Releases に置くなど外から見える範囲が変わる操作は事前に利用者の確認が必要

## 7. 参考（調べたこと）

- ジャグラーのスペック：ジャグラースペック一覧表と各機種の詳細ページ（smokefield.info）。チェリーの設定別の値はマイジャグラーⅥ/Ⅴ・ハッピーVⅢのみ。ミスター・ウルトラミラクルは公式値が見つからず未使用
- `LiveActivityIntent` はアプリのプロセスで実行される（Apple「Adding interactivity to widgets and Live Activities」）
- `supportedModes` は iOS 26 SDK が必要 → ビルドは macos-26 ランナー
- Icon Composer の `.icon` を XcodeGen で使うには `buildPhase: resources` と `ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon` が必要
- iOS 18 以降、`AVAudioSession.outputVolume` は裏の変化を反映しないことがあるので、`MPVolumeView` のスライダー値を優先して読んでいる
