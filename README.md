# miccam-check

macOS でカメラ・マイクの使用状態を監視し、状態変化時にコマンドを実行する CLI ツール。

CoreMediaIO / CoreAudio API を使ったイベント駆動で、ポーリングなし・CPU 使用率ほぼゼロで動作する。

## ユースケース

- ビデオ会議中に「ON AIR」ライトを自動点灯（SwitchBot 等）
- マイク使用中にデスクトップの通知音をミュート
- カメラ ON/OFF を Slack のステータスに反映

## 動作環境

- macOS 14 (Sonoma) 以降
- Apple Silicon / Intel
- 外部依存ライブラリなし

## インストール

```bash
git clone https://github.com/junebako/miccam-check.git
cd miccam-check
swift build -c release
```

バイナリは `.build/release/miccam-check` に生成される。

`/usr/local/bin` にインストールする場合：

```bash
make install
```

## 使い方

### ワンショットモード（デフォルト）

現在の状態を確認して終了する。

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
    - com.apple.QuickTimePlayerX (pid 23871)
```

#### 終了コード

| コード | 意味 |
|--------|------|
| 0 | カメラもマイクも未使用 |
| 1 | カメラまたはマイクが使用中 |
| 2 | エラー |

### Watch モード

状態変化を監視し、コマンドを実行する。

```bash
# カメラ・マイクをまとめて扱う
miccam-check watch \
    --on-activate "echo ON" \
    --on-deactivate "echo OFF"

# マイク・カメラを個別に扱う
miccam-check watch \
    --on-mic-activate "echo mic on" \
    --on-mic-deactivate "echo mic off" \
    --on-camera-activate "echo cam on" \
    --on-camera-deactivate "echo cam off"

# まとめ系と個別系の併用もOK
miccam-check watch \
    --on-activate "switchbot on" \
    --on-deactivate "switchbot off" \
    --on-mic-activate "echo mic started"
```

#### コールバック一覧

| オプション | トリガー |
|-----------|---------|
| `--on-activate` | 全 OFF → いずれか ON |
| `--on-deactivate` | いずれか ON → 全 OFF |
| `--on-mic-activate` | マイク OFF → ON |
| `--on-mic-deactivate` | マイク ON → OFF |
| `--on-camera-activate` | カメラ OFF → ON |
| `--on-camera-deactivate` | カメラ ON → OFF |

コマンドは `/bin/sh -c` 経由で実行される。まとめ系と個別系は併用でき、該当するものがすべて発火する。

`--ignore-mic-app` は watch モードでも指定でき、コールバックの発火判定に反映される。

#### ログ形式

watch モードの診断出力は JSONL (1 行 1 JSON オブジェクト) で stderr に出る。すべてのイベントが `ts` と `event` をこの順で先頭に持つ。

```
{"ts":"2026-07-31T07:23:20+09:00","event":"watch_start","camera":false,"mic":false,"ignored_bundle_ids":["com.apple.replayd","screenpi.pe"]}
{"ts":"2026-07-31T07:23:21+09:00","event":"state_change","camera":{"from":false,"to":true,"devices":["Logitech StreamCam"]},"mic":{"from":false,"to":true,"devices":["ZOOM UAC-232"],"apps":[{"bundle_id":"screenpi.pe","pid":642,"ignored":true},{"bundle_id":"com.example.conference","pid":871,"ignored":false}]}}
{"ts":"2026-07-31T07:23:21+09:00","event":"callback","trigger":"on_activate","command":"./samples/switchbot.sh on","status":0,"output":"SwitchBot: on"}
```

| `event` | 意味 |
|---------|------|
| `watch_start` | watch モードの開始。起動時点の状態と無視リスト |
| `state_change` | 状態変化。デバウンス通過後に 1 回 |
| `callback` | コールバックの実行結果。`status` は終了ステータス、`output` は子プロセスの stdout と stderr |
| `warning` | リスナー登録の失敗など。動作は継続する |
| `log_error` | ログイベントの組み立て自体に失敗したとき。通常は出ない |

`mic.apps` が配列になるのは、`--ignore-mic-app` を指定していて、かつ Process API でプロセス一覧を取得できたときだけ。`--ignore-mic-app` を指定していない (Process API を参照しない) ときと、指定していても取得に失敗した環境では `null` になる。どちらも「調べて 0 件」ではなく「分からない」を意味する。

`mic.devices` はデバイス単位の事実をそのまま出す。無視リストで全プロセスが弾かれた場合、`mic.to` が `false` でも `mic.devices` は非空になる (デバイスとしては動いているため)。

人間向けの見た目に戻すには `jq` を使う。

```bash
tail -f ~/Library/Logs/miccam-check.jsonl | jq -r '
  select(.event == "state_change")
  | "\(.ts) camera \(.camera.from)→\(.camera.to), mic \(.mic.from)→\(.mic.to)"
    + (if .mic.apps then "  [" + ([.mic.apps[] | .bundle_id + (if .ignored then " (ignored)" else "" end)] | join(", ")) + "]" else "" end)
'
```

コールバックが失敗した回だけを拾う:

```bash
jq -c 'select(.event == "callback" and .status != 0)' ~/Library/Logs/miccam-check.jsonl
```

コールバックの出力を読む (複数行の場合も `output` の `\n` がそのまま改行に戻る):

```bash
jq -r 'select(.event == "callback") | .output' ~/Library/Logs/miccam-check.jsonl
```

ワンショットモードの出力は JSONL ではない。`miccam-check` の stdout は従来どおり `{"camera":false,"mic":true}` の 1 行、`--verbose` は人間向けのテキストのまま。

## 特定アプリのマイク使用を無視する

常駐録音アプリなどがマイクを掴んでいると、マイクは常に使用中と判定される。`--ignore-mic-app` に bundle ID を渡すと、そのアプリの使用を判定から除外できる。

```bash
miccam-check --ignore-mic-app screenpi.pe

miccam-check watch \
    --ignore-mic-app screenpi.pe \
    --ignore-mic-app com.apple.replayd \
    --on-activate "./samples/switchbot.sh on" \
    --on-deactivate "./samples/switchbot.sh off"
```

繰り返し指定でき、ワンショットモードと watch モードの両方で有効。bundle ID は `--verbose` の `Apps using mic:` に表示されるものをそのまま使う。

### 画面収録を伴うアプリは 2 つ指定する必要がある

画面と音声を同時に記録するアプリは、自身のプロセスとは別に macOS の画面収録デーモン `com.apple.replayd` 経由でもマイクを掴む。アプリ本体の bundle ID だけを指定しても、replayd が残るため使用中と判定され続ける。

```
$ miccam-check --verbose --ignore-mic-app screenpi.pe
Mic: ON
  - ZOOM UAC-232: IN USE
  Apps using mic:
    - screenpi.pe (pid 642) [ignored]
    - com.apple.replayd (pid 493)
```

この場合は `--ignore-mic-app com.apple.replayd` も併せて指定する。

ただし replayd は特定のアプリ専用ではないため、macOS 標準の画面収録でマイクを録っている間も判定から外れることになる。ビデオ会議アプリは自身のプロセスでマイクを掴むので、会議の検出には影響しない。

どのアプリが掴んでいるかは `--verbose` で確認できるほか、watch モードでも状態が変化したタイミングでログに記録される。

```bash
jq -c 'select(.event == "state_change") | .mic.apps' ~/Library/Logs/miccam-check.jsonl
```

```
[{"bundle_id":"screenpi.pe","pid":642,"ignored":true},{"bundle_id":"com.apple.replayd","pid":493,"ignored":false}]
```

このオプションはマイクのみが対象。カメラには使用中のアプリを特定する公開 API が存在しないため対応していない。

macOS 14.2 以降が必要で、それ以前のバージョンでは警告を出したうえでデバイス単位の判定にフォールバックする。

### 誰も使っていないのにデバイスが running のとき

`--ignore-mic-app` を指定している間は、**プロセス一覧を取得できてそこに 1 つもプロセスがいなければ、デバイスが running でも使用中とは判定しない。**

外部オーディオインターフェースなどが、どのアプリからも使われていないのに `kAudioDevicePropertyDeviceIsRunningSomewhere` を true のまま保つことが実際にある。そのときデバイス単位の判定だけを見ると、ON AIR ライトが理由なく点きっぱなしになる。

```
$ miccam-check --verbose --ignore-mic-app screenpi.pe
Mic: off
  - ZOOM UAC-232: IN USE
```

デバイスは `IN USE` だが `Apps using mic:` が出ていない、という形で確認できる。

情報が得られない場合は従来どおり使用中の側に倒す。Process API を参照できなかったとき (macOS 14.2 未満、呼び出しの失敗) は `null` を返し、デバイス単位の判定に委ねる。「一覧が空」と「一覧を取れなかった」を区別しているのがこの挙動の要で、ログでも `mic.apps` の `[]` と `null` として現れる。

トレードオフとして、プロセス一覧に現れない形でのマイク使用は取りこぼす。無視リストを指定していないときは Process API を参照せずデバイス単位の判定だけを使うため、この可能性はない。

また、アプリがマイクの入力を停止してもプロセスが生き続けている場合、macOS からは状態変化の通知が届かない。たとえばビデオ会議を抜けてもアプリを終了せずに置いておくと、そのアプリを終了するまで使用中の判定が続く。判定は安全側 (使用中) に留まる挙動だが、ON AIR ライト連携では「消えない」ように見える。会議のあとにアプリを終了する運用でこれを避けられる。

## SwitchBot 連携の例

`samples/switchbot.sh` に SwitchBot API v1.1 を使った制御スクリプトのサンプルがある。

### セットアップ

```bash
# .env を作成して SwitchBot の認証情報を設定
cp .env.example .env
vi .env
```

```
SWITCHBOT_TOKEN=your_token_here
SWITCHBOT_SECRET=your_secret_here
SWITCHBOT_DEVICE_ID=your_device_id_here
```

### 実行

```bash
miccam-check watch \
    --on-activate "./samples/switchbot.sh on" \
    --on-deactivate "./samples/switchbot.sh off"
```

## launchd で自動起動

ログイン時に自動起動するには launchd を使う。

```bash
# テンプレートをコピーして編集
cp com.user.miccam-check.plist.example com.user.miccam-check.plist
vi com.user.miccam-check.plist  # パスを自分の環境に合わせて編集

# LaunchAgents に配置して起動
ln -s "$(pwd)/com.user.miccam-check.plist" ~/Library/LaunchAgents/
launchctl load ~/Library/LaunchAgents/com.user.miccam-check.plist
```

### 管理コマンド

```bash
# 停止
launchctl unload ~/Library/LaunchAgents/com.user.miccam-check.plist

# ログ確認
tail -f ~/Library/Logs/miccam-check.jsonl
```

ログは JSONL 形式で `~/Library/Logs/miccam-check.jsonl` に出る。以前のバージョンから移行する場合、旧形式のログが入った `miccam-check.log` とは別ファイルにすること。同じファイルに混ざると `jq` が途中で止まる。

すでにインストール済みなら、plist の出力先を書き換えてから読み込み直す。

```bash
# StandardOutPath / StandardErrorPath を miccam-check.jsonl に変更
vi ~/Library/LaunchAgents/com.user.miccam-check.plist
# (シンボリックリンクにしている場合はリンク先の実体を編集する)

# 一度取り外してから登録し直す
launchctl bootout gui/$(id -u)/com.user.miccam-check
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.user.miccam-check.plist
```

plist の変更は `launchctl kickstart -k` では反映されない。プロセスを再起動するだけで、登録済みのジョブ定義は読み直されないため。`bootout` してから `bootstrap` し直すこと。

## 技術的な仕組み

- **カメラ**: CoreMediaIO の `kCMIODevicePropertyDeviceIsRunningSomewhere` で検出
- **マイク**: CoreAudio の `kAudioDevicePropertyDeviceIsRunningSomewhere` で検出（入力ストリームを持つデバイスのみ）
- **イベント駆動**: Property Listener で OS からの通知を受け取る（ポーリングしない）
- **ホットプラグ対応**: USB デバイスの接続/切断も自動検知
- **デバウンス**: 一瞬のスパイクによる誤反応を防止（5秒）

詳細は [DESIGN.md](DESIGN.md) を参照。
