import Foundation

/// JSON オブジェクトをキーの追加順に組み立てる。
///
/// `JSONEncoder` に丸ごと任せないのは、この環境では出力キー順が内部 `Dictionary` の
/// ハッシュ順になり、プロセスごとに変わってしまうため。プロパティの宣言順にも
/// `encode(to:)` の呼び出し順にも従わない。ログは目視でも読むので、行ごとに
/// レイアウトが変わらないよう順序は自前で持つ。
///
/// 一方でエスケープ規則は自前で持たない。文字列は `JSONEncoder` に通して
/// リテラルにする。
public struct JSONObject {
    private var parts: [String] = []

    public init() {}

    /// 文字列。nil のときはキーを残したまま null を出す。
    public mutating func put(_ key: String, _ value: String?) throws {
        guard let value else {
            try putNull(key)
            return
        }
        try append(key, Self.literal(value))
    }

    public mutating func put(_ key: String, _ value: Bool) throws {
        try append(key, value ? "true" : "false")
    }

    public mutating func put(_ key: String, _ value: Int) throws {
        try append(key, String(value))
    }

    public mutating func put(_ key: String, _ values: [String]) throws {
        let items = try values.map { try Self.literal($0) }
        try append(key, "[\(items.joined(separator: ","))]")
    }

    /// 描画済みの JSON 片 (入れ子のオブジェクトや配列) をそのまま入れる。
    public mutating func put(_ key: String, rendered value: String) throws {
        try append(key, value)
    }

    /// キーを残したまま null を出す。「値がない」ことを読み手に伝える必要がある場合に使う。
    public mutating func putNull(_ key: String) throws {
        try append(key, "null")
    }

    /// 1 行の JSON オブジェクト。
    public func render() -> String {
        "{\(parts.joined(separator: ","))}"
    }

    private mutating func append(_ key: String, _ renderedValue: String) throws {
        parts.append("\(try Self.literal(key)):\(renderedValue)")
    }

    /// 文字列を JSON の文字列リテラル (ダブルクォート込み) にする。
    private static func literal(_ value: String) throws -> String {
        // withoutEscapingSlashes: この環境の JSONEncoder は既定で "/" を "\/" に
        // エスケープする (実機で確認済み)。command (例: "./switchbot.sh") のような
        // パスが読みにくくなるため無効化する。
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let data = try encoder.encode(value)
        guard let literal = String(data: data, encoding: .utf8) else {
            throw LogEncodingError.invalidUTF8
        }
        return literal
    }
}

public enum LogEncodingError: Error {
    case invalidUTF8
}
