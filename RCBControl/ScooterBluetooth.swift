import Foundation
import Combine
import CoreBluetooth
import CoreLocation
import CommonCrypto
import Security

struct TuyaDPItem: Identifiable {
    let id: Int
    let dataType: Int
    let rawHex: String
    let decodedValue: String
}

private struct TuyaPlainPacket {
    let sendSN: UInt32
    let ackSN: UInt32
    let command: UInt16
    let payload: Data
}

private struct TuyaBLEFragmentAssembler {
    private var expectedLength: Int?
    private var nextFragment = 1
    private var currentVersionSequence: UInt8 = 0x40
    private var buffer = Data()

    mutating func reset() {
        expectedLength = nil
        nextFragment = 1
        currentVersionSequence = 0x40
        buffer.removeAll(keepingCapacity: true)
    }

    mutating func append(_ packet: Data) -> (blob: Data, versionSequence: UInt8)? {
        let bytes = [UInt8](packet)
        guard !bytes.isEmpty, let (fragmentNumber, afterNumber) = Self.readVarint(bytes, from: 0) else { return nil }

        if fragmentNumber == 0 {
            guard let (length, afterLength) = Self.readVarint(bytes, from: afterNumber), afterLength < bytes.count else {
                reset(); return nil
            }
            let versionSequence = bytes[afterLength]
            currentVersionSequence = versionSequence
            let payload = Data(bytes[(afterLength + 1)...])
            guard length > 0, length <= 1536 else { reset(); return nil }
            expectedLength = length
            nextFragment = 1
            buffer = payload
            if buffer.count >= length {
                let complete = Data(buffer.prefix(length))
                reset()
                return (complete, versionSequence)
            }
            return nil
        }

        guard let expectedLength, fragmentNumber == nextFragment else {
            // Ignore unrelated notifications rather than joining unrelated data.
            if expectedLength != nil { reset() }
            return nil
        }
        if afterNumber < bytes.count { buffer.append(contentsOf: bytes[afterNumber...]) }
        nextFragment += 1
        if buffer.count >= expectedLength {
            let complete = Data(buffer.prefix(expectedLength))
            let versionSequence = currentVersionSequence
            reset()
            return (complete, versionSequence)
        }
        return nil
    }

    private static func readVarint(_ bytes: [UInt8], from start: Int) -> (Int, Int)? {
        var value = 0
        var shift = 0
        var index = start
        while index < bytes.count && shift <= 28 {
            let byte = bytes[index]
            value |= Int(byte & 0x7f) << shift
            index += 1
            if byte & 0x80 == 0 { return (value, index) }
            shift += 7
        }
        return nil
    }
}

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

    // Live GPS speed fallback. This is the iPhone's GPS speed, not the controller speed.
    @Published var gpsSpeedKmh: Double?
    @Published var gpsStatus = "GPS noch nicht gestartet"
    @Published var isGPSRunning = false

    // The scooter battery stays nil until authenticated BLE telemetry can be decoded.
    @Published var batteryPercent: Int?
    @Published var batteryStatus = "Noch keine entschlüsselten Roller-Akkudaten"
    @Published var hasEncryptedTuyaTelemetry = false
    @Published var localKeyInput = ""
    @Published var hasLocalKey = false
    @Published var localKeyStatus = "Kein lokaler Geräteschlüssel hinterlegt"
    @Published var decodedDPItems: [TuyaDPItem] = []
    @Published private(set) var capturedBLEFrames: [String] = []

    var captureExportText: String {
        let header = [
            "RCBControl BLE-Mitschnitt",
            "Gerät: \(connectedName ?? "unbekannt")",
            "Zeit: \(Date().formatted())",
            "Hinweis: localKey und Sitzungsschlüssel werden niemals exportiert."
        ]
        let dpLines = decodedDPItems.map { "DP \($0.id) · Typ \($0.dataType) · \($0.decodedValue) · HEX=\($0.rawHex)" }
        return (header + ["", "Entschlüsselte Datenpunkte:"] + dpLines + ["", "BLE-Rohdaten:"] + capturedBLEFrames).joined(separator: "\n")
    }

    private var locationManager: CLLocationManager?
    private var central: CBCentralManager!
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var activePeripheral: CBPeripheral?
    private var characteristicMap: [String: CBCharacteristic] = [:]
    private var scanTimer: DispatchWorkItem?
    private var tuyaWriteCharacteristic: CBCharacteristic?
    private var pendingTuyaFragments: [Data] = []
    private var tuyaWriteInProgress = false
    private var tuyaFragmentAssembler = TuyaBLEFragmentAssembler()
    private var tuyaLoginKey: Data?
    private var tuyaSessionKey: Data?
    private var tuyaLocalKey: String?
    private var tuyaSendSN: UInt32 = 1
    private let keychainService = "de.rcbcontrol.ev10k"
    private let keychainAccount = "tuya-local-key"

    override init() {
        super.init()
        loadLocalKeyFromKeychain()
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

    func startGPSSpeed() {
        guard CLLocationManager.locationServicesEnabled() else {
            gpsStatus = "Ortungsdienste sind ausgeschaltet"
            return
        }

        let manager = locationManager ?? CLLocationManager()
        locationManager = manager
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 2
        manager.activityType = .automotiveNavigation

        switch manager.authorizationStatus {
        case .notDetermined:
            gpsStatus = "Standortfreigabe wird angefragt …"
            manager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse:
            manager.startUpdatingLocation()
            isGPSRunning = true
            gpsStatus = "Suche GPS-Signal …"
        case .denied:
            gpsStatus = "Standortzugriff in iPhone-Einstellungen erlauben"
        case .restricted:
            gpsStatus = "Standortzugriff eingeschränkt"
        @unknown default:
            gpsStatus = "GPS-Status unbekannt"
        }
    }

    func stopGPSSpeed() {
        locationManager?.stopUpdatingLocation()
        isGPSRunning = false
        gpsSpeedKmh = nil
        gpsStatus = "GPS gestoppt"
    }

    private func applyLocationAuthorization(_ authorization: CLAuthorizationStatus) {
        switch authorization {
        case .authorizedAlways, .authorizedWhenInUse:
            locationManager?.startUpdatingLocation()
            isGPSRunning = true
            gpsStatus = "Suche GPS-Signal …"
        case .denied:
            isGPSRunning = false
            gpsStatus = "Standortzugriff in iPhone-Einstellungen erlauben"
        case .restricted:
            isGPSRunning = false
            gpsStatus = "Standortzugriff eingeschränkt"
        case .notDetermined:
            gpsStatus = "Warte auf Standortfreigabe …"
        @unknown default:
            gpsStatus = "GPS-Status unbekannt"
        }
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


    // The local key is stored in iOS Keychain and never printed to the log/export.
    func saveLocalKey() {
        let candidate = localKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard candidate.utf8.count == 16, candidate.utf8.allSatisfy({ $0 >= 0x20 && $0 <= 0x7e }) else {
            localKeyStatus = "Ungültig: Der Tuya-localKey muss genau 16 ASCII-Zeichen haben."
            addLog("localKey nicht gespeichert: erwartet werden genau 16 ASCII-Zeichen.")
            return
        }
        guard storeKeychain(candidate) else {
            localKeyStatus = "Speichern im iPhone-Schlüsselbund fehlgeschlagen"
            addLog("Keychain-Speicherung fehlgeschlagen.")
            return
        }
        tuyaLocalKey = candidate
        hasLocalKey = true
        tuyaLoginKey = md5(Data(candidate.utf8.prefix(6)))
        tuyaSessionKey = nil
        localKeyInput = ""
        localKeyStatus = "Schlüssel sicher gespeichert · Geräteinfo kann abgefragt werden"
        addLog("Geräteschlüssel sicher im iPhone-Schlüsselbund gespeichert (Wert verborgen).")
    }

    func clearLocalKey() {
        _ = deleteKeychain()
        tuyaLocalKey = nil
        hasLocalKey = false
        tuyaLoginKey = nil
        tuyaSessionKey = nil
        localKeyInput = ""
        localKeyStatus = "Kein lokaler Geräteschlüssel hinterlegt"
        addLog("Gespeicherter Geräteschlüssel aus dem iPhone-Schlüsselbund entfernt.")
    }

    private func loadLocalKeyFromKeychain() {
        guard let key = readKeychain(), key.utf8.count == 16 else { return }
        tuyaLocalKey = key
        hasLocalKey = true
        tuyaLoginKey = md5(Data(key.utf8.prefix(6)))
        localKeyStatus = "Geräteschlüssel im iPhone-Schlüsselbund vorhanden"
    }

    private func storeKeychain(_ value: String) -> Bool {
        let data = Data(value.utf8)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: keychainService,
                                    kSecAttrAccount as String: keychainAccount]
        SecItemDelete(query as CFDictionary)
        var insert = query
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(insert as CFDictionary, nil) == errSecSuccess
    }

    private func readKeychain() -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: keychainService,
                                    kSecAttrAccount as String: keychainAccount,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func deleteKeychain() -> Bool {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: keychainService,
                                    kSecAttrAccount as String: keychainAccount]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    // Read-only Tuya v4 DEVICE_INFO request. Does not send PAIR, STATE_WRITE,
    // speed, lock, or configuration commands.
    func requestTuyaDeviceInfo() {
        guard let peripheral = activePeripheral else {
            addLog("Geräteinfo nicht möglich: erst mit dem Roller verbinden.")
            return
        }
        guard let localKey = tuyaLocalKey, localKey.utf8.count == 16,
              let loginKey = tuyaLoginKey else {
            addLog("Kein gültiger localKey im iPhone-Schlüsselbund. Der Testschlüssel 000000 wird bewusst nicht verwendet.")
            return
        }
        let expected = CBUUID(string: "00000001-0000-1001-8001-00805F9B07D0")
        guard let characteristic = peripheral.services?.flatMap({ $0.characteristics ?? [] })
            .first(where: { $0.uuid == expected }), characteristic.properties.contains(.write) || characteristic.properties.contains(.writeWithoutResponse) else {
            addLog("Tuya-Schreibmerkmal FD50/0001 nicht gefunden.")
            return
        }
        guard !tuyaWriteInProgress else { addLog("Tuya-Schreibvorgang läuft bereits."); return }
        do {
            let messageSequence = UInt8(tuyaSendSN & 0x0f)
            let plaintext = try makeTuyaPlaintext(command: 0x0000, payload: Data([0x00, 0x14]))
            let iv = randomBytes(count: 16)
            let ciphertext = try aesCBC(plaintext, key: loginKey, iv: iv, encrypt: true)
            let encryptedBlob = Data([0x04]) + iv + ciphertext
            pendingTuyaFragments = fragmentTuyaFrame(encryptedBlob, sequence: messageSequence)
            tuyaWriteCharacteristic = characteristic
            tuyaWriteInProgress = true
            addLog("Sende read-only DEVICE_INFO (0x0000) mit gespeichertem Schlüssel. Kein Pairing und keine Roller-Steuerung.")
            sendNextTuyaFragment(peripheral)
        } catch {
            tuyaWriteInProgress = false
            addLog("DEVICE_INFO konnte nicht erstellt werden: \(error.localizedDescription)")
        }
    }

    private func makeTuyaPlaintext(command: UInt16, payload: Data) throws -> Data {
        guard payload.count <= Int(UInt16.max) else { throw NSError(domain: "RCBTuya", code: 1, userInfo: [NSLocalizedDescriptionKey: "Tuya-Nutzdaten zu lang"]) }
        var body = Data()
        body.append(contentsOf: [UInt8((tuyaSendSN >> 24) & 0xff), UInt8((tuyaSendSN >> 16) & 0xff), UInt8((tuyaSendSN >> 8) & 0xff), UInt8(tuyaSendSN & 0xff)])
        body.append(contentsOf: [0, 0, 0, 0]) // ack_sn
        body.append(UInt8((command >> 8) & 0xff)); body.append(UInt8(command & 0xff))
        body.append(UInt8((payload.count >> 8) & 0xff)); body.append(UInt8(payload.count & 0xff))
        body.append(payload)
        let crc = crc16Modbus(body)
        body.append(UInt8((crc >> 8) & 0xff)); body.append(UInt8(crc & 0xff))
        while body.count % 16 != 0 { body.append(0) }
        tuyaSendSN &+= 1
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

    private func appendVarint(_ value: Int, to data: inout Data) {
        var remaining = value
        repeat {
            var byte = UInt8(remaining & 0x7f)
            remaining >>= 7
            if remaining > 0 { byte |= 0x80 }
            data.append(byte)
        } while remaining > 0
    }

    private func fragmentTuyaFrame(_ blob: Data, sequence: UInt8) -> [Data] {
        var first = Data([0x00])
        appendVarint(blob.count, to: &first)
        first.append(UInt8((0x04 << 4) | (sequence & 0x0f)))
        let firstCount = min(20 - first.count, blob.count)
        first.append(blob.prefix(firstCount))
        var offset = firstCount
        var fragments = [first]
        var fragmentNumber = 1
        while offset < blob.count {
            var fragment = Data()
            appendVarint(fragmentNumber, to: &fragment)
            let count = min(20 - fragment.count, blob.count - offset)
            fragment.append(blob[offset..<(offset + count)])
            fragments.append(fragment)
            offset += count
            fragmentNumber += 1
        }
        return fragments
    }

    private func sendNextTuyaFragment(_ peripheral: CBPeripheral) {
        guard let characteristic = tuyaWriteCharacteristic else {
            tuyaWriteInProgress = false
            pendingTuyaFragments.removeAll()
            addLog("Tuya-Schreibmerkmal nicht mehr verfügbar.")
            return
        }
        if characteristic.properties.contains(.write) {
            guard !pendingTuyaFragments.isEmpty else {
                tuyaWriteInProgress = false
                addLog("DEVICE_INFO-Fragmente vollständig gesendet. Warte auf die Geräteantwort.")
                return
            }
            let fragment = pendingTuyaFragments.removeFirst()
            peripheral.writeValue(fragment, for: characteristic, type: .withResponse)
            return // Continue from didWriteValueFor, one acknowledged fragment at a time.
        }
        guard characteristic.properties.contains(.writeWithoutResponse) else {
            tuyaWriteInProgress = false
            pendingTuyaFragments.removeAll()
            addLog("Tuya-Schreibmerkmal unterstützt kein Schreiben.")
            return
        }
        // Respect CoreBluetooth's transmit queue for write-without-response.
        while peripheral.canSendWriteWithoutResponse && !pendingTuyaFragments.isEmpty {
            let fragment = pendingTuyaFragments.removeFirst()
            peripheral.writeValue(fragment, for: characteristic, type: .withoutResponse)
        }
        if pendingTuyaFragments.isEmpty {
            tuyaWriteInProgress = false
            addLog("DEVICE_INFO-Fragmente vollständig gesendet. Warte auf die Geräteantwort.")
        }
        // If the queue is full, CoreBluetooth calls peripheralIsReady(toSendWriteWithoutResponse:).
    }

    private func processTuyaNotification(_ packet: Data) {
        guard let assembled = tuyaFragmentAssembler.append(packet) else { return }
        let blob = assembled.blob
        guard let security = blob.first else { return }
        let iv: Data
        let ciphertext: Data
        let key: Data?
        if security == 0 {
            iv = Data(); ciphertext = Data(blob.dropFirst()); key = nil
        } else {
            guard blob.count >= 33 else { addLog("Tuya-Frame zu kurz für IV und AES-Block."); return }
            iv = Data(blob[1..<17])
            ciphertext = Data(blob.dropFirst(17))
            switch security {
            case 0x04: key = tuyaLoginKey
            case 0x05: key = tuyaSessionKey
            default: key = nil
            }
        }
        if security != 0 && key == nil {
            if security == 0x05 {
                hasEncryptedTuyaTelemetry = true
                batteryStatus = "Verschlüsselte Daten empfangen · Sitzungsschlüssel fehlt"
            }
            addLog("Tuya-Frame vollständig zusammengesetzt: Security 0x\(String(format: "%02X", security)), Version/Seq 0x\(String(format: "%02X", assembled.versionSequence)); passender Schlüssel fehlt.")
            return
        }
        do {
            let plaintext = security == 0 ? ciphertext : try aesCBC(ciphertext, key: key!, iv: iv, encrypt: false)
            guard let decoded = decodeTuyaPlainPacket(plaintext) else {
                addLog("Tuya-Frame entschlüsselt, aber Header/CRC ungültig (Security 0x\(String(format: "%02X", security))).")
                return
            }
            handleTuyaPacket(decoded, security: security)
        } catch {
            addLog("Tuya-Entschlüsselung fehlgeschlagen (Security 0x\(String(format: "%02X", security))): \(error.localizedDescription)")
        }
    }

    private func decodeTuyaPlainPacket(_ input: Data) -> TuyaPlainPacket? {
        let bytes = [UInt8](input)
        guard bytes.count >= 14 else { return nil }
        let payloadLength = (Int(bytes[10]) << 8) | Int(bytes[11])
        let crcOffset = 12 + payloadLength
        guard crcOffset + 2 <= bytes.count else { return nil }
        let expectedCRC = (UInt16(bytes[crcOffset]) << 8) | UInt16(bytes[crcOffset + 1])
        let actualCRC = crc16Modbus(Data(bytes[0..<crcOffset]))
        guard expectedCRC == actualCRC else { return nil }
        let sendSN = (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
        let ackSN = (UInt32(bytes[4]) << 24) | (UInt32(bytes[5]) << 16) | (UInt32(bytes[6]) << 8) | UInt32(bytes[7])
        let command = (UInt16(bytes[8]) << 8) | UInt16(bytes[9])
        return TuyaPlainPacket(sendSN: sendSN, ackSN: ackSN, command: command, payload: Data(bytes[12..<crcOffset]))
    }

    private func handleTuyaPacket(_ packet: TuyaPlainPacket, security: UInt8) {
        addLog(String(format: "Tuya entschlüsselt: cmd 0x%04X · Nutzdaten %d B · Security 0x%02X · CRC OK", packet.command, packet.payload.count, security))
        switch packet.command {
        case 0x0000:
            guard packet.payload.count >= 12, let localKey = tuyaLocalKey else {
                addLog("DEVICE_INFO-Antwort zu kurz oder localKey fehlt.")
                return
            }
            let srand = Data(packet.payload[6..<12])
            var sessionSeed = Data(localKey.utf8.prefix(6))
            sessionSeed.append(srand)
            tuyaSessionKey = md5(sessionSeed)
            let boundFlag = packet.payload[5]
            localKeyStatus = "DEVICE_INFO erfolgreich · Sitzungsschlüssel abgeleitet · bound=\(boundFlag)"
            addLog("DEVICE_INFO erfolgreich. Sitzungsschlüssel abgeleitet; PAIR/STATE_QUERY wird nicht automatisch gesendet.")
        case 0x8006, 0x8007, 0x8001:
            let values = parseTuyaDatapoints(packet.payload, command: packet.command)
            if !values.isEmpty {
                decodedDPItems = values
                batteryStatus = "Daten entschlüsselt · Akku-DPID noch nicht zugeordnet"
                addLog("\(values.count) Tuya-Datenpunkte entschlüsselt. IDs werden noch nicht als Akku/Geschwindigkeit beschriftet, solange die RCB-Produktzuordnung fehlt.")
            } else {
                addLog("DP-Bericht empfangen, aber keine gültige KLV-Liste erkannt.")
            }
        default:
            addLog(String(format: "Tuya-Kommando 0x%04X empfangen.", packet.command))
        }
    }

    private func parseTuyaDatapoints(_ payload: Data, command: UInt16) -> [TuyaDPItem] {
        let bytes = [UInt8](payload)
        // Tuya v4 reports use a 7-byte header; the timed 0x8007 report adds 5 bytes.
        // Legacy 0x8001 uses the v3-style one-byte KLV length.
        let layouts: [(offset: Int, lengthWidth: Int)]
        switch command {
        case 0x8006: layouts = [(7, 2)]
        case 0x8007: layouts = [(12, 2)]
        case 0x8001: layouts = [(7, 1), (5, 1), (0, 1)]
        default: return []
        }
        for layout in layouts where layout.offset < bytes.count {
            var index = layout.offset
            var items: [TuyaDPItem] = []
            var valid = true
            while index < bytes.count {
                guard index + 2 + layout.lengthWidth <= bytes.count else { valid = false; break }
                let dpid = Int(bytes[index])
                let type = Int(bytes[index + 1])
                index += 2
                let length: Int
                if layout.lengthWidth == 2 {
                    length = (Int(bytes[index]) << 8) | Int(bytes[index + 1])
                    index += 2
                } else {
                    length = Int(bytes[index])
                    index += 1
                }
                guard index + length <= bytes.count else { valid = false; break }
                let raw = Data(bytes[index..<(index + length)])
                items.append(TuyaDPItem(id: dpid, dataType: type, rawHex: hex(raw), decodedValue: describeDPValue(type: type, data: raw)))
                index += length
            }
            if valid, index == bytes.count, !items.isEmpty { return items }
        }
        return []
    }

    private func describeDPValue(type: Int, data: Data) -> String {
        let bytes = [UInt8](data)
        switch type {
        case 0: return "RAW: " + hex(data)
        case 1: return (bytes.first ?? 0) == 0 ? "false" : "true"
        case 2, 4, 5:
            guard !bytes.isEmpty, bytes.count <= 8 else { return hex(data) }
            var unsigned: UInt64 = 0
            for byte in bytes { unsigned = (unsigned << 8) | UInt64(byte) }
            if type == 2 {
                let signed = Int64(bitPattern: unsigned)
                if bytes.count < 8, bytes[0] & 0x80 != 0 {
                    return String(signed - Int64(1 << (bytes.count * 8)))
                }
                return String(signed)
            }
            return String(unsigned)
        case 3: return String(data: data, encoding: .utf8) ?? hex(data)
        default: return hex(data)
        }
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
            capturedBLEFrames.removeAll()
            decodedDPItems.removeAll()
            tuyaFragmentAssembler.reset()
            tuyaSessionKey = nil
            tuyaWriteCharacteristic = nil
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
            batteryPercent = nil
            hasEncryptedTuyaTelemetry = false
            decodedDPItems.removeAll()
            tuyaSessionKey = nil
            tuyaFragmentAssembler.reset()
            batteryStatus = "Noch keine entschlüsselten Roller-Akkudaten"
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
            if !data.isEmpty {
                let stamp = ISO8601DateFormatter().string(from: Date())
                capturedBLEFrames.insert("[\(stamp)] characteristic=\(id) service=\(characteristic.service?.uuid.uuidString ?? "?") bytes=\(data.count) hex=\(hex(data))", at: 0)
                if capturedBLEFrames.count > 500 { capturedBLEFrames.removeLast(capturedBLEFrames.count - 500) }
            }
            if characteristic.service?.uuid == CBUUID(string: "0000FD50-0000-1000-8000-00805F9B34FB") ||
                characteristic.uuid == CBUUID(string: "00000002-0000-1001-8001-00805F9B07D0") {
                processTuyaNotification(data)
            }
        }
    }

    nonisolated func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        Task { @MainActor in
            guard tuyaWriteInProgress else { return }
            sendNextTuyaFragment(peripheral)
        }
    }

    @objc nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        Task { @MainActor in
            if let error {
                tuyaWriteInProgress = false
                pendingTuyaFragments.removeAll()
                addLog("Tuya-Schreibfehler: \(error.localizedDescription)")
            } else if characteristic.uuid == tuyaWriteCharacteristic?.uuid {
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


extension ScooterBluetooth: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let authorization = manager.authorizationStatus
        Task { @MainActor [weak self] in
            self?.applyLocationAuthorization(authorization)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        let speedMetersPerSecond = location.speed
        let horizontalAccuracy = location.horizontalAccuracy
        let timestamp = location.timestamp
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard Date().timeIntervalSince(timestamp) <= 10,
                  horizontalAccuracy >= 0,
                  horizontalAccuracy <= 50 else {
                self.gpsStatus = "GPS-Signal zu ungenau"
                return
            }
            guard speedMetersPerSecond >= 0 else {
                self.gpsStatus = "Warte auf Geschwindigkeitsmessung …"
                return
            }
            self.gpsSpeedKmh = max(0, speedMetersPerSecond * 3.6)
            self.gpsStatus = "GPS live · Genauigkeit ca. \(Int(horizontalAccuracy)) m"
            self.isGPSRunning = true
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let message = error.localizedDescription
        Task { @MainActor [weak self] in
            self?.gpsStatus = "GPS-Fehler: \(message)"
            self?.isGPSRunning = false
        }
    }
}
