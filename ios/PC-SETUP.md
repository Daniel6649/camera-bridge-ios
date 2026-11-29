# Windows-Receiver aus der iPhone-App einrichten

Beim Öffnen wartet die iPhone-App auf die Kennung des gestarteten Windows-Receivers.
Die Kennung wird im vorhandenen Handshake über USB oder WLAN übertragen.
Beide Geräte müssen denselben Verbindungsmodus wählen. Für die automatische
Erkennung muss die iPhone-Kamera gestartet sein. Wenn nach zwölf Sekunden
keine Antwort vorliegt, erscheint die Installationsfrage höchstens einmal
pro Tag. Die Installationshilfe bleibt unter **Start & Bildschirm** erreichbar.

## Paket und Downloadserver

Im Windows-Quellordner einen Receiver-Build und anschließend die Setup-Dateien erzeugen.

```powershell
npm run package
python tools/pc-setup/package-setup.py ../app/iVCamReceiver-win32-x64 ../distribution
```

`pc-setup.json` und `CameraBridge-Receiver-Setup.zip` nebeneinander über HTTPS
bereitstellen und `PC_SETUP_MANIFEST_URL` auf die vollständige Manifest-URL
setzen. Das Manifest enthält die Paketversion und den SHA-256-Prüfwert.
Unter Windows die gesamte ZIP entpacken und `Installieren.cmd` starten.
Das Setup prüft den Installationsordner des aktuellen Windows-Kontos und
installiert nach Bestätigung. FFmpeg und für den USB-Betrieb Apple Devices
werden separat installiert.

Für USB kann das iPhone das Paket herunterladen und für Apple Devices
bereitstellen. Ein vollständig offline nutzbarer Test-Build kann die ZIP
direkt mitliefern. Das vergrößert die IPA um die Paketgröße.

```bash
PC_SETUP_MANIFEST_URL=https://download.example.org/camera-bridge/pc-setup.json \
  bash ios/scripts/build-unsigned-ipa.sh

PC_SETUP_OFFLINE_ZIP=/path/to/CameraBridge-Receiver-Setup.zip \
  bash ios/scripts/build-unsigned-ipa.sh
```

## Abschalten und entfernen

Auf dem iPhone kann ein heruntergeladenes Paket in der Installationshilfe entfernt
werden. Zum Abschalten im Xcode-Ziel die Kompilierbedingung
`CAMERA_BRIDGE_PC_SETUP` sowie die beiden Info.plist-Einträge
`PCSetupManifestURL` und `UIFileSharingEnabled` entfernen. Für eine vollständige
Entfernung anschließend `PCSetup.swift` aus dem Ziel und die mit der Bedingung
markierten Einbindungen entfernen. Die optionalen Build-Parameter und
`tools/pc-setup` gehören nur zur Paketverteilung.

Das Telefon erkennt einen antwortenden Receiver ab Windows 0.4.3. Die
tatsächliche Installation prüft das Setup lokal auf Windows. Das Manifest
liefert die Grundlage für einen späteren Versionsabgleich.
