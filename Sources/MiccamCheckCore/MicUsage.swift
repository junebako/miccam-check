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
