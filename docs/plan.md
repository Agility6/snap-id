# SnapID MVP 技术方案与任务计划

MVP 的目标是跑通一条选片主循环：打开文件夹，翻片，打星或标记，结果写进 `.xmp`，再导入 Lightroom Classic。本计划按 [design.md](design.md) 的产品目标展开，并根据 2026-12-26 的原型实测修改了三处技术选型。

## 相对 design.md 的改动

| design.md 的设定 | 本计划的做法 | 依据 |
|---|---|---|
| Rust 引擎，经 UniFFI 桥接 | MVP 全部用 Swift，暂不引入 Rust | 实测主要耗时在 ImageIO 解码。Swift 可直接调用 ImageIO，现阶段保留单一工具链，省去跨语言内存管理。 |
| AppKit／Metal 画布 | 用 `CALayer` 显示 `CGImage`，缩放平移改图层变换 | 图层内容由 WindowServer 在 GPU 上合成。只有 PR5 的帧时间测量不达标时才换 Metal。 |
| 预览提取 1–3 ms，翻片一帧内上屏 | 提取确实不到 1 ms，但解码要 28–40 ms。一帧内上屏只在缓存命中时成立，所以预加载是必须的。 | 见下方实测数据 |
| 预加载 `N-1` 到 `N+5` 的全尺寸预览 | 浏览档按窗口选择尺寸，常用 3024 px，约 24 MB。查焦或放大超过浏览图分辨率时，按需解码当前照片的原尺寸 JPEG。 | 全尺寸每张约 97 MB，7 张约 680 MB。实测增加并发数未提升全尺寸解码吞吐。 |

## 实测数据

测量环境：Apple M5 Pro，Nikon Z6III NEF（24MP，每个约 17 MB），本地 SSD，每组 40–60 个文件。脚本在 [`spikes/preview-timing/`](../spikes/preview-timing/)，这些数字是用后缀为 2 和 3 的脚本测出来的。

| 步骤 | p50 | p90 | 说明 |
|---|---|---|---|
| `CGImageSourceCreateThumbnailAtIndex` 读 NEF 内嵌预览 | 124 ms | 143 ms | 解码 40 ms，其余约 85 ms 是 ImageIO RAW 插件的开销（推断，没有做 profile） |
| 自己解析 IFD，定位 SubIFD0 里的 JPEG | 0.13–0.6 ms | 0.7 ms | 冷读和热读都在 1 ms 以内 |
| 读 JPEG 字节（约 0.8–2 MB） | 0.1–0.4 ms | 0.5 ms | |
| 全尺寸 6048×4032 解码 | 39.7 ms | 41.8 ms | 内存 97 MB |
| 1/2 尺寸 3024×2016 解码 | 27.6 ms | 30.5 ms | 内存 24 MB |
| 2560 px 解码 | 45.4 ms | 48.5 ms | 比 3024 还慢。只有 2 的幂次缩放能用 DCT 快速路径（推断） |
| 完整 RAW 去马赛克 | 477 ms | 551 ms | 仅作对比，n=5 |

并发吞吐（96 张，单位为张/秒）：

| 解码尺寸 | 1 个 worker | 2 个 | 4 个 | 8 个 |
|---|---|---|---|---|
| 全尺寸 | 24.6 | 24.6 | 24.7 | 24.7 |
| 1/2 尺寸 | 34.9 | 65.4 | 120.1 | 127.9 |

全尺寸解码完全不随并发数扩展，多半是串行经过硬件 JPEG 解码器（推断）。1/2 尺寸走软件路径，开到 4 个 worker 基本是线性扩展。按住方向键的自动重复大约每秒 30 次，用 4 个 worker 做 1/2 尺寸解码，吞吐有 4 倍余量。

## 技术方案

### 数据模型

先把这些类型定下来，后面的代码都围绕它们写。

```swift
struct PhotoID: Hashable { let rawURL: URL }          // 一张照片的身份就是 RAW 文件路径

struct Photo {
	let id: PhotoID
	let sidecarURL: URL                               // DSC_2059.NEF -> DSC_2059.xmp，与 LrC 一致
	let captureDate: Date?
	let orientation: CGImagePropertyOrientation
}

enum Rating: Int { case none = 0, one, two, three, four, five }
enum Flag { case none, pick, reject }
struct Cull: Equatable { var rating: Rating; var flag: Flag }   // 唯一需要持久化的选片状态

enum PreviewTier { case browse, full }                // browse = 2 的幂次缩放后不小于屏幕尺寸；full = 原尺寸

struct Session {                                      // 由 reducer 驱动，界面只读
	let folder: URL
	let photos: [Photo]                               // 按拍摄时间排序，再按文件名排序
	var cursor: Int?                                  // 空目录没有当前照片
	var culls: [PhotoID: Cull]
	var autoAdvance: Bool
}
```

`Rating` 和 `Flag` 用枚举，`6 星` 或“既保留又剔除”这种状态根本写不出来。键盘事件经一个纯函数 `reduce(Session, Action) -> (Session, [Effect])` 处理。`Effect` 只有两种，`.prefetch(around:)` 和 `.persist(PhotoID, Cull)`，由外层执行。这样选片逻辑不依赖 UI 就能测试。

### 预览管线

1. `PreviewLocator` 在前 512 KiB 中遍历 TIFF 目录，按 `0x201` 和 `0x202` 定位候选区间。`PreviewReader` 读取并选择像素面积最大的可用 JPEG。扫描器复用 TIFF 解析器，只读前 64 KiB 的日期和方向。暂未实现其他 RAW 格式或系统回退。
2. `PreviewCache` 是一个 actor，以 `(PhotoID, PreviewTier)` 为键，按字节预算做 LRU 淘汰，默认预算 512 MB。预加载窗口跟随翻片方向，向前 5 张，向后 1 张。光标离开窗口后，取消还没开始的解码任务。
3. 解码用 `CGImageSourceCreateThumbnailAtIndex(maxPixelSize:)`，并设 `ShouldCacheImmediately`，保证拿到的 `CGImage` 已经是解码好的位图。

### 渲染

`PhotoCanvasView` 包装 AppKit 画布，`CanvasViewport` 计算图层尺寸、中心和 EXIF 变换。按住空格时先就地放大 `browse` 档，再从原尺寸 JPEG 中截取可见区域及四周的拖动余量提交给图层。缩略图条从最小可用的内嵌预览生成缩略图。

### XMP 写入

你现有的 `.xmp` 是 LrC 写的，例如 `DSC_2059.xmp` 有 12 KB，里面除了 `xmp:Rating`，还有完整的 `crs:`／`crd:` 修图参数。写入规则如下：

- 用 macOS 自带的 Expat 按 XML 命名空间定位原文件中的字节范围。只修改星级 `xmp:Rating` 或旗标 `xmpDM:pick`、`xmpDM:good`，以及新增字段所需的命名空间。保留颜色标签、修图参数和其余字节。无旁路文件时才生成最小 XMP。
- `SaveQueue` 在队列启动时等待 60 ms 合并快速连续操作。同一时刻只执行一次后台写入。切换目录和正常退出前等待队列清空；失败时保留待保存的值，允许重试或明确放弃。
- 写前重读文件。目标值相同则不写；选片状态与预期不符则报冲突。修改同目录的独立临时文件，同步后再次比对原文件，再用 `renamex_np` 原子替换。新建文件禁止覆盖。检查与替换之间仍有竞争窗口，避免让其他软件同时写同一 XMP。
- `Rating=-1`、重复或冲突字段、损坏 XML、只读包、非 UTF-8/ASCII 编码、超出 8 MiB 的文件和符号链接不做自动转换。不能安全写入时保留原文件。

### 工程

- 本机只有 Command Line Tools，没有 Xcode。实测 SwiftPM 能编译 SwiftUI 可执行文件，`swift test`（Swift Testing）也能跑。MVP 用 SwiftPM，加一个 `scripts/bundle.sh` 组装 `SnapID.app` 并做 ad-hoc 签名。
- 两个 target：`SnapIDCore` 是纯逻辑，不依赖 AppKit，`SnapID` 是 App 外壳。
- 单元测试用代码合成的小 TIFF 和 XMP 夹具。真实 NEF 的集成测试读环境变量 `SNAPID_FIXTURES`，未设置时跳过，NEF 文件不进仓库。

## PR 列表与依赖

按落地顺序排列：

| PR | 内容 | 依赖 | 需要你评审后才能合并 |
|---|---|---|---|
| PR0 | 验证 LrC 对 XMP 字段的读取行为（只做实验，不合并代码） | 无 | 是，由你在 LrC 里操作 |
| PR1 | 工程骨架：SwiftPM、`bundle.sh`、CI | 无 | 否 |
| PR2 | `PreviewLocator` 和 `snapid-bench` | PR1 | 否 |
| PR3 | 扫描文件夹、`Session` 模型和 reducer、读取 XMP | PR2 | 否 |
| PR4 | `PreviewCache`：解码、LRU、预加载 | PR2 | 否 |
| PR5 | 看图窗口：画布、方向键翻片、缩略图条 | PR3、PR4 | 是 |
| PR6 | 选片按键与 XMP 写入 | PR5、PR0 | 是 |
| PR7 | 缩放、平移、按住空格看 100% | PR5 | 是 |

```mermaid
flowchart LR
	PR0 --> PR6
	PR1 --> PR2 --> PR4 --> PR5
	PR2 --> PR3 --> PR5
	PR5 --> PR6
	PR5 --> PR7
```

PR0 和 PR1 都从主干开始，可以并行。PR2 与 PR3 可并行开发。PR3 复用 PR2 的 TIFF 解析器，合并时 PR2 在前。PR5 后先做 PR7。PR6 还依赖 PR0，接入 `BrowserWindow` 的选片按键时需要保留已有的空格查焦和 `⌘0` 快捷键。

## PR0：验证 LrC 对 XMP 字段的读取行为

design.md 写明保留和剔除标记的兼容性需要单独验证。PR6 写入哪些字段取决于这里的结论，所以这项实验排在最前面。

- [x] 依赖：无
- [x] 编写[测试步骤和记录表](lrc-xmp-compat.md)，生成并解析校验首次导入和重新读取所需的两组 XMP 模板。
- [ ] 准备 6 张不同 NEF 的副本，在临时 LrC 目录库中测试，不改动原片和现有目录库。
- [ ] 预期结果：一张表，列出 LrC 在“导入”和“从文件读取元数据”两种场景下分别识别了哪些字段
- [ ] 实测验证：在 LrC 网格视图里截图，每张照片显示的星级、旗标、颜色标签和表格一致
- [ ] 结论：在本机确认 `xmpDM:pick` 和 `xmpDM:good` 的读写行为。未确认前不把 `xmp:Rating="-1"` 或颜色标签用作旗标。

## PR1：工程骨架

- [x] 依赖：无
- [x] 工程文件：`Package.swift`、`Sources/SnapIDCore/`、`Sources/SnapID/`、`Tests/SnapIDCoreTests/`、`scripts/bundle.sh`、`.github/workflows/ci.yml`、`.gitignore`
- [x] `swift build` 编译成功。`scripts/bundle.sh && open build/SnapID.app` 打开深色窗口，显示“暂无照片”。本地 ad-hoc 签名校验通过。
- [x] `swift test` 通过两项评分测试，覆盖 0 至 5 星双向映射和越界输入。XMP 的 `-1` 在读取边界单独处理，不是合法星数。
- [x] 实测验证：已检查本机窗口截图 `build/PR1-window.png`。本阶段没有翻片性能指标。
- [ ] 远端验证：GitHub Actions 工作流已配置。首次推送后确认 macOS 构建、测试和打包结果。

## PR2：`PreviewLocator` 和 `snapid-bench`

- [x] 依赖：PR1 本地工程可用。用 `swift build -c release --product snapid-bench` 构建工具。
- [x] `PreviewLocator.candidates(in:fileSize:)` 返回文件内的候选区间。`PreviewReader` 读取候选 JPEG，按像素面积而非压缩字节数选图。长边不足 1024 px 的缩略图不算可用预览。
- [x] 单元测试覆盖大小端、SubIFD、next 链、循环、截断、非法偏移和实际 JPEG 解码。CLI 递归解码 3 份合成 TIFF 中的 6048×4032 JPEG，截断样本和尺寸不符均返回退出码 1。
- [x] 相机实拍验证：`.build/release/snapid-bench ~/photograph --all --expect-size 6048x4032`。本机 M5 Pro 全量运行一次，2,201 张 NEF 全部解码为 6048×4032，失败 0 张。没有走系统 RAW 回退。
- [x] `locate+read` p50 为 1.056 ms，p90 为 1.201 ms，达到 p50 ≤ 2 ms 的目标。该指标含打开文件、读取文件头和候选 JPEG、按尺寸选图。全尺寸解码另需 39.203 ms（p50）。耗时主要在解码。见本地 `build/pr2-all.log`。

## PR3：扫描文件夹、`Session` 模型和 reducer、读取 XMP

- [x] 依赖：PR1 和 PR2 的 `PreviewLocator.metadata(in:)`。扫描器只读取文件头，不解码预览。
- [x] `FolderScanner` 只收录当前目录的 NEF，忽略 JPG，因此双录只显示一张。按拍摄时间、文件名排序，无日期的排最后。`SidecarReader` 读取 XMP 星级，不把标签当作旗标。遇到损坏的 XMP 或不支持的评分，保留照片并报告问题。
- [x] `Session` 用可选光标表示空目录。`reduce` 在自动前进前确定要保存的照片。重复打分不产生重复写入。`.persist` 仅描述待执行的操作，PR6 才写盘。
- [x] 测试覆盖排序、方向、空目录、首尾边界、自动前进、重复打分、XMP 属性和元素、嵌套资源及非法数据。合成目录中 2 对 NEF + JPG 和 1 个 XMP 读出 2 张照片、1 个评分。
- [x] `.build/release/snapid-bench ~/photograph/nikon_z63_2026-12-19-hk --scan` 输出 `photos=275 ratings=23 dated=275 issues=0`。
- [x] `100NZ6_3` 的 877 张照片全部读到日期。首次扫描 220.775 ms，随后五次中位数 87.834 ms，范围 81.776 至 90.913 ms。目标不超过 300 ms。没有清空操作系统文件缓存。

## PR4：`PreviewCache`

- [x] 每个目录、每个浏览尺寸独立使用一个 actor。以 `bytesPerRow × height` 计算解码位图的 LRU 成本，上限 512 MiB。最多并行解码 4 张，沿翻片方向提前解码 5 张，反向保留 1 张。已开始的同步解码会占用槽位直到返回，失效结果不再发布。
- [x] 浏览档按 2 的幂次缩小，测试覆盖取整、缩略图选择、淘汰顺序、预算、跳转、反向、请求去重、取消、解码失败及单张超出预算。
- [x] `.build/release/snapid-bench ~/photograph/100NZ6_3 --replay right@30hz 200` 从第一张解码完成后开始计数，只有请求时已解码完成才算命中。`peak_cache_bytes` 仅统计 LRU，不含在途解码、当前画布、缩略图和系统分配，不是进程内存上限。
- [x] Release 版实拍验证 `build/pr4-final.log`。3024×2016 浏览档，1 Hz 命中 12/12，10 Hz 命中 200/200，30 Hz 五轮均为 200/200，没有迟到一个翻片周期以上的请求，缓存峰值 536,481,792 字节。此结论不涵盖全尺寸解码、倒序或随机跳图。

## PR5：看图窗口

- [x] PR3、PR4 已接入。`scripts/bundle.sh && open build/SnapID.app` 启动只读浏览器。`⌘O` 选择目录，当前层没有 NEF 时显示子文件夹。左右键翻片，点击缩略图跳转，`⌘T` 切换缩略图条。已读到的星级显示在底栏。
- [x] `SNAPID_FOLDER` 可传入相册绝对路径。另设 `SNAPID_AUTOPLAY=right@30hz` 时，测试窗口优先移到 120 Hz 屏幕。首图加载后等待 2 秒，向本窗口发送 300 次 AppKit 右方向键事件。测试输出仅含索引、缓存命中、图层更新时间和屏幕标称刷新率。
- [x] `100NZ6_3` 五轮测试，首图之后每轮 300 次均命中缓存且逐一更新图层。处理方向键到设置图层内容的 p90 中位数为 0.112 ms，五轮范围 0.106 至 0.152 ms。日志在本地 `build/verification/trial-*.log`。
- [x] 合成 TIFF 交替使用方向 1 和 6。截图确认大图和缩略图的旋转一致。12 秒合成录屏共 581 帧，中心采样未见黑帧。301 次图层更新只检测到 275 段颜色变化，录屏无法区分采样遗漏和实际掉帧。未保存实拍照片的截图或视频。
- [ ] 实际按键到屏幕显示的 p90 ≤ 8.3 ms 尚未证明。`os_signpost` 的 `Select` 和 `Layer updated` 只覆盖应用处理，不含输入分发、窗口合成和显示刷新。
- [ ] 合并前评审翻片手感与缩略图密度。

## PR6：选片按键与 XMP 写入

- [x] `RatingBar` 与缩略图显示星级和旗标。`1–5` 打星，`0` 清星，`P` 保留，`X` 剔除，`U` 清旗标，`Tab` 切换自动前进。打开相册时默认关闭自动前进。只对当前已显示的照片执行编辑，忽略选片键的自动重复。
- [x] `SidecarWriter`、`SaveQueue` 和 `FolderScanner` 支持上文读写规则。测试覆盖属性和元素、不同前缀、嵌套资源、非英文内容、损坏文件、符号链接、外部修改、重复写入、队列合并、失败与重试。忽略上次遗留的临时文件，不把未提交的内容自动恢复到 XMP。
- [x] 本地 Release 窗口回放：每轮 10 张合成照片，其中 5 张配有约 12 KB 的模拟 Lightroom XMP，5 张初始无 XMP。按 `4`、`X` 后立即退出，修复了退出等待卡住的问题。修复后四轮都逐张验证了星级、旗标及原图字节。仅打星的现有 XMP 除评分数字外逐字节相同。另测切图时立即打分和模拟重复键，没有误写。
- [x] 四轮回放从窗口发送按键到 SwiftUI 评分栏 `onChange` 的最大观测值为 8.88 ms 以内。保存使用后台任务，不计入评分栏响应时间。
- [ ] 真实按键到屏幕显示 ≤ 16 ms 尚未验证，`onChange` 不包含窗口合成与刷新。
- [ ] PR0：按[验证表](lrc-xmp-compat.md)用 NEF 副本在 LrC 中验证导入、重新读取、反向写回。没有用真实相册测试写入。待评审按键布局和自动前进默认值。

## PR7：缩放、平移和 100% 查焦

- [x] 已接入 PR5。捏合缩放，双指滚动或拖动平移。双击在适应窗口与 100% 之间切换，`⌘0` 恢复适应窗口。切换照片时重置缩放。
- [x] 按住空格时，光标下的照片细节保持原位。光标在留白或画布外时使用当前视图中心。松开空格或窗口失去焦点后恢复之前的缩放和平移。100% 对应内嵌 JPEG 的一个像素占一个屏幕物理像素，绘制边缘对齐到像素网格。
- [x] `PreviewCache` 的浏览档和原尺寸档共用 512 MiB LRU 预算。查焦时先放大浏览图，异步解码当前照片。浏览图已有原尺寸时直接复用。原尺寸解码失败保留浏览图并提示“仅预览”。
- [x] `CanvasViewportTests` 覆盖八种 EXIF 方向、Retina 缩放、奇偶尺寸像素对齐、裁剪坐标、平移边界和临时查焦恢复。`PreviewCacheTests` 覆盖快速松开再按、切图取消、复用和失败重试。
- [x] 用 6048×4032、方向 6 的合成竖拍图录制本地窗口。对照十字位置检查放大、拖到图像边缘和还原。窗口回放覆盖空格按下、重复、松开、双击、拖动和 `⌘0`。模拟捏合及滚动后从 39% 查焦再松开，位置及比例恢复。
- [x] 实拍解码计时见 `build/pr7-focus.log`。`snapid-bench <相册> --focus 40` 对同一组 40 张 Z6III NEF 运行五轮，从浏览图就绪后请求原尺寸图到返回解码结果，p90 中位数 40.080 ms，范围 39.802 至 40.738 ms。30 Hz 翻片回归命中 200/200，LRU 峰值 536,481,792 字节。
- [x] `SNAPID_FOLDER=<测试目录> SNAPID_AUTOPLAY=focus build/SnapID.app/Contents/MacOS/SnapID` 在窗口内回放空格按下、重复和松开，最多 40 张。合成测试用同一张 6048×4032 JPEG 包装成 40 个文件，轮换八种方向。960×468 点、2× 画布上，原尺寸请求到图层提交的 p90 从 68.843 ms 降到 56.193、56.514、57.170 ms，三轮均达到 ≤ 60 ms 目标，最慢一次 68.037 ms。优化只提交可见区域及每侧 1/8 的拖动余量。见 `build/verification/pr7-synthetic-final*.log`。这些数字不含系统合成和显示刷新，实拍相册的图层耗时尚未测量。
- [x] Debug、Release 各通过 50 项测试。`scripts/bundle.sh` 打包及本地签名验证通过。
- [ ] 在真实触控板上评审缩放、拖动和查焦切换手感。

## 不在 MVP 内

- 双图联动对比、按星级筛选视图。主循环跑通后，单独作为下一阶段的计划。
- ARW 和 CR3 支持。ARW 也是 TIFF 结构，PR2 的定位器多半能直接用。CR3 是 ISO BMFF 容器，需要一个单独的解析器。MVP 对这两种格式走 ImageIO 回退路径，速度慢，但功能可用。
- Rust 引擎、去重和模糊检测。等这些功能真正开工时再评估；Apple 的 Vision 框架可能已经够用。
- 签名、公证和买断制授权。正式发布前需要安装 Xcode，并加入 Apple Developer Program。

## 尚未证明的事

- 约 85 ms 的 RAW 插件开销，以及全尺寸解码串行的原因，都只是推断，没有 profile。我们的方案绕开了这两点，所以不影响结论。
- 实拍数字来自 Z6III 的 NEF。其他机型的内嵌 JPEG 可能小于传感器分辨率。当前 100% 以 JPEG 尺寸为准，尚未实现完整 RAW 解码回退。
- LrC 对保留和剔除标记的读取行为，由 PR0 验证。
- 照片已经导入 LrC 目录后，再在 SnapID 里改 XMP，LrC 不会自动读取，需要手动执行“从文件读取元数据”。这一点要在 PR0 中确认，并写进用户文档。
