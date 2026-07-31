import Foundation
import MiccamCheckCore

struct WatchCallbacks {
    var onActivate: String?
    var onDeactivate: String?
    var onMicActivate: String?
    var onMicDeactivate: String?
    var onCameraActivate: String?
    var onCameraDeactivate: String?
}

final class StateManager {
    private let callbacks: WatchCallbacks
    private let cameraDetector: CameraDetector
    private let micDetector: MicDetector

    private var lastCameraState: Bool
    private var lastMicState: Bool
    private var debounceWorkItem: DispatchWorkItem?
    private let debounceInterval: TimeInterval = 5.0

    init(cameraDetector: CameraDetector, micDetector: MicDetector, callbacks: WatchCallbacks) {
        self.cameraDetector = cameraDetector
        self.micDetector = micDetector
        self.callbacks = callbacks

        self.lastCameraState = cameraDetector.isAnyRunning
        self.lastMicState = micDetector.isAnyRunning

        cameraDetector.onStateChange = { [weak self] in
            self?.scheduleStateChange()
        }
        micDetector.onStateChange = { [weak self] in
            self?.scheduleStateChange()
        }
    }

    func start() {
        cameraDetector.startListening()
        micDetector.startListening()
    }

    private func scheduleStateChange() {
        debounceWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.handleStateChange()
        }
        debounceWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + debounceInterval, execute: workItem)
    }

    private func handleStateChange() {
        let newCameraState = cameraDetector.isAnyRunning
        let micStatus = micDetector.currentStatus()
        let newMicState = micStatus.isRunning

        let oldAnyActive = lastCameraState || lastMicState
        let newAnyActive = newCameraState || newMicState

        // 変化がなければ何もしない
        guard newCameraState != lastCameraState || newMicState != lastMicState else { return }

        // デバイス名は状態が OFF のときも空配列として出す。行ごと消えると、
        // 「使っていない」のか「取れなかった」のかがログから区別できない。
        let activeCameras = cameraDetector.getDevices().filter { $0.isRunning }.map { $0.name }
        let activeMics = micDetector.getDevices().filter { $0.isRunning }.map { $0.name }

        // 判定に使ったプロセス情報。無視リストが未指定なら Process API を参照して
        // いないため nil のままにして、null として出す。
        let apps = micStatus.inputProcesses.map { processes in
            processes.map { process in
                LogApp(
                    bundleID: process.bundleID,
                    pid: Int(process.pid),
                    ignored: process.isIgnored(by: micDetector.ignoredBundleIDs)
                )
            }
        }

        EventLogger.shared.stateChange(
            camera: DeviceChange(
                from: lastCameraState, to: newCameraState, devices: activeCameras),
            mic: MicChange(
                from: lastMicState, to: newMicState, devices: activeMics, apps: apps)
        )

        // Per-device callbacks
        if newCameraState != lastCameraState {
            if newCameraState {
                executeCommand(callbacks.onCameraActivate, trigger: .onCameraActivate)
            } else {
                executeCommand(callbacks.onCameraDeactivate, trigger: .onCameraDeactivate)
            }
        }

        if newMicState != lastMicState {
            if newMicState {
                executeCommand(callbacks.onMicActivate, trigger: .onMicActivate)
            } else {
                executeCommand(callbacks.onMicDeactivate, trigger: .onMicDeactivate)
            }
        }

        // Aggregate callbacks
        if newAnyActive != oldAnyActive {
            if newAnyActive {
                executeCommand(callbacks.onActivate, trigger: .onActivate)
            } else {
                executeCommand(callbacks.onDeactivate, trigger: .onDeactivate)
            }
        }

        lastCameraState = newCameraState
        lastMicState = newMicState
    }

    private func executeCommand(_ command: String?, trigger: CallbackTrigger) {
        guard let command, !command.isEmpty else { return }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]

        // 子プロセスの出力をログに取り込む。捕捉しないと、継承した
        // ファイルディスクリプタ経由で JSONL の途中に素のテキストが混ざる。
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        // Pipe の両端は自分で閉じる。Process が解放されないまま残るため、
        // FileHandle の closeOnDealloc に任せると watch が常駐するあいだ
        // ファイルディスクリプタが単調増加する (実測: 50 回で 50 本)。
        // 書き込み端は起動時に Process が閉じるが、閉じ済みへの close は
        // 何もしないので、起動に失敗した経路とまとめて両端を閉じる。
        defer {
            try? pipe.fileHandleForReading.close()
            try? pipe.fileHandleForWriting.close()
        }

        // 読み取りは別キューに逃がす。ここで readDataToEndOfFile を使うと
        // 「すべての書き手が閉じるまで」返らず、パイプを継承した孫プロセス
        // (`cmd &` で背後に残るもの) が生きているあいだ watch 全体が止まる。
        let reader = PipeOutputReader(handle: pipe.fileHandleForReading)

        do {
            try process.run()
        } catch {
            // 読み取りを止めてからでないとファイルディスクリプタを閉じられない。
            _ = reader.finish()
            EventLogger.shared.callback(
                trigger: trigger,
                command: command,
                status: nil,
                output: "",
                error: "\(error)"
            )
            return
        }

        // 待つのは子の終了だけ。孫プロセスが出力を握ったままでも先へ進む。
        process.waitUntilExit()
        let data = reader.finish()

        EventLogger.shared.callback(
            trigger: trigger,
            command: command,
            status: process.terminationStatus,
            // 不正なバイトが 1 つでも混ざると全体が nil になる
            // String(data:encoding:) は使わない。壊れた部分だけ U+FFFD にする。
            output: String(decoding: data, as: UTF8.self),
            error: nil
        )
    }
}

/// パイプの読み取り端を別キューで読み続け、任意の時点で打ち切れるようにする。
///
/// `readabilityHandler` ではなく `DispatchSourceRead` を使うのは、打ち切りを
/// 同期的に確定させるため。`readabilityHandler = nil` は実行中・実行待ちの
/// ハンドラを待たないので、取りこぼしと競合を排除できない。読み取り端は
/// ノンブロッキングにしてあり、どの `read` もブロックしない。
private final class PipeOutputReader {
    private let handle: FileHandle
    private let source: DispatchSourceRead
    /// キャンセルハンドラの完了、つまり「以後ハンドラが走らない」ことの合図。
    private let cancelled = DispatchSemaphore(value: 0)
    /// finish() までは読み取りキューだけが、finish() 以降は呼び出し側だけが触る。
    private var collected = Data()

    init(handle: FileHandle) {
        self.handle = handle

        let descriptor = handle.fileDescriptor
        let flags = fcntl(descriptor, F_GETFL)
        if flags != -1 {
            _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK)
        }

        let queue = DispatchQueue(label: "miccam-check.callback-output")
        source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler { [weak self] in self?.drain() }
        source.setCancelHandler { [weak self] in self?.cancelled.signal() }
        source.resume()
    }

    /// 読み取りを打ち切り、それまでに取れた出力を返す。
    ///
    /// 戻った時点でイベントハンドラは動いておらず、以後呼ばれることもない。
    /// そのあとで最後の一掃をするので、子の終了時にパイプへ残っていた分も拾える。
    func finish() -> Data {
        source.cancel()
        // キャンセルハンドラは、直列キュー上でイベントハンドラより後に必ず走る。
        // ここを抜けた時点で collected に触るのは自分だけになる。
        cancelled.wait()
        drain()
        return collected
    }

    /// いま読めるだけ読む。ノンブロッキングなので、書き手が残っていても待たない。
    private func drain() {
        let size = 16 * 1024
        var buffer = [UInt8](repeating: 0, count: size)
        while true {
            let count = buffer.withUnsafeMutableBytes {
                read(handle.fileDescriptor, $0.baseAddress, size)
            }
            if count > 0 {
                collected.append(contentsOf: buffer[0..<count])
                continue
            }
            if count < 0 && errno == EINTR {
                continue
            }
            // 0 は EOF、それ以外は EAGAIN などで、どちらも今は読めない。
            // EOF のあとも読み取りソースは発火し続けるため、ここで止める。
            if count == 0 {
                source.cancel()
            }
            return
        }
    }
}
