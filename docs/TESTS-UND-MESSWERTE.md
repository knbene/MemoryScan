# Tests und Messwerte

Gemessen am 22. Dezember 2026 auf einem MacBook Air M2 (8 GB, macOS 27.3) am Netzteil. Für andere Macs gibt es keine Messwerte.

## Automatische Tests

94 Tests in 17 Gruppen, alle bestanden (`Scripts/test.sh`, etwa 4 Sekunden).

| Bereich | Was geprüft wird |
| --- | --- |
| Modelle | Download, Abbruch, falsche Prüfsumme, fremder Server, Reparatur, Update |
| Referenzen | kein Gesicht, mehrere Gesichter, schlechte Qualität, Modellwechsel |
| Aufträge | Pause, Stopp, Fortsetzen ohne Doppelarbeit, Absturz, erneuter Versuch |
| Fortschritt | Pausen zählen nicht, Restzeit, Durchsatz |
| Dateien | Namenskonflikte, volles Laufwerk, fehlende Rechte, EXIF und GPS, Quelle unverändert |
| Bilder | JPEG, PNG, HEIC, TIFF, BMP, WebP, EXIF-Ausrichtung, beschädigte Dateien |
| Datenbank | Neustart, Löschen, Datenbank aus neuerer Version |
| Klassifizierung | Schwellen, unsichere Gesichter, Testlauf-Vorschlag |
| Echte Modelle | gleiche Person über Jahre, um 90, 180 und 270 Grad gedrehte Scans, defektes Modell |

Die Tests verwenden synthetische Bilder. Nur die Gruppe „Echte Modelle“ braucht die NASA-Bilder und wird ohne sie übersprungen.

## Durchlauf der App

`Scripts/automation.sh` bedient die Debug-App in der echten Sandbox: Modelle laden, Referenzen importieren, analysieren, pausieren, stoppen, fortsetzen, Testlauf per Tastatur, bestätigen, zurückziehen, alles löschen. Der Quellordner war danach laut Prüfsummen unverändert.

## Erkennungsqualität

43 Porträts von 10 erwachsenen Personen (NASA, gemeinfrei), Gründlichkeit „Ausgewogen“. Verglichen wurden 80 Paare derselben und 700 Paare verschiedener Personen.

| Treffer ab | Gleiche Person erkannt | Fremde fälschlich erkannt |
| --- | --- | --- |
| 0,32 | 79 von 80 | 18 von 700 |
| 0,363 (OpenCV) | 78 von 80 | 9 von 700 |
| 0,40 (Großzügig) | 76 von 80 | 1 von 700 |
| **0,46 (Ausgewogen)** | **70 von 80** | **0 von 700** |
| 0,52 (Streng) | 62 von 80 | 0 von 700 |

Jede Zeile vergleicht nur ein Bild mit einem anderen. Mit mehreren Referenzen steigt die Chance, erkannt zu werden, aber auch die für Verwechslungen. Was zwischen „Prüfen ab“ und „Treffer ab“ liegt, geht nicht verloren, sondern landet bei „Unsicher“.

**Kinderbilder sind in diesen Zahlen nicht enthalten**, siehe [Einschränkungen](EINSCHRAENKUNGEN.md).

## Geschwindigkeit

Bilder mit rund 12 Megapixeln (4.000 Pixel lange Seite, im Mittel 2,1 MB), hochskaliert aus den NASA-Bildern. Gemessen mit der Analyse-Pipeline der App im Release-Build, von der internen SSD, ohne Kopieren.

| Gründlichkeit | Gleichzeitig | Bilder | Bilder pro Sekunde | Speicherspitze |
| --- | --- | --- | --- | --- |
| Ausgewogen | 1 | 100 | 4,9 | 0,8 GB |
| Ausgewogen | 2 | 100 | 9,2 | 1,3 GB |
| Ausgewogen | 4 | 100 | 16,0 | 1,9 GB |
| Ausgewogen | 6 | 100 | 17,6 | 2,3 GB |
| **Ausgewogen** | **7 (empfohlen)** | **100** | **17,0** | **2,5 GB** |
| Ausgewogen | 8 | 100 | 18,1 | 2,7 GB |
| Ausgewogen | 7 | 500 | 18,4 | 2,5 GB |
| Ausgewogen | 7 | 1.000 | 18,0 | 2,5 GB |
| Schnell | 7 | 100 | 35,3 | 1,6 GB |
| Gründlich | 7 | 100 | 4,4 | 4,9 GB |

Über vier gleichzeitige Bilder hinaus steigt der Durchsatz auf dem M2 kaum, weil nur vier der acht Kerne schnelle Kerne sind. Bei „Ausgewogen“ entfallen auf ein Bild mit einem Worker im Mittel 109 ms Gesichtssuche, 57 ms Vergleichswerte und 32 ms Dekodieren.

Wiederholen:

```bash
Scripts/make-benchmark-images.sh
```

```bash
cd Packages/MemoryScanKit && MEMORYSCAN_MODELS=.build/models swift run -c release memoryscan-cli benchmark ../../build/benchmark/12mp 100 7
```
