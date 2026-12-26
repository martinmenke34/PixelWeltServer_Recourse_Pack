# RCB Control – EV10K Pro Dashboard (v1.3)

## Enthalten
- SwiftUI-Dashboard für den RCB EV10K Pro.
- Bluetooth-Scan, Verbindung und Anzeige der GATT-Dienste/Merkmale.
- Aufzeichnung und Export von bis zu 500 BLE-Benachrichtigungen.
- Tuya BLE v4 Fragment-Reassembly (erste und Folgepakete).
- AES-128-CBC-Entschlüsselung mit Login-Key (`0x04`) und abgeleitetem Session-Key (`0x05`).
- CRC16-Modbus-Prüfung der entschlüsselten Nachrichten.
- Read-only `DEVICE_INFO`-Abfrage mit einem eingegebenen localKey.
- Auslesen und Anzeige generischer DP/KLV-Werte, sofern echte Nutzdaten entschlüsselt wurden.
- Schlüssel wird ausschließlich im iOS-Schlüsselbund gespeichert; Rohdatenexport enthält keine Schlüssel.
- GPS-Geschwindigkeit bleibt als iPhone-GPS-Wert klar gekennzeichnet.

## Erkenntnisse aus der hochgeladenen RCB-XAPK 1.1.4
- Paketname laut XAPK-Manifest: `com.rcb.ytd`, Version `1.1.4`.
- In `classes10.dex` sind u. a. `EbikeDeviceProvider`, `DeviceDisplayModel`, `DeviceDisplayUIBean` und `DeviceDisplayDPCodes` enthalten.
- Die generischen Outdoor-DP-Codes enthalten unter anderem `dp_speed`, `dp_battery_percentage`, `dp_endurance_mileage`, `dp_mileage_once`, `dp_mileage_total`, `dp_avgspeed_once` und `dp_power_current`.
- `DeviceDisplayModel` verarbeitet `devId` und `dpCodeAndValue`; das passt zu einer dynamischen Zuordnung über die Gerätedaten.
- Das allgemeine Tuya-SDK enthält `DeviceRespBean.getLocalKey()` und `getSecKey()`. Das sind Modell-/SDK-Felder, nicht der persönliche Schlüssel deines Rollers.
- In der APK wurde kein konkreter 16-stelliger localKey und keine gesicherte EV10K-Pro-Zuordnung von DP-Code zu numerischer DPID gefunden.

Die gefundenen `dp_*`-Namen sind generische Datenpunkt-Codes des Tuya-Outdoor-Moduls. Sie belegen nicht, dass die numerischen DPID-Nummern des EV10K Pro bekannt sind. Die App zeigt unbekannte DPs daher zunächst als `DP n` statt Akku oder Geschwindigkeit zu raten.

## Wichtige Grenze / nächster fehlender Baustein
Für den bereits gebundenen Roller wurde im früheren Mitschnitt ein Tuya-v4-Frame mit Security `0x05` beobachtet. `0x05` nutzt den Session-Key. Zur Ableitung wird der echte localKey und die `srand6`-Zufallsfolge aus einer gültig entschlüsselten `DEVICE_INFO`-Antwort benötigt.

Die App kann mit dieser Version eine `DEVICE_INFO`-Abfrage (cmd `0x0000`, Security `0x04`, Nutzdaten `00 14`) senden und deren Antwort entschlüsseln, wenn der richtige 16-stellige localKey vorliegt. Sie sendet bewusst **kein** `PAIR` und keine `STATE_QUERY`-Anfrage. Die öffentlich dokumentierte Tuya-v4-Lese-Sequenz beschreibt `PAIR` als Session-Aktivierung und `STATE_QUERY` als DP-Abfrage. Diese Schritte sind hier noch nicht implementiert, weil dazu weitere gerätespezifische Pairing-Parameter fehlen und die Zuordnung zum EV10K Pro erst verifiziert werden muss.

**Ergebnis:** v1.3 ist ein deutlich verbesserter, read-only Diagnose- und Entschlüsselungs-Client. Sie garantiert noch keine Live-Akku- oder Controller-km/h-Anzeige. Ohne den gerätespezifischen Schlüssel und die numerische DP-Zuordnung wäre das vorgetäuscht.

## Installation / Build
1. ZIP entpacken und `RCBControl.xcodeproj` mit Xcode auf einem Mac öffnen.
2. Unter **Signing & Capabilities** ein Apple-Team auswählen. Für die direkte Installation auf ein eigenes iPhone kann Xcode ein kostenloses Personal Team verwenden; das ist nicht dasselbe wie App-Store-Verteilung.
3. Falls erforderlich, die Bundle-ID `de.example.rcbcontrol` auf eine eindeutige eigene ID ändern.
4. iPhone als Zielgerät auswählen, Bluetooth freigeben und starten.
5. Die RCB-App vollständig schließen, den Roller in RCBControl verbinden und – sobald der echte 16-stellige Tuya-localKey bekannt ist – ihn in der Schlüsselkarte lokal speichern. Anschließend die Read-only Geräteinfo-Abfrage ausführen. Bei Codemagic muss außerdem eine für die gewählte Installationsart gültige Apple-Signierung hinterlegt sein; ein kostenloses Personal Team lässt sich am einfachsten direkt in Xcode auf einem Mac verwenden.

**Wichtig:** Der localKey ist nicht dein RCB-App-Passwort. Nicht hier im Chat posten. Diese Version sendet keine Fahr-, Tuning-, Sperr-, Entsperr- oder Motorsteuerbefehle.

## Technische Referenz
Die Tuya-v4-Details (FD50-GATT, Fragmentierung, Security-Flags, AES-CBC, CRC16 und DP/KLV-Struktur) basieren auf der öffentlich einsehbaren, reverse-engineered Protokollbeschreibung unter:
https://github.com/svnmsc/tuya-ble-v4/blob/main/docs/protocol-v4.md

Das ist eine technische Referenz, keine Bestätigung der EV10K-Pro-Herstellerspezifikation.
