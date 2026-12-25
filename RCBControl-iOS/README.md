# RCB Control – iOS Xcode-Projekt

## Enthalten
- SwiftUI-Oberfläche
- CoreBluetooth BLE-Suche und Verbindungsaufbau
- Erkennung von GATT-Diensten und Merkmalen
- Lesen von lesbaren Merkmalen und Aktivieren von Notify/Indicate
- Diagnoseprotokoll mit Rohdaten (Hex)

## Öffnen
1. `RCBControl.xcodeproj` in Xcode öffnen.
2. Unter **Signing & Capabilities** ein eigenes Team auswählen.
3. Ein eindeutiges Bundle Identifier setzen (z. B. `de.example.rcbcontrol`).
4. iPhone als Zielgerät auswählen und starten.

## Wichtige technische Grenze
Dieses Projekt kann BLE-Geräte finden und deren GATT-Struktur auslesen. Für die Anzeige von Akku-Prozent, Geschwindigkeit, Fehlercodes und für unterstützte Roller-Einstellungen muss das proprietäre BLE-Protokoll des konkreten EV10K-PRO-Controllers bekannt sein. UUIDs und Datenformate werden nicht geraten. Es werden keine unbekannten Schreibbefehle gesendet.

## Datenschutz
Die App fragt nur nach Bluetooth-Nutzung und speichert oder überträgt keine Gerätekennungen an einen Server.
