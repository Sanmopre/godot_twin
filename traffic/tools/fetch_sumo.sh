#!/usr/bin/env bash
# Fetches SUMO (https://eclipse.dev/sumo, EPL-2.0) for the optional traffic module, once, into traffic/third_party/sumo:
#
#   include/libsumo/*.h     the C++ libsumo API
#   lib/                    libsumocpp import library (Windows)
#   bin/                    libsumocpp + netconvert and the libraries they load (copied next to the extension)
#   LICENSE, NOTICE.md      SUMO's licence (shipped with the addon)
#
# Windows: the official binary release (sumo-win64-<v>.zip): libsumocpp.dll/.lib, netconvert.exe and their DLLs.
# Linux:   the source release, built with no optional libraries (no GUI, PROJ, GDAL, Arrow...): Xerces-C only
#          (apt: libxerces-c-dev). The libraries get RUNPATH $ORIGIN.
# SUMO_FROM_SOURCE=1 builds from source on Windows too (needs Xerces-C: XERCES_PREFIX=<vcpkg installed/x64-windows>).
#
# Internet is needed here only (build time). Nothing is downloaded at run time.
#   traffic/tools/fetch_sumo.sh [version]        default 1.29.0; skips the work if that version is already there
set -euo pipefail
VERSION="${1:-${SUMO_VERSION:-1.29.0}}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/third_party/sumo"
DL="$ROOT/third_party/downloads"
JOBS="$(nproc 2>/dev/null || echo 4)"

if [ -f "$DEST/VERSION" ] && [ "$(cat "$DEST/VERSION")" = "$VERSION" ]; then
  echo "SUMO $VERSION already in $DEST"
  exit 0
fi
rm -rf "$DEST"
mkdir -p "$DEST/include" "$DEST/lib" "$DEST/bin" "$DL"

fetch() {  # url file
  if [ ! -s "$DL/$2" ]; then
    echo "downloading $1"
    curl -fL --retry 3 -o "$DL/$2.part" "$1"
    mv "$DL/$2.part" "$DL/$2"
  fi
}

case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*) WINDOWS=1 ;;
  *) WINDOWS=0 ;;
esac

if [ "$WINDOWS" = 1 ] && [ "${SUMO_FROM_SOURCE:-0}" != 1 ]; then
  ZIP="sumo-win64-$VERSION.zip"
  fetch "https://sumo.dlr.de/releases/$VERSION/$ZIP" "$ZIP"
  rm -rf "$DL/unzip" && mkdir -p "$DL/unzip"
  # (Python, not unzip: CI runners' Git Bash has no unzip) everything but the docs, tools and data folders
  python - "$DL/$ZIP" "$DL/unzip" <<'EOF'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as z:
    z.extractall(sys.argv[2], [m for m in z.namelist() if m.split("/")[1:2] not in (["docs"], ["tools"], ["data"])])
EOF
  SRC="$DL/unzip/sumo-win64-$VERSION"
  cp -r "$SRC/include/libsumo" "$DEST/include/"
  cp "$SRC/bin/libsumocpp.lib" "$DEST/lib/"
  # libsumocpp.dll, netconvert.exe and the DLLs they load (the closure, from their import tables), without the
  # MSVC runtime (the application ships or requires it).
  python - "$SRC/bin" "$DEST/bin" <<'EOF'
import os, shutil, struct, sys
src, dst = sys.argv[1], sys.argv[2]
def imports(path):
    b = open(path, 'rb').read()
    pe = struct.unpack_from('<I', b, 0x3c)[0]
    nsec = struct.unpack_from('<H', b, pe + 6)[0]; optsz = struct.unpack_from('<H', b, pe + 20)[0]
    opt = pe + 24; dd = opt + (112 if struct.unpack_from('<H', b, opt)[0] == 0x20b else 96)
    rva = struct.unpack_from('<I', b, dd + 8)[0]
    secs = [struct.unpack_from('<III', b, pe + 24 + optsz + i * 40 + 8) for i in range(nsec)]  # vsize, va, rawsize
    raws = [struct.unpack_from('<I', b, pe + 24 + optsz + i * 40 + 20)[0] for i in range(nsec)]
    def off(r):
        for (vs, va, _), raw in zip(secs, raws):
            if va <= r < va + max(vs, 1): return r - va + raw
    out, p = [], off(rva)
    while struct.unpack_from('<I', b, p + 12)[0]:
        o = off(struct.unpack_from('<I', b, p + 12)[0]); out.append(b[o:b.index(b'\0', o)].decode()); p += 20
    return out
have = {f.lower(): f for f in os.listdir(src)}
seen, todo = set(), ['libsumocpp.dll', 'netconvert.exe']
while todo:
    f = todo.pop().lower()
    if f in seen or f not in have or f.startswith(('msvcp', 'vcruntime', 'concrt')): continue
    seen.add(f)
    todo += imports(os.path.join(src, have[f]))
for f in sorted(seen):
    shutil.copy2(os.path.join(src, have[f]), os.path.join(dst, have[f]))
print('copied', len(seen), 'files:', ', '.join(sorted(seen)))
EOF
  cp "$SRC/LICENSE" "$SRC/NOTICE.md" "$DEST/"
else
  TGZ="sumo-src-$VERSION.tar.gz"
  fetch "https://sumo.dlr.de/releases/$VERSION/$TGZ" "$TGZ"
  rm -rf "$DL/src" && mkdir -p "$DL/src"
  tar -xzf "$DL/$TGZ" -C "$DL/src"
  SRC="$DL/src/sumo-$VERSION"
  OPTS=(-DCMAKE_BUILD_TYPE=Release -DCHECK_OPTIONAL_LIBS=OFF
        -DENABLE_PYTHON_BINDINGS=OFF -DENABLE_JAVA_BINDINGS=OFF -DENABLE_CS_BINDINGS=OFF -DENABLE_C_BINDINGS=OFF
        -DENABLE_FMI=OFF -DENABLE_NETEDIT=OFF -DENABLE_PARQUET=OFF -DENABLE_PROJ=OFF -DENABLE_FOX=OFF
        -DENABLE_EIGEN=OFF -DENABLE_FMT=OFF -DENABLE_GTEST=OFF -DENABLE_TCMALLOC=OFF -DCCACHE_SUPPORT=OFF
        -DINSTALL_DLL_RUNTIMES=OFF)
  if [ "$WINDOWS" = 1 ]; then
    cmake -S "$SRC" -B "$DL/build" -A x64 -DMULTITHREADED_BUILD=ON -DCMAKE_PREFIX_PATH="${XERCES_PREFIX:?set XERCES_PREFIX}" "${OPTS[@]}"
    cmake --build "$DL/build" --config Release --target libsumocpp netconvert -- /m
    cp "$SRC/bin/libsumocpp.lib" "$DEST/lib/"
    cp "$SRC/bin/libsumocpp.dll" "$SRC/bin/netconvert.exe" "$DEST/bin/"
    cp "$XERCES_PREFIX"/bin/xerces-c*.dll "$DEST/bin/"
  else
    cmake -S "$SRC" -B "$DL/build" -G Ninja "${OPTS[@]}" -DCMAKE_INSTALL_RPATH='$ORIGIN' -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON
    cmake --build "$DL/build" --target libsumocpp netconvert -j "$JOBS"
    # (outputs go to <src>/bin; looked up in the build folder too, in case a SUMO version changes that)
    LIB="$(find "$SRC/bin" "$DL/build" -name 'libsumocpp.so' -print -quit)"
    NETCONVERT="$(find "$SRC/bin" "$DL/build" -type f -name 'netconvert' -perm -u+x -print -quit)"
    [ -n "$LIB" ] && [ -n "$NETCONVERT" ] || { echo "libsumocpp.so or netconvert not built"; exit 1; }
    cp "$LIB" "$NETCONVERT" "$DEST/bin/"
    # Xerces-C from the system: ship the exact library libsumocpp was linked with
    XERCES="$(ldd "$DEST/bin/libsumocpp.so" | awk '/libxerces-c/ {print $3}')"
    [ -n "$XERCES" ] || { echo "libsumocpp.so does not link Xerces-C?"; exit 1; }
    cp -L "$XERCES" "$DEST/bin/"
    ldd "$DEST/bin/libsumocpp.so" "$DEST/bin/netconvert" | grep -v "linux-vdso\|ld-linux" || true
  fi
  mkdir -p "$DEST/include/libsumo"
  cp "$SRC"/src/libsumo/*.h "$DEST/include/libsumo/"
  # the generated version header and config are not needed by the public API headers
  cp "$SRC/LICENSE" "$DEST/" && { cp "$SRC/NOTICE.md" "$DEST/" 2>/dev/null || true; }
fi
echo "$VERSION" > "$DEST/VERSION"
ls -la "$DEST/bin" "$DEST/lib"
