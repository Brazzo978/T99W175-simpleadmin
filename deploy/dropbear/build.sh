#!/bin/sh
# Build Dropbear (static ARM, musl) into bin/dropbearmulti: the SSH server,
# dbclient, dropbearkey and scp in one binary, replacing the firmware's
# Dropbear 2020.80.
#
#   deploy/dropbear/build.sh
#
# Downloads the pinned release, checks its SHA-256 and builds it with the
# bundled libtomcrypt/libtommath, which carry the upstream timing fixes.
# Uses the musl cross toolchain of a T99W175-diag-json-bridge checkout next
# to this repository, or the one whose bin/ directory TOOLCHAIN names.
set -eu

VERSION=2026.95
SHA256=931b8ed5e8f5493951af656bf0e52164e7cc49a073f8942fabb580472680ad36
URL="https://matt.ucc.asn.au/dropbear/releases/dropbear-$VERSION.tar.bz2"
HOST=arm-linux-musleabihf
PROGRAMS="dropbear dbclient dropbearkey scp"

HERE="$(cd "$(dirname "$0")" && pwd)"
TOOLCHAIN="${TOOLCHAIN:-$HERE/../../../T99W175-diag-json-bridge/toolchains/arm-linux-musleabihf-cross/bin}"

if [ ! -x "$TOOLCHAIN/$HOST-gcc" ]; then
  echo "❌ No ARM musl compiler at $TOOLCHAIN/$HOST-gcc"
  echo "   Clone T99W175-diag-json-bridge next to this repository, or set TOOLCHAIN."
  exit 1
fi
PATH="$TOOLCHAIN:$PATH"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "📥 Downloading Dropbear $VERSION..."
curl -fsSL "$URL" -o "$WORK/dropbear.tar.bz2"
if ! echo "$SHA256  $WORK/dropbear.tar.bz2" | sha256sum -c - >/dev/null; then
  echo "❌ SHA-256 mismatch for $URL"
  exit 1
fi
echo "✅ SHA-256 verified"
tar -xjf "$WORK/dropbear.tar.bz2" -C "$WORK"
cd "$WORK/dropbear-$VERSION"

# No zlib (one less library to carry), no login records (the firmware keeps
# none), bundled libtom so the timing fixes of each release come with it.
echo "⚙️  Configuring for $HOST..."
./configure --host="$HOST" --enable-static --enable-bundled-libtom \
  --disable-zlib --disable-lastlog --disable-utmp --disable-utmpx \
  --disable-wtmp --disable-wtmpx --disable-pututline --disable-pututxline \
  CFLAGS="-Os -ffunction-sections -fdata-sections" \
  LDFLAGS="-Wl,--gc-sections" > "$WORK/configure.log" 2>&1 || {
  tail -20 "$WORK/configure.log"
  echo "❌ configure failed"
  exit 1
}

echo "🔨 Compiling $PROGRAMS..."
make -j"$(nproc)" PROGRAMS="$PROGRAMS" MULTI=1 STATIC=1 \
  > "$WORK/make.log" 2>&1 || {
  tail -20 "$WORK/make.log"
  echo "❌ make failed"
  exit 1
}
"$HOST-strip" dropbearmulti

mkdir -p "$HERE/bin"
cp dropbearmulti "$HERE/bin/dropbearmulti"
echo "✅ bin/dropbearmulti, Dropbear $VERSION ($(stat -c %s "$HERE/bin/dropbearmulti") bytes)"
