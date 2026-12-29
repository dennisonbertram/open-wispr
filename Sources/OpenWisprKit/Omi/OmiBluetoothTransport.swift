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
    private var wanted = false
    private var wantedID: UUID?

    private static let audioService = CBUUID(string: OmiProtocol.audioService)
    private static let services = [OmiProtocol.audioService, OmiProtocol.batteryService, OmiProtocol.deviceInfoService]
        .map { CBUUID(string: $0) }

    public func connect(to id: UUID?) {
        wanted = true
        wantedID = id
        if let central {
            // Also says again that Bluetooth is off or not allowed.
            centralManagerDidUpdateState(central)
        } else {
            // Delegate calls arrive on the main queue. This is what asks for permission.
            central = CBCentralManager(delegate: self, queue: .main)
        }
    }

    public func disconnect() {
        wanted = false
        central?.stopScan()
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

    private func start() {
        guard wanted, let central, central.state == .poweredOn else { return }
        if let id = wantedID, let known = central.retrievePeripherals(withIdentifiers: [id]).first {
            join(known)
        } else if let linked = central.retrieveConnectedPeripherals(withServices: [Self.audioService])
            .first(where: { wantedID == nil || $0.identifier == wantedID }) {
            join(linked)
        } else {
            onEvent?(.searching)
            // By service, because the user can rename the pendant.
            central.scanForPeripherals(withServices: [Self.audioService])
        }
    }

    /// A connection request has no time limit: it completes when the pendant comes into range.
    private func join(_ found: CBPeripheral) {
        central?.stopScan()
        peripheral = found
        found.delegate = self
        onEvent?(.connecting)
        central?.connect(found)
    }

    private func lost(_ gone: CBPeripheral) {
        guard wanted, gone == peripheral else { return }
        characteristics = [:]
        onEvent?(.disconnected)
    }
}

extension OmiBluetoothTransport: @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn: start()
        case .unauthorized: onEvent?(.notAllowed)
        case .poweredOff, .unsupported:
            characteristics = [:]
            onEvent?(.bluetoothOff)
        default: break
        }
    }

    public func centralManager(_ central: CBCentralManager, didDiscover found: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        // ponytail: with no pendant chosen, the first one found wins. Add a list if people own two.
        guard wanted, wantedID == nil || found.identifier == wantedID else { return }
        join(found)
    }

    public func centralManager(_ central: CBCentralManager, didConnect connected: CBPeripheral) {
        guard wanted, connected == peripheral else { return }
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
