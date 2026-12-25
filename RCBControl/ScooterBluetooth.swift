import Foundation
import CoreBluetooth

struct BLECharacteristicInfo: Identifiable {
    let id: String
    let service: String
    let properties: String
    var value: String
    var notifyStatus: String
    var updateCount: Int
    var lastUpdated: String
}

@MainActor
final class ScooterBluetooth: NSObject, ObservableObject {
    @Published var bluetoothState = "Bluetooth wird geprüft …"
    @Published var status = "Noch nicht verbunden"
    @Published var devices: [(id: UUID, name: String, rssi: Int)] = []
    @Published var characteristics: [BLECharacteristicInfo] = []
    @Published var log: [String] = []
    @Published var connectedName: String?

    private var central: CBCentralManager!
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var activePeripheral: CBPeripheral?
    private var characteristicMap: [String: CBCharacteristic] = [:]
    private var scanTimer: DispatchWorkItem?

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    func scan() {
        guard central.state == .poweredOn else {
            addLog("Scan nicht möglich: Bluetooth ist nicht eingeschaltet oder nicht verfügbar.")
            return
        }
        devices.removeAll()
        peripherals.removeAll()
        status = "Suche nach Bluetooth-Geräten …"
        addLog("Starte BLE-Suche (alle Dienste).")
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        scanTimer?.cancel()
        let task = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.central.stopScan()
            self.status = self.devices.isEmpty ? "Keine Geräte gefunden" : "Suche beendet – Gerät auswählen"
            self.addLog("Suche beendet.")
        }
        scanTimer = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: task)
    }

    func connect(_ id: UUID) {
        guard let peripheral = peripherals[id] else { return }
        central.stopScan()
        status = "Verbinde …"
        addLog("Verbinde mit \(peripheral.name ?? "unbekanntem Gerät").")
        central.connect(peripheral, options: nil)
    }

    func disconnect() {
        if let activePeripheral { central.cancelPeripheralConnection(activePeripheral) }
    }

    func read(_ id: String) {
        guard let c = characteristicMap[id], let p = activePeripheral else { return }
        guard c.properties.contains(.read) else {
            addLog("\(id): Lesen wird von diesem Merkmal nicht unterstützt.")
            return
        }
        p.readValue(for: c)
        addLog("Leseanforderung gesendet: \(id)")
    }

    func enableNotifications(_ id: String) {
        guard let c = characteristicMap[id], let p = activePeripheral else { return }
        guard c.properties.contains(.notify) || c.properties.contains(.indicate) else {
            addLog("\(id): Unterstützt weder Notify noch Indicate.")
            return
        }
        p.setNotifyValue(true, for: c)
        addLog("Aktiviere Notify/Indicate für \(id) …")
    }

    private func addLog(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        log.insert("[\(formatter.string(from: Date()))] \(message)", at: 0)
        if log.count > 80 { log.removeLast() }
    }

    private func propertyNames(_ p: CBCharacteristicProperties) -> String {
        var names: [String] = []
        if p.contains(.read) { names.append("Read") }
        if p.contains(.write) { names.append("Write") }
        if p.contains(.writeWithoutResponse) { names.append("Write ohne Antwort") }
        if p.contains(.notify) { names.append("Notify") }
        if p.contains(.indicate) { names.append("Indicate") }
        return names.isEmpty ? "keine" : names.joined(separator: ", ")
    }

    private func hex(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    // Tuya BLE v4 first-fragment decoder. This only parses framing; it does not
    // decrypt payloads or send commands to the scooter.
    private func tuyaFrameSummary(_ data: Data) -> String? {
        let b = [UInt8](data)
        guard b.count >= 20, b[0] == 0x00 else { return nil }

        var totalLength = 0
        var shift = 0
        var index = 1
        while index < b.count && shift <= 21 {
            let byte = b[index]
            totalLength |= Int(byte & 0x7F) << shift
            index += 1
            if byte & 0x80 == 0 { break }
            shift += 7
        }
        guard index + 2 <= b.count else { return nil }

        let versionAndSequence = b[index]
        index += 1
        let security = b[index]
        index += 1
        guard b.count >= index + 16 else { return nil }

        let version = versionAndSequence >> 4
        let sequence = versionAndSequence & 0x0F
        let iv = Data(b[index..<(index + 16)])
        let encrypted = Data(b[(index + 16)..<b.count])
        let padded = encrypted.count % 16 == 0

        return "Tuya-Frame erkannt: Version \(version), Seq \(sequence), Länge \(totalLength), Security 0x\(String(format: "%02X", security)), IV 16 B, Ciphertext \(encrypted.count) B (AES-Blockgröße passend: \(padded ? "ja" : "nein"))"
    }
}

extension ScooterBluetooth: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            switch central.state {
            case .poweredOn: bluetoothState = "Bluetooth eingeschaltet"
            case .poweredOff: bluetoothState = "Bluetooth ausgeschaltet"
            case .unauthorized: bluetoothState = "Bluetooth-Berechtigung fehlt"
            case .unsupported: bluetoothState = "Bluetooth LE wird nicht unterstützt"
            case .resetting: bluetoothState = "Bluetooth wird zurückgesetzt"
            case .unknown: bluetoothState = "Bluetooth-Status unbekannt"
            @unknown default: bluetoothState = "Unbekannter Bluetooth-Status"
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String : Any], rssi RSSI: NSNumber) {
        Task { @MainActor in
            peripherals[peripheral.identifier] = peripheral
            let name = peripheral.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? "Unbenanntes Gerät"
            if let index = devices.firstIndex(where: { $0.id == peripheral.identifier }) {
                devices[index] = (peripheral.identifier, name, RSSI.intValue)
            } else {
                devices.append((peripheral.identifier, name, RSSI.intValue))
                devices.sort { $0.rssi > $1.rssi }
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            activePeripheral = peripheral
            connectedName = peripheral.name ?? "RCB-Gerät"
            status = "Verbunden – lese Geräte-Dienste …"
            characteristics.removeAll()
            characteristicMap.removeAll()
            peripheral.delegate = self
            addLog("Verbunden. Frage GATT-Dienste ab.")
            peripheral.discoverServices(nil)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            status = "Verbindung fehlgeschlagen"
            addLog("Verbindungsfehler: \(error?.localizedDescription ?? "unbekannt")")
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            activePeripheral = nil
            connectedName = nil
            status = "Nicht verbunden"
            addLog(error.map { "Getrennt: \($0.localizedDescription)" } ?? "Verbindung getrennt.")
        }
    }
}

extension ScooterBluetooth: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor in
            if let error { addLog("Dienstsuche fehlgeschlagen: \(error.localizedDescription)"); return }
            for service in peripheral.services ?? [] {
                addLog("Dienst gefunden: \(service.uuid.uuidString)")
                peripheral.discoverCharacteristics(nil, for: service)
            }
            if (peripheral.services ?? []).isEmpty { status = "Verbunden, aber keine GATT-Dienste gefunden" }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        Task { @MainActor in
            if let error { addLog("Merkmal-Suche fehlgeschlagen: \(error.localizedDescription)"); return }
            for c in service.characteristics ?? [] {
                let id = c.uuid.uuidString
                characteristicMap[id] = c
                characteristics.append(BLECharacteristicInfo(
                    id: id,
                    service: service.uuid.uuidString,
                    properties: propertyNames(c.properties),
                    value: "Noch keine Daten empfangen",
                    notifyStatus: (c.properties.contains(.notify) || c.properties.contains(.indicate)) ? "Wird aktiviert …" : "Nicht unterstützt",
                    updateCount: 0,
                    lastUpdated: "Noch nie"
                ))
                addLog("Merkmal: \(id) [\(propertyNames(c.properties))]")
                if c.properties.contains(.notify) || c.properties.contains(.indicate) {
                    peripheral.setNotifyValue(true, for: c)
                } else if c.properties.contains(.read) {
                    peripheral.readValue(for: c)
                }
            }
            status = "Verbunden – \(characteristics.count) Merkmale gefunden"
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        Task { @MainActor in
            let id = characteristic.uuid.uuidString
            let data = characteristic.value ?? Data()
            let value = error.map { "Fehler: \($0.localizedDescription)" } ?? hex(data)
            if let index = characteristics.firstIndex(where: { $0.id == id }) {
                characteristics[index].value = value
                characteristics[index].updateCount += 1
                characteristics[index].lastUpdated = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
            }
            let source = characteristic.isNotifying ? "Notify-Daten" : "Gelesener Wert"
            addLog("\(source) \(id) (\(data.count) Bytes): \(value)")
            if let summary = tuyaFrameSummary(data) {
                addLog(summary)
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        Task { @MainActor in
            let state = error.map { "Fehler: \($0.localizedDescription)" } ?? (characteristic.isNotifying ? "Aktiv" : "Inaktiv")
            if let index = characteristics.firstIndex(where: { $0.id == characteristic.uuid.uuidString }) {
                characteristics[index].notifyStatus = state
            }
            if let error { addLog("Notify-Fehler \(characteristic.uuid): \(error.localizedDescription)") }
            else { addLog("Notify \(characteristic.uuid): \(characteristic.isNotifying ? "aktiv" : "inaktiv")") }
        }
    }
}
