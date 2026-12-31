RCB EV10K Pro – iOS-Diagnose-App (Xcode / Codemagic)
====================================================

DAS WAR DER FEHLER IM VORHERIGEN PAKET
Der alte Workflow hat Fehler beim Xcode-Build nicht zuverlässig abgebrochen.
Dadurch konnte eine ZIP-Datei mit einem leeren Ordner "Payload/" als scheinbare
IPA entstehen. Genau das verursacht Installer-Fehler wie:
no_app_root: Payload/

DIESES PAKET IST KORRIGIERT
- Das Xcode-Projekt und codemagic.yaml liegen direkt im ZIP-Stamm.
- Ein explizites, geteiltes Xcode-Scheme "RCBDiagnose" ist enthalten.
- Der Build bricht bei jedem Xcode-Fehler ab.
- Vor dem ZIPpen werden App-Bundle, Info.plist und App-Executable geprüft.
- Danach wird die IPA erneut geöffnet und geprüft, ob
  Payload/RCBDiagnose.app/Info.plist und die ausführbare App-Datei darin liegen.
- Die vier Web-Dateien aus deiner v5-Version liegen im App-Bundle unter web/.
- CoreBluetooth wird in der iOS-App als Brücke für die FD50-Verbindung verwendet.

IPA ERZEUGEN
1. Dieses ZIP entpacken.
2. Den INHALT des entpackten Ordners direkt in das Stammverzeichnis eines
   GitHub-Repositories hochladen. Dort müssen codemagic.yaml und
   RCB_EV10K_iOS.xcodeproj direkt sichtbar sein.
3. Das Repository in Codemagic verbinden.
4. Workflow "ios-ipa" starten.
5. Nur die Datei "RCBDiagnose-unsigned.ipa" aus den Build-Artefakten herunterladen.
6. Diese .ipa in AltStore/SideStore auswählen. Nicht dieses Projekt-ZIP,
   nicht die Xcode-Projektdatei und nicht den Build-Ordner installieren.

WICHTIG ZUR SIGNIERUNG
Diese Pipeline erzeugt eine korrekt strukturierte, aber nicht signierte IPA.
AltStore/SideStore muss sie beim Installieren mit deinem Apple-Konto signieren.
Für eine direkte Installation ohne AltStore/SideStore ist ein passendes
Signatur- und Provisioning-Profil erforderlich.

PAIR-PROFIL
In der iOS-App das PAIR-Profil über die Datei-Auswahl der Webseite laden.
Der Windows-Lokalserver aus dem ursprünglichen PC-Paket gehört nicht zu dieser
reinen iPhone-App; die lokale Importdatei ist deshalb der vorgesehene Weg.

EINSCHRÄNKUNGEN / TESTSTATUS
- Dieses Arbeitsverzeichnis wurde hier auf Dateistruktur und Paketierungslogik
  geprüft. Es wurde nicht mit Xcode kompiliert, weil diese Umgebung kein macOS
  und kein Xcode enthält.
- Die BLE-Verbindung muss nach dem Codemagic-Build am echten Roller getestet
  werden. Der iOS-Build allein beweist noch nicht, dass die Roller-Kommunikation
  in jeder Situation funktioniert.
- Mindestversion: iOS 16.
