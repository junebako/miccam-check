import Foundation

// watch モードのログに出すイベント。
//
// すべてのイベントは ts と event フィールドを持つ。JSON でもこの 2 つを
// この順で先頭に出す必要があるが、JSONEncoder の既定の出力キー順は
// プロパティ宣言にもエンコード呼び出し順にも依存しない。内部表現が
// Dictionary で、プロセスごとのハッシュシードによってキー順が変わることを
// 実機で確認した (同一プロセス内でも呼び出しごとに順序が変わりうる)。
// そのため ts / event を先頭に固定する処理は LogEventEncoder.line に
// 集約し、各構造体側ではキー順を気にしなくてよいようにしている。
//
// キー名は CodingKeys で明示する。keyEncodingStrategy = .convertToSnakeCase は
// ignoredBundleIDs のように大文字が連続する名前を期待どおりに変換しないため使わない。

/// マイク入力中のプロセス 1 件。
public struct LogApp: Encodable, Equatable {
    public let bundleID: String?
    public let pid: Int
    public let ignored: Bool

    enum CodingKeys: String, CodingKey {
        case bundleID = "bundle_id"
        case pid
        case ignored
    }

    public init(bundleID: String?, pid: Int, ignored: Bool) {
        self.bundleID = bundleID
        self.pid = pid
        self.ignored = ignored
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        // 取得できなかった bundle ID は null として出す。キーを消すと
        // 「取得できなかった」ことが読み手に伝わらない。
        if let bundleID {
            try container.encode(bundleID, forKey: .bundleID)
        } else {
            try container.encodeNil(forKey: .bundleID)
        }
        try container.encode(pid, forKey: .pid)
        try container.encode(ignored, forKey: .ignored)
    }
}

/// カメラの状態変化。
public struct DeviceChange: Encodable {
    public let from: Bool
    public let to: Bool
    /// 現在使用中のデバイス名。使用中でなければ空配列。
    public let devices: [String]

    public init(from: Bool, to: Bool, devices: [String]) {
        self.from = from
        self.to = to
        self.devices = devices
    }
}

/// マイクの状態変化。使用中プロセスの情報を持つ点だけ DeviceChange と異なる。
public struct MicChange: Encodable {
    public let from: Bool
    public let to: Bool
    public let devices: [String]
    /// 判定に使ったマイク入力中のプロセス一覧。
    /// 無視リストが未指定で Process API を参照していない場合は nil。
    public let apps: [LogApp]?

    enum CodingKeys: String, CodingKey {
        case from, to, devices, apps
    }

    public init(from: Bool, to: Bool, devices: [String], apps: [LogApp]?) {
        self.from = from
        self.to = to
        self.devices = devices
        self.apps = apps
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(from, forKey: .from)
        try container.encode(self.to, forKey: .to)
        try container.encode(devices, forKey: .devices)
        // 「調べて 0 件」(空配列) と「そもそも調べていない」(null) は意味が違うので
        // キーを消さずに null を出す。
        if let apps {
            try container.encode(apps, forKey: .apps)
        } else {
            try container.encodeNil(forKey: .apps)
        }
    }
}

/// watch モードの開始。
public struct WatchStartEvent: Encodable {
    public let ts: String
    public let event = "watch_start"
    public let camera: Bool
    public let mic: Bool
    public let ignoredBundleIDs: [String]

    enum CodingKeys: String, CodingKey {
        case ts, event, camera, mic
        case ignoredBundleIDs = "ignored_bundle_ids"
    }

    public init(ts: String, camera: Bool, mic: Bool, ignoredBundleIDs: Set<String>) {
        self.ts = ts
        self.camera = camera
        self.mic = mic
        // Set は順序を持たない。ログの差分が順序で揺れないようにソートしておく。
        self.ignoredBundleIDs = ignoredBundleIDs.sorted()
    }
}

/// 状態変化。デバウンスを通過した後の 1 回。
public struct StateChangeEvent: Encodable {
    public let ts: String
    public let event = "state_change"
    public let camera: DeviceChange
    public let mic: MicChange

    public init(ts: String, camera: DeviceChange, mic: MicChange) {
        self.ts = ts
        self.camera = camera
        self.mic = mic
    }
}

/// コールバックの発火元。
public enum CallbackTrigger: String, Encodable {
    case onActivate = "on_activate"
    case onDeactivate = "on_deactivate"
    case onMicActivate = "on_mic_activate"
    case onMicDeactivate = "on_mic_deactivate"
    case onCameraActivate = "on_camera_activate"
    case onCameraDeactivate = "on_camera_deactivate"
}

/// コールバックの実行結果。起動に失敗した場合もこのイベントで表す。
public struct CallbackEvent: Encodable {
    public let ts: String
    public let event = "callback"
    public let trigger: CallbackTrigger
    public let command: String
    /// 終了ステータス。プロセスを起動できなかった場合は nil。
    public let status: Int32?
    /// 子プロセスの stdout と stderr をまとめたもの。末尾の改行は落とす。
    public let output: String
    /// 起動に失敗した理由。成功した場合は nil。
    public let error: String?

    enum CodingKeys: String, CodingKey {
        case ts, event, trigger, command, status, output, error
    }

    public init(
        ts: String, trigger: CallbackTrigger, command: String,
        status: Int32?, output: String, error: String?
    ) {
        self.ts = ts
        self.trigger = trigger
        self.command = command
        self.status = status
        self.output = output
        self.error = error
    }

    public func encode(to encoder: Encoder) throws {
        // status の null / error のキー省略を切り替えるために手書きする。
        // ts と event の並び順はここでは制御していない (LogEventEncoder.line 側の
        // 責務)。
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(ts, forKey: .ts)
        try container.encode(event, forKey: .event)
        try container.encode(trigger, forKey: .trigger)
        try container.encode(command, forKey: .command)
        // 起動できなかったことを status で表すため、キーを消さずに null を出す。
        if let status {
            try container.encode(status, forKey: .status)
        } else {
            try container.encodeNil(forKey: .status)
        }
        try container.encode(output, forKey: .output)
        // error は失敗したときだけの付加情報なので、成功時はキーごと出さない。
        try container.encodeIfPresent(error, forKey: .error)
    }
}

/// 動作は継続するが記録しておきたい事象。
public struct WarningEvent: Encodable {
    public let ts: String
    public let event = "warning"
    public let message: String

    public init(ts: String, message: String) {
        self.ts = ts
        self.message = message
    }
}

public enum LogEncodingError: Error {
    case invalidUTF8
    /// JSONEncoder の出力に ts / event キーが文字列として存在しなかった。
    /// イベント構造体は必ず ts と event (String) を持つ想定なので、
    /// 起きるとすれば呼び出し側の型がその前提を満たしていない場合。
    case missingTsOrEvent
}

public enum LogEventEncoder {
    /// イベントを 1 行の JSON にする。改行は含まない。
    ///
    /// ts と event を JSON の先頭 2 キーに固定する必要があるが、JSONEncoder の
    /// 既定の出力キー順はこれをそのままでは保証しない (ファイル冒頭のコメント参照)。
    /// そこで一度ふつうにエンコードしてから JSONSerialization で辞書に戻し、
    /// ts と event を取り出して先頭に手動で並べ直す。残りのキーの順序は
    /// 保証しない (ログの読み手はキーで参照するのでキー順に依存しない)。
    public static func line(_ event: some Encodable) throws -> String {
        let data = try JSONEncoder().encode(event)
        guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LogEncodingError.invalidUTF8
        }
        guard let ts = object.removeValue(forKey: "ts") as? String,
            let eventName = object.removeValue(forKey: "event") as? String
        else {
            throw LogEncodingError.missingTsOrEvent
        }

        let tsJSON = try encodeJSONString(ts)
        let eventJSON = try encodeJSONString(eventName)

        guard object.isEmpty else {
            // withoutEscapingSlashes: JSONSerialization は既定で "/" を "\/" に
            // エスケープする。command (例: "./switchbot.sh") のようなパスが
            // 読みにくくなるため無効化する。JSONEncoder はそもそも "/" を
            // エスケープしないので、これで両者の見た目を揃える。
            let restData = try JSONSerialization.data(
                withJSONObject: object, options: [.withoutEscapingSlashes])
            guard let restString = String(data: restData, encoding: .utf8) else {
                throw LogEncodingError.invalidUTF8
            }
            // restString は "{...}" 形式。先頭の '{' を落として ts / event の後ろに繋げる。
            return "{\"ts\":\(tsJSON),\"event\":\(eventJSON)," + restString.dropFirst()
        }
        return "{\"ts\":\(tsJSON),\"event\":\(eventJSON)}"
    }

    /// 文字列 1 つを JSON 文字列リテラルにエンコードする (ダブルクォート込み)。
    private static func encodeJSONString(_ value: String) throws -> String {
        let data = try JSONEncoder().encode(value)
        guard let string = String(data: data, encoding: .utf8) else {
            throw LogEncodingError.invalidUTF8
        }
        return string
    }
}
