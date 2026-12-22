#!/bin/bash
# Baut OpenCV als statische arm64-Bibliothek und verpackt sie als XCFramework.
# Ergebnis: Packages/MemoryScanKit/Vendor/opencv2.xcframework (kein dylib, keine Laufzeitabhängigkeit).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/Scripts/versions.env"

TOOLS="$ROOT/.build-tools"
SRC="$TOOLS/opencv-src"
BUILD="$TOOLS/opencv-build"
INSTALL="$TOOLS/opencv-install"
OUT="$ROOT/Packages/MemoryScanKit/Vendor/opencv2.xcframework"
STAMP="$ROOT/Packages/MemoryScanKit/Vendor/opencv2.stamp"
FINGERPRINT="$(cat "$ROOT/Scripts/versions.env" "$ROOT/Scripts/build-opencv.sh" | shasum -a 256 | cut -d' ' -f1)"

if [[ -d "$OUT" && -f "$STAMP" && "$(cat "$STAMP")" == "$FINGERPRINT" ]]; then
  echo "OpenCV $OPENCV_VERSION ist aktuell."
  exit 0
fi

mkdir -p "$TOOLS/downloads" "$TOOLS/cmake" "$ROOT/Packages/MemoryScanKit/Vendor"

# --- CMake: offizielles Archiv, SHA-256 fest hinterlegt -----------------------
ARCHIVE="$TOOLS/downloads/$CMAKE_ARCHIVE"
if [[ ! -f "$ARCHIVE" ]]; then
  echo "Lade CMake $CMAKE_VERSION …"
  curl -fL --proto '=https' --retry 3 -o "$ARCHIVE.part" \
    "https://github.com/Kitware/CMake/releases/download/v$CMAKE_VERSION/$CMAKE_ARCHIVE"
  mv "$ARCHIVE.part" "$ARCHIVE"
fi
echo "$CMAKE_SHA256  $ARCHIVE" | shasum -a 256 -c - >/dev/null || {
  echo "FEHLER: Prüfsumme von CMake stimmt nicht. Archiv: $ARCHIVE" >&2; exit 1; }
CMAKE="$TOOLS/cmake/${CMAKE_ARCHIVE%.tar.gz}/CMake.app/Contents/bin/cmake"
[[ -x "$CMAKE" ]] || tar -xzf "$ARCHIVE" -C "$TOOLS/cmake"

# --- OpenCV: Git prüft den Inhalt über den Commit-Hash ------------------------
if [[ ! -d "$SRC/.git" ]]; then
  git init -q "$SRC"
  git -C "$SRC" remote add origin https://github.com/opencv/opencv.git
fi
if ! git -C "$SRC" cat-file -e "$OPENCV_COMMIT^{commit}" 2>/dev/null; then
  echo "Lade OpenCV $OPENCV_VERSION …"
  git -C "$SRC" fetch -q --depth 1 origin "$OPENCV_COMMIT"
fi
git -C "$SRC" checkout -q --detach "$OPENCV_COMMIT"
[[ "$(git -C "$SRC" rev-parse HEAD)" == "$OPENCV_COMMIT" ]] || { echo "FEHLER: falscher OpenCV-Stand" >&2; exit 1; }

rm -rf "$BUILD" "$INSTALL"
export ZERO_AR_DATE=1
FLAGS="-ffile-prefix-map=$TOOLS=/build -fvisibility=hidden -fvisibility-inlines-hidden"

"$CMAKE" -S "$SRC" -B "$BUILD" -G "Unix Makefiles" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX="$INSTALL" \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOS_DEPLOYMENT_TARGET" \
  -DCMAKE_C_FLAGS="$FLAGS" -DCMAKE_CXX_FLAGS="$FLAGS" \
  -DBUILD_SHARED_LIBS=OFF \
  -DBUILD_LIST=core,imgproc,dnn,objdetect \
  -DBUILD_TESTS=OFF -DBUILD_PERF_TESTS=OFF -DBUILD_EXAMPLES=OFF -DBUILD_DOCS=OFF \
  -DBUILD_opencv_apps=OFF -DBUILD_JAVA=OFF -DBUILD_opencv_python3=OFF \
  -DBUILD_ZLIB=ON -DBUILD_PROTOBUF=ON -DWITH_PROTOBUF=ON \
  -DWITH_OPENCL=OFF -DWITH_IPP=OFF -DWITH_ITT=OFF -DWITH_LAPACK=OFF \
  -DWITH_KLEIDICV=OFF -DWITH_EIGEN=OFF -DWITH_ADE=OFF -DWITH_FLATBUFFERS=OFF \
  -DWITH_FFMPEG=OFF -DWITH_GSTREAMER=OFF -DWITH_AVFOUNDATION=OFF \
  -DWITH_JPEG=OFF -DWITH_PNG=OFF -DWITH_TIFF=OFF -DWITH_WEBP=OFF \
  -DWITH_OPENJPEG=OFF -DWITH_JASPER=OFF -DWITH_OPENEXR=OFF -DWITH_IMGCODEC_HDR=OFF \
  -DOPENCV_ENABLE_NONFREE=OFF -DCV_TRACE=OFF \
  -DOPENCV_GENERATE_PKGCONFIG=OFF -DENABLE_PRECOMPILED_HEADERS=OFF \
  -DBUILD_INFO_SKIP_TIMESTAMP=ON -DBUILD_INFO_SKIP_SYSTEM_VERSION=ON \
  > "$TOOLS/opencv-configure.log" 2>&1 || { tail -40 "$TOOLS/opencv-configure.log" >&2; exit 1; }

# Build-Infos und Suchpfade enthalten sonst den Ordner dieses Rechners.
find "$BUILD" \( -name 'version_string.inc' -o -name 'opencv_data_config.hpp' \) -print0 | while IFS= read -r -d '' FILE; do
  sed -i '' "s|$TOOLS|/build|g" "$FILE"
done

JOBS="${OPENCV_JOBS:-$(sysctl -n hw.physicalcpu)}"
"$CMAKE" --build "$BUILD" --target install -j "$JOBS" > "$TOOLS/opencv-build.log" 2>&1 \
  || { grep -n -E "error:|Error " "$TOOLS/opencv-build.log" | head -20 >&2; exit 1; }

# --- Alle Archive zu einer Bibliothek zusammenfassen --------------------------
MERGED="$BUILD/libopencv2.a"
rm -f "$MERGED"
find "$INSTALL" -name '*.a' -print0 | sort -z | xargs -0 xcrun libtool -static -D -no_warning_for_no_symbols -o "$MERGED"

rm -rf "$OUT"
xcodebuild -create-xcframework -library "$MERGED" -headers "$INSTALL/include/opencv4" -output "$OUT" >/dev/null

mkdir -p "$ROOT/Packages/MemoryScanKit/Vendor/licenses"
cp "$SRC/LICENSE" "$ROOT/Packages/MemoryScanKit/Vendor/licenses/OpenCV-LICENSE.txt"
find "$INSTALL" -path '*licenses*' -type f -exec cp {} "$ROOT/Packages/MemoryScanKit/Vendor/licenses/" \; 2>/dev/null || true
if strings -a "$OUT"/*/*.a | grep -F -m1 "$ROOT" >&2; then echo "FEHLER: Die Bibliothek enthält Pfade dieses Rechners." >&2; exit 1; fi
echo "$FINGERPRINT" > "$STAMP"
echo "OpenCV $OPENCV_VERSION fertig: $(du -sh "$OUT" | cut -f1)"
