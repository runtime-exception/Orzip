# Orzip 打包与安装

## GitHub Actions

将项目根目录（含 `.github/workflows/release.yml`、`Orzip/`、`packaging/` 及内置 7-Zip 文件）提交到 GitHub 默认分支并启用 Actions。构建任务只读，标签发布任务使用 GitHub 自动提供的令牌，需要仓库策略允许 `contents: write`。无需配置个人令牌。建议限制发布标签的创建和修改权限。

- 手动打包时，在 Actions → Orzip macOS → Run workflow 选择分支，填写三段数字版本号，如 `0.3.13`。默认使用 `macos-26`。如果构建机分配失败，可新建一次运行，选择 `macos-15`，工作流会指定 Xcode 26.3。两个选项都使用 Apple Silicon，均可能受容量限制。运行成功后从 Artifacts 下载。即使手动选择标签也不会发布。
- 标签构建默认使用 `macos-26`。可在仓库 Settings → Secrets and variables → Actions → Variables 中将 `ORZIP_MACOS_RUNNER` 设为 `macos-15` 切换后续标签构建，删除变量即可恢复默认值。手动选择优先。
- 自动发布时，在待发布的提交上执行下列命令。仅推送形如 `v0.3.13` 的标签会触发发布。普通分支推送和预发布后缀不触发。

```bash
git tag v0.3.13
git push origin v0.3.13
```

工作流在 Apple Silicon 上运行 Swift 测试，构建并检查应用签名、应用自检、内置 7-Zip、DMG、ZIP 和 PKG。构建号为 18 加工作流运行编号。发布前再次验证 SHA-256 和标签对应的提交，再创建同名 GitHub Release，附上 DMG、arm64 ZIP、CLI PKG 和 `SHA256SUMS`。已有同名 Release 不会被覆盖。构建或校验失败时不会发布。

在 Apple Silicon Mac 上可复现打包及产物校验。以下命令会重建 `build/release-bundle` 和 `build/release-work`，产物位于 `build/release-work/assets/`，不会上传文件。

```bash
VERSION=0.3.13 BUILD_NUMBER=19 bash packaging/release-artifacts.sh
```

原有本地打包仍可独立运行，DMG 创建失败时会回退到 ZIP。Actions 要求三种包全部成功。

## 安装

打开 DMG，将 Orzip 拖到 Applications。CLI 可单独运行 PKG 安装到 `/usr/local/bin/orzip`，或使用 App 中的 `Contents/Resources/orzip`。

当前包为 **ad-hoc 本地签名、未公证**。其他 Mac 首次启动可能需要在「系统设置 → 隐私与安全性」允许打开。正式分发可自行配置 Developer ID 签名与公证；当前脚本没有这一流程。

## 构建

在项目根目录执行：

```bash
VERSION=0.3.13 ORZIP_DIST_DIR="$PWD/dist/local" \
ORZIP_PACKAGING_DIR="$PWD/build/packaging-local" \
./packaging/build-app.sh
```

脚本会清空指定的 DIST 和 WORK 目录。使用新的专用目录，避免覆盖已有发布包。可用 `VERSION` 指定版本；`ORZIP_BUILD_PATH` 可指定 Swift 构建缓存目录。最低 Swift 工具版本由 `Orzip/Package.swift` 定义为 6.0。

## 校验

```bash
dist/local/Orzip.app/Contents/MacOS/Orzip --self-test
codesign --verify --deep --strict dist/local/Orzip.app
hdiutil verify dist/local/Orzip-0.3.13.dmg
shasum -a 256 dist/local/Orzip-0.3.13.dmg
```
