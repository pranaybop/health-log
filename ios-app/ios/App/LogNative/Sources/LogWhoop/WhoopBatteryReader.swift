import Foundation
import CoreBluetooth
import Whoop5Protocol

/// Lightweight CoreBluetooth reader for the standard BLE Battery Service (`180F` / `2A19`)
/// on an already-connected WHOOP strap, since `WhoopBLE`'s public `WhoopBleClient` does not
/// yet expose battery percentage.
@MainActor
final class WhoopBatteryReader: NSObject {
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var targetId: UUID?
    private var onBattery: ((Int) -> Void)?
    private var onStandardHR: ((WhoopReading) -> Void)?

    private static let batteryServiceUUID = CBUUID(string: "180F")
    private static let batteryLevelUUID = CBUUID(string: DeviceFamily.batteryUUID)
    private static let heartRateServiceUUID = CBUUID(string: "180D")
    private static let heartRateCharUUID = CBUUID(string: DeviceFamily.heartRateUUID)

    func start(
        peripheralId: UUID,
        onBattery: @escaping (Int) -> Void,
        onStandardHR: @escaping (WhoopReading) -> Void
    ) {
        stop()
        self.targetId = peripheralId
        self.onBattery = onBattery
        self.onStandardHR = onStandardHR
        self.central = CBCentralManager(delegate: self, queue: nil, options: [
            CBCentralManagerOptionShowPowerAlertKey: false,
        ])
    }

    func stop() {
        if let p = peripheral {
            central?.cancelPeripheralConnection(p)
        }
        peripheral = nil
        central = nil
        targetId = nil
        onBattery = nil
        onStandardHR = nil
    }

    private func connectIfReady() {
        guard let central, central.state == .poweredOn, let id = targetId else { return }
        if let known = central.retrievePeripherals(withIdentifiers: [id]).first {
            peripheral = known
            known.delegate = self
            central.connect(known, options: nil)
        }
    }
}

extension WhoopBatteryReader: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor [weak self] in
            self?.connectIfReady()
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor [weak self] in
            guard self != nil else { return }
            peripheral.discoverServices([Self.batteryServiceUUID, Self.heartRateServiceUUID])
        }
    }
}

extension WhoopBatteryReader: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil else { return }
        Task { @MainActor [weak self] in
            guard self != nil else { return }
            for service in peripheral.services ?? [] {
                if service.uuid == Self.batteryServiceUUID {
                    peripheral.discoverCharacteristics([Self.batteryLevelUUID], for: service)
                } else if service.uuid == Self.heartRateServiceUUID {
                    peripheral.discoverCharacteristics([Self.heartRateCharUUID], for: service)
                }
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard error == nil else { return }
        Task { @MainActor [weak self] in
            guard self != nil else { return }
            for char in service.characteristics ?? [] {
                if char.uuid == Self.batteryLevelUUID {
                    if char.properties.contains(.read) {
                        peripheral.readValue(for: char)
                    }
                    if char.properties.contains(.notify) {
                        peripheral.setNotifyValue(true, for: char)
                    }
                } else if char.uuid == Self.heartRateCharUUID {
                    if char.properties.contains(.notify) {
                        peripheral.setNotifyValue(true, for: char)
                    }
                }
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let data = characteristic.value else { return }
        if characteristic.uuid == Self.batteryLevelUUID {
            if let pct = WhoopFrameProcessor.parseStandardBattery(data) {
                Task { @MainActor [weak self] in
                    self?.onBattery?(pct)
                }
            }
        } else if characteristic.uuid == Self.heartRateCharUUID {
            if let reading = WhoopFrameProcessor.parseStandardHeartRate(data) {
                Task { @MainActor [weak self] in
                    self?.onStandardHR?(reading)
                }
            }
        }
    }
}
