import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var bluetooth: ScooterBluetooth

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    connectionCard
                    telemetryCards
                    gpsCard
                    localKeyCard

                    if !bluetooth.devices.isEmpty {
                        devicesCard
                    }

                    diagnostics

                    Text("Hinweis: Die GPS-Geschwindigkeit kommt vom iPhone und ist kein vom Controller gemessener Wert. Der Roller-Akku wird erst angezeigt, wenn die verschlüsselten RCB/Tuya-Daten mit dem passenden Geräteschlüssel entschlüsselt werden können. Es werden keine erfundenen Akkuwerte angezeigt.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
                }
                .padding(16)
            }
            .background(Color(uiColor: .systemBackground))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("RCB CONTROL")
                        .font(.headline.weight(.bold))
                        .tracking(1.2)
                }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text("EV10K PRO")
                    .font(.title2.weight(.bold))
                Text("Live-Dashboard")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 6) {
                Circle()
                    .fill(bluetooth.connectedName == nil ? Color.orange : Color.green)
                    .frame(width: 8, height: 8)
                Text(bluetooth.connectedName == nil ? "Nicht verbunden" : "Verbunden")
                    .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
        }
    }

    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Bluetooth", systemImage: "dot.radiowaves.left.and.right")
                    .font(.headline)
                Spacer()
                Text(bluetooth.bluetoothState)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(bluetooth.connectedName ?? "Kein Roller verbunden")
                        .font(.subheadline.weight(.semibold))
                    Text(bluetooth.status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if bluetooth.connectedName != nil {
                    Button("Trennen", role: .destructive) {
                        bluetooth.disconnect()
                    }
                    .font(.caption.weight(.semibold))
                }
            }

            Button {
                bluetooth.scan()
            } label: {
                Label("Roller suchen", systemImage: "magnifyingglass")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22))
    }

    private var telemetryCards: some View {
        HStack(spacing: 12) {
            speedCard
            batteryCard
        }
        .frame(maxWidth: .infinity)
    }

    private var speedCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Geschwindigkeit", systemImage: "speedometer")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(speedValue)
                    .font(.system(size: 48, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                Text("km/h")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            Text(bluetooth.gpsSpeedKmh == nil ? "GPS noch nicht gestartet" : "GPS vom iPhone")
                .font(.caption2.weight(.medium))
                .foregroundStyle(bluetooth.gpsSpeedKmh == nil ? Color.secondary : Color.green)
        }
        .frame(maxWidth: .infinity, minHeight: 142, alignment: .leading)
        .padding(14)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22))
    }

    private var batteryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Roller-Akku", systemImage: "battery.100percent")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(batteryValue)
                    .font(.system(size: 43, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                if bluetooth.batteryPercent != nil {
                    Text("%")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }

            Text(bluetooth.batteryStatus)
                .font(.caption2.weight(.medium))
                .foregroundStyle(bluetooth.batteryPercent == nil ? .orange : .green)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 142, alignment: .leading)
        .padding(14)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22))
    }

    private var gpsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("GPS-Geschwindigkeit", systemImage: "location.fill")
                    .font(.headline)
                Spacer()
                Text(bluetooth.gpsStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text("Damit zeigt die App schon jetzt eine Live-Geschwindigkeit über das iPhone an. Für die echte Controller-Geschwindigkeit muss noch die verschlüsselte Roller-Telemetrie entschlüsselt werden.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                if bluetooth.isGPSRunning {
                    bluetooth.stopGPSSpeed()
                } else {
                    bluetooth.startGPSSpeed()
                }
            } label: {
                Label(bluetooth.isGPSRunning ? "GPS stoppen" : "GPS-Geschwindigkeit aktivieren",
                      systemImage: bluetooth.isGPSRunning ? "location.slash" : "location.fill")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.bordered)
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22))
    }

    private var localKeyCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Tuya-Schlüssel / Geräte-Handshake", systemImage: "key.horizontal")
                .font(.headline)
            Text("Die RCB-APK enthält das Tuya-Outdoor-Modul. Für die verschlüsselten 0x05-Telegramme braucht die App trotzdem den individuellen 16-stelligen localKey deines Rollers.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SecureField("16-stelliger localKey", text: $bluetooth.localKeyInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textContentType(.password)
                .font(.system(.body, design: .monospaced))
                .padding(11)
                .background(Color(uiColor: .tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
            Button {
                bluetooth.saveLocalKey()
            } label: {
                Label("Schlüssel sicher speichern", systemImage: "lock.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(bluetooth.localKeyInput.utf8.count != 16)

            Text(bluetooth.localKeyStatus)
                .font(.caption)
                .foregroundStyle(bluetooth.localKeyStatus.contains("erfolgreich") || bluetooth.localKeyStatus.contains("vorhanden") || bluetooth.localKeyStatus.contains("gespeichert") ? .green : .gray)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                bluetooth.requestTuyaDeviceInfo()
            } label: {
                Label("Read-only Geräteinfo abfragen", systemImage: "antenna.radiowaves.left.and.right")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(bluetooth.connectedName == nil || !bluetooth.hasLocalKey)

            Button("Gespeicherten Schlüssel löschen", role: .destructive) {
                bluetooth.clearLocalKey()
            }
            .font(.caption)
            .disabled(!bluetooth.hasLocalKey)

            Text("Der localKey ist nicht dein RCB-App-Passwort. Er wird nur lokal im iPhone-Schlüsselbund gespeichert. Diese Version sendet kein PAIR und keine Fahr- oder Tuningbefehle.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22))
    }

    private var devicesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Gefundene Geräte")
                .font(.headline)
            ForEach(bluetooth.devices, id: \.id) { device in
                Button {
                    bluetooth.connect(device.id)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(device.name)
                                .font(.subheadline.weight(.semibold))
                            Text(device.id.uuidString)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(device.rssi) dBm")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if device.id != bluetooth.devices.last?.id {
                    Divider()
                }
            }
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22))
    }

    private var diagnostics: some View {
        DisclosureGroup("Bluetooth-Diagnose und Rohdaten") {
            VStack(alignment: .leading, spacing: 12) {
                Text("Der Roller meldet Tuya-BLE-v4-Daten mit Sicherheitskennung 0x05. Diese Nutzdaten sind verschlüsselt. Ohne den passenden Geräteschlüssel lassen sich daraus Akku und Controller-km/h nicht zuverlässig auslesen.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if !bluetooth.decodedDPItems.isEmpty {
                    Text("Entschlüsselte Datenpunkte (noch ohne RCB-Zuordnung)")
                        .font(.subheadline.weight(.semibold))
                    ForEach(bluetooth.decodedDPItems) { dp in
                        HStack(alignment: .top) {
                            Text("DP \(dp.id) · Typ \(dp.dataType)")
                                .font(.caption.monospaced().weight(.semibold))
                            Spacer()
                            Text(dp.decodedValue)
                                .font(.caption.monospaced())
                                .multilineTextAlignment(.trailing)
                                .textSelection(.enabled)
                        }
                    }
                }

                ForEach(bluetooth.characteristics) { item in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.id)
                            .font(.caption.monospaced().weight(.semibold))
                            .textSelection(.enabled)
                        Text("Dienst: \(item.service)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text("\(item.properties) · Notify: \(item.notifyStatus) · Updates: \(item.updateCount)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(item.value)
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                        HStack {
                            if item.properties.contains("Notify") || item.properties.contains("Indicate") {
                                Button("Notify aktivieren") { bluetooth.enableNotifications(item.id) }
                            }
                            if item.properties.contains("Read") {
                                Button("Erneut lesen") { bluetooth.read(item.id) }
                            }
                        }
                        .font(.caption2)
                    }
                    .padding(.vertical, 6)
                    Divider()
                }

                ShareLink(item: bluetooth.captureExportText, subject: Text("RCB BLE-Mitschnitt"), preview: SharePreview("RCB BLE-Mitschnitt")) {
                    Label("BLE-Rohdaten teilen (\(bluetooth.capturedBLEFrames.count) Pakete)", systemImage: "square.and.arrow.up")
                }
                .font(.caption.weight(.semibold))
                .disabled(bluetooth.capturedBLEFrames.isEmpty)

                if !bluetooth.log.isEmpty {
                    Text("Verbindungsprotokoll")
                        .font(.subheadline.weight(.semibold))
                    ForEach(Array(bluetooth.log.prefix(12).enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
            }
            .padding(.top, 10)
        }
        .font(.headline)
        .padding(16)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22))
    }

    private var speedValue: String {
        guard let speed = bluetooth.gpsSpeedKmh else { return "—" }
        return String(format: "%.0f", speed)
    }

    private var batteryValue: String {
        guard let battery = bluetooth.batteryPercent else { return "—" }
        return String(battery)
    }
}
