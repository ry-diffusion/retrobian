#!/usr/bin/env bash
# Retrobian installer, embedded in the binary. Everything lives in $RETROBIAN_HOME (~/.retrobian).
set -euo pipefail
R=${RETROBIAN_HOME:-$HOME/.retrobian}
EMU=$R/emulator SDKS=$R/sdks GCC=$R/toolchains/gcc-2.9
DL=$R/downloads W=$R/build
ARCHIVE=https://archive.org/download/nokia_sdks_n_dev_tools
QEMBIAN_REV=debcf0e8758983bef07d370a21ce4217b33b131b
OS=$(uname -s)
export LC_ALL=C PYTHONDONTWRITEBYTECODE=1

# id | name | firmware version | main image bytes | sha256 | qembian ISI replies
# (the emulator's addresses are tied to the exact firmware version)
MODELS='nokia6600|Nokia 6600|5.53|23285863|12ca6e0db7edccec12c74ddf5098d5c3103affa587294f642c02165d5f53c6f1|isi-replies-nhl10.txt'

# id | file | bytes | sha1 | GnuPoc patch | devices
CATALOG='2.0|s60_sdk_v2_0.zip|106302582|5dcc3ad9c7695aa0485df541f0acee0b0e152538|gnupoc-s60_20-patch|2nd Edition (Nokia 6600)
2.1|S60_SDK_v21c_CW.zip|120472001|3c2c7db52f2c1cafc8d07ca2258caf8fe796d667|gnupoc-s60_21_cw-patch|2nd Edition FP1 (3230, 6260, 6670, 7610)
2.6|s60_2nd_fp2_sdk.zip|157290771|e32e267fb5f849464d7ba5e8e9df06762cac2489|gnupoc-s60_26-patch|2nd Edition FP2 (6630, 6680)
2.8|s60_2nd_sdk_fp3.zip|159681439|647aac9936fc85bebf9576500400cb1107871567|gnupoc-s60_28-patch|2nd Edition FP3 (N70, N72, N90)'

say() { echo "==> $*"; }
die() { echo "error: $*" >&2; exit 1; }
hash_of() { python3 -I -c 'import hashlib,sys; print(hashlib.new(sys.argv[1], open(sys.argv[2],"rb").read()).hexdigest())' "$1" "$2"; }

need() {
  local missing=() c
  for c in "$@"; do command -v "$c" >/dev/null || missing+=("$c"); done
  [ ${#missing[@]} = 0 ] && return
  echo "Missing programs: ${missing[*]}" >&2
  if [ "$OS" = Darwin ]; then echo "Run: brew install python ninja meson pkgconf glib pixman unshield mtools" >&2
  elif command -v apt-get >/dev/null; then echo "Run: sudo apt install build-essential bison flex bzip2 xz-utils curl git patch perl unzip python3 python3-venv ninja-build meson pkg-config libglib2.0-dev libpixman-1-dev unshield mtools" >&2
  elif command -v dnf >/dev/null; then echo "Run: sudo dnf install gcc gcc-c++ make bison flex bzip2 xz curl git patch perl unzip python3 ninja-build meson pkgconf glib2-devel pixman-devel unshield mtools" >&2
  elif command -v pacman >/dev/null; then echo "Run: sudo pacman -S --needed base-devel curl git perl unzip python ninja meson glib2 pixman unshield mtools" >&2
  fi
  exit 1
}

# fetch_part URL FILE FROM END: appends what is missing. Not curl --retry, which would append the part again from its start
fetch_part() {
  local have try
  for try in 1 2 3 4 5 6 7 8 9 10; do
    have=0; [ ! -f "$2" ] || have=$(($(wc -c < "$2")))
    [ $(($3 + have)) -lt "$4" ] || return 0
    curl -fsSL --connect-timeout 30 --speed-limit 1000 --speed-time 60 -r "$(($3 + have))-$(($4 - 1))" "$1" >> "$2" || sleep "$try"
  done
  have=$(($(wc -c < "$2"))); [ $(($3 + have)) -ge "$4" ]
}

# fetch URL DEST ALGORITHM HASH [BYTES]: with BYTES it downloads 8 parts (archive.org throttles each connection)
fetch() {
  local url=$1 out=$2 algo=$3 want=$4 size=${5:-} i pids=()
  mkdir -p "$(dirname "$out")"
  [ -f "$out" ] && [ "$(hash_of "$algo" "$out")" = "$want" ] && return
  say "Downloading $(basename "$out")"
  if [ -n "$size" ]; then
    for i in 0 1 2 3 4 5 6 7; do
      fetch_part "$url" "$out.$i" $((size * i / 8)) $((size * (i + 1) / 8)) & pids+=($!)
    done
    for i in ${pids[@]+"${pids[@]}"}; do wait "$i" || die "download interrupted; run it again to resume"; done
    cat "$out".[0-7] > "$out"; rm -f "$out".[0-7]
  else
    curl -fsSL --retry 8 --retry-all-errors -o "$out" "$url"
  fi
  [ "$(hash_of "$algo" "$out")" = "$want" ] || { rm -f "$out" "$out".[0-7]; die "$(basename "$out") is corrupted; run it again"; }
}

qembian() {
  local q=$EMU/qembian
  [ -f "$q/.done" ] && return
  rm -rf "$q"; mkdir -p "$q"
  say "Downloading qembian"
  git -C "$q" init -q
  git -C "$q" fetch -q --depth 1 https://github.com/emgfc/qembian "$QEMBIAN_REV"
  git -C "$q" checkout -q FETCH_HEAD
  # GNU sed -i does not exist on macOS
  perl -0pi -e 's{sed -i "/CONFIG_NGAGE/d" ("\$SRC/hw/arm/meson.build")}{perl -ni -e "print unless /CONFIG_NGAGE/" $1};
    s{sed -i "1a (arm_common_ss[^\n]*)" ("\$SRC/hw/arm/meson.build")}{LINE="$1" perl -pi -e \x27\$_ .= "\$ENV{LINE}\\n" if \$. == 1\x27 $2}' "$q/scripts/build-qemu-ngage.sh"
  ! grep -q '^sed -i' "$q/scripts/build-qemu-ngage.sh" || die "the qembian build script changed"
  touch "$q/.done"
}

emulator() {
  [ -x "$EMU/qemu-system-arm" ] && { say "Emulator already installed"; return; }
  need curl git patch perl python3 ninja meson pkg-config cc
  qembian
  local q=$EMU/qembian
  fetch https://download.qemu.org/qemu-11.1.3.tar.xz "$q/downloads/qemu-11.1.3.tar.xz" sha256 5a8289c7940dc77d3873c81a6c29ba3afe1446fc9d36e77fa1658cdbecb84b22
  say "Building the emulator (about 7 minutes)"
  (cd "$q" && bash scripts/build-qemu-ngage.sh)
  local id isi _; IFS='|' read -r id _ _ _ _ isi <<< "$MODELS"
  cp "$q/src/qemu-ngage/$isi" "$EMU/$id.isi"
  # the SIM service table reply is too short for the 6600: its modem software dies reading it, and opening Contacts
  # took the whole system down
  perl -pi -e 's/^reply 09 13 14 len=7 /reply 09 13 14 len=40 /' "$EMU/$id.isi"
  grep -q '^reply 09 13 14 len=40 ' "$EMU/$id.isi" || die "the qembian SIM replies changed"
  cp "$q/build/qemu-ngage/build/qemu-system-arm" "$EMU/qemu-system-arm.new"
  mv "$EMU/qemu-system-arm.new" "$EMU/qemu-system-arm"
  rm -rf "$q/build" "$q/downloads"
  say "Emulator ready"
}

firmware() {
  local dir=${1:-} id name version size sum isi rom= lang f t=$W/firmware
  IFS='|' read -r id name version size sum isi <<< "$MODELS"
  [ -f "$dir" ] && dir=$(dirname "$dir")
  [ -d "$dir" ] || die "give the folder with the $name firmware $version"
  dir=$(cd "$dir" && pwd)
  need python3 git perl
  # known by content, so the file names do not matter
  while IFS= read -r f; do
    [ "$(hash_of sha256 "$f")" = "$sum" ] && { rom=$f; break; }
  done < <(find "$dir" -maxdepth 2 -type f -size "${size}c")
  [ -n "$rom" ] || die "no $name firmware $version in this folder"
  lang=$(find "$(dirname "$rom")" -maxdepth 1 -type f -name "$(basename "${rom%.*}").[0-9]*" | head -1)
  [ -n "$lang" ] || die "the language file (same name, numeric extension) is missing next to $(basename "$rom")"
  qembian
  say "Extracting the firmware"
  rm -rf "$t"; mkdir -p "$t" "$R/phones/$id"
  (cd "$EMU/qembian/eka1" && python3 tools/eka1_extract.py "$rom" "$lang" -o "$t/output" && python3 dct4_extract.py "$rom" "$lang" -o "$t/ppm") > "$t/log" 2>&1 || { tail -5 "$t/log" >&2; die "extraction failed"; }
  mv -f "$t/ppm/$(basename "$lang")" "$R/phones/$id/ppm"
  mv -f "$t/output/rom/ROM.bin" "$R/phones/$id/ROM.bin"
  rm -rf "$t"
  say "Firmware ready"
}

# the phone's own modem software, unscrambled, for the emulated SIM card
sim() {
  local id=${MODELS%%|*} p v=$W/venv
  p=$R/phones/$id
  [ -f "$p/ROM.bin" ] || die "import the firmware first: retrobian firmware FOLDER"
  [ -f "$p/flash.img" ] || die "start the phone once without the SIM: retrobian"
  [ -f "$p/ROM-sim.bin" ] && [ -f "$EMU/$id.dsp" ] && return
  need python3 git perl
  qembian
  say "Preparing the modem"
  python3 -m venv "$v"
  "$v/bin/pip" -q --disable-pip-version-check install numpy
  "$v/bin/python" "$EMU/qembian/eka1/tools/nos_descramble.py" "$p/ROM.bin" "$p/ROM-sim.new" > /dev/null || die "could not unscramble the modem software"
  rm -rf "$v"
  cp "$EMU/qembian/src/qemu-ngage/dsp-replies-nhl10.txt" "$EMU/$id.dsp"
  mv "$p/ROM-sim.new" "$p/ROM-sim.bin"
}

gnupoc() {
  G=$W/gnupoc-package-1.22
  [ -d "$G" ] && return
  fetch https://www.martin.st/symbian/gnupoc-package-1.22.tar.gz "$DL/gnupoc-package-1.22.tar.gz" sha256 32c9e88eeeff53a5baf02f208e03ab9c42dc28e68991d761059807a28f8058ec
  mkdir -p "$W"; tar xzf "$DL/gnupoc-package-1.22.tar.gz" -C "$W"
}

# host compilers with the flags that 90s C code needs
hostcc() {
  local dir=$1 arch=$2 cc=/usr/bin/cc cxx=/usr/bin/c++ n
  local c="-std=gnu89 -fcommon -w -Wno-implicit-function-declaration -Wno-implicit-int -Wno-int-conversion -Wno-incompatible-pointer-types -Wno-return-type"
  local x="-std=gnu++98 -fcommon -w"
  if [ "$OS" = Darwin ]; then c="$c -Wno-incompatible-function-pointer-types"; x="$x -Wno-c++11-narrowing -Wno-register"
  else c="$c -Wno-return-mismatch"; x="$x -fpermissive"; fi
  mkdir -p "$dir"
  for n in cc gcc; do printf '#!/bin/sh\nexec %s %s %s "$@"\n' "$cc" "$arch" "$c" > "$dir/$n"; done
  for n in c++ g++; do printf '#!/bin/sh\nexec %s %s %s "$@"\n' "$cxx" "$arch" "$x" > "$dir/$n"; done
  chmod +x "$dir"/*
}

toolchain() {
  [ -f "$GCC/.done" ] && return
  need curl patch perl python3 make bison cc bzip2
  local arch= t b=$W/gcc log=$W/toolchain.log
  if [ "$OS" = Darwin ]; then
    arch="-arch x86_64"   # GCC 2.9 is not safe on an arm64 host; Apple Silicon runs it through Rosetta
    arch -x86_64 /usr/bin/true 2>/dev/null || die "install Rosetta: softwareupdate --install-rosetta"
  elif [ "$(uname -m)" != x86_64 ]; then
    die "on Linux the SDK only works on x86-64 (the phone also runs on ARM)"
  fi
  gnupoc
  fetch https://www.martin.st/symbian/gcc-539-2aeh-source.tar.bz2 "$DL/gcc-539-2aeh-source.tar.bz2" sha256 699e3f25859cc9ff0688306fc26c0d54bf38e17cc66f849e8f9a447511915e67
  say "Building Symbian's GCC 2.9 (about 3 minutes)"
  rm -rf "$b" "$GCC"; mkdir -p "$b/obj" "$GCC"
  tar xjf "$DL/gcc-539-2aeh-source.tar.bz2" -C "$b"
  (cd "$b" && patch -p0 -s < "$G/tools/gcc-539.patch")
  # dlltool uses the file after closing it, which crashes on macOS
  perl -0pi -e 's/(while \(arfile\)\s*\{)(.*?)bfd_close \(arfile\);\s*arfile = bfd_openr_next_archived_file \(f, arfile\);/$1\n\t  bfd *prev = arfile;$2arfile = bfd_openr_next_archived_file (f, prev);\n\t  bfd_close (prev);/s' "$b/src/binutils/dlltool.c"
  grep -q 'bfd_close (prev)' "$b/src/binutils/dlltool.c" || die "could not patch dlltool"
  hostcc "$b/host" "$arch"
  (
    export PATH=$b/host:$PATH CC=gcc CFLAGS="-g0 -O0" CONFIG_SHELL=/bin/bash
    cd "$b/obj"
    /bin/bash ../src/configure --prefix="$GCC" --target=arm-epoc-pe --host=x86_64-unknown-linux-gnu --build=x86_64-unknown-linux-gnu
    for t in all-binutils all-gas all-ld all-gcc install-binutils install-gas install-ld install-gcc; do
      make MAKEINFO=true CC=gcc CFLAGS="-g0 -O0" $t
    done
  ) > "$log" 2>&1 || { tail -5 "$log" >&2; die "GCC did not build; see $log"; }
  cp "$G/tools/arm-specs" "$GCC/lib/gcc-lib/arm-epoc-pe/2.9-psion-98r2/specs"
  ln -sf ../lib/gcc-lib/arm-epoc-pe/2.9-psion-98r2/cpp "$GCC/bin/arm-epoc-pe-cpp"
  ln -sf arm-epoc-pe-cpp "$GCC/bin/cpp"

  say "Building the Symbian tools"
  hostcc "$b/tools" ""
  (
    export PATH=$b/tools:$PATH CC=gcc CXX=g++
    cd "$G/tools"
    perl -pi -e 's/-gstabs\+?//g' $(find petran-1.1.0 makesis-2.0.0 bmconv-1.1.0-2 rcomp-7.0.1 -name Makefile)
    perl -pi -e 's/\(foundPath > 0\)/(foundPath != 0)/' bmconv-1.1.0-2/src/pbmcomp.cpp
    perl -pi -e 's/\(wcslen\(DESTFILE\) \+ sizeof\(WCHAR\)\)/(wcslen(DESTFILE) + 1)/' makesis-2.0.0/src/parsecmd.cpp
    perl -pi -e 's/#include <assert.h>/#include <assert.h>\n#undef verify\n#define verify(x) assert(x)/' petran-1.1.0/deflate/farray.h
    make -C petran-1.1.0; cp petran-1.1.0/petran/petran petran-1.1.0/e32uid/uidcrc "$GCC/bin"
    make -C makesis-2.0.0; cp makesis-2.0.0/src/makesis "$GCC/bin"
    make -C bmconv-1.1.0-2; cp bmconv-1.1.0-2/src/bmconv "$GCC/bin"
    make -C rcomp-7.0.1; cp rcomp-7.0.1/src/rcomp "$GCC/bin"
    gcc genaif.c -o "$GCC/bin/genaif"
    g++ aiftool.cpp -o "$GCC/bin/aiftool"
    g++ mifconv.cpp -o "$GCC/bin/mifconv"
    cp del copy "$GCC/bin"
  ) >> "$log" 2>&1 || { tail -5 "$log" >&2; die "the tools did not build; see $log"; }
  ln -sf "$(type -P make)" "$GCC/bin/extmake"
  ln -sf "$(type -P true)" "$GCC/bin/rem"   # -P: `true` is also a bash builtin
  touch "$GCC/.done"
  rm -rf "$b"
}

entry() { local e; e=$(grep "^$1|" <<< "$CATALOG") || die "there is no version '$1'; see: retrobian sdk list"; echo "$e"; }
current() { basename "$(readlink "$SDKS/current" 2>/dev/null)" 2>/dev/null | sed 's/^s60-//'; }

sdk_list() {
  local id file size sum patch desc mark cur; cur=$(current)
  while IFS='|' read -r id file size sum patch desc; do
    mark=" "; [ -d "$SDKS/s60-$id" ] && mark="+"; [ "$id" = "$cur" ] && mark="*"
    printf ' %s %s  %-44s %4d MB\n' "$mark" "$id" "$desc" $((size / 1000000))
  done <<< "$CATALOG"
  echo; echo "* in use   + installed"
}

sdk_use() {
  [ -d "$SDKS/s60-$1" ] || die "version $1 is not installed; run: retrobian sdk install $1"
  ln -sfn "s60-$1" "$SDKS/current"
  cat > "$R/env.sh" <<EOF
# Environment of the SDK in use (bash/zsh): . "$R/env.sh"
export EPOCROOT="$R/sdks/current/"
export PATH="$GCC/bin:$R/sdks/current/epoc32/tools:\$PATH"
EOF
  printf '%s\n' "// clangd only: GCC 2.9 sees these classes through their friend declarations, Clang does not" 'class TCleanupStackItem;' 'class RDir;' > "$R/clangd.h"
  cat > "$R/clangd.yaml" <<EOF
# Editor only; Symbian's GCC 2.9 does the real build.
CompileFlags:
  Add: [-xc++, -include, "$R/clangd.h", -std=gnu++98, --target=armv4t-none-eabi, -nostdinc, -fshort-wchar, -fdeclspec, -ferror-limit=0, -w, -D_UNICODE, -D__wchar_t=wchar_t, -D__SYMBIAN32__, -D__GCC32__, -D__EPOC32__, -D__MARM__, -D__MARM_ARMI__, -I../inc, "-I$R/sdks/current/epoc32/include"]
Diagnostics:
  Suppress: [template_spec_needs_header, member_extra_qualification]
EOF
  say "SDK S60 $1 in use"
}

sdk_install() {
  local id file size sum patch desc x=$W/sdk d g cab
  IFS='|' read -r id file size sum patch desc <<< "$(entry "${1:-2.0}")"
  toolchain
  if [ -d "$SDKS/s60-$id" ]; then say "SDK S60 $id already installed"; [ -n "$(current)" ] || sdk_use "$id"; return; fi
  need unzip unshield perl patch
  gnupoc
  fetch "$ARCHIVE/$file" "$DL/$file" sha1 "$sum" "$size"
  say "Installing SDK S60 $id"
  rm -rf "$x"; mkdir -p "$x/zip" "$x/cab" "$x/sdk"
  unzip -qn "$DL/$file" -d "$x/zip"
  cab=$(find "$x/zip" -iname data2.cab | head -1)
  [ -n "$cab" ] || die "no data2.cab inside $file"
  (cd "$x/cab" && for g in Epoc32 Examples SymbianSampleCode Series60Ex Series60Doc Series60Tools; do unshield -g $g x "$cab" > /dev/null || true; done)
  [ -d "$x/cab/Epoc32" ] || die "unexpected contents in $file"
  for d in "$x/cab"/*/; do d=$(basename "$d"); mv "$x/cab/$d" "$x/sdk/$(tr A-Z a-z <<< "$d")"; done
  d=$x/sdk
  (
    cd "$G/sdks"
    perl ./lowercase "$d/epoc32/tools"
    perl ./lowercase -map_paths headers "$d/epoc32/include"
    perl ./lowercase -map_files libraries "$d/epoc32/release"
    if [ ! -d "$d/EPOC32" ]; then   # case-sensitive disk
      perl ./lowercase -symlink "$d/epoc32/include"
      perl ./lowercase -symlink "$d/epoc32/release"
    fi
    perl ./lowercase "$d/epoc32/data"
    perl ./fixinclude "$d/epoc32/include"
    for g in series60ex examples; do
      [ -d "$d/$g" ] || continue
      perl ./lowercase "$d/$g"; perl ./fixinclude "$d/$g"; perl ./fixexamples "$d/$g"
    done
    cd "$d/epoc32/tools"
    find . \( -name '*.pl' -o -name '*.pm' \) -exec perl -pi -e 's/\r$//' {} +
    patch -p1 -s < "$G/sdks/$patch"
    find . -name '*.orig' -delete
    # modern Perl: defined(%hash) is an error, and -w floods the output
    find . \( -name '*.pl' -o -name '*.pm' \) -exec perl -pi -e 's/\bdefined\s*\(\s*([%@])/($1/g; s/\bdefined\s+([%@])/$1/g; s/^(#!\s*\S*perl\S*)\s+-w/$1/' {} +
    for g in *.pl bldmake abld makmake bmconv rcomp makesis petran makekeys extmake; do [ ! -f "$g" ] || chmod a+x "$g"; done
  ) > "$W/sdk-$id.log" 2>&1 || { tail -5 "$W/sdk-$id.log" >&2; die "could not adapt the SDK; see $W/sdk-$id.log"; }
  mkdir -p "$SDKS"; mv "$x/sdk" "$SDKS/s60-$id"
  rm -rf "$x"
  [ -n "$(current)" ] || sdk_use "$id"
  say "SDK S60 $id ready"
}

sdk_remove() {
  entry "${1:-}" > /dev/null
  [ -d "$SDKS/s60-$1" ] || die "version $1 is not installed"
  [ "$(current)" != "$1" ] || die "version $1 is in use; switch first: retrobian sdk use OTHER"
  rm -rf "$SDKS/s60-$1"
  say "SDK S60 $1 removed"
}

new_project() {
  local n=${1:-}
  [[ $n =~ ^[a-z][a-z0-9_]*$ ]] || die "invalid name: use lowercase letters, digits and _"
  [ ! -e "$n" ] || die "$n already exists"
  mkdir -p "$n/src" "$n/inc" "$n/group"
  printf '%s\n' '#include <e32std.h>' '' 'GLDEF_C TInt E32Main()' '{' '    return 0;' '}' > "$n/src/$n.cpp"
  printf '%s\n' PRJ_MMPFILES "$n.mmp" > "$n/group/bld.inf"
  printf '%s\n' "TARGET        $n.exe" 'TARGETTYPE    exe' 'UID           0' '' 'SOURCEPATH    ../src' "SOURCE        $n.cpp" '' \
    'USERINCLUDE   ../inc' 'SYSTEMINCLUDE /epoc32/include' '' 'LIBRARY       euser.lib' > "$n/group/$n.mmp"
  [ ! -f "$R/clangd.yaml" ] || cp "$R/clangd.yaml" "$n/.clangd"
  say "Project created in $n"
}

build() {
  [ -f "$R/env.sh" ] || die "install an SDK first: retrobian sdk install"
  local d=$PWD
  while [ ! -f "$d/group/bld.inf" ]; do [ "$d" != / ] || die "group/bld.inf not found; go to the project folder"; d=$(dirname "$d"); done
  . "$R/env.sh"
  cd "$d/group"
  bldmake bldfiles
  # the old abld returns 0 even on errors
  abld build armi urel 2>&1 | tee "$d/group/build.log"
  ! grep -qE '^make.*(\*\*\*|Error [0-9])' "$d/group/build.log" || { rm -f "$d/group/build.log"; die "the build failed"; }
  rm -f "$d/group/build.log"
  say "Output in $R/sdks/current/epoc32/release/armi/urel"
}

cmd=${1:-}; [ $# = 0 ] || shift
case $cmd in
  emulator|firmware|build|toolchain|sim) "$cmd" "$@" ;;
  app)
    need python3 mformat mcopy
    export RETROBIAN_HOME=$R RETROBIAN_PHONE=${MODELS%%|*}
    exec python3 -I "$R/apps.py" "$@" ;;
  new) new_project "$@" ;;
  sdk)
    sub=${1:-list}; [ $# = 0 ] || shift
    case $sub in list) sdk_list ;; install|use|remove) [ "$sub" = install ] || [ $# = 1 ] || die "give the version, for example: retrobian sdk $sub 2.0"; "sdk_$sub" "$@" ;; *) die "usage: sdk list | install | use | remove" ;; esac ;;
  setup) emulator; sdk_install 2.0; [ -z "${1:-}" ] || firmware "$1" ;;
  *) die "unknown command: $cmd" ;;
esac
