#!/bin/bash
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
# Build the tools the app runs, for Apple Silicon and macOS 13, from the pinned
# sources: a QEMU cut down to what the guests use, the libraries it loads, and
# debugfs and e2fsck. Python is not built: its pinned archive's own files go into
# the prefix, as far as the app needs them (python_runtime.py). The licence texts
# of all of it are taken from the source archives (licences.py), and the notices of
# the source files that were compiled are gathered from the build (notices.py).
# Last, the prefix is stamped with the archives it was built from and the files
# that came out (stamp.py); bundle.py takes no other. Nothing is downloaded and
# nothing outside the two folders given is written.
#
#   scripts/tools/build.sh <sources-folder> <work-folder> <prefix>
#
# <sources-folder>  the archives that scripts/tools/fetch.py saves. Only read.
# <work-folder>     a folder outside the repository, not used by an earlier build.
#                   Sources are unpacked and built there; the logs are in
#                   <work-folder>/logs.
# <prefix>          a new or empty folder outside the repository for the result:
#                   only the files that are shipped, with their licence texts in
#                   <prefix>/licences. It works wherever it is put, and holds
#                   neither of the folders' names.
#
# The tools are configured to live in a folder that no ordinary user can make,
# installed under <work-folder>/stage instead, and copied from there into the
# prefix with every load rewritten to start from the loading file.
#
# Needs the command line tools (their SDK and /usr/bin/python3), meson, ninja and
# pkg-config. The result is checked with scripts/tools/check.py.
set -euo pipefail

MINIMUM=13.0
# What is compiled into the tools as their home, so that nothing about this
# computer is. /var/empty belongs to the administrator and stays empty: no one
# else can put a file where a tool would look for its settings or data.
NEUTRAL=/var/empty/webos-tools
# In the order they are built: each may use the ones before it.
COMPONENTS="pcre2 gettext glib pixman libslirp e2fsprogs qemu"
PYTHON=/usr/bin/python3  # what the command line tools install

usage() { echo "usage: scripts/tools/build.sh <sources-folder> <work-folder> <prefix>" >&2; exit 2; }
die() { echo "ERROR: $1" >&2; exit 1; }

[ $# -eq 3 ] && [ -n "$1" ] && [ -n "$2" ] && [ -n "$3" ] || usage

HERE="$(cd "$(dirname "$0")" && pwd -P)"
ROOT="$(cd "$HERE/../.." && pwd -P)"
[ -x "$PYTHON" ] || die "$PYTHON is missing; install the command line tools"

# The path with every symbolic link followed, whether or not it exists yet.
resolve() { "$PYTHON" -I -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$1"; }
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

SOURCES="$(resolve "$1")"
WORK="$(resolve "$2")"
PREFIX="$(resolve "$3")"
SRC="$WORK/src"
BUILD="$WORK/build"
LOGS="$WORK/logs"
SHIMS="$WORK/shims"       # the build tools, and nothing else from where they live
STAGE="$WORK/stage"       # stands for / while installing
STAGED="$STAGE$NEUTRAL"
SDK_PC="$WORK/sdk-pkgconfig"

# Nothing may be made before all of these have passed.
for folder in "$WORK" "$PREFIX"; do
  case "$folder" in
    *[!A-Za-z0-9/._+-]*) die "build systems cannot take this path: $folder" ;;
  esac
  case "$(lower "$folder")/" in
    "$(lower "$ROOT")"/*) die "$folder is in the repository" ;;
  esac
done
for folder in "$SRC" "$BUILD" "$LOGS" "$SHIMS" "$STAGE" "$SDK_PC"; do
  [ ! -e "$folder" ] || die "$folder is there already; choose a new work folder"
done
if [ -e "$PREFIX" ]; then
  [ -d "$PREFIX" ] && [ -z "$(ls -A "$PREFIX")" ] || die "the prefix is not empty: $PREFIX"
fi
[ ! -e "$NEUTRAL" ] || die "$NEUTRAL exists; the build must not find anything there"
for tool in meson ninja pkg-config; do
  command -v "$tool" >/dev/null || die "$tool is not installed"
done
SDK="$(xcrun --sdk macosx --show-sdk-path)"
[ -f "$SDK/usr/include/ffi/ffi.h" ] || die "the SDK has no libffi: $SDK"

# "<name> <file> <sha256>" for each archive pinned in sources.json: those that are
# built or unpacked under their component's name, and under "-" the further ones
# that hold source and licence texts only.
PINS="$("$PYTHON" -I - "$HERE" $COMPONENTS python <<'END'
import sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import fetch
components = fetch.load(fetch.SOURCES)
pins = {c["name"]: c for c in components}
used = [(name, pins[name]) for name in sys.argv[2:]]
files = {fetch.saved_name(record) for _, record in used}
used += [("-", record) for _, record in fetch.archives(components)
         if fetch.saved_name(record) not in files]
for name, record in used:
    print(name, fetch.saved_name(record), record["sha256"])
END
)"
# The names check.py expects: of the firmware, and of the libraries to ship.
from_check() {
  "$PYTHON" -I -c '
import sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import check
print("\n".join(sorted(getattr(check, sys.argv[2]))))' "$HERE" "$1"
}
FIRMWARE="$(from_check FIRMWARE)"
LIBRARIES="$(from_check ALLOWED)"

while read -r name file sha256; do
  [ -f "$SOURCES/$file" ] || die "missing source: $SOURCES/$file (see scripts/tools/fetch.py)"
  got="$(shasum -a 256 "$SOURCES/$file" | cut -d' ' -f1)"
  [ "$got" = "$sha256" ] || die "$file is not the pinned source: SHA-256 $got"
done <<< "$PINS"

mkdir -p "$PREFIX"
mkdir -p "$SRC" "$BUILD" "$LOGS" "$SHIMS" "$STAGE" "$SDK_PC" "$WORK/home" "$WORK/tmp"
for tool in meson ninja pkg-config; do
  ln -s "$(command -v "$tool")" "$SHIMS/$tool"
done
while read -r name file sha256; do
  # Python is unpacked into the prefix by build_prefix; licences.py reads the rest.
  case "$name" in python|-) continue ;; esac
  mkdir "$SRC/$name"
  tar -xf "$SOURCES/$file" -C "$SRC/$name" --strip-components=1
done <<< "$PINS"
PYTHON_ARCHIVE="$SOURCES/$(awk '$1 == "python" { print $2 }' <<< "$PINS")"

# The system's libffi has no pkg-config entry, which GLib's build asks for.
cat > "$SDK_PC/libffi.pc" <<END
Name: libffi
Description: the libffi that macOS carries
Version: 3.4
Libs: -lffi
Cflags: -I$SDK/usr/include/ffi
END

TARGET="-arch arm64 -mmacosx-version-min=$MINIMUM"
# Build paths stay out of the results; a function newer than the target is an error.
COMPILE="$TARGET -ffile-prefix-map=$WORK=. -Werror=unguarded-availability-new"
LINK="$TARGET -Wl,-S -L$STAGED/lib"
JOBS="$(sysctl -n hw.ncpu)"

# A command with only what the build may see: no settings from the caller, no
# libraries but those built here and the system's.
clean() {
  env -i HOME="$WORK/home" TMPDIR="$WORK/tmp" LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 \
    PATH="$SHIMS:$STAGED/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    MACOSX_DEPLOYMENT_TARGET="$MINIMUM" SDKROOT="$SDK" \
    PKG_CONFIG_LIBDIR="$STAGED/lib/pkgconfig:$SDK_PC" \
    PIP_CONFIG_FILE=/dev/null PIP_NO_INDEX=1 PIP_DISABLE_PIP_VERSION_CHECK=1 \
    "$@"
}

# configure and make. A newer function that slips past the compiler would be
# weakly linked, and missing on an older macOS, so that is refused too.
autotools() {
  # -MD: beside each object, what it was compiled from, for notices.py. meson's
  # builds record that themselves.
  clean CC=clang CFLAGS="$COMPILE -O2 -MD" CPPFLAGS="-I$STAGED/include" \
    LDFLAGS="$LINK -Wl,-no_weak_imports" "$@"
}

# meson configure, build and install. --wrap-mode=nodownload: never fetch.
with_meson() {
  local name="$1"
  shift
  clean CC=clang OBJC=clang CFLAGS="$COMPILE" OBJCFLAGS="$COMPILE" \
    CPPFLAGS="-I$STAGED/include" LDFLAGS="$LINK" \
    meson setup "$BUILD/$name" "$SRC/$name" --prefix="$NEUTRAL" --libdir=lib \
      --buildtype=release --default-library=shared --wrap-mode=nodownload "$@"
  clean ninja -C "$BUILD/$name"
  clean meson install -C "$BUILD/$name" --no-rebuild --destdir "$STAGE"
}

# The installed pkg-config files name the neutral place; until the end, what they
# describe is in the stage.
find_in_stage() {
  local file
  for file in "$STAGED"/lib/pkgconfig/*.pc; do
    [ -f "$file" ] || continue
    sed -i '' "s|^prefix=$NEUTRAL\$|prefix=$STAGED|" "$file"
    if grep -qF "=$NEUTRAL" "$file"; then
      die "$file names $NEUTRAL in more than its prefix"
    fi
  done
}

build_pcre2() {
  cd "$BUILD/pcre2"
  autotools ../../src/pcre2/configure --prefix="$NEUTRAL" \
    --disable-static --enable-shared \
    --disable-pcre2grep-libz --disable-pcre2grep-libbz2 \
    --disable-pcre2test-libedit --disable-pcre2test-libreadline
  autotools make -j"$JOBS"
  autotools make install DESTDIR="$STAGE"
}

# Only libintl, the library GLib loads.
build_gettext() {
  cd "$BUILD/gettext"
  autotools ../../src/gettext/gettext-runtime/configure --prefix="$NEUTRAL" \
    --disable-static --enable-shared --with-included-gettext \
    --disable-java --disable-csharp --disable-d --disable-modula2 \
    --disable-libasprintf --disable-openmp \
    --without-libintl-prefix --without-libiconv-prefix
  autotools make -C intl -j"$JOBS"
  autotools make -C intl install DESTDIR="$STAGE"
}

build_glib() {
  with_meson glib -Dtests=false -Dglib_debug=disabled -Dnls=disabled \
    -Dintrospection=disabled -Dman-pages=disabled -Ddocumentation=false \
    -Ddtrace=disabled -Dsystemtap=disabled -Dsysprof=disabled -Dlibelf=disabled
}

build_pixman() {
  with_meson pixman -Dtests=disabled -Ddemos=disabled -Dgtk=disabled \
    -Dlibpng=disabled -Dopenmp=disabled
}

build_libslirp() {
  with_meson libslirp
}

# The two programs are linked against e2fsprogs' own libraries, built as static
# ones, and copied; nothing else of it is installed. Without dlopen: debugfs would
# otherwise load a readline library from wherever the system finds one by name,
# the current folder and the home folder's lib among them.
build_e2fsprogs() {
  cd "$BUILD/e2fsprogs"
  autotools ac_cv_lib_dl_dlopen=no ac_cv_func_dlopen=no \
    ../../src/e2fsprogs/configure --prefix="$NEUTRAL" \
    --disable-nls --disable-elf-shlibs --disable-bsd-shlibs --disable-fuse2fs \
    --disable-uuidd --disable-defrag --disable-imager --disable-resizer \
    --without-libarchive
  autotools make -j"$JOBS" libs
  autotools make -j"$JOBS" -C debugfs debugfs
  autotools make -j"$JOBS" -C e2fsck e2fsck
  local symbols
  symbols="$(nm -u debugfs/debugfs e2fsck/e2fsck)"
  if grep -qx _dlopen <<< "$symbols"; then die "debugfs or e2fsck can still load code"; fi
}

# Everything optional is off unless named here, so no SSH, TLS, curses, VDE, USB
# passthrough, compression or image library can be picked up. pixman is needed by
# the VNC server. The VMDK disk format (QEMU's own code, no library) is what the
# SDK archives hold: without it qemu-img takes such a disk for a raw one.
build_qemu() {
  cd "$BUILD/qemu"
  local modules=""
  # configure reads its package list with "tomli", which this Python has only
  # inside pip. It is given that copy under the name it looks for.
  if ! clean "$PYTHON" -c 'import tomllib' 2>/dev/null \
    && ! clean "$PYTHON" -c 'import tomli' 2>/dev/null; then
    modules="$WORK/pymodules"
    mkdir "$modules"
    echo 'from pip._vendor.tomli import TOMLDecodeError, load, loads' > "$modules/tomli.py"
  fi
  clean PYTHONPATH="$modules" ../../src/qemu/configure --prefix="$NEUTRAL" \
    --target-list=i386-softmmu --without-default-features \
    --enable-system --enable-tools --enable-slirp --enable-vnc \
    --enable-coreaudio --enable-cocoa --enable-pixman --enable-vmdk \
    --enable-stack-protector \
    --audio-drv-list=coreaudio --disable-docs \
    --disable-download --disable-install-blobs \
    --python="$PYTHON" --ninja="$SHIMS/ninja" --cc=clang --host-cc=clang --objcc=clang \
    --extra-cflags="$COMPILE" --extra-ldflags="$LINK"
  clean PYTHONPATH="$modules" ninja
  clean PYTHONPATH="$modules" DESTDIR="$STAGE" ninja install
}

# Makes a copied file find the shipped libraries beside itself.
relocate() {
  local file="$1" from load
  local -a changes
  case "$file" in
    */lib/*)
      from="@loader_path"
      changes=(-id "$from/${file##*/}") ;;
    *)
      from="@loader_path/../lib"
      changes=() ;;
  esac
  for load in $(otool -L "$file" | awk 'NR > 1 { print $1 }'); do
    case "$load" in
      "$NEUTRAL"/lib/*) changes[${#changes[@]}]=-change
        changes[${#changes[@]}]="$load"
        changes[${#changes[@]}]="$from/${load##*/}" ;;
    esac
  done
  if [ ${#changes[@]} -gt 0 ]; then install_name_tool "${changes[@]}" "$file"; fi
  # A changed file needs a new signature, and Apple Silicon runs no unsigned code.
  codesign --force --sign - "$file"
}

# The prefix gets the four programs, the libraries, the firmware, Python and the
# licence texts, nothing else.
build_prefix() {
  local file
  mkdir "$PREFIX/bin" "$PREFIX/lib" "$PREFIX/share" "$PREFIX/share/qemu" \
    "$PREFIX/share/qemu/keymaps"
  # -X: QEMU's installer adds an icon as a resource fork, which stops a strict
  # signature check of the program.
  cp -X "$STAGED/bin/qemu-system-i386" "$STAGED/bin/qemu-img" \
    "$BUILD/e2fsprogs/debugfs/debugfs" "$BUILD/e2fsprogs/e2fsck/e2fsck" "$PREFIX/bin/"
  for file in $LIBRARIES; do
    cp -X "$STAGED/lib/$file" "$PREFIX/lib/$file"
  done
  for file in $FIRMWARE; do
    install -m 644 "$SRC/qemu/pc-bios/$file" "$PREFIX/share/qemu/$file"
  done
  for file in "$PREFIX"/bin/* "$PREFIX"/lib/*; do
    chmod 755 "$file"
    relocate "$file"
  done
  clean "$PYTHON" -I -B "$HERE/python_runtime.py" "$PYTHON_ARCHIVE" "$PREFIX"
  clean "$PYTHON" -I -B "$HERE/licences.py" "$SOURCES" "$PREFIX"
  clean "$PYTHON" -I -B "$HERE/notices.py" "$WORK" "$PREFIX"
  # Last: it says that all of the above came from these archives.
  clean "$PYTHON" -I -B "$HERE/stamp.py" "$PREFIX" <<< "$PINS"
}

echo "SDK: $SDK"
started=$SECONDS
for component in $COMPONENTS prefix; do
  echo "building $component"
  began=$SECONDS
  mkdir "$BUILD/$component"
  # In a shell of its own, so that its folder changes end with it.
  set +e
  (set -e; "build_$component") > "$LOGS/$component.log" 2>&1
  status=$?
  set -e
  if [ "$status" -ne 0 ]; then
    tail -n 40 "$LOGS/$component.log" >&2
    die "$component did not build; see $LOGS/$component.log"
  fi
  find_in_stage
  echo "built $component in $((SECONDS - began)) s"
done
echo "built everything in $((SECONDS - started)) s"

# QEMU handles what the guest sends it, so its code must check its own stack.
protected="$(grep -c -- -fstack-protector-strong "$BUILD/qemu/build.ninja" || true)"
[ "$protected" -gt 0 ] || die "QEMU was built without the stack protector"
echo "QEMU: -fstack-protector-strong on $protected lines of its build.ninja"

"$PYTHON" -I -B "$HERE/check.py" "$PREFIX"
