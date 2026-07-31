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
    /// 情報が得られない場合は使用中の側に倒す。ただし「プロセス一覧を取得できて、
    /// そこに誰もいない」は情報が得られた結果なので、使用中とは見なさない。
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
        // Process API を参照できなかった場合だけ、デバイス単位の判定に委ねる。
        guard let inputProcesses else { return true }
        // 一覧が空なら誰も入力していない。デバイスが running のまま残ることが
        // 実際にあるため (外部オーディオインターフェースなど)、ここで使用中に
        // 倒すとライトが理由なく点きっぱなしになる。
        return inputProcesses.contains { !$0.isIgnored(by: ignoredBundleIDs) }
    }
}
