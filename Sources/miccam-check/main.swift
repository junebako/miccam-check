import Foundation

// MARK: - CLI Argument Parsing

let args = Array(CommandLine.arguments.dropFirst())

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

// Parse mode
var isWatchMode = false
var isVerbose = false
var remainingArgs = args

if let firstArg = remainingArgs.first {
    if firstArg == "watch" {
        isWatchMode = true
        remainingArgs.removeFirst()
    } else if firstArg == "--help" || firstArg == "-h" {
        printUsage()
        exit(0)
    }
}

// Parse options
var callbacks = WatchCallbacks()
var ignoredMicApps: Set<String> = []
var i = 0
while i < remainingArgs.count {
    let arg = remainingArgs[i]
    switch arg {
    case "--verbose":
        isVerbose = true
    case "--ignore-mic-app":
        i += 1
        guard i < remainingArgs.count else {
            fputs("Error: --ignore-mic-app requires an argument\n", stderr)
            exit(2)
        }
        let bundleID = remainingArgs[i].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bundleID.isEmpty else {
            fputs("Error: --ignore-mic-app requires a non-empty bundle ID\n", stderr)
            exit(2)
        }
        ignoredMicApps.insert(bundleID)
    case "--on-activate":
        i += 1
        guard i < remainingArgs.count else {
            fputs("Error: --on-activate requires an argument\n", stderr)
            exit(2)
        }
        callbacks.onActivate = remainingArgs[i]
    case "--on-deactivate":
        i += 1
        guard i < remainingArgs.count else {
            fputs("Error: --on-deactivate requires an argument\n", stderr)
            exit(2)
        }
        callbacks.onDeactivate = remainingArgs[i]
    case "--on-mic-activate":
        i += 1
        guard i < remainingArgs.count else {
            fputs("Error: --on-mic-activate requires an argument\n", stderr)
            exit(2)
        }
        callbacks.onMicActivate = remainingArgs[i]
    case "--on-mic-deactivate":
        i += 1
        guard i < remainingArgs.count else {
            fputs("Error: --on-mic-deactivate requires an argument\n", stderr)
            exit(2)
        }
        callbacks.onMicDeactivate = remainingArgs[i]
    case "--on-camera-activate":
        i += 1
        guard i < remainingArgs.count else {
            fputs("Error: --on-camera-activate requires an argument\n", stderr)
            exit(2)
        }
        callbacks.onCameraActivate = remainingArgs[i]
    case "--on-camera-deactivate":
        i += 1
        guard i < remainingArgs.count else {
            fputs("Error: --on-camera-deactivate requires an argument\n", stderr)
            exit(2)
        }
        callbacks.onCameraDeactivate = remainingArgs[i]
    case "--help", "-h":
        printUsage()
        exit(0)
    default:
        fputs("Error: Unknown option: \(arg)\n", stderr)
        printUsage()
        exit(2)
    }
    i += 1
}

// MARK: - Execution

// 形式は検出器を生成する前に決める。以降の警告はすべてこの形式で出る。
EventLogger.shared.configure(format: isWatchMode ? .jsonl : .text)

let cameraDetector = CameraDetector()
let processInspector = AudioProcessInspector()
let micDetector = MicDetector(
    ignoredBundleIDs: ignoredMicApps,
    processInspector: processInspector
)

if !ignoredMicApps.isEmpty && !processInspector.isAvailable {
    EventLogger.shared.warning(
        "Core Audio Process API is unavailable; --ignore-mic-app has no effect")
}

if isWatchMode {
    let stateManager = StateManager(
        cameraDetector: cameraDetector,
        micDetector: micDetector,
        callbacks: callbacks
    )
    stateManager.start()

    // Print initial state
    EventLogger.shared.watchStart(
        camera: cameraDetector.isAnyRunning,
        mic: micDetector.isAnyRunning,
        ignoredBundleIDs: ignoredMicApps
    )

    // Keep running via RunLoop
    withExtendedLifetime(stateManager) {
        RunLoop.current.run()
    }
} else {
    // Oneshot mode
    let cameraRunning = cameraDetector.isAnyRunning
    let micStatus = micDetector.currentStatus()
    let micRunning = micStatus.isRunning

    if isVerbose {
        let cameraDevices = cameraDetector.getDevices()
        let micDevices = micDetector.getDevices()

        print("Camera: \(cameraRunning ? "ON" : "off")")
        for device in cameraDevices {
            print("  - \(device.name): \(device.isRunning ? "IN USE" : "idle")")
        }
        print("Mic: \(micRunning ? "ON" : "off")")
        for device in micDevices {
            print("  - \(device.name): \(device.isRunning ? "IN USE" : "idle")")
        }
        // 無視リスト指定時は判定に使った一覧をそのまま使う。未指定時は判定が Process API を
        // 参照しないため、表示のためだけにここで取得する (ワンショットにリスナーはないので
        // inputProcesses() のスナップショット更新は影響しない)。
        let inputProcesses = micStatus.inputProcesses ?? processInspector.inputProcesses()
        if let processes = inputProcesses, !processes.isEmpty {
            print("  Apps using mic:")
            for process in processes {
                let mark = process.isIgnored(by: ignoredMicApps) ? " [ignored]" : ""
                print("    - \(process.bundleID ?? "(unknown)") (pid \(process.pid))\(mark)")
            }
        }
    } else {
        let json = "{\"camera\":\(cameraRunning),\"mic\":\(micRunning)}"
        print(json)
    }

    exit(cameraRunning || micRunning ? 1 : 0)
}
