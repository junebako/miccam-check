import Foundation

// watch モードのログに出すイベント。
//
// すべてのイベントは ts と event をこの順で先頭に持つ。キー順は JSONObject に
// 入れる順序がそのまま出る。

/// JSONL の 1 行として描画できるログイベント。
public protocol LogEvent {
    /// 1 行の JSON。改行は含まない。
    func rendered() throws -> String
}

/// マイク入力中のプロセス 1 件。
public struct LogApp: Equatable {
    public let bundleID: String?
    public let pid: Int
    public let ignored: Bool

    public init(bundleID: String?, pid: Int, ignored: Bool) {
        self.bundleID = bundleID
        self.pid = pid
        self.ignored = ignored
    }

    /// 入れ子に埋め込むための描画。
    func rendered() throws -> String {
        var object = JSONObject()
        // 取得できなかった bundle ID は null として出す。キーを消すと
        // 「取得できなかった」ことが読み手に伝わらない。
        try object.put("bundle_id", bundleID)
        try object.put("pid", pid)
        try object.put("ignored", ignored)
        return object.render()
    }
}

/// カメラの状態変化。
public struct DeviceChange {
    public let from: Bool
    public let to: Bool
    /// 現在使用中のデバイス名。使用中でなければ空配列。
    public let devices: [String]

    public init(from: Bool, to: Bool, devices: [String]) {
        self.from = from
        self.to = to
        self.devices = devices
    }

    func rendered() throws -> String {
        var object = JSONObject()
        try object.put("from", from)
        try object.put("to", to)
        try object.put("devices", devices)
        return object.render()
    }
}

/// マイクの状態変化。使用中プロセスの情報を持つ点だけ DeviceChange と異なる。
public struct MicChange {
    public let from: Bool
    public let to: Bool
    public let devices: [String]
    /// 判定に使ったマイク入力中のプロセス一覧。
    /// 無視リストが未指定で Process API を参照していない場合は nil。
    public let apps: [LogApp]?

    public init(from: Bool, to: Bool, devices: [String], apps: [LogApp]?) {
        self.from = from
        self.to = to
        self.devices = devices
        self.apps = apps
    }

    func rendered() throws -> String {
        var object = JSONObject()
        try object.put("from", from)
        try object.put("to", to)
        try object.put("devices", devices)
        // 「調べて 0 件」(空配列) と「そもそも調べていない」(null) は意味が違うので
        // キーを消さずに null を出す。
        if let apps {
            let items = try apps.map { try $0.rendered() }
            try object.put("apps", rendered: "[\(items.joined(separator: ","))]")
        } else {
            try object.putNull("apps")
        }
        return object.render()
    }
}

/// watch モードの開始。
public struct WatchStartEvent: LogEvent {
    public let ts: String
    public let camera: Bool
    public let mic: Bool
    public let ignoredBundleIDs: [String]

    public init(ts: String, camera: Bool, mic: Bool, ignoredBundleIDs: Set<String>) {
        self.ts = ts
        self.camera = camera
        self.mic = mic
        // Set は順序を持たない。ログの差分が順序で揺れないようにソートしておく。
        self.ignoredBundleIDs = ignoredBundleIDs.sorted()
    }

    public func rendered() throws -> String {
        var object = JSONObject()
        try object.put("ts", ts)
        try object.put("event", "watch_start")
        try object.put("camera", camera)
        try object.put("mic", mic)
        try object.put("ignored_bundle_ids", ignoredBundleIDs)
        return object.render()
    }
}

/// 状態変化。デバウンスを通過した後の 1 回。
public struct StateChangeEvent: LogEvent {
    public let ts: String
    public let camera: DeviceChange
    public let mic: MicChange

    public init(ts: String, camera: DeviceChange, mic: MicChange) {
        self.ts = ts
        self.camera = camera
        self.mic = mic
    }

    public func rendered() throws -> String {
        var object = JSONObject()
        try object.put("ts", ts)
        try object.put("event", "state_change")
        try object.put("camera", rendered: camera.rendered())
        try object.put("mic", rendered: mic.rendered())
        return object.render()
    }
}

/// コールバックの発火元。
public enum CallbackTrigger: String {
    case onActivate = "on_activate"
    case onDeactivate = "on_deactivate"
    case onMicActivate = "on_mic_activate"
    case onMicDeactivate = "on_mic_deactivate"
    case onCameraActivate = "on_camera_activate"
    case onCameraDeactivate = "on_camera_deactivate"
}

/// コールバックの実行結果。起動に失敗した場合もこのイベントで表す。
public struct CallbackEvent: LogEvent {
    public let ts: String
    public let trigger: CallbackTrigger
    public let command: String
    /// 終了ステータス。プロセスを起動できなかった場合は nil。
    public let status: Int32?
    /// 子プロセスの stdout と stderr をまとめたもの。末尾の改行は落とす。
    public let output: String
    /// 起動に失敗した理由。成功した場合は nil。
    public let error: String?

    public init(
        ts: String, trigger: CallbackTrigger, command: String,
        status: Int32?, output: String, error: String?
    ) {
        self.ts = ts
        self.trigger = trigger
        self.command = command
        self.status = status
        self.output = Self.trimmingTrailingNewlines(output)
        self.error = error
    }

    /// 末尾の改行だけを落とす。1 行出力のコマンドが空行を持つのを避ける。
    /// 途中の改行は出力の一部なので残す。
    private static func trimmingTrailingNewlines(_ string: String) -> String {
        var result = string
        // Swift では CRLF が 1 つの Character なので、"\n" だけを見ると
        // "a\r\n" が落ちない。3 つとも明示的に比べる。
        while let last = result.last, last == "\n" || last == "\r" || last == "\r\n" {
            result.removeLast()
        }
        return result
    }

    public func rendered() throws -> String {
        var object = JSONObject()
        try object.put("ts", ts)
        try object.put("event", "callback")
        try object.put("trigger", trigger.rawValue)
        try object.put("command", command)
        // 起動できなかったことを status で表すため、キーを消さずに null を出す。
        if let status {
            try object.put("status", Int(status))
        } else {
            try object.putNull("status")
        }
        try object.put("output", output)
        // error は失敗したときだけの付加情報なので、成功時はキーごと出さない。
        if let error {
            try object.put("error", error)
        }
        return object.render()
    }
}

/// 動作は継続するが記録しておきたい事象。
public struct WarningEvent: LogEvent {
    public let ts: String
    public let message: String

    public init(ts: String, message: String) {
        self.ts = ts
        self.message = message
    }

    public func rendered() throws -> String {
        var object = JSONObject()
        try object.put("ts", ts)
        try object.put("event", "warning")
        try object.put("message", message)
        return object.render()
    }
}
