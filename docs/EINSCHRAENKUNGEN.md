# Bekannte Einschränkungen

## Erkennung

- **Kinderbilder sind nicht validiert.** Gemessen wurde nur mit Erwachsenen, weil keine freigegebenen Kinderbilder vorlagen. SFace und die Schwelle von OpenCV beruhen vor allem auf Fotos Erwachsener. Bei Kindern ist mit mehr übersehenen Bildern und mit Verwechslungen unter Geschwistern zu rechnen. Mach deshalb vor der ersten Analyse den Testlauf mit deinen eigenen Fotos.
- **Dazulernen verstärkt auch Fehler.** Bestätigst du versehentlich Bilder von Geschwistern und übernimmst sie als Referenz, findet MemoryScan danach mehr davon. Sieh dir die vorgeschlagenen Gesichter deshalb an, bevor du zustimmst. Eine falsche Referenz lässt sich löschen, wirkt in der vorhandenen Analyse aber bis zum nächsten „Erneut prüfen“ weiter, und schon kopierte Bilder bleiben im Zielordner.
- **Übersehene Bilder sind möglich.** Von hinten, stark im Profil, verdeckt, sehr klein oder unscharf erkennt die App niemanden. Prüfe bei wichtigen Jahren auch „Unsicher“ und „Kein Gesicht“.
- **Die Validierung ist klein:** 43 Porträts von 10 Personen, oft gut beleuchtet. In einem Familienbestand mit tausenden Gesichtern kommen seltene Verwechslungen vor, die diese Stichprobe nicht zeigt.

## Dateien

- Videos, RAW-Dateien und Diashows werden nicht untersucht.
- Bei Live Photos wird nur das Bild kopiert, nicht das zugehörige Video. Bearbeitungen in `.AAE`-Dateien bleiben ebenfalls zurück.
- Die Fotos-Mediathek selbst ist keine geeignete Quelle. Exportiere die Originale vorher in einen Ordner.
- Dateien, die nur in iCloud liegen, müssen vorher geladen sein.

## Auslieferung

- **Nicht notarisiert.** Das geht nur mit einem bezahlten Apple-Entwicklerkonto. Ohne Notarisierung verlangt macOS auf anderen Macs beim ersten Start eine einmalige Freigabe in den Systemeinstellungen.
- Neue Modellversionen gibt es nur mit einem Update der App. Einen automatischen App-Update-Dienst gibt es nicht.
- Die Oberfläche ist nur auf Deutsch übersetzt, die Texte sind aber für weitere Sprachen vorbereitet.

## Nicht geprüft

- **Andere Macs:** Alle Messwerte stammen von einem MacBook Air M2. Der Benchmark in der App liefert die echten Werte für deinen Mac.
- **Bedienung von Hand:** Getestet wurde automatisch. Klicks, Drag & Drop, Ordnerdialoge und VoiceOver hat noch niemand von Hand ausprobiert.
- **Ein echter Bestand mit 30 GB:** Der längste Lauf umfasste 1.000 Bilder mit 12 Megapixeln.
