#!/bin/bash
# tests/acceptance/run-acceptance.sh — Orzip MVP acceptance test suite (AC-01..AC-25 + extras).
#
# Usage:
#   ./run-acceptance.sh                     # run everything (needs built Orzip/.build/debug/orzip)
#   ./run-acceptance.sh --fixtures-only     # validate fixture generation only (no orzip needed)
#   ./run-acceptance.sh --only AC-10        # run one AC group
#   ./run-acceptance.sh --only EX           # run extra security/robustness cases
#   ./run-acceptance.sh --keep --verbose    # keep artifacts and show command traces
#   ORZIP=/abs/path/to/orzip ./run-acceptance.sh
#
# Contract: docs/requirements-mvp.md §5 (AC) and §6 (exit codes).
# This harness never imports or links OrzipKit; assertions are black-box CLI-level.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"

FIXTURES_ONLY=0
ONLY=""
WITH_COVERAGE=1

usage() {
    cat <<'USAGE'
Orzip MVP acceptance test suite

Options:
  --fixtures-only   Validate fixture generation with system tools only (no orzip required)
  --only GROUP      Run a single group: AC-01 .. AC-25, or EX
  --keep            Keep the acceptance working directory (default: removed on exit)
  --verbose         Print every command and its exit code
  --no-coverage     Skip the AC-23 coverage measurement (P1)
  --no-hdiutil      Skip DMG/ISO cases even if hdiutil works
  -h, --help        Show this help

Environment:
  ORZIP             Path to the built executable (default: <repo>/Orzip/.build/debug/orzip)
  ORZIP_PERF=1      Enable the 1 GB performance case AC-06.P
  KEEP_ARTIFACTS=1  Same as --keep
USAGE
}

while [ $# -gt 0 ]; do
    case "$1" in
        --fixtures-only) FIXTURES_ONLY=1 ;;
        --only)          ONLY="${2:-}"; shift ;;
        --only=*)        ONLY="${1#--only=}" ;;
        --keep)          KEEP_ARTIFACTS=1 ;;
        --verbose)       VERBOSE=1 ;;
        --no-coverage)   WITH_COVERAGE=0 ;;
        --no-hdiutil)    ORZIP_TEST_NO_HDIUTIL=1 ;;
        -h|--help)       usage; exit 0 ;;
        *)               echo "unknown option: $1" >&2; usage; exit 2 ;;
    esac
    shift
done

# ---------------------------------------------------------------------------
# AC-01 — help / version / usage errors (FR-01, FR-02, FR-03, FR-04)
# ---------------------------------------------------------------------------
ac01() {
    log_section "AC-01 帮助、版本、用法错误（FR-01/02/03/04）"

    case_begin "AC-01.1" "--help: usage 首行 + 四个子命令，退出 0"
    run_orzip --help
    check_rc 0
    check_out_regex '^usage: orzip <command> \[options\]$'
    check_out_contains 'list'
    check_out_contains 'extract'
    check_out_contains 'create'
    check_out_contains 'search'
    check_err_empty
    case_end

    case_begin "AC-01.2" "--version: 单行 semver，退出 0"
    run_orzip --version
    check_rc 0
    check_out_line_count 1
    check_out_regex '^orzip [0-9]+\.[0-9]+\.[0-9]+$'
    check_err_empty
    case_end

    case_begin "AC-01.3" "未知子命令: 退出 2 + error[2]，stdout 无诊断"
    run_orzip bogus
    check_rc 2
    check_err_regex '^orzip: error\[2\] '
    check_out_empty
    case_end

    case_begin "AC-01.4" "缺必填参数（list 无归档）: 退出 2"
    run_orzip list
    check_rc 2
    check_err_regex '^orzip: error\[2\] '
    check_out_empty
    case_end

    case_begin "AC-01.5" "无参数: 退出 2"
    run_orzip
    check_rc 2
    check_err_regex '^orzip: error\[2\] '
    check_out_empty
    case_end

    case_begin "AC-01.6" "-h 等价于 --help"
    run_orzip -h
    check_rc 0
    check_out_regex '^usage: orzip '
    case_end
}

# ---------------------------------------------------------------------------
# AC-02 — format detection: magic wins over extension (FR-10, FR-11)
# ---------------------------------------------------------------------------
ac02() {
    log_section "AC-02 格式识别（FR-10/11）"

    case_begin "AC-02.1" "tar 内容命名 .zip → 魔数优先，告警后 list 成功"
    fx_fake_zip
    run_orzip list fake.zip
    check_rc 0
    check_out_line_count 1
    check_out_contains 'f.txt'
    check_err_regex 'warning'
    check_err_contains 'tar'
    case_end

    case_begin "AC-02.2" "不可识别内容 → 退出 3，不创建输出"
    fx_garbage_bin
    run_orzip list x.bin
    check_rc 3
    check_err_regex '^orzip: error\[3\] '
    check_out_empty
    check_no_staging_residue
    case_end

    case_begin "AC-02.3" "识别为 7z 但缺少 7zz → 退出 8"
    fx_fake_7z
    run_orzip list a.7z
    check_rc 8
    check_err_contains '7zz'
    case_end

    case_begin "AC-02.4" "真实 zip 命名 .tar → 魔数优先，退出 0"
    printf 'hello' > a.txt
    "$ZIP_BIN" -q real.zip a.txt
    cp real.zip mislabeled.tar
    run_orzip list mislabeled.tar
    check_rc 0
    check_out_contains 'a.txt'
    check_err_regex 'warning'
    case_end
}

# ---------------------------------------------------------------------------
# AC-03 — list zip TSV (FR-20)
# ---------------------------------------------------------------------------
ac03() {
    log_section "AC-03 list zip TSV（FR-20）"

    case_begin "AC-03.1" "list f.zip: 2 行 3 列、size、ISO8601 UTC"
    fx_basic_zip
    run_orzip list f.zip
    check_rc 0
    check_out_line_count 2
    check_tsv_3cols
    check_no_crlf
    check_tsv_row "$LAST_OUT" 'a.txt' '5'
    check_tsv_row "$LAST_OUT" 'd/b.txt' '1'
    check_tsv_mtime_format "$LAST_OUT"
    case_end

    case_begin "AC-03.2" "目录条目: 以 / 结尾且 size 为 -"
    fx_zip_with_dir
    run_orzip list d.zip
    check_rc 0
    check_tsv_3cols
    check_tsv_row "$LAST_OUT" 'd/' '-'
    check_tsv_row "$LAST_OUT" 'd/b.txt' '1'
    case_end
}

# ---------------------------------------------------------------------------
# AC-04 — bare gz/bz2 single stream (FR-12, P1)
# ---------------------------------------------------------------------------
ac04() {
    log_section "AC-04 单流 gz/bz2（FR-12，P1）"

    case_begin "AC-04.1" "裸 gz: list 单条目 ISIZE=11，extract 还原内容"
    fx_gz
    run_orzip list s.txt.gz
    check_rc 0
    check_out_line_count 1
    check_tsv_3cols
    check_tsv_row "$LAST_OUT" 's.txt' '11'
    run_orzip extract s.txt.gz -o o1
    check_rc 0
    check_file_content 'o1/s.txt' 'hello world'
    check_summary 'extracted=1 skipped=0 renamed=0 failed=0'
    case_end

    case_begin "AC-04.2" "裸 bz2: list 单条目（size 未知为 -），extract 还原内容"
    fx_bz2
    run_orzip list s.txt.bz2
    check_rc 0
    check_out_line_count 1
    check_tsv_3cols
    # FR-12: 解压后大小未知时为 "-"（bz2 无 ISIZE 低 32 位语义）
    if ! awk -F'\t' '$1 == "s.txt" && ($2 == "11" || $2 == "-") { found = 1 } END { exit !found }' "$LAST_OUT"; then
        _case_note_fail "bz2 单条目 name/size（期望 size=11 或 -）"
    fi
    run_orzip extract s.txt.bz2 -o o2
    check_rc 0
    check_file_content 'o2/s.txt' 'hello world'
    case_end
}

# ---------------------------------------------------------------------------
# AC-05 — CJK / Unicode / long names (FR-20, FR-22, NFR-08)
# ---------------------------------------------------------------------------
ac05() {
    log_section "AC-05 中文/长名/Unicode（FR-20/22、NFR-08）"

    case_begin "AC-05.1" "zip list: 中文路径与 124 字符长名完整输出（UTF-8）"
    fx_unicode_zip
    run_orzip list z.zip
    check_rc 0
    check_out_utf8
    check_out_contains '中文 目录/报告 2026.txt'
    check_out_contains "中文 目录/$LONG_NAME"
    check_out_not_contains '?' # 不允许被替换字符/占位符破坏名称
    case_end

    case_begin "AC-05.2" "zip extract: 中文/长名文件落盘且内容正确"
    fx_unicode_zip
    run_orzip extract z.zip -o out
    check_rc 0
    check_file_content 'out/中文 目录/报告 2026.txt' 'x'
    check_file_content "out/中文 目录/$LONG_NAME" 'y'
    case_end

    case_begin "AC-05.3" "tar.gz list: LC_ALL=C 下仍输出 UTF-8 中文名"
    fx_unicode_tar
    run_orzip list u.tgz
    check_rc 0
    check_out_utf8
    check_out_contains '中文 目录/报告 2026.txt'
    check_out_contains "中文 目录/$LONG_NAME"
    case_end

    case_begin "AC-05.4" "重复执行 list 输出一致（NFR-10）"
    fx_unicode_zip
    run_orzip list z.zip
    cp "$LAST_OUT" first.txt
    run_orzip list z.zip
    if cmp -s first.txt "$LAST_OUT"; then :; else _case_note_fail "两次 list 输出不一致"; fi
    case_end
}

# ---------------------------------------------------------------------------
# AC-06 — 1 GB perf gate (ORZIP_PERF=1) + streaming sanity
# ---------------------------------------------------------------------------
ac06() {
    log_section "AC-06 性能门槛与流式（FR-21、NFR-06）"

    case_begin "AC-06.S" "流式: 10000 条目 list 完整、迅速、可管道 head"
    fx_many_entries_zip 10000
    t0=$(date +%s)
    run_orzip list many.zip
    t1=$(date +%s)
    check_rc 0
    check_out_line_count 10000
    check_tsv_3cols
    if [ $((t1 - t0)) -lt 10 ]; then :; else _case_note_fail "10000 条目 list 耗时 $((t1 - t0))s（应 <10s）"; fi
    # 管道早期退出（流式验证；不得崩溃）
    run "$BASH_BIN" -c '"$1" list "$2" 2>/dev/null | head -n 1' _ "$ORZIP" many.zip
    check_rc 0
    check_out_line_count 1
    check_out_regex '^f00000\.txt\t'
    case_end

    if [ "${ORZIP_PERF:-0}" != "1" ]; then
        skip_case "AC-06.P" "1 GB zip list/search 性能" "未设置 ORZIP_PERF=1（独立性能门槛，默认不跑）"
        return
    fi

    case_begin "AC-06.P" "1 GB zip: list <10s、search <15s、峰值 RSS <200MB"
    log "    构建 1 GB zip 夹具（数秒）..."
    fx_1g_zip
    run_limited 300 "$BASH_BIN" -c 't0=$(date +%s); "$1" list "$2" >/dev/null; rc=$?; t1=$(date +%s); echo "rc=$rc elapsed=$((t1-t0))"; exit $rc' \
        _ "$ORZIP" big.zip
    check_rc 0
    check_out_regex 'elapsed=[0-9]+'
    elapsed=$(sed -n 's/.*elapsed=\([0-9]*\).*/\1/p' "$LAST_OUT" | tail -1)
    if [ -n "$elapsed" ] && [ "$elapsed" -ge 10 ]; then _case_note_fail "list 耗时 ${elapsed}s（应 <10s）"; fi
    run_limited 300 "$BASH_BIN" -c 't0=$(date +%s); "$1" search "$2" payload_1g >/dev/null; rc=$?; t1=$(date +%s); echo "rc=$rc elapsed=$((t1-t0))"; exit $rc' \
        _ "$ORZIP" big.zip
    check_rc 0
    elapsed=$(sed -n 's/.*elapsed=\([0-9]*\).*/\1/p' "$LAST_OUT" | tail -1)
    if [ -n "$elapsed" ] && [ "$elapsed" -ge 15 ]; then _case_note_fail "search 耗时 ${elapsed}s（应 <15s）"; fi
    # 峰值 RSS
    run_limited 300 /usr/bin/time -l "$ORZIP" list big.zip
    check_rc 0
    check_err_regex 'maximum resident set size'
    rss=$(sed -n 's/^[[:space:]]*\([0-9][0-9]*\)[[:space:]]*maximum resident set size.*/\1/p' "$LAST_ERR" | tail -1)
    if [ -n "$rss" ]; then
        log "    list 峰值 RSS: $rss bytes"
        if [ "$rss" -ge 209715200 ]; then _case_note_fail "峰值 RSS ${rss}B ≥ 200MB"; fi
    else
        _case_note_fail "无法解析峰值 RSS（/usr/bin/time -l）"
    fi
    rm -f big.zip payload_1g.bin
    case_end
}

# ---------------------------------------------------------------------------
# AC-07 — basic extraction + summary (FR-30, FR-36)
# ---------------------------------------------------------------------------
ac07() {
    log_section "AC-07 基本解压与摘要（FR-30/36）"

    case_begin "AC-07.1" "extract f.zip: 内容正确、摘要行精确"
    fx_basic_zip
    run_orzip extract f.zip -o out
    check_rc 0
    check_out_line_count 1
    check_summary 'extracted=2 skipped=0 renamed=0 failed=0'
    check_file_content 'out/a.txt' 'hello'
    check_file_content 'out/d/b.txt' 'x'
    check_no_staging_residue
    case_end

    case_begin "AC-07.2" "目标目录不存在（多级）→ 自动创建"
    fx_basic_zip
    run_orzip extract f.zip -o deep/nested/out
    check_rc 0
    check_file_exists 'deep/nested/out/a.txt'
    check_file_content 'deep/nested/out/d/b.txt' 'x'
    case_end
}

# ---------------------------------------------------------------------------
# AC-08 — conflict policies (FR-31, NFR-08)
# ---------------------------------------------------------------------------
ac08() {
    log_section "AC-08 冲突三策略（FR-31）"

    case_begin "AC-08.1" "overwrite: 旧文件被替换"
    fx_single_zip
    mkdir -p dest
    printf 'OLD' > dest/a.txt
    run_orzip extract f1.zip -o dest --conflict overwrite
    check_rc 0
    check_file_content 'dest/a.txt' 'hello'
    check_summary 'extracted=1 skipped=0 renamed=0 failed=0'
    case_end

    case_begin "AC-08.2" "skip: 保留旧文件并计 skipped"
    fx_single_zip
    mkdir -p dest
    printf 'OLD' > dest/a.txt
    run_orzip extract f1.zip -o dest --conflict skip
    check_rc 0
    check_file_content 'dest/a.txt' 'OLD'
    check_summary 'extracted=0 skipped=1 renamed=0 failed=0'
    case_end

    case_begin "AC-08.3" "默认 rename: 保留两者，生成 'a (1).txt'"
    fx_single_zip
    mkdir -p dest
    printf 'OLD' > dest/a.txt
    run_orzip extract f1.zip -o dest
    check_rc 0
    check_file_content 'dest/a.txt' 'OLD'
    check_file_content 'dest/a (1).txt' 'hello'
    check_summary 'extracted=1 skipped=0 renamed=1 failed=0'
    case_end

    case_begin "AC-08.4" "重复 rename: 序号递增到 'a (2).txt'"
    fx_single_zip
    mkdir -p dest
    printf 'OLD' > dest/a.txt
    run_orzip extract f1.zip -o dest
    check_rc 0
    run_orzip extract f1.zip -o dest
    check_rc 0
    check_file_exists 'dest/a (1).txt'
    check_file_content 'dest/a (2).txt' 'hello'
    case_end

    case_begin "AC-08.5" "同名目录合并，内容不丢"
    mkdir -p sub
    printf 'new' > sub/new.txt
    "$ZIP_BIN" -q merge.zip sub/new.txt
    mkdir -p dest/sub
    printf 'keep' > dest/sub/keep.txt
    run_orzip extract merge.zip -o dest
    check_rc 0
    check_file_content 'dest/sub/keep.txt' 'keep'
    check_file_content 'dest/sub/new.txt' 'new'
    case_end

    case_begin "AC-08.6" "NFC/NFD 等价名按同策略处理，不报内部错误（P1）"
    fx_nfc_nfd_zip
    mkdir -p dest
    "$PYTHON" - <<'PY'
import os, unicodedata
open(os.path.join('dest', unicodedata.normalize('NFC', 'café.txt')), 'w').write('OLD')
PY
    run_orzip extract nfd.zip -o dest
    check_rc 0
    check_err_not_contains 'error[1]'
    n=$(find dest -maxdepth 1 -type f | wc -l | tr -d ' ')
    check_eq "$n" '2' "dest 文件数（原文件 + 改名文件）"
    case_end

    case_begin "AC-08.7" "批内重复条目按策略处理，不崩溃（P1）"
    fx_duplicate_zip
    run_orzip extract dup.zip -o dest
    check_rc 0
    check_err_not_contains 'error[1]'
    n=$(find dest -maxdepth 1 -type f | wc -l | tr -d ' ')
    check_eq "$n" '2' "dest 文件数"
    case_end
}

# ---------------------------------------------------------------------------
# AC-09 — auxiliary file filtering (FR-32)
# ---------------------------------------------------------------------------
ac09() {
    log_section "AC-09 辅助文件过滤（FR-32）"

    case_begin "AC-09.1" "不带 --strip-aux: 6 个条目全部落盘"
    fx_aux_zip
    run_orzip extract aux.zip -o out
    check_rc 0
    n=$(find out -type f | wc -l | tr -d ' ')
    check_eq "$n" '6' "落盘文件数"
    check_file_exists 'out/docs/a.txt'
    check_file_exists 'out/__MACOSX/._a.txt'
    check_file_exists 'out/docs/.DS_Store'
    check_file_exists 'out/docs/Thumbs.db'
    check_file_exists 'out/docs/desktop.ini'
    check_file_exists 'out/.DS_Store'
    check_summary 'extracted=6 skipped=0 renamed=0 failed=0'
    case_end

    case_begin "AC-09.2" "--strip-aux: 仅 docs/a.txt，skipped=5，退出 0"
    fx_aux_zip
    run_orzip extract aux.zip -o out2 --strip-aux
    check_rc 0
    n=$(find out2 -type f | wc -l | tr -d ' ')
    check_eq "$n" '1' "落盘文件数"
    check_file_exists 'out2/docs/a.txt'
    hits=$(find out2 \( -name '.DS_Store' -o -name 'Thumbs.db' -o -name 'desktop.ini' -o -name '._*' \) -print | head -5)
    check_eq "$hits" '' "辅助文件不应落盘"
    check_summary 'extracted=1 skipped=5 renamed=0 failed=0'
    case_end

    case_begin "AC-09.3" "过滤大小写不敏感；全被过滤时退出 0 且目标为空"
    fx_aux_only_case_variants
    run_orzip extract aux_case.zip -o out3 --strip-aux
    check_rc 0
    n=$(find out3 -type f 2>/dev/null | wc -l | tr -d ' ')
    check_eq "$n" '0' "落盘文件数"
    check_dir_empty out3 "目标目录应为空"
    check_summary 'extracted=0 skipped=3 renamed=0 failed=0'
    case_end
}

# ---------------------------------------------------------------------------
# AC-10 — path traversal / absolute path rejection (FR-33, FR-70)
# ---------------------------------------------------------------------------
ac10() {
    log_section "AC-10 路径穿越/绝对路径拒绝（FR-33）"

    case_begin "AC-10.1" "evil.zip（../ 与 / 绝对路径）→ 退出 6，整批拒绝"
    fx_evil_zip
    run_orzip extract evil.zip -o dest
    check_rc 6
    check_err_regex '^orzip: error\[6\] '
    check_err_contains '../evil.txt'
    if [ -d dest ]; then check_dir_empty dest "目标目录应为空"; else check_file_absent dest; fi
    check_file_absent 'evil.txt'
    check_file_absent '/abs.txt'
    check_no_staging_residue
    case_end

    case_begin "AC-10.2" "目标已存在且非空 → 逐字节不变"
    fx_evil_zip
    mkdir -p dest
    printf 'keep' > dest/keep.txt
    before=$(fingerprint_tree dest)
    run_orzip extract evil.zip -o dest
    check_rc 6
    after=$(fingerprint_tree dest)
    check_eq "$after" "$before" "目标目录指纹"
    case_end

    case_begin "AC-10.3" "仅绝对路径条目 → 退出 6，且不在 / 下写文件"
    fx_evil_abs_only
    run_orzip extract evil_abs.zip -o dest_abs
    check_rc 6
    check_file_absent '/abs.txt'
    case_end

    case_begin "AC-10.4" "中段 ..（a/../../escape.txt）→ 退出 6"
    fx_evil_dotdot_mid
    run_orzip extract evil_mid.zip -o dest_mid
    check_rc 6
    check_file_absent 'escape.txt'
    check_file_absent '../escape.txt'
    case_end

    case_begin "AC-10.5" "Windows 盘符路径 C:\\evil.txt → 退出 6"
    fx_evil_drive
    run_orzip extract evil_drive.zip -o dest_drive
    check_rc 6
    check_file_absent 'evil.txt'
    case_end

    case_begin "AC-10.6" "条目名含 NUL → 退出 6（FR-33 补充）"
    fx_nul_name_zip
    run_orzip extract nul.zip -o dest_nul
    check_rc 6
    check_no_staging_residue
    case_end
}

# ---------------------------------------------------------------------------
# AC-11 — symlink / hardlink / special file validation (FR-33)
# ---------------------------------------------------------------------------
ac11() {
    log_section "AC-11 符号链接/硬链接/特殊文件校验（FR-33）"

    case_begin "AC-11.1" "tar 中绝对符号链接 → 退出 6，不创建链接"
    fx_abs_symlink_tar
    run_orzip extract evil.tar -o d1
    check_rc 6
    check_err_regex '^orzip: error\[6\] '
    check_file_absent 'd1/evil_link'
    check_file_absent '/etc/passwd.orzip-test' # 断言未写出任何旁路文件
    check_no_staging_residue
    case_end

    case_begin "AC-11.2" "合法相对符号链接（指向 staging 内）→ 退出 0 并保留链接"
    fx_good_symlink_tar
    run_orzip extract good.tar -o d2
    check_rc 0
    check_symlink 'd2/good_link' 'ok.txt'
    check_file_content 'd2/ok.txt' 'ok'
    case_end

    case_begin "AC-11.3" "硬链接越界（../../etc/passwd）→ 退出 6"
    fx_special_tar
    run_orzip extract special.tar -o d3
    check_rc 6
    check_file_absent 'd3/hard_escape'
    case_end

    case_begin "AC-11.4" "特殊文件（FIFO/字符设备）→ 退出 6"
    fx_special_tar
    run_orzip extract special.tar -o d4
    check_rc 6
    check_file_absent 'd4/fifo1'
    case_end

    case_begin "AC-11.5" "staging 内合法硬链接 → 退出 0，两个文件都可读"
    fx_internal_hardlink_tar
    run_orzip extract hardlink_ok.tar -o d5
    check_rc 0
    check_file_content 'd5/ok.txt' 'ok'
    check_file_content 'd5/hard.txt' 'ok'
    case_end

    case_begin "AC-11.6" "相对符号链接越界（../outside.txt）→ 退出 6"
    fx_rel_escape_symlink_tar
    run_orzip extract rel_escape.tar -o d6
    check_rc 6
    check_file_absent 'd6/link'
    case_end

    case_begin "AC-11.7" "符号链接链（a→b→/etc/passwd）→ 退出 6"
    fx_symlink_chain_tar
    run_orzip extract chain.tar -o d7
    check_rc 6
    case_end

    case_begin "AC-11.8" "符号链接指向 staging 外目录（/tmp）→ 退出 6"
    fx_dir_escape_symlink_tar
    run_orzip extract dir_escape.tar -o d8
    check_rc 6
    check_file_absent 'd8/dirlink'
    case_end
}

# ---------------------------------------------------------------------------
# AC-12 — password handling (FR-34, FR-13)
# ---------------------------------------------------------------------------
ac12() {
    log_section "AC-12 密码（FR-34）"

    case_begin "AC-12.1" "缺少密码 → 退出 5，目标无内容，无明文泄漏"
    fx_pw_zip
    run_orzip extract pw.zip -o o1
    check_rc 5
    check_err_regex '[Pp]assword'
    if [ -d o1 ]; then check_dir_empty o1 "目标目录应为空"; else check_file_absent o1; fi
    case_end

    case_begin "AC-12.2" "错误密码 → 退出 5，目标无内容"
    fx_pw_zip
    run_orzip extract pw.zip -o o2 --password wrong
    check_rc 5
    if [ -d o2 ]; then check_dir_empty o2 "目标目录应为空"; else check_file_absent o2; fi
    case_end

    case_begin "AC-12.3" "正确密码 → 退出 0，内容正确"
    fx_pw_zip
    run_orzip extract pw.zip -o o3 --password secret
    check_rc 0
    check_file_content 'o3/a.txt' 'hello'
    case_end

    case_begin "AC-12.4" "ZipCrypto list 无需密码 → 退出 0"
    fx_pw_zip
    run_orzip list pw.zip
    check_rc 0
    check_out_contains 'a.txt'
    case_end

    case_begin "AC-12.5" "密码不出现在任何 stdout/stderr（含 --verbose 脱敏）"
    fx_pw_zip
    run_orzip extract pw.zip -o o4 --password secret
    check_rc 0
    run_orzip --verbose extract pw.zip -o o5 --password secret
    check_rc 0
    check_err_contains '***'
    for f in "$CURRENT_CASE_DIR"/stdout-*.log "$CURRENT_CASE_DIR"/stderr-*.log; do
        [ -f "$f" ] || continue
        check_file_not_contains "$f" 'secret' "密码明文不应出现在 $f"
    done
    case_end

    case_begin "AC-12.6" "加密 zip 的 search（名称可读）→ 退出 0（FR-51）"
    fx_pw_zip
    run_orzip search pw.zip a
    check_rc 0
    check_out_contains 'a.txt'
    case_end
}

# ---------------------------------------------------------------------------
# AC-13 — staging lifecycle & signal cleanup (FR-35, NFR-03)
# ---------------------------------------------------------------------------
ac13() {
    log_section "AC-13 staging 清理（FR-35）"

    case_begin "AC-13.1" "成功路径后无 staging/partial 残留"
    fx_basic_zip
    run_orzip extract f.zip -o out
    check_rc 0
    check_no_staging_residue
    case_end

    case_begin "AC-13.2" "失败路径（安全拒绝）后无 staging 残留"
    fx_evil_zip
    run_orzip extract evil.zip -o dest
    check_rc 6
    check_no_staging_residue
    case_end

    case_begin "AC-13.3" "SIGINT 中断解压：staging 属性正确、无残留、无半成品"
    fx_slow_zip
    start_orzip_bg extract slow.zip -o dest
    staging=$(wait_for_glob '.orzip-*' 15) || true
    if [ -z "${staging:-}" ]; then
        _case_note_fail "未观察到 staging 目录（解压可能过快完成）"
    else
        perms=$("$STAT_BIN" -f '%Lp' "$staging")
        check_eq "$perms" '700' "staging 权限"
        base=$(basename "$staging")
        case "$base" in .orzip-*) : ;; *) _case_note_fail "staging 名称应以 .orzip- 开头: $base" ;; esac
        dev_staging=$("$STAT_BIN" -f '%d' "$staging")
        dev_work=$("$STAT_BIN" -f '%d' "$CURRENT_CASE_DIR")
        check_eq "$dev_staging" "$dev_work" "staging 与目标同卷"
    fi
    sleep 0.3
    if kill -INT "$BG_PID" 2>/dev/null; then
        log_verbose "sent SIGINT to $BG_PID"
    else
        log_verbose "orzip 在 SIGINT 前已结束（中断窗口不足）"
    fi
    wait_bg 30
    log_verbose "SIGINT rc=$LAST_RC"
    check_no_staging_residue
    # 已发布文件不得是半成品（slow.zip 条目均为 4096 字节）
    if [ -d dest ]; then
        bad=$(find dest -type f ! -size 4096c -print | head -3)
        check_eq "$bad" '' "不应存在半成品文件"
    fi
    case_end

    case_begin "AC-13.4" "SIGTERM 中断解压：无 staging 残留"
    fx_slow_zip
    start_orzip_bg extract slow.zip -o dest2
    staging=$(wait_for_glob '.orzip-*' 15) || true
    sleep 0.2
    kill -TERM "$BG_PID" 2>/dev/null || true
    wait_bg 30
    log_verbose "SIGTERM rc=$LAST_RC"
    check_no_staging_residue
    case_end
}

# ---------------------------------------------------------------------------
# AC-14 — create zip (FR-40, FR-41)
# ---------------------------------------------------------------------------
ac14() {
    log_section "AC-14 创建 zip（FR-40/41）"

    case_begin "AC-14.1" "create out.zip src: 归档有效、条目齐全、符号链接按链接存储"
    fx_create_src
    run_orzip create out.zip src
    check_rc 0
    check_file_exists 'out.zip'
    check_out_not_contains 'orzip:'
    run "$UNZIP_BIN" -tq out.zip
    check_rc 0
    run_orzip list out.zip
    check_rc 0
    check_out_contains 'src/a.txt'
    check_out_contains 'src/sub/b.txt'
    check_out_contains 'src/sub/'
    check_out_contains 'src/link'
    run "$UNZIP_BIN" -q out.zip -d ref
    check_rc 0
    check_symlink 'ref/src/link' 'a.txt'
    case_end

    case_begin "AC-14.2" "归档内路径规则: 去掉 ./、绝对输入只取 basename"
    fx_create_src
    mkdir -p src2
    printf 'z' > src2/a.txt
    run_orzip create out2.zip ./src "$CURRENT_CASE_DIR/src2"
    check_rc 0
    run_orzip list out2.zip
    check_rc 0
    check_out_contains 'src/a.txt'
    check_out_not_contains './src/a.txt'
    check_out_contains 'src2/a.txt'
    check_out_not_contains "$CURRENT_CASE_DIR"
    case_end

    case_begin "AC-14.3" "中文输入路径创建后再 list，名称保持 UTF-8"
    mkdir -p '中文 目录'
    printf 'x' > '中文 目录/报告.txt'
    run_orzip create uz.zip '中文 目录'
    check_rc 0
    run_orzip list uz.zip
    check_rc 0
    check_out_utf8
    check_out_contains '中文 目录/报告.txt'
    case_end
}

# ---------------------------------------------------------------------------
# AC-15 — create tar.gz + compression levels (FR-42, FR-43)
# ---------------------------------------------------------------------------
ac15() {
    log_section "AC-15 创建 tar.gz 与压缩级别（FR-42/43）"

    case_begin "AC-15.1" "level 1 / level 9 均成功；level 9 体积 ≤ level 1"
    fx_big_text
    mkdir -p src
    cp big.txt src/
    run_orzip create a.tgz src --level 1
    check_rc 0
    check_file_exists 'a.tgz'
    run "$TAR_BIN" -tzf a.tgz
    check_rc 0
    check_out_contains 'src/big.txt'
    run_orzip create b.tgz src --level 9
    check_rc 0
    size1=$("$STAT_BIN" -f '%z' a.tgz)
    size9=$("$STAT_BIN" -f '%z' b.tgz)
    if [ "$size9" -le "$size1" ]; then :; else _case_note_fail "level9 ($size9) 应 ≤ level1 ($size1)"; fi
    run_orzip extract a.tgz -o oa
    check_rc 0
    sha1=$("$SHASUM_BIN" -a 256 big.txt | cut -d' ' -f1)
    sha2=$("$SHASUM_BIN" -a 256 oa/src/big.txt | cut -d' ' -f1)
    check_eq "$sha2" "$sha1" "解压内容 sha256"
    case_end

    case_begin "AC-15.2" "tar.gz level 0 → 退出 2 且不产生文件"
    fx_big_text
    mkdir -p src
    cp big.txt src/
    run_orzip create c.tgz src --level 0
    check_rc 2
    check_file_absent 'c.tgz'
    check_err_regex '^orzip: error\[2\] '
    case_end

    case_begin "AC-15.3" "非法 level（10 / -1 / abc）→ 退出 2"
    fx_big_text
    mkdir -p src
    cp big.txt src/
    run_orzip create d1.tgz src --level 10
    check_rc 2
    check_file_absent 'd1.tgz'
    run_orzip create d2.tgz src --level -1
    check_rc 2
    check_file_absent 'd2.tgz'
    run_orzip create d3.tgz src --level abc
    check_rc 2
    check_file_absent 'd3.tgz'
    case_end
}

# ---------------------------------------------------------------------------
# AC-16 — create validation / atomicity / permissions (FR-44, FR-47, FR-48)
# ---------------------------------------------------------------------------
ac16() {
    log_section "AC-16 创建校验与原子性（FR-44/47/48）"

    case_begin "AC-16.1" "输入不存在 → 退出 7，无输出与临时文件"
    mkdir -p src
    printf 'x' > src/a.txt
    run_orzip create out.zip nope.txt
    check_rc 7
    check_file_absent 'out.zip'
    check_no_staging_residue
    case_end

    case_begin "AC-16.2" "输出已存在 → 退出 7，原文件逐字节不变"
    mkdir -p src
    printf 'x' > src/a.txt
    printf 'old' > exist.zip
    sha_before=$("$SHASUM_BIN" -a 256 exist.zip | cut -d' ' -f1)
    run_orzip create exist.zip src
    check_rc 7
    sha_after=$("$SHASUM_BIN" -a 256 exist.zip | cut -d' ' -f1)
    check_eq "$sha_after" "$sha_before" "已存在输出 sha256"
    check_no_staging_residue
    case_end

    case_begin "AC-16.3" "输出位于输入目录树内 → 退出 2"
    mkdir -p src
    printf 'x' > src/a.txt
    run_orzip create src/out.zip src
    check_rc 2
    check_file_absent 'src/out.zip'
    case_end

    case_begin "AC-16.4" "成功创建后输出权限 0644"
    mkdir -p src
    printf 'x' > src/a.txt
    run_orzip create out.zip src
    check_rc 0
    perms=$("$STAT_BIN" -f '%Lp' out.zip)
    check_eq "$perms" '644' "输出权限"
    case_end

    case_begin "AC-16.5" "输出父目录不存在 → 退出 7"
    mkdir -p src
    printf 'x' > src/a.txt
    run_orzip create missing/out.zip src
    check_rc 7
    check_file_absent 'missing/out.zip'
    case_end
}

# ---------------------------------------------------------------------------
# AC-17 — source archive untouched (NFR-02)
# ---------------------------------------------------------------------------
ac17() {
    log_section "AC-17 源归档不被修改（NFR-02）"

    case_begin "AC-17.1" "list/search/extract 前后源 sha256+mtime 不变，源目录无新增"
    mkdir -p archive
    fx_basic_zip
    mv f.zip archive/f.zip
    before_sha=$("$SHASUM_BIN" -a 256 archive/f.zip | cut -d' ' -f1)
    before_mtime=$("$STAT_BIN" -f '%m' archive/f.zip)
    before_dir=$(_dir_entries archive)
    run_orzip list archive/f.zip
    check_rc 0
    run_orzip search archive/f.zip a
    check_rc 0
    run_orzip extract archive/f.zip -o out
    check_rc 0
    after_sha=$("$SHASUM_BIN" -a 256 archive/f.zip | cut -d' ' -f1)
    after_mtime=$("$STAT_BIN" -f '%m' archive/f.zip)
    after_dir=$(_dir_entries archive)
    check_eq "$after_sha" "$before_sha" "源归档 sha256"
    check_eq "$after_mtime" "$before_mtime" "源归档 mtime"
    check_eq "$after_dir" "$before_dir" "源归档目录内容"
    case_end

    case_begin "AC-17.2" "只读源归档（0444）仍可 list/extract（只读打开）"
    mkdir -p archive
    fx_basic_zip
    mv f.zip archive/f.zip
    chmod 0444 archive/f.zip
    run_orzip list archive/f.zip
    check_rc 0
    run_orzip extract archive/f.zip -o out
    check_rc 0
    chmod 0644 archive/f.zip
    case_end
}

# ---------------------------------------------------------------------------
# AC-18 — missing external tools (FR-05, FR-60, FR-61, FR-63)
# ---------------------------------------------------------------------------
ac18() {
    log_section "AC-18 外部工具缺失（FR-05/60/61/63）"

    case_begin "AC-18.1" "7z 缺 7zz → 退出 8，消息含 7zz/ORZIP_7ZZ/--7zz"
    fx_fake_7z
    run_orzip list a.7z
    check_rc 8
    check_err_regex '^orzip: error\[8\] '
    check_err_contains '7zz'
    check_err_contains 'ORZIP_7ZZ'
    check_err_contains '--7zz'
    case_end

    case_begin "AC-18.2" "--7zz 指向不存在路径 → 退出 8"
    fx_fake_7z
    run_orzip list a.7z --7zz /nonexistent/7zz
    check_rc 8
    check_err_contains '7zz'
    case_end

    case_begin "AC-18.3" "ORZIP_7ZZ 环境变量指向不存在路径 → 退出 8（优先级）"
    fx_fake_7z
    run env ORZIP_7ZZ=/nonexistent/7zz "$ORZIP" list a.7z
    check_rc 8
    check_err_contains '7zz'
    case_end

    case_begin "AC-18.4" "裸 .xz 需 7zz：无 7zz 时 list/extract → 退出 8，不产生目标"
    fx_xz
    run_orzip list s.txt.xz
    check_rc 8
    check_err_contains '7zz'
    run_orzip extract s.txt.xz -o o
    check_rc 8
    check_file_absent 'o'
    case_end

    case_begin "AC-18.5" "剥离 PATH/7zz 后系统 zip 仍可用（绝对路径工具）"
    fx_basic_zip
    run env -u ORZIP_7ZZ PATH=/usr/bin:/bin "$ORZIP" list f.zip
    check_rc 0
    check_out_contains 'a.txt'
    case_end

    case_begin "AC-18.6" "tar.gz（bsdtar）不依赖 7zz：PATH 剥离后仍可用"
    fx_big_text
    mkdir -p src
    cp big.txt src/
    run env -u ORZIP_7ZZ PATH=/usr/bin:/bin "$ORZIP" create t.tgz src
    check_rc 0
    check_file_exists 't.tgz'
    case_end
}

# ---------------------------------------------------------------------------
# AC-19 — encrypted / split zip creation (FR-45, FR-46, FR-71, P1)
# ---------------------------------------------------------------------------
ac19() {
    log_section "AC-19 加密/分卷 zip 创建（FR-45/46/71，P1）"

    case_begin "AC-19.1" "create --password: unzip -P secret 通过，错误密码失败，可回读"
    head -c 2500000 /dev/urandom > big.bin
    run_orzip create p.zip big.bin --password secret
    check_rc 0
    check_file_exists 'p.zip'
    run "$UNZIP_BIN" -P secret -tq p.zip
    check_rc 0
    run "$UNZIP_BIN" -P wrong -tq p.zip
    if [ "$LAST_RC" -eq 0 ]; then _case_note_fail "错误密码竟然通过 unzip -t"; fi
    sha1=$("$SHASUM_BIN" -a 256 big.bin | cut -d' ' -f1)
    run_orzip extract p.zip -o op --password secret
    check_rc 0
    sha2=$("$SHASUM_BIN" -a 256 op/big.bin | cut -d' ' -f1)
    check_eq "$sha2" "$sha1" "回读内容 sha256"
    case_end

    case_begin "AC-19.2" "tar.gz + --password → 退出 2，不产生输出"
    head -c 2500000 /dev/urandom > big.bin
    run_orzip create t.tgz big.bin --password secret
    check_rc 2
    check_file_absent 't.tgz'
    case_end

    case_begin "AC-19.3" "create --split 1: 生成 .z01/.z02/.zip，每卷 ≤ 1 MiB"
    head -c 2500000 /dev/urandom > big.bin
    run_orzip create split.zip big.bin --split 1
    check_rc 0
    check_file_exists 'split.z01'
    check_file_exists 'split.z02'
    check_file_exists 'split.zip'
    for v in split.z01 split.z02 split.zip; do
        if [ -f "$v" ]; then
            s=$("$STAT_BIN" -f '%z' "$v")
            if [ "$s" -gt 1048576 ]; then _case_note_fail "$v 大小 $s > 1048576"; fi
        fi
    done
    run_orzip list split.zip
    check_rc 0
    check_out_contains 'big.bin'
    case_end

    case_begin "AC-19.4" "--verbose 输出密码脱敏为 ***，不出现明文"
    head -c 2500000 /dev/urandom > big.bin
    run_orzip --verbose create v.zip big.bin --password secret
    check_rc 0
    check_err_contains '***'
    check_err_not_contains 'secret'
    case_end
}

# ---------------------------------------------------------------------------
# AC-20 — DMG/ISO list & extract (FR-23, FR-37, FR-64, P1; conditional)
# ---------------------------------------------------------------------------
ac20() {
    log_section "AC-20 DMG/ISO 浏览与导出（FR-23/37/64，P1）"

    if [ "$HAVE_HDIUTIL" != "1" ]; then
        skip_case "AC-20.1" "dmg list" "hdiutil attach/detach 探测失败"
        skip_case "AC-20.2" "dmg extract" "hdiutil attach/detach 探测失败"
        skip_case "AC-20.3" "iso list" "hdiutil attach/detach 探测失败"
        skip_case "AC-20.4" "iso extract" "hdiutil attach/detach 探测失败"
        return
    fi

    case_begin "AC-20.1" "dmg list: 含 README.txt 与 Docs/a.txt"
    fx_dmg_iso
    if [ "$HAVE_DMG_FIXTURE" != "1" ]; then
        _case_note_fail "DMG 夹具创建失败（见 create-dmg.log）"
    else
        run_orzip list t.dmg
        check_rc 0
        check_out_contains 'README.txt'
        check_out_contains 'Docs/a.txt'
    fi
    case_end

    case_begin "AC-20.2" "dmg extract: 内容正确且无挂载残留"
    fx_dmg_iso
    if [ "$HAVE_DMG_FIXTURE" != "1" ]; then
        _case_note_fail "DMG 夹具创建失败"
    else
        run_orzip extract t.dmg -o od
        check_rc 0
        check_file_content 'od/README.txt' 'readme'
        check_file_content 'od/Docs/a.txt' 'doc'
        run "$HDIUTIL_BIN" info
        check_out_not_contains "$CURRENT_CASE_DIR"
        check_out_not_contains '.orzip-mnt-'
        check_no_temp_residue
    fi
    case_end

    case_begin "AC-20.3" "iso list: 含 README.txt 与 Docs/a.txt"
    fx_dmg_iso
    if [ "$HAVE_DMG_FIXTURE" != "1" ]; then
        _case_note_fail "ISO 夹具创建失败"
    else
        run_orzip list t.iso
        check_rc 0
        check_out_contains 'README.txt'
        check_out_contains 'Docs/a.txt'
    fi
    case_end

    case_begin "AC-20.4" "iso extract: 内容正确且无挂载残留"
    fx_dmg_iso
    if [ "$HAVE_DMG_FIXTURE" != "1" ]; then
        _case_note_fail "ISO 夹具创建失败"
    else
        run_orzip extract t.iso -o oi
        check_rc 0
        check_file_content 'oi/README.txt' 'readme'
        check_file_content 'oi/Docs/a.txt' 'doc'
        run "$HDIUTIL_BIN" info
        check_out_not_contains '.orzip-mnt-'
        check_no_temp_residue
    fi
    case_end
}

# ---------------------------------------------------------------------------
# AC-21 — split/password combination & errors (FR-43, FR-44, FR-46)
# ---------------------------------------------------------------------------
ac21() {
    log_section "AC-21 分卷/加密组合与错误（FR-43/44/46）"

    case_begin "AC-21.1" "tar.gz + --split → 退出 2"
    fx_create_src
    run_orzip create x.tgz src --split 1
    check_rc 2
    check_file_absent 'x.tgz'
    case_end

    case_begin "AC-21.2" "--split 0 / abc / -1 → 退出 2"
    fx_create_src
    run_orzip create x1.zip src --split 0
    check_rc 2
    check_file_absent 'x1.zip'
    run_orzip create x2.zip src --split abc
    check_rc 2
    run_orzip create x3.zip src --split -1
    check_rc 2
    case_end

    case_begin "AC-21.3" "--split 1 --level 9 → 退出 0 且输出归档存在（Lead 裁决：小夹具不产生 .z01）"
    fx_create_src
    run_orzip create x.zip src --split 1 --level 9
    check_rc 0
    check_file_exists 'x.zip'
    run_orzip list x.zip
    check_rc 0
    check_out_contains 'src/a.txt'
    case_end
}

# ---------------------------------------------------------------------------
# AC-22 — command injection safety (FR-65, NFR-05)
# ---------------------------------------------------------------------------
ac22() {
    log_section "AC-22 命令注入安全（FR-65）"

    case_begin "AC-22.1" "恶意条目名作为普通文件名落盘，不执行 shell"
    fx_inject_zip
    run_orzip extract inject.zip -o o
    check_rc 0
    check_file_exists 'o/$(touch PWNED).txt'
    check_file_exists 'o/;touch PWNED2;.txt'
    check_file_exists 'o/`touch PWNED3`.txt'
    check_no_pwned
    case_end

    case_begin "AC-22.2" "search 查询串注入 → 退出 0，不执行"
    fx_basic_zip
    run_orzip search f.zip '$(touch PWNED4)'
    check_rc 0
    check_out_empty
    check_no_pwned
    case_end

    case_begin "AC-22.3" "归档文件名含 shell 元字符 → 按字面处理"
    fx_basic_zip
    cp f.zip '$(touch PWNED5).zip'
    run_orzip list '$(touch PWNED5).zip'
    check_rc 0
    check_out_contains 'a.txt'
    check_no_pwned
    case_end

    case_begin "AC-22.4" "密码含 shell 元字符 → 仅作为密码（退出 5），不执行"
    fx_pw_zip
    run_orzip extract pw.zip -o op --password ';touch PWNED7;'
    check_rc 5
    check_no_pwned
    case_end

    case_begin "AC-22.5" "create 输入名含 shell 元字符 → 归档内为字面名，不执行"
    mkdir -p s6
    printf 'x' > 's6/$(touch PWNED6).txt'
    run_orzip create o6.zip 's6/$(touch PWNED6).txt'
    check_rc 0
    check_no_pwned
    run_orzip list o6.zip
    check_rc 0
    check_out_contains 's6/$(touch PWNED6).txt'
    case_end
}

# ---------------------------------------------------------------------------
# AC-23 — testability / build / coverage / 7zz positive (FR-66, FR-24, NFR-09)
# ---------------------------------------------------------------------------
ac23() {
    log_section "AC-23 可测试性与构建（FR-66、NFR-09）"

    if [ ! -d "$ROOT_DIR/Orzip" ]; then
        skip_case "AC-23.1" "swift build" "未找到 $ROOT_DIR/Orzip"
        return
    fi

    case_begin "AC-23.1" "swift build 成功（零错误）"
    run_limited "$LONG_TIMEOUT" "$BASH_BIN" -c 'cd "$1" && swift build 2>&1' _ "$ROOT_DIR/Orzip"
    check_rc 0
    check_out_not_contains 'error:'
    case_end

    case_begin "AC-23.2" "swift test 全部通过"
    run_limited "$LONG_TIMEOUT" "$BASH_BIN" -c 'cd "$1" && swift test 2>&1' _ "$ROOT_DIR/Orzip"
    check_rc 0
    check_out_regex 'Executed [0-9]+ tests?, with 0 failures'
    case_end

    case_begin "AC-23.3" "零第三方 Swift 依赖"
    if grep -q 'url:' "$ROOT_DIR/Orzip/Package.swift"; then
        _case_note_fail "Package.swift 含外部依赖 url"
    fi
    # SwiftPM 即使零依赖也可能创建空的 .build/checkouts；仅非空才算第三方依赖。
    checkout_dir="$ROOT_DIR/Orzip/.build/checkouts"
    if [ -d "$checkout_dir" ] && [ -n "$(ls -A "$checkout_dir" 2>/dev/null)" ]; then
        _case_note_fail ".build/checkouts 非空（存在第三方依赖检出）: $(ls -A "$checkout_dir" | head -3 | tr '\n' ' ')"
    fi
    case_end

    case_begin "AC-23.4" "XCTest 中包含 Fake/可注入 ProcessRunning 的用例"
    hits=$(grep -rl 'ProcessRunning' "$ROOT_DIR/Orzip/Tests" 2>/dev/null | head -5)
    if [ -z "$hits" ]; then
        _case_note_fail "Tests/ 中未找到 ProcessRunning 注入用例"
    fi
    fake_hits=$(grep -rliE 'fake.*process|stub.*process|mock.*process|RecordingProcess|FakeProcess' "$ROOT_DIR/Orzip/Tests" 2>/dev/null | head -5)
    if [ -z "$fake_hits" ]; then
        _case_note_fail "Tests/ 中未找到 fake/stub ProcessRunning 实现"
    fi
    case_end

    if [ "$WITH_COVERAGE" = "1" ]; then
        case_begin "AC-23.5" "核心模块行覆盖率 ≥ 80%（P1）"
        run_limited "$LONG_TIMEOUT" "$BASH_BIN" -c 'cd "$1" && swift test --enable-code-coverage 2>&1' _ "$ROOT_DIR/Orzip"
        check_rc 0
        # 注意：.build/debug 是符号链接，find 不能以其为起点；统一从真实 .build 目录查找。
        prof=$(find "$ROOT_DIR/Orzip/.build" -name 'default.profdata' -print -quit 2>/dev/null)
        bin=$(find "$ROOT_DIR/Orzip/.build" -type f -path '*.xctest/Contents/MacOS/*' -print -quit 2>/dev/null)
        if [ -z "${prof:-}" ] || [ -z "${bin:-}" ]; then
            skip_case "AC-23.5" "覆盖率" "未找到 profdata 或测试二进制（llvm-cov 不可用）"
        else
            run_limited 120 xcrun llvm-cov report "$bin" -instr-profile="$prof" \
                '--ignore-filename-regex=\.build|Tests|main\.swift'
            if [ "$LAST_RC" -ne 0 ]; then
                _case_note_fail "llvm-cov report 失败（见 $LAST_ERR）"
            else
                # llvm-cov report 的 TOTAL 列（BSD awk 处理）：$8=行总数, $9=未覆盖行, $10=行覆盖率
                read -r kit_cov kit_total kit_pct <<EOF
$(awk '/^TOTAL/ { total = $8; missed = $9; pct = $10; gsub("%", "", pct); printf "%d %d %.1f", total - missed, total, pct }' "$LAST_OUT")
EOF
                log "    核心代码行覆盖: ${kit_cov}/${kit_total} = ${kit_pct}%"
                awk -v p="$kit_pct" 'BEGIN { exit (p >= 80 ? 0 : 1) }' \
                    || _case_note_fail "核心模块行覆盖率 ${kit_pct}% < 80%"
            fi
            # 每文件明细留档
            cp "$LAST_OUT" "$CURRENT_CASE_DIR/coverage-report.txt" 2>/dev/null || true
        fi
        case_end
    else
        skip_case "AC-23.5" "核心模块覆盖率" "--no-coverage"
    fi

    skip_case "AC-23.6" "7zz 正向路径（7z/rar）" "本机未安装 7zz（R-01）"
}

# ---------------------------------------------------------------------------
# AC-24 — partial failure codes / engine mapping (FR-36, FR-38, FR-62, P1)
# ---------------------------------------------------------------------------
ac24() {
    log_section "AC-24 部分失败退出码与引擎映射（FR-36/38/62，P1）"

    if [ "$IS_ROOT" = "1" ]; then
        skip_case "AC-24.1" "部分发布失败 → 退出 9" "以 root 执行，0555 无法模拟写失败"
        skip_case "AC-24.2" "全部失败 → 退出 7" "以 root 执行"
        return
    fi

    case_begin "AC-24.1" "部分条目发布失败 → 退出 9，摘要 failed=1"
    "$PYTHON" - <<'PY'
import zipfile
with zipfile.ZipFile('f2.zip', 'w') as z:
    z.writestr('ro/a.txt', 'a')
    z.writestr('ok.txt', 'ok')
PY
    mkdir -p dest/ro
    chmod 0555 dest/ro
    run_orzip extract f2.zip -o dest --conflict overwrite
    check_rc 9
    check_summary 'extracted=1 skipped=0 renamed=0 failed=1'
    check_file_content 'dest/ok.txt' 'ok'
    check_file_absent 'dest/ro/a.txt'
    check_err_contains 'ro/a.txt'
    chmod -R u+rwX dest
    case_end

    case_begin "AC-24.2" "一个都没成功 → 退出 7（FR-38）"
    "$PYTHON" - <<'PY'
import zipfile
with zipfile.ZipFile('f2b.zip', 'w') as z:
    z.writestr('a.txt', 'a')
PY
    mkdir -p dest2
    chmod 0555 dest2
    run_orzip extract f2b.zip -o dest2 --conflict overwrite
    check_rc 7
    chmod -R u+rwX dest2
    case_end
}

# ---------------------------------------------------------------------------
# AC-25 — search (FR-50, FR-51)
# ---------------------------------------------------------------------------
ac25() {
    log_section "AC-25 搜索（FR-50/51）"

    case_begin "AC-25.1" "search f.zip a → 输出 a.txt（无大小/时间列）"
    fx_mixed_zip
    run_orzip search f25.zip a
    check_rc 0
    check_out_contains 'a.txt'
    check_no_tabs "$LAST_OUT" "search 输出不应含 TAB"
    case_end

    case_begin "AC-25.2" "大小写不敏感：search A 与 search a 输出一致"
    fx_mixed_zip
    run_orzip search f25.zip a
    cp "$LAST_OUT" lower.txt
    run_orzip search f25.zip A
    check_rc 0
    if cmp -s lower.txt "$LAST_OUT"; then :; else _case_note_fail "大小写不敏感输出不一致"; fi
    case_end

    case_begin "AC-25.3" "无匹配 → 退出 0 且 stdout 为空"
    fx_mixed_zip
    run_orzip search f25.zip zzz
    check_rc 0
    check_out_empty
    case_end

    case_begin "AC-25.4" "空查询串 → 退出 2"
    fx_mixed_zip
    run_orzip search f25.zip ''
    check_rc 2
    check_err_regex '^orzip: error\[2\] '
    case_end

    case_begin "AC-25.5" "tar.gz 中文查询 → 输出 src/中文.txt"
    mkdir -p src
    printf 'x' > 'src/中文.txt'
    "$TAR_BIN" -czf f.tgz src
    run_orzip search f.tgz '中文'
    check_rc 0
    check_out_contains 'src/中文.txt'
    case_end

    case_begin "AC-25.6" "仅按 basename 匹配（目录分量不参与）"
    fx_mixed_zip
    run_orzip search f25.zip d
    check_rc 0
    if [ -s "$LAST_OUT" ]; then _case_note_fail "目录分量 d 不应匹配 d/b.txt（basename=b.txt）"; fi
    case_end

    case_begin "AC-25.7" "保持归档内顺序"
    fx_mixed_zip
    run_orzip search f25.zip t
    check_rc 0
    expected=$(printf 'a.txt\nd/b.txt\n中文.txt\n')
    actual=$(cat "$LAST_OUT")
    check_eq "$actual" "$expected" "搜索结果顺序"
    case_end
}

# ---------------------------------------------------------------------------
# Extras — additional P0 hardening cases (FR-20/21/33/38/60/62 etc.)
# ---------------------------------------------------------------------------
extras() {
    log_section "EX 额外安全/健壮性用例"

    case_begin "EX-01" "TSV 转义: TAB/反斜杠/换行/引号 → 一物理行一条并告警（FR-20）"
    fx_weird_zip
    run_orzip list weird.zip
    check_rc 0
    check_out_line_count 4
    check_tsv_3cols
    check_out_contains 'tab\tname.txt'
    check_out_contains 'back\\slash.txt'
    check_out_contains 'new\nline.txt'
    check_out_contains 'quote"name.txt'
    check_err_regex 'escaped'
    case_end

    case_begin "EX-02" "空 zip/tar: list 输出空、退出 0；extract 摘要全 0（FR-20/FR-36）"
    fx_empty_zip
    run_orzip list empty.zip
    check_rc 0
    check_out_empty
    run_orzip extract empty.zip -o oe
    check_rc 0
    check_summary 'extracted=0 skipped=0 renamed=0 failed=0'
    check_dir_empty oe "空归档 extract 目标应为空"
    fx_empty_tar
    run_orzip list empty.tar
    check_rc 0
    check_out_empty
    run_orzip extract empty.tar -o oe2
    check_rc 0
    check_summary 'extracted=0 skipped=0 renamed=0 failed=0'
    case_end

    case_begin "EX-03" "list 保持归档内顺序（不排序）"
    "$PYTHON" - <<'PY'
import zipfile
with zipfile.ZipFile('order.zip', 'w') as z:
    z.writestr('z.txt', 'z')
    z.writestr('a.txt', 'a')
    z.writestr('m.txt', 'm')
PY
    run_orzip list order.zip
    check_rc 0
    actual=$(cut -f1 "$LAST_OUT" | tr '\n' ' ')
    check_eq "$actual" 'z.txt a.txt m.txt ' "条目顺序"
    case_end

    case_begin "EX-04" "损坏/截断归档 → 退出 4（FR-62）"
    fx_corrupt_zip
    run_orzip extract corrupt.zip -o oc
    check_rc 4
    fx_truncated_zip
    run_orzip list trunc.zip
    check_rc 4
    run_orzip extract trunc.zip -o ot
    check_rc 4
    case_end

    case_begin "EX-05" "缺失/目录/不可读归档与目标为文件 → 退出 7（§6）"
    run_orzip list nope.zip
    check_rc 7
    mkdir -p archivdir
    run_orzip list archivdir
    check_rc 7
    fx_basic_zip
    chmod 000 f.zip
    run_orzip list f.zip
    check_rc 7
    chmod 644 f.zip
    printf 'notdir' > destfile
    run_orzip extract f.zip -o destfile
    check_rc 7
    case_end

    case_begin "EX-06" "参数用法错误矩阵 → 退出 2（FR-01）"
    fx_basic_zip
    mkdir -p src
    printf 'x' > src/a.txt
    run_orzip extract f.zip
    check_rc 2
    run_orzip extract f.zip -o
    check_rc 2
    run_orzip extract f.zip -o out --conflict bogus
    check_rc 2
    run_orzip create out.zip
    check_rc 2
    run_orzip create out.rar src
    check_rc 3
    run_orzip search f.zip
    check_rc 2
    run_orzip list f.zip --bogus
    check_rc 2
    run_orzip list f.zip extra.zip
    check_rc 2
    run_orzip create o.zip src --level 99
    check_rc 2
    run_orzip extract f.zip -o out --password
    check_rc 2
    case_end

    case_begin "EX-07" "tar.bz2 / tar.xz / 普通 tar 全链路（P1）"
    mkdir -p src
    printf 'hello' > src/a.txt
    "$BASH_BIN" -c 'cd . && tar -cjf a.tar.bz2 src && tar -cJf a.tar.xz src && tar -cf a.tar src'
    for archive in a.tar a.tar.bz2 a.tar.xz; do
        run_orzip list "$archive"
        check_rc 0
        check_out_contains 'src/a.txt'
        run_orzip extract "$archive" -o "out-$archive"
        check_rc 0
        check_file_content "out-$archive/src/a.txt" 'hello'
    done
    case_end

    case_begin "EX-08" "tar mtime: ISO8601 UTC、秒补 00（R-04）"
    fx_known_mtime_tar
    run_orzip list mtime.tar
    check_rc 0
    check_tsv_3cols
    check_out_regex '^m\.txt\t1\t2020-01-02T00:00:00Z$' # R-04: year-style tar time → 00:00:00, 秒补 00
    case_end

    case_begin "EX-09" "zip64 / 超 65535 条目 list（FR-21 健壮性）"
    fx_many_entries_zip 70000
    run_limited 180 "$ORZIP" list many.zip
    check_rc 0
    check_out_line_count 70000
    case_end

    case_begin "EX-10" "加密 DMG → 退出 5（不支持加密镜像；条件用例）"
    if [ "$HAVE_HDIUTIL" != "1" ]; then
        skip_case "EX-10" "加密 DMG" "hdiutil 不可用"
    else
        fx_encrypted_dmg
        if [ "$HAVE_ENC_DMG" != "1" ]; then
            skip_case "EX-10" "加密 DMG" "hdiutil 加密镜像创建失败"
        else
            run_orzip list enc.dmg
            check_rc 5
            check_err_regex '[Pp]assword|encrypt'
        fi
    fi
    case_end

    case_begin "EX-11" "提取目标已存在为文件 → 退出 7；目标父目录不可写 → 7"
    fx_basic_zip
    printf 'x' > destfile
    run_orzip extract f.zip -o destfile
    check_rc 7
    case_end
}

# ---------------------------------------------------------------------------
# Summary and dispatch
# ---------------------------------------------------------------------------
acceptance_summary() {
    local total=$((PASS_COUNT + FAIL_COUNT + SKIP_COUNT))
    log ""
    log "-------------------------------------------------------------"
    log "PASS=$PASS_COUNT  FAIL=$FAIL_COUNT  SKIP=$SKIP_COUNT  TOTAL=$total"
    if [ -n "$FAILED_CASES" ]; then log "FAILED:$FAILED_CASES"; fi
    if [ -n "$SKIPPED_CASES" ]; then log "SKIPPED:$SKIPPED_CASES"; fi
    if [ "$KEEP_ARTIFACTS" = "1" ]; then
        log "Artifacts: $ACCEPTANCE_ROOT"
    else
        log "Artifacts: removed（--keep 可保留）"
    fi
    log "-------------------------------------------------------------"
    [ "$FAIL_COUNT" -eq 0 ]
}

if [ "$FIXTURES_ONLY" = "1" ]; then
    init_env fixtures-only
    if fixture_selftest; then
        exit 0
    fi
    exit 1
fi

init_env normal
require_orzip

case "$ONLY" in
    "")     ac01; ac02; ac03; ac04; ac05; ac06; ac07; ac08; ac09; ac10;
            ac11; ac12; ac13; ac14; ac15; ac16; ac17; ac18; ac19; ac20;
            ac21; ac22; ac23; ac24; ac25; extras ;;
    AC-01)  ac01 ;;
    AC-02)  ac02 ;;
    AC-03)  ac03 ;;
    AC-04)  ac04 ;;
    AC-05)  ac05 ;;
    AC-06)  ac06 ;;
    AC-07)  ac07 ;;
    AC-08)  ac08 ;;
    AC-09)  ac09 ;;
    AC-10)  ac10 ;;
    AC-11)  ac11 ;;
    AC-12)  ac12 ;;
    AC-13)  ac13 ;;
    AC-14)  ac14 ;;
    AC-15)  ac15 ;;
    AC-16)  ac16 ;;
    AC-17)  ac17 ;;
    AC-18)  ac18 ;;
    AC-19)  ac19 ;;
    AC-20)  ac20 ;;
    AC-21)  ac21 ;;
    AC-22)  ac22 ;;
    AC-23)  ac23 ;;
    AC-24)  ac24 ;;
    AC-25)  ac25 ;;
    EX)     extras ;;
    *)      echo "unknown --only group: $ONLY（支持 AC-01..AC-25、EX）" >&2; exit 2 ;;
esac

acceptance_summary
