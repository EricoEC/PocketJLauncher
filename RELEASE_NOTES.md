# PocketJ Launcher v1.7

## 简体中文

### 2026-12-04

- 首页交流群可打开 QQ 与 Telegram 群二维码。点叉后原卡片显示「稍后可在设置中的最底部查看」，静默等待三秒后淡出。设置底部可直接打开两个群，也可重新打开「在首页显示交流群入口」开关。
- 启动前检查并补齐必需游戏文件，关闭完整性检查时仍会处理缺失项。无大小声明的依赖也会计入下载队列，Fabric Loader 会额外检查配置指定的 KnotClient 入口。本地文件齐全时可离线启动。
- 手动、自动同步及本机生成的配对文件使用同一 RemotePairing 解析器。无效文件会显示明确状态，导入失败时保留原有有效配对。
- JIT Helper 启动前检查包内组件，并根据安装后的宿主标识校验 Helper 及扩展点绑定。出错时显示阶段、系统错误域和错误码。自定义签名构建可用 `POCKETJ_HOST_BUNDLE_ID` 统一生成这些标识。
- 开发者磁盘映像由主程序下载并缓存，Helper 通过 XPC 读取文件。JIT 页面显示阶段进度，并分别报告下载、文件传递、挂载和隧道连接错误。
- 更新提示与首页横幅共用规则。跳过按版本保存，下次再说立即隐藏该版本三个小时。关于页仍可手动查询。
- 日志查看器能区分 Fabric 入口缺失和 Enhanced Block Entities 注入失败。后者会提示在当前实例隔离模组后复测。首启日志现在会记录 JVM、JNI、渲染和首帧各阶段的用时。
- 修正 Forge / NeoForge 的库合并：此前下载侧按名称前缀匹配，Forge 1.20.4 及以后会丢失 `forge:universal`，NeoForge 会丢失 `asm-commons`；启动侧又忽略分类包。现在两处统一按 `group:artifact:classifier` 匹配。Forge 启动画面设置也不再写错。
- Forge 1.20.4 及以后、NeoForge 26.x 的完整启动尚未在真机验证，README 已改为如实标注。
- 界面：SF Symbols 在旧系统缺失时按“指定替代、逐级去掉后缀、通用图标”降级，不再留下空图标位；新系统优先使用新版图标。
- 动效：列表图标在页面首次出现时播放绘制动画，首页卡片依次浮现，状态图标随状态切换，标签页淡入切换并带触感。iOS 26 使用 Draw On，iOS 17 至 25 使用 Bounce，更早系统使用弹簧缩放；开启“减弱动态效果”时全部关闭。
- 修复设置页滑到底部的“制作者”行时闪退：头像元数据文件首次不存在，传入 nil 给 JSON 解析会抛出异常。
- 排版：设置页滑块行改用固定宽度的附件视图，标题与说明不再重叠；修正首页标题行与实例行的拉伸优先级冲突，iPad 与横屏限制为 640 pt 居中栏并避开侧边安全区，更新横幅的两行文字在 iOS 15 及以上使用配置式按钮正确撑高。
- 制作者头像改为本地缓存：先显示上次保存的图片，再用 ETag / Last-Modified 条件请求判断是否需要更新，网络慢或被拦截时也不会出现空白图标。

## English

### 2026-12-04

- The Home community card opens the QQ and Telegram group QR codes. Closing it shows where to find the groups in Settings, then fades the card out after three seconds. Both groups and the switch that restores the card are at the bottom of Settings.
- Required game files are checked and repaired before launch, even when integrity hashing is disabled. The download queue includes dependencies without a declared size, and Fabric Loader checks its configured KnotClient entry. Complete installations can start offline.
- Imported, synced, and locally generated pairing files use the same RemotePairing parser. Invalid files are identified, and a failed import preserves the previous valid pairing.
- Before starting, JIT Helper checks the bundled components and validates the Helper and extension point against the installed host identity. Errors include the stage, system error domain, and code. Builds can set `POCKETJ_HOST_BUNDLE_ID` to generate matching identifiers.
- The app downloads and caches developer disk images and hands the files to its Helper over XPC. The JIT page shows preparation progress and distinguishes download, file transfer, mounting, and tunnel errors.
- The update dialog and home banner share the same policy. Skip persists per version, and Remind Me Later hides that version immediately for three hours. Manual checks remain available in About.
- The log viewer distinguishes a missing Fabric entry point from an Enhanced Block Entities injection failure and suggests isolating the mod for retesting. The startup log records elapsed time at the JVM, JNI, renderer, and first frame stages.
- Forge / NeoForge library merging is corrected. The download side matched by name prefix, which dropped `forge:universal` on Forge 1.20.4 and later and `asm-commons` on NeoForge, while the launch side ignored classifiers. Both now match on `group:artifact:classifier`. The Forge splash setting is no longer written incorrectly.
- A full launch of Forge 1.20.4 and later, and NeoForge 26.x, is not yet verified on device; the README now says so.
- UI: missing SF Symbols on older systems fall back through a curated replacement, progressively shorter names, then a generic glyph, so no icon slot is left empty. Newer systems prefer the newer glyph.
- Motion: list icons animate in the first time a screen appears, home cards rise in sequence, the status glyph follows state, and tabs cross dissolve with a haptic. iOS 26 uses Draw On, iOS 17 to 25 uses Bounce, and earlier systems use a spring scale; everything is off when Reduce Motion is on.
- Fixes a crash when scrolling Settings to the creator row: the avatar metadata file does not exist on first launch, and nil data makes JSON parsing throw.
- Layout: Settings slider rows use a fixed-size accessory so titles and details no longer overlap; fixes a hugging-priority conflict in the home title and instance rows, limits iPad and landscape to a centered 640 pt column clear of side safe areas, and sizes the two-line update banner correctly on iOS 15 and later.
- The creator avatar is cached on disk. The saved copy paints instantly, and an ETag / Last-Modified request only replaces it when GitHub serves a change, so a slow or blocked network no longer leaves an empty icon.
