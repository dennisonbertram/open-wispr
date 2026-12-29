import CoreBluetooth
import Foundation

/// `OmiTransport` over CoreBluetooth. It reads and subscribes; it never writes a characteristic.
@MainActor
public final class OmiBluetoothTransport: NSObject, OmiTransport {
    public var onEvent: ((OmiTransportEvent) -> Void)?

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var characteristics: [CBUUID: CBCharacteristic] = [:]
    private var servicesLeft = 0
    /// The pendant to hold a connection to, when one is wanted.
    private var wantedID: UUID?

    private static let audioService = CBUUID(string: OmiProtocol.audioService)
    private static let services = [OmiProtocol.audioService, OmiProtocol.batteryService, OmiProtocol.deviceInfoService]
        .map { CBUUID(string: $0) }

    public func scan() {
        guard let central = ready() else { return }
        // By service, because the user can rename the pendant.
        central.scanForPeripherals(withServices: [Self.audioService])
        // One that another app holds does not advertise.
        for held in central.retrieveConnectedPeripherals(withServices: [Self.audioService]) {
            onEvent?(.found(id: held.identifier, name: held.name ?? "Omi", signal: -127))
        }
    }

    public func stopScan() {
        if central?.state == .poweredOn { central?.stopScan() }
    }

    public func connect(to id: UUID) {
        wantedID = id
        guard let central = ready() else { return }
        if let known = central.retrievePeripherals(withIdentifiers: [id]).first {
            join(known)
        } else {
            central.scanForPeripherals(withServices: [Self.audioService])
        }
    }

    public func disconnect() {
        wantedID = nil
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        peripheral = nil
        characteristics = [:]
    }

    public func read(_ characteristic: String) {
        guard let found = characteristics[CBUUID(string: characteristic)] else { return }
        peripheral?.readValue(for: found)
    }

    public func setNotifications(_ on: Bool, for characteristic: String) {
        guard let found = characteristics[CBUUID(string: characteristic)] else { return }
        peripheral?.setNotifyValue(on, for: found)
    }

    /// The manager when Bluetooth can be used. Otherwise it says why, or will once it knows.
    private func ready() -> CBCentralManager? {
        guard let central else {
            // Delegate calls arrive on the main queue. This is what asks for permission.
            self.central = CBCentralManager(delegate: self, queue: .main)
            return nil
        }
        guard central.state == .poweredOn else {
            report(central.state)
            return nil
        }
        return central
    }

    private func report(_ state: CBManagerState) {
        switch state {
        case .unauthorized: onEvent?(.notAllowed)
        case .poweredOff, .unsupported:
            peripheral = nil
            characteristics = [:]
            onEvent?(.bluetoothOff)
        default: break
        }
    }

    /// A connection request has no time limit: it completes when the pendant comes into range.
    private func join(_ found: CBPeripheral) {
        central?.stopScan()
        peripheral = found
        found.delegate = self
        central?.connect(found)
    }

    private func lost(_ gone: CBPeripheral) {
        guard gone == peripheral else { return }
        characteristics = [:]
        onEvent?(.disconnected)
    }
}

extension OmiBluetoothTransport: @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn { onEvent?(.bluetoothOn) } else { report(central.state) }
    }

    public func centralManager(_ central: CBCentralManager, didDiscover found: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        if found.identifier == wantedID {
            join(found)
        } else {
            let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? found.name ?? "Omi"
            // 127 means the strength is not known.
            onEvent?(.found(id: found.identifier, name: name, signal: rssi.intValue == 127 ? -127 : rssi.intValue))
        }
    }

    public func centralManager(_ central: CBCentralManager, didConnect connected: CBPeripheral) {
        guard connected == peripheral else { return }
        connected.discoverServices(Self.services)
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect failed: CBPeripheral, error: (any Error)?) {
        lost(failed)
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral gone: CBPeripheral, error: (any Error)?) {
        lost(gone)
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        let services = peripheral.services ?? []
        servicesLeft = services.count
        for service in services { peripheral.discoverCharacteristics(nil, for: service) }
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?) {
        for characteristic in service.characteristics ?? [] {
            characteristics[characteristic.uuid] = characteristic
        }
        servicesLeft -= 1
        if servicesLeft == 0 {
            onEvent?(.connected(id: peripheral.identifier, name: peripheral.name ?? "Omi"))
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        guard error == nil, let data = characteristic.value else { return }
        // `uuidString` is short for the standard characteristics, as in `OmiProtocol`.
        onEvent?(.value(characteristic: characteristic.uuid.uuidString, data: data))
    }
}
