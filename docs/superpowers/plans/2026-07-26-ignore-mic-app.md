# `--ignore-mic-app` Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 指定した bundle ID のアプリによるマイク使用を、使用中判定から除外できるようにする。

**Architecture:** 判定の純粋関数を新設のライブラリターゲット `MiccamCheckCore` に切り出してテスト可能にする。Core Audio Process API を叩く `AudioProcessInspector` を実行ファイル側に追加し、`MicDetector` が既存のデバイス単位判定とプロセス単位の情報を突き合わせて最終判定を出す。無視リストが未指定なら判定は Process API に一切依存せず、現行と同一の振る舞いになる。

**Tech Stack:** Swift 5.9 / SwiftPM / CoreAudio / XCTest

## Global Constraints

- 対象はマイクのみ。カメラの判定・オプションには一切手を入れない
- 外部依存ライブラリを追加しない
- `Package.swift` の platforms は `.macOS(.v14)` のまま変更しない
- 無視リストが空のときの振る舞いは現行と完全に同一であること
- 判定に迷いが生じる場合は常に「使用中」の側に倒す (fail-safe)
- 既存の JSON 出力形式 `{"camera":<bool>,"mic":<bool>}` は変更しない
- コミットメッセージは日本語、本文末尾に `Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>` を付ける
- 仕様の正は `docs/superpowers/specs/2026-07-26-ignore-mic-app-design.md`

---

## File Structure

| ファイル | 責務 |
|---------|------|
| `Sources/MiccamCheckCore/MicUsage.swift` (新規) | `AudioProcess` 型と判定の純粋関数。CoreAudio に依存しない |
| `Sources/miccam-check/AudioProcessInspector.swift` (新規) | Core Audio Process API の薄いラッパ。列挙とリスナー登録 |
| `Sources/miccam-check/MicDetector.swift` (変更) | デバイス判定 + プロセス情報を突き合わせた最終判定 |
| `Sources/miccam-check/main.swift` (変更) | CLI パースと `--verbose` 出力 |
| `Tests/MiccamCheckCoreTests/MicUsageTests.swift` (新規) | 判定関数の単体テスト |
| `Package.swift` (変更) | ライブラリターゲットとテストターゲットの追加 |

`CameraDetector.swift` と `StateManager.swift` は変更しない。

---

### Task 1: 判定ロジックの純粋関数と Core ターゲット

実行ファイルターゲットのトップレベルコードはテストから import できないため、判定ロジックだけをライブラリターゲットに切り出す。CoreAudio に依存しない純粋な関数なので、これだけで判定の全分岐をテストできる。

**Files:**
- Create: `Sources/MiccamCheckCore/MicUsage.swift`
- Create: `Tests/MiccamCheckCoreTests/MicUsageTests.swift`
- Modify: `Package.swift`

**Interfaces:**
- Consumes: なし (最初のタスク)
- Produces:
  - `public struct AudioProcess: Equatable { let pid: pid_t; let bundleID: String?; init(pid: pid_t, bundleID: String?); func isIgnored(by: Set<String>) -> Bool }`
  - `public enum MicUsage { static func isActive(deviceRunning: Bool, inputProcesses: [AudioProcess]?, ignoredBundleIDs: Set<String>) -> Bool }`

- [ ] **Step 1: Package.swift にターゲットを追加**

`Package.swift` の内容を丸ごと以下に差し替える。

```swift
// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "miccam-check",
    platforms: [
        .macOS(.v14),
    ],
    targets: [
        .target(
            name: "MiccamCheckCore",
            path: "Sources/MiccamCheckCore"
        ),
        .executableTarget(
            name: "miccam-check",
            dependencies: ["MiccamCheckCore"],
            path: "Sources/miccam-check"
        ),
        .testTarget(
            name: "MiccamCheckCoreTests",
            dependencies: ["MiccamCheckCore"],
            path: "Tests/MiccamCheckCoreTests"
        ),
    ]
)
```

- [ ] **Step 2: 失敗するテストを書く**

`Tests/MiccamCheckCoreTests/MicUsageTests.swift` を新規作成する。

```swift
import XCTest

@testable import MiccamCheckCore

final class MicUsageTests: XCTestCase {
    private let ignored: Set<String> = ["screenpi.pe"]

    func testDeviceNotRunningIsInactive() {
        XCTAssertFalse(
            MicUsage.isActive(deviceRunning: false, inputProcesses: [], ignoredBundleIDs: ignored))
    }

    func testEmptyIgnoreListFollowsDeviceState() {
        XCTAssertTrue(
            MicUsage.isActive(deviceRunning: true, inputProcesses: [], ignoredBundleIDs: []))
    }

    func testAllProcessesIgnoredIsInactive() {
        let processes = [AudioProcess(pid: 1, bundleID: "screenpi.pe")]
        XCTAssertFalse(
            MicUsage.isActive(
                deviceRunning: true, inputProcesses: processes, ignoredBundleIDs: ignored))
    }

    func testUnignoredProcessIsActive() {
        let processes = [
            AudioProcess(pid: 1, bundleID: "screenpi.pe"),
            AudioProcess(pid: 2, bundleID: "com.example.conference"),
        ]
        XCTAssertTrue(
            MicUsage.isActive(
                deviceRunning: true, inputProcesses: processes, ignoredBundleIDs: ignored))
    }

    func testProcessWithoutBundleIDIsActive() {
        let processes = [AudioProcess(pid: 1, bundleID: nil)]
        XCTAssertTrue(
            MicUsage.isActive(
                deviceRunning: true, inputProcesses: processes, ignoredBundleIDs: ignored))
    }

    func testUnavailableProcessAPIFallsBackToActive() {
        XCTAssertTrue(
            MicUsage.isActive(
                deviceRunning: true, inputProcesses: nil, ignoredBundleIDs: ignored))
    }

    func testEmptyProcessListFallsBackToActive() {
        XCTAssertTrue(
            MicUsage.isActive(deviceRunning: true, inputProcesses: [], ignoredBundleIDs: ignored))
    }
}
```

- [ ] **Step 3: テストが失敗することを確認**

Run: `swift test`
Expected: FAIL。`Sources/MiccamCheckCore` がまだ空でビルドが通らないため、`no such module 'MiccamCheckCore'` またはターゲットのソースが見つからない旨のエラーになる。

- [ ] **Step 4: 最小の実装を書く**

`Sources/MiccamCheckCore/MicUsage.swift` を新規作成する。

```swift
import Foundation

/// マイク入力を行っているプロセス。
public struct AudioProcess: Equatable {
    public let pid: pid_t
    public let bundleID: String?

    public init(pid: pid_t, bundleID: String?) {
        self.pid = pid
        self.bundleID = bundleID
    }

    /// 無視リストに含まれるかどうか。
    /// bundle ID を取得できないプロセスは無視されない。
    public func isIgnored(by ignoredBundleIDs: Set<String>) -> Bool {
        guard let bundleID else { return false }
        return ignoredBundleIDs.contains(bundleID)
    }
}

public enum MicUsage {
    /// マイクが使用中かどうかを判定する。
    ///
    /// 判定に迷いが生じる場合は常に使用中の側に倒す。
    ///
    /// - Parameters:
    ///   - deviceRunning: いずれかの入力デバイスが running かどうか
    ///   - inputProcesses: マイク入力中のプロセス一覧。Process API が使えない場合は nil
    ///   - ignoredBundleIDs: 使用中判定から除外する bundle ID
    public static func isActive(
        deviceRunning: Bool,
        inputProcesses: [AudioProcess]?,
        ignoredBundleIDs: Set<String>
    ) -> Bool {
        guard deviceRunning else { return false }
        guard !ignoredBundleIDs.isEmpty else { return true }
        guard let inputProcesses, !inputProcesses.isEmpty else { return true }
        return inputProcesses.contains { !$0.isIgnored(by: ignoredBundleIDs) }
    }
}
```

- [ ] **Step 5: テストが通ることを確認**

Run: `swift test`
Expected: PASS。7 件のテストがすべて成功する。

- [ ] **Step 6: 既存のビルドが壊れていないことを確認**

Run: `swift build -c release`
Expected: 成功。`Compiling miccam-check` と `Compiling MiccamCheckCore` の両方が走る。

- [ ] **Step 7: コミット**

```bash
git add Package.swift Sources/MiccamCheckCore/MicUsage.swift Tests/MiccamCheckCoreTests/MicUsageTests.swift
git commit -m "$(cat <<'EOF'
マイク使用中判定の純粋関数を MiccamCheckCore に切り出す

無視リストを加味した判定ロジックをテスト可能にするため、CoreAudio に
依存しないライブラリターゲットを新設した。

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>
EOF
)"
```

---

### Task 2: AudioProcessInspector と `--verbose` へのアプリ表示

Core Audio Process API を叩くラッパを追加し、`--verbose` にマイク入力中のアプリを表示する。無視オプション自体はまだ入れない。ここまでで「どの bundle ID を無視すればよいか」を利用者が調べられる状態になる。

リスナー登録は Task 4 で追加する。このタスクでは列挙のみ。

**Files:**
- Create: `Sources/miccam-check/AudioProcessInspector.swift`
- Modify: `Sources/miccam-check/main.swift:136-147` (verbose 出力ブロック)

**Interfaces:**
- Consumes: `AudioProcess` (Task 1)
- Produces:
  - `final class AudioProcessInspector { var isAvailable: Bool { get }; func inputProcesses() -> [AudioProcess]? }`

- [ ] **Step 1: AudioProcessInspector を実装**

`Sources/miccam-check/AudioProcessInspector.swift` を新規作成する。

`kAudioHardwarePropertyProcessObjectList` 系の API は macOS 14.2 以降でのみ動作するが、定数に availability 注釈が付いていないため deployment target 14.0 のままコンパイルできる。使えない環境では API がエラーを返すので、`isAvailable` と `nil` 返却で扱う。

```swift
import CoreAudio
import Foundation
import MiccamCheckCore

/// Core Audio Process API (macOS 14.2+) でマイク入力中のプロセスを列挙する。
final class AudioProcessInspector {
    /// Process API がこの環境で利用できるか。
    var isAvailable: Bool {
        getProcessObjectIDs() != nil
    }

    /// マイク入力中のプロセス一覧。API が利用できない場合は nil。
    func inputProcesses() -> [AudioProcess]? {
        guard let processIDs = getProcessObjectIDs() else { return nil }
        return processIDs.compactMap { processID in
            guard isRunningInput(processID) else { return nil }
            return AudioProcess(pid: getPID(processID), bundleID: getBundleID(processID))
        }
    }

    // MARK: - CoreAudio Helpers

    private func getProcessObjectIDs() -> [AudioObjectID]? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        let status = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0, nil,
            &dataSize
        )
        guard status == noErr else { return nil }
        guard dataSize > 0 else { return [] }

        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.size
        var processIDs = [AudioObjectID](repeating: 0, count: count)

        let status2 = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0, nil,
            &dataSize,
            &processIDs
        )
        guard status2 == noErr else { return nil }

        return processIDs
    }

    private func isRunningInput(_ processID: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningInput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var isRunning: UInt32 = 0
        var dataSize = UInt32(MemoryLayout<UInt32>.size)

        let status = AudioObjectGetPropertyData(
            processID,
            &address,
            0, nil,
            &dataSize,
            &isRunning
        )
        guard status == noErr else { return false }

        return isRunning != 0
    }

    private func getPID(_ processID: AudioObjectID) -> pid_t {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var pid: pid_t = -1
        var dataSize = UInt32(MemoryLayout<pid_t>.size)

        let status = AudioObjectGetPropertyData(
            processID,
            &address,
            0, nil,
            &dataSize,
            &pid
        )
        guard status == noErr else { return -1 }

        return pid
    }

    private func getBundleID(_ processID: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyBundleID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize = UInt32(MemoryLayout<CFString>.size)
        var unmanagedBundleID: Unmanaged<CFString>?

        let status = AudioObjectGetPropertyData(
            processID,
            &address,
            0, nil,
            &dataSize,
            &unmanagedBundleID
        )
        guard status == noErr, let cfBundleID = unmanagedBundleID else { return nil }

        let bundleID = cfBundleID.takeUnretainedValue() as String
        return bundleID.isEmpty ? nil : bundleID
    }
}
```

- [ ] **Step 2: main.swift の verbose 出力にアプリ一覧を追加**

`Sources/miccam-check/main.swift` の 111 行目、`let micDetector = MicDetector()` の直後に inspector の生成を追加する。

```swift
let cameraDetector = CameraDetector()
let micDetector = MicDetector()
let processInspector = AudioProcessInspector()
```

続いて verbose 出力ブロック (`if isVerbose {` の中) の Mic 部分を以下に差し替える。Camera 部分は変更しない。

```swift
        print("Mic: \(micRunning ? "ON" : "off")")
        for device in micDevices {
            print("  - \(device.name): \(device.isRunning ? "IN USE" : "idle")")
        }
        if let processes = processInspector.inputProcesses(), !processes.isEmpty {
            print("  Apps using mic:")
            for process in processes {
                print("    - \(process.bundleID ?? "(unknown)") (pid \(process.pid))")
            }
        }
```

- [ ] **Step 3: ビルド**

Run: `swift build -c release`
Expected: 成功。

- [ ] **Step 4: 実機で動作確認**

Run: `.build/release/miccam-check --verbose`

Expected: 従来のデバイス一覧に加えて `Apps using mic:` セクションが出る。マイクを掴んでいる常駐アプリがあれば、その bundle ID と pid が表示される。

```
Mic: ON
  - ZOOM UAC-232: IN USE
  - MacBook Air Microphone: idle
  Apps using mic:
    - screenpi.pe (pid 57761)
```

マイクを掴んでいるアプリが 1 つもない環境では `Apps using mic:` ごと出ない。これは想定どおり。

- [ ] **Step 5: 無視リスト無しの挙動が変わっていないことを確認**

Run: `.build/release/miccam-check; echo "exit=$?"`

Expected: `{"camera":<bool>,"mic":<bool>}` が出力され、終了コードは従来どおり (どちらか使用中なら 1、どちらも未使用なら 0)。この時点では判定ロジックに手を入れていないので、値が変わっていたらどこかを壊している。

- [ ] **Step 6: コミット**

```bash
git add Sources/miccam-check/AudioProcessInspector.swift Sources/miccam-check/main.swift
git commit -m "$(cat <<'EOF'
--verbose にマイク入力中のアプリを表示する

Core Audio Process API のラッパを追加し、マイクを掴んでいるプロセスの
bundle ID と pid を表示するようにした。

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>
EOF
)"
```

---

### Task 3: `--ignore-mic-app` オプションとワンショット判定への統合

CLI オプションを追加し、`MicDetector` の判定に無視リストを効かせる。

**Files:**
- Modify: `Sources/miccam-check/MicDetector.swift:10-29` (init と `isAnyRunning`)
- Modify: `Sources/miccam-check/main.swift` (usage、オプションパース、detector 生成、verbose 出力)

**Interfaces:**
- Consumes: `MicUsage.isActive(deviceRunning:inputProcesses:ignoredBundleIDs:)` (Task 1)、`AudioProcessInspector.inputProcesses()` / `.isAvailable` (Task 2)、`AudioProcess.isIgnored(by:)` (Task 1)
- Produces: `MicDetector.init(ignoredBundleIDs:processInspector:)`

- [ ] **Step 1: MicDetector に無視リストを渡せるようにする**

`Sources/miccam-check/MicDetector.swift` の冒頭 (import 行) を以下に変更する。

```swift
import CoreAudio
import Foundation
import MiccamCheckCore
```

続いて `final class MicDetector {` の直後、`var onStateChange` の下にプロパティと初期化子を追加する。

```swift
final class MicDetector {
    var onStateChange: (() -> Void)?

    private let ignoredBundleIDs: Set<String>
    private let processInspector: AudioProcessInspector?

    private var listenedDevices: Set<AudioObjectID> = []
    private var systemListenerRegistered = false

    init(ignoredBundleIDs: Set<String> = [], processInspector: AudioProcessInspector? = nil) {
        self.ignoredBundleIDs = ignoredBundleIDs
        self.processInspector = processInspector
    }
```

- [ ] **Step 2: isAnyRunning を判定関数経由にする**

同ファイルの `isAnyRunning` を以下に差し替える。

無視リストが空のときは `processInspector` を参照しないため、Process API を一切叩かない。

```swift
    var isAnyRunning: Bool {
        let deviceRunning = getInputDeviceIDs().contains { isDeviceRunning($0) }
        guard !ignoredBundleIDs.isEmpty else { return deviceRunning }

        return MicUsage.isActive(
            deviceRunning: deviceRunning,
            inputProcesses: processInspector?.inputProcesses(),
            ignoredBundleIDs: ignoredBundleIDs
        )
    }
```

- [ ] **Step 3: CLI にオプションを追加**

`Sources/miccam-check/main.swift` の usage 文字列を以下に差し替える。

```swift
func printUsage() {
    let usage = """
        Usage: miccam-check [options]
               miccam-check watch [options]

        Oneshot mode (default):
          Check current camera/mic status and exit.
          --verbose    Show detailed device information

        Watch mode:
          Monitor status changes and execute commands.
          --on-activate <cmd>           Run when any device becomes active (all OFF → any ON)
          --on-deactivate <cmd>         Run when all devices become inactive (any ON → all OFF)
          --on-mic-activate <cmd>       Run when mic becomes active
          --on-mic-deactivate <cmd>     Run when mic becomes inactive
          --on-camera-activate <cmd>    Run when camera becomes active
          --on-camera-deactivate <cmd>  Run when camera becomes inactive

        Common options:
          --ignore-mic-app <bundle-id>  Exclude an app's mic usage from the result
                                        (repeatable; run --verbose to see bundle IDs)

        Exit codes (oneshot mode):
          0  Camera and mic are both inactive
          1  Camera or mic is active
          2  Error
        """
    fputs(usage, stderr)
}
```

- [ ] **Step 4: オプションのパースを追加**

`var callbacks = WatchCallbacks()` の直後に変数を追加する。

```swift
var callbacks = WatchCallbacks()
var ignoredMicApps: Set<String> = []
```

`while` ループの `switch` の中、`case "--verbose":` の直後に以下の case を追加する。

```swift
    case "--ignore-mic-app":
        i += 1
        guard i < remainingArgs.count else {
            fputs("Error: --ignore-mic-app requires an argument\n", stderr)
            exit(2)
        }
        ignoredMicApps.insert(remainingArgs[i])
```

- [ ] **Step 5: detector の生成に無視リストを渡す**

Task 2 で追加した detector 生成部分を以下に差し替える。

```swift
let cameraDetector = CameraDetector()
let processInspector = AudioProcessInspector()
let micDetector = MicDetector(
    ignoredBundleIDs: ignoredMicApps,
    processInspector: processInspector
)

if !ignoredMicApps.isEmpty && !processInspector.isAvailable {
    fputs(
        "Warning: Core Audio Process API is unavailable; --ignore-mic-app has no effect\n",
        stderr)
}
```

- [ ] **Step 6: verbose 出力に [ignored] マークを付ける**

Task 2 で追加した `Apps using mic:` のループを以下に差し替える。

```swift
        if let processes = processInspector.inputProcesses(), !processes.isEmpty {
            print("  Apps using mic:")
            for process in processes {
                let mark = process.isIgnored(by: ignoredMicApps) ? " [ignored]" : ""
                print("    - \(process.bundleID ?? "(unknown)") (pid \(process.pid))\(mark)")
            }
        }
```

- [ ] **Step 7: ビルドとテスト**

Run: `swift build -c release && swift test`
Expected: ビルド成功、テスト 7 件が PASS。

- [ ] **Step 8: 実機で動作確認**

まず `.build/release/miccam-check --verbose` を実行し、マイクを掴んでいるアプリの bundle ID を確認する。以下は screenpipe が掴んでいる場合の例で、実際に確認できた bundle ID に読み替えて実行する。

Run:
```bash
.build/release/miccam-check --verbose --ignore-mic-app screenpi.pe
echo "exit=$?"
```

Expected: デバイスは `IN USE` のままだが総合判定が `off` になり、対象アプリに `[ignored]` が付く。他にマイクを使っているアプリがなければ終了コードは 0 (カメラも未使用の場合)。

```
Mic: off
  - ZOOM UAC-232: IN USE
  - MacBook Air Microphone: idle
  Apps using mic:
    - screenpi.pe (pid 57761) [ignored]
exit=0
```

- [ ] **Step 9: 無視リスト無しで挙動が変わらないことを再確認**

Run: `.build/release/miccam-check --verbose; echo "exit=$?"`
Expected: `Mic: ON` に戻り、`[ignored]` は付かず、終了コードは 1。

- [ ] **Step 10: 存在しない bundle ID を渡しても壊れないことを確認**

Run: `.build/release/miccam-check --ignore-mic-app com.example.notrunning; echo "exit=$?"`
Expected: 無視リストが 1 件も一致しないので判定は通常どおり。マイク使用中なら `"mic":true` で終了コード 1。

- [ ] **Step 11: コミット**

```bash
git add Sources/miccam-check/MicDetector.swift Sources/miccam-check/main.swift
git commit -m "$(cat <<'EOF'
--ignore-mic-app オプションを追加する

指定した bundle ID のアプリによるマイク使用を判定から除外できるように
した。無視リストが空のときは Process API を参照せず、従来と同じ
デバイス単位の判定になる。

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>
EOF
)"
```

---

### Task 4: watch モードのプロセスリスナー

デバイスリスナーだけでは「無視対象アプリだけが使用中」から「他のアプリも使い始めた」への遷移を検知できない。デバイスの `IsRunningSomewhere` が真のまま動かないためイベントが発火しないので、プロセス側にもリスナーを張る。

**Files:**
- Modify: `Sources/miccam-check/AudioProcessInspector.swift` (リスナー登録を追加)
- Modify: `Sources/miccam-check/MicDetector.swift` (`startListening` から呼ぶ)

**Interfaces:**
- Consumes: `AudioProcessInspector` (Task 2)、`MicDetector.startListening()` (既存)
- Produces: `AudioProcessInspector.onStateChange: (() -> Void)?`、`AudioProcessInspector.startListening()`

- [ ] **Step 1: AudioProcessInspector にリスナーを追加**

`Sources/miccam-check/AudioProcessInspector.swift` のクラス冒頭にプロパティを追加する。

```swift
final class AudioProcessInspector {
    var onStateChange: (() -> Void)?

    private var listenedProcesses: Set<AudioObjectID> = []
    private var systemListenerRegistered = false

    /// Process API がこの環境で利用できるか。
    var isAvailable: Bool {
        getProcessObjectIDs() != nil
    }

    func startListening() {
        registerSystemListener()
        for processID in getProcessObjectIDs() ?? [] {
            registerProcessListener(processID)
        }
    }
```

続いてファイル末尾、クラスの閉じ括弧の直前に以下を追加する。

プロセスが消滅した際のリスナー解除は行わない。既存の `MicDetector` のデバイスリスナーと同じ方針で、対象オブジェクトが破棄されれば Core Audio 側で無効になる。ただしプロセスはデバイスより頻繁に生成消滅するため、長期運用で登録数が単調増加する。実運用で問題が出たら解除処理を追加する。

> **追記 (レビュー後に方針変更)**: 実機では process object が 39 個・ID が 83〜121 に密集しており、AudioObjectID の再利用が数秒単位で起きることを確認した。そのため「解除しない」方針は撤回し、`AudioObjectID` に PID を添えて追跡し、消えた ID・PID が変わった ID は `AudioObjectRemovePropertyListenerBlock` で明示的に解除する実装に変更した。実装は `Sources/miccam-check/AudioProcessInspector.swift` の `syncProcessListeners` を参照。

```swift
    // MARK: - Listeners

    private func registerProcessListener(_ processID: AudioObjectID) {
        guard !listenedProcesses.contains(processID) else { return }
        listenedProcesses.insert(processID)

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningInput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let status = AudioObjectAddPropertyListenerBlock(
            processID,
            &address,
            DispatchQueue.main
        ) { [weak self] _, _ in
            self?.onStateChange?()
        }

        if status != noErr {
            fputs("Warning: Failed to register mic process listener for \(processID)\n", stderr)
        }
    }

    private func registerSystemListener() {
        guard !systemListenerRegistered else { return }
        systemListenerRegistered = true

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main
        ) { [weak self] _, _ in
            guard let self else { return }
            for processID in self.getProcessObjectIDs() ?? [] {
                self.registerProcessListener(processID)
            }
            self.onStateChange?()
        }

        if status != noErr {
            fputs("Warning: Failed to register mic process list listener\n", stderr)
        }
    }
```

- [ ] **Step 2: MicDetector.startListening から呼ぶ**

`Sources/miccam-check/MicDetector.swift` の `startListening()` を以下に差し替える。

無視リストが空のときはプロセスリスナーを登録しない。判定に使わない以上、監視する必要もない。

```swift
    func startListening() {
        registerSystemListener()
        let deviceIDs = getInputDeviceIDs()
        for id in deviceIDs {
            registerDeviceListener(id)
        }

        guard !ignoredBundleIDs.isEmpty, let processInspector else { return }
        processInspector.onStateChange = { [weak self] in
            self?.onStateChange?()
        }
        processInspector.startListening()
    }
```

- [ ] **Step 3: ビルドとテスト**

Run: `swift build -c release && swift test`
Expected: ビルド成功、テスト 7 件が PASS。

- [ ] **Step 4: watch モードの遷移を実機で確認**

無視対象のアプリ (例では screenpipe) がマイクを掴んでいる状態で以下を実行する。

Run:
```bash
.build/release/miccam-check watch \
    --ignore-mic-app screenpi.pe \
    --on-mic-activate "echo MIC-ON" \
    --on-mic-deactivate "echo MIC-OFF"
```

Expected: 起動時に `Watching... (camera: off, mic: off)` と表示される。無視対象しか使っていないので mic は off。

この状態で別のアプリ (ボイスメモや任意のビデオ会議アプリ) でマイクを使い始めると、5 秒のデバウンス後に `MIC-ON` が出力される。そのアプリを止めると `MIC-OFF` が出力される。

確認できたら Ctrl-C で終了する。この遷移はデバイスリスナーだけでは検知できないため、ここが本タスクの肝になる。

- [ ] **Step 5: 無視リスト無しの watch が従来どおり動くことを確認**

Run:
```bash
.build/release/miccam-check watch \
    --on-mic-activate "echo MIC-ON" \
    --on-mic-deactivate "echo MIC-OFF"
```

Expected: 起動時に `mic: ON` (常駐アプリが掴んでいるため)。従来と同じ挙動。Ctrl-C で終了する。

- [ ] **Step 6: コミット**

```bash
git add Sources/miccam-check/AudioProcessInspector.swift Sources/miccam-check/MicDetector.swift
git commit -m "$(cat <<'EOF'
watch モードでプロセス単位の状態変化を検知する

無視対象だけが使用中の状態から他のアプリが使い始める遷移は、デバイスの
IsRunningSomewhere が変化しないため検知できなかった。プロセスリストと
各プロセスの IsRunningInput にリスナーを張って対応した。

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>
EOF
)"
```

---

### Task 5: ドキュメント更新

**Files:**
- Modify: `README.md`
- Modify: `DESIGN.md`

**Interfaces:**
- Consumes: Task 3 で確定した CLI 仕様、Task 2 で確定した `--verbose` 出力
- Produces: なし (最終タスク)

- [ ] **Step 1: README の verbose 出力例を差し替える**

`README.md` のワンショットモードの例を以下に差し替える。デバイス名は環境依存なので、実際に手元で出た内容に合わせてよい。

````markdown
```bash
$ miccam-check
{"camera":false,"mic":true}

$ miccam-check --verbose
Camera: off
  - MacBook Air Camera: idle
  - Logitech StreamCam: idle
Mic: ON
  - MacBook Air Microphone: idle
  - ZOOM UAC-232: IN USE
  Apps using mic:
    - screenpi.pe (pid 57761)
```
````

- [ ] **Step 2: README に `--ignore-mic-app` の節を追加**

`## SwitchBot 連携の例` の直前に以下の節を追加する。

````markdown
## 特定アプリのマイク使用を無視する

常駐録音アプリなどがマイクを掴んでいると、マイクは常に使用中と判定される。`--ignore-mic-app` に bundle ID を渡すと、そのアプリの使用を判定から除外できる。

```bash
miccam-check --ignore-mic-app screenpi.pe

miccam-check watch \
    --ignore-mic-app screenpi.pe \
    --on-activate "./samples/switchbot.sh on" \
    --on-deactivate "./samples/switchbot.sh off"
```

繰り返し指定でき、ワンショットモードと watch モードの両方で有効。bundle ID は `--verbose` の `Apps using mic:` に表示されるものをそのまま使う。

このオプションはマイクのみが対象。カメラには使用中のアプリを特定する公開 API が存在しないため対応していない。

macOS 14.2 以降が必要で、それ以前のバージョンでは警告を出したうえで通常の判定にフォールバックする。判定に迷いが生じた場合は常に「使用中」の側に倒すため、指定したアプリの使用が意図せず見逃されることはあっても、会議中に使用中でないと誤判定されることはない。
````

- [ ] **Step 3: README のコールバック一覧の後に注記を追加**

コールバック一覧の表の下、`コマンドは /bin/sh -c 経由で実行される。` の段落の後に以下を追加する。

```markdown
`--ignore-mic-app` は watch モードでも指定でき、コールバックの発火判定に反映される。
```

- [ ] **Step 4: DESIGN.md の API 節に追記**

`#### マイク: CoreAudio` の節 (`DESIGN.md:105-117`) の直後、`### アーキテクチャ（watch モード）` の見出しの前に以下を挿入する。

```markdown
#### マイクを使用中のプロセス: Core Audio Process API

macOS 14.2 で追加された `kAudioHardwarePropertyProcessObjectList` を使うと、オーディオを扱っているプロセスを列挙できる。各プロセスからは `kAudioProcessPropertyPID`、`kAudioProcessPropertyBundleID`、`kAudioProcessPropertyIsRunningInput` が取得でき、これによって「どのアプリがマイクを使っているか」が分かる。

`--ignore-mic-app` はこの API を使って実装している。デバイス単位の判定を置き換えるのではなく、無視リストが指定されたときだけ判定を補正する形にしてある。オプション未指定時の振る舞いと OS バージョン要件を変えないためである。

カメラ側には対応する公開 API が存在しない。
```

- [ ] **Step 5: スコープ外の記述を更新**

`DESIGN.md:25` 付近の「スコープ外」セクションに、カメラのアプリ特定を追記する。

```markdown
## スコープ外

- **画面共有の検出**: macOS が信頼性の高い検出 API を提供していないため対象外
- **カメラを使用中のアプリの特定**: CoreMediaIO に相当する公開 API がなく、ログ解析や private framework に頼ることになるため対象外
- GUI アプリケーション
```

- [ ] **Step 6: DESIGN.md のプロジェクト構成を更新**

`### プロジェクト構成` (`DESIGN.md:150`) のツリーを以下に差し替える。

````markdown
```
miccam-check/
├── DESIGN.md
├── Package.swift
├── Sources/
│   ├── MiccamCheckCore/
│   │   └── MicUsage.swift        # マイク使用中判定の純粋関数
│   └── miccam-check/
│       ├── main.swift            # エントリポイント、CLI 引数処理
│       ├── CameraDetector.swift  # CoreMediaIO によるカメラ検出 + リスナー
│       ├── MicDetector.swift     # CoreAudio によるマイク検出 + リスナー
│       ├── AudioProcessInspector.swift  # Core Audio Process API によるプロセス列挙 + リスナー
│       └── StateManager.swift    # 状態管理 + コールバック実行
├── Tests/
│   └── MiccamCheckCoreTests/
│       └── MicUsageTests.swift
├── Makefile
└── README.md
```
````

- [ ] **Step 7: ドキュメントの記述が実装と合っているか確認**

Run: `.build/release/miccam-check --help`
Expected: usage に `--ignore-mic-app <bundle-id>` が含まれ、README の説明と矛盾しない。

Run: `.build/release/miccam-check --verbose`
Expected: 出力の形が README に載せた例と一致する。

- [ ] **Step 8: コミット**

```bash
git add README.md DESIGN.md
git commit -m "$(cat <<'EOF'
--ignore-mic-app のドキュメントを追加する

README に使い方の節を、DESIGN.md に Core Audio Process API の説明と
カメラ側が対象外である理由を追記した。

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>
EOF
)"
```
