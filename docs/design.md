# SnapID 整体设计

SnapID 是一款专为摄影师打造的 **macOS 原生 RAW 选片与照片整理工具**。它聚焦拍摄后、精修前的初步选片环节，针对 Lightroom Classic（LrC）在这一阶段的渲染卡顿和界面体验，以快速打开 RAW、流畅的原生手势和全键盘操作，帮助摄影师从大量照片中筛出值得精修的作品，再交给 LrC 完成后期。

## 一、产品概要

- **RAW 快速打开**。优先提取 RAW 内嵌的全尺寸 JPEG 预览，避开 RAW 像素全解码。后台提前准备相邻照片，减少连续翻片时的等待。
- **原生浏览与查焦**。采用 macOS 原生毛玻璃界面和支持 120 Hz ProMotion 的照片画布。支持双指捏合缩放、平移、按住空格临时切换至 100% 查看焦点，以及双图联动对比。
- **键盘选片**。使用方向键翻片、`1–5` 打星、`P` 标记保留、`X` 标记剔除。开启自动前进（Auto-advance）后，完成评分或标记即可继续查看下一张。
- **无损衔接 Lightroom Classic**。通过同名 `.xmp` 旁路文件保存选片结果，原始 RAW 保持不变。对接目标是在导入 LrC 时读取星级与标签，保留和剔除标记的兼容行为需单独验证。
- **技术架构**。SwiftUI 和 AppKit／Metal 负责原生界面与画布，Rust 负责文件扫描、缓存调度和 XMP 读写，ImageIO 和 CoreGraphics 负责系统侧图像处理。
- **工程与商业模式**。计划使用 GitHub 私有仓库 `snap-id`。软件采用买断制，一次付费永久使用所购版本，包含一年免费功能更新。

## 二、系统架构

```mermaid
flowchart TB
    subgraph App["SnapID · macOS 应用进程"]
        direction TB

        subgraph UI["界面与交互"]
            Shell["SwiftUI<br/>文件夹树、缩略图轨道、评分栏、设置"]
            Canvas["AppKit / Metal<br/>照片画布、缩放与平移、双图联动"]
            Keys["应用内快捷键<br/>方向键、1–5、P/X、空格"]
        end

        Bridge["UniFFI / C-ABI<br/>传递指令与预览内存引用"]

        subgraph Core["Rust 后台引擎"]
            Scanner["文件扫描<br/>Walkdir / Rayon、基础 EXIF"]
            Cache["预加载与 LRU 缓存<br/>相邻预览、内存上限"]
            XMP["XMP 读写<br/>quick-xml、后台持久化"]
        end

        subgraph System["macOS 系统与本地存储"]
            ImageIO["ImageIO / CoreGraphics<br/>内嵌 JPEG 预览处理"]
            RAW["本地 SSD / SD 卡<br/>ARW、CR3、NEF 等 RAW 文件"]
            Sidecar["同名 .xmp 旁路文件"]
        end

        Shell --> Bridge
        Keys --> Bridge
        Bridge --> Canvas
        Bridge --> Scanner
        Bridge <--> Cache
        Bridge --> XMP
        Scanner --> RAW
        Cache --> ImageIO
        ImageIO --> RAW
        XMP <--> Sidecar
    end
```

### 界面与交互

SwiftUI 提供文件夹树、缩略图轨道、毛玻璃悬浮评分栏和设置面板。AppKit／Metal 画布负责照片渲染、手势缩放和平移，以及并排照片的联动查看。应用内快捷键将翻片、评分和标记动作交给后台引擎。

Swift 与 Rust 通过 UniFFI 或 C-ABI 桥接。预览数据通过指针或内存引用交接，目标是避免跨语言复制大块像素数据。

### Rust 后台引擎

- **文件扫描**。使用 Walkdir 遍历目录，使用 Rayon 并发处理文件，并读取基础 EXIF 信息。
- **预加载与缓存**。以当前索引 `N` 为中心，预加载窗口覆盖约 `N-1` 至 `N+5`。LRU（最近最少使用）缓存按内存上限淘汰预览。
- **XMP 读写**。使用 quick-xml 读写同名旁路文件，将评分与标记的持久化移到后台。

后台引擎可在后续扩展感知哈希去重和模糊检测。

### macOS 系统与本地存储

从本地 SSD 或 SD 卡读取 RAW 文件，例如 `.ARW`、`.CR3` 和 `.NEF`。预览路径由 ImageIO 和 CoreGraphics 优先处理 RAW 内嵌 JPEG，并利用 Apple Silicon 的图像处理能力。初步性能目标是预览提取耗时约 **1–3 ms**，具体结果需结合机型、RAW 格式和存储介质实测。

## 三、核心数据流

1. **切换照片**。摄影师按下右方向键后，Swift 将更新后的索引 `N` 传给 Rust。
2. **命中缓存并上屏**。如果第 `N` 张照片的预览已就绪，Rust 透过桥接层将预览内存引用交给 Swift，由 AppKit／Metal 画布显示。目标是在支持 120 Hz 的屏幕上尽量在一个刷新周期内完成显示，单帧预算约 **8.3 ms**。
3. **后台预加载**。Rust 优先并发准备 `N+1` 至 `N+3` 的预览，通过 ImageIO 处理内嵌 JPEG，再写入 LRU 缓存。滑出预加载窗口的旧预览可按访问情况和内存预算淘汰。
4. **保存评分与标记**。摄影师按下 `5` 时，界面立即显示五星，Rust 在后台更新对应的 `.xmp` 文件。若启用了自动前进，界面可在后台写入期间切换至下一张。
