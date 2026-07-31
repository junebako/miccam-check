# watch モードのログを JSONL にする

## 背景

watch モードのログは現在、人間向けのテキストを行ごとに書き出している。

```
[2026-07-31T07:23:21+09:00] camera: off→ON, mic: off→ON
  mic active: ZOOM UAC-232
  mic apps: com.apple.replayd [ignored], screenpi.pe [ignored], com.apple.QuickTimePlayerX
  camera active: Logitech StreamCam
SwitchBot: on
```

この形式には 2 つの問題がある。

1. **行頭がタイムスタンプでない行がある。** 詳細行はインデントで従属を表しており、単独の行としては時刻を持たない。ログを `grep` したときに、その行がいつのものか分からない。
2. **`SwitchBot: on` は miccam-check の出力ではない。** callback として起動した `samples/switchbot.sh` の stderr が、ファイルディスクリプタを継承してそのまま同じログファイルに流れ込んでいる。miccam-check はこのストリームに一切触れていないため、現状の設計のままでは行頭を揃えようがない。

また、`mic apps` の `[ignored]` のように、元々「リスト」「フラグ」である情報をテキストに平坦化している。ログを後から掘るときにパースが必要になる。

## 方針

watch モードの診断出力を JSONL (1 行 1 JSON オブジェクト) にする。

イベントは 1 日に数回しか発生しないため、JSONL にしても量で溢れることはない。人間向けの見た目が必要なときは `jq -r` で復元できるが、テキストから構造を復元することはできない。行頭タイムスタンプの問題も構造上なくなる。

## 適用範囲

**watch モードの診断出力のみ。** ワンショットモードは変更しない。

ワンショットモードの stdout はログではなくプログラムの出力そのもの (`{"camera":false,"mic":true}` および `--verbose` のテキスト) であり、性質が異なる。引数解析エラーも端末に出る CLI のエラーであってログイベントではないため、現状のテキストのまま残す。

## イベントカタログ

すべてのイベントは `ts` と `event` をこの順で先頭に持つ。

- `ts`: ISO 8601、ローカルタイムゾーンのオフセット付き (例: `2026-07-31T07:23:21+09:00`)
- `event`: イベント種別の文字列

### `watch_start`

watch モードの開始時に 1 回。現在の `Watching... (camera: off, mic: off)` を置き換える。

```json
{"ts":"2026-07-31T07:23:20+09:00","event":"watch_start","camera":false,"mic":false,"ignored_bundle_ids":["com.apple.replayd","screenpi.pe"]}
```

| フィールド | 型 | 内容 |
|---|---|---|
| `camera` | Bool | 起動時点のカメラ使用状態 |
| `mic` | Bool | 起動時点のマイク使用状態 (無視リスト適用後の判定) |
| `ignored_bundle_ids` | [String] | `--ignore-mic-app` で指定された bundle ID。未指定なら空配列 |

`ignored_bundle_ids` の元データは `Set` で順序を持たないため、ソートして出力する。ログの差分を取ったときに順序で揺れないようにする。

### `state_change`

状態が変化したとき。デバウンス (5 秒) を通過した後の 1 回。

```json
{"ts":"2026-07-31T07:23:21+09:00","event":"state_change","camera":{"from":false,"to":true,"devices":["Logitech StreamCam"]},"mic":{"from":false,"to":true,"devices":["ZOOM UAC-232"],"apps":[{"bundle_id":"com.apple.replayd","pid":493,"ignored":true},{"bundle_id":"screenpi.pe","pid":642,"ignored":true},{"bundle_id":"com.apple.QuickTimePlayerX","pid":23871,"ignored":false}]}}
```

`camera` オブジェクト:

| フィールド | 型 | 内容 |
|---|---|---|
| `from` | Bool | 変化前の状態 |
| `to` | Bool | 変化後の状態 |
| `devices` | [String] | 現在使用中のデバイス名。使用中でなければ空配列 |

`mic` オブジェクトは `camera` の 3 つに加えて:

| フィールド | 型 | 内容 |
|---|---|---|
| `apps` | [App] または `null` | 判定に使ったマイク入力中のプロセス一覧 |

`App` オブジェクト:

| フィールド | 型 | 内容 |
|---|---|---|
| `bundle_id` | String または `null` | bundle ID。取得できなければ `null` |
| `pid` | Number | プロセス ID |
| `ignored` | Bool | 無視リストに一致したか |

現状との差分は 3 点:

- `devices` は状態が OFF のときも空配列として必ず出す。現状は ON のときだけ行が現れる
- `apps` に `pid` を含める。現状 watch のログには pid がなく、`--verbose` にしかない
- `bundle_id` が取得できない場合、現状の `(unknown)` ではなく `null` を出す

`apps` が `null` になるのは、無視リストが未指定で Process API を参照していない場合。「プロセスを調べた結果 0 件だった」(空配列) と「そもそも調べていない」(`null`) は意味が異なるので区別する。

### `callback`

callback コマンドを実行したとき。実行できた場合も、起動に失敗した場合も、このイベント 1 種類で表す。

```json
{"ts":"2026-07-31T07:23:21+09:00","event":"callback","trigger":"on_activate","command":"/Users/…/switchbot.sh on","status":0,"output":"SwitchBot: on"}
```

| フィールド | 型 | 内容 |
|---|---|---|
| `trigger` | String | `on_activate` / `on_deactivate` / `on_mic_activate` / `on_mic_deactivate` / `on_camera_activate` / `on_camera_deactivate` |
| `command` | String | 実行したコマンド文字列 |
| `status` | Number または `null` | 終了ステータス。プロセスを起動できなかった場合は `null` |
| `output` | String | 子プロセスの stdout と stderr を 1 本にまとめたもの。末尾の改行は落とす。出力がなければ空文字列 |
| `error` | String | 失敗理由。起動に成功した場合はキーごと出さない (`null` は出さない) |

`command` は plist にも `ps` にも現れる情報なので、ログに出しても新たな露出は生まない。どの callback が何を実行したかを追えるほうが価値が大きい。

現状の `Warning: Command exited with status N: <command>` は廃止する。`status` フィールドが同じ情報を持ち、`jq 'select(.event=="callback" and .status != 0)'` で拾えるため。

### `warning`

リスナー登録の失敗など、動作は継続するが記録しておきたい事象。

```json
{"ts":"2026-07-31T07:23:22+09:00","event":"warning","message":"Failed to register mic process listener for 172"}
```

| フィールド | 型 | 内容 |
|---|---|---|
| `message` | String | 現状のテキストから先頭の `Warning: ` を除いたもの |

対象は既存の 7 箇所:

- `AudioProcessInspector.swift:237` `:298`
- `CameraDetector.swift:149` `:177`
- `MicDetector.swift:213` `:241`
- `main.swift:136` (Process API 利用不可)

`warning` を JSON 化しないと、ファイル全体が valid JSONL でなくなり `jq` が途中で停止する。テキストのまま残す選択肢はない。

## コンポーネント

### `MiccamCheckCore/LogEvent.swift` (新規)

イベントの構造体と JSON エンコードを持つ。純粋な変換のみで副作用を持たないため、既存のテストターゲットからそのまま検証できる。

- 各イベントを `Encodable` な構造体として定義する
- `ts` と `event` を先頭のプロパティとして宣言する。`JSONEncoder` は合成された `Encodable` のキーをプロパティ宣言順で出力するため、これで並びが固定される
- キー名は `CodingKeys` で明示する。`keyEncodingStrategy = .convertToSnakeCase` は `ignoredBundleIDs` のような連続する大文字を期待どおりに変換しないため使わない
- エンコードは 1 行の JSON 文字列を返す関数として公開する (`outputFormatting` は指定せず、コンパクト出力のまま)

### `miccam-check/EventLogger.swift` (新規)

stderr への書き出しを担う薄い層。`LogEvent` のエンコード結果に改行を足して `fputs` する。

- 出力形式を `jsonl` / `text` の 2 値で保持する。`text` は現状の `Warning: ...` 形式そのままで、ワンショットモード用
- `text` 形式で扱うのは `warning` だけでよい。`watch_start` / `state_change` / `callback` は watch モードでしか発生しないため、`text` 形式ではこれらのイベントを出す経路が存在しない
- 形式は引数解析の直後、検出器を生成する前に 1 回だけ設定する。`isWatchMode` はこの時点で確定している
- `ts` の生成はここで行う。イベント構造体は `ts` を引数として受け取るため、テストでは固定値を渡せる
- `StateManager` が持っている `ISO8601DateFormatter` はここへ移す

形式を保持する都合上、プロセス内で共有されるインスタンスを 1 つ持つ。検出器 3 つと `StateManager` にロガーを注入して回すより変更が小さく、`main.swift:136` の警告がモード分岐の前にあるという現在の構造にも手を入れずに済む。

### 既存ファイルの変更

| ファイル | 変更 |
|---|---|
| `StateManager.swift` | `handleStateChange` のテキスト出力を `state_change` イベントに置き換え。`executeCommand` に `trigger` を渡し、`Pipe` で子プロセスの出力を捕捉して `callback` イベントを出す |
| `main.swift` | ロガーの形式設定を追加。`Watching...` を `watch_start` に置き換え。Process API 警告をロガー経由にする |
| `CameraDetector.swift` `MicDetector.swift` `AudioProcessInspector.swift` | `fputs` の警告をロガー経由にする |

## コールバック出力の取り込み

`executeCommand` に `Pipe` を追加し、子プロセスの stdout と stderr を 1 本にまとめて `output` に入れる。これにより `SwitchBot: on` が JSONL の中に収まり、ログファイルのすべての行が JSON になる。

トレードオフ: 子プロセスの出力はコマンド終了までバッファされる。現状は即座にログファイルへ流れる。`executeCommand` は同期実行なので、その間に他のログが書かれることはなく、順序の意味では差はない。

読み取りは子プロセスの終了で打ち切る。`readDataToEndOfFile` は「すべての書き手が閉じるまで」返るため、`cmd &` のようにバックグラウンドへ逃がされた孫プロセスがパイプを継承していると、子が終了しても返らない。孫が常駐プロセスなら watch 全体が永久に止まる。そこで読み取りを別キューへ逃がし、`waitUntilExit` で子の終了だけを待ってから、パイプに残っている分をノンブロッキングで拾って打ち切る。

このため、バックグラウンドに逃がされた孫プロセスが子の終了後に書く出力は `output` に入らない。コールバックの実行結果を記録するのが目的なので、それでよいとする。

出力が大きい場合にパイプのバッファが埋まってデッドロックしないよう、読み取りは子の実行中も並行して進める。

## 出力先

新しいファイル `~/Library/Logs/miccam-check.jsonl` に切り替え、既存の `~/Library/Logs/miccam-check.log` はそのまま凍結する。旧形式と JSONL が同じファイルに混ざると `jq` が使えなくなるため。

コードは stderr に書くまま変えず、launchd の plist の `StandardOutPath` / `StandardErrorPath` を差し替えることで実現する。`com.user.miccam-check.plist.example` も併せて更新する。

## エラーハンドリング

- **エンコード失敗**: 全フィールドが String / Bool / Number のみで構成されるため実際には起こらないが、`JSONEncoder` は throws するため握り潰さない。失敗した場合はイベント種別と失敗理由を `log_error` イベントとして stderr に出す。この 1 行だけは JSONObject を使わず手で組み立てる (エンコードに失敗している状況のため)。素のテキストを混ぜると `jq` がそこで止まる
- **callback の起動失敗**: `callback` イベントの `status` を `null` にし、`error` に理由を入れる。現状の `Error: Failed to execute command: ...` を置き換える
- **既存の fail-safe 方針は変えない**: 判定ロジックには一切手を入れない。本件はログの表現のみを変更する

## テスト

`Tests/MiccamCheckCoreTests/LogEventTests.swift` を追加し、各イベントのエンコード結果を検証する。

- `ts` と `event` が JSON の先頭 2 キーとして、この順で現れること
- `state_change` で `apps` が `null` の場合と、配列の場合を出し分けること
- `state_change` で状態が OFF のとき `devices` が空配列になること
- `bundle_id` が `nil` のとき `null` になること
- `callback` の `status` が `null` の場合と数値の場合
- `ignored_bundle_ids` がソートされること

`ts` は引数として渡すため、時刻に依存しない決定的なテストになる。

エンコード結果は文字列比較ではなく、`JSONSerialization` でパースし直して構造で検証する。ただしキー順の検証だけは文字列に対して行う。

## ドキュメント

- `README.md` の watch モードのログ例を JSONL に差し替える
- `tail -f ~/Library/Logs/miccam-check.jsonl | jq -r '...'` で人間向けの見た目に戻す例を添える
- ログファイル名の変更と、旧 `.log` を凍結する旨を書く
- 「画面収録を伴うアプリは 2 つ指定する必要がある」節のログ例も新形式に合わせる

## やらないこと

- `--log-format` による形式の切り替え。個人ツールとして 2 形式を維持するコストに見合わない
- ログのローテーション。イベントが 1 日数回である以上、当面必要にならない
- ワンショットモードの出力形式の変更
- 判定ロジックへの変更
