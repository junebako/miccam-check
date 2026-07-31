import XCTest

@testable import MiccamCheckCore

final class LogEventTests: XCTestCase {
    private let ts = "2026-07-31T07:23:21+09:00"

    /// エンコード結果を辞書としてパースする。
    private func parse(_ line: String) throws -> [String: Any] {
        let data = Data(line.utf8)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "LogEventTests", code: 1)
        }
        return object
    }

    // MARK: - キー順

    func testTimestampAndEventComeFirst() throws {
        let event = WatchStartEvent(ts: ts, camera: false, mic: false, ignoredBundleIDs: [])
        let line = try event.rendered()

        XCTAssertTrue(
            line.hasPrefix("{\"ts\":\"\(ts)\",\"event\":\"watch_start\","),
            "ts と event がこの順で先頭に来ること: \(line)")
    }

    // MARK: - watch_start

    func testWatchStartSortsIgnoredBundleIDs() throws {
        let event = WatchStartEvent(
            ts: ts, camera: false, mic: true,
            ignoredBundleIDs: ["screenpi.pe", "com.apple.replayd"])
        let object = try parse(try event.rendered())

        XCTAssertEqual(
            object["ignored_bundle_ids"] as? [String], ["com.apple.replayd", "screenpi.pe"],
            "Set の順序に依存せずソートされること")
        XCTAssertEqual(object["camera"] as? Bool, false)
        XCTAssertEqual(object["mic"] as? Bool, true)
    }

    func testWatchStartWithoutIgnoreListEmitsEmptyArray() throws {
        let event = WatchStartEvent(ts: ts, camera: false, mic: false, ignoredBundleIDs: [])
        let object = try parse(try event.rendered())

        XCTAssertEqual(object["ignored_bundle_ids"] as? [String], [])
    }

    // MARK: - state_change

    func testStateChangeKeyOrderIsStable() throws {
        let event = StateChangeEvent(
            ts: ts,
            camera: DeviceChange(from: false, to: true, devices: ["Logitech StreamCam"]),
            mic: MicChange(
                from: false, to: true, devices: ["ZOOM UAC-232"],
                apps: [LogApp(bundleID: "screenpi.pe", pid: 642, ignored: true)]))

        XCTAssertEqual(
            try event.rendered(),
            "{\"ts\":\"\(ts)\",\"event\":\"state_change\","
                + "\"camera\":{\"from\":false,\"to\":true,\"devices\":[\"Logitech StreamCam\"]},"
                + "\"mic\":{\"from\":false,\"to\":true,\"devices\":[\"ZOOM UAC-232\"],"
                + "\"apps\":[{\"bundle_id\":\"screenpi.pe\",\"pid\":642,\"ignored\":true}]}}",
            "入れ子も含めて全キーが宣言順で並ぶこと")
    }

    func testStateChangeIncludesApps() throws {
        let event = StateChangeEvent(
            ts: ts,
            camera: DeviceChange(from: false, to: true, devices: ["Logitech StreamCam"]),
            mic: MicChange(
                from: false, to: true, devices: ["ZOOM UAC-232"],
                apps: [
                    LogApp(bundleID: "com.apple.replayd", pid: 493, ignored: true),
                    LogApp(bundleID: "com.example.conference", pid: 512, ignored: false),
                ]))
        let object = try parse(try event.rendered())

        XCTAssertEqual(object["event"] as? String, "state_change")

        let mic = object["mic"] as? [String: Any]
        XCTAssertEqual(mic?["from"] as? Bool, false)
        XCTAssertEqual(mic?["to"] as? Bool, true)
        XCTAssertEqual(mic?["devices"] as? [String], ["ZOOM UAC-232"])

        let apps = mic?["apps"] as? [[String: Any]]
        XCTAssertEqual(apps?.count, 2)
        XCTAssertEqual(apps?[0]["bundle_id"] as? String, "com.apple.replayd")
        XCTAssertEqual(apps?[0]["pid"] as? Int, 493)
        XCTAssertEqual(apps?[0]["ignored"] as? Bool, true)
        XCTAssertEqual(apps?[1]["ignored"] as? Bool, false)
    }

    func testStateChangeWithoutProcessInfoEmitsNullApps() throws {
        let event = StateChangeEvent(
            ts: ts,
            camera: DeviceChange(from: false, to: false, devices: []),
            mic: MicChange(from: false, to: true, devices: ["ZOOM UAC-232"], apps: nil))
        let object = try parse(try event.rendered())

        let mic = object["mic"] as? [String: Any]
        XCTAssertTrue(
            mic?["apps"] is NSNull,
            "調べていない場合は null。空配列 (調べて 0 件) と区別する")
    }

    func testStateChangeOffHasEmptyDeviceList() throws {
        let event = StateChangeEvent(
            ts: ts,
            camera: DeviceChange(from: true, to: false, devices: []),
            mic: MicChange(from: true, to: false, devices: [], apps: []))
        let object = try parse(try event.rendered())

        let camera = object["camera"] as? [String: Any]
        XCTAssertEqual(camera?["devices"] as? [String], [])

        let mic = object["mic"] as? [String: Any]
        XCTAssertEqual((mic?["apps"] as? [[String: Any]])?.count, 0)
    }

    func testAppWithoutBundleIDEmitsNull() throws {
        let event = StateChangeEvent(
            ts: ts,
            camera: DeviceChange(from: false, to: false, devices: []),
            mic: MicChange(
                from: false, to: true, devices: ["ZOOM UAC-232"],
                apps: [LogApp(bundleID: nil, pid: 42, ignored: false)]))
        let object = try parse(try event.rendered())

        let apps = (object["mic"] as? [String: Any])?["apps"] as? [[String: Any]]
        XCTAssertTrue(apps?[0]["bundle_id"] is NSNull, "取得できない bundle ID は null")
    }

    // MARK: - callback

    func testCallbackOmitsErrorWhenExecuted() throws {
        let event = CallbackEvent(
            ts: ts, trigger: .onActivate, command: "./switchbot.sh on",
            status: 0, output: "SwitchBot: on", error: nil)
        let object = try parse(try event.rendered())

        XCTAssertEqual(object["trigger"] as? String, "on_activate")
        XCTAssertEqual(object["command"] as? String, "./switchbot.sh on")
        XCTAssertEqual(object["status"] as? Int, 0)
        XCTAssertEqual(object["output"] as? String, "SwitchBot: on")
        XCTAssertNil(object["error"], "成功時は error キーごと出さない")
    }

    func testCallbackEmitsNullStatusWhenLaunchFails() throws {
        let event = CallbackEvent(
            ts: ts, trigger: .onMicDeactivate, command: "./missing.sh",
            status: nil, output: "", error: "No such file or directory")
        let object = try parse(try event.rendered())

        XCTAssertEqual(object["trigger"] as? String, "on_mic_deactivate")
        XCTAssertTrue(object["status"] is NSNull, "起動できなかった場合は status を null にする")
        XCTAssertEqual(object["error"] as? String, "No such file or directory")
    }

    /// output の末尾の改行を落とすのはイベント側の責務。
    private func output(of raw: String) throws -> String {
        let event = CallbackEvent(
            ts: ts, trigger: .onActivate, command: "echo",
            status: 0, output: raw, error: nil)
        let object = try parse(try event.rendered())
        guard let output = object["output"] as? String else {
            throw NSError(domain: "LogEventTests", code: 2)
        }
        return output
    }

    func testCallbackKeepsInnerNewlinesAndDropsTrailingOne() throws {
        XCTAssertEqual(try output(of: "line1\nline2\n"), "line1\nline2")
    }

    func testCallbackDropsRepeatedTrailingNewlines() throws {
        XCTAssertEqual(try output(of: "a\n\n\n"), "a")
    }

    func testCallbackDropsTrailingCarriageReturnNewline() throws {
        XCTAssertEqual(try output(of: "a\r\n"), "a")
    }

    func testCallbackKeepsEmptyOutputEmpty() throws {
        XCTAssertEqual(try output(of: ""), "")
    }

    func testCallbackNewlineOnlyOutputBecomesEmpty() throws {
        XCTAssertEqual(try output(of: "\n"), "")
    }

    func testCallbackTriggerRawValues() {
        XCTAssertEqual(CallbackTrigger.onActivate.rawValue, "on_activate")
        XCTAssertEqual(CallbackTrigger.onDeactivate.rawValue, "on_deactivate")
        XCTAssertEqual(CallbackTrigger.onMicActivate.rawValue, "on_mic_activate")
        XCTAssertEqual(CallbackTrigger.onMicDeactivate.rawValue, "on_mic_deactivate")
        XCTAssertEqual(CallbackTrigger.onCameraActivate.rawValue, "on_camera_activate")
        XCTAssertEqual(CallbackTrigger.onCameraDeactivate.rawValue, "on_camera_deactivate")
    }

    // MARK: - warning

    func testWarning() throws {
        let event = WarningEvent(ts: ts, message: "Failed to register mic system listener")
        let object = try parse(try event.rendered())

        XCTAssertEqual(object["event"] as? String, "warning")
        XCTAssertEqual(object["message"] as? String, "Failed to register mic system listener")
    }

    // MARK: - 出力形式

    func testLineHasNoNewline() throws {
        let event = WarningEvent(ts: ts, message: "boom")
        let line = try event.rendered()

        XCTAssertFalse(line.contains("\n"), "改行の付与は呼び出し側の責務")
    }

    func testSlashesAreNotEscaped() throws {
        let event = CallbackEvent(
            ts: ts, trigger: .onActivate, command: "./samples/switchbot.sh on",
            status: 0, output: "", error: nil)

        XCTAssertTrue(
            try event.rendered().contains("\"command\":\"./samples/switchbot.sh on\""),
            "パスの / をエスケープしないこと")
    }

    func testSpecialCharactersSurviveRoundTrip() throws {
        let event = CallbackEvent(
            ts: ts, trigger: .onActivate, command: "echo",
            status: 0, output: "line1\nline2 \"quoted\" \\ end", error: nil)
        let object = try parse(try event.rendered())

        XCTAssertEqual(
            object["output"] as? String, "line1\nline2 \"quoted\" \\ end",
            "改行・引用符・バックスラッシュがエスケープされ、パースして元に戻ること")
    }
}
