RCB EV10K Pro – iOS Wrapper für iPhone

Dieses Xcode-Projekt verpackt die bisherige Web-Diagnoseoberfläche (v5) als iOS-App und stellt Web Bluetooth über CoreBluetooth bereit. Deployment Target: iOS 16.

BUILD MIT CODEMAGIC
1. Den ZIP-Inhalt in ein GitHub-Repository laden.
2. Repository in Codemagic verbinden.
3. Workflow „ios-ipa“ auswählen (codemagic.yaml liegt im Projekt-Root).
4. Für den hier konfigurierten unsigned Build wird eine nicht signierte IPA erzeugt. Zum Installieren auf dem iPhone muss sie anschließend mit einem passenden Signatur-/Sideload-Verfahren signiert werden.

WICHTIG
- Das ist ein iOS-Projekt, keine fertige/signierte IPA.
- BLE-Verbindung und GATT-Bridge sind implementiert, müssen aber am echten EV10K Pro getestet werden.
- Das ursprüngliche HTML und die Diagnose-/DP-Analyse wurden unverändert übernommen.
- Die bestehende Web-Oberfläche enthält auch Schaltflächen für Schreibaktionen. Bitte diese nicht benutzen; das Projekt wurde nicht als sichere Tuning-App ausgelegt.
- Das PAIR-Profil kann weiterhin über die in der Webseite vorgesehene Importfunktion geladen werden. Die lokale PC-Server-Funktion ist nicht Teil dieser iOS-App.
