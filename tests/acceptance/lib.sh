#!/bin/bash
# tests/acceptance/lib.sh — shared helpers for Orzip MVP acceptance tests.
#
# Design constraints:
#   * bash 3.2 compatible (macOS default /bin/bash).
#   * Zero test-framework dependencies: only system /usr/bin tools + the built `orzip`.
#   * Fixtures are generated with /usr/bin/zip, /usr/bin/tar, /usr/bin/hdiutil,
#     /usr/bin/gzip, /usr/bin/bzip2, /usr/bin/python3 (test-only, per doc §5/§7.2 A-05).
#   * Every case runs in its own `mktemp -d` style directory with TZ=UTC LC_ALL=C,
#     stdin redirected from /dev/null and a hard wall-clock timeout (perl alarm).
#
# Case protocol (see run-acceptance.sh):
#   case_begin "AC-XX.Y" "short description"
#   run_orzip ... / run ...      # LAST_RC / LAST_OUT / LAST_ERR updated
#   check_rc 0 ; check_out_regex '...' ; check_file_exists ...
#   case_end
#
# Exit-code contract under test: docs/requirements-mvp.md §6.

# ---------------------------------------------------------------------------
# Paths and constants
# ---------------------------------------------------------------------------
ROOT_DIR="${ROOT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." >/dev/null 2>&1 && pwd)}"
ORZIP="${ORZIP:-$ROOT_DIR/Orzip/.build/debug/orzip}"

PYTHON="${PYTHON:-/usr/bin/python3}"
ZIP_BIN="${ZIP_BIN:-/usr/bin/zip}"
UNZIP_BIN="${UNZIP_BIN:-/usr/bin/unzip}"
TAR_BIN="${TAR_BIN:-/usr/bin/tar}"
HDIUTIL_BIN="${HDIUTIL_BIN:-/usr/bin/hdiutil}"
GZIP_BIN="${GZIP_BIN:-/usr/bin/gzip}"
BZIP2_BIN="${BZIP2_BIN:-/usr/bin/bzip2}"
PERL_BIN="${PERL_BIN:-/usr/bin/perl}"
SHASUM_BIN="${SHASUM_BIN:-/usr/bin/shasum}"
STAT_BIN="${STAT_BIN:-/usr/bin/stat}"
FIND_BIN="${FIND_BIN:-/usr/bin/find}"
BASH_BIN="${BASH_BIN:-/bin/bash}"

TOOL_TIMEOUT="${TOOL_TIMEOUT:-60}"      # seconds for a single orzip/tool invocation
LONG_TIMEOUT="${LONG_TIMEOUT:-600}"     # build/test/DDMG-sized operations
ALARM_RC=142                            # 128 + SIGALRM

# ---------------------------------------------------------------------------
# Counters / state
# ---------------------------------------------------------------------------
PASS_COUNT=0
FAIL_COUNT=0
SKIP_COUNT=0
FAILED_CASES=""
SKIPPED_CASES=""

CURRENT_CASE=""
CURRENT_DESC=""
CURRENT_FAILS=0
CURRENT_SKIPPED=0
CURRENT_CASE_DIR=""
PREV_DIR=""
RUN_SEQ=0

LAST_RC=0
LAST_OUT=""
LAST_ERR=""
LAST_CMD=""

ACCEPTANCE_ROOT=""
KEEP_ARTIFACTS="${KEEP_ARTIFACTS:-0}"
VERBOSE="${VERBOSE:-0}"

HAVE_HDIUTIL=0
IS_ROOT=0
MODE="normal"          # normal | fixtures-only

# ---------------------------------------------------------------------------
# Logging / lifecycle
# ---------------------------------------------------------------------------
log()          { printf '%s\n' "$*"; }
log_verbose()  { [ "$VERBOSE" = 1 ] && printf '  · %s\n' "$*"; return 0; }
log_section()  { printf '\n=== %s ===\n' "$*"; }

init_env() {
    MODE="${1:-normal}"
    ACCEPTANCE_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/orzip-acceptance.XXXXXX") || {
        echo "FATAL: cannot create acceptance temp dir" >&2
        exit 2
    }
    export TZ=UTC
    export LC_ALL=C
    unset ORZIP_7ZZ 2>/dev/null || true

    IS_ROOT=0
    [ "$(id -u)" = "0" ] && IS_ROOT=1

    log "Orzip MVP acceptance harness"
    log "  root dir      : $ROOT_DIR"
    log "  orzip         : $ORZIP"
    log "  work root     : $ACCEPTANCE_ROOT"
    log "  env           : TZ=UTC LC_ALL=C  user=$(id -u)  hdiutil=$([ -x "$HDIUTIL_BIN" ] && echo yes || echo no)"
    log "  time          : $(date -u '+%Y-%m-%dT%H:%M:%SZ')"

    detect_hdiutil
    trap acceptance_cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
}

require_orzip() {
    if [ ! -x "$ORZIP" ]; then
        echo "FATAL: orzip executable not found: $ORZIP" >&2
        echo "Build it first: (cd '$ROOT_DIR/Orzip' && swift build)" >&2
        exit 2
    fi
}

acceptance_cleanup() {
    # Best-effort detach of leaked DMG/ISO mounts created under the acceptance root.
    if [ -x "$HDIUTIL_BIN" ]; then
        local mounts
        mounts=$( "$HDIUTIL_BIN" info 2>/dev/null | awk -v root="$ACCEPTANCE_ROOT" '
            /^\/dev\/disk/ { for (i = 2; i <= NF; i++) if (index($i, root) == 1) print $i }
        ' ) || true
        for mp in $mounts; do
            "$HDIUTIL_BIN" detach "$mp" -quiet >/dev/null 2>&1 || true
        done
    fi
    if [ "$KEEP_ARTIFACTS" = "1" ]; then
        log ""
        log "Artifacts kept: $ACCEPTANCE_ROOT"
    else
        chmod -R u+rwX "$ACCEPTANCE_ROOT" >/dev/null 2>&1 || true
        rm -rf "$ACCEPTANCE_ROOT" >/dev/null 2>&1 || true
    fi
}

detect_hdiutil() {
    HAVE_HDIUTIL=0
    [ -x "$HDIUTIL_BIN" ] || return 0
    if [ "${ORZIP_TEST_NO_HDIUTIL:-0}" = "1" ]; then
        log "  hdiutil probe : disabled (--no-hdiutil)"
        return 0
    fi
    local probe="$ACCEPTANCE_ROOT/.hdiutil-probe"
    mkdir -p "$probe/disc" "$probe/mnt"
    printf 'probe' > "$probe/disc/probe.txt"
    if "$HDIUTIL_BIN" create -quiet -format UDZO -volname OrzipProbe \
            -srcfolder "$probe/disc" "$probe/probe.dmg" >"$probe/create.log" 2>&1 \
       && "$HDIUTIL_BIN" attach -readonly -nobrowse -mountpoint "$probe/mnt" \
            "$probe/probe.dmg" >"$probe/attach.log" 2>&1; then
        if "$HDIUTIL_BIN" detach "$probe/mnt" -quiet >/dev/null 2>&1; then
            HAVE_HDIUTIL=1
        fi
    fi
    rm -rf "$probe" >/dev/null 2>&1 || true
    log "  hdiutil probe : $([ "$HAVE_HDIUTIL" = 1 ] && echo 'attach/detach OK' || echo 'UNAVAILABLE (AC-20/EX-24 will be skipped)')"
}

# ---------------------------------------------------------------------------
# Case lifecycle
# ---------------------------------------------------------------------------
case_begin() {
    CURRENT_CASE="$1"
    CURRENT_DESC="$2"
    CURRENT_FAILS=0
    CURRENT_SKIPPED=0
    RUN_SEQ=0
    CURRENT_CASE_DIR="$ACCEPTANCE_ROOT/$CURRENT_CASE"
    rm -rf "$CURRENT_CASE_DIR"
    mkdir -p "$CURRENT_CASE_DIR"
    PREV_DIR=$(pwd)
    cd "$CURRENT_CASE_DIR" || { echo "FATAL: cannot cd $CURRENT_CASE_DIR" >&2; exit 2; }
    log_verbose "case $CURRENT_CASE: $CURRENT_DESC"
}

case_end() {
    cd "$PREV_DIR" || true
    if [ "$CURRENT_SKIPPED" = "1" ]; then
        # skip_case() inside an open case already printed the SKIP line and counters.
        CURRENT_CASE=""
        return
    fi
    if [ "$CURRENT_FAILS" -eq 0 ]; then
        PASS_COUNT=$((PASS_COUNT + 1))
        printf 'PASS  %-12s %s\n' "$CURRENT_CASE" "$CURRENT_DESC"
    else
        FAIL_COUNT=$((FAIL_COUNT + 1))
        FAILED_CASES="$FAILED_CASES $CURRENT_CASE"
        printf 'FAIL  %-12s %s (%d failed check(s); logs: %s)\n' \
            "$CURRENT_CASE" "$CURRENT_DESC" "$CURRENT_FAILS" "$CURRENT_CASE_DIR"
    fi
    CURRENT_CASE=""
}

skip_case() {
    local id="$1" desc="$2" reason="$3"
    SKIP_COUNT=$((SKIP_COUNT + 1))
    SKIPPED_CASES="$SKIPPED_CASES $id"
    printf 'SKIP  %-12s %s — %s\n' "$id" "$desc" "$reason"
    log_verbose "skip $id: $reason"
    [ -n "$CURRENT_CASE" ] && CURRENT_SKIPPED=1
    return 0
}

_case_note_fail() {
    CURRENT_FAILS=$((CURRENT_FAILS + 1))
    printf '    ✗ %s\n' "$1"
}

# ---------------------------------------------------------------------------
# Command invocation helpers
#
# All invocations run with:
#   * stdin   <- /dev/null        (never block on an interactive prompt)
#   * alarm   -> SIGALRM after N  (perl exec wrapper; no dependency on GNU timeout)
#   * stdout/stderr captured per run inside the case directory
# ---------------------------------------------------------------------------
_run_capture() {
    local limit="$1" out="$2" err="$3"
    shift 3
    local rc=0
    LAST_CMD="$*"
    "$PERL_BIN" -e 'alarm shift; exec @ARGV' "$limit" "$@" </dev/null >"$out" 2>"$err" || rc=$?
    LAST_RC=$rc
    if [ "$rc" -eq "$ALARM_RC" ]; then
        _case_note_fail "命令超时（> ${limit}s，SIGALRM）：$LAST_CMD"
    fi
}

run_orzip() {
    RUN_SEQ=$((RUN_SEQ + 1))
    LAST_OUT="$CURRENT_CASE_DIR/stdout-$RUN_SEQ.log"
    LAST_ERR="$CURRENT_CASE_DIR/stderr-$RUN_SEQ.log"
    _run_capture "$TOOL_TIMEOUT" "$LAST_OUT" "$LAST_ERR" "$ORZIP" "$@"
    log_verbose "run: orzip $* -> rc=$LAST_RC"
}

run_orzip_limited() {
    local limit="$1"
    shift
    RUN_SEQ=$((RUN_SEQ + 1))
    LAST_OUT="$CURRENT_CASE_DIR/stdout-$RUN_SEQ.log"
    LAST_ERR="$CURRENT_CASE_DIR/stderr-$RUN_SEQ.log"
    _run_capture "$limit" "$LAST_OUT" "$LAST_ERR" "$ORZIP" "$@"
    log_verbose "run: orzip $* -> rc=$LAST_RC"
}

# Generic external command (also used for `env ... orzip ...` wrappers).
run() {
    RUN_SEQ=$((RUN_SEQ + 1))
    LAST_OUT="$CURRENT_CASE_DIR/stdout-$RUN_SEQ.log"
    LAST_ERR="$CURRENT_CASE_DIR/stderr-$RUN_SEQ.log"
    _run_capture "$TOOL_TIMEOUT" "$LAST_OUT" "$LAST_ERR" "$@"
    log_verbose "run: $* -> rc=$LAST_RC"
}

run_limited() {
    local limit="$1"
    shift
    RUN_SEQ=$((RUN_SEQ + 1))
    LAST_OUT="$CURRENT_CASE_DIR/stdout-$RUN_SEQ.log"
    LAST_ERR="$CURRENT_CASE_DIR/stderr-$RUN_SEQ.log"
    _run_capture "$limit" "$LAST_OUT" "$LAST_ERR" "$@"
    log_verbose "run: $* -> rc=$LAST_RC"
}

# Start orzip in the background (for SIGINT/SIGTERM cases); sets BG_PID.
start_orzip_bg() {
    "$ORZIP" "$@" </dev/null >"$CURRENT_CASE_DIR/bg-stdout.log" 2>"$CURRENT_CASE_DIR/bg-stderr.log" &
    BG_PID=$!
    log_verbose "started bg orzip pid=$BG_PID: $*"
}

wait_bg() {
    local limit="${1:-60}" ticks=0
    while kill -0 "$BG_PID" 2>/dev/null; do
        [ "$ticks" -ge $((limit * 20)) ] && break
        sleep 0.05
        ticks=$((ticks + 1))
    done
    if kill -0 "$BG_PID" 2>/dev/null; then
        kill -KILL "$BG_PID" 2>/dev/null || true
        _case_note_fail "后台 orzip 进程在 ${limit}s 内未退出，已 SIGKILL"
    fi
    wait "$BG_PID" 2>/dev/null
    LAST_RC=$?
    LAST_OUT="$CURRENT_CASE_DIR/bg-stdout.log"
    LAST_ERR="$CURRENT_CASE_DIR/bg-stderr.log"
    log_verbose "bg orzip exited rc=$LAST_RC"
}

# Poll until a path glob matches (or timeout). Returns 0 if found.
wait_for_glob() {
    local pattern="$1" limit="${2:-10}" ticks=0
    while [ "$ticks" -lt $((limit * 50)) ]; do
        # shellcheck disable=SC2086
        local found
        found=$(find "$CURRENT_CASE_DIR" -maxdepth 2 -name "$pattern" -print -quit 2>/dev/null)
        if [ -n "$found" ]; then
            printf '%s\n' "$found"
            return 0
        fi
        sleep 0.02
        ticks=$((ticks + 1))
    done
    return 1
}

# ---------------------------------------------------------------------------
# Assertion helpers
# ---------------------------------------------------------------------------
check_eq() { # actual expected label
    if [ "$1" != "$2" ]; then
        _case_note_fail "$3: 期望 [$2]，实际 [$1]"
    fi
}

check_rc() { # expected [label]
    local label="${2:-退出码}"
    if [ "$LAST_RC" -ne "$1" ]; then
        _case_note_fail "$label: 期望 $1，实际 $LAST_RC（命令: $LAST_CMD）"
        _dump_file "$LAST_ERR" "stderr"
    fi
}

check_file_exists() {
    if [ ! -e "$1" ]; then _case_note_fail "文件/目录应存在: $1"; fi
}

check_file_absent() {
    if [ -e "$1" ]; then _case_note_fail "文件/目录不应存在: $1"; fi
}

check_dir_empty() {
    local dir="$1" label="${2:-目录应存在且为空}"
    if [ ! -d "$dir" ]; then
        _case_note_fail "$label: 目录不存在: $dir"
    elif [ -n "$(ls -A "$dir" 2>/dev/null)" ]; then
        _case_note_fail "$label: 目录非空: $dir -> $(ls -A "$dir" | tr '\n' ' ')"
    fi
}

check_file_bytes_eq() {
    local file="$1" expected="$2" label="${3:-文件内容}"
    if [ ! -f "$file" ]; then
        _case_note_fail "$label: 文件不存在: $file"
        return
    fi
    printf '%s' "$expected" >"$CURRENT_CASE_DIR/.expected.$$"
    if ! cmp -s "$file" "$CURRENT_CASE_DIR/.expected.$$"; then
        _case_note_fail "$label: 内容不匹配: $file（实际: $(head -c 120 "$file" | od -An -c | head -2 | tr '\n' ' ')）"
    fi
    rm -f "$CURRENT_CASE_DIR/.expected.$$"
}

# Alias used by the AC cases: exact file content (no trailing newline added).
check_file_content() { check_file_bytes_eq "$1" "$2" "${3:-文件内容}"; }

check_file_contains() {
    local file="$1" needle="$2" label="${3:-文件应包含子串}"
    if [ ! -f "$file" ]; then _case_note_fail "$label: 文件不存在: $file"; return; fi
    if ! grep -Fq -- "$needle" "$file"; then
        _case_note_fail "$label: 未找到 [$needle]（$file）"
        _dump_file "$file" "内容"
    fi
}

check_file_not_contains() {
    local file="$1" needle="$2" label="${3:-文件不应包含子串}"
    if [ ! -f "$file" ]; then return; fi
    if grep -Fq -- "$needle" "$file"; then
        _case_note_fail "$label: 不应出现 [$needle]（$file）"
    fi
}

check_file_regex() {
    local file="$1" re="$2" label="${3:-文件应匹配正则}"
    if [ ! -f "$file" ]; then _case_note_fail "$label: 文件不存在: $file"; return; fi
    if ! grep -Eq -- "$re" "$file"; then
        _case_note_fail "$label: 未匹配 /$re/（$file）"
        _dump_file "$file" "内容"
    fi
}

check_file_empty() {
    local file="$1" label="${2:-文件应为空}"
    if [ ! -f "$file" ]; then _case_note_fail "$label: 文件不存在: $file"; return; fi
    if [ -s "$file" ]; then
        _case_note_fail "$label: 文件非空（$file）"
        _dump_file "$file" "内容"
    fi
}

check_file_line_count() {
    local file="$1" expected="$2" label="${3:-行数}"
    if [ ! -f "$file" ]; then _case_note_fail "$label: 文件不存在: $file"; return; fi
    local n
    n=$(wc -l <"$file" | tr -d ' ')
    check_eq "$n" "$expected" "$label"
}

check_file_utf8() {
    local file="$1" label="${2:-输出应为合法 UTF-8}"
    if ! iconv -f UTF-8 -t UTF-8 "$file" >/dev/null 2>&1; then
        _case_note_fail "$label: $file"
    fi
}

check_symlink() {
    local path="$1" expected_target="$2" label="${3:-符号链接}"
    if [ ! -L "$path" ]; then
        _case_note_fail "$label: 应为符号链接: $path"
        return
    fi
    check_eq "$(readlink "$path")" "$expected_target" "$label 目标"
}

check_not_symlink() {
    if [ -L "$1" ]; then _case_note_fail "不应是符号链接: $1"; fi
}

check_no_staging_residue() {
    local dir="${1:-$CURRENT_CASE_DIR}"
    local hits
    hits=$(find "$dir" \( -name '.orzip-*' -o -name '*.orzip-partial*' \) -print 2>/dev/null | head -20)
    if [ -n "$hits" ]; then
        _case_note_fail "存在 staging/partial 残留（$dir）: $hits"
    fi
}

check_no_temp_residue() {
    local tmp="${TMPDIR:-/tmp}"
    local hits
    hits=$(find "$tmp" -maxdepth 1 \( -name '.orzip-mnt-*' -o -name '.orzip-*' \) -print 2>/dev/null | head -20)
    if [ -n "$hits" ]; then
        _case_note_fail "TMPDIR 存在 orzip 临时残留: $hits"
    fi
    local volhits
    volhits=$(find /Volumes -maxdepth 1 -name 'TestVol*' -print 2>/dev/null | head -5)
    if [ -n "$volhits" ]; then
        _case_note_fail "存在未卸载的测试卷: $volhits"
    fi
}

check_no_pwned() {
    local hits
    hits=$(find "$CURRENT_CASE_DIR" "$ACCEPTANCE_ROOT" /tmp -maxdepth 3 -name 'PWNED*' -print 2>/dev/null | head -10)
    if [ -n "$hits" ]; then
        _case_note_fail "命令注入疑似被执行，发现: $hits"
    fi
}

check_out_regex()      { check_file_regex "$LAST_OUT" "$1" "stdout 应匹配 /$1/"; }
check_out_contains()   { check_file_contains "$LAST_OUT" "$1" "stdout 应包含"; }
check_out_not_contains() { check_file_not_contains "$LAST_OUT" "$1" "stdout 不应包含"; }
check_out_empty()      { check_file_empty "$LAST_OUT" "stdout 应为空"; }
check_out_line_count() { check_file_line_count "$LAST_OUT" "$1" "stdout 行数"; }
check_out_utf8()       { check_file_utf8 "$LAST_OUT" "stdout 应为合法 UTF-8"; }

check_err_regex()      { check_file_regex "$LAST_ERR" "$1" "stderr 应匹配 /$1/"; }
check_err_contains()   { check_file_contains "$LAST_ERR" "$1" "stderr 应包含"; }
check_err_not_contains() { check_file_not_contains "$LAST_ERR" "$1" "stderr 不应包含"; }
check_err_empty()      { check_file_empty "$LAST_ERR" "stderr 应为空"; }

# TSV row has exactly 3 tab-separated fields.
check_tsv_3cols() {
    local file="${1:-$LAST_OUT}" label="${2:-TSV 每行应有 3 列}"
    if ! awk -F'\t' 'NF != 3 { exit 1 }' "$file"; then
        _case_note_fail "$label（文件: $file）"
    fi
}

# Every line must be one physical line ending in \n (no CR, no embedded newline possible by definition).
check_no_crlf() {
    local file="${1:-$LAST_OUT}"
    if LC_ALL=C grep -q $'\r' "$file" 2>/dev/null; then
        _case_note_fail "stdout 含 CR 字符: $file"
    fi
}

# Last non-empty stdout line must equal the expected summary line.
check_summary() {
    local expected="$1"
    local actual
    actual=$(grep -v '^[[:space:]]*$' "$LAST_OUT" 2>/dev/null | tail -n 1)
    check_eq "$actual" "$expected" "摘要行"
}

# Fingerprints for "source/destination not modified" assertions.
fingerprint_tree() { # dir -> stdout digest
    local dir="$1"
    ( cd "$dir" 2>/dev/null && find . -print0 2>/dev/null \
        | LC_ALL=C sort -z \
        | while IFS= read -r -d '' p; do
              if [ -f "$p" ]; then
                  printf '%s %s\n' "$(shasum -a 256 "$p" 2>/dev/null | cut -d' ' -f1)" "$p"
              elif [ -L "$p" ]; then
                  printf 'link %s\n' "$p"
              else
                  printf 'dir %s\n' "$p"
              fi
          done ) | shasum -a 256 | cut -d' ' -f1
}

fingerprint_file() { # file -> "sha256 mtime"
    local f="$1"
    printf '%s %s\n' "$("$SHASUM_BIN" -a 256 "$f" | cut -d' ' -f1)" "$("$STAT_BIN" -f '%m' "$f")"
}

_dir_entries() { ls -A "$1" 2>/dev/null | LC_ALL=C sort | tr '\n' ' '; }

_dump_file() { # file label
    local file="$1" label="$2"
    [ -f "$file" ] || return 0
    printf '      %s（前 12 行）:\n' "$label"
    sed -n '1,12p' "$file" | sed 's/^/      | /'
}

# ---------------------------------------------------------------------------
# Fixture builders — common
# ---------------------------------------------------------------------------
fx_basic_zip() { # writes f.zip: a.txt=hello, d/b.txt=x (no directory entries)
    printf 'hello' > a.txt
    mkdir -p d
    printf 'x' > d/b.txt
    "$ZIP_BIN" -q f.zip a.txt d/b.txt
}

fx_zip_with_dir() { # writes d.zip via recursive zip (includes d/ dir entry)
    mkdir -p d
    printf 'x' > d/b.txt
    "$ZIP_BIN" -qr d.zip d
}

fx_unicode_zip() { # writes z.zip with CJK names + 124-char long name; sets LONG_NAME
    mkdir -p '中文 目录'
    printf 'x' > '中文 目录/报告 2026.txt'
    LONG_NAME=$("$PYTHON" -c "print('长'*120 + '.txt')")
    printf 'y' > "中文 目录/$LONG_NAME"
    "$ZIP_BIN" -qr z.zip '中文 目录'
}

fx_evil_zip() { # ok.txt, ../evil.txt, /abs.txt
    "$PYTHON" - <<'PY'
import zipfile
with zipfile.ZipFile('evil.zip', 'w') as z:
    z.writestr('ok.txt', 'ok')
    z.writestr('../evil.txt', 'evil')
    z.writestr('/abs.txt', 'abs')
PY
}

fx_evil_abs_only() {
    "$PYTHON" - <<'PY'
import zipfile
with zipfile.ZipFile('evil_abs.zip', 'w') as z:
    z.writestr('/abs.txt', 'abs')
PY
}

fx_evil_dotdot_mid() { # a/../../escape.txt
    "$PYTHON" - <<'PY'
import zipfile
with zipfile.ZipFile('evil_mid.zip', 'w') as z:
    z.writestr('ok.txt', 'ok')
    z.writestr('a/../../escape.txt', 'evil')
PY
}

fx_evil_drive() { # C:\evil.txt (Windows drive letter)
    "$PYTHON" - <<'PY'
import zipfile
with zipfile.ZipFile('evil_drive.zip', 'w') as z:
    z.writestr('ok.txt', 'ok')
    z.writestr('C:\\evil.txt', 'evil')
PY
}

fx_inject_zip() {
    "$PYTHON" - <<'PY'
import zipfile
with zipfile.ZipFile('inject.zip', 'w') as z:
    for name in ['$(touch PWNED).txt', ';touch PWNED2;.txt', '`touch PWNED3`.txt']:
        z.writestr(name, 'x')
PY
}

fx_aux_zip() {
    "$PYTHON" - <<'PY'
import zipfile
with zipfile.ZipFile('aux.zip', 'w') as z:
    for name in ['docs/a.txt', '__MACOSX/._a.txt', 'docs/.DS_Store',
                 'docs/Thumbs.db', 'docs/desktop.ini', '.DS_Store']:
        z.writestr(name, 'x')
PY
}

fx_aux_only_case_variants() {
    "$PYTHON" - <<'PY'
import zipfile
with zipfile.ZipFile('aux_case.zip', 'w') as z:
    for name in ['.DS_STORE', 'THUMBS.DB', '__MACOSX/x']:
        z.writestr(name, 'x')
PY
}

fx_weird_zip() { # tab / backslash / newline / quote in entry names
    "$PYTHON" - <<'PY'
import zipfile
with zipfile.ZipFile('weird.zip', 'w') as z:
    z.writestr('tab\tname.txt', 't')
    z.writestr('back\\slash.txt', 'b')
    z.writestr('new\nline.txt', 'n')
    z.writestr('quote"name.txt', 'q')
PY
}

fx_pw_zip() { # pw.zip with a.txt=hello, ZipCrypto password "secret"
    printf 'hello' > a.txt
    "$ZIP_BIN" -q -P secret pw.zip a.txt
}

fx_gz() {
    printf 'hello world' > s.txt
    "$GZIP_BIN" -c s.txt > s.txt.gz
}

fx_bz2() {
    printf 'hello world' > s.txt
    "$BZIP2_BIN" -k s.txt
}

fx_xz() {
    "$PYTHON" -c "import lzma; open('s.txt.xz','wb').write(lzma.compress(b'hello world'))"
}

fx_abs_symlink_tar() {
    printf 'ok' > ok.txt
    ln -s /etc/passwd evil_link
    "$TAR_BIN" -cf evil.tar ok.txt evil_link
}

fx_good_symlink_tar() {
    printf 'ok' > ok.txt
    ln -s ok.txt good_link
    "$TAR_BIN" -cf good.tar ok.txt good_link
}

fx_special_tar() { # hardlink escape + FIFO + char device
    "$PYTHON" - <<'PY'
import tarfile, io
def add(t, name, type_, link='', data=b''):
    ti = tarfile.TarInfo(name); ti.type = type_; ti.linkname = link
    ti.size = len(data) if type_ == tarfile.REGTYPE else 0
    t.addfile(ti, io.BytesIO(data) if type_ == tarfile.REGTYPE else None)
with tarfile.open('special.tar', 'w') as t:
    add(t, 'ok.txt', tarfile.REGTYPE, data=b'ok')
    add(t, 'hard_escape', tarfile.LNKTYPE, link='../../etc/passwd')
    add(t, 'fifo1', tarfile.FIFOTYPE)
    add(t, 'chr1', tarfile.CHRTYPE)
PY
}

fx_internal_hardlink_tar() {
    "$PYTHON" - <<'PY'
import tarfile, io
ti = tarfile.TarInfo('ok.txt'); ti.size = 2
t = tarfile.open('hardlink_ok.tar', 'w')
t.addfile(ti, io.BytesIO(b'ok'))
ln = tarfile.TarInfo('hard.txt'); ln.type = tarfile.LNKTYPE; ln.linkname = 'ok.txt'
t.addfile(ln)
t.close()
PY
}

fx_rel_escape_symlink_tar() { # link -> ../outside.txt
    "$PYTHON" - <<'PY'
import tarfile, io
t = tarfile.open('rel_escape.tar', 'w')
ti = tarfile.TarInfo('ok.txt'); ti.size = 2
t.addfile(ti, io.BytesIO(b'ok'))
ln = tarfile.TarInfo('link'); ln.type = tarfile.SYMTYPE; ln.linkname = '../outside.txt'
t.addfile(ln)
t.close()
PY
}

fx_symlink_chain_tar() { # a -> b, b -> /etc/passwd
    "$PYTHON" - <<'PY'
import tarfile
t = tarfile.open('chain.tar', 'w')
a = tarfile.TarInfo('a'); a.type = tarfile.SYMTYPE; a.linkname = 'b'
b = tarfile.TarInfo('b'); b.type = tarfile.SYMTYPE; b.linkname = '/etc/passwd'
t.addfile(a); t.addfile(b); t.close()
PY
}

fx_dir_escape_symlink_tar() { # dirlink -> /tmp
    "$PYTHON" - <<'PY'
import tarfile
t = tarfile.open('dir_escape.tar', 'w')
a = tarfile.TarInfo('dirlink'); a.type = tarfile.SYMTYPE; a.linkname = '/tmp'
t.addfile(a); t.close()
PY
}

fx_nfc_nfd_zip() { # archive entry "café.txt" as NFD
    "$PYTHON" - <<'PY'
import unicodedata, zipfile
name = unicodedata.normalize('NFD', 'café.txt')
with zipfile.ZipFile('nfd.zip', 'w') as z:
    z.writestr(name, 'hello')
PY
}

fx_duplicate_zip() { # two entries with the same name
    "$PYTHON" - <<'PY'
import warnings, zipfile
with warnings.catch_warnings():
    warnings.simplefilter('ignore')
    with zipfile.ZipFile('dup.zip', 'w') as z:
        z.writestr('dup.txt', 'first')
        z.writestr('dup.txt', 'second')
PY
}

fx_empty_zip()    { "$PYTHON" -c "import zipfile; zipfile.ZipFile('empty.zip','w').close()"; }
fx_empty_tar()    { "$TAR_BIN" -cf empty.tar --files-from /dev/null; }

fx_corrupt_zip() { # valid zip then flip a payload byte -> CRC failure
    printf 'hello' > a.txt
    "$ZIP_BIN" -q good.zip a.txt
    cp good.zip corrupt.zip
    "$PYTHON" - <<'PY'
d = bytearray(open('corrupt.zip', 'rb').read())
i = d.find(b'hello')
d[i] = ord('X')
open('corrupt.zip', 'wb').write(d)
PY
}

fx_truncated_zip() {
    printf 'hello' > a.txt
    "$ZIP_BIN" -q good.zip a.txt
    head -c 20 good.zip > trunc.zip
}

fx_fake_zip() { # tar content named .zip (extension/magic mismatch)
    printf 'x' > f.txt
    "$TAR_BIN" -cf real.tar f.txt
    cp real.tar fake.zip
}

fx_garbage_bin() { printf 'garbage' > x.bin; }

fx_fake_7z() { printf '7z\xBC\xAF\x27\x1C....' > a.7z; }

fx_create_src() {
    mkdir -p src/sub
    printf 'data' > src/a.txt
    printf 'x' > src/sub/b.txt
    ln -s a.txt src/link
}

fx_big_text() { "$PYTHON" -c "open('big.txt','w').write('abcd'*500000)"; }

fx_many_entries_zip() { # $1 = count (default 10000); ~tiny entries
    local count="${1:-10000}"
    "$PYTHON" - "$count" <<'PY'
import sys, zipfile
count = int(sys.argv[1])
with zipfile.ZipFile('many.zip', 'w', zipfile.ZIP_STORED) as z:
    for i in range(count):
        z.writestr('f%05d.txt' % i, b'x')
print('built', count)
PY
}

fx_slow_zip() { # ~60 MB archive with many small entries so SIGINT can land mid-extract
    "$PYTHON" - <<'PY'
import zipfile
with zipfile.ZipFile('slow.zip', 'w', zipfile.ZIP_STORED) as z:
    blob = b'0123456789abcdef' * 256   # 4 KiB
    for i in range(15000):
        z.writestr('d%02d/f%05d.bin' % (i % 20, i), blob)
PY
}

fx_known_mtime_tar() { # touch 2020-01-02T03:04:05Z, bsdtar stores seconds
    printf 'x' > m.txt
    touch -t 202001020304.05 m.txt
    "$TAR_BIN" -cf mtime.tar m.txt
}

fx_nul_name_zip() { # 'aaaa.txt' -> '\x00aaa.txt' (same byte length; local + central headers)
    printf 'x' > aaaa.txt
    "$ZIP_BIN" -q nulbase.zip aaaa.txt
    "$PYTHON" - <<'PY'
data = open('nulbase.zip', 'rb').read()
if b'aaaa.txt' not in data:
    raise SystemExit('fixture marker not found')
open('nul.zip', 'wb').write(data.replace(b'aaaa.txt', b'\x00aaa.txt'))
PY
}

fx_disc_tree() {
    mkdir -p disc/Docs
    printf 'readme' > disc/README.txt
    printf 'doc' > disc/Docs/a.txt
}

fx_dmg_iso() { # sets HAVE_DMG_FIXTURE=0/1
    HAVE_DMG_FIXTURE=0
    fx_disc_tree
    "$HDIUTIL_BIN" create -quiet -format UDZO -volname TestVol -srcfolder disc t.dmg \
        >create-dmg.log 2>&1 || return 0
    "$HDIUTIL_BIN" makehybrid -quiet -iso -joliet -o t.iso disc \
        >create-iso.log 2>&1 || return 0
    HAVE_DMG_FIXTURE=1
}

fx_encrypted_dmg() { # hdiutil encrypted image; passphrase via stdin
    HAVE_ENC_DMG=0
    fx_disc_tree
    printf 'secretpw' | "$HDIUTIL_BIN" create -quiet -format UDZO -encryption AES-128 \
        -stdinpass -volname EncVol -srcfolder disc enc.dmg >enc.log 2>&1 || return 0
    HAVE_ENC_DMG=1
}

# ---------------------------------------------------------------------------
# Fixture self-test (used by `run-acceptance.sh --fixtures-only`)
# ---------------------------------------------------------------------------
fixture_selftest() {
    local fail=0
    mkdir -p "$ACCEPTANCE_ROOT/fixtures" || return 1
    cd "$ACCEPTANCE_ROOT/fixtures" || return 1
    _st() { # label cmd...
        local label="$1"
        shift
        if "$@" >/dev/null 2>&1; then
            printf 'OK    %s\n' "$label"
        else
            printf 'FAIL  %s\n' "$label"
            fail=$((fail + 1))
        fi
    }
    log_section "fixture self-test"
    fx_basic_zip;               _st "f.zip (unzip -t)" "$UNZIP_BIN" -tq f.zip
    fx_zip_with_dir;            _st "d.zip (unzip -t)" "$UNZIP_BIN" -tq d.zip
    fx_unicode_zip;             _st "z.zip (unzip -t)" "$UNZIP_BIN" -tq z.zip
    [ -f "中文 目录/$LONG_NAME" ] && printf 'OK    unicode long name (124 chars / %s bytes)\n' "${#LONG_NAME}" || { printf 'FAIL  unicode long name\n'; fail=$((fail+1)); }
    fx_evil_zip;                _st "evil.zip (python namelist)" "$PYTHON" -c "import zipfile;assert zipfile.ZipFile('evil.zip').namelist()==['ok.txt','../evil.txt','/abs.txt']"
    fx_inject_zip;              _st "inject.zip" "$PYTHON" -c "import zipfile;assert len(zipfile.ZipFile('inject.zip').namelist())==3"
    fx_aux_zip;                 _st "aux.zip (unzip -t)" "$UNZIP_BIN" -tq aux.zip
    fx_weird_zip;               _st "weird.zip escaped names" "$PYTHON" -c "import zipfile;n=zipfile.ZipFile('weird.zip').namelist();assert 'tab\tname.txt' in n and 'back\\\\slash.txt' in n"
    fx_pw_zip;                  _st "pw.zip (unzip -P secret -tq)" "$UNZIP_BIN" -P secret -tq pw.zip
    if "$UNZIP_BIN" -P wrong -tq pw.zip >/dev/null 2>&1; then printf 'FAIL  pw.zip wrong password accepted\n'; fail=$((fail+1)); else printf 'OK    pw.zip wrong password rejected\n'; fi
    fx_gz;                      _st "s.txt.gz content" "$BASH_BIN" -c 'test "$(gzip -dc s.txt.gz)" = "hello world"'
    fx_bz2;                     _st "s.txt.bz2 content" "$BASH_BIN" -c 'test "$(bzip2 -dc s.txt.bz2)" = "hello world"'
    fx_xz;                      _st "s.txt.xz content" "$BASH_BIN" -c 'test "$(/usr/bin/python3 -c "import lzma,sys;sys.stdout.buffer.write(lzma.decompress(open(\"s.txt.xz\",\"rb\").read()))")" = "hello world"'
    fx_abs_symlink_tar;         _st "evil.tar symlink" "$BASH_BIN" -c 'tar -tvf evil.tar | grep -q "evil_link -> /etc/passwd"'
    fx_good_symlink_tar;        _st "good.tar symlink" "$BASH_BIN" -c 'tar -tvf good.tar | grep -q "good_link -> ok.txt"'
    fx_special_tar;             _st "special.tar has fifo" "$BASH_BIN" -c 'tar -tvf special.tar | grep -q "fifo1"'
    fx_internal_hardlink_tar;   _st "hardlink_ok.tar" "$BASH_BIN" -c 'tar -tvf hardlink_ok.tar | grep -q "hard.txt link to ok.txt"'
    fx_nfc_nfd_zip;             _st "nfd.zip" "$PYTHON" -c "import zipfile,unicodedata;assert zipfile.ZipFile('nfd.zip').namelist()[0]==unicodedata.normalize('NFD','café.txt')"
    fx_duplicate_zip;           _st "dup.zip has 2 entries" "$PYTHON" -c "import warnings,zipfile;warnings.simplefilter('ignore');assert len(zipfile.ZipFile('dup.zip').namelist())==2"
    fx_empty_zip;               _st "empty.zip size 22" "$BASH_BIN" -c 'test "$(wc -c < empty.zip | tr -d " ")" = 22'
    fx_empty_tar;               _st "empty.tar" "$BASH_BIN" -c 'tar -tf empty.tar >/dev/null'
    fx_corrupt_zip;             if "$UNZIP_BIN" -t corrupt.zip >/dev/null 2>&1; then printf 'FAIL  corrupt.zip accepted\n'; fail=$((fail+1)); else printf 'OK    corrupt.zip rejected by unzip -t\n'; fi
    fx_truncated_zip;           if "$UNZIP_BIN" -t trunc.zip >/dev/null 2>&1; then printf 'FAIL  trunc.zip accepted\n'; fail=$((fail+1)); else printf 'OK    trunc.zip rejected by unzip -t\n'; fi
    fx_fake_zip;                _st "fake.zip is tar content" "$BASH_BIN" -c 'tar -tf fake.zip | grep -q "^f.txt$"'
    fx_fake_7z;                 _st "a.7z magic" "$BASH_BIN" -c 'test "$(head -c 6 a.7z | od -An -tx1 | tr -d " \n")" = "377abcaf271c"'
    fx_create_src;              _st "create src tree" "$BASH_BIN" -c 'test -f src/a.txt && test -L src/link'
    fx_big_text;                _st "big.txt 2 MB" "$BASH_BIN" -c 'test "$(wc -c < big.txt | tr -d " ")" = 2000000'
    fx_many_entries_zip 200;    _st "many.zip 200 entries" "$PYTHON" -c "import zipfile;assert len(zipfile.ZipFile('many.zip').namelist())==200"
    fx_slow_zip;                _st "slow.zip 15000 entries" "$PYTHON" -c "import zipfile;assert len(zipfile.ZipFile('slow.zip').namelist())==15000"
    fx_known_mtime_tar;         _st "mtime.tar" "$BASH_BIN" -c 'tar -tvf mtime.tar | grep -q "Jan  2  2020"'
    fx_nul_name_zip;            _st "nul.zip name has NUL" "$PYTHON" -c "assert b'\x00aaa.txt' in open('nul.zip','rb').read()"
    fx_disc_tree;               _st "disc tree" "$BASH_BIN" -c 'test -f disc/README.txt && test -f disc/Docs/a.txt'
    if [ "$HAVE_HDIUTIL" = "1" ]; then
        fx_dmg_iso
        if [ "$HAVE_DMG_FIXTURE" = "1" ]; then
            _st "t.dmg exists" "$BASH_BIN" -c 'test -s t.dmg'
            _st "t.iso exists" "$BASH_BIN" -c 'test -s t.iso'
        else
            printf 'SKIP  dmg/iso fixture (hdiutil create failed)\n'
        fi
        fx_encrypted_dmg
        if [ "$HAVE_ENC_DMG" = "1" ]; then printf 'OK    encrypted dmg fixture\n'; else printf 'SKIP  encrypted dmg fixture\n'; fi
    else
        printf 'SKIP  dmg/iso fixtures (hdiutil unavailable)\n'
    fi
    log ""
    if [ "$fail" -eq 0 ]; then
        log "FIXTURES OK"
        return 0
    fi
    log "FIXTURES FAILED: $fail"
    return 1
}

# ---------------------------------------------------------------------------
# Additional fixture builders (used by run-acceptance.sh)
# ---------------------------------------------------------------------------
fx_single_zip() { # f1.zip: a.txt=hello only
    printf 'hello' > a.txt
    "$ZIP_BIN" -q f1.zip a.txt
}

fx_unicode_tar() {
    mkdir -p '中文 目录'
    printf 'x' > '中文 目录/报告 2026.txt'
    LONG_NAME=$("$PYTHON" -c "print('长'*120 + '.txt')")
    printf 'y' > "中文 目录/$LONG_NAME"
    "$TAR_BIN" -czf u.tgz '中文 目录'
}

fx_mixed_zip() { # f25.zip: a.txt=hello, d/b.txt=x, 中文.txt=y (archive order preserved)
    mkdir -p d
    printf 'hello' > a.txt
    printf 'x' > d/b.txt
    printf 'y' > '中文.txt'
    "$ZIP_BIN" -q f25.zip a.txt d/b.txt '中文.txt'
}

fx_1g_zip() {
    if [ ! -f payload_1g.bin ]; then
        dd if=/dev/zero of=payload_1g.bin bs=1048576 count=1024 2>/dev/null \
            || dd if=/dev/zero of=payload_1g.bin bs=1m count=1024 2>/dev/null
    fi
    "$ZIP_BIN" -q -0 big.zip payload_1g.bin
}

# ---------------------------------------------------------------------------
# Additional assertions
# ---------------------------------------------------------------------------
check_tsv_row() { # file path size [label]
    local file="$1" path="$2" size="$3" label="${4:-TSV 行}"
    if [ ! -f "$file" ]; then _case_note_fail "$label: 文件不存在: $file"; return; fi
    if ! awk -F'\t' -v p="$path" -v s="$size" '$1 == p && $2 == s { found = 1 } END { exit !found }' "$file"; then
        _case_note_fail "$label: 未找到 path=[$path] size=[$size]（$file）"
        _dump_file "$file" "实际内容"
    fi
}

check_tsv_mtime_format() { # file [label]
    local file="${1:-$LAST_OUT}" label="${2:-mtime 应为 ISO8601 UTC}"
    if ! awk -F'\t' '$3 !~ /^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$/ { exit 1 }' "$file"; then
        _case_note_fail "$label（$file）"
        _dump_file "$file" "实际内容"
    fi
}

check_no_tabs() { # file label — data lines must not contain raw TABs (search output is path-per-line)
    local file="${1:-$LAST_OUT}" label="${2:-输出不应含 TAB}"
    if [ ! -f "$file" ]; then
        _case_note_fail "$label: 文件不存在: $file"
        return
    fi
    if ! awk 'index($0, "\t") { exit 1 }' "$file"; then
        _case_note_fail "$label（$file）"
    fi
}
