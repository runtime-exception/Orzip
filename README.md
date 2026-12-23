<p align="center">
  <img src="packaging/Resources/BrandIcon.png" width="104" alt="Orzip 图标">
</p>

<h1 align="center">Orzip</h1>
<p align="center"><strong>文件归档，轻松有序</strong></p>
<p align="center">macOS 14+ · Apple Silicon · Swift · Apache-2.0</p>

Orzip 是一款原生 macOS 压缩工具。拖入压缩包就能浏览目录，选中文件后按空格预览，也可以直接把需要的文件拖到 Finder。打开含有应用的磁盘映像时，Orzip 会把安装入口放在窗口中央。

<p align="center">
  <a href="https://github.com/runtime-exception/Orzip/releases">查看发布版本</a> ·
  <a href="Orzip/README.md">命令行参考</a> ·
  <a href="docs/packaging.md">构建与发布</a> ·
  <a href="https://github.com/runtime-exception/Orzip/issues">反馈问题</a>
</p>

![Orzip 打开 DMG 后，应用图标与 Applications 文件夹并排显示](docs/images/install.png)

## 快速上手

从 [Releases](https://github.com/runtime-exception/Orzip/releases) 选择适合 Apple Silicon 的 DMG，打开后将 Orzip 拖入「应用程序」。也可以下载 ZIP，解压后移动 Orzip.app。命令行工具提供独立的 PKG。

当前打包脚本使用本地 ad-hoc 签名，应用未经 Apple 公证，独立 PKG 未签名。请确认下载来源，并使用同一版本的 `SHA256SUMS` 核对文件。

- **浏览与预览**　将压缩包拖进窗口，在图标和列表视图间切换。按空格用 Quick Look 预览选中的文件。
- **按需解压**　将所选文件拖到 Finder，或使用「全部解压」选择目标目录。
- **安装应用**　将应用拖到 Applications，或点击「安装应用」。遇到同名应用时可以对比版本和构建号，取消安装后仍留在 Orzip。安装完成后可选择保留安装包或将其移到废纸篓。
- **创建 ZIP**　点击「创建压缩包」选择文件，也可以从 Finder 拖入文件夹。

| 深色模式下的列表视图 | 解压安装包 | 安装完成 |
| :---: | :---: | :---: |
| [![文件列表与选中状态](docs/images/list-dark.png)](docs/images/list-dark.png) | [![解压进度与取消按钮](docs/images/unpack.png)](docs/images/unpack.png) | [![安装完成后可以打开应用](docs/images/installed.png)](docs/images/installed.png) |

## 格式支持

| 格式 | 浏览 / 解压 | 创建 | 依赖说明 |
| --- | --- | --- | --- |
| ZIP | 支持 | 支持 | 使用系统工具。GUI 创建 ZIP，CLI 另支持压缩等级、ZipCrypto 密码、分卷创建 |
| TAR / TAR.GZ / TAR.BZ2 / TAR.XZ | 支持 | CLI 可创建 TAR.GZ / TGZ | 使用系统 `tar` |
| GZ / BZ2 单文件流 | 支持 | — | 使用系统 `gzip` / `bzip2` |
| DMG / ISO | 支持 | — | 使用系统 `hdiutil` 只读挂载。DMG 可识别应用包并安装 |
| 7Z / RAR / XZ 单文件流 | 支持 | — | 0.3.4 起发行包内置 `7zz`。从源码直接运行时可自行提供 |

`7zz` 的查找顺序为 CLI 参数 `--7zz`、环境变量 `ORZIP_7ZZ`、包内引擎、进程 `PATH` 和常见 Homebrew 目录。发行包不依赖 Finder 继承终端的 PATH。ZIP 分卷支持创建与列举，当前不支持多卷解压。AES ZIP、7z 创建和归档内容编辑尚未实现。

## 命令行

CLI 可通过独立的 PKG 安装到 `/usr/local/bin/orzip`，也可以直接使用应用中内置的 CLI：

```bash
/Applications/Orzip.app/Contents/Resources/orzip --version
```

安装独立 CLI 后：

```bash
orzip list archive.zip
orzip search archive.zip readme
orzip extract archive.zip -o output
orzip create backup.zip ./Documents
orzip create backup.tar.gz ./Documents
```

CLI 默认对同名文件重命名，可用 `--conflict overwrite` 或 `--conflict skip` 指定其他策略。CLI 的 `extract -o` 直接使用指定输出目录，与 GUI 默认创建同名文件夹的行为不同。更多选项见 [CLI 参考](Orzip/README.md)。

## 从源码构建

构建图形界面或运行完整测试需要 Xcode 26 或更高版本（macOS SDK 26+）。应用仍支持 macOS 14 及以上版本。进入项目根目录运行以下命令。

```bash
swift build --package-path Orzip
swift test --package-path Orzip
swift run --package-path Orzip OrzipGUI
```

本地打包可运行 `VERSION=0.3.13 ./packaging/build-app.sh`。脚本会重建指定版本的输出目录，请先保存需要保留的同版本产物。

在 [GitHub Actions](https://github.com/runtime-exception/Orzip/actions/workflows/release.yml) 中手动输入版本号可生成下载包。推送 `vX.Y.Z` 标签会在测试和校验通过后创建 GitHub Release。详见[打包说明](docs/packaging.md)。

## 文件处理与安全

文件在本机处理。解压时，Orzip 先在临时目录检查路径、符号链接和特殊文件，再将内容写入目标位置。这些检查不能判断应用是否含有恶意代码，请只安装来源可信的应用。

## 参与贡献

欢迎[提交问题](https://github.com/runtime-exception/Orzip/issues)。请提供 macOS 和 Orzip 版本、文件格式、操作步骤及预期结果，上传示例前请移除私人信息。

## 许可证

原创代码与文档采用 [Apache License 2.0](LICENSE)。内置的 7-Zip 保留其原始许可条款，详见 [NOTICE](NOTICE) 和 [7-Zip 来源与许可证](packaging/ThirdParty/7zip/ORIGIN.md)。
