# Analyse der hochgeladenen RCB-App (XAPK 1.1.4)

## Identität der Datei

Aus `manifest.json` der XAPK:

- Anzeigename: `RCB`
- Android-Paket: `com.rcb.ytd`
- Version: `1.1.4` (versionCode `6`)
- minSdk: 24
- targetSdk: 36

Die XAPK enthält die Basis-APK `com.rcb.ytd.apk` und einen ARMv7-Split.

## Im DEX nachgewiesene Klassen und Datenfelder

In `classes10.dex` wurden unter anderem folgende Klassen gefunden:

- `com.thingclips.smart.outdoor.device.provider.EbikeDeviceProvider`
- `com.thingclips.smart.outdoor.device.model.DeviceDisplayModel`
- `com.thingclips.smart.outdoor.device.bean.DeviceDisplayUIBean`
- `com.thingclips.smart.outdoor.utils.DeviceDisplayDPCodes`

Die generische Outdoor-Datenpunktliste enthält diese Codes:

- `dp_speed`
- `dp_battery_percentage`
- `dp_endurance_mileage`
- `dp_mileage_once`
- `dp_mileage_total`
- `dp_avgspeed_once`
- `dp_power_current`

`DeviceDisplayModel` enthält Referenzen auf `devId` und `dpCodeAndValue`. Das passt zu einer Verarbeitung von Datenpunkt-Codes und -Werten, die anhand der konkreten Gerätedaten bereitgestellt werden.

Im allgemeinen Tuya-SDK enthält `DeviceRespBean` Getter für `getLocalKey()` und `getSecKey()`. Das sind Felder des SDK-Datenmodells. Sie beweisen nicht, dass der konkrete Rollerschlüssel in der APK-Datei eingebettet ist.

## Was die APK nicht hergibt

In den eingebetteten Assets und den untersuchten DEX-Strings wurde keine eindeutige EV10K-Pro-Tabelle gefunden, die numerische DPID-Nummern mit `dp_speed`, `dp_battery_percentage` usw. verbindet. Es wurde auch kein persönlicher 16-stelliger localKey des Rollers gefunden.

Die gefundenen Code-Namen gehören zum generischen Tuya-Outdoor-Modul. Die RCB-App kann das konkrete Mapping und Geräteschlüssel zur Laufzeit über die Geräte-/Cloud-Daten beziehen. Der Quellcode der APK ist obfuskiert; diese Untersuchung basiert auf XAPK-Metadaten, DEX-Klassen-/Methodenmetadaten, DEX-Strings und eingebetteten JSON-/JS-Assets, nicht auf einer vollständigen Wiederherstellung des ursprünglichen Hersteller-Quellcodes.

## Prüfung des früher geposteten BLE-Frames

Der gepostete Anfang `00 31 40` bedeutet im Tuya-v4-Transport: Fragmentnummer `0`, deklarierte Blob-Länge `0x31` (= 49 Bytes), Protokoll-/Sequenzbyte `0x40`. In der geposteten Hex-Zeile stehen nach diesem 3-Byte-Header jedoch nur 47 Bytes. Die Zeile ist daher zwei Bytes kürzer als die deklarierte Blob-Länge und kann allein nicht vollständig entschlüsselt werden. Das kann durch einen abgeschnittenen Export oder fehlende Folgefragmente verursacht sein.

## Was v1.3 im iOS-Projekt umsetzt

- Liest die Tuya-v4-Fragmentierung ein und setzt Folgepakete zusammen.
- Prüft die Länge, den Tuya-Header und CRC16-Modbus.
- Kann Security `0x04` mit `MD5(localKey[0...5])` entschlüsseln.
- Leitet nach erfolgreicher `DEVICE_INFO`-Antwort einen möglichen Session-Key aus den ersten sechs localKey-Zeichen und den sechs `srand`-Bytes ab.
- Versucht nachgelagerte Security-`0x05`-Frames mit diesem Schlüssel zu entschlüsseln; die CRC-Prüfung zeigt, ob die Ableitung für diesen Roller tatsächlich stimmt.
- Zeigt DP/KLV-Werte zunächst mit ihrer numerischen DPID an; unbekannte DPID-Nummern werden nicht als Geschwindigkeit oder Akku geraten.
- Speichert den localKey nur im iOS-Schlüsselbund und exportiert ihn nicht.

Die App sendet in dieser Version ausschließlich `DEVICE_INFO` (Kommando `0x0000`) als lesende Abfrage. Sie sendet kein `PAIR`, kein `STATE_QUERY` und keine Schreib-/Steuerbefehle. Daher ist die automatische Live-Anzeige von Akku und Controller-Geschwindigkeit noch nicht bestätigt.

## Referenz für das Tuya-Transportformat

Die Implementierung orientiert sich an der öffentlich verfügbaren, reverse-engineered Beschreibung:

https://github.com/svnmsc/tuya-ble-v4/blob/main/docs/protocol-v4.md

Sie dokumentiert FD50-GATT, Fragment-Reassembly, Security-Flags, AES-CBC, CRC16 und die DP/KLV-Struktur. Das ist keine EV10K-Pro-Herstellerspezifikation.
