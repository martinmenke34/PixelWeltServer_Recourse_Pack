import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var bluetooth: ScooterBluetooth

    var body: some View {
        NavigationStack {
            List {
                Section("RCB Control") {
                    Label(bluetooth.bluetoothState, systemImage: "dot.radiowaves.left.and.right")
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(bluetooth.connectedName ?? "Kein Roller verbunden").font(.headline)
                            Text(bluetooth.status).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if bluetooth.connectedName != nil {
                            Button("Trennen", role: .destructive) { bluetooth.disconnect() }
                        }
                    }
                    Button { bluetooth.scan() } label: {
                        Label("Bluetooth-Geräte suchen", systemImage: "magnifyingglass")
                    }
                }

                Section("Gefundene Geräte") {
                    if bluetooth.devices.isEmpty {
                        Text("Noch keine Geräte gefunden. Roller einschalten und Suche starten.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(bluetooth.devices, id: \.id) { device in
                        Button { bluetooth.connect(device.id) } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(device.name).foregroundStyle(.primary)
                                    Text(device.id.uuidString).font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("\(device.rssi) dBm").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                Section("Tuya-Protokolltest (nur lesen)") {
                    Text("Sendet eine einzelne DEVICE_INFO-Anfrage mit dem Tuya-Standard-Testschlüssel 000000. Bei einem bereits gebundenen Roller kann die Anfrage abgelehnt werden. Es werden keine Fahr-, Tuning- oder Pairing-Befehle gesendet.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button {
                        bluetooth.probeTuyaDeviceInfo()
                    } label: {
                        Label("Geräteinformationen abfragen", systemImage: "antenna.radiowaves.left.and.right")
                    }
                    .disabled(bluetooth.connectedName == nil)
                }

                Section("Geräteinformationen") {
                    Button {
                        bluetooth.probeTuyaDeviceInfo()
                    } label: {
                        Label("Geräteinformationen abfragen", systemImage: "info.circle")
                    }
                    .disabled(bluetooth.connectedName == nil)
                    Text("Sendet eine reine Geräteinfo-Testanfrage. Ob der Roller dieses Protokoll akzeptiert, ist noch nicht bestätigt.")
                        .font(.footnote).foregroundStyle(.secondary)
                }

                Section("Bluetooth-Daten / Diagnose") {
                    if bluetooth.characteristics.isEmpty {
                        Text("Nach dem Verbinden werden die verfügbaren Dienste und Merkmale hier angezeigt.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(bluetooth.characteristics) { item in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(item.id).font(.system(.subheadline, design: .monospaced))
                            Text("Dienst: \(item.service)").font(.caption2).foregroundStyle(.secondary)
                            Text(item.properties).font(.caption).foregroundStyle(.secondary)
                            Text("Notify: \(item.notifyStatus) · Updates: \(item.updateCount)")
                                .font(.caption).foregroundStyle(.secondary)
                            Text("Letztes Update: \(item.lastUpdated)")
                                .font(.caption2).foregroundStyle(.secondary)
                            Text(item.value).font(.caption.monospaced()).textSelection(.enabled)
                            HStack {
                                if item.properties.contains("Notify") || item.properties.contains("Indicate") {
                                    Button("Notify aktivieren") { bluetooth.enableNotifications(item.id) }
                                        .font(.caption)
                                }
                                if item.properties.contains("Read") {
                                    Button("Erneut lesen") { bluetooth.read(item.id) }
                                        .font(.caption)
                                }
                            }
                        }.padding(.vertical, 3)
                    }
                }

                Section("Verbindungsprotokoll") {
                    if bluetooth.log.isEmpty { Text("Noch keine Meldungen.").foregroundStyle(.secondary) }
                    ForEach(Array(bluetooth.log.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
                    }
                }

                Section {
                    Text("Hinweis: Diese Version sucht Bluetooth-Geräte, verbindet sich und zeigt BLE-Rohdaten sowie den Notify-Status und die Anzahl empfangener Updates. Die Zuordnung zu Akkustand, km/h und Fahrmodus benötigt das spezifische RCB-Protokoll. Sie verändert keine Geschwindigkeitsbegrenzung und sendet keine unbekannten Steuerbefehle.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("RCB Control")
        }
    }
}
