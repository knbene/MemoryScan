#!/bin/zsh
# Baut, signiert, prüft und verpackt MemoryScan. Ergebnis: dist/MemoryScan-<Version>.dmg
#
# Ohne weitere Angaben wird mit einem vorhandenen „Apple Development“-Zertifikat signiert, sonst ad hoc.
# Für eine Weitergabe ohne Gatekeeper-Rückfrage braucht es ein kostenpflichtiges Entwicklerkonto:
#   SIGN_IDENTITY="Developer ID Application: …" NOTARY_PROFILE=<Schlüsselbundprofil> Scripts/build-release.sh
# Das Profil legt `xcrun notarytool store-credentials` an. Dieses Skript liest nie Passwörter.
#
#   SKIP_TESTS=1   Tests überspringen, wenn sie gerade schon gelaufen sind
set -euo pipefail
cd "${0:A:h}/.."
root=$PWD
archive=$root/build/release/MemoryScan.xcarchive
stage=$root/build/release/dmg
log=$root/build/release/build.log
rm -rf build/release; mkdir -p build/release dist
step() { print -P "%B==> $1%b" }
die() { print -u2 "FEHLER: $1"; exit 1 }

step "OpenCV"
Scripts/build-opencv.sh
if [[ -z ${SKIP_TESTS:-} ]]; then step "Tests"; Scripts/test.sh; fi

step "Release-Build"
xcodebuild -project MemoryScan.xcodeproj -scheme MemoryScan -configuration Release -destination 'generic/platform=macOS' \
  -derivedDataPath build/DerivedData -archivePath "$archive" \
  OTHER_CFLAGS="\$(inherited) '-ffile-prefix-map=$root=MemoryScan'" archive > "$log" 2>&1 \
  || { grep -E "error:|BUILD|ARCHIVE" "$log" | sort -u | head -20 >&2; die "Build gescheitert, Protokoll: $log" }
app=$stage/MemoryScan.app
mkdir -p "$stage"
ditto "$archive/Products/Applications/MemoryScan.app" "$app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")

step "Signatur"
identity=${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')}
sign() { perl -e 'alarm 90; exec @ARGV' codesign --force --options runtime --entitlements App/Resources/MemoryScan.entitlements "$@" "$app" 2>>"$log" }
if [[ -z $identity ]]; then
  print "Kein Zertifikat gefunden, signiere ad hoc."
  sign --timestamp=none --sign -
else
  # Der Zeitstempel hält die Signatur auch nach Ablauf des Zertifikats gültig. Ohne Netz geht es auch ohne.
  sign --timestamp --sign "$identity" || sign --timestamp=none --sign "$identity" || die "Signieren gescheitert, Protokoll: $log"
fi

step "Prüfung"
binary=$app/Contents/MacOS/MemoryScan
codesign --verify --deep --strict "$app" || die "Signatur ungültig"
[[ $(lipo -archs "$binary") == arm64 ]] || die "Falsche Architektur"
foreign=$(otool -L "$binary" | tail -n +2 | awk '{print $1}' | grep -vE '^(/System/Library/|/usr/lib/)' || true)
[[ -z $foreign ]] || die "Abhängigkeit außerhalb von macOS: $foreign"
[[ -z $(find "$app" -name '*.onnx' -o -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.heic' -o -name '*.sqlite*') ]] || die "Modelle oder Bilder im App-Paket"
if grep -raqF "$HOME" "$app/Contents"; then die "Das App-Paket enthält Pfade dieses Rechners"; fi
if strings -a "$binary" | grep -q "MEMORYSCAN_AUTOMATION"; then die "Testautomatik im Release-Build"; fi
codesign -d --entitlements - --xml "$app" 2>/dev/null | plutil -convert json -o - - | grep -q '"com.apple.security.app-sandbox":true' || die "Sandbox fehlt"
print "Signatur gültig, arm64, nur Systembibliotheken, Sandbox aktiv, keine Modelle, Bilder oder privaten Pfade."

if [[ -n ${NOTARY_PROFILE:-} ]]; then
  step "Notarisierung"
  ditto -c -k --keepParent "$app" build/release/notary.zip
  xcrun notarytool submit build/release/notary.zip --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$app"
fi

step "DMG"
ln -s /Applications "$stage/Programme"
cp docs/Bitte-lesen.txt "$stage/Bitte lesen.txt"
dmg=dist/MemoryScan-$version.dmg
rm -f "$dmg"
hdiutil create -volname "MemoryScan $version" -srcfolder "$stage" -fs APFS -format ULFO -ov "$dmg" >> "$log" 2>&1 || die "DMG nicht erstellt, Protokoll: $log"
if [[ -n $identity ]]; then codesign --force --sign "$identity" --timestamp "$dmg" 2>>"$log" || codesign --force --sign "$identity" "$dmg" 2>>"$log" || true; fi
if [[ -n ${NOTARY_PROFILE:-} ]]; then
  xcrun notarytool submit "$dmg" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$dmg"
fi
hdiutil verify -quiet "$dmg" || die "DMG beschädigt"
(cd dist && shasum -a 256 "${dmg:t}" > "${dmg:t}.sha256")
print "Fertig: $dmg ($(du -h "$dmg" | cut -f1 | tr -d ' '))"
