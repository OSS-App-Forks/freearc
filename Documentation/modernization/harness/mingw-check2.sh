#!/bin/bash
# mingw-check2.sh: compiles the Windows-only units with MinGW-w64 (syntax only), with shims so that they are really
# parsed instead of stopping at a fatal error:
#  - "gui\gui.h" / "gui\gui.cpp" (backslash paths) -> symlinks with literal backslash names
#  - case-sensitive Windows SDK header names (ShObjIdl.h ...) -> symlinks to the lowercase MinGW headers
#  - HsFFI.h / Arc_stub.h (GHC headers) -> minimal stubs
#  - FAR plugin "_export" keyword -> defined away
# Compares error counts and unique messages between orig (c7ce7a7) and port.
set -u
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq >/dev/null 2>&1
apt-get install -y -qq g++-mingw-w64-i686 >/dev/null 2>&1 || { echo "apt failed"; exit 1; }
CXX=i686-w64-mingw32-g++
$CXX --version | head -1
MINC=/usr/i686-w64-mingw32/include
SHIM=/tmp/shim
mkdir -p $SHIM /tmp/w
for h in ShObjIdl.h ShlObj.h Windows.h WinBase.h WinUser.h CommCtrl.h ShellAPI.h RichEdit.h TlHelp32.h Psapi.h PowrProf.h; do
  l=$(echo "$h" | tr A-Z a-z)
  [ -f "$MINC/$l" ] && ln -sf "$MINC/$l" "$SHIM/$h"
done
cat > $SHIM/HsFFI.h <<EOF
#ifndef HSFFI_STUB_H
#define HSFFI_STUB_H
typedef long HsInt; typedef unsigned long HsWord; typedef int HsBool; typedef char HsChar;
typedef long long HsInt64; typedef unsigned long long HsWord64; typedef int HsInt32; typedef unsigned HsWord32;
typedef double HsDouble; typedef float HsFloat; typedef void *HsPtr; typedef void (*HsFunPtr)(void); typedef void *HsStablePtr;
#ifdef __cplusplus
extern "C" {
#endif
void hs_init(int *argc, char **argv[]); void hs_exit(void); void hs_add_root(void (*init_root)(void));
void hs_free_fun_ptr(HsFunPtr fp); void hs_free_stable_ptr(HsStablePtr sp); void hs_perform_gc(void);
#ifdef __cplusplus
}
#endif
#endif
EOF
cat > $SHIM/Arc_stub.h <<EOF
#include "HsFFI.h"
#ifdef __cplusplus
extern "C" {
#endif
extern void __stginit_Main(void);
#ifdef __cplusplus
}
#endif
EOF
for t in orig port; do
  rm -rf /tmp/w/$t; cp -a /$t /tmp/w/$t
  ln -s gui/gui.h   "/tmp/w/$t/Unarc/gui\\gui.h"
  ln -s gui/gui.cpp "/tmp/w/$t/Unarc/gui\\gui.cpp"
done

WDEF="-DFREEARC_WIN -DFREEARC_INTEL_BYTE_ORDER -DWIN32 -D_WINDOWS -D_UNICODE -DUNICODE"
XDEF="-DFREEARC_DECOMPRESS_ONLY -D_NO_EXCEPTIONS -DUNARC"
CF="-fsyntax-only -fno-rtti -fpermissive -w -I$SHIM"
OUT=/out2; mkdir -p $OUT

check() { # name tree dir file extra-flags...
  local name=$1 tag=$2 dir=$3 file=$4; shift 4
  local log=$OUT/$name.$tag.log
  (cd "/tmp/w/$tag/$dir" && $CXX $CF $WDEF "$@" "$file") > "$log" 2>&1
  local rc=$?
  grep "error:" "$log" | sed -E "s/^[^ ]*:[0-9]+:[0-9]+: //" | sort > "$log.err"
  printf "%-12s %-5s exit=%d errors=%d fatal=%d\n" "$name" "$tag" "$rc" "$(wc -l < "$log.err")" "$(grep -c "fatal error" "$log.err")"
}

units() { # tag
  local t=$1
  check unarc-exe  $t Unarc unarc.cpp     $XDEF -fno-exceptions -DUNARC_DECRYPTION
  check arc-sfx    $t Unarc unarc.cpp     $XDEF -fno-exceptions -DFREEARC_SFX -DUNARC_DECRYPTION
  check tiny-sfx   $t Unarc unarc.cpp     $XDEF -fno-exceptions -DFREEARC_SFX -DFREEARC_TINY
  check gui-sfx    $t Unarc unarc.cpp     $XDEF -fno-exceptions -DFREEARC_SFX -DFREEARC_GUI -DUNARC_DECRYPTION -Igui
  check gui-mini   $t Unarc unarc.cpp     $XDEF -fno-exceptions -DFREEARC_SFX -DFREEARC_GUI -Igui
  check gui-tiny   $t Unarc unarc.cpp     $XDEF -fno-exceptions -DFREEARC_SFX -DFREEARC_TINY -DFREEARC_GUI -Igui
  check installer  $t Unarc unarc.cpp     $XDEF -fno-exceptions -DFREEARC_SFX -DFREEARC_INSTALLER -DFREEARC_GUI -DUNARC_DECRYPTION -Igui
  check inst-nodel $t Unarc unarc.cpp     $XDEF -fno-exceptions -DFREEARC_SFX -DFREEARC_INSTALLER -DFREEARC_INSTALLER_NODELETE -DFREEARC_GUI -DUNARC_DECRYPTION -Igui
  check unarcdll   $t Unarc unarcdll.cpp  $XDEF -fno-exceptions -DFREEARC_LIBRARY -DUNARC_DECRYPTION
  check farplugin  $t Unarc FarPlugin.cpp $XDEF -fno-exceptions -IHeaders.c -D_export=
  check u-env      $t . Environment.cpp          $XDEF
  check u-common   $t Compression Common.cpp     $XDEF
  check a-env      $t . Environment.cpp
  check a-common   $t Compression Common.cpp
  check a-urlcpp   $t . URL.cpp
  check a-client7z $t . Client7z.cpp
}
echo "== per-unit results"
units orig
units port
echo "== comparison (port vs orig)"
worse=0
for f in $OUT/*.port.log.err; do
  name=$(basename "$f" .port.log.err); o=$OUT/$name.orig.log.err
  no=$(wc -l < "$o"); nr=$(wc -l < "$f")
  newmsg=$(comm -13 <(sort -u "$o") <(sort -u "$f"))
  if [ "$nr" -gt "$no" ] || [ -n "$newmsg" ]; then
    worse=$((worse+1)); echo "-- $name: orig=$no port=$nr"; printf "%s\n" "$newmsg" | head -20
    diff <(sort "$o" | uniq -c) <(sort "$f" | uniq -c) | head -20
  else
    echo "   $name: orig=$no port=$nr"
  fi
done
echo "UNITS_WORSE=$worse"
