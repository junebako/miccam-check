import CoreMediaIO
import Foundation

struct CameraDevice {
    let id: CMIOObjectID
    let name: String
    let isRunning: Bool
}

final class CameraDetector {
    var onStateChange: (() -> Void)?

    private var listenedDevices: Set<CMIOObjectID> = []
    private var systemListenerRegistered = false

    func getDevices() -> [CameraDevice] {
        let deviceIDs = getCameraDeviceIDs()
        return deviceIDs.map { id in
            CameraDevice(
                id: id,
                name: getDeviceName(id) ?? "Unknown Camera",
                isRunning: isDeviceRunning(id)
            )
        }
    }

    var isAnyRunning: Bool {
        getCameraDeviceIDs().contains { isDeviceRunning($0) }
    }

    func startListening() {
        registerSystemListener()
        let deviceIDs = getCameraDeviceIDs()
        for id in deviceIDs {
            registerDeviceListener(id)
        }
    }

    // MARK: - CoreMediaIO Helpers

    private func getCameraDeviceIDs() -> [CMIOObjectID] {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )

        var dataSize: UInt32 = 0
        let status = CMIOObjectGetPropertyDataSize(
            CMIOObjectID(kCMIOObjectSystemObject),
            &address,
            0, nil,
            &dataSize
        )
        guard status == kCMIOHardwareNoError, dataSize > 0 else { return [] }

        let count = Int(dataSize) / MemoryLayout<CMIOObjectID>.size
        var deviceIDs = [CMIOObjectID](repeating: 0, count: count)
        var dataUsed: UInt32 = 0

        let status2 = CMIOObjectGetPropertyData(
            CMIOObjectID(kCMIOObjectSystemObject),
            &address,
            0, nil,
            dataSize,
            &dataUsed,
            &deviceIDs
        )
        guard status2 == kCMIOHardwareNoError else { return [] }

        return deviceIDs
    }

    private func isDeviceRunning(_ deviceID: CMIOObjectID) -> Bool {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )

        guard CMIOObjectHasProperty(deviceID, &address) else { return false }

        var isRunning: UInt32 = 0
        let dataSize = UInt32(MemoryLayout<UInt32>.size)
        var dataUsed: UInt32 = 0

        let status = CMIOObjectGetPropertyData(
            deviceID,
            &address,
            0, nil,
            dataSize,
            &dataUsed,
            &isRunning
        )
        guard status == kCMIOHardwareNoError else { return false }

        return isRunning != 0
    }

    private func getDeviceName(_ deviceID: CMIOObjectID) -> String? {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOObjectPropertyName),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )

        guard CMIOObjectHasProperty(deviceID, &address) else { return nil }

        let dataSize = UInt32(MemoryLayout<CFString>.size)
        var dataUsed: UInt32 = 0
        var unmanagedName: Unmanaged<CFString>?

        let status = CMIOObjectGetPropertyData(
            deviceID,
            &address,
            0, nil,
            dataSize,
            &dataUsed,
            &unmanagedName
        )
        guard status == kCMIOHardwareNoError, let cfName = unmanagedName else { return nil }

        return cfName.takeUnretainedValue() as String
    }

    // MARK: - Listeners

    private func registerDeviceListener(_ deviceID: CMIOObjectID) {
        guard !listenedDevices.contains(deviceID) else { return }
        listenedDevices.insert(deviceID)

        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )

        guard CMIOObjectHasProperty(deviceID, &address) else { return }

        let status = CMIOObjectAddPropertyListenerBlock(
            deviceID,
            &address,
            DispatchQueue.main
        ) { [weak self] _, _ in
            self?.onStateChange?()
        }

        if status != kCMIOHardwareNoError {
            EventLogger.shared.warning("Failed to register camera listener for device \(deviceID)")
        }
    }

    private func registerSystemListener() {
        guard !systemListenerRegistered else { return }
        systemListenerRegistered = true

        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )

        let status = CMIOObjectAddPropertyListenerBlock(
            CMIOObjectID(kCMIOObjectSystemObject),
            &address,
            DispatchQueue.main
        ) { [weak self] _, _ in
            guard let self else { return }
            let deviceIDs = self.getCameraDeviceIDs()
            for id in deviceIDs {
                self.registerDeviceListener(id)
            }
            self.onStateChange?()
        }

        if status != kCMIOHardwareNoError {
            EventLogger.shared.warning("Failed to register camera system listener")
        }
    }
}
