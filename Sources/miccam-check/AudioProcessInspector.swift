import CoreAudio
import Foundation
import MiccamCheckCore

/// Core Audio Process API (macOS 14.2+) でマイク入力中のプロセスを列挙する。
final class AudioProcessInspector {
    var onStateChange: (() -> Void)?

    /// 登録済みの per-process リスナー。解除には登録時と同じ block が必要なので保持する。
    private struct ProcessListener {
        let pid: pid_t
        let block: AudioObjectPropertyListenerBlock
    }

    /// マイク入力中のプロセスの同一性。
    /// AudioObjectID は使い回されるため、PID と組にして区別する。
    private struct InputProcessKey: Hashable {
        let processID: AudioObjectID
        let pid: pid_t
    }

    private var processListeners: [AudioObjectID: ProcessListener] = [:]
    private var lastInputProcessKeys: Set<InputProcessKey> = []
    private var systemListenerRegistered = false

    /// Process API がこの環境で利用できるか。
    var isAvailable: Bool {
        getProcessObjectIDs() != nil
    }

    func startListening() {
        registerSystemListener()
        let processIDs = getProcessObjectIDs() ?? []
        syncProcessListeners(processIDs)
        lastInputProcessKeys = inputProcessKeys(processIDs)
    }

    /// マイク入力中のプロセス一覧。API が利用できない場合は nil。
    func inputProcesses() -> [AudioProcess]? {
        guard let processIDs = getProcessObjectIDs() else { return nil }

        var keys: Set<InputProcessKey> = []
        var processes: [AudioProcess] = []
        for processID in processIDs where isRunningInput(processID) {
            let pid = getPID(processID)
            keys.insert(InputProcessKey(processID: processID, pid: pid))
            processes.append(AudioProcess(pid: pid, bundleID: getBundleID(processID)))
        }

        // 観測結果をここでも記録しておく。プロセスリストリスナーはこの記録との差分で
        // 通知の要否を決めるため、判定のたびに最新化しておかないと、デバイスリスナー経由で
        // 検知した変化が記録に反映されず、その後の変化を差分なしと誤判定して取りこぼす。
        //
        // この記録は「最後に判定として確定した集合」を意味する。したがって呼び出し側は、
        // 戻り値を必ず判定に使うこと。表示など判定以外の目的でこのメソッドを呼ぶと、
        // その時点の観測が確定済みとして記録され、以後の変化が握り潰される。
        // (ワンショットの --verbose 表示はリスナーを持たないため影響しない)
        lastInputProcessKeys = keys
        return processes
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

        let capacity = Int(dataSize) / MemoryLayout<AudioObjectID>.size
        var processIDs = [AudioObjectID](repeating: 0, count: capacity)

        let status2 = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0, nil,
            &dataSize,
            &processIDs
        )
        guard status2 == noErr else { return nil }

        // 2 回の呼び出しの間にプロセスが消えると実際に書き込まれた件数は capacity より少なくなる。
        // 余った領域は 0 (kAudioObjectUnknown) のままなので、返された dataSize で切り詰める。
        let returnedCount = min(Int(dataSize) / MemoryLayout<AudioObjectID>.size, capacity)
        return Array(processIDs.prefix(returnedCount))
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

    /// マイク入力中のプロセス集合。
    private func inputProcessKeys(_ processIDs: [AudioObjectID]) -> Set<InputProcessKey> {
        var keys: Set<InputProcessKey> = []
        for processID in processIDs where isRunningInput(processID) {
            keys.insert(InputProcessKey(processID: processID, pid: getPID(processID)))
        }
        return keys
    }

    // MARK: - Listeners

    /// 現在のプロセス一覧に合わせて per-process リスナーを登録・解除する。
    ///
    /// AudioObjectID はプロセスの生存期間内でのみ有効で、実機では 30〜40 個の ID が
    /// 狭い範囲に密集するため再利用は日常的に起きる。ID だけを見て「登録済み」と判断すると、
    /// 消えたプロセスの ID を引き継いだ新しいプロセスにリスナーが張られず、
    /// 以降の IsRunningInput の変化を取りこぼす。そのため PID を添えて同一性を判断し、
    /// 消えた ID・PID が変わった ID は明示的に解除してから登録し直す。
    private func syncProcessListeners(_ currentProcessIDs: [AudioObjectID]) {
        var currentPIDs: [AudioObjectID: pid_t] = [:]
        for processID in currentProcessIDs {
            currentPIDs[processID] = getPID(processID)
        }

        for (processID, listener) in processListeners where currentPIDs[processID] != listener.pid {
            removeProcessListener(processID, listener)
        }
        for (processID, pid) in currentPIDs {
            registerProcessListener(processID, pid: pid)
        }
    }

    /// 個々のプロセスの入力開始・終了を検知するリスナーを登録する。
    ///
    /// 注意: macOS 26.5.2 での実測では、このリスナーは一度も発火しなかった。登録自体は
    /// noErr で通るが通知が届かない (IsRunningOutput / IsRunning / ワイルドカードスコープでも同じ)。
    /// 「無視対象アプリが掴んだまま別のアプリが入力を開始する」遷移が実際に検知できているのは、
    /// デバイスの IsRunningSomewhere が値の変わらないまま再通知を送ってくるおかげで、
    /// MicDetector 側のデバイスリスナーが拾っているためである。
    ///
    /// それでもこのリスナーを残しているのは、その再通知が文書化されていない挙動で、
    /// いつ変わってもおかしくないからである。14.2〜15.x で発火するかは未検証で、
    /// deployment target は 14.0 のまま。上のライフサイクル管理はこの保険を有界に保つためにある。
    private func registerProcessListener(_ processID: AudioObjectID, pid: pid_t) {
        guard processListeners[processID] == nil else { return }

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningInput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            self.lastInputProcessKeys = self.inputProcessKeys(self.getProcessObjectIDs() ?? [])
            self.onStateChange?()
        }

        let status = AudioObjectAddPropertyListenerBlock(
            processID,
            &address,
            DispatchQueue.main,
            block
        )
        guard status == noErr else {
            // プロセス一覧を取得してから登録するまでの間に対象が消えると失敗するが、
            // これはチャーン時に普通に起こる。長期稼働で stderr を埋めないよう、
            // 対象がまだ生きている場合だけ警告する。
            if getPID(processID) == pid {
                EventLogger.shared.warning("Failed to register mic process listener for \(processID)")
            }
            return
        }

        processListeners[processID] = ProcessListener(pid: pid, block: block)
    }

    private func removeProcessListener(_ processID: AudioObjectID, _ listener: ProcessListener) {
        processListeners.removeValue(forKey: processID)

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningInput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        // 解除できるのはプロセス消滅を検知したあとなので、対象オブジェクトが既に破棄されていて
        // エラーが返るのが通常。長期稼働で stderr を埋めても意味がないため status は見ない。
        _ = AudioObjectRemovePropertyListenerBlock(
            processID,
            &address,
            DispatchQueue.main,
            listener.block
        )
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
            self.syncProcessListeners(currentProcessIDs)

            // プロセス一覧には出力専用のクライアント (通知音、音を鳴らし始めたブラウザタブなど) も
            // 現れる。StateManager のデバウンスは cancel-and-reschedule 方式なので、無関係な出入りで
            // 毎回通知すると 5 秒以内の変化が続く限りコールバックが延期され続け、
            // ライトの点灯が遅れる。そこでマイク入力中のプロセス集合が実際に変化したときだけ通知する。
            // 判定は (デバイスが running か) × (無視リスト外の入力プロセスがあるか) で決まり、
            // 前者はデバイスリスナーが拾う。後者はこの集合そのものなので、集合が変わっていなければ
            // 判定も変わらない。記録は inputProcesses() でも更新しているため、
            // デバイスリスナー経由で検知した変化との間でズレは生じない。
            let currentKeys = self.inputProcessKeys(currentProcessIDs)
            guard currentKeys != self.lastInputProcessKeys else { return }
            self.lastInputProcessKeys = currentKeys
            self.onStateChange?()
        }

        if status != noErr {
            EventLogger.shared.warning("Failed to register mic process list listener")
        }
    }
}
