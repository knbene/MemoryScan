#!/bin/zsh
# Spielt die Debug-App vollständig durch, mit den gemeinfreien NASA-Bildern aus TestData/.
# Bildschirmfotos liegen danach in build/automation/Bilder. Die echte App bleibt unberührt (eigene Bundle-ID).
#   COPIES=5    Anzahl unterscheidbarer Kopien je Testbild
#   REUSE=1     Ergebnisse des letzten Laufs behalten und nur die Oberfläche aufnehmen
#   FRESH=1     Modelle neu laden
#   PERSON=wilson    gesuchte Person
set -euo pipefail
cd "${0:A:h}/.."
person=${PERSON:-wilson}
root="$PWD/build/automation"
app="$PWD/build/DerivedData/Build/Products/Debug/MemoryScan.app"
[[ -d TestData/nasa/single/$person ]] || { print -u2 "Testbilder fehlen: TestData/nasa/single/$person"; exit 1; }
if [[ -z ${REUSE:-} ]]; then
rm -rf "$root"; mkdir -p "$root/Referenzen" "$root/Quelle"

python3 -I - "$root" "$person" "${COPIES:-5}" <<'PY'
import os, pathlib, shutil, sys
root, person, copies = pathlib.Path(sys.argv[1]), sys.argv[2], int(sys.argv[3])
images = sorted(pathlib.Path("TestData/nasa").rglob("*.jpg"))
own = [p for p in images if p.parent.name == person]
for p in own[:3]: shutil.copy2(p, root / "Referenzen" / p.name)
group = pathlib.Path("TestData/nasa/groups/iss021e032749.jpg")
if group.exists(): shutil.copy2(group, root / "Referenzen" / group.name)
for index in range(copies):
    folder = root / "Quelle" / str(2008 + index % 11) / f"Album {index + 1}"
    folder.mkdir(parents=True)
    for p in images:
        if p in own[:3]: continue
        # Angehängte Bytes nach dem Bildende: gleicher Inhalt, andere Prüfsumme.
        (folder / f"{p.parent.name}_{p.name}").write_bytes(p.read_bytes() + b"MemoryScan-Test %d" % index)
trial = root / "Testlauf"; trial.mkdir()
others = [p for p in images if p.parent.name not in (person, "groups")][::4]
for index in range(3):
    for p in own[3:] + others[index * 3:index * 3 + 3]:
        (trial / f"{index}_{p.parent.name}_{p.name}").write_bytes(p.read_bytes() + b"MemoryScan-Testlauf %d" % index)
(root / "Quelle" / "kaputt.jpg").write_bytes(b"kein Bild")
(root / "Quelle" / "leer.png").write_bytes(b"")
(root / "Quelle" / "Notiz.txt").write_text("wird ignoriert")
PY
fi

cat > build/automation.entitlements <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.security.app-sandbox</key><true/>
<key>com.apple.security.files.user-selected.read-write</key><true/>
<key>com.apple.security.files.bookmarks.app-scope</key><true/>
<key>com.apple.security.network.client</key><true/>
<key>com.apple.security.temporary-exception.files.absolute-path.read-write</key><array><string>$root/</string></array>
</dict></plist>
PLIST
# Testdaten des letzten Laufs entfernen. Betrifft nur den Container der Debug-App; Modelle bleiben außer mit FRESH=1.
data="$HOME/Library/Containers/de.memoryscan.app.debug/Data/Library/Application Support/MemoryScan"
[[ -n ${REUSE:-} ]] || rm -rf "$data"/MemoryScan.sqlite*(N) "$data/References"
[[ -z ${FRESH:-} ]] || rm -rf "$data/Models"
identity=$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')
codesign -f --deep -s "${identity:--}" --entitlements build/automation.entitlements "$app" 2>/dev/null
(cd "$root/Quelle" && find . -type f -print0 | sort -z | xargs -0 shasum) > build/source-before.txt
PERSON="$person" MEMORYSCAN_AUTOMATION="$root" perl -e 'alarm 240; exec @ARGV' "$app/Contents/MacOS/MemoryScan" 2>&1 | grep -E "AUTOMATION|rror|atal" || true
(cd "$root/Quelle" && find . -type f -print0 | sort -z | xargs -0 shasum) > build/source-after.txt
cmp build/source-before.txt build/source-after.txt && print "Quellordner unverändert"
