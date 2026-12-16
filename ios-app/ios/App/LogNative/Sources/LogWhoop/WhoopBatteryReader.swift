#if os(iOS)
import Foundation
import CoreBluetooth
import Whoop5Protocol
import WhoopRS

/// CoreBluetooth companion reader for:
/// 1. Standard BLE Battery Service (`180F`/`2A19`) and Heart Rate (`180D`/`2A37`) on the strap.
/// 2. WHOOP 5.0 event/console channels (`fd4b0004`, `fd4b0007`) fed into `WhoopRS.PackReader`
///    to detect strap charging state (`.attached`/`.detached`) and slide-on battery pack SOC%.
/// 3. Direct `180F`/`2A19` battery read on any bonded WHOOP Battery Pack (`BP`, e.g. `WBB5BP...`).
@MainActor
final class WhoopBatteryReader: NSObject {
    private var central: CBCentralManager?
    private var strapPeripheral: CBPeripheral?
    private var packPeripheral: CBPeripheral?
    private var targetId: UUID?

    private var eventReassembler = Whoop5Reassembler()
    private var consoleReassembler = Whoop5Reassembler()
    private var packReader = PackReader()
    private var lastStrapBattery: Int?

    private var onBattery: ((Int) -> Void)?
    private var onCharging: ((Bool) -> Void)?
    private var onPackBattery: ((Int) -> Void)?
    private var onStandardHR: ((WhoopReading) -> Void)?

    private static let whoop5ServiceUUID = CBUUID(string: DeviceFamily.whoop5.serviceUUID)
    private static let eventCharUUID = CBUUID(string: DeviceFamily.whoop5.eventUUID)
    private static let consoleCharUUID = CBUUID(string: DeviceFamily.whoop5.memfaultUUID)
    private static let batteryServiceUUID = CBUUID(string: "180F")
    private static let batteryLevelUUID = CBUUID(string: DeviceFamily.batteryUUID)
    private static let heartRateServiceUUID = CBUUID(string: "180D")
    private static let heartRateCharUUID = CBUUID(string: DeviceFamily.heartRateUUID)

    func start(
        peripheralId: UUID,
        onBattery: @escaping (Int) -> Void,
        onCharging: @escaping (Bool) -> Void,
        onPackBattery: @escaping (Int) -> Void,
        onStandardHR: @escaping (WhoopReading) -> Void
    ) {
        stop()
        self.targetId = peripheralId
        self.onBattery = onBattery
        self.onCharging = onCharging
        self.onPackBattery = onPackBattery
        self.onStandardHR = onStandardHR
        self.eventReassembler = Whoop5Reassembler()
        self.consoleReassembler = Whoop5Reassembler()
        self.packReader = PackReader()
        self.lastStrapBattery = nil
        self.central = CBCentralManager(delegate: self, queue: nil, options: [
            CBCentralManagerOptionShowPowerAlertKey: false,
        ])
    }

    func stop() {
        if let p = strapPeripheral { central?.cancelPeripheralConnection(p) }
        if let p = packPeripheral { central?.cancelPeripheralConnection(p) }
        strapPeripheral = nil
        packPeripheral = nil
        central = nil
        targetId = nil
        onBattery = nil
        onCharging = nil
        onPackBattery = nil
        onStandardHR = nil
    }

    private func connectIfReady() {
        guard let central, central.state == .poweredOn, let id = targetId else { return }
        if let known = central.retrievePeripherals(withIdentifiers: [id]).first {
            strapPeripheral = known
            known.delegate = self
            central.connect(known, options: nil)
        }
        // Also look for a bonded WHOOP Battery Pack (e.g. WBB5BP...) to read its 2A19 charge %.
        let connected = central.retrieveConnectedPeripherals(withServices: [Self.whoop5ServiceUUID, Self.batteryServiceUUID])
        if let bp = connected.first(where: { $0.identifier != id && ($0.name?.uppercased().contains("BP") ?? false) }) {
            packPeripheral = bp
            bp.delegate = self
            central.connect(bp, options: nil)
        }
    }

    private func handlePackSignal(_ signal: PackSignal) {
        switch signal {
        case .attached:
            onCharging?(true)
        case .detached:
            onCharging?(false)
        case .identity(let info, _):
            onCharging?(true)
            if let pct = info.socPct, pct.isFinite, (0...100).contains(pct) {
                onPackBattery?(Int(pct.rounded()))
            }
        case .undecoded:
            break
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
        let isPack = (peripheral.name?.uppercased().contains("BP") ?? false)
        Task { @MainActor [weak self] in
            guard self != nil else { return }
            if isPack {
                peripheral.discoverServices([Self.batteryServiceUUID])
            } else {
                peripheral.discoverServices([
                    Self.batteryServiceUUID,
                    Self.heartRateServiceUUID,
                    Self.whoop5ServiceUUID,
                ])
            }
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
                } else if service.uuid == Self.whoop5ServiceUUID {
                    peripheral.discoverCharacteristics([Self.eventCharUUID, Self.consoleCharUUID], for: service)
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
                } else if char.uuid == Self.heartRateCharUUID || char.uuid == Self.eventCharUUID || char.uuid == Self.consoleCharUUID {
                    if char.properties.contains(.notify) {
                        peripheral.setNotifyValue(true, for: char)
                    }
                }
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let data = characteristic.value else { return }
        let uuid = characteristic.uuid
        let pid = peripheral.identifier
        Task { @MainActor [weak self] in
            guard let self else { return }
            if uuid == Self.batteryLevelUUID {
                if let pct = WhoopFrameProcessor.parseStandardBattery(data) {
                    if pid == self.packPeripheral?.identifier {
                        self.onPackBattery?(pct)
                    } else {
                        // If strap battery increases while connected, it's actively charging.
                        if let prev = self.lastStrapBattery, pct > prev {
                            self.onCharging?(true)
                        }
                        self.lastStrapBattery = pct
                        self.onBattery?(pct)
                    }
                }
            } else if uuid == Self.heartRateCharUUID {
                if let reading = WhoopFrameProcessor.parseStandardHeartRate(data) {
                    self.onStandardHR?(reading)
                }
            } else if uuid == Self.eventCharUUID {
                for frame in self.eventReassembler.append(data) {
                    if let sig = self.packReader.pushFrame(gen: .gen5, bytes: frame) {
                        self.handlePackSignal(sig)
                    }
                }
            } else if uuid == Self.consoleCharUUID {
                for frame in self.consoleReassembler.append(data) {
                    if let sig = self.packReader.pushFrame(gen: .gen5, bytes: frame) {
                        self.handlePackSignal(sig)
                    }
                }
            }
        }
    }
}
#endif
