#!/bin/bash
# Incremental build of the port's working tree inside the freearc-dev container.
#   docker exec freearc-dev bash /s/dev-build.sh [hslua|arc|unarc|all]
cd /src || exit 1
ln -sfn /opt/p7zip_9.04 7zip
what=${1:-all}
mkdir -p /src/.buildlogs
if [[ $what == hslua || $what == all ]]; then
  if ! ghc-pkg list 2>/dev/null | grep -q lua; then
    (cd HsLua && ghc --make Setup.hs -o /tmp/hslua-setup && /tmp/hslua-setup configure && /tmp/hslua-setup build && /tmp/hslua-setup install) \
      > /src/.buildlogs/hslua.log 2>&1
    echo "hslua exit=$?"; tail -5 /src/.buildlogs/hslua.log
  else
    echo "hslua already installed"
  fi
fi
if [[ $what == arc || $what == all ]]; then
  ./compile-O2 > /src/.buildlogs/arc.log 2>&1
  echo "arc exit=$?"
  grep -nE "error|Error|warning: (format|conversion|narrowing|.*overflow|.*cast)" /src/.buildlogs/arc.log | head -60
  ls -la Tests/arc 2>&1
fi
if [[ $what == unarc || $what == all ]]; then
  (cd Unarc && make unix) > /src/.buildlogs/unarc.log 2>&1
  echo "unarc exit=$?"
  grep -nE "error|Error" /src/.buildlogs/unarc.log | head -40
  ls -la Unarc/unarc Unarc/*.sfx 2>&1
fi
