# miccam-check 設計文書

macOS でカメラ・マイクの使用状態を監視し、状態変化時にコマンドを実行する Swift CLI ツール。

## 背景と動機

macOS はカメラやマイクが使用中のとき、メニューバーにインジケータ（緑・オレンジのドット）を表示する。しかし、この情報をプログラムから取得する公式な方法は一見すると提供されていない。

実は macOS の CoreMediaIO / CoreAudio API を使えば、ハードウェアレベルでデバイスの使用状態を直接取得でき、さらに**状態変化のリスナー**を登録できる。これにより、ポーリング不要のイベント駆動で「カメラ・マイクが使われ始めた／使われなくなった」を検知し、任意のアクションを実行できる。

### ユースケース例

- ビデオ会議中に「ON AIR」ライトを自動点灯（SwitchBot 等のスマートデバイス連携）
- マイク使用中にデスクトップの通知音をミュート
- カメラ ON/OFF を Slack のステータスに反映

## ゴール

- カメラ・マイクの使用状態を macOS 公式 API で**確実に**検出する
- 状態変化時に**任意のシェルコマンド**を実行できる
- OS アップデートに強い（ピクセル解析などの見た目に依存しない）

## スコープ外

- **画面共有の検出**: macOS が信頼性の高い検出 API を提供していないため対象外
- **カメラを使用中のアプリの特定**: CoreMediaIO に相当する公開 API がなく、ログ解析や private framework に頼ることになるため対象外
- GUI アプリケーション

## 使い方

### ワンショット: 今の状態を確認

```bash
$ miccam-check
{"camera":false,"mic":true}

$ miccam-check --verbose
Camera: off
  - MacBook Air Camera: idle
  - MacBook Air Desk View Camera: idle
Mic: ON
  - MacBook Air Microphone: IN USE
  Apps using mic:
    - com.apple.QuickTimePlayerX (pid 80577)
```

`Apps using mic:` は Core Audio Process API が利用できる環境でのみ表示される。

### 監視モード: 状態変化時にコマンドを実行

```bash
# カメラ・マイクをまとめて扱う
$ miccam-check watch \
    --on-activate "switchbot on" \
    --on-deactivate "switchbot off"

# マイク・カメラ別々にコールバックを設定
$ miccam-check watch \
    --on-mic-activate "echo mic on" \
    --on-mic-deactivate "echo mic off" \
    --on-camera-activate "echo cam on" \
    --on-camera-deactivate "echo cam off"

# 組み合わせもOK
$ miccam-check watch \
    --on-activate "switchbot on" \
    --on-deactivate "switchbot off" \
    --on-mic-activate "echo mic started"
```

**コールバックの種類:**

| オプション | トリガー |
|-----------|---------|
| `--on-activate` | 全 OFF → いずれか ON |
| `--on-deactivate` | いずれか ON → 全 OFF |
| `--on-mic-activate` | マイク OFF → ON |
| `--on-mic-deactivate` | マイク ON → OFF |
| `--on-camera-activate` | カメラ OFF → ON |
| `--on-camera-deactivate` | カメラ ON → OFF |

コマンドは `/bin/sh -c` 経由で実行される。まとめ系（`--on-activate`）と個別系（`--on-mic-activate` 等）は併用でき、該当するものがすべて発火する。

### 終了コード（ワンショットモード）

| コード | 意味 |
|--------|------|
| 0 | カメラもマイクも未使用 |
| 1 | カメラまたはマイクが使用中 |
| 2 | エラー |

## 技術設計

### 使用する API

#### カメラ: CoreMediaIO

```swift
CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere)
// → 任意のプロセスがカメラを使用中かどうかを Boolean で返す

CMIOObjectAddPropertyListenerBlock(...)
// → 状態変化時にコールバックを受け取る
```

- 内蔵カメラ、USB カメラを含む全カメラデバイスを検出
- カメラへのアクセス権限は不要（プロパティの読み取りのみ）

#### マイク: CoreAudio

```swift
kAudioDevicePropertyDeviceIsRunningSomewhere
// → 任意のプロセスがマイクを使用中かどうかを Boolean で返す

AudioObjectAddPropertyListenerBlock(...)
// → 状態変化時にコールバックを受け取る
```

- 内蔵マイク、USB マイク、Bluetooth マイクを含む全入力デバイスを検出
- `DeviceIsRunningSomewhere` は入力・出力を区別しないため、入力ストリームを持つデバイスのみにフィルタリングする必要がある

#### マイクを使用中のプロセス: Core Audio Process API

macOS 14.2 で追加された `kAudioHardwarePropertyProcessObjectList` を使うと、オーディオを扱っているプロセスを列挙できる。各プロセスからは `kAudioProcessPropertyPID`、`kAudioProcessPropertyBundleID`、`kAudioProcessPropertyIsRunningInput` が取得でき、これによって「どのアプリがマイクを使っているか」が分かる。

`--ignore-mic-app` はこの API を使って実装している。デバイス単位の判定を置き換えるのではなく、無視リストが指定されたときだけ判定を補正する形にしてある。オプション未指定時の振る舞いと OS バージョン要件を変えないためである。

補正の方針は「情報が得られない場合は使用中に倒す」。ただし「プロセス一覧を取得できて、そこに 1 つもいない」は情報が得られた結果なので、使用中とは見なさない。外部オーディオインターフェースが、どのアプリからも使われていないのにデバイスを running のまま保つことが実際にあり、これを使用中と扱うとライトが理由なく点きっぱなしになるためである。一覧を取得できなかった場合 (`nil`) だけがデバイス単位の判定に委ねられる。

カメラ側には対応する公開 API が存在しない。

### アーキテクチャ（watch モード）

```
┌─────────────────────────────────────────────┐
│  CoreMediaIO Property Listener              │
│  (カメラ状態変化イベント)                       │
├─────────────────────────────────────────────┤
│  CoreAudio Property Listener                │
│  (マイク状態変化イベント)                       │
└──────────────────┬──────────────────────────┘
                   │ 状態変化イベント
                   ▼
          ┌────────────────┐
          │  StateManager  │
          │                │
          │  mic:  OFF→ON  │──→ --on-mic-activate 実行
          │                │──→ (全体が OFF→ON なら) --on-activate も実行
          │  mic:  ON→OFF  │──→ --on-mic-deactivate 実行
          │                │──→ (全体が ON→OFF なら) --on-deactivate も実行
          │  cam も同様     │
          └────────────────┘
                   │
                   ▼
          ┌────────────────┐
          │  /bin/sh -c    │
          │  (ユーザー指定   │
          │   コマンド)      │
          └────────────────┘
```

ポーリングではなく、OS からのイベント通知をトリガーにする。RunLoop で待機。

watch モードの診断出力は stderr に JSONL (1 行 1 JSON オブジェクト) で書き出す。イベントは `watch_start` / `state_change` / `callback` / `warning` の 4 種類で、いずれも `ts` と `event` を先頭のキーに持つ。フィールドの詳細と運用例は README.md の「ログ形式」節を参照。

### プロジェクト構成

```
miccam-check/
├── DESIGN.md
├── Package.swift
├── Sources/
│   ├── MiccamCheckCore/
│   │   ├── MicUsage.swift        # マイク使用中判定の純粋関数
│   │   ├── JSONObject.swift      # キーの追加順に組み立てる JSON オブジェクト
│   │   └── LogEvent.swift        # watch モードのログイベントの定義
│   └── miccam-check/
│       ├── main.swift            # エントリポイント、CLI 引数処理
│       ├── CameraDetector.swift  # CoreMediaIO によるカメラ検出 + リスナー
│       ├── MicDetector.swift     # CoreAudio によるマイク検出 + リスナー
│       ├── AudioProcessInspector.swift  # Core Audio Process API によるプロセス列挙 + リスナー
│       ├── StateManager.swift    # 状態管理 + コールバック実行
│       └── EventLogger.swift     # 診断出力の書き出しと形式の切り替え
├── Tests/
│   └── MiccamCheckCoreTests/
│       ├── MicUsageTests.swift
│       └── LogEventTests.swift
├── Makefile
└── README.md
```

### ビルド

```bash
swift build -c release
# バイナリ: .build/release/miccam-check
```

ターゲット: macOS 14+ (Sonoma 以降), Apple Silicon

外部依存ライブラリ: なし（Foundation + CoreMediaIO + CoreAudio のみ）

## 運用

### launchd での自動起動

```xml
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.user.miccam-check</string>
    <key>ProgramArguments</key>
    <array>
        <string>/path/to/miccam-check</string>
        <string>watch</string>
        <string>--on-activate</string>
        <string>switchbot on</string>
        <string>--on-deactivate</string>
        <string>switchbot off</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>~/Library/Logs/miccam-check.jsonl</string>
    <key>StandardErrorPath</key>
    <string>~/Library/Logs/miccam-check.jsonl</string>
</dict>
</plist>
```

## パフォーマンス

- ワンショットモード: **200ms 以内**
- watch モード: イベント駆動のため CPU 使用率はほぼゼロ（ポーリングしない）

## リスクと対策

| リスク | 対策 |
|--------|------|
| CoreMediaIO/CoreAudio API の将来的な変更 | Apple 公式 API であり安定性は高い。仮に変更されても、検知・対応が容易 |
| Property Listener が発火しないケース | 起動時に一度状態を確認し、初期状態を正しくセットする |
| コールバックコマンドの実行失敗 | stderr にログ出力。プロセス自体は継続する |
| デバイスのホットプラグ（USB 接続/切断） | デバイスリスト変更の通知も監視し、新デバイスにリスナーを登録する |
