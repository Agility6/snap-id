# PR0 Lightroom Classic 旁路文件验证

本机版本为 Lightroom Classic 15.5.1。已检查两组共 12 个 XMP 的 XML 结构和字段值。尚未在 Lightroom Classic 中导入照片。下表记录输入，不能据此推断旗标兼容性。

## 首次导入和重新读取

本机测试目录是 `~/Pictures/SnapID-PR0/`。`Import` 和 `B` 各有 6 个 XMP 模板，不含照片。不要在原片文件夹或工作目录库中测试。

1. 把 6 张不同 NEF 的**副本**放到 `Import`，命名为 `PR0-01.NEF` 到 `PR0-06.NEF`。不要带入原来的旁路文件。确认每张 NEF 旁边都有同名 `.xmp`。
2. 在 Lightroom Classic 新建临时目录库。关闭该目录库的「自动将更改写入 XMP」。记录当前颜色标签集名称和语言。导入时选择「添加」，不套用元数据预设，不转换为 DNG。
3. 按文件名排序，显示星级、旗标和颜色标签。记录 A 组结果，保留网格截图。标签文本从元数据面板读取，不根据颜色猜测。
4. 只把 `B` 内的 6 个 XMP 复制到 `Import`，替换测试模板。先记录是否自动更新。再全选这 6 张，执行「元数据 → 从文件读取元数据」。记录 B 组结果并截图。不要执行「将元数据保存到文件」。

| 文件名 | 首次导入 A，Rating / Label | 重新读取 B，Rating / Label | A 实测 | B 实测 |
|---|---|---|---|---|
| PR0-01 | 1 / 无 | 5 / 无 | 待测 | 待测 |
| PR0-02 | 2 / Red | 4 / Select | 待测 | 待测 |
| PR0-03 | 3 / Select | 2 / Red | 待测 | 待测 |
| PR0-04 | 4 / 无 | -1 / 无 | 待测 | 待测 |
| PR0-05 | 5 / 无 | 1 / 无 | 待测 | 待测 |
| PR0-06 | -1 / 无 | 3 / 无 | 待测 | 待测 |

## PR6 的候选旗标编码（待本机验证）

[Adobe 帮助](https://helpx.adobe.com/lightroom-classic/desktop/organize-photos-in-lightroom-classic/flag-label-rate-photos.html)说明 Lightroom Classic 13.2 起支持将旗标保存到 XMP。[社区样本](https://github.com/immich-app/immich/discussions/12198)报告了以下配对。字段名区分大小写，`xmpDM` 对应 `http://ns.adobe.com/xmp/1.0/DynamicMedia/`。这不是本机 LrC 的实测结果。

| 操作 | `xmpDM:pick` | `xmpDM:good` | 星级与颜色标签 |
|---|---|---|---|
| `P` 保留 | `1` | `True` | 保留 |
| `X` 剔除 | `-1` | `False` | 保留 |
| `U` 清除旗标 | `0` | 删除 | 保留 |

验证时另用 NEF 副本，不覆盖上文 A、B 两套对照组。先在 SnapID 分别设置「五星＋保留」「四星＋剔除」「三星＋保留后按 U」，导入空白临时目录库，核对星级、旗标和原有颜色标签。再在 SnapID 中互换前两张的旗标，回到 LrC 执行「从文件读取元数据」并核对。最后验证下方 LrC → XMP → SnapID 的反向流程。

## 确认旗标能否与星级共存

完成两轮读入后，另存一份 `Import` 中的 XMP 作为对照。给 `PR0-01` 按 `P`，给 `PR0-05` 按 `X`，保留两张的星级。只选这两张测试副本，执行「将元数据保存到文件」。比较写回前后的字段，再用另一个空目录库导入这两张，检查旗标和原星级能否同时恢复。

`xmp:Rating=-1` 不是 0 星，`xmp:Label=Select` 也不等于已确认的保留旗标。如果写回和重新导入都不能保留星级与旗标，PR6 不应默认占用用户已有的颜色标签或用 `-1` 覆盖星级。先单独保存 SnapID 旗标，再决定是否提供有损映射选项。
