# foo2zjs: hardened HBPL v1 driver (Dell 1350cnw, 1250c, C1660, C1760, Xerox Phaser 6000/6010)

Open-source Linux/CUPS driver for printers using **HBPL version 1**, the
host-based language of the Xerox Phaser 6000/6010 engine and its rebadges.

This is a fork of [mikerr/foo2zjs](https://github.com/mikerr/foo2zjs), which
carries Dave Coffin's `foo2hbpl1` driver. Upstream `foo2zjs` releases, and the
Fedora/Debian packages built from them, ship only `foo2hbpl2` (HBPL v2), which
**does not** drive these printers.

This fork adds bug fixes, a test suite, a modern-toolchain build fix and
setup notes for current distributions. The bytes sent to the printer are
unchanged (verified by differential tests).

## Supported printers

| Printer | PPD to use |
|---|---|
| Dell 1350cnw | `Dell-C1660.ppd` |
| Dell 1250c | `Dell-1250c.ppd` |
| Dell C1660w | `Dell-C1660.ppd` |
| Dell C1760nw | `Dell-C1760.ppd` |
| Xerox Phaser 6000 / 6010 | `Dell-C1660.ppd` |
| Epson AcuLaser C1700 | `Epson-AcuLaser_C1700.ppd` |
| Fuji Xerox DocuPrint CP105b | `Fuji_Xerox-DocuPrint_CP105.ppd` |

Tested on a Dell 1350cnw (network), Fedora 45, CUPS 2.4, cups-filters 2.0.1,
Ghostscript 10, GCC 16.

## Install

### Option A: prebuilt release (x86_64, glibc 2.35+)

Works on Fedora 36+, Debian 12+ and Ubuntu 22.04+. On RHEL/Alma/Rocky 9
(glibc 2.34), build from source.
Download `foo2hbpl1-<version>-linux-x86_64.tar.gz` from
[Releases](https://github.com/sleroy/foo2zjs/releases), then:

```sh
tar xzf foo2hbpl1-*-linux-x86_64.tar.gz
cd foo2hbpl1-*-linux-x86_64
sha256sum -c SHA256SUMS
sudo ./install.sh          # installs to /usr, restarts CUPS
```

`install.sh --uninstall` removes the files again.

### Option B: build from source

```sh
# Fedora
sudo dnf install gcc make ghostscript bc groff cups
# Debian/Ubuntu
sudo apt install build-essential ghostscript bc groff cups

git clone https://github.com/sleroy/foo2zjs.git && cd foo2zjs
make
sudo make install
sudo systemctl restart cups
```

If your distribution's `foo2zjs` package is installed, remove it first
(`sudo dnf remove foo2zjs` / `sudo apt remove printer-driver-foo2zjs`). It
installs the same files without `foo2hbpl1`.

## Add the printer

Find the printer:

```sh
lpinfo -v | grep -i -E 'dell|xerox|socket'
```

Create the queue (Dell 1350cnw on the network shown here):

```sh
sudo lpadmin -p Dell-1350cnw -E \
    -v socket://<printer-ip>:9100 \
    -m foo2hbpl1/Dell-C1660.ppd.gz \
    -o PageSize=A4
lpoptions -d Dell-1350cnw
```

The PPD name is `foo2hbpl1/Dell-C1660.ppd.gz` with the release tarball and
`Dell-C1660.ppd.gz` after `make install`; `lpinfo -m | grep foo2hbpl1` shows
which. `system-config-printer` or `http://localhost:631` work as well. Pick
**Dell C1660 Foomatic/foo2hbpl1** for the 1350cnw.

### Required on cups-filters 2.x (Fedora 41+, Debian 13+, Ubuntu 24.10+)

Since the fixes for CVE-2024-47076/47177, `foomatic-rip` rejects PPD option
values that are not allow-listed. Jobs then fail with:

```
ERROR: The value of the key FoomaticRIPOptionSetting is not among the allowed values
```

Review the values the PPD runs, then allow-list them:

```sh
sudo foomatic-hash --ppd /etc/cups/ppd/Dell-1350cnw.ppd \
    /tmp/found /etc/foomatic/hashes.d/foo2hbpl1-Dell-1350cnw
less /tmp/found     # expect only foo2hbpl1-wrapper flags: -m6, -pA4, -c, ...
```

`install.sh` does not do this step for you. It should be a reviewed,
per-queue decision.

## What this fork fixes

All fixes were reproduced by a failing test before being fixed.

**`foo2hbpl1.c`**

- The paper-size table was scanned with the wrong stride, reading past its end on every page (UBSan).
- `-m` media codes were not range-checked, so a bad value indexed past the media name table.
- `-u` clip margins were not checked; negative or oversized values wrote outside the raster buffer (ASan heap overflow / SEGV).
- An EOF inside a `#` comment in the PNM header looped forever.
- A truncated raster was silently encoded as garbage. It now fails with a message.
- A huge page header (e.g. 100000×100000) crashed. Pages are now capped at 20000×20000 px.
- `calloc` results were unchecked.
- The driver always exited 0. It now exits non-zero on a bad page, so CUPS marks the job failed.
- A left shift of a negative value (UB) is gone, and the code uses `__linux__` instead of non-standard `linux`.
- *(1.0.1)* The run-length search read up to ~16k pixels past the end of the page when ink reached the bottom-right corner. That's about 1.4 KB beyond a heap buffer. glibc hides it, but Android's allocator crashes, which is how the [hbpl1-print](https://github.com/sleroy/hbpl1-print) Android app found it. The printed image is unchanged (verified with `hbpldecode`).
- *(1.0.1)* `-J`/`-U` text could inject PJL commands through quotes or newlines. These characters are now removed. CUPS jobs were not exposed, because CUPS never sets the wrapper's job-name variables.

**`foo2hbpl1-wrapper.in`**

- Temporary files used predictable names (`/tmp/cus$$`, `/tmp/icc$$.*`, `/tmp/black$$`). A local user could plant a symlink and make the print filter overwrite files. They now live in a private `mktemp -d` directory that is removed on exit.
- `-V` called a non-existent `foo2hbpl`.
- Plain `-c` defaulted to CRD color mode, whose files are never shipped for HBPL1. Ghostscript died and an **empty job** was sent with exit 0. `-c` now uses the ICM path, the same one the PPDs use. (Queues created from the PPD were not affected.)
- The wrapper always exited 0. A Ghostscript failure now fails the job.

**`icc2ps/cmsio1.c`**

- The build failed on GCC 14+ (implicit declaration of `swab`).

## Tests

```sh
make check-hbpl1
```

Needs `gcc` with `libasan`/`libubsan`, `python3` and `ghostscript`
(`sudo dnf install libasan libubsan`). The suite in [`tests/hbpl1`](tests/hbpl1)
covers:

- **Differential:** the printer stream from synthetic PBM/PGM/PPM/PAM files and Ghostscript-rendered A4 pages is compared byte for byte with the unmodified baseline (`BASELINE=<git-ref>`).
- **Decoded output:** every stream, including the full wrapper pipeline, is decoded with `hbpldecode` and must produce the same pages as the baseline.
- **Sanitizers:** ASan and UBSan builds on valid input, including full-bleed pages.
- **Input handling:** option validation, malformed input and PJL injection.
- **Portability:** `-std=c17` build, icc2ps with default flags.
- **Wrapper:** `/tmp` symlink attack.

## Credits and license

Android: [hbpl1-print](https://github.com/sleroy/hbpl1-print) prints from Android
phones and tablets straight to these printers, with this driver's encoder
running on the device.

- `foo2hbpl1`: Dave Coffin. `foo2zjs` suite: Rick Richardson and contributors ([original site](http://foo2zjs.rkkda.com/)).
- HBPL v1 packaging: [mikerr/foo2zjs](https://github.com/mikerr/foo2zjs).

GPL-2.0-or-later; see [`COPYING`](COPYING). The original text README is in
[`README`](README).
