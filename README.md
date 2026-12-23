# MemoryScan

MemoryScan findet auf deinem Mac alle Fotos, auf denen du zu sehen bist, und kopiert sie in einen eigenen Ordner. Die Originale bleiben unverändert, und kein Bild verlässt den Mac.

- Voraussetzung: Mac mit Apple-Chip, macOS 26 oder neuer
- Internet: nur einmal für den Download von zwei KI-Modellen (etwa 39 MB)

## Installieren

Ein fertiges Installationspaket gibt es hier nicht, du baust die App selbst. Du brauchst dafür Xcode (getestet mit 27.3) und beim ersten Mal eine Internetverbindung.

1. Repository klonen und den Release-Build starten:

   ```bash
   git clone https://github.com/knbene/MemoryScan.git && cd MemoryScan && Scripts/build-release.sh
   ```

   Das Skript lädt und baut OpenCV, führt die Tests aus und erstellt ein DMG im Ordner `dist`.
2. DMG öffnen und MemoryScan auf „Programme“ ziehen.
3. MemoryScan starten. Ein Assistent führt durch Modelle, Referenzbilder und Ordner.

Gibst du das DMG an andere weiter, blockiert macOS dort den ersten Start, solange die App nicht von Apple notarisiert ist. Was dann hilft und welche Daten in der Signatur stehen, erklärt die [Build-Anleitung](docs/BUILD.md).

## Dokumentation

| Dokument | Inhalt |
| --- | --- |
| [Bedienung](docs/BEDIENUNG.md) | Einrichten, analysieren, unsichere Treffer prüfen, Grenzen einstellen |
| [Architektur](docs/ARCHITEKTUR.md) | Aufbau, Entscheidungen, Umsetzungsetappen |
| [Build](docs/BUILD.md) | Bauen, signieren, notarisieren |
| [Modelle und Lizenzen](docs/MODELLE-UND-LIZENZEN.md) | Herkunft, Versionen, Prüfsummen |
| [Tests und Messwerte](docs/TESTS-UND-MESSWERTE.md) | Testergebnisse, Erkennungsqualität, Geschwindigkeit |
| [Bekannte Einschränkungen](docs/EINSCHRAENKUNGEN.md) | Was die App nicht kann oder was ungeprüft ist |

## Lizenz

MemoryScan steht unter der [MIT-Lizenz](LICENSE). Du darfst es frei verwenden, verändern und weitergeben, auch kommerziell. Der Lizenztext muss dabei erhalten bleiben.

OpenCV und die KI-Modelle haben eigene, ebenfalls freie Lizenzen, siehe [Modelle und Lizenzen](docs/MODELLE-UND-LIZENZEN.md).
