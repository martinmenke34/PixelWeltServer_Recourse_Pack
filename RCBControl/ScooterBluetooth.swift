import Foundation
import CoreBluetooth
import CommonCrypto
import Security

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
    private var tuyaWriteCharacteristic: CBCharacteristic?
    private var pendingTuyaFragments: [Data] = []
    private var tuyaProbeActive = false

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


    // Read-only Tuya v4 DEVICE_INFO probe. Uses the documented factory/default
    // login prefix "000000" only; bound RCB devices may reject it. It never
    // sends PAIR, STATE_WRITE, speed, lock, or configuration commands.
    func probeTuyaDeviceInfo() {
        guard let peripheral = activePeripheral else {
            addLog("Tuya-Probe nicht möglich: erst mit dem Roller verbinden.")
            return
        }
        let expected = CBUUID(string: "00000001-0000-1001-8001-00805F9B07D0")
        guard let characteristic = peripheral.services?.flatMap({ $0.characteristics ?? [] })
            .first(where: { $0.uuid == expected }), characteristic.properties.contains(.write) || characteristic.properties.contains(.writeWithoutResponse) else {
            addLog("Tuya-Schreibmerkmal FD50/0001 nicht gefunden.")
            return
        }
        guard !tuyaProbeActive else { addLog("Tuya-Probe läuft bereits."); return }

        do {
            let plaintext = try makeTuyaDeviceInfoPlaintext()
            let iv = randomBytes(count: 16)
            let key = md5(Data("000000".utf8))
            let ciphertext = try aesCBC(plaintext, key: key, iv: iv, encrypt: true)
            let encryptedBlob = Data([0x04]) + iv + ciphertext
            pendingTuyaFragments = fragmentTuyaFrame(encryptedBlob, sequence: 0)
            tuyaWriteCharacteristic = characteristic
            tuyaProbeActive = true
            addLog("Sende ausschließlich Tuya DEVICE_INFO (cmd 0x0000), Security 0x04, Default-Testschlüssel. Keine Steuerbefehle.")
            sendNextTuyaFragment(peripheral)
        } catch {
            addLog("Tuya-Probe konnte nicht erstellt werden: \(error.localizedDescription)")
        }
    }

    private func makeTuyaDeviceInfoPlaintext() throws -> Data {
        var body = Data()
        body.append(contentsOf: [0,0,0,1]) // send_sn
        body.append(contentsOf: [0,0,0,0]) // ack_sn
        body.append(contentsOf: [0,0])    // cmd DEVICE_INFO
        body.append(contentsOf: [0,2])    // data length
        body.append(contentsOf: [0,20])  // preferred MTU/data length
        let crc = crc16Modbus(body)
        body.append(UInt8((crc >> 8) & 0xff))
        body.append(UInt8(crc & 0xff))
        while body.count % 16 != 0 { body.append(0) }
        return body
    }

    private func crc16Modbus(_ data: Data) -> UInt16 {
        var crc: UInt16 = 0xffff
        for byte in data {
            crc ^= UInt16(byte)
            for _ in 0..<8 { crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xa001 : crc >> 1 }
        }
        return crc
    }

    private func md5(_ data: Data) -> Data {
        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        data.withUnsafeBytes { _ = CC_MD5($0.baseAddress, CC_LONG(data.count), &digest) }
        return Data(digest)
    }

    private func aesCBC(_ input: Data, key: Data, iv: Data, encrypt: Bool) throws -> Data {
        var output = Data(count: input.count + kCCBlockSizeAES128)
        let outputCapacity = output.count
        var moved = 0
        let operation = encrypt ? CCOperation(kCCEncrypt) : CCOperation(kCCDecrypt)
        let status = output.withUnsafeMutableBytes { outBuf in
            input.withUnsafeBytes { inBuf in
                key.withUnsafeBytes { keyBuf in
                    iv.withUnsafeBytes { ivBuf in
                        CCCrypt(operation, CCAlgorithm(kCCAlgorithmAES), CCOptions(0),
                                keyBuf.baseAddress, key.count, ivBuf.baseAddress,
                                inBuf.baseAddress, input.count, outBuf.baseAddress,
                                outputCapacity, &moved)
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw NSError(domain: "RCBTuyaCrypto", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "AES-CBC Fehler \(status)"]) }
        output.count = moved
        return output
    }

    private func randomBytes(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes)
    }

    private func fragmentTuyaFrame(_ blob: Data, sequence: UInt8) -> [Data] {
        var first = Data([0x00, UInt8(blob.count), UInt8((0x04 << 4) | (sequence & 0x0f))])
        var offset = 0
        let firstCount = min(17, blob.count)
        first.append(blob.prefix(firstCount)); offset += firstCount
        var fragments = [first]
        var fragmentNumber: UInt8 = 1
        while offset < blob.count {
            let count = min(19, blob.count - offset)
            var fragment = Data([fragmentNumber])
            fragment.append(blob[offset..<(offset + count)])
            fragments.append(fragment)
            offset += count
            fragmentNumber &+= 1
        }
        return fragments
    }

    private func sendNextTuyaFragment(_ peripheral: CBPeripheral) {
        guard !pendingTuyaFragments.isEmpty, let characteristic = tuyaWriteCharacteristic else {
            tuyaProbeActive = false
            addLog("DEVICE_INFO-Anfrage vollständig gesendet. Warte auf Geräteantwort in den Notify-Daten.")
            return
        }
        let fragment = pendingTuyaFragments.removeFirst()
        let type: CBCharacteristicWriteType = characteristic.properties.contains(.write) ? .withResponse : .withoutResponse
        peripheral.writeValue(fragment, for: characteristic, type: type)
        if type == .withoutResponse { sendNextTuyaFragment(peripheral) }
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

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        Task { @MainActor in
            if let error {
                tuyaProbeActive = false
                pendingTuyaFragments.removeAll()
                addLog("Tuya-Schreibfehler: \(error.localizedDescription)")
            } else if characteristic.uuid == tuyaWriteCharacteristic?.uuid {
                sendNextTuyaFragment(peripheral)
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        Task { @MainActor in
            if let error {
                tuyaProbeActive = false
                pendingTuyaFragments.removeAll()
                addLog("BLE-Schreibfehler: \(error.localizedDescription)")
                return
            }
            if characteristic.uuid == tuyaWriteCharacteristic?.uuid {
                sendNextTuyaFragment(peripheral)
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
