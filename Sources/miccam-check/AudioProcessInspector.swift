import CoreAudio
import Foundation
import MiccamCheckCore

/// Core Audio Process API (macOS 14.2+) でマイク入力中のプロセスを列挙する。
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

        // kAudioProcessPropertyBundleID は +1 で返る (ヘッダに
        // "The caller is responsible for releasing the returned CFObject" と明記されている)。
        let bundleID = cfBundleID.takeRetainedValue() as String
        return bundleID.isEmpty ? nil : bundleID
    }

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
            let currentProcessIDs = self.getProcessObjectIDs() ?? []
            // AudioObjectID は同一プロセスの生存期間内でのみ有効で、時間が経つと再利用されうる。
            // listenedProcesses に残ったままだと、破棄されたプロセスの ID を引き継いだ
            // 新しいプロセスが「登録済み」と誤認されてリスナー登録をスキップしてしまう
            // (このプロセスでの後続の IsRunningInput 変化を見逃す = off→ON の検出漏れ)。
            // そのため現在生存している ID 集合との積を取り、消えた ID を追跡対象から外す。
            // (per-process リスナーの明示的な解除は行わない方針は変えていない)
            self.listenedProcesses.formIntersection(currentProcessIDs)
            for processID in currentProcessIDs {
                self.registerProcessListener(processID)
            }
            self.onStateChange?()
        }

        if status != noErr {
            fputs("Warning: Failed to register mic process list listener\n", stderr)
        }
    }
}
