import CoreAudio
import Foundation
import MiccamCheckCore

struct MicDevice {
    let id: AudioObjectID
    let name: String
    let isRunning: Bool
}

final class MicDetector {
    var onStateChange: (() -> Void)?

    private let ignoredBundleIDs: Set<String>
    private let processInspector: AudioProcessInspector

    private var listenedDevices: Set<AudioObjectID> = []
    private var systemListenerRegistered = false

    init(ignoredBundleIDs: Set<String> = [], processInspector: AudioProcessInspector) {
        self.ignoredBundleIDs = ignoredBundleIDs
        self.processInspector = processInspector
    }

    func getDevices() -> [MicDevice] {
        let deviceIDs = getInputDeviceIDs()
        return deviceIDs.map { id in
            MicDevice(
                id: id,
                name: getDeviceName(id) ?? "Unknown Microphone",
                isRunning: isDeviceRunning(id)
            )
        }
    }

    var isAnyRunning: Bool {
        let deviceRunning = getInputDeviceIDs().contains { isDeviceRunning($0) }
        guard !ignoredBundleIDs.isEmpty else { return deviceRunning }

        return MicUsage.isActive(
            deviceRunning: deviceRunning,
            inputProcesses: processInspector.inputProcesses(),
            ignoredBundleIDs: ignoredBundleIDs
        )
    }

    func startListening() {
        registerSystemListener()
        let deviceIDs = getInputDeviceIDs()
        for id in deviceIDs {
            registerDeviceListener(id)
        }

        // 無視リストが空なら Process API には一切触れない (現行の振る舞いを保つ)。
        // API が使えない環境でも触れない (main.swift で警告済みなので二重に出さない)。
        guard !ignoredBundleIDs.isEmpty, processInspector.isAvailable else { return }
        processInspector.onStateChange = { [weak self] in
            self?.onStateChange?()
        }
        processInspector.startListening()
    }

    // MARK: - CoreAudio Helpers

    private func getAllAudioDeviceIDs() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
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
        guard status == noErr, dataSize > 0 else { return [] }

        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.size
        var deviceIDs = [AudioObjectID](repeating: 0, count: count)

        let status2 = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0, nil,
            &dataSize,
            &deviceIDs
        )
        guard status2 == noErr else { return [] }

        return deviceIDs
    }

    private func getInputDeviceIDs() -> [AudioObjectID] {
        getAllAudioDeviceIDs().filter { hasInputStreams($0) }
    }

    private func hasInputStreams(_ deviceID: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        let status = AudioObjectGetPropertyDataSize(
            deviceID,
            &address,
            0, nil,
            &dataSize
        )
        guard status == noErr else { return false }

        return dataSize > 0
    }

    private func isDeviceRunning(_ deviceID: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var isRunning: UInt32 = 0
        var dataSize = UInt32(MemoryLayout<UInt32>.size)

        let status = AudioObjectGetPropertyData(
            deviceID,
            &address,
            0, nil,
            &dataSize,
            &isRunning
        )
        guard status == noErr else { return false }

        return isRunning != 0
    }

    private func getDeviceName(_ deviceID: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize = UInt32(MemoryLayout<CFString>.size)
        var unmanagedName: Unmanaged<CFString>?

        let status = AudioObjectGetPropertyData(
            deviceID,
            &address,
            0, nil,
            &dataSize,
            &unmanagedName
        )
        guard status == noErr, let cfName = unmanagedName else { return nil }

        // kAudioObjectPropertyName は +1 で返る (ヘッダに
        // "The caller is responsible for releasing the returned CFObject" と明記されている)。
        return cfName.takeRetainedValue() as String
    }

    // MARK: - Listeners

    private func registerDeviceListener(_ deviceID: AudioObjectID) {
        guard !listenedDevices.contains(deviceID) else { return }
        listenedDevices.insert(deviceID)

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let status = AudioObjectAddPropertyListenerBlock(
            deviceID,
            &address,
            DispatchQueue.main
        ) { [weak self] _, _ in
            self?.onStateChange?()
        }

        if status != noErr {
            fputs("Warning: Failed to register mic listener for device \(deviceID)\n", stderr)
        }
    }

    private func registerSystemListener() {
        guard !systemListenerRegistered else { return }
        systemListenerRegistered = true

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main
        ) { [weak self] _, _ in
            guard let self else { return }
            let deviceIDs = self.getInputDeviceIDs()
            for id in deviceIDs {
                self.registerDeviceListener(id)
            }
            self.onStateChange?()
        }

        if status != noErr {
            fputs("Warning: Failed to register mic system listener\n", stderr)
        }
    }
}
