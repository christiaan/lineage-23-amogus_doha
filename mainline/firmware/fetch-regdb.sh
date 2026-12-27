#!/bin/bash
# Fetch cfg80211's regulatory database (regulatory.db and its signature
# regulatory.db.p7s) from the upstream wireless-regdb release on
# kernel.org, at a pinned version and sha256 (doha_android#186,
# docs/mainline/WIFI.md "Regulatory database").
#
# Usage: fetch-regdb.sh DIR
#   Leaves DIR/regulatory.db and DIR/regulatory.db.p7s (downloads only if
#   they aren't there yet for this version) and prints DIR.
#
# Why upstream and not the host's /lib/firmware: the kernel is built with
# CFG80211_REQUIRE_SIGNED_REGDB and CFG80211_USE_KERNEL_REGDB_KEYS, so the
# .p7s must be signed by a key in net/wireless/certs (sforshee or wens);
# upstream's release is, and a pinned version makes the image reproducible.
# The database is open data (ISC licence), not firmware from the phone.
#
# The pin is only as strong as the environment: REGDB_VERSION, REGDB_SHA256
# and REGDB_URL can be overridden from the environment (the selftest does,
# with a fake curl). An override that changes the version or URL but keeps
# the old hash fails the check; one that sets all three to a tarball of the
# caller's choice is trusted as given, so don't export them in a release
# build. A run that overrides any of them prints a warning on stderr.
set -euo pipefail

if [ -n "${REGDB_VERSION+x}${REGDB_SHA256+x}${REGDB_URL+x}" ]; then
	echo "fetch-regdb: warning: REGDB_VERSION/REGDB_SHA256/REGDB_URL overridden from the environment; the built-in pin is not used" >&2
fi

REGDB_VERSION=${REGDB_VERSION:-2026.09.03}
# sha256 of wireless-regdb-$REGDB_VERSION.tar.xz, as in kernel.org's
# PGP-signed sha256sums.asc of that directory
REGDB_SHA256=${REGDB_SHA256:-b22e0901227b820cd1c280abe681a15b773a5103a5e10dc442e94ebb34cbf58d}
REGDB_URL=${REGDB_URL:-https://mirrors.edge.kernel.org/pub/software/network/wireless-regdb/wireless-regdb-$REGDB_VERSION.tar.xz}

DIR=${1:?usage: $0 DIR}
die() { echo "fetch-regdb: $*" >&2; exit 1; }

# A cache hit must be this version from this tarball, with both files as
# they came out of it (SHA256SUMS, written at download); else download again.
if [ -f "$DIR/VERSION" ] && [ "$(cat "$DIR/VERSION")" = "$REGDB_VERSION $REGDB_SHA256" ] &&
	(cd "$DIR" && sha256sum -c --quiet SHA256SUMS > /dev/null 2>&1); then
	echo "$DIR"
	exit 0
fi
rm -f "$DIR/VERSION" "$DIR/SHA256SUMS"

mkdir -p "$DIR"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
curl -fsSL --max-time 120 -o "$tmp/regdb.tar.xz" "$REGDB_URL" || die "download failed: $REGDB_URL"
echo "$REGDB_SHA256  $tmp/regdb.tar.xz" | sha256sum -c --quiet - || die "sha256 mismatch for $REGDB_URL"
# Only the two files; extracted into the empty temp dir, never run
tar -xJf "$tmp/regdb.tar.xz" -C "$tmp" \
	"wireless-regdb-$REGDB_VERSION/regulatory.db" \
	"wireless-regdb-$REGDB_VERSION/regulatory.db.p7s" || die "regulatory.db(.p7s) not in the tarball"
for f in regulatory.db regulatory.db.p7s; do
	install -m 0644 "$tmp/wireless-regdb-$REGDB_VERSION/$f" "$DIR/$f"
done
(cd "$DIR" && sha256sum regulatory.db regulatory.db.p7s > SHA256SUMS)
echo "$REGDB_VERSION $REGDB_SHA256" > "$DIR/VERSION"
echo "$DIR"
