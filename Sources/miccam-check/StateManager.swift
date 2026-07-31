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

        do {
            try process.run()
            // waitUntilExit より先に読み切る。出力がパイプのバッファを超えると
            // 子プロセスが書き込みでブロックし、終了を待ち合って詰まるため。
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()

            EventLogger.shared.callback(
                trigger: trigger,
                command: command,
                status: process.terminationStatus,
                output: Self.trimmingTrailingNewlines(String(data: data, encoding: .utf8) ?? ""),
                error: nil
            )
        } catch {
            EventLogger.shared.callback(
                trigger: trigger,
                command: command,
                status: nil,
                output: "",
                error: "\(error)"
            )
        }
    }

    /// 末尾の改行だけを落とす。1 行出力のコマンドが空行を持つのを避ける。
    private static func trimmingTrailingNewlines(_ string: String) -> String {
        var result = string
        while result.hasSuffix("\n") || result.hasSuffix("\r") {
            result.removeLast()
        }
        return result
    }
}
