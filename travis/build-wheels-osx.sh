#!/bin/bash
# Build libvosk.dyld and the Python wheel for macOS on Apple Silicon (arm64), linked against the Accelerate framework
# (same layout as the vosk 0.3.44 macOS wheel: Kaldi and OpenFst static, only system libraries dynamic).
#
#   travis/build-wheels-osx.sh
#
# Outputs go to $OUT (default: wheelhouse/): vosk-osx-arm64/libvosk.dyld + vosk_api.h, and the wheel.
# Needs an Apple Silicon Mac, Xcode command line tools, autoconf, automake, libtool, and a Python 3 with pip,
# setuptools, wheel and cffi.
set -e -x

VOSK_SOURCE=${VOSK_SOURCE:-$(cd "$(dirname "$0")/.." && pwd)}
OUT=${OUT:-$VOSK_SOURCE/wheelhouse}
WORK=${WORK:-$VOSK_SOURCE/build-osx-arm64}
PYTHON=${PYTHON:-python3}
JOBS=${JOBS:-$(sysctl -n hw.ncpu)}
OPENFST_VERSION=1.8.0
KALDI_ROOT=$WORK/kaldi
OPENFST_ROOT=$KALDI_ROOT/tools/openfst

if [ "$(uname -s)" != "Darwin" ] || [ "$(uname -m)" != "arm64" ]; then
    echo "This script builds on Apple Silicon (macOS arm64) only."
    exit 1
fi
export MACOSX_DEPLOYMENT_TARGET=11.0
mkdir -p "$WORK" "$OUT"

# Kaldi (vosk branch) and OpenFst, as in travis/Dockerfile.manylinux
if [ ! -d "$KALDI_ROOT" ]; then
    git clone -b vosk --single-branch --depth 1 https://github.com/alphacep/kaldi "$KALDI_ROOT"
fi
if [ ! -f "$OPENFST_ROOT/lib/libfst.a" ]; then
    [ -d "$OPENFST_ROOT/.git" ] || git clone --single-branch --depth 1 https://github.com/alphacep/openfst "$OPENFST_ROOT"
    cd "$OPENFST_ROOT"
    autoreconf -i
    CFLAGS="-O3" CXXFLAGS="-O3" ./configure --prefix="$OPENFST_ROOT" --enable-static --disable-shared \
        --enable-far --enable-ngram-fsts --enable-lookahead-fsts --with-pic --disable-bin
    make -j "$JOBS"
    make install
    find "$OPENFST_ROOT/src" -name "*.o" -delete
fi
if [ ! -f "$KALDI_ROOT/src/online2/kaldi-online2.a" ] || [ ! -f "$KALDI_ROOT/src/rnnlm/kaldi-rnnlm.a" ]; then
    cd "$KALDI_ROOT/src"
    # makefiles/darwin.mk uses -O1 -g and x86-only SSE flags, and configure compiles a test program with them.
    # Patch it before configure: optimize, drop debug info and the SSE flags.
    sed -i '' -e 's/ -O1 / -O3 /' -e 's/-pthread \\$/-pthread/' -e '/^ *-g # -O0 -DKALDI_PARANOID$/d' \
        -e 's/-msse -msse2 //' makefiles/darwin.mk
    ./configure --use-cuda=no --static --static-fst --fst-root="$OPENFST_ROOT" --fst-version="$OPENFST_VERSION"
    make -j "$JOBS" online2 rnnlm
    find "$KALDI_ROOT/src" -name "*.o" -delete
fi

# libvosk.dyld (the Python package loads this name on macOS)
cd "$VOSK_SOURCE/src"
rm -f ./*.o libvosk.*
make -j "$JOBS" EXT=dyld \
    KALDI_ROOT="$KALDI_ROOT" OPENFST_ROOT="$OPENFST_ROOT" \
    HAVE_OPENBLAS_CLAPACK=0 HAVE_ACCELERATE=1 \
    EXTRA_LDFLAGS="-Wl,-install_name,@rpath/libvosk.dyld"
mkdir -p "$OUT/vosk-osx-arm64"
cp libvosk.dyld vosk_api.h "$OUT/vosk-osx-arm64/"
rm -f ./*.o
otool -L "$OUT/vosk-osx-arm64/libvosk.dyld"

# Wheel (pure Python + the library, cffi ABI mode)
rm -rf "$VOSK_SOURCE/python/build" "$VOSK_SOURCE/python/vosk/libvosk.dyld"
VOSK_SYSTEM=Darwin VOSK_MACHINE=arm64 \
    "$PYTHON" -m pip -v wheel "$VOSK_SOURCE/python" --no-deps --no-build-isolation -w "$OUT"
rm -f "$VOSK_SOURCE/src/libvosk.dyld" "$VOSK_SOURCE/python/vosk/libvosk.dyld"
