# Architektur von MemoryScan

Stand: Dezember 2026. Dieses Dokument begründet, warum die Anwendung so gebaut ist, wie sie ist.

## Überblick

```
App (SwiftUI, Sandbox)                       App/
 └─ MemoryScanCore (Swift, ohne UI)          Packages/MemoryScanKit/Sources/MemoryScanCore
     ├─ Models        Modellkatalog, Download, SHA-256-Prüfung
     ├─ Imaging       ImageIO-Dekodierung, EXIF-Ausrichtung, Metadaten
     ├─ Recognition   Gesichtsanalyse, Klassifizierung, Kalibrierung
     ├─ References    Referenzbilder und ihre Embeddings
     ├─ Jobs          Auftragszustände, Pipeline, Pause/Stopp, Statistik
     ├─ Files         Ordnererfassung, atomares Kopieren, CSV
     └─ Storage       SQLite (System-libsqlite3)
 └─ CVBridge (Objective-C++)                 …/Sources/CVBridge
     └─ opencv2.xcframework (statisch)       Vendor/, aus dem Quellcode gebaut
```

`MemoryScanCore` kennt keine Oberfläche und liefert Fehler als typisierte Werte. Texte entstehen nur in der App. Das hält den Kern testbar und die Oberfläche lokalisierbar.

## Bewertung des vorgeschlagenen Stacks

| Vorschlag | Entscheidung | Begründung |
| --- | --- | --- |
| Swift, SwiftUI | übernommen | Swift 6 mit vollständiger Prüfung auf Data Races |
| OpenCV | übernommen, Version 4.14.0 | Siehe unten |
| YuNet | übernommen, `2023mar` | Siehe unten |
| SFace | übernommen, `2021dec` | Apache 2.0, klein, schnell. Grenzen bei Kindern: siehe unten |
| SQLite | übernommen, ohne Wrapper-Bibliothek | `libsqlite3` gehört zu macOS, keine Fremdabhängigkeit |
| Core ML | nicht umgesetzt | Der CPU-Pfad ist geprüft und portabel. Eine Konvertierung müsste zuerst zeigen, dass sie gleiche Embeddings liefert und schneller ist |

### OpenCV 4.14.0 statt 5.1.0

OpenCV 5 bringt eine neue DNN-Engine mit. YuNet `2023mar` hat dort feste Eingabemaße, deshalb gibt es im Zoo die Variante `2026may` für die ONNX-Runtime-Engine. Laut README ist sie ein Re-Export derselben Gewichte, bringt also keine bessere Erkennung. In OpenCV 4.x läuft `2023mar` mit beliebigen Bildgrößen. Der ältere, ausgereifte Pfad gewinnt hier, weil Korrektheit vor Performance steht.

OpenCV wird statisch und nur mit den nötigen Modulen gebaut. Das Endprodukt enthält deshalb keine dylib, die auf dem Ziel-Mac fehlen könnte. Bilder dekodiert ImageIO, nicht OpenCV: HEIC ist damit abgedeckt, und Bildformate werden vom System gepflegt.

## Entscheidungen

### Quelle ist nur lesbar
Die App läuft in der Sandbox. Der Quellordner wird mit einem Security-Scoped Bookmark gespeichert, das ausschließlich Lesezugriff erlaubt (`securityScopeAllowOnlyReadAccess`). Quelle und Ziel dürfen nicht ineinander liegen. Die Prüfung vergleicht Volume und Inode statt Zeichenketten, damit Symlinks und Groß-/Kleinschreibung sie nicht umgehen.

### Ein Auftrag ist ein Schnappschuss
Beim Start speichert ein Auftrag Schwellwerte, Modellkennung und eine Kopie der Referenz-Embeddings. Wer Referenzen ändert, während ein Auftrag pausiert, bekommt keine Mischung aus alten und neuen Maßstäben. Ein neuer Auftrag nutzt den Embedding-Cache und muss Bilder nicht erneut dekodieren. Ändern lässt sich der Schnappschuss nur ausdrücklich, durch „Erneut prüfen“ oder „Grenzen einstellen“, und dann für alle offenen Bilder in einer Transaktion.

### Cache über den Dateiinhalt
Gefundene Gesichter und Embeddings liegen unter dem SHA-256 der Datei, der Modellkennung und dem Analyseprofil. Pfad und Änderungsdatum spielen keine Rolle, veraltete Treffer sind damit ausgeschlossen.

### Kein Zustand „in Bearbeitung“ in der Datenbank
Ein Bild ist dort entweder offen oder abgeschlossen. Nach einem Absturz sind angefangene Bilder automatisch noch offen. Ergebnis und Kopierauftrag werden in einer Transaktion gespeichert.

### Kopieren
1. Kopie in eine versteckte temporäre Datei im Zielordner (`copyfile`, auf APFS als Klon)
2. SHA-256 der Kopie gegen den bei der Analyse ermittelten Wert der Quelle prüfen
3. Atomar umbenennen mit `RENAME_EXCL`, das nie überschreibt

Existiert der Name schon, entscheidet der Inhalt: Bei gleichem SHA-256 gilt die Datei als bereits kopiert, sonst bekommt die neue einen Zusatz im Namen. „Überschreiben“ gibt es nicht. Ist der Datenträger voll, pausiert der Auftrag.

### Parallelität
Jeder Worker besitzt eine eigene OpenCV-Instanz, denn `cv::dnn::Net` ist nicht threadsicher. OpenCV selbst läuft mit einem Thread, parallelisiert wird über Bilder. Worker rechnen auf eigenen Dispatch-Queues, damit sie den Swift-Thread-Pool nicht blockieren.

### Statistik
Alle Zeiten zählen aktive Zeit, Pausen sind ausgenommen. Der Durchsatz (Bilder pro Sekunde über alle Worker) und die Bearbeitungsdauer eines einzelnen Bildes werden getrennt gemessen.

### Gedrehte Scans und geneigte Köpfe
YuNet findet Gesichter auch in seitlich eingescannten Bildern, setzt dann aber Augen, Nase und Mund an falsche Stellen. SFace liefert daraus unbrauchbare Vergleichswerte. In der Validierung sank die Ähnlichkeit derselben Person dadurch auf −0,06 bis 0,44, das Bild wäre still unter „Kein Treffer“ gelandet.

Deshalb richtet die Brücke jedes Gesicht in bis zu drei Durchgängen auf. Ist die Konfidenz danach unter 0,92, prüft sie zusätzlich 90, 180 und 270 Grad und übernimmt eine andere Lage nur bei klarem Vorteil. Gedrehte Scans erreichen damit 0,92 bis 1,00 gegenüber dem aufrechten Original.

### Oberfläche
`AppModel` hält den Zustand auf dem Hauptthread. Alles, was dauert, liegt in Actors des Kerns und meldet Schnappschüsse über einen `AsyncStream`. Ergebnisse lädt die Galerie seitenweise zu 300 Bildern, Vorschauen entstehen nur für sichtbare Bilder. Texte stehen im Code auf Deutsch und werden über `Localizable.xcstrings` übersetzt. Einzahl und Mehrzahl sind dort hinterlegt.

### Neu einordnen ohne neue Analyse
`RematchService` vergleicht die bei der Analyse gespeicherten Gesichter mit neuen Referenzen oder Schwellen. Vom Menschen beurteilte und schon kopierte Bilder bleiben unverändert, Kopien werden nie automatisch entfernt. Neue Treffer kopiert der `JobRunner` in einem Lauf, der nur ausstehende Kopien nachholt und keine Modelle lädt.

Beim Dazulernen verdirbt ein falsches Gesicht alle weiteren Ergebnisse. Deshalb gilt:

- Vorgeschlagen wird erst ab drei Bestätigungen mit derselben Referenz, höchstens zwölf Gesichter und nur mit Zustimmung.
- Es zählen nur Gesichter in guter Qualität, die sich auf Gruppenbildern um mindestens 0,10 von den anderen abheben und keiner abgelehnten Person gleichen. Fast gleiche Aufnahmen (ab 0,80) entfallen.
- Gelernte Referenzen wirken erst ab einer Ähnlichkeit von 0,40. Sonst würde jede weitere Referenz neue unsichere Bilder erzeugen.
- Ein Gesicht gilt als bekannte andere Person, wenn es mindestens zwei abgelehnten Gesichtern ab 0,55 gleicht und jeweils 0,10 mehr als jeder Referenz. Eine einzelne Ablehnung kann ein Versehen sein und sortiert nichts aus. Ablehnungen, die einer Referenz ab 0,55 gleichen, zählen nicht.

Das Datenbankschema hat dafür seit 1.1 Version 2. Ältere Datenbanken werden beim ersten Start ergänzt, danach öffnet Version 1.0 sie nicht mehr.

### Schutz vor zu forschen Schwellen
Der Testlauf schlägt eine Trefferschwelle knapp über dem ähnlichsten Fremden vor, aber nie unter 0,40. Darunter bleiben mindestens 0,10 als Prüfzone. Wenige Testbilder zeigen nicht, wie ähnlich andere Menschen im ganzen Bestand aussehen.

## Klassifizierung

Zwei Werte, die nie vermischt werden:

- **Detektionskonfidenz** (YuNet, 0–1): Ist das überhaupt ein Gesicht?
- **Ähnlichkeit** (SFace, Kosinus, −1 bis 1): Wie nah liegt es an einer Referenz?

Der Bildwert ist die höchste Ähnlichkeit über alle Gesichter und alle Referenzen. OpenCV nennt 0,363 als Schwelle für „gleiche Person“, ermittelt an Fotos erwachsener Prominenter (LFW).

| Empfindlichkeit | Automatisch kopieren ab | Zum Prüfen vorlegen ab |
| --- | --- | --- |
| Streng | 0,52 | 0,38 |
| Ausgewogen | 0,46 | 0,32 |
| Großzügig | 0,40 | 0,27 |

Woher diese Werte kommen, steht in [TESTS-UND-MESSWERTE.md](TESTS-UND-MESSWERTE.md). Die Oberfläche zeigt Ähnlichkeiten nie als Prozentwert.

Ein Gesicht, das zu klein oder zu undeutlich ist, kann höchstens ein unsicherer Treffer werden. Sind alle Gesichter eines Bildes nicht auswertbar, lautet das Ergebnis „Kein Gesicht erkannt“ und nicht „Kein Treffer“.


## Umsetzung in Etappen

| Etappe | Inhalt | Nachweis |
| --- | --- | --- |
| 1 | OpenCV statisch bauen, Brücke zu Swift | echte Modelle erkennen Testgesichter |
| 2 | Modellverwaltung mit Prüfsummen | Tests für Abbruch, Defekt, Update |
| 3 | Datenbank, Aufträge, sicheres Kopieren | Tests für Absturz, vollen Datenträger, Namenskonflikte |
| 4 | Erkennung validieren, Schwellen festlegen | Messung mit 43 Porträts von 10 Personen |
| 5 | Oberfläche | vollständiger Durchlauf in der Sandbox mit `Scripts/automation.sh` |
| 6 | Benchmark und Auslieferung | `Scripts/build-release.sh` prüft das fertige Paket |

Naheliegende Erweiterungen: Core ML als zweiter Rechenweg, sobald gleiche Vergleichswerte nachgewiesen sind, weitere Personen, ein Modell mit besserer Leistung bei Kindern.
