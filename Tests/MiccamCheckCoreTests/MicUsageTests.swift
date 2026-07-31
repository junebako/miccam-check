import XCTest

@testable import MiccamCheckCore

final class MicUsageTests: XCTestCase {
    private let ignored: Set<String> = ["screenpi.pe"]

    func testDeviceNotRunningIsInactive() {
        XCTAssertFalse(
            MicUsage.isActive(deviceRunning: false, inputProcesses: [], ignoredBundleIDs: ignored))
    }

    func testEmptyIgnoreListFollowsDeviceState() {
        XCTAssertTrue(
            MicUsage.isActive(deviceRunning: true, inputProcesses: [], ignoredBundleIDs: []))
    }

    func testAllProcessesIgnoredIsInactive() {
        let processes = [AudioProcess(pid: 1, bundleID: "screenpi.pe")]
        XCTAssertFalse(
            MicUsage.isActive(
                deviceRunning: true, inputProcesses: processes, ignoredBundleIDs: ignored))
    }

    func testUnignoredProcessIsActive() {
        let processes = [
            AudioProcess(pid: 1, bundleID: "screenpi.pe"),
            AudioProcess(pid: 2, bundleID: "com.example.conference"),
        ]
        XCTAssertTrue(
            MicUsage.isActive(
                deviceRunning: true, inputProcesses: processes, ignoredBundleIDs: ignored))
    }

    func testProcessWithoutBundleIDIsActive() {
        let processes = [AudioProcess(pid: 1, bundleID: nil)]
        XCTAssertTrue(
            MicUsage.isActive(
                deviceRunning: true, inputProcesses: processes, ignoredBundleIDs: ignored))
    }

    func testUnavailableProcessAPIFallsBackToActive() {
        XCTAssertTrue(
            MicUsage.isActive(
                deviceRunning: true, inputProcesses: nil, ignoredBundleIDs: ignored))
    }

    func testEmptyProcessListIsInactive() {
        XCTAssertFalse(
            MicUsage.isActive(deviceRunning: true, inputProcesses: [], ignoredBundleIDs: ignored),
            "デバイスが running でもプロセス一覧が空なら誰も入力していない")
    }
}
