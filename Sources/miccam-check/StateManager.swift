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

    /// ログのタイムスタンプ用。ログを読むのは手元の人間なので UTC ではなくローカル時刻で出す。
    /// オフセット付きの ISO 8601 なので、どのタイムゾーンで記録されたかは残る。
    private static let timestampFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        return formatter
    }()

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

        let timestamp = Self.timestampFormatter.string(from: Date())
        fputs("[\(timestamp)] camera: \(lastCameraState ? "ON" : "off")→\(newCameraState ? "ON" : "off"), mic: \(lastMicState ? "ON" : "off")→\(newMicState ? "ON" : "off")\n", stderr)

        // アクティブなデバイスを詳細ログに出力
        if newMicState {
            let activeMics = micDetector.getDevices().filter { $0.isRunning }.map { $0.name }
            fputs("  mic active: \(activeMics.joined(separator: ", "))\n", stderr)

            // 判定に使ったプロセス情報がある場合のみ出す。無視リストが未指定なら
            // Process API を参照していないため nil になり、この行は出ない。
            if let processes = micStatus.inputProcesses, !processes.isEmpty {
                let apps = processes.map { process -> String in
                    let name = process.bundleID ?? "(unknown)"
                    let mark = process.isIgnored(by: micDetector.ignoredBundleIDs) ? " [ignored]" : ""
                    return "\(name)\(mark)"
                }
                fputs("  mic apps: \(apps.joined(separator: ", "))\n", stderr)
            }
        }
        if newCameraState {
            let activeCams = cameraDetector.getDevices().filter { $0.isRunning }.map { $0.name }
            fputs("  camera active: \(activeCams.joined(separator: ", "))\n", stderr)
        }

        // Per-device callbacks
        if newCameraState != lastCameraState {
            if newCameraState {
                executeCommand(callbacks.onCameraActivate)
            } else {
                executeCommand(callbacks.onCameraDeactivate)
            }
        }

        if newMicState != lastMicState {
            if newMicState {
                executeCommand(callbacks.onMicActivate)
            } else {
                executeCommand(callbacks.onMicDeactivate)
            }
        }

        // Aggregate callbacks
        if newAnyActive != oldAnyActive {
            if newAnyActive {
                executeCommand(callbacks.onActivate)
            } else {
                executeCommand(callbacks.onDeactivate)
            }
        }

        lastCameraState = newCameraState
        lastMicState = newMicState
    }

    private func executeCommand(_ command: String?) {
        guard let command, !command.isEmpty else { return }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]

        do {
            try process.run()
            process.waitUntilExit()
            if process.terminationStatus != 0 {
                fputs("Warning: Command exited with status \(process.terminationStatus): \(command)\n", stderr)
            }
        } catch {
            fputs("Error: Failed to execute command: \(command) (\(error))\n", stderr)
        }
    }
}
