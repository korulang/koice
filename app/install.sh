#!/usr/bin/env bash
# Build KOICE from source and install it into the app bundle, correctly.
#
# Two traps this exists to close:
#
# 1. `zig build` in this directory does NOT rebuild the app. It only
#    recompiles the already-emitted backend.zig, so it silently installs
#    whatever the last `koruc build` produced. Any source edit after that
#    point is inert — the binary looks fresh and behaves stale. Only
#    `koruc build koice.k` recompiles the Koru source.
#
# 2. TCC keys microphone/accessibility grants to the code signature. Ad-hoc
#    signing (`--sign -`) changes the cdhash on every build, which silently
#    invalidates both grants: paste then fails without a visible error and
#    the mic prompt returns. Signing with the stable local identity below
#    keeps the requirement (`identifier "dev.koru.koice" and certificate
#    root = H"e314977…"`) constant across rebuilds, so grants survive.
set -euo pipefail

cd "$(dirname "$0")"

APP="${KOICE_APP:-$HOME/Applications/KOICE.app}"
IDENTITY="${KOICE_SIGNING_IDENTITY:-KOICE Local Signing}"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if ! security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null | grep -q "$IDENTITY"; then
  echo "error: signing identity '$IDENTITY' not found in $KEYCHAIN" >&2
  echo "       (create it before installing; ad-hoc signing will keep breaking TCC)" >&2
  exit 1
fi

echo "==> koruc build koice.k"
koruc build koice.k

echo "==> install binary into bundle"
cp a.out "$APP/Contents/MacOS/KOICE"
# KOICE.bin is a stale artifact from the original packaging — a second
# Mach-O in the bundle that TCC tracks as its own client and grants
# Accessibility to separately from the real executable.
rm -f "$APP/Contents/MacOS/KOICE.bin"

echo "==> sign with stable identity"
codesign --force --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"

echo "==> installed $(codesign -d -r- "$APP" 2>&1 | sed -n 's/^designated => //p')"
