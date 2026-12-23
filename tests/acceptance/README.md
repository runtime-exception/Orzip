# Orzip MVP acceptance harness

Black-box tests for CLI behavior (AC-01…AC-25) and exit codes. The suite uses macOS system tools and the built `orzip` executable.

## Quick start

```bash
# 1) build + unit/integration tests (developer deliverable)
cd Orzip && swift build && swift test

# 2) fixture self-check (does not run orzip; validates every fixture generator)
./tests/acceptance/run-acceptance.sh --fixtures-only

# 3) full acceptance suite (needs Orzip/.build/debug/orzip)
./tests/acceptance/run-acceptance.sh

# 4) single group / keep artifacts for a defect report
./tests/acceptance/run-acceptance.sh --only AC-10 --keep --verbose

# 5) performance gate (1 GB zip, separate script per NFR-06)
./tests/acceptance/perf.sh
```

Useful environment variables / flags:

| Flag / env | Meaning |
|---|---|
| `ORZIP=/abs/path` | Override the executable under test |
| `--only AC-01…AC-25`, `--only EX` | Run one group only (used for defect retests) |
| `--fixtures-only` | Build all fixtures and validate them with system tools; no orzip needed |
| `--keep` / `KEEP_ARTIFACTS=1` | Keep per-case stdout/stderr and fixture artifacts |
| `--verbose` | Print every command with its exit code |
| `--no-coverage` | Skip AC-23.5 (coverage measurement) |
| `--no-hdiutil` | Force-skip AC-20 / EX-10 (DMG/ISO) |
| `ORZIP_PERF=1` | Enable AC-06.P (1 GB performance case) |

Every case runs in its own directory under `${TMPDIR:-/tmp}/orzip-acceptance.XXXXXX`, with
`TZ=UTC LC_ALL=C`, stdin from `/dev/null`, and a `perl alarm` wall-clock timeout (no GNU `timeout`
dependency, and no reliance on PATH). Case output format:

```
PASS  AC-10.1     evil.zip（../ 与 / 绝对路径）→ 退出 6，整批拒绝
FAIL  AC-24.2     一个都没成功 → 退出 7（FR-38） (2 failed check(s); logs: …/AC-24.2)
SKIP  AC-23.6     7zz 正向路径（7z/rar） — 本机未安装 7zz（R-01）
```

Exit code: `0` = all executed checks passed, `1` = at least one failed, `2` = harness/build precondition error.

## Files

| File | Purpose |
|---|---|
| `lib.sh` | Fixture builders, assertions, case lifecycle, timeout/capture helpers |
| `run-acceptance.sh` | AC-01…AC-25 + EX cases; emits PASS/FAIL/SKIP summary |
| `perf.sh` | NFR-06 1 GB performance gate (`ORZIP_PERF=1`) |
| `README.md` | This file |

## Case inventory

| Group | Cases | Notes |
|---|---|---|
| AC-01…AC-25 | 105 case IDs (+1 always-skipped 7zz positive path = AC-23.6) | AC sub-cases; some are conditional (see below) |
| EX | 11 case IDs | Extra P0 hardening: TSV escaping, empty archives, corruption, zip64, encrypted DMG… |
| **Total** | **117** | Conditional skips: AC-06.P (`ORZIP_PERF=1`), AC-20.x/EX-10 (hdiutil), AC-23.6 (7zz), AC-24.x (root) |

## Fixtures (all generated locally, `TZ=UTC LC_ALL=C`)

| Fixture | Builder | Contents / purpose |
|---|---|---|
| `f.zip` | `fx_basic_zip` | `a.txt`=hello, `d/b.txt`=x |
| `f1.zip` | `fx_single_zip` | `a.txt`=hello (single-entry conflict tests) |
| `z.zip` / `u.tgz` | `fx_unicode_zip` / `fx_unicode_tar` | `中文 目录/报告 2026.txt` + 124-char CJK long name |
| `evil.zip`, `evil_abs.zip`, `evil_mid.zip`, `evil_drive.zip` | python3 zipfile | `../`, `/abs`, mid-`..`, `C:\` entries |
| `inject.zip` | `fx_inject_zip` | `$(touch PWNED).txt`, `;touch PWNED2;.txt`, `` `touch PWNED3`.txt `` |
| `aux.zip` | `fx_aux_zip` | `docs/a.txt` + `__MACOSX/._a.txt` + `.DS_Store`/`Thumbs.db`/`desktop.ini` |
| `weird.zip` | `fx_weird_zip` | TAB / backslash / newline / quote entry names (TSV escaping) |
| `pw.zip` | `fx_pw_zip` | ZipCrypto, password `secret` |
| `evil.tar`, `good.tar` | `fx_abs_symlink_tar` / `fx_good_symlink_tar` | absolute vs in-tree symlinks |
| `special.tar` | `fx_special_tar` | hardlink escape + FIFO + char device |
| `rel_escape.tar`, `chain.tar`, `dir_escape.tar`, `hardlink_ok.tar` | python3 tarfile | symlink escape variants / legal in-tree hardlink |
| `nfd.zip`, `dup.zip` | python3 zipfile | NFC/NFD equivalent names; duplicate entries |
| `nul.zip` | `fx_nul_name_zip` | entry name patched to start with NUL |
| `empty.zip`, `empty.tar` | `fx_empty_zip` / `fx_empty_tar` | empty archives |
| `corrupt.zip`, `trunc.zip` | `fx_corrupt_zip` / `fx_truncated_zip` | CRC failure / truncated archive |
| `fake.zip`, `a.7z`, `x.bin` | `fx_fake_zip` / `fx_fake_7z` / `fx_garbage_bin` | extension/magic mismatch, magic-only 7z, garbage |
| `s.txt.gz`, `s.txt.bz2`, `s.txt.xz` | `fx_gz` / `fx_bz2` / `fx_xz` | single-stream formats |
| `many.zip`, `slow.zip` | `fx_many_entries_zip` / `fx_slow_zip` | streaming (10k) / SIGINT window (15k entries, ~60 MB) |
| `t.dmg`, `t.iso` | `fx_dmg_iso` | UDZO + ISO/UDF hybrid (conditional on hdiutil) |
| `src/` | `fx_create_src` | dir tree + relative symlink for `create` tests |
| `big.txt` | `fx_big_text` | 2 MB compressible payload for `--level` tests |
| `big.zip` (1 GB) | `fx_1g_zip` | `perf.sh` only |

## Notes / known environment constraints (verified 2026-11-04)

* `/usr/bin/zipinfo` and `/usr/bin/unzip` mangle non-ASCII entry names in listings on this machine
  (bytes replaced by `?`), regardless of locale. The harness therefore never asserts entry names via
  `zipinfo`/`unzip -l`; expected names are derived from the fixture tree, and archives are unpacked
  with `unzip -d` when a filesystem-level check is needed (unzip preserves raw bytes correctly).
* `/usr/bin/tar` (bsdtar 3.5.3) octal-escapes non-ASCII names under `LC_ALL=C`; `orzip` is expected to
  set a UTF-8 locale for its `tar` child (AC-05.3 / AC-25.5 verify this black-box).
* `unzip 6.00` cannot extract Info-ZIP split archives (`-s`), so AC-19.3 only requires `list`; extraction
  of split archives is out of MVP scope (R-07).
* `hdiutil attach` emits a deprecation WARNING on macOS 27; `orzip` must decide success by exit code
  (FR-64) — AC-20 tolerates the warning.
* 7zz is absent and `/usr/bin/xz` does not exist on this machine (R-01); `/opt/homebrew/bin/xz` may be
  present but `orzip` must only use its fixed `/usr/bin` tool paths.
