#!/bin/sh
#
# Install / uninstall the prebuilt foo2hbpl1 (HBPL v1) driver into /usr.
#
#   sudo ./install.sh
#   sudo ./install.sh --uninstall
#
# Does NOT allow-list PPD values for cups-filters 2.x; see README.md.
#
set -eu

BIN=/usr/bin
MAN=/usr/share/man/man1
MODEL=/usr/share/cups/model/foo2hbpl1
SHARE=/usr/share/foo2hbpl
PROGS="foo2hbpl1 foo2hbpl1-wrapper foo2zjs-icc2ps foo2zjs-pstops"

case "${1:-}" in
"")		ACTION=install ;;
--uninstall)	ACTION=uninstall ;;
-h|--help)	sed -n '3,8p' "$0"; exit 0 ;;
*)		echo "unknown option: $1" >&2; exit 2 ;;
esac

[ "$(id -u)" = 0 ] || { echo "run as root: sudo $0 $*" >&2; exit 1; }

owned_by_package() {
    rpm -qf "$1" >/dev/null 2>&1 || dpkg -S "$1" >/dev/null 2>&1
}

restart_cups() {
    if command -v systemctl >/dev/null 2>&1 && systemctl is-active -q cups
    then systemctl restart cups
    fi
}

if [ $ACTION = uninstall ]; then
    for p in $PROGS; do
	# foo2zjs-* may belong to a distro foo2zjs package: leave those.
	if [ -e "$BIN/$p" ] && ! owned_by_package "$BIN/$p"; then
	    rm -f "$BIN/$p"
	fi
    done
    rm -f "$MAN/foo2hbpl1.1" "$MAN/foo2hbpl1-wrapper.1"
    rm -rf "$MODEL"
    rmdir "$SHARE/icm" "$SHARE" 2>/dev/null || true
    restart_cups
    echo "foo2hbpl1 removed."
    exit 0
fi

cd "$(dirname "$0")"
sha256sum -c --quiet SHA256SUMS

command -v gs >/dev/null 2>&1 \
    || { echo "missing dependency: gs (install ghostscript)" >&2; exit 1; }
command -v psnup >/dev/null 2>&1 \
    || echo "note: psnup not found (package psutils): N-up printing unavailable"
command -v dc >/dev/null 2>&1 \
    || echo "note: dc not found (package bc): custom page sizes unavailable"

for p in $PROGS; do
    if [ -e "$BIN/$p" ] && owned_by_package "$BIN/$p"; then
	echo "warning: $BIN/$p belongs to a distro package; overwriting it." \
	     "Remove the foo2zjs package to avoid conflicts." >&2
    fi
done

install -d "$BIN" "$MAN" "$MODEL" "$SHARE/icm"
install -m 755 $(for p in $PROGS; do echo "bin/$p"; done) "$BIN/"
install -m 644 man/*.1 "$MAN/"
install -m 644 ppd/*.ppd.gz "$MODEL/"
restart_cups

cat <<'EOF'
foo2hbpl1 installed.

Next:
  lpinfo -m | grep foo2hbpl1
  sudo lpadmin -p Dell-1350cnw -E -v socket://<printer-ip>:9100 \
       -m foo2hbpl1/Dell-C1660.ppd.gz -o PageSize=A4
On cups-filters 2.x, also allow-list the queue's PPD values (README.md).
EOF
