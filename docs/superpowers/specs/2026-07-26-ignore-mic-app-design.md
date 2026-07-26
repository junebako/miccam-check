# `--ignore-mic-app` 設計

特定のアプリケーションによるマイク使用を、使用中の判定から除外できるようにする。

## 背景

常駐録音アプリ (screenpipe など) がマイク入力を掴んでいると、マイクは常時「使用中」に張り付く。この状態では ON AIR ライト連携のような本命のユースケースが機能しない。

現在の `MicDetector` は `kAudioDevicePropertyDeviceIsRunningSomewhere` によるデバイス単位の判定しか持たず、「誰が使っているか」を区別できない。

macOS 14.2 以降の Core Audio Process API (`kAudioHardwarePropertyProcessObjectList` + `kAudioProcessPropertyIsRunningInput`) を使えば、マイク入力中のプロセスを PID / bundle ID 付きで列挙できる。これを判定に組み込む。

## スコープ

対象はマイクのみ。カメラには同等の公開 API が存在せず、ログ解析や private framework に頼ることになり、「OS アップデートに強い」という DESIGN.md のゴールと相容れないため対象外とする。

## CLI

`--ignore-mic-app <bundle-id>` を追加する。繰り返し指定でき、ワンショットモードと watch モードの両方で有効。

```bash
miccam-check --ignore-mic-app screenpi.pe --verbose

miccam-check watch \
    --ignore-mic-app screenpi.pe \
    --ignore-mic-app com.apple.replayd \
    --on-activate "./samples/switchbot.sh on" \
    --on-deactivate "./samples/switchbot.sh off"
```

マッチは bundle ID の完全一致とする。一意で安定しており、アプリ名の変更やパスの移動に影響されない。Electron アプリのヘルパープロセスは別の bundle ID を持つため、必要なら個別に指定する。

JSON 出力の形は変わらない。`mic` の値が無視適用後の結果になる。

## 判定ロジック

```
ignoredBundleIDs が空:
    isActive = デバイスが running

ignoredBundleIDs が空でない:
    isActive = デバイスが running
               && inputProcesses().contains { $0.bundleID ∉ ignoredBundleIDs }
```

無視リストが未指定なら判定は Process API に一切依存しない。この場合の振る舞いは現行と完全に同一で、macOS 14.0 / 14.1 でも動く。

## コンポーネント

新規に `Sources/miccam-check/AudioProcessInspector.swift` を追加する。

```swift
struct AudioProcess {
    let pid: pid_t
    let bundleID: String?
    let isRunningInput: Bool
}

final class AudioProcessInspector {
    var onStateChange: (() -> Void)?
    var isAvailable: Bool
    func inputProcesses() -> [AudioProcess]
    func startListening()
}
```

`inputProcesses()` は `kAudioHardwarePropertyProcessObjectList` を列挙し、`kAudioProcessPropertyIsRunningInput` が真のものだけを返す。

`MicDetector` は `ignoredBundleIDs: Set<String>` を受け取り、判定だけを変える。デバイスの列挙、デバイスリスナー、`--verbose` のデバイス一覧表示は現行のまま残す。

## watch モードのリスナー

デバイスリスナーだけでは取りこぼす遷移があると想定した。「screenpipe だけが使用中」から「Zoom も使い始めた」に変わっても、デバイスの `IsRunningSomewhere` は真のまま動かないためイベントが発火しない、という読みである。

無視リストが指定されているときは、`AudioProcessInspector` が以下の 2 系統のリスナーを登録する。

- `kAudioHardwarePropertyProcessObjectList` — プロセスの出入りを検知し、新規プロセスにリスナーを追加登録する
- 各 process object の `kAudioProcessPropertyIsRunningInput` — 個々のプロセスの入力開始・終了を検知する

これは `MicDetector` が既にデバイスに対して行っているパターン (システムリスナーで新デバイスを拾い、個別リスナーを追加登録する) と同じ構造で、ポーリングは発生しない。

### 実装後の実測による訂正

macOS 26.5.2 で検証したところ、上記の読みは 2 点で外れていた。

第一に、各 process object の `kAudioProcessPropertyIsRunningInput` リスナーは**一度も発火しなかった**。登録自体は `noErr` で通るが通知が届かない。`IsRunningOutput`、`IsRunning`、ワイルドカードスコープでも同じだった。

第二に、それでも当該の遷移は検知できている。デバイスの `IsRunningSomewhere` が、**値が真のまま変わらないにもかかわらず新しいクライアントの接続時に再通知を送ってくる**ためである。つまり実際に効いているのはデバイスリスナーのほうで、想定と逆になっていた。

per-process リスナーは残してある。この再通知の挙動は文書化されていない実装詳細であり、Apple の都合でいつ変わってもおかしくない。また 14.2〜15.x で発火するかは未検証で、パッケージの deployment target は 14.0 のままである。検証済みの 1 バージョンでの観測を根拠に、未検証の環境向けのコードを消すのは割に合わない。

なお、アプリが入力を停止してもプロセスが生き続ける場合は、どの経路からも通知が来ない (40 秒観測)。判定は「使用中」の側に留まるため fail-safe の向きではあるが、そのアプリを終了するまで使用中のままになる。

## `--verbose` 出力

使用中アプリのセクションを追加する。ここに出た bundle ID をそのまま `--ignore-mic-app` に渡せる。

この表示は無視リストの指定有無にかかわらず行う。`--verbose` は表示のためだけに Process API を参照するが、判定そのものは上記のロジックに従うため影響しない。Process API が利用できない環境では `Apps using mic:` のセクションごと省略する。

```
Mic: off
  - ZOOM UAC-232: IN USE
  - MacBook Air Microphone: idle
  Apps using mic:
    - screenpi.pe (pid 57761) [ignored]
```

デバイスが `IN USE` のまま総合判定が `off` になる状態は、`[ignored]` の表示によって意図どおりだと読み取れる。

## エラー処理

Process API の呼び出しが失敗した場合、または API が利用できない環境の場合は、stderr に警告を出したうえで**無視リストを適用せず従来のデバイス単位判定にフォールバック**する。

ON AIR ライトの用途では「消し忘れ」より「会議中に消える」ほうが実害が大きい。判定に迷いが生じたら使用中の側に倒す。

bundle ID を取得できないプロセスは無視リストのマッチ対象にならない。すなわち無視されず、使用中として扱われる。これも同じ理由による。

デバイスが running であるにもかかわらず入力中のプロセスが 1 つも取得できなかった場合も、使用中として扱う。プロセスリストに現れない利用を取りこぼしている可能性があり、ここでも使用中の側に倒す。

## テスト

現在テストターゲットが存在しないため、`Tests/miccam-checkTests/` を新設し、Package.swift に `.testTarget` を追加する。

単体テストの対象は判定の純粋関数部分に限定する。`[AudioProcess]` と無視リストを入力として、使用中か否かを返す関数を `MicDetector` から切り出してテストする。

- 無視リストが空 → 入力中プロセスの有無にかかわらずデバイス判定に従う
- 入力中プロセスがすべて無視リストに含まれる → 非使用中
- 無視リスト外のプロセスが 1 つでも入力中 → 使用中
- bundle ID が nil のプロセスが入力中 → 使用中

CoreAudio に依存する部分は実機で確認する。screenpipe が常時マイクを掴んでいるため、`--ignore-mic-app screenpi.pe` を付けた状態で `Mic: off` になること、および watch モードで別のアプリがマイクを使い始めたときにイベントが発火することを検証する。

## ドキュメント更新

- README.md — コールバック一覧の後ろに `--ignore-mic-app` の節を追加し、`--verbose` の出力例を差し替える
- DESIGN.md — 使用する API の節に Core Audio Process API を追記する
