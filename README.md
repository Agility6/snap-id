SnapID — 为摄影师打造的 macOS 原生极速 RAW 选片工具。

SnapID 专注于拍摄完成后的第一轮照片筛选。直接打开原片文件夹，通过相机内嵌预览、多分辨率解码和方向感知预加载，让摄影师流畅浏览数千张 RAW 照片。

摄影师可以通过键盘快速翻片、按住空格检查像素级焦点，并通过星级、保留与剔除标记完成选片。选片结果将通过标准 XMP 旁路文件交接给 Lightroom Classic，保持 RAW 原片及已有修图数据的完整性。

Shoot more. Cull faster. Edit less.

## 构建 macOS 版

需要 macOS 14 或更高版本、Swift 6 工具链和 rustup。`rust-toolchain.toml` 固定 Rust 版本。使用项目构建入口，直接运行 `swift build` 或 `swift test` 不会编译和链接 Rust 静态库。

```bash
scripts/swift.sh build -c release
scripts/bundle.sh
open build/SnapID.app
```

构建脚本默认使用本机架构。Rust 负责 NEF 扫描与解析、预览调度、缓存策略和 XMP 保存。Swift 负责交互、ImageIO 解码和显示。运行打包后的应用无需安装 Rust。

## 回归验证

```bash
cargo test --manifest-path rust/Cargo.toml --locked
scripts/swift.sh test
scripts/swift.sh test -c release
python3 -I scripts/equivalence.py --window
```

窗口回放需要已构建的 Release 基准工具和 `.app`。脚本在临时目录生成测试照片，执行打分、标记、退出和重读，不接受真实相册作为写入目标。它检查的是窗口事件到界面更新，不是实际显示器延迟。

对照版本和当前版本都支持 `--snapshot` 时，可分别导出同一目录的快照进行比较。快照含文件名，保存在本地。性能对照需准备独立的旧版 `snapid-bench` 和规格中的 877 张 NEF 样本。

```bash
.build/release/snapid-bench "$ALBUM" --snapshot
python3 -I scripts/compare-bench.py "$BASELINE_BENCH" .build/release/snapid-bench "$ALBUM"
```

验收标准见 [Rust 核心引擎迁移规格](docs/rust-core-spec.md)。Lightroom Classic 的旗标互通需要按[验证表](docs/lrc-xmp-compat.md)另行确认。
