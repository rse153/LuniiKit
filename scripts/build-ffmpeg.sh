#!/bin/zsh
# Builds a minimal, static, universal (arm64 + x86_64) ffmpeg for Lunii: audio decoding,
# MP3 encoding (LAME), resampling and loudness normalization only. Result: build/ffmpeg/ffmpeg
# (~ a few MB, no dependency). LGPL build (no --enable-gpl): see build/ffmpeg/LICENSES.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
OUT=$ROOT/build/ffmpeg
WORK=$ROOT/build/ffmpeg-src
MIN_OS=14.0

FFMPEG_VERSION=7.1.1
FFMPEG_SHA256=733984395e0dbbe5c046abda2dc49a5544e7e0e1e2366bba849222ae9e3a03b1
LAME_VERSION=3.100
LAME_SHA256=ddfe36cab873794038ae2c1210557ad34857a4b6bdc515785d1da9e175b1da1e
# Bump when the configure options below change, so existing builds are redone.
CONFIG_REV=3

if [[ -x $OUT/ffmpeg && "$($OUT/ffmpeg -hide_banner -version | head -1)" == *"$FFMPEG_VERSION"* \
      && "$(cat $OUT/.config-rev 2>/dev/null)" == "$CONFIG_REV" && "${FORCE:-0}" != 1 ]]; then
  echo "✅ ffmpeg déjà compilé : $OUT/ffmpeg"; exit 0
fi

mkdir -p "$WORK" "$OUT"
fetch() { # url file sha256
  [[ -f $WORK/$2 ]] || curl -fL --retry 3 -o "$WORK/$2.part" "$1" && { [[ -f $WORK/$2 ]] || mv "$WORK/$2.part" "$WORK/$2"; }
  local got=$(shasum -a 256 "$WORK/$2" | cut -d' ' -f1)
  [[ $got == $3 ]] || { echo "❌ empreinte inattendue pour $2 : $got"; rm -f "$WORK/$2"; exit 1; }
}
fetch "https://ffmpeg.org/releases/ffmpeg-$FFMPEG_VERSION.tar.xz" ffmpeg.tar.xz $FFMPEG_SHA256
fetch "https://downloads.sourceforge.net/project/lame/lame/$LAME_VERSION/lame-$LAME_VERSION.tar.gz" lame.tar.gz $LAME_SHA256

JOBS=$(sysctl -n hw.ncpu)
for ARCH in arm64 x86_64; do
  B=$WORK/$ARCH PREFIX=$WORK/$ARCH/prefix
  rm -rf "$B"; mkdir -p "$B" "$PREFIX"
  tar -xzf "$WORK/lame.tar.gz" -C "$B"
  tar -xJf "$WORK/ffmpeg.tar.xz" -C "$B"
  FLAGS="-arch $ARCH -mmacosx-version-min=$MIN_OS -O2"

  echo "▶︎ LAME ($ARCH)"
  ( cd "$B/lame-$LAME_VERSION"
    sed -i '' '/lame_init_old/d' include/libmp3lame.sym
    CFLAGS="$FLAGS" LDFLAGS="$FLAGS" ./configure --host=${ARCH/arm64/aarch64}-apple-darwin --prefix="$PREFIX" \
      --disable-shared --enable-static --disable-frontend --disable-gtktest --disable-dependency-tracking >/dev/null
    make -j$JOBS >/dev/null 2>&1 && make install >/dev/null 2>&1 )

  echo "▶︎ ffmpeg ($ARCH)"
  ( cd "$B/ffmpeg-$FFMPEG_VERSION"
    ./configure --prefix="$PREFIX" --enable-cross-compile --arch=$ARCH --target-os=darwin \
      --cc="clang -arch $ARCH" --extra-cflags="$FLAGS -I$PREFIX/include" --extra-ldflags="$FLAGS -L$PREFIX/lib" \
      --disable-everything --disable-autodetect --disable-network --disable-doc --disable-debug \
      --disable-ffplay --disable-ffprobe --disable-x86asm --disable-avdevice --disable-swscale --disable-postproc \
      --enable-static --disable-shared --enable-small \
      --enable-libmp3lame --enable-encoder=libmp3lame,pcm_s16le \
      --enable-decoder=mp3,mp3float,mp2,mp2float,mp1,aac,aac_latm,ac3,eac3,alac,flac,vorbis,opus,wmav1,wmav2 \
      --enable-decoder='pcm_s16le,pcm_s16be,pcm_s24le,pcm_s24be,pcm_s32le,pcm_s32be,pcm_f32le,pcm_f32be,pcm_f64le,pcm_u8,pcm_alaw,pcm_mulaw,adpcm_ima_wav,adpcm_ms' \
      --enable-demuxer=mp3,wav,aiff,flac,ogg,mov,aac,matroska,asf,w64,caf \
      --enable-parser=mpegaudio,aac,aac_latm,flac,vorbis,opus \
      --enable-muxer=mp3,null --enable-protocol=file,pipe \
      --enable-filter=abuffer,abuffersink,aformat,anull,aresample,loudnorm,volume,silencedetect,atrim >/dev/null
    make -j$JOBS >/dev/null 2>&1 )
done

lipo -create "$WORK/arm64/ffmpeg-$FFMPEG_VERSION/ffmpeg" "$WORK/x86_64/ffmpeg-$FFMPEG_VERSION/ffmpeg" -output "$OUT/ffmpeg"
strip -x "$OUT/ffmpeg"
mkdir -p "$OUT/LICENSES"
cp "$WORK/arm64/ffmpeg-$FFMPEG_VERSION/COPYING.LGPLv2.1" "$OUT/LICENSES/ffmpeg-LGPL-2.1.txt"
cp "$WORK/arm64/lame-$LAME_VERSION/COPYING" "$OUT/LICENSES/lame-LGPL.txt"
cat > "$OUT/LICENSES/README.txt" <<TXT
ffmpeg $FFMPEG_VERSION (https://ffmpeg.org/releases/ffmpeg-$FFMPEG_VERSION.tar.xz) et LAME $LAME_VERSION
(https://lame.sourceforge.io), compilés sans modification, en LGPL, par scripts/build-ffmpeg.sh.
TXT
echo $CONFIG_REV > "$OUT/.config-rev"
echo "✅ $OUT/ffmpeg ($(du -h "$OUT/ffmpeg" | cut -f1))"
