# Bedienung

## Einrichten

Der Assistent führt durch sieben Schritte. Du kannst jederzeit abbrechen, MemoryScan macht beim nächsten Start an derselben Stelle weiter.

1. **KI-Modelle:** Klicke auf „Modelle installieren“.
2. **Referenzbilder:** Lege pro Jahr zwei bis drei Fotos ab, auf denen dein Gesicht gut zu sehen ist. Ordne jedem Bild ein Jahr zu, wenn die Datei keines enthält. Sind mehrere Personen auf dem Bild, klicke auf dein Gesicht.
3. **Quellordner:** der Ordner mit deinen Fotos. MemoryScan darf ihn nur lesen.
4. **Zielordner:** hierhin kommen die Kopien. Er darf nicht im Quellordner liegen und umgekehrt.
5. **Testlauf:** freiwillig, bei Kinderbildern aber sehr zu empfehlen.

Referenzen sind der wichtigste Hebel. Gesichter verändern sich zwischen 5 und 15 Jahren stark, deshalb bringt jedes abgedeckte Lebensjahr mehr als weitere Bilder aus demselben Jahr. Die Leiste über den Referenzen zeigt Lücken.

## Testlauf

MemoryScan untersucht einige Bilder und fragt bei jedem, ob du darauf bist. Danach schlägt es passende Schwellen vor. Am besten nimmst du einen Ordner, in dem etwa die Hälfte der Bilder dich zeigt. Für einen Vorschlag braucht es mindestens fünf Bilder mit dir und fünf ohne dich. Ein Testlauf kopiert nichts.

## Analysieren

Starte in der Übersicht. Du kannst jederzeit pausieren oder stoppen. Nach einem Stopp, einem Absturz oder einem Neustart geht es mit „Fortsetzen“ weiter, fertige Bilder werden nicht noch einmal untersucht.

| Ergebnis | Bedeutung |
| --- | --- |
| Treffer | Du bist sehr wahrscheinlich darauf. Das Bild wird kopiert. |
| Unsicher | Könnte sein. Du entscheidest. |
| Kein Treffer | Gesichter gefunden, aber keines ähnelt dir genug. |
| Kein Gesicht | Kein auswertbares Gesicht gefunden. |
| Übersprungen | Außerhalb des gewählten Zeitraums. |
| Fehler | Datei beschädigt oder nicht lesbar. |

„Ähnlichkeit“ ist ein Vergleichswert zwischen −1 und 1, keine Wahrscheinlichkeit.

## Unsichere prüfen

Klicke auf „Unsichere prüfen“. Links steht das Foto mit eingekreistem Gesicht, rechts die ähnlichste Referenz.

| Taste | Wirkung |
| --- | --- |
| → oder J | Das bin ich, Bild wird kopiert |
| ← oder N | Nicht ich |
| ↓ | Überspringen |
| ↑ | Zurück |
| R | Vorschlag annehmen und erneut prüfen |

### Dazulernen

Sobald du drei Bilder mit derselben vermuteten Referenz bestätigt hast, bietet MemoryScan an, deren Gesichter als weitere Referenzen zu übernehmen und die übrigen Bilder damit erneut zu prüfen. Du siehst vorher, welche Gesichter das sind, und kannst einzelne per Klick weglassen. Ohne deine Zustimmung wird kein Bild zur Referenz.

- Neue Treffer werden kopiert, der Rest bleibt zum Prüfen. Die Fotos selbst werden dafür nicht noch einmal untersucht, das dauert deshalb nur Sekunden. Das geht auch mit Analysen aus Version 1.0.
- Auch „Nicht ich“ hilft: Hast du dieselbe Person mindestens zweimal abgelehnt, sortiert MemoryScan ihre übrigen Bilder aus. Du findest sie unter „Kein Treffer“ mit einem Hinweis.
- Übernommene Gesichter sind unter „Referenzbilder“ mit „Beim Prüfen gelernt“ gekennzeichnet und lassen sich dort löschen.
- Bei „Später“ fragt MemoryScan nach zehn weiteren Bestätigungen wieder.

## Grenzen einstellen

Zu viele unsichere Bilder? Klicke in der Übersicht oder bei den Ergebnissen auf „Grenzen einstellen …“. Zwei Regler bestimmen, was passiert:

- **Automatisch kopieren ab:** Weiter links wird mehr ohne Rückfrage kopiert, aber auch eher ein falsches Bild.
- **Zum Prüfen vorlegen ab:** Weiter rechts musst du weniger prüfen, übersiehst aber eher ein Bild von dir.

Das Diagramm zeigt alle Bilder deiner Analyse nach Ähnlichkeit. Darunter siehst du sofort, wie viele kopiert oder vorgelegt würden, und Beispiele direkt an der jeweiligen Grenze. Zeigen die Beispiele bei „Gerade noch vorgelegt“ nur noch andere Menschen, kann die Grenze weiter nach rechts. Geändert wird erst mit „Anwenden“.

Deine Entscheidungen und schon kopierte Bilder bleiben, wie sie sind.

## In Apple Fotos importieren

Öffne den Zielordner über „Zielordner zeigen“, dann in Fotos „Ablage > Importieren“. Aufnahmedatum und Ort bleiben erhalten, denn die Dateien sind exakte Kopien.

## Dauer schätzen

Unter Einstellungen > Leistung misst „Benchmark“ 100, 500 oder 1.000 Bilder und rechnet auf den ganzen Quellordner hoch.

## Daten löschen

Unter Einstellungen > Gespeicherte Daten löschen entfernst du Verlauf, Gesichtsdaten oder alles. Deine Fotos rührt MemoryScan dabei nicht an. Willst du die App ganz entfernen, lösche vorher „Alles“ und lege dann MemoryScan in den Papierkorb.
