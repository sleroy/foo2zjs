#!/bin/bash
#
# Build a binary release tarball of the HBPL v1 driver.
#
#   release/make-dist.sh <version>     -> dist/foo2hbpl1-<version>-linux-<arch>.tar.gz
#
set -euo pipefail

VERSION=${1:?usage: $0 <version>}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
ARCH=$(uname -m)
NAME=foo2hbpl1-$VERSION-linux-$ARCH
OUT=$ROOT/dist
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
D=$STAGE/$NAME

cd "$ROOT"
# Rebuild from source; the repository tracks stale prebuilt binaries.
# -std=gnu17 avoids C23 __isoc23_* symbols (glibc 2.38); the floor is then
# glibc 2.35 (hypot@GLIBC_2.35 in foo2zjs-icc2ps).
make -B foo2hbpl1 foo2hbpl1-wrapper foo2zjs-pstops \
    foo2hbpl1.1 foo2hbpl1-wrapper.1 PREFIX=/usr \
    CFLAGS="-O2 -Wall -std=gnu17" >/dev/null
make -B -C icc2ps foo2zjs-icc2ps CFLAGS="-O3 -std=gnu17" >/dev/null

mkdir -p "$D/bin" "$D/ppd" "$D/man"
install -m 755 foo2hbpl1 foo2hbpl1-wrapper foo2zjs-pstops \
    icc2ps/foo2zjs-icc2ps "$D/bin/"
install -m 644 foo2hbpl1.1 foo2hbpl1-wrapper.1 "$D/man/"
for p in Dell-1250c Dell-C1660 Dell-C1760 Epson-AcuLaser_C1700 \
	 Fuji_Xerox-DocuPrint_CP105; do
    gzip -9n <"PPD/$p.ppd" >"$D/ppd/$p.ppd.gz"
done
install -m 644 README.md COPYING "$D/"
install -m 755 release/install.sh "$D/"

git rev-parse HEAD >"$D/GIT_COMMIT"
(cd "$D" && find . -type f ! -name SHA256SUMS -printf '%P\n' | sort \
    | xargs sha256sum >SHA256SUMS)

mkdir -p "$OUT"
tar -C "$STAGE" --owner=0 --group=0 --sort=name -czf "$OUT/$NAME.tar.gz" "$NAME"
(cd "$OUT" && sha256sum "$NAME.tar.gz" >"$NAME.tar.gz.sha256")

# Leave the working tree as checked out.
git checkout -- foo2hbpl1 foo2hbpl1-wrapper foo2zjs-pstops foo2hbpl1.1 \
    foo2hbpl1-wrapper.1 icc2ps/foo2zjs-icc2ps 2>/dev/null || true
echo "$OUT/$NAME.tar.gz"
