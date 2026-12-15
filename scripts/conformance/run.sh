#!/bin/zsh
# Compares, byte for byte, what Lunii.QT and this project write on simulated SD cards
# (Lunii v2, v3 .md v6/v7, Flam) for the same packs. Usage: scripts/conformance/run.sh [workdir]
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
W=${1:-$(mktemp -d)/lunii-conformance}
mkdir -p "$W" && cd "$W"
[[ -d ref ]] || git clone -q --depth 1 https://github.com/o-daneel/Lunii.QT.git ref
[[ -d py ]] || { python3 -m venv py && py/bin/pip -q install xxtea pycryptodome psutil "py7zr~=0.22.0" mutagen pillow ffmpeg-python unidecode requests; }
H="$ROOT/scripts/conformance"
py/bin/python -I "$H/gen_fixtures.py" "$W/fx" "$W/ref"
rm -rf home && mkdir home
HOME="$W/home" py/bin/python -I "$H/run_ref.py" "$W/fx" "$W/ref" "$W/out_ref" 2>/dev/null | grep -v True || true
(cd "$ROOT" && xcrun swift build --product lunii >/dev/null)
B="$ROOT/.build/debug/lunii"
rm -rf out_swift swhome
export LUNII_HOME="$W/swhome"
typeset -A packs=(studio_zip studio.zip studio_7z studio.7z plain story.plain.pk v2zip story.v2.zip)
fail=0
for c in studio_zip studio_7z plain v2zip; do
  for d in v2 v3md6 v3md7 flam; do
    mkdir -p out_swift/$d && cp -R fx/sd/$d out_swift/$d/$c
    "$B" install -d out_swift/$d/$c "fx/packs/${packs[$c]}" >/dev/null 2>&1 || true
    # Lunii.QT keeps ID3 tags in 7z STUdio packs (bug): compare with its zip import instead.
    refcase=$c; [[ $c == studio_7z ]] && refcase=studio_zip
    if diff -rq -x .metadata_never_index out_ref/$d/$refcase out_swift/$d/$c >/dev/null; then
      echo "✅ $d/$c"
    else
      echo "❌ $d/$c"; diff -rq -x .metadata_never_index out_ref/$d/$refcase out_swift/$d/$c | head -5; fail=1
    fi
  done
done
exit $fail
