# Orzip CLI 与核心库参考

图形界面、安装方法和当前功能请先阅读 [项目 README](../README.md)。

本文聚焦 `orzip` CLI 与 `OrzipKit`，与 GUI 共用归档核心。Swift 包含 `OrzipKit`、`orzip` 和 `OrzipGUI` 三个产品，要求 macOS 14+、Swift 6 工具链，无第三方 Swift 包依赖。

## 构建与测试

```bash
cd Orzip
swift build          # 产物：.build/debug/orzip
swift test           # 运行当前测试；部分用例依赖环境条件
```

`swift test` 覆盖：

- 纯逻辑单元测试：格式识别、路径安全（含恶意样本集）、冲突解决、辅助文件过滤、TSV 格式化、
  引擎退出码映射、密码脱敏、tar `-tvf` 解析、ZIP 中央目录原生解析、`ProcessRunning` 注入的
  fake runner（7zz / gzip / tar / unzip 的 argv 与输出解析）；
- CLI 集成测试：在 XCTest 进程内直接调用 `OrzipCLI.run`，对真实系统工具执行 AC-01…AC-25；
- 进程级测试：调用 `.build/debug/orzip` 验证 stdout/stderr 分离、退出码与 SIGINT 清理
  （若二进制未构建则自动 skip；也可用 `ORZIP_CLI_PATH` 指定）。

可选的 1 GiB 性能门（NFR-06，默认跳过）：

```bash
ORZIP_PERF=1 swift test --filter CLIIntegrationTests/testListPerformanceGate
```

## 用法

```text
usage: orzip <command> [options]

Commands:
  list     List archive entries as TSV: <path>\t<size>\t<mtime>
  extract  Safely extract an archive into a directory
  create   Create a .zip or .tar.gz archive
  search   Search entry basenames inside an archive

Global options (before the command):
      --verbose  Print external tool invocations to stderr (passwords masked)

Top-level options:
  -h, --help     Show this help and exit
      --version  Show the version and exit
```

### list

```bash
orzip list archive.zip                        # TSV: path<TAB>size<TAB>mtime
orzip list archive.7z --password secret       # 7z 头加密需要密码
orzip list archive.rar --7zz /opt/7zz/7zz     # --7zz > ORZIP_7ZZ > PATH 4 > 无
```

- stdout 只输出数据：`<path>\t<size>\t<mtime>`，无表头；目录条目以 `/` 结尾、`size` 为 `-`；
  mtime 为 ISO-8601 UTC `YYYY-MM-DDTHH:MM:SSZ`（未知为 `-`）。
- 条目名中的 `\`、TAB、CR、LF 分别转义为 `\\`、`\t`、`\r`、`\n` 并 stderr 警告，保证一物理行一条。
- ZIP 直接读中央目录（流式、不读数据区，1 GiB zip 列表约 0.05 s / RSS ≈ 9 MB）；
  tar 走 `tar -tvf` 流式解析（gz/bz2/xz 容器均可，无需 7zz）；7z/rar 走 `7zz l -slt -sccUTF-8`；
  dmg/iso 只读挂载后递归枚举，退出前必定 detach。
- 不排序（保持归档内顺序），不截断长名，UTF-8 原样输出。

### extract

```bash
orzip extract archive.zip -o out                       # 默认冲突策略 rename（保留两者）
orzip extract archive.zip -o out --conflict overwrite  # 覆盖
orzip extract archive.zip -o out --conflict skip       # 跳过
orzip extract archive.zip -o out --strip-aux           # 过滤 __MACOSX/.DS_Store 等辅助文件
orzip extract encrypted.zip -o out --password secret
```

- 始终先解压到目标同卷的私有 staging（`.orzip-<uuid>`，0700），校验后按冲突策略发布；
  引擎不会直写目标目录。成功/失败/SIGINT/SIGTERM 都会清理 staging。
- 发布前对**全部条目名**预检：绝对路径（`/`、`C:\`）、`..` 段、NUL、空名、越界符号链接目标、
  硬链接越界、设备节点/FIFO/socket——任一违规**整批拒绝**（exit 6，目标零写入）。
- 解压后再次校验 staging 的符号链接（realpath 必须在 staging 内）、硬链接与特殊文件。
- 成功时 stdout 输出一行摘要：`extracted=<n> skipped=<n> renamed=<n> failed=<n>`；
  有发布的条目失败 → exit 9（部分成功）并逐条 stderr 警告。
- 目标目录已存在时合并；目录冲突始终合并；文件冲突按策略（NFC 规范化比较）。
- 不修改源归档（只读打开）。
- 空归档：`list` 输出空、退出 0；`extract` 输出 `extracted=0 skipped=0 renamed=0 failed=0`、退出 0、
  创建空目标目录（不调用解压工具，避免 `unzip` 对空 ZIP 的告警）。
- 非 UTF-8（如 GBK）ZIP 条目名：`list` 以 U+FFFD 替换非法字节并 stderr 警告（FR-22）。

### create

```bash
orzip create out.zip src                       # 归档内路径：src/...
orzip create out.zip src --level 0             # zip 0 = store
orzip create out.zip src --password secret     # ZipCrypto（zip -P）
orzip create out.zip src --split 1             # 分卷：out.z01, out.z02, …, out.zip（每卷 ≤1 MiB）
orzip create out.tgz src --level 9             # tar.gz（bsdtar --options gzip:compression-level=9）
orzip create out.zip /abs/path/file            # 绝对输入只取 basename
```

- 输出格式由扩展名决定：`.zip` / `.tar.gz` / `.tgz`，其他 → exit 3。
- `--level` 0–9（zip 默认 6；tar.gz 仅 1–9，`0` → exit 2）。
- 归档内路径：相对输入保留相对结构（去前导 `./`），绝对输入只取 basename；
  重复归档内路径警告并保留最后一份。
- 输出已存在 → exit 7（MVP 无 `--force`，Q-05）；输出在输入目录树内 → exit 2；
  输入不存在/不可读 → exit 7。
- 每次创建任务在输出卷上使用独立的私有临时目录。归档写完后以独占重命名发布，最终权限为 `0644`。
  分卷发布前检查全部目标名，发现冲突时保留已有分卷。
- 输入先物化到私有 staging（同卷硬链接，跨卷回退复制），保证归档内路径确定且不读输出自身。

### search

```bash
orzip search archive.zip readme      # 按条目 basename 子串匹配
orzip search archive.tgz 中文
```

- 大小写不敏感（Unicode case folding），只匹配 basename（不含路径/内容），保持归档内顺序。
- 无匹配：stdout 空、exit 0；空查询 → exit 2。
- 复用 list 的流式通道，不解压、不建索引。

## 支持的格式与外部工具

| 格式 | 识别 | list | extract | create | 依赖 |
|---|---|---|---|---|---|
| zip（含 ZipCrypto；分卷只读列举） | 魔数 | ✅ 原生中央目录 | ✅ `unzip`，含 DOS 来源的非 ASCII UTF-8 文件名时使用 `bsdtar` | ✅ `zip -r -y` | `/usr/bin/zip`、`/usr/bin/unzip`、`/usr/bin/zipinfo`、`/usr/bin/tar` |
| tar / tar.gz / tar.bz2 / tar.xz | 魔数 + 扩展名 | ✅ `tar -tvf` | ✅ `tar -xf` | tar.gz 创建 ✅ | `/usr/bin/tar`（bsdtar 3.5.3+） |
| gz / bz2（裸单流） | 魔数 | ✅ 单条目 | ✅ `gzip -dc` / `bzip2 -dc` | — | `/usr/bin/gzip`、`/usr/bin/bzip2` |
| xz（裸单流） | 魔数 | ✅ 单条目 | ✅ `7zz e -so` | — | 外部 `7zz`（系统无 `/usr/bin/xz`） |
| 7z / rar | 魔数 | ✅ `7zz l -slt` | ✅ `7zz x` | — | 外部 `7zz`（`--7zz` / `ORZIP_7ZZ` / PATH） |
| dmg / iso | dmg 尾部 `koly` / iso `CD001` | ✅ `hdiutil` 只读挂载 | ✅ 挂载→复制→发布 | — | `/usr/bin/hdiutil` |

7zz 解析顺序（FR-05）：`--7zz <path>` > 环境变量 `ORZIP_7ZZ` > `PATH` 中的 `7zz` > 无。
缺失时 exit 8，诊断含 `7zz`、`ORZIP_7ZZ`、`--7zz` 与安装提示（不静默降级）。

## 退出码（contract，§6）

| 码 | 名称 | 场景 |
|---|---|---|
| 0 | OK | 成功（含 `--strip-aux` 过滤、skip 冲突、search 无匹配） |
| 1 | INTERNAL | 未分类内部错误（不应出现） |
| 2 | USAGE | 参数/子命令/选项组合/非法 `--level`、`--split`、空 query 等 |
| 3 | UNSUPPORTED_FORMAT | 无法识别格式；不支持的输出扩展名 |
| 4 | CORRUPT_ARCHIVE | 归档损坏、截断、CRC/读取失败、加密头不可读 |
| 5 | PASSWORD | 密码缺失/错误；不支持的加密（如加密 DMG/头加密 7z 无密码） |
| 6 | UNSAFE_PATH | 绝对路径/`..`/越界链接/特殊文件（整批拒绝，目标零写入） |
| 7 | IO_ERROR | 输入不存在/不可读、输出已存在、目标不可写、挂载失败 |
| 8 | TOOL_MISSING | `7zz`/系统工具缺失或不可执行 |
| 9 | PARTIAL | 有成功条目但也有条目发布失败 |

stderr 单行格式：`orzip: error[<code>] <subject>: <message>`（警告为 `orzip: warning: …`）。
stdout 只含数据（TSV / 搜索路径 / 摘要行）。

## 安全模型

1. **只读源归档**：list/extract/search 绝不写源文件；不写源目录临时文件。
2. **staging 隔离**：`extract` 只在目标同卷的 `.orzip-<uuid>`（0700）写入，发布前不碰目标；
   目标在安全违规时不被创建/修改。
3. **条目预检**（全部条目，任一违规整批拒绝）：绝对路径（`/`、`C:\`）、`..` 段、NUL、空名、
   越界符号链接目标、越界硬链接目标、特殊文件。
4. **发布前 staging 校验**：符号链接 `realpath` 必须在 staging 内；硬链接数必须全部落在 staging；
   拒绝设备节点/FIFO/socket。
5. **无 shell**：所有外部调用均为 `Process` + argv 数组（`Sources/OrzipKit/Engines/ProcessRunner.swift`），
   归档条目名/路径永远只作为数据，不经过 `/bin/sh`（AC-22 已测）。
6. **密码**：不进 stdout/stderr/摘要；`--verbose` 输出 argv 时 `-P`/`-p`/`--password`/`--passphrase` 值均替换为 `***`。
   但注意 Info-ZIP 限制：密码仍会出现在 `zip -P`/`unzip -P` 的进程 argv 中（`ps` 可见，NFR-04/R-02）。
   未实现 `--password-stdin`（Q-02，P2）。
7. **临时文件零残留**：正常/失败/SIGINT/SIGTERM 均清理（SIGINT 时先终止子进程再清理，exit 130）。

## 已知限制 / 未覆盖项（诚实声明）

- **7z / rar 正向路径未在本机验证**：环境无 `7zz`（Q-01 不随包分发）。`SevenZipEngine` 的解析、
  argv 构造、密码参数与退出码映射由 fake `ProcessRunning` 单测覆盖；有 7zz 时可直接运行
  `ORZIP_7ZZ=/path/to/7zz swift test` 或手工 `orzip list sample.7z`。AC-23 的“7zz 可用时正向用例”
  列为**受限/未实测**（与 AC-18 的缺工具用例不同，后者已全部通过）。
- **`--split` 的最小分卷体积**：Info-ZIP 3.0 的最小分卷为 **64 KB**（`zip -s 1k` → “minimum split size is 64 KB”），
  且只有归档内容超过分卷体积时才真正产生 `.z01…`。因此：
  - 内容 ≥ 分卷体积：按 `zip -s <MB>m` 正常分卷（AC-19 的 2.5 MB 夹具 → `.z01/.z02/.zip`）；
  - 内容 < 64 KB：Info-ZIP 只产出单个 `.zip`（**无法**生成 `.z01`）。测试报告 AC-21.3 用 459 B 的 `src/`
    断言 `x.z01` 存在，属**客观不可实现**；建议该用例改为断言 `x.zip`，或改用 ≥ 64 KB（更好 ≥ 2 MB）夹具。
- **分卷 zip 的 extract 不支持**：系统 Info-ZIP 6.00 对 multi-part archive 仅有限支持（本机实测
  `unzip -tq split.zip` exit 2）；`list split.zip` 通过原生中央目录解析正常工作（AC-19 只要求 list）。
  分卷 `extract` 返回 exit 4 并提示归档特性不支持；`>4 GB` 分卷未验证（Q-10，P2）。
- **tar mtime 只有分钟精度**：`tar -tvf` 限制，秒固定补 `00`，年份按 `6 个月规则`推断（R-04/Q-09）；
  list 输出格式仍满足 AC。
- **非 UTF-8（GBK）ZIP 条目名**：list 用 U+FFFD 替换非法字节并警告（FR-22），但此类归档的
  extract 可能因文件名不匹配而计入 `failed`；GBK 智能识别为 P2。
- **批内重复条目**：ZIP/tar 允许同一路径出现多次（FR-31“批内重复条目同样适用”）。当前实现会在
  staging 中按引擎行为保留最后一份实体，再按冲突策略发布 N 份（默认 rename：`dup.txt` +
  `dup (1).txt`，退出 0、不误报 PARTIAL）；由于系统 `unzip`/`tar` 解压同名条目时只保留最后一
  份，N 份内容均为最后一份。逐条内容精确恢复为后续增强项。
- **加密 DMG 识别为启发式**：加密 UDIF 镜像连尾部 `koly` 签名也加密，实现以“`.dmg` 但缺少
  `koly` 尾 trailer”判定为加密（exit 5，且避免 hdiutil 弹认证框/阻塞）；极少数非 UDIF 或损坏的
  `.dmg` 也会被归为 5 而非 4/7。
- **ZipCrypto 为唯一 zip 加密**（Q-02）；AES-256 ZIP 创建无法实现；加密 DMG/RAR 报 exit 5。
- **1,231 扩展名矩阵 / `.z01–.z99` 全量分卷识别 / FinderSync / Finder Quick Look 扩展 / 自动更新**
  尚未实现。GUI 与应用内 Quick Look 预览现已提供，见项目根目录 README。
- **`--json` 不做**（Q-08）；Windows 文件名修复、Mac 元数据完整保留、AppleDouble 生成不做；
  `--strip-aux` 仅过滤。
- **FR-38 与 AC-24 的冲突取 AC-24**：只要有条目发布失败即返回 9（并输出摘要）；exit 7 用于
  归档级 I/O 失败（输入不可读、目标不可创建等）。见下节 AC 覆盖说明。
- **ISO/DMG**：部分受限环境（无 GUI/权限/CI）挂载可能失败；`hdiutil` 缺失或挂载失败按 8/7 映射，
  测试中条件跳过（R-08）。加密镜像报 5。
- **x86_64 / 通用二进制**：未验证（P2）。
- 归档条目名含换行时，`tar -tvf`/`7zz` 文本输出无法逐行解析（会告警跳过）；ZIP 原生解析不受影响。

## AC 覆盖表

图例：**Pass** = 已实现并由自动测试/实测覆盖；**Pass(条件)** = 环境满足时通过、否则 skip；
**受限** = 客观缺少工具，无法正向验证。

| AC | 优先级 | 状态 | 验证方式 |
|---|---|---|---|
| AC-01 帮助/版本/用法错误 | P0 | Pass | `CLIIntegrationTests.testHelpVersionAndUsageErrors`、`CLIProcessTests.testHelpAndVersionOnStdoutOnly` |
| AC-02 格式识别（魔数优先/警告/exit 3/8） | P0 | Pass | `testFormatDetectionByMagicAndExtension`、`FormatDetectorTests` |
| AC-03 list zip TSV | P0 | Pass | `testListZipTSV` |
| AC-04 单流 gz/bz2 | P1 | Pass | `testSingleStreamGzipAndBzip2` |
| AC-05 中文/长名/Unicode | P0 | Pass | `testUnicodeAndLongNames`（120 字符长名不截断、重复解压确定性） |
| AC-06 1 GiB list 性能 | P0(门) | Pass(实测) | 手工实测 1 GiB zip：0.05 s、RSS ≈ 9 MB；`ORZIP_PERF=1` 测试门可选 |
| AC-07 基本解压+摘要 | P0 | Pass | `testExtractBasicAndSummary` |
| AC-08 冲突三策略 + NFC + 批内重复 | P0 | Pass | `testConflictOverwriteSkipRename`、`ConflictResolverTests.testNFCNormalizedComparison`、`EdgeCaseTests.testBatchDuplicateEntriesFollowRenamePolicy/OverwritePolicy` |
| AC-09 辅助文件过滤 | P0 | Pass | `testStripAuxiliaryFiles`（无 flag 6 落盘；`--strip-aux` skipped=5） |
| AC-10 路径穿越/绝对路径拒绝 | P0 | Pass | `testUnsafePathsRejectedAsWholeBatch`、`CLIProcessTests.testUnsafeArchiveWritesNothingAndExits6` |
| AC-11 越界符号链接拒绝 | P0 | Pass | `testSymlinkEscapesAreRejected`、`PathSafetyValidatorTests` |
| AC-12 密码（缺失/错误/正确/list） | P0 | Pass | `testPasswordsAndRedaction` |
| AC-13 staging 清理（成功/失败/SIGINT） | P0 | Pass | `testStagingCleanedUpOnSuccessAndFailure`、`CLIProcessTests.testInterruptCleansStagingDirectory`（exit 130、无 `.orzip-*`） |
| AC-14 创建 zip（含符号链接/带目录分量输入） | P0 | Pass | `testCreateZip`、`EdgeCaseTests.testCreateNestedFileInputPreservesRelativeStructure` |
| AC-15 创建 tar.gz + 级别 | P0 | Pass | `testCreateTarGzLevels` |
| AC-16 创建校验与原子性/权限 | P0 | Pass | `testCreateValidationAndAtomicity` |
| AC-17 源归档不被修改 | P0 | Pass | `testSourceArchiveIsNeverModified` |
| AC-18 外部工具缺失 | P0 | Pass | `testMissingSevenZipTool`、`testMissingSevenZipTool` CLI 用例 |
| AC-19 加密/分卷 zip 创建 + verbose 脱敏 | P1 | Pass | `testEncryptedAndSplitCreation` |
| AC-20 DMG/ISO 浏览与导出 | P1 | Pass(条件) | `testDiskImageListAndExtract`（hdiutil 缺失则 skip；实测通过、无残留挂载） |
| AC-21 分卷/加密组合错误 | P1 | **部分** | `testCreateCombinationErrors`：`.tgz --split`/`--split 0` → 2；`--split 1 --level 9` → 0 且生成 `x.zip`。**`x.z01` 依赖内容 ≥ 64 KB**（见下方限制：Info-ZIP 最小分卷 64 KB，测试报告 AC-21.3 的 459 B 夹具无法分卷） |
| AC-22 命令注入安全 | P0 | Pass | `testArchiveNamesAreNeverInterpretedByAShell`、`ProcessRunnerTests.testRunsWithArgvWithoutShell` |
| AC-23 可测试性 + 7zz 正向 | P1 | 部分（受限） | `swift test` 全绿；覆盖率（`swift test --enable-code-coverage` + `llvm-cov`）**行 87.10% / 函数 83.43% / 区域 79.28%**；fake `ProcessRunning` 用例存在；7zz 正向用例因本机无 7zz 未实测 |
| AC-24 部分失败 exit 9 + 引擎映射 | P1 | Pass（非 root） | `testPartialPublishFailureExitCode9`（extracted=1/failed=1 → 9）与 `testAllPublishFailuresExit7`（extracted=0/failed=1 → 7，FR-38）；root 自动 skip；`ExitCodeTests` 覆盖映射表 |
| AC-25 搜索 | P0 | Pass | `testSearch`（zip + tar.gz、大小写不敏感、空查询 exit 2） |

覆盖率实测（`llvm-cov report`，仅 OrzipKit 源码）：**行 87.10%**（3348 行中 432 未覆盖）、
**函数 83.43%**、区域 79.28%；核心纯逻辑模块行覆盖：ConflictResolver 97.8%、AuxiliaryFilter 100%、
EntryFormatter 100%、FormatDetector 94.5%、PathSafetyValidator 96.0%、ExitCode 100%。

## 额外健壮性（对应测试报告 EX 用例矩阵）

| 用例 | 内容 | 状态 |
|---|---|---|
| EX-01 | TSV 转义（TAB/反斜杠/换行/引号名）+ escaped 警告 | Pass（`EdgeCaseTests.testTSVEscapesSpecialEntryNamesAndKeepsOrder`） |
| EX-02 | 空 zip / 空 tar：list 空输出 rc 0；extract rc 0、摘要全 0、目标空 | Pass（`testEmptyZipListAndExtract`、`testEmptyTarListAndExtract`） |
| EX-03 | list 不排序（保持归档内顺序） | Pass（同一用例断言 z.txt 在 a.txt 前） |
| EX-04 | CRC 损坏 extract → 4；截断 list/extract → 4 | Pass（`testCorruptCRCAndTruncatedArchivesMapToCorruptArchive`） |
| EX-05 | 不存在/目录/不可读归档 → 7 | Pass（`testDestinationIsFileAndInputErrors`） |
| EX-06 | 用法矩阵（缺参/缺值/非法 conflict/缺输入/.rar 输出/缺 query/未知选项/多余参数/level 99） | Pass（`testUsageMatrix`） |
| EX-07 | tar / tar.bz2 / tar.xz list+extract | Pass（`testTarBzip2AndTarXz`） |
| EX-08 | tar mtime ISO8601 UTC、秒为 00 | Pass（`testTarMtimeHasUTCISO8601WithZeroSeconds`） |
| EX-09 | 70000 条目 ZIP64 中央目录 list | Pass（`testZip64CentralDirectoryWithManyEntries`） |
| EX-10 | 加密 DMG → 5 | Pass（`testEncryptedDiskImageMapsToPassword`，hdiutil 可用时） |
| EX-11 | 目标已存在为文件 → 7 | Pass（`testDestinationIsFileAndInputErrors`） |
| FR-22 | 非 UTF-8 ZIP 名称 → U+FFFD + 警告 | Pass（`testNonUTF8ZipNamesAreReplacedWithWarning`） |

## 包结构

```text
Orzip/
  Package.swift                    # OrzipKit + orzip + OrzipGUI + XCTest，零第三方 Swift 包依赖
  Sources/OrzipKit/
    CLI/        ExitCode、Diagnostics、ArgumentParser、OrzipCLI（help/version/退出码）
    Core/       ArchiveFormat、FormatDetector、ArchiveEntry、PathSafetyValidator、
                ConflictResolver、AuxiliaryFilter、ExtractionSummary、EntryFormatter
    Engines/    ProcessRunning/ProcessRunner、ToolLocator（含 7zz 解析）、ArchiveEngine 协议、
                ZipEngine（原生中央目录）、TarEngine、SingleStreamEngine、
                SevenZipEngine、DiskImageEngine
    Pipeline/   StagingManager/SignalTrap/CleanupRegistry、ExtractionPipeline（staging→校验→发布）、
                CreationPipeline（输入物化→临时产出→原子 rename）
    Commands/   list/extract/create/search 命令实现
  Sources/orzip/main.swift         # 仅装配：SignalTrap + OrzipCLI + exit
  Tests/OrzipKitTests/             # 核心逻辑、CLI 集成与进程测试
  README.md
```

## 给验收（tester）的注意事项

1. 工作目录与命令：`cd Orzip && swift build && swift test`；验收脚本用
   `ORZIP=$PWD/.build/debug/orzip`，并 `export TZ=UTC LC_ALL=C`。
2. `swift test` 中有 2 个条件跳过：1 GiB 性能门（需 `ORZIP_PERF=1`）与 root 专属设备节点用例；
   另有 DMG/ISO 用例在 `hdiutil` 不可用时 skip（本机可用，实测通过）。
3. 进程级测试需要先 `swift build`（生成 `.build/debug/orzip`）；未构建时该组测试自动 skip，
   可用 `ORZIP_CLI_PATH` 指定其他二进制。
4. `AC-18` 的 7zz 缺失场景请用 `env -u ORZIP_7ZZ PATH=/usr/bin:/bin` 执行，确保 PATH 无 7zz。
5. `AC-19` 的 7zz 正向路径（7z/rar）在本机不可测（无 7zz）；若有 `ORZIP_7ZZ` 可补测
   `orzip list sample.7z`、`orzip extract sample.rar -o o`。
6. `AC-24` 需要非 root 用户（用 `chmod 0555` 制造发布失败）；root 下跳过。
7. `AC-13` 的 SIGINT 用例：对 `orzip extract` 进程发送 `kill -INT`，期望 exit 130 且
   `find "$WORK" -name '.orzip-*'` 为空、目标无半成品文件（进程级测试已覆盖）。
8. 所有诊断都是单行 stderr（`orzip: error[code] subject: message`），stdout 只含数据；
   若脚本只解析 stdout，请以退出码判断失败类别。
9. 本实现按 AC-24 优先处理 FR-38/AC-24 的语义冲突：任一条目发布失败 → exit 9 + 摘要行；
   exit 7 留给归档级 I/O 失败。
