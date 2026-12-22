# Bauen und ausliefern

## Voraussetzungen

- Mac mit Apple-Chip und Xcode 27.3 (Swift 6.4)
- Internet beim ersten Build, etwa 1 GB freier Speicher
- Sonst nichts. CMake lädt das Skript in den Projektordner und prüft es mit SHA-256.

## Befehle

| Befehl | Zweck |
| --- | --- |
| `Scripts/build-opencv.sh` | OpenCV aus festgelegtem Commit bauen. Läuft nur, wenn sich etwas geändert hat. |
| `Scripts/test.sh` | Alle Tests |
| `Scripts/build-debug.sh` | Debug-App bauen |
| `Scripts/automation.sh` | Debug-App in der Sandbox durchspielen und Bildschirmfotos speichern |
| `Scripts/build-release.sh` | Release bauen, signieren, prüfen, DMG erstellen |

In Xcode: zuerst `Scripts/build-opencv.sh` ausführen, dann `MemoryScan.xcodeproj` öffnen.

Alle Versionen stehen in `Scripts/versions.env`. OpenCV, CMake und Modelle sind über Prüfsummen festgelegt, ein erneuter Build verwendet also exakt dieselben Bausteine. Bitgleich ist das Ergebnis nicht, weil Signatur und DMG Zeitstempel enthalten.

## Was `build-release.sh` prüft

- Signatur gültig, Sandbox aktiv
- nur arm64, nur Bibliotheken von macOS
- keine Modelle, Bilder oder Datenbanken im Paket
- keine Pfade des Entwicklungsrechners, keine Testautomatik

## Signatur und Gatekeeper

Ohne Angaben signiert das Skript mit einem vorhandenen „Apple Development“-Zertifikat. Darin stehen Name oder E-Mail des Apple-Accounts. Wer das DMG erhält, kann sie auslesen.

Ein solches Zertifikat reicht nicht für eine Notarisierung. Kommt das DMG per AirDrop, Browser oder Mail auf einen anderen Mac, blockiert Gatekeeper den ersten Start. Unter Systemeinstellungen > Datenschutz & Sicherheit lässt sich die App einmalig freigeben. Gatekeeper abzuschalten ist nicht nötig.

Mit bezahltem Entwicklerkonto entfällt die Rückfrage:

```bash
xcrun notarytool store-credentials memoryscan
```

```bash
SIGN_IDENTITY="Developer ID Application: NAME (TEAMID)" NOTARY_PROFILE=memoryscan Scripts/build-release.sh
```

## Erkennung selbst validieren

Lege pro Person einen Unterordner an, dann:

```bash
cd Packages/MemoryScanKit && MEMORYSCAN_MODELS=.build/models swift run -c release memoryscan-cli install
```

```bash
cd Packages/MemoryScanKit && MEMORYSCAN_MODELS=.build/models swift run -c release memoryscan-cli validate PFAD
```

Private Bilder gehören nicht in das Repository. `.gitignore` schließt Bildformate, Modelle und Datenbanken aus.
