#if os(iOS)
import Foundation
import CoreBluetooth
import Whoop5Protocol
import WhoopRS

/// CoreBluetooth historical offload driver powered by `tanarchytan/whoop-rs` (`WhoopCodec`).
/// Connects to an OS-bonded WHOOP 5.0 / MG strap (`fd4b`), opens a session, runs the
/// `SEND_HISTORICAL_DATA` + `HISTORY_END` ACK state machine, and yields decoded
/// `HistorySummary` records (HR, R-R, SpO2 %, skin temp C, steps, sleep state, motion).
@MainActor
final class WhoopOffloadClient: NSObject {
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var commandChar: CBCharacteristic?
    private var pendingNotify: Set<CBUUID> = []
    private var preferredPeripheralId: UUID?
    private var codec = WhoopCodec(gen: .gen5)
    private var helloWritten = false
    private var startedOffload = false
    private var singleCommandFrame: Data?
    private var records: [HistorySummary] = []
    private var timeoutTask: Task<Void, Never>?

    private var onProgress: ((Int) -> Void)?
    private var onFinish: ((Result<[HistorySummary], Error>) -> Void)?

    private static let serviceUUID = CBUUID(string: DeviceFamily.whoop5.serviceUUID)
    private static let cmdUUID = CBUUID(string: DeviceFamily.whoop5.commandUUID)
    private static let respUUID = CBUUID(string: DeviceFamily.whoop5.responseUUID)
    private static let eventUUID = CBUUID(string: DeviceFamily.whoop5.eventUUID)
    private static let dataUUID = CBUUID(string: DeviceFamily.whoop5.dataUUID)
    private static let consoleUUID = CBUUID(string: DeviceFamily.whoop5.memfaultUUID)
    private static let notifyUUIDs: Set<CBUUID> = [respUUID, eventUUID, dataUUID, consoleUUID]

    enum OffloadError: LocalizedError {
        case bluetoothUnavailable
        case noStrapFound
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .bluetoothUnavailable: return "Bluetooth is unavailable."
            case .noStrapFound: return "No bonded WHOOP 5.0 / MG strap found. Keep it paired in the WHOOP app."
            case .failed(let msg): return msg
            }
        }
    }

    func startOffload(
        preferredPeripheralId: UUID? = nil,
        onProgress: @escaping (Int) -> Void,
        onFinish: @escaping (Result<[HistorySummary], Error>) -> Void
    ) {
        stop()
        self.preferredPeripheralId = preferredPeripheralId
        self.singleCommandFrame = nil
        self.onProgress = onProgress
        self.onFinish = onFinish
        self.records = []
        self.codec = WhoopCodec(gen: .gen5)
        self.helloWritten = false
        self.startedOffload = false
        self.central = CBCentralManager(delegate: self, queue: nil, options: [
            CBCentralManagerOptionShowPowerAlertKey: false,
        ])
    }

    /// Send a single WHOOP 5.0 command frame (e.g. buzz or HR broadcast) after GET_HELLO.
    func sendOneShotCommand(
        _ frame: Data,
        preferredPeripheralId: UUID? = nil,
        onFinish: @escaping (Result<Void, Error>) -> Void
    ) {
        stop()
        self.preferredPeripheralId = preferredPeripheralId
        self.singleCommandFrame = frame
        self.onProgress = nil
        self.onFinish = { res in
            switch res {
            case .success: onFinish(.success(()))
            case .failure(let e): onFinish(.failure(e))
            }
        }
        self.records = []
        self.codec = WhoopCodec(gen: .gen5)
        self.helloWritten = false
        self.startedOffload = false
        self.central = CBCentralManager(delegate: self, queue: nil, options: [
            CBCentralManagerOptionShowPowerAlertKey: false,
        ])
    }

    /// Abort the current command. A caller still waiting on `onFinish` gets a CancellationError,
    /// so a `withCheckedContinuation` around it always resumes (no leaked continuation / hung BG task).
    func stop() {
        let pendingFinish = onFinish
        onFinish = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        if let p = peripheral, let cmd = commandChar {
            p.writeValue(codec.offloadAbort(), for: cmd, type: .withResponse)
            central?.cancelPeripheralConnection(p)
        }
        peripheral = nil
        commandChar = nil
        pendingNotify.removeAll()
        central = nil
        onProgress = nil
        pendingFinish?(.failure(CancellationError()))
    }

    private func complete(with result: Result<[HistorySummary], Error>) {
        let cb = onFinish
        onFinish = nil
        stop()
        cb?(result)
    }

    private func discoverBondedStrap() {
        guard let central, central.state == .poweredOn else {
            complete(with: .failure(OffloadError.bluetoothUnavailable))
            return
        }
        var strap: CBPeripheral?
        if let id = preferredPeripheralId,
           let known = central.retrievePeripherals(withIdentifiers: [id]).first,
           !(known.name?.uppercased().contains("BP") ?? false) {
            strap = known
        }
        if strap == nil {
            let connected = central.retrieveConnectedPeripherals(withServices: [Self.serviceUUID])
            // Prefer the actual strap (e.g. MGB...) over a WHOOP Battery Pack (WBB5BP...).
            strap = connected.first(where: { !($0.name?.uppercased().contains("BP") ?? false) }) ?? connected.first
        }
        guard let strap else {
            complete(with: .failure(OffloadError.noStrapFound))
            return
        }
        peripheral = strap
        strap.delegate = self
        central.connect(strap, options: nil)
        resetTimeout(seconds: 25)
    }

    private func resetTimeout(seconds: UInt64) {
        timeoutTask?.cancel()
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            guard !Task.isCancelled, let self else { return }
            if self.records.isEmpty {
                self.complete(with: .failure(OffloadError.failed("Offload timed out with 0 records. Make sure the strap is bonded in the WHOOP app.")))
            } else {
                self.complete(with: .success(self.records))
            }
        }
    }

    private func beginOffloadIfReady() {
        guard !helloWritten, let p = peripheral, let cmd = commandChar, pendingNotify.isEmpty else { return }
        helloWritten = true
        // Wait for GET_HELLO write confirmation in didWriteValueFor before sending offloadStart().
        p.writeValue(codec.getHelloFrame(seq: 1), for: cmd, type: .withResponse)
        resetTimeout(seconds: 20)
    }

    private func sendOffloadStartIfNeeded() {
        guard helloWritten, !startedOffload, let p = peripheral, let cmd = commandChar else { return }
        startedOffload = true
        if let oneShot = singleCommandFrame {
            p.writeValue(oneShot, for: cmd, type: .withResponse)
            resetTimeout(seconds: 8)
        } else {
            p.writeValue(codec.offloadStart(), for: cmd, type: .withResponse)
            resetTimeout(seconds: 20)
        }
    }

    private func channel(for uuid: CBUUID) -> Chan? {
        switch uuid {
        case Self.respUUID: return .cmdNotify
        case Self.eventUUID: return .events
        case Self.dataUUID: return .data
        case Self.consoleUUID: return .console
        default: return nil
        }
    }
}

extension WhoopOffloadClient: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if central.state == .poweredOn {
                self.discoverBondedStrap()
            } else if central.state == .poweredOff || central.state == .unauthorized || central.state == .unsupported {
                self.complete(with: .failure(OffloadError.bluetoothUnavailable))
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor [weak self] in
            guard self != nil else { return }
            peripheral.discoverServices([Self.serviceUUID])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor [weak self] in
            self?.complete(with: .failure(OffloadError.failed(error?.localizedDescription ?? "Failed to connect.")))
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.onFinish != nil else { return }
            if !self.records.isEmpty {
                self.complete(with: .success(self.records))
            } else if let error {
                self.complete(with: .failure(OffloadError.failed(error.localizedDescription)))
            }
        }
    }
}

extension WhoopOffloadClient: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let error {
                self.complete(with: .failure(OffloadError.failed(error.localizedDescription)))
                return
            }
            for service in peripheral.services ?? [] where service.uuid == Self.serviceUUID {
                peripheral.discoverCharacteristics(nil, for: service)
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let error {
                self.complete(with: .failure(OffloadError.failed(error.localizedDescription)))
                return
            }
            for char in service.characteristics ?? [] {
                if char.uuid == Self.cmdUUID {
                    self.commandChar = char
                } else if Self.notifyUUIDs.contains(char.uuid) {
                    self.pendingNotify.insert(char.uuid)
                    peripheral.setNotifyValue(true, for: char)
                }
            }
            if self.pendingNotify.isEmpty {
                self.beginOffloadIfReady()
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        let uuid = characteristic.uuid
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let error {
                self.complete(with: .failure(OffloadError.failed(error.localizedDescription)))
                return
            }
            self.pendingNotify.remove(uuid)
            self.beginOffloadIfReady()
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let error {
                self.complete(with: .failure(OffloadError.failed("Strap command failed: \(error.localizedDescription)")))
                return
            }
            if self.helloWritten && !self.startedOffload {
                self.sendOffloadStartIfNeeded()
            } else if self.startedOffload, self.singleCommandFrame != nil {
                self.complete(with: .success([]))
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let data = characteristic.value else { return }
        let uuid = characteristic.uuid
        Task { @MainActor [weak self] in
            guard let self, let chan = self.channel(for: uuid) else { return }
            let steps = self.codec.feed(chan: chan, bytes: data)
            for step in steps {
                switch step {
                case .record(let summary):
                    self.records.append(summary)
                    self.onProgress?(self.records.count)
                    self.resetTimeout(seconds: 15)
                case .ack(let frame):
                    if let cmd = self.commandChar {
                        peripheral.writeValue(frame, for: cmd, type: .withResponse)
                    }
                    self.resetTimeout(seconds: 15)
                case .complete:
                    self.complete(with: .success(self.records))
                    return
                case .ppg, .imu, .optical:
                    self.resetTimeout(seconds: 15)
                }
            }
        }
    }
}
#endif
