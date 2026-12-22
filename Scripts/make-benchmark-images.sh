#!/bin/zsh
# Erzeugt aus den gemeinfreien NASA-Bildern 110 Testbilder mit rund 12 Megapixeln in build/benchmark/12mp.
set -euo pipefail
cd "${0:A:h}/.."
target=build/benchmark/12mp
mkdir -p $target
scale() {
  local name="${1:h:t}_${1:t:r}"
  sips -s format jpeg -s formatOptions "$2" --resampleHeightWidthMax 4000 "$1" --out "$target/${name}_$2.jpg" >/dev/null 2>&1
}
running=0
for quality in 88 92; do
  for file in TestData/nasa/*/**/*.jpg; do
    scale "$file" $quality &
    (( ++running % 4 == 0 )) && wait
  done
done
wait
print "$(ls $target | wc -l) Bilder, $(du -sh $target | cut -f1)"
