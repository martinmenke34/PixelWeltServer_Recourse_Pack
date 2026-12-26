# Version 1.3 (Build 3)

- Entfernt den alten `000000`-Testschlüssel-Probe-Button.
- Ergänzt sichere localKey-Eingabe und Speicherung im iOS-Schlüsselbund.
- Ergänzt read-only Tuya-v4-DEVICE_INFO-Abfrage mit dem echten Login-Key.
- Ergänzt Reassembly eingehender Tuya-BLE-v4-Fragmente.
- Ergänzt AES-CBC-Entschlüsselung für Security `0x04` und `0x05` sowie CRC16-Prüfung.
- Leitet nach erfolgreicher DEVICE_INFO-Antwort den Session-Key aus localKey-Präfix und srand6 ab.
- Ergänzt defensive DP/KLV-Erkennung und Rohwertanzeige ohne erfundene DPID-Namen.
- Rohdatenexport enthält keine gespeicherten Schlüssel.
- Kein PAIR, STATE_WRITE, Tuning oder Steuerbefehl.


## Build-Fix (26.12.2026)
- SwiftUI-Typfehler in der GPS-Geschwindigkeitskarte behoben: beide Zweige des `foregroundStyle`-Ternärs verwenden explizit `Color`.
