# Modelle und Lizenzen

Der Code von MemoryScan steht unter der [MIT-Lizenz](../LICENSE). Für die Bausteine darunter gelten deren eigene Lizenzen.

## Modelle

Beide stammen aus dem [OpenCV Zoo](https://github.com/opencv/opencv_zoo), Commit `48b10fa505aeb51fbd127fc60a5c660040e823b7`. MemoryScan lädt sie nur nach einem Klick, nur über HTTPS von GitHub, und verwendet sie erst, wenn Größe und SHA-256 stimmen.

| | YuNet | SFace |
| --- | --- | --- |
| Aufgabe | Gesichter finden | Gesichter vergleichen |
| Version | `2023mar` | `2021dec` |
| Größe | 232.589 Bytes | 38.696.353 Bytes |
| Lizenz | MIT | Apache 2.0 |
| SHA-256 | `8f2383e4dd3cfbb4553ea8718107fc0423210dc964f9f4280604804ed2552fa4` | `0ba9fbfa01b5270c96627c4ef784da859931e02f04419c829e83484087c34e79` |

Neue Modellversionen kommen mit einem Update der App, denn Version und Prüfsumme sind fest hinterlegt. Die App warnt vor einem Wechsel, weil Referenzen und Bilder danach neu berechnet werden müssen.

## Eingebaute Software

| Baustein | Version | Lizenz |
| --- | --- | --- |
| OpenCV | 4.14.0 | Apache 2.0 |
| Protocol Buffers | 3.19.1, Teil von OpenCV | BSD-3-Clause |
| zlib | Teil von OpenCV | zlib |
| DLPack | Teil von OpenCV | Apache 2.0 |
| SoftFloat, KAZE, AKAZE, MSCR | Teil von OpenCV | BSD-artig |

Alle Lizenztexte liegen in der App und sind über das Menü „Hilfe > Lizenzen“ lesbar.

SQLite, ImageIO und Swift gehören zu macOS.

## Testbilder

Für Validierung und Benchmark dienten 55 gemeinfreie Bilder der NASA. Sie liegen nur lokal in `TestData/` und sind weder im Repository noch in der App.
