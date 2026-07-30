import Foundation
import MiccamCheckCore

/// 診断出力の書き出しと形式の切り替えを担う。
///
/// 形式をプロセス内で 1 つ持つ必要があるため共有インスタンスにしている。
/// 検出器 3 つと StateManager にロガーを注入して回すより変更が小さく、
/// Process API の警告がモード分岐の前にあるという main.swift の構造にも手を入れずに済む。
final class EventLogger {
    enum Format {
        /// 1 行 1 JSON。watch モード用。
        case jsonl
        /// 人間向けのテキスト。ワンショットモード用。
        case text
    }

    static let shared = EventLogger()

    private var format: Format = .text

    /// ログのタイムスタンプ用。ログを読むのは手元の人間なので UTC ではなくローカル時刻で出す。
    /// オフセット付きの ISO 8601 なので、どのタイムゾーンで記録されたかは残る。
    private static let timestampFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        return formatter
    }()

    private init() {}

    /// 出力形式を決める。引数解析の直後に 1 回だけ呼ぶ。
    func configure(format: Format) {
        self.format = format
    }

    /// watch モードの開始。
    func watchStart(camera: Bool, mic: Bool, ignoredBundleIDs: Set<String>) {
        emit(
            WatchStartEvent(
                ts: now(), camera: camera, mic: mic, ignoredBundleIDs: ignoredBundleIDs),
            kind: "watch_start")
    }

    /// 状態変化。
    func stateChange(camera: DeviceChange, mic: MicChange) {
        emit(StateChangeEvent(ts: now(), camera: camera, mic: mic), kind: "state_change")
    }

    /// コールバックの実行結果。
    func callback(
        trigger: CallbackTrigger, command: String, status: Int32?, output: String, error: String?
    ) {
        emit(
            CallbackEvent(
                ts: now(), trigger: trigger, command: command,
                status: status, output: output, error: error),
            kind: "callback")
    }

    /// 動作は継続するが記録しておきたい事象。
    ///
    /// message には先頭の `Warning: ` を含めない。text 形式のときにここで付ける。
    func warning(_ message: String) {
        guard format == .jsonl else {
            fputs("Warning: \(message)\n", stderr)
            return
        }
        emit(WarningEvent(ts: now(), message: message), kind: "warning")
    }

    private func now() -> String {
        Self.timestampFormatter.string(from: Date())
    }

    /// watch_start / state_change / callback は watch モードでしか発生しないため、
    /// text 形式でこれらを出す経路は存在しない。よってここでは形式を見ない。
    private func emit(_ event: some LogEvent, kind: String) {
        do {
            fputs(try event.rendered() + "\n", stderr)
        } catch {
            // イベントを黙って落とすより、1 行だけ JSON でなくなるほうがまし。
            fputs("Error: Failed to encode \(kind) event: \(error)\n", stderr)
        }
    }
}
