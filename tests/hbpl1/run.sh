#!/bin/bash
#
# Regression / bug tests for foo2hbpl1 (HBPL v1: Dell 1250c/1350cnw/C1660/
# C1760, Xerox Phaser 6000/6010, Epson C1700, Fuji-Xerox CP105).
#
#   tests/hbpl1/run.sh            run all tests
#   BASELINE=<git-ref> run.sh     differential baseline (default 5bf0142)
#
# Differential tests compare the current driver's printer stream against
# the driver built from $BASELINE, so bug fixes are shown to leave the
# bytes sent to the printer unchanged.
#
set -u

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
HERE="$ROOT/tests/hbpl1"
BASELINE=${BASELINE:-5bf0142}
CC=${CC:-gcc}
WORK=$(mktemp -d "${TMPDIR:-/tmp}/hbpl1-test.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

export ASAN_OPTIONS=detect_leaks=0:abort_on_error=0:exitcode=99
export UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1:exitcode=99

PASS=0 FAIL=0
pass() { PASS=$((PASS+1)); printf '  \033[32mPASS\033[0m %s\n' "$1"; }
fail() { FAIL=$((FAIL+1)); printf '  \033[31mFAIL\033[0m %s\n' "$1";
	 [ -n "${2:-}" ] && sed 's/^/       | /' <<<"$2" | head -15; }

# Strip the per-run DATE/TIME PJL comments so streams are comparable.
norm() { LC_ALL=C sed -e '/^@PJL COMMENT DATE=/d' -e '/^@PJL COMMENT TIME=/d'; }

# ---------------------------------------------------------------- build
echo "== build"
B="$WORK/bin"; mkdir -p "$B" "$WORK/base"
git -C "$ROOT" archive "$BASELINE" | tar -x -C "$WORK/base" || {
    echo "cannot export baseline $BASELINE"; exit 2; }

$CC -O2 -o "$B/base" "$WORK/base/foo2hbpl1.c" 2>/dev/null
$CC -O2 -Wall -o "$B/cur" "$ROOT/foo2hbpl1.c" 2>"$WORK/cc.log" \
    || { cat "$WORK/cc.log"; exit 2; }
$CC -O1 -g -fsanitize=address,undefined -fno-sanitize-recover=all \
    -o "$B/asan" "$ROOT/foo2hbpl1.c" 2>/dev/null \
    || { echo "sanitizer build failed"; exit 2; }

python3 "$HERE/mkfixtures.py" "$WORK/fx"
F="$WORK/fx"

# Real A4 pages rendered by Ghostscript, as CUPS would.
GS="gs -q -dBATCH -dSAFER -dNOPAUSE -sPAPERSIZE=a4 -r600x600"
$GS -sDEVICE=pbmraw    -sOutputFile="$F/a4.pbm" "$ROOT/testpage.ps"
$GS -sDEVICE=pamcmyk32 -sOutputFile="$F/a4.pam" "$ROOT/testpage.ps"

VALID="mono.pbm gray.pgm rgb.ppm cmyk.pam a4.pbm a4.pam"

# ------------------------------------------------- 1. output unchanged
echo "== differential: printer stream identical to $BASELINE"
for f in $VALID; do
    "$B/base" <"$F/$f" | norm >"$WORK/exp"
    "$B/cur"  <"$F/$f" | norm >"$WORK/got"
    if cmp -s "$WORK/exp" "$WORK/got"; then pass "$f"
    else fail "$f" "$(cmp "$WORK/exp" "$WORK/got")"; fi
done

# --------------------------------- 1b. decoded image identical to baseline
# Encoder changes may pick a different (equally valid) encoding for the
# last run of a page; what the printer renders must not change.
echo "== decoded image identical to $BASELINE (hbpldecode)"
$CC -O2 -w -o "$B/hbpldecode" "$ROOT/hbpldecode.c" "$ROOT/jbig.c" \
    "$ROOT/jbig_ar.c" 2>"$WORK/cc.log" || { cat "$WORK/cc.log"; exit 2; }
decode() {  # stream-file basename -> prints decoded page files
    (cd "$WORK" && "$B/hbpldecode" -d "$2" <"$1" >/dev/null 2>&1)
    ls "$WORK/$2"-*.p?m 2>/dev/null
}
for f in $VALID bleed.pam bleed.pgm; do
    "$B/base" <"$F/$f" >"$WORK/exp.hbpl" 2>/dev/null
    "$B/cur"  <"$F/$f" >"$WORK/got.hbpl" 2>/dev/null
    rm -f "$WORK"/dexp-* "$WORK"/dgot-*
    e=$(decode "$WORK/exp.hbpl" dexp); g=$(decode "$WORK/got.hbpl" dgot)
    if [ -n "$e" ] && [ "$(echo "$e" | wc -l)" = "$(echo "$g" | wc -l)" ] \
	&& paste <(echo "$e") <(echo "$g") | while read -r a b; do
	       cmp -s "$a" "$b" || exit 1; done
    then pass "$f ($(echo "$e" | wc -l) page(s))"
    else fail "$f: decoded pages differ"; fi
done

# ---------------------------------------- 2. memory / UB on valid input
# Catches: papers[] walked with stride 1 (reads past the table) and
# left shift of a negative value in the margin mask.
echo "== sanitizers clean on valid input"
for f in mono.pbm gray.pgm cmyk.pam a4.pbm bleed.pam bleed.pgm; do
    out=$("$B/asan" <"$F/$f" 2>&1 >/dev/null); rc=$?
    if [ $rc -eq 0 ] && [ -z "$out" ]; then pass "$f"
    else fail "$f (rc=$rc)" "$out"; fi
done

# --------------------------------------------- 3. option validation
# Bad -m indexes past mname[]; bad -u writes outside the page buffer.
echo "== bad options rejected cleanly"
bad_opt() {
    local desc=$1; shift
    out=$("$B/asan" "$@" <"$F/gray.pgm" 2>&1 >/dev/null); rc=$?
    if [ $rc -ne 0 ] && [ $rc -ne 99 ] && ! grep -q Sanitizer <<<"$out"
    then pass "$desc"; else fail "$desc (rc=$rc)" "$out"; fi
}
bad_opt "-m 99 (media code out of range)"     -m 99
bad_opt "-m -1 (negative media code)"         -m -1
bad_opt "-u 0,0,99999,0 (right clip > width)" -u 0,0,99999,0
bad_opt "-u 0,0,0,99999 (bottom clip > height)" -u 0,0,0,99999
bad_opt "-u -5,0,0,0 (negative clip)"         -u -5,0,0,0
for m in 1 6 12; do
    if "$B/asan" -m $m <"$F/gray.pgm" >/dev/null 2>&1; then
	pass "-m $m still accepted"
    else fail "-m $m still accepted"; fi
done

# ------------------------------------------------ 4. malformed input
echo "== PJL string injection"
"$B/cur" -J $'evil"\n@PJL SET COPIES=99\n' -U $'u"\r\n@PJL RDYMSG' \
    <"$F/gray.pgm" 2>/dev/null >"$WORK/pjl.out"
if LC_ALL=C grep -aq -E '^@PJL (SET COPIES=99|RDYMSG)' "$WORK/pjl.out"
then fail "-J/-U can inject PJL commands"
else pass "-J/-U cannot inject PJL commands"; fi
if LC_ALL=C grep -aq '^@PJL COMMENT DNAME=evil@PJL SET COPIES=99$' "$WORK/pjl.out"
then pass "-J text kept, minus quotes and control characters"
else fail "-J text kept, minus quotes and control characters" \
	"$(LC_ALL=C grep -a 'DNAME' "$WORK/pjl.out")"; fi

echo "== malformed input"
timeout 5 "$B/cur" <"$F/eof-in-comment.pgm" >/dev/null 2>&1; rc=$?
if [ $rc -eq 124 ]; then fail "EOF inside # comment: hangs forever"
elif [ $rc -ne 0 ]; then pass "EOF inside # comment: terminates with error"
else fail "EOF inside # comment: exit 0 on bad input"; fi

out=$(timeout 5 "$B/asan" <"$F/truncated.pgm" 2>&1 >/dev/null); rc=$?
if [ $rc -ne 0 ] && [ $rc -ne 99 ] && [ $rc -ne 124 ] && [ -n "$out" ]
then pass "truncated raster: reported, non-zero exit"
else fail "truncated raster: silently printed (rc=$rc)" "$out"; fi

out=$(timeout 20 "$B/cur" <"$F/huge.pgm" 2>&1 >/dev/null); rc=$?
if [ $rc -ne 0 ] && [ $rc -lt 124 ] && [ -n "$out" ]
then pass "100000x100000 header: rejected with message"
else fail "100000x100000 header: crash/hang (rc=$rc)" "$out"; fi

# ------------------------------------------------ 5. portability
echo "== portability"
if $CC -std=c17 -D_DEFAULT_SOURCE -O2 -o "$B/strict" "$ROOT/foo2hbpl1.c" \
	2>"$WORK/cc.log"; then
    host=$(uname -n | cut -c1-127)
    if "$B/strict" <"$F/gray.pgm" | LC_ALL=C grep -aq "@CNAM=$host\""
    then pass "-std=c17 build reports hostname (__linux__)"
    else fail "-std=c17 build reports 'My Computer' (uses non-standard 'linux' macro)"; fi
else fail "-std=c17 build" "$(cat "$WORK/cc.log")"; fi

cp -r "$ROOT/icc2ps" "$WORK/icc2ps"
rm -f "$WORK/icc2ps/foo2zjs-icc2ps" "$WORK"/icc2ps/*.o
if make -s -C "$WORK/icc2ps" CC="$CC" foo2zjs-icc2ps >"$WORK/icc.log" 2>&1
then pass "icc2ps builds with default flags ($($CC -dumpversion))"
else fail "icc2ps builds with default flags" \
	"$(grep -E 'error' "$WORK/icc.log")"; fi

# ------------------------------------------------ 6. wrapper
echo "== foo2hbpl1-wrapper"
mkwrap() {  # src-dir dest
    sed -e "s@^PREFIX=.*@PREFIX=/usr@" <"$1/foo2hbpl1-wrapper.in" >"$2"
    chmod +x "$2"
}
mkdir -p "$WORK/wb" "$WORK/wc"
mkwrap "$WORK/base" "$WORK/wb/wrapper"; cp "$B/base" "$WORK/wb/foo2hbpl1"
mkwrap "$ROOT"      "$WORK/wc/wrapper"; cp "$B/cur"  "$WORK/wc/foo2hbpl1"

# Colour cases use the flags the PPD sends (ColorMode=Color, ICM=none).
for opts in "-p a4" "-p a4 -c -C10 -Gnone.icm" "-p letter -c -C10 -Gnone.icm -m 6"; do
    PATH="$WORK/wb:$PATH" "$WORK/wb/wrapper" $opts <"$ROOT/testpage.ps" \
	2>/dev/null | norm >"$WORK/exp"
    PATH="$WORK/wc:$PATH" "$WORK/wc/wrapper" $opts <"$ROOT/testpage.ps" \
	2>"$WORK/err" | norm >"$WORK/got"; rc=${PIPESTATUS[0]}
    # A page carries a raster payload; an empty job is ~20 bytes.  Compare
    # decoded pages: the last run of a page may be encoded differently
    # since the run-length overrun fix.
    rm -f "$WORK"/wexp-* "$WORK"/wgot-*
    e=$(decode "$WORK/exp" wexp); g=$(decode "$WORK/got" wgot)
    if [ $rc -eq 0 ] && [ "$(stat -c %s "$WORK/got")" -gt 1000 ] && [ -n "$e" ] \
	&& [ "$(echo "$e" | wc -l)" = "$(echo "$g" | wc -l)" ] \
	&& paste <(echo "$e") <(echo "$g") | while read -r a b; do
	       cmp -s "$a" "$b" || exit 1; done
    then pass "wrapper $opts: decoded output identical to baseline"
    else fail "wrapper $opts (rc=$rc)" "$(cat "$WORK/err")"; fi
done

# Plain "-c" used to default to CRD colour mode, whose files
# ($PREFIX/share/foo2hbpl/crd/*) are never installed: Ghostscript died and
# an empty job was sent with exit 0.  It must equal the PPD colour path.
PATH="$WORK/wc:$PATH" "$WORK/wc/wrapper" -p a4 -c -C10 -Gnone.icm \
    <"$ROOT/testpage.ps" 2>/dev/null | norm >"$WORK/exp"
PATH="$WORK/wc:$PATH" "$WORK/wc/wrapper" -p a4 -c \
    <"$ROOT/testpage.ps" 2>"$WORK/err" | norm >"$WORK/got"; rc=${PIPESTATUS[0]}
if [ $rc -eq 0 ] && [ "$(stat -c %s "$WORK/got")" -gt 1000 ] \
    && cmp -s "$WORK/exp" "$WORK/got"
then pass "wrapper -c (default colour mode) prints a colour page"
else fail "wrapper -c (default colour mode): $(stat -c %s "$WORK/got") bytes, rc=$rc" \
	"$(cat "$WORK/err")"; fi

# A Ghostscript failure must fail the job so CUPS reports it.
printf '%%!PS\n/foo bar undefined_operator\nshowpage\n' >"$WORK/bad.ps"
PATH="$WORK/wc:$PATH" "$WORK/wc/wrapper" -p a4 <"$WORK/bad.ps" \
    >/dev/null 2>&1; rc=$?
if [ $rc -ne 0 ]; then pass "wrapper exits non-zero when Ghostscript fails"
else fail "wrapper exits 0 when Ghostscript fails (job silently lost)"; fi

# Predictable /tmp names (/tmp/cus$$, /tmp/icc$$.*, /tmp/black$$) let a
# local user pre-plant a symlink and have the print filter overwrite any
# file the filter's user can write. Plant them for the PID the wrapper
# will get (exec keeps the PID) and check nothing is clobbered.
cat >"$WORK/custom.ps" <<'EOF'
%!PS
%%BeginFeature: *CustomPageSize True
612
792
0
0
0
pop pop pop pop pop
%%EndFeature
showpage
EOF
echo ORIGINAL >"$WORK/victim"
PATH="$WORK/wc:$PATH" V="$WORK/victim" W="$WORK/wc/wrapper" sh -c '
    for n in cus$$ black$$ icc$$.crd.ps icc$$.usecie.ps icc$$.selcrd.ps icc$$.log
    do ln -sf "$V" /tmp/$n; done
    exec "$W" -p Custom -c -C 10 -G none <"'"$WORK"'/custom.ps" >/dev/null 2>&1
' ; pid_rc=$?
rm -f /tmp/cus[0-9]* /tmp/black[0-9]* 2>/dev/null
find /tmp -maxdepth 1 -user "$(id -u)" -type l -name 'icc[0-9]*' -delete 2>/dev/null
if [ "$(cat "$WORK/victim")" = ORIGINAL ]
then pass "wrapper does not follow planted /tmp symlinks"
else fail "wrapper overwrote a file via a planted /tmp/<name>\$\$ symlink"; fi

# ---------------------------------------------------------------- done
echo
echo "passed: $PASS  failed: $FAIL"
[ $FAIL -eq 0 ]
