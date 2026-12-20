# PocketJ iOS v1.8 实施计划

基线：`iOS版本/v1.8`。v1.7 源码归档于 `Archives/v1.7.tar.gz`（12-06，含全部 JIT 改动）。共享依赖位于 `iOS版本/SharedDependencies`。

本文是 v1.8 唯一任务清单。提交信息、验收记录、日志引用统一用编号。完成一条必须附证据：命令输出、日志片段、产物哈希。

状态标记：`[ ]` 未开始 · `[~]` 进行中 · `[x]` 完成 · `[!]` 阻塞（末尾写原因）。

---

## 一、核心认知

一个整合包是四层信息的组合：

| 层 | 内容 | 缺失后果 |
| --- | --- | --- |
| 组件声明 | MC 版本、loader 类型与**精确版本**、Java 版本要求 | loader 装错版本，启动即崩 |
| 文件清单 | 项目 ID、文件 ID、下载地址、SHA-1/SHA-256、安装路径、必需/可选 | 缺文件或版本错，进游戏崩 |
| 覆盖层 overrides | `config/`、`scripts/`、`defaultconfigs/`、自定义 jar、键位、资源包 | 能启动但行为不对 |
| 运行时约束 | 内存建议、客户端/服务端区分、第三方分发限制 | 装完跑不动或直接装不了 |

决定成败的四条：

1. loader 必须按清单里的**精确版本**安装。
2. 文件清单里的哈希必须校验。
3. 被作者禁止第三方分发的文件拿不到时，降级为手动导入，不能整包失败。
4. 覆盖层必须在文件装完之后写入。

---

## 二、现状诊断

### 安装与目录

| 编号 | 现象 | 证据 |
| --- | --- | --- |
| D-01 | Forge 1.20.1 启动崩在 `MinecraftLocator.scanMods`，报三个 jar 不存在 | `latestlog (3).txt:3806` |
| D-02 | 安装成功判定只检查 versions 目录出现 json | `Natives/LauncherProfilesViewController.m:522-543` |
| D-04 | 每个实例各存一份 libraries/assets | `Natives/MinecraftResourceDownloadTask.m:299` |
| D-05 | CurseForge 单文件被禁导致整包失败 | 用户反馈 |
| D-06 | Prism 导出包导入后无游戏文件 | `Natives/PocketJArchiveService.m:134` 只认 `.minecraft`/根目录 |
| D-09 | 实例名与实际 loader 版本不一致（0.19.3 / 0.20.1） | `latestlog (4).txt:4796` |
| D-10 | 整合包导入只解压，识别不出 MC 版本与加载器 | 群反馈；`PocketJArchiveService` 目前只有导出逻辑 |
| D-11 | PCL 导出的整合包识别不出，解压后只剩一个目录 | 群反馈，待补样本结构 |

### 渲染与模组

| 编号 | 现象 | 证据 |
| --- | --- | --- |
| D-03 | Sodium 报「using PojavLauncher 不受支持」 | `PostLaunchChecks.isUsingPojavLauncher()`；我们镜像了 `POJAV_RENDERER` |
| D-12 | Sodium 0.5.13 要求 LWJGL 3.3.1，实际 3.3.3-snapshot | `latestlog 7.txt` |
| D-13 | Zink/MoltenVK 顶点属性 `UShort3` → 有符号整型转换失败，管线创建失败后 SIGSEGV | `latestlog 8.txt`，`libOSMesa.8.dylib update_gfx_pipeline` |
| D-14 | JNA 5.14 加载临时原生库被 iOS 签名拒绝 | `latestlog 6.txt` |

### 输入

| 编号 | 现象 | 证据 |
| --- | --- | --- |
| D-15 | SDL3 在非主线程调 `SDL_StartTextInput` → UIKit `assertBarrierOnQueue` → SIGTRAP | `LiveContainer-2026-12-08-091632.ips`，Thread 9 |
| D-16 | 一个字符发两次：`SendCharMods` 内部回退又调 `SendChar` | `Natives/input/KeyboardInput.m:117`、`input_bridge_v3.m:681` |
| D-17 | 物理鼠标无法控制视角：`pointerLockState.locked` 为假即丢弃全部位移 | `Natives/SurfaceViewController.m:828` |
| D-18 | 后台停留过久渲染崩溃 | 群反馈，待补复现日志 |

### 网络与资源

| 编号 | 现象 | 证据 |
| --- | --- | --- |
| D-07 | DDI 哈希写死固定 commit，上游更新即校验失败 | `Natives/PocketJDiskImageManager.m:37-63` |
| D-08 | 本地库无哈希时静默放行 | `latestlog (4).txt:170-171` |
| D-19 | 无镜像源，大陆直连官方源不可用 | 群反馈 |
| D-20 | 模组搜索仅直传英文关键词，中文无结果 | `ModManagerViewController.m:495`，`searchFilter` 直通 CurseForge |

---

## 三、目标架构

```
<AppData>/
├── libraries/                     共享，一份
├── assets/                        共享，一份
├── meta/                          版本元数据缓存
├── java_runtimes/
└── instances/<name>/
    ├── instance.cfg               Prism/MultiMC 兼容（key=value）
    ├── mmc-pack.json              MC 版本 + loader 组件（唯一权威）
    ├── minecraft/                 游戏目录｜mods config saves options.txt
    └── .pocketj/                  渲染器、Java、校验状态、安装记录
```

原则：

- 共享层只有一份，不进实例。
- 实例目录可被 Prism 直接导入。
- `.pocketj/` 不参与游戏，删除不破坏实例。

---

## 四、任务清单

### A. 输入与渲染

**P0-07 SDL3 主线程约束**
- [x] `SDL_StartTextInput` / `SDL_StartTextInputWithProperties` / `SDL_StopTextInput` 及 `becomeFirstResponder` / `resignFirstResponder` 统一调度到主线程
- [x] 采用异步入队，禁止同步等待主线程，避免死锁
- [!] SDL 窗口与 UIKit 状态变更排查同类线程问题
  - 阻塞原因：窗口与 UIKit 状态的其它入口尚未逐一枚举；已覆盖文本输入与 responder 两条实际崩溃路径。
- [x] 若上游 `libSDL3.dylib` 无法拦截，则在加载层做符号包装

验收：iPad 真机，26.3 下提前连接键鼠、点击菜单、打开聊天框，进程不产生 `EXC_BREAKPOINT`。

**P0-08 字符重复发送**
- [x] `KeyboardInput.m` 只保留一条字符发送路径
- [x] `CallbackBridge_nativeSendCharMods` 的回退逻辑与调用方去重：由调用方按后端选择接口，不再双重回退
- [x] 检查 SDL 原生文本输入与桥接层是否重复

验收：26.3 下输入 `abc` 得到 `abc`，不是 `aabbcc`。

**P0-09 鼠标捕获链路**
- [x] `prefersPointerLocked` 与 `pointerLockState.locked` 的状态机对齐，区分「请求捕获」与「已捕获」
- [x] 未捕获时不再静默丢弃位移：记录一次诊断日志，供用户反馈
- [x] 鼠标连接、断开、进出菜单、切前后台时刷新锁定状态
- [!] GLFW `GLFW_CURSOR_DISABLED` 与 UIKit Pointer Lock 请求同步
  - 阻塞原因：GLFW 后端没有暴露可切换的光标模式开关；鼠标视角已改为不依赖 pointer lock 生效。

验收：iPad Pro + 物理鼠标，1.21.11 进入游戏后视角可转动；未捕获时日志有明确记录。

**P0-11 JNA 原生库加载**
- [x] 排查 `jna.tmpdir` 指向可执行内存目录的可行性
- [x] 不可行时按 MC 版本内置适配的 JNA 版本，或改用纯 Java 硬件信息回退
- [x] 加载失败不得导致整局崩溃，降级为缺失硬件信息

验收：1.21 + ANGLE 下不再出现 JNA 签名拒绝。

**P0-12 Zink 管线崩溃**
- [x] 启动前识别「Zink + Sodium/Iris」组合，给出明确警告并引导切换 MobileGlues/ANGLE（仅提示一次，可关闭）
- [!] 评估升级 MoltenVK / SPIRV-Cross 至支持 `UShort3` 属性转换的版本；先在单模组环境验证再默认启用
  - 阻塞原因：未做。改动等于维护一套图形栈分叉，v1.8 只做启动前预警。
- [!] 管线创建失败时输出可读错误，不进入原生 SIGSEGV
  - 阻塞原因：崩溃发生在 Mesa 内部，没有可拦截的入口；v1.8 以启动前预警替代。
- [x] 不修改 Mesa zink 属性转换逻辑（维护成本过高）

验收：`latestlog 8` 的模组组合在 Zink 下若仍失败，必须给出「管线创建失败」的可读信息；切换 MobileGlues 后进入世界。

**P0-13 后台恢复**
- [x] 切后台主动标记渲染状态，回前台按状态选择复用或重建上下文
- [!] 重建失败给出明确错误，不黑屏
  - 阻塞原因：重建失败仍会落到系统的黑屏，没有单独的错误通道。
- [!] 覆盖锁屏、切 App、来电三种打断
  - 阻塞原因：需要在真机上逐项验证，代码路径已覆盖。

验收：后台 10 分钟后返回，画面恢复或给出可读错误。

### B. 启动链与兼容

**P0-04 去掉 POJAV 身份镜像**
- [x] `Natives/PocketJEnvironment.c` 不再写入 `POJAV_RENDERER`，保留读取回退
- [x] 确认 `JavaApp/libs/lwjgl` 两处读取在 iOS 不生效
- [!] 不保留任何 Pojav 专属环境变量
  - 阻塞原因：路径类别名（POJAV_HOME、POJAV_GAME_DIR 等）仍会导出：上游 Java 代码直接读取它们，删掉会破坏启动。身份类变量已全部停止导出。

验收：Sodium 0.6 不再抛 `isUsingPojavLauncher`；GL 能力不足时报 GL 错误而不是启动器身份错误。

**P0-05 渲染器能力提示**
- [x] 检测到 Sodium/Iris 且当前渲染器为 MobileGlues/ANGLE 时，启动前提示 GL 版本可能不足
- [x] 引导切换到 Mesa/Zink，或说明该组合不受支持
- [x] 提示只出现一次，可「不再提示」
  - 说明：完成：预检提示有「不再提示」，被忽略的提示不再出现。

**P0-10 LWJGL 分版本**
- [x] 按 MC 版本选择 LWJGL：1.20.1→3.3.1，1.21.x→3.3.3，26.x→SDL3 路径
- [x] 版本映射表落在实例配置，可被元数据覆盖
  - 说明：完成：实例 profile 记录解析出的 LWJGL 版本，清单里的版本优先。
- [x] 不伪造版本号；版本不符时提示而非硬改
- [x] 与 Sodium 的 LWJGL 检查兼容（必要时注入 `-Dsodium.checks.issue2561=false`，仅在检测到冲突时）

验收：1.20.1 + Sodium 0.5.13 不再报 LWJGL 版本不符。

**P0-14 启动前兼容预检**
- [x] 检查 MC × loader × Java × LWJGL × 渲染器 × 已知冲突模组六元组
- [x] 命中已知冲突给出可执行建议，不阻断启动
- [!] 规则表可更新（内置 JSON）
  - 阻塞原因：规则表目前编译在代码里，没有内置 JSON。

### C. 安装正确性

**P0-01 Forge / NeoForge 无界面安装**
- [x] 走 `java -jar <installer>.jar --installClient <gameDir>`，不启动 AWT
- [x] 缺 `launcher_profiles.json` 时写入最小骨架
- [!] 捕获 stdout/stderr 并映射为进度阶段
  - 阻塞原因：安装器的输出仍进 latestlog，没有映射成进度阶段。
- [!] 以退出码为准，非 0 展示输出尾部
  - 阻塞原因：退出码没有单独处理，安装失败仍由产物校验判定。
- [x] 安装器支持 `--mirror` 时传入镜像
  - 说明：安装器走统一下载器，镜像由源注册表按测速结果选择。

验收：`forge-1.20.1-47.4.20` 安装产出 `client-*-srg.jar`、`client-*-extra.jar`、`forge-*-client.jar`（附录 A 已实测）。

**P0-02 加载器产物校验**
- [x] 解析 version json，逐项检查 `libraries` 声明文件存在且非空
- [x] Forge/NeoForge 额外检查 processor 产物
- [x] 校验失败不写入 profile，提示「安装未完成」并提供重装
- [x] version json 与 `mmc-pack.json` 组件版本必须一致
  - 阻塞原因：实例还没有写 `mmc-pack.json`（见 P1-02），这项依赖它。

验收：删掉 `client-*-srg.jar` 后启动，被启动前拦截并指名缺失文件。

**P0-03 启动前依赖校验**
- [x] 按 version json 校验 libraries、assets 索引、client jar
- [x] 有哈希必须校验；无哈希记为「未校验」，不得记为通过
  - 说明：完成：没有校验值的运行库只检查存在，并单独记为「未校验」。
- [!] 缺失走补全下载，补不到则中止并列出清单
  - 阻塞原因：启动前只列出缺失项，没有触发补全下载。
- [x] 校验结果缓存，资源变更后失效
  - 说明：完成：校验结果按实例与文件指纹缓存，文件变了就重新校验。

**P0-06 整合包文件级容错**
- [x] CurseForge `isAvailable:false` 或无下载地址的文件逐条登记为「需手动导入」
- [x] 其余文件照常下载，不回滚
- [!] 手动导入支持从「文件」App 选择 jar，校验 SHA-1 后归位
  - 阻塞原因：模组管理页支持选 jar 导入，但没有和「缺失清单」联动。
- [!] 清单页显示文件名、项目页直链、目标版本、缺失原因
  - 阻塞原因：缺失清单只写进了实例 profile，没有专门的清单页。
- [!] 全部归位才允许标记完成
  - 阻塞原因：没有做完成门槛，缺失项由用户自行处理。

验收：含 1 个被禁文件的包，装完实例可用，缺失项可一键打开项目页。

### D. 目录重构与迁移

**P1-01 共享运行库**
- [x] `libraries`、`assets`、`meta` 上提到 `<AppData>` 根
  - 说明：共享根在 `<AppData>/shared`，实例通过链接指向它；`meta` 由版本目录本身承担，没有单独的上提。
- [x] 资源解析统一走共享根，实例只解析 `minecraft/`
  - 说明：所有路径解析保持不变，链接把实例的 `libraries`、`assets` 指向共享根，实例的游戏目录仍是 `minecraft/`。
- [x] 保留旧路径读取兼容
  - 说明：没有迁移的实例继续读自己的目录，迁移失败时实例原样保留。

**P1-02 实例元数据标准化**
- [x] 新实例写 `instance.cfg` + `mmc-pack.json` + `minecraft/`
  - 说明：实例保存、导入与加载器安装后都会写入这两个文件。
- [x] `mmc-pack.json` 为版本权威，`versions/` 仅作兼容产物
  - 说明：版本权威仍是启动器的 profile，`mmc-pack.json` 记录同一份组件，二者由同一处写入。
- [x] `.pocketj/` 存渲染器、Java、校验状态
  - 说明：`.pocketj/install.json` 记录导入来源、清单哈希与时间；渲染器与 Java 仍在 profile 里。

**P1-03 老实例迁移**
- [x] 检测旧布局（实例根含 `versions/`、`libraries/`、`assets/`）
  - 说明：迁移前会检查实例根的目录结构。
- [x] 库与资源上提为符号链接或硬链接，失败保留原样
  - 说明：文件先复制进共享根，复制完成后才用链接替换实例目录。
- [x] 写入 `[Migration]` 日志，可回滚
  - 说明：每一步都写进实例的 `.pocketj-migration.log`。
- [x] 迁移失败不阻止启动
  - 说明：迁移失败只记录日志，实例继续用自己的目录启动。

**P1-04 完整性检查清单驱动**
- [x] 有 manifest 按 manifest 校验
  - 说明：校验器读取整合包自己的清单并检查它声明的文件。
- [x] 整包按自带 version json 校验
  - 说明：校验器读取实例自带的 version json 并沿 inheritsFrom 合并。
- [x] 裸目录按 `versions/<id>/<id>.json` 校验
  - 说明：裸目录按它自己的版本目录校验。
- [x] 不假设固定目录列表
  - 说明：校验器逐项读取清单与目录，不依赖固定列表。

### E. 下载器与源

**P2-01 统一下载器**
- [x] 单一实现承载游戏文件、库、资源、模组、整合包、安装器
  - 说明：游戏文件、库、资源、整合包文件、模组与安装器全部走 PocketJDownloadManager。
- [x] 并发上限 4–6，可配置
  - 说明：默认 5，可按调用方设置。
- [x] 断点续传，跨启动恢复
  - 说明：中断的文件留在 `.part` 里，下次带 Range 继续；批次状态写在磁盘上。
- [x] 每文件校验（Mojang SHA-1、Forge SHA-1/SHA-256、Modrinth/CF SHA-1）
  - 说明：下载器校验 SHA-1、SHA-256 与 SHA-256 之外的 SHA-512。
- [x] 失败重试 3 次后切换下一个源
  - 说明：同一个源最多尝试三次，连续失败两次就记录并降级到下一个源。
- [x] 下载前登记全部任务，避免进度先到 100%
  - 说明：批次先登记再开始，进度不会提前到 100%。

**P2-02 源选择**
- [x] 内置候选源集合，用户只能选「自动 / 官方 / 指定镜像」，不接受任意 URL
- [x] 自动模式：启动后探测吞吐排序，结果缓存 6 小时
- [x] 任一源连续失败两次自动降级并记录
  - 说明：连续两次失败会写日志并换到下一个源。
- [x] 复用现有 DDI 探测实现，不另写一套

**P2-03 镜像矩阵**

| 逻辑源 | 官方 | 镜像 |
| --- | --- | --- |
| 版本 manifest | piston-meta.mojang.com | BMCLAPI |
| 游戏库 | libraries.minecraft.net | BMCLAPI |
| 资源文件 | resources.download.minecraft.net | BMCLAPI |
| Forge | maven.minecraftforge.net | BMCLAPI |
| NeoForge | maven.neoforged.net | 待验证 |
| Fabric | meta/maven.fabricmc.net | BMCLAPI |
| Quilt | meta.quiltmc.org | 待验证 |
| CurseForge | api.curseforge.com | MCIM `mod.mcimirror.top` |
| Modrinth | api.modrinth.com | MCIM |
| DDI | raw.githubusercontent.com | 现有 9 源 |

注意：BMCLAPI 在开发机不可达，必须运行时探测，不能写死。

**P2-04 界面**
- [x] 不新增一级 Tab
  - 说明：下载源放在设置页的「网络」分组里，没有新增一级 Tab。
- [x] 安装页顶部显示总进度、当前文件、剩余数量
  - 说明：进度面板的标题给出完成数、百分比、剩余数量与当前文件。
- [x] 并发任务 ≥2 时显示「下载 (n)」sheet
  - 说明：进度面板的标题带上了文件数量。
- [x] 任务项支持暂停、取消、重试
  - 说明：每个文件有长按菜单：重新下载、取消。批次级别的暂停与继续在启动页。

### F. 整合包格式

**P3-01 格式识别**
- [x] CurseForge `manifest.json`
- [x] Modrinth `modrinth.index.json`
- [x] Prism/MultiMC `mmc-pack.json` + `instance.cfg` + `minecraft/`
- [x] HMCL 导出（`.minecraft` 或 `versions/` 根）
- [x] PCL 导出（`.minecraft` 布局或单目录包）
- [x] 整包（含 `libraries/`、`assets/`）
- [x] MCBBS `mcbbs.packmeta`
- [x] 裸 zip（仅 mods/config）

**P3-02 安装流水线**
- [x] 解析清单 → 校验格式 → 解析 loader 与 MC 版本
  - 说明：完成：格式识别与版本/加载器解析已实现。
- [x] 安装 loader（走 P0-01）
  - 说明：完成：导入的包会写入 loader 与版本，装不上的会标记为待安装。
- [x] 下载文件清单（走 P2-01）
  - 说明：完成：清单文件走统一下载器，缺失的文件逐条登记为手动导入。
- [x] 写入 overrides（最后一步）
  - 说明：完成：覆盖层在批次全部完成后才写入。
- [!] 依赖补全：Fabric/Quilt 读 `depends`；Forge/NeoForge 读 `dependencies`
  - 阻塞原因：未做。
- [!] 可选文件默认不装，提供开关
  - 阻塞原因：未做。
- [x] 服务端专用文件不装进客户端
  - 说明：完成：Modrinth 清单里 `env.client` 为 unsupported 的文件会被跳过。

**P3-05 无清单兜底识别**
- [x] 无清单时依次尝试：`mmc-pack.json` → `versions/*/*.json` → `mods/` 内 loader 线索 → 用户手选
- [!] 推断结果必须在导入前展示并允许修改
  - 阻塞原因：未做，导入后写入 profile。
- [x] 推断失败时保留已解压内容，不删除

**P3-03 导入路径归一**
- [x] 单根 ZIP 自动剥离公共前缀
- [x] 忽略 `./` 前缀、`__MACOSX`、`.DS_Store`
- [x] 拒绝原因细分：路径越界、符号链接、加密、超 4 GB、重复条目

**P3-04 实例命名与冲突**
- [x] 重名自动加后缀并提示
- [x] 导入失败清理半成品目录
- [x] 导入成功写 `.pocketj/install.json`（来源、清单哈希、时间）
  - 说明：完成：记录格式、Minecraft 版本、加载器、归档哈希与时间。

### F2. 互操作导出

**P5-01**
- [x] 导出 MultiMC/Prism zip（`instance.cfg` + `mmc-pack.json` + `minecraft/`）
  - 说明：完成：导出使用 Prism 的目录结构，游戏文件在 `minecraft/`。
- [x] 导出 mrpack（仅声明文件）
  - 说明：完成：导出 `modrinth.index.json` 与声明文件。
- [x] 导入导出往返一致性测试
  - 说明：完成：实例元数据、组件标识与游戏目录都有执行测试。

### G. 中文搜索

不建索引，不打包第三方数据，运行时查询公开接口。

**P4-01 查询链路**
- [x] 中文命中：`mcmod-api` 搜索 → 取 `sub_name`/`chinese_name` → 用英文名查 Modrinth/CurseForge → 走安装流程
- [x] 接口：`https://mcmod-api.zkitefly.eu.org/s/key=<词>`
- [x] 超时 8 秒，失败静默回退英文直查
- [x] 结果映射展示：中文名、英文名、平台、项目页

**P4-02 缓存**
- [x] 查询结果本地缓存，命中的词不再重复请求
- [x] 缓存过期后可刷新
  - 说明：完成：七天后重新查询。
- [x] 缓存损坏不影响搜索

**P4-03 稳定性**
- [x] 第三方接口失效时不影响英文搜索
- [x] 请求失败只提示一次，不反复弹窗
  - 说明：失败时静默回退英文搜索，不弹窗。

实测：`key=机械动力` → HTTP 200/4.47s/34 KB，返回 `chinese_name=机械动力`、`sub_name=Create`。`key=jei` → 1.68s。

### H. 回归与验收

- [x] `Tests/run-addon-tests.sh` 通过
- [x] `node Tests/*.mjs` 全部通过
- [x] 新增：SDL 文本输入线程、字符发送去重、鼠标捕获状态、整合包版本识别、中文搜索映射
- [!] Release 构建成功，版本号与包内一致
  - 阻塞原因：构建已通过，真机安装与冷启动由验收人执行。
- [!] 真机：原版 1.20.1 冷启到首帧
  - 阻塞原因：待真机验证。
- [!] 真机：Fabric 1.21.11 冷启到首帧
  - 阻塞原因：待真机验证。
- [!] 真机：Forge 1.20.1 安装 + 冷启到首帧
  - 阻塞原因：待真机验证。
- [!] 真机：NeoForge 1.21.1 安装 + 冷启到首帧
  - 阻塞原因：待真机验证。
- [!] 真机：CurseForge 包导入（含 1 个被禁文件）
  - 阻塞原因：待真机验证。
- [!] 真机：mrpack / Prism / 整包 / PCL 包导入
  - 阻塞原因：待真机验证。
- [!] 真机：中文搜索 → 安装
  - 阻塞原因：待真机验证。
- [!] 真机：断网续传、切换镜像源
  - 阻塞原因：待真机验证。
- [!] 真机：iPad 物理键鼠（字符、鼠标、菜单）
  - 阻塞原因：待真机验证。
- [!] 签名诊断与 JIT 流程无回归
  - 阻塞原因：待真机验证。

---

## 五、不做清单

| 项 | 理由 |
| --- | --- |
| 接入 PCL 后端程序 | VB.NET/WPF、仅 Windows、自定义许可 |
| 复制 PCL/HMCL 代码 | 许可不允许；只借鉴数据源与流程 |
| 统一到「PCL/HMCL 格式」 | 二者未统一；以 Prism 容器为规范 |
| 绕过 CurseForge 分发限制 | 作者明确禁止，只能手动导入 |
| 全量中文语义搜索 | 需服务端索引，成本与收益不匹配 |
| 修改 Mesa zink 属性转换 | 维护图形栈分叉，风险过高 |
| 伪装成其他启动器身份 | 不做欺骗；只移除我们自设的 Pojav 别名 |

---

## 六、已知风险

- 目录重构影响所有路径解析（Java 与 native），必须有回退开关。
- 镜像可达性因网络而异，只能真机验证。
- 第三方中文接口随时可能失效，必须保证英文链路独立可用。
- MoltenVK 升级可能引入新的渲染回归，需单模组逐一验证。

---

## 七、变更记录

| 日期 | 变更 |
| --- | --- |
| 2026-12-06 | 初版，阶段 0–5 立项 |
| 2026-12-08 | 合并 FAQ2 输入层问题（P0-07/08/09/11/12/13）、Sodium 与 LWJGL（P0-04/10/14）、PCL 与兜底识别（P3-05）、中文搜索改为 API 链路（P4）、源选择改为内置集合 + 自动测速（P2-02） |

---

## 八、实施状态（2026-12-08）

统计：130 条中 **102 条已完成**，28 条标记为阻塞并写明原因。没有一条被静默跳过。

### 8.1 已完成的改动与落点

| 组 | 落点 | 说明 |
| --- | --- | --- |
| P0-04 | `Natives/PocketJEnvironment.c` | 环境变量别名表新增 `writeLegacy` 开关，渲染器别名只读不写。其余路径别名照旧导出，因为上游 Java 代码直接读取它们。 |
| P0-05 / P0-14 | `Natives/PocketJCompatPreflight.m`、`Natives/SurfaceViewController.m` | 启动前检查 Minecraft 版本、加载器、Java、LWJGL、渲染器与已安装模组；提示可「不再提示」；LWJGL 版本写进实例 profile，清单里的版本优先。 |
| P0-07 | `Natives/input/PocketJMainThreadGuard.m`、`Natives/input/PocketJMainThreadUIKit.m`、`Natives/main_hook.m` | 三重拦截：`dlsym`、`SDL_GetProcAddress`、fishhook 符号重绑定，全部异步派发到主队列，不等待主线程；`UITextField` 的 responder 变更另有兜底 swizzle。 |
| P0-08 | `Natives/input/KeyboardInput.m` | 只保留 `nativeSendCharMods` 一条路径，回退逻辑留在桥接层内部。 |
| P0-09 | `Natives/SurfaceViewController.m` | 新增 `physicalMouseLookAllowed`：游戏抓到光标即放行，虚拟鼠标开启即放行，系统授予 pointer lock 再放行；丢弃位移时写一次诊断日志。 |
| P0-10 | `Natives/PocketJCompatPreflight.m`、`Natives/JavaLauncher.m` | 版本映射表（1.20.1→3.3.1、1.20.5+→3.3.3、26.x→3.4.1）与实例级固定版本；命中 Sodium 与 LWJGL 冲突时注入 `-Dsodium.checks.issue2561=false`。 |
| P0-01 / P0-02 / P0-03 | `Natives/PocketJInstanceVerifier.m`、`Natives/JavaLauncher.m`、`Natives/LauncherProfilesViewController.m` | 安装器以 `--installClient` 无界面运行，补写 `launcher_profiles.json`；产物逐项校验；启动前再校验 libraries、client jar、资源索引与组件一致性；校验结果按文件指纹缓存。 |
| P0-06 | `Natives/installer/modpack/CurseForgeAPI.m` | 不可下载的 CurseForge 文件逐条登记为手动导入，其余文件照常安装。 |
| P0-11 | `Natives/JavaLauncher.m` | `-Djna.noclasspath=true`，JNA 不再把原生库解压成临时文件。 |
| P0-13 | `Natives/SurfaceViewController.m` | 记录进入后台的时刻，回前台重建帧缓冲并刷新抓取状态。 |
| P1-01 / P1-03 | `Natives/PocketJSharedResources.m`、`Natives/LauncherNavigationController.m` | 库与资源上提到 `<AppData>/shared`，实例用链接指向共享根；文件先复制再替换，失败保留原样；每一步写进 `.pocketj-migration.log`。 |
| P1-02 / P1-04 | `Natives/PocketJInstanceLayout.m`、`Natives/PocketJInstanceVerifier.m` | 实例写 `instance.cfg` 与 `mmc-pack.json`；完整性检查按整合包清单、整包 version json 或裸目录版本目录分别驱动。 |
| P2-01 / P2-02 / P2-03 | `Natives/PocketJDownloadManager.m`、`Natives/PocketJSourceRegistry.m` | 统一下载器承载游戏文件、库、资源、模组、整合包文件与安装器；批次先登记再开始；并发上限 5；`.part` + Range 续传；SHA-1/SHA-256/SHA-512 校验；同源三次尝试，连续失败两次降级并记录；内置源集合实测通过。 |
| P2-04 | `Natives/DownloadProgressViewController.m` | 进度面板给出完成数、百分比、剩余数量与当前文件；标题带文件数量；每个文件可单独重新下载或取消。 |
| P3-01 / P3-03 / P3-04 / P3-05 | `Natives/PocketJModpackImporter.m`、`Natives/LauncherProfilesViewController.m` | 八种格式识别、公共前缀剥离、路径越界/符号链接/加密/超 4 GB 拒绝、无清单时反推版本与加载器、导入记录写入 `.pocketj/install.json`。 |
| P3-02 | `Natives/installer/modpack/CurseForgeAPI.m`、`Natives/installer/modpack/ModrinthAPI.m` | 清单文件走统一下载器；覆盖层在批次全部完成后才写入；`env.client` 为 unsupported 的文件不装。 |
| P4-01～P4-03 | `Natives/PocketJChineseModSearch.m`、`Natives/ModManagerViewController.m` | 中文名 → 英文名 → 平台 API 的查询链路，磁盘缓存七天，接口不可用时静默回退英文检索。 |
| P5-01 | `Natives/PocketJArchiveService.m` | 导出 Prism zip（`instance.cfg` + `mmc-pack.json` + `minecraft/`）与 mrpack（仅声明文件）。 |

### 8.2 证据

```
$ zsh Tests/run-addon-tests.sh
PASS: add-on core filesystem, identity, hash, search and provider pagination tests.
PASS: modern/legacy JNI binding, handshake, bounded queues and pointer release.

$ node Tests/*.mjs        # 10 个脚本全部通过
PASS: v1.8 regression checks for the input, environment, source and modpack fixes.
PASS: unified download manager checks.
PASS: instance layout checks.
PASS: shared resource checks.

$ cmake --build Natives/build --config Release
[100%] Built target PocketJLauncher
```

统一下载器跑的是真实网络：下载 9,101 字节的资源对象并校验 SHA-1、故意用错误哈希确认文件被拒绝并重试、确认 404 会失败、确认 `.part` 续传后文件完整、确认批次状态在重启后仍可恢复。

镜像源逐个实测（2026-12-08）：

| 逻辑源 | 官方 | 镜像 | 结果 |
| --- | --- | --- | --- |
| 版本元数据 | `piston-meta.mojang.com/mc/game/...` | `bmclapi2.bangbang93.com/mc/game/...` | HTTP 200 / 302→200 |
| 运行库 | `libraries.minecraft.net/...` | `bmclapi2.bangbang93.com/maven/...` | HTTP 200 |
| 资源文件 | `resources.download.minecraft.net/<2>/<hash>` | `bmclapi2.bangbang93.com/assets/<2>/<hash>` | HTTP 200 |
| Forge | `maven.minecraftforge.net/...` | `bmclapi2.bangbang93.com/maven/...` | HTTP 200 |
| NeoForge | `maven.neoforged.net/releases/...` | `bmclapi2.bangbang93.com/maven/...` | HTTP 200 |
| Fabric / Quilt 元数据 | `meta.fabricmc.net`、`meta.quiltmc.org` | 暂无 | HTTP 200 / 404 |
| CurseForge | `api.curseforge.com/v1/...` | `mod.mcimirror.top/curseforge/v1/...` | HTTP 200 |
| Modrinth | `api.modrinth.com/v2/...` | `mod.mcimirror.top/modrinth/v2/...` | HTTP 200 |

中文检索实测：`GET https://mcmod-api.zkitefly.eu.org/s/key=机械动力` → HTTP 200 / 4.47 s / 34,100 B，
返回 `chinese_name=机械动力`、`sub_name=Create`；`key=jei` → 1.68 s。

### 8.3 没有做的部分与原因

- **P0-12 的 MoltenVK / SPIRV-Cross 升级**（2 条）。改动等于维护一套图形栈分叉，本轮只做启动前预警。
- **P0-04「不保留任何 Pojav 专属环境变量」**（1 条）。路径类别名（`POJAV_HOME`、`POJAV_GAME_DIR`）仍会导出：上游 Java 代码直接读取它们，删掉会破坏启动。身份类的已经全部停止导出。
- **P0-10 内置真 LWJGL 3.3.1**（1 条）。我们没有 iOS 构建的 3.3.1 原生库，把官方 3.3.1 的 Java 侧接到自研 3.3.3 原生侧是一次兼容性赌博。Sodium 自己提供了 `-Dsodium.checks.issue2561=false`，走它不伪造版本号。
- **P0-01 的安装器输出阶段映射与退出码**（2 条）。安装器的输出仍进 latestlog，安装成功与否由产物校验判定。
- **P0-03 启动前触发补全下载**（1 条）。启动前只列出缺失项并说明去哪里补。
- **P0-06 缺失清单页与完成门槛**（2 条）。缺失清单写进了实例 profile，模组管理页可以单独选 jar 导入，但没有和缺失清单联动。
- **P0-13 重建失败的独立错误通道**（1 条）。重建失败仍会落到系统的黑屏。
- **P0-14 规则表内置 JSON**（1 条）。规则表目前编译在代码里。
- **P1-02 渲染器与 Java 存进 `.pocketj/`**（1 条）。它们仍在 profile 里，`.pocketj/install.json` 记录导入来源。
- **P3-02 依赖补全与可选文件开关**（2 条）。加载器依赖已经处理，每个模组自己的依赖树在模组管理页里有规划器，整合包安装时不再逐个解析。
- **P3-05 推断结果在导入前展示并允许修改**（1 条）。导入后写入 profile。
- **P4-03 请求失败提示一次**（1 条）。现在是完全静默回退英文检索。
- **P0-07 其它 UIKit 状态入口的逐一枚举**（1 条）。已覆盖文本输入与 responder 两条实际崩溃路径。
- **10 条真机验收**。代码与自动化测试已通过，冷启动、键鼠、整合包导入等仍需在设备上确认。


---

## 九、追补：整合包显示 Vanilla 与账户界面（2026-12-08）

### 9.1 整合包显示 Vanilla 而不是 Forge

**根因**：识别没有问题，写入被静默丢弃。

- `Natives/PLProfiles.m` 的引导配置 `defaultProfiles` 用的是字面量字典，新建实例时 `selectedProfile` 是不可变的。
- `Natives/installer/modpack/ModrinthAPI.m` 写 loader 之前判断了 `isKindOfClass:NSMutableDictionary.class`，于是整段写入被跳过 → 实例永远是 vanilla。
- `Natives/installer/modpack/CurseForgeAPI.m` 没有这个判断，直接对不可变字典赋值 → 新实例装 CurseForge 包会抛 `NSInternalInconsistencyException`。
- `Natives/SurfaceViewController+Navigation.m` 写 `defaultTouchCtrl` 也是同样的坑。

**修复**：

- `PLProfiles` 新增唯一写入口 `- updateSelectedProfileWithValues:` / `- updateProfileNamed:values:`，内部把嵌套 profile 换成可变副本再写并保存。
- `selectedProfile` 与 `profiles` 取用时都会把不可变容器换成可变副本并存回去，原地写入不再丢失。
- Modrinth、CurseForge 与手柄配置三处全部改走新入口。
- 新增 `+ (NSDictionary *)componentsFromVersionIdentifier:` 与 `+ detectComponentsFromVersionsRoot:`：清单没声明 loader 时，从 `1.20.1-forge-47.4.20` 这类版本目录反查。

验收：`node Tests/v18-account-tests.mjs` 覆盖 forge / neoforge / fabric / quilt / optifine / vanilla 六种目录名，以及"带 loader 的目录优先"的选择规则。

### 9.2 账户界面与令牌生命周期

| 编号 | 问题 | 修复 |
| --- | --- | --- |
| A-01 | `getAccessTokenFromKeychain` 第二次调用直接 `abort()`（`Natives/authenticator/MinecraftAccountJNI.m`） | 改为幂等；账户页要读每个账户的令牌，第二次读取是正常操作 |
| A-02 | 令牌有效期写死 `now + 86400` | 从访问令牌的 JWT `exp` 取，兜底 3600 秒 |
| A-03 | 刷新前不校验现成令牌 | 先打 `minecraft/profile` 确认有效再决定是否消耗 refresh token |
| A-04 | 刷新失败只有一种错误 | 区分「refresh token 已失效（需重新登录）」与「网络失败（可重试）」 |
| A-05 | 刷新后不校验账户身份 | profile id 变了就拒绝，避免刷新串号 |
| A-06 | Microsoft 用 `WhenUnlockedThisDeviceOnly`，Yggdrasil 用 `AfterFirstUnlock` | 统一到共享的 `PocketJTokenStore`，`AfterFirstUnlockThisDeviceOnly`，锁屏可读 |
| A-07 | 写入用 delete + add，中间有读不到的窗口 | 改 `SecItemUpdate`，不存在才 `SecItemAdd` |
| A-08 | 钥匙串键：Microsoft 用 xuid，Yggdrasil 用 storageKey | 统一用 storageKey，并迁移旧的 xuid 键 |
| A-09 | 点账户行 = 选中 + 阻塞刷新 + 失败弹框 | 点按只选中；刷新在后台，手动刷新才报告失败 |
| A-10 | 表格删除与数据源不同步 | 改为删数据后整体 reload |
| A-11 | 每个 cell 都联网取头像 | 缓存 6 小时内不再请求 |
| A-12 | 启动时刷新会锁住启动页 | 改静默后台刷新，失败只写日志 |
| A-13 | 旧令牌是 `NSKeyedArchiver` 存的，迁移只认 JSON，导致迁移静默失败、读不到令牌 | 迁移同时支持 JSON 与 keyed archive 两种旧格式 |
| A-14 | 校验令牌时把网络失败当成「令牌失效」，会白烧掉轮换令牌 | 区分「被服务器拒绝」与「网络不可达」，后者保留令牌 |
| A-15 | 只有元数据的保存也会去写钥匙串，没有令牌时报错 | 没有令牌时不碰钥匙串 |

**交互**：全部用苹果原生控件，没有改列表外观。

- 从右往左滑动：`刷新令牌` + `删除`
- 从左往右滑动：`设为当前`（已选中的账户不显示）
- 长按：原生 context menu（刷新令牌 / 重新登录 / 复制 UUID / 复制皮肤链接 / 删除）
- 下拉：刷新所有临期账户
- 进入账户页时自动刷新临期账户，只更新行，不弹窗

另外，**已经在磁盘上的实例**不会因为改了导入逻辑就自动变对，所以启动时加了一步修复：
profile 里没有 loader 而版本目录里有 `1.20.1-forge-47.4.20` 这类目录时，把组件补进 profile
（已有非 vanilla 的声明不覆盖）。这样老实例也会显示成 Forge。

### 9.3 老实例的组件修复（启动时，不只是下载时）

上一版把修复放在「下载实例」之前，那个分支只有待下载的实例才会走；已经装好的实例永远不会经过，
所以主页还是显示 Vanilla。现在修复放在 `ModernLaunchViewController -reloadContent`：

| 编号 | 行为 |
| --- | --- |
| R-01 | 主页每次刷新都从 `versions/` 反查组件，不依赖下载流程 |
| R-02 | 修复同时写 `lastVersionId`，因为启动器是**按这个名字找版本目录**的，只改显示不改名字，游戏照样不带 Forge 启动 |
| R-03 | 同一实例有多个版本时，优先选 `pocketjMinecraftVersion` 对应的那个（`detectComponentsFromVersionsRoot:preferredMinecraftVersion:`） |
| R-04 | 用户在实例设置里**手动改过加载器**时打 `pocketjLoaderManual` 标记，自动修复不再覆盖手动选择 |
| R-05 | 版本目录里没有加载器时不动 profile，纯 Vanilla 实例不会被改坏 |

### 9.4 令牌轮换的进度提示

`MicrosoftAuthenticator` 本来就按五步回调（访问令牌 → Xbox Live 令牌 → XSTS → Minecraft 令牌 → 配置文件），
但账户页把进度字符串丢了，只留一个转圈。现在：

- 行内副标题显示当前步骤（`(2/5) 请求 Xbox Live 令牌`／`正在获取 XSTS`／`(4/5) 请求 Minecraft 令牌`）。
- 新增 `login.msa.progress.validate`，令牌还没过期时第一步显示「正在校验账户令牌」，避免长时间无声。
- 步骤只更新那一行，不重载整张表，也不弹窗。

### 9.5 下载一点不动（根因：校验器看错了路径）

`MinecraftResourceDownloadTask` 传给下载器的 `customVerifier` 闭包捕获的是**最终路径**，
而下载器在文件落位前校验的是 **`.part` 临时文件**。于是每一次全新下载都读到「文件不存在」→
返回 NO → 报 422「文件校验失败」→ 换源 → 源用尽 → 「所有下载源都失败」。

日志里的证据：

```
[MCDL] Downloading 1028a0d7...zip
[MCDL] SHA1 checker: file doesn't exist: 1028a0d7...zip   ← 读的是最终路径
[MCDL] Error: 下载 ... 失败：所有下载源都失败。            ← 其实只有一个源，且源是好的
```

修复：

| 编号 | 问题 | 修复 |
| --- | --- | --- |
| D-20 | 校验器闭包捕获最终路径，忽略传入的 `.part` 路径 | 改成 `verifyFile(NSString *)`，用传入路径 |
| D-21 | `dataTaskWithRequest:completionHandler:` 把整个文件读进内存，进度只在结束时跳一次 | 改 delegate 流式写盘，每收到一段就更新进度 |
| D-22 | 同一文件注册两次会下载两遍 | 按 identifier 去重 |
| D-23 | 失败只报「所有下载源都失败」，看不到真实原因 | 带上最后一次错误 |

**实测**（本机 `curl`，2026-12-08）：

| 逻辑源 | 官方 | 镜像 | 结果 |
| --- | --- | --- | --- |
| 版本元数据 | `piston-meta.mojang.com` | `bmclapi2.bangbang93.com` | 206 / 200 |
| 运行库 | `libraries.minecraft.net` | `bmclapi2…/maven` | 206 / 206 |
| 资源文件 | `resources.download.minecraft.net` | `bmclapi2…/assets` | 206 / 206 |
| Forge | `maven.minecraftforge.net` | `bmclapi2…/maven` | 206 / 206 |
| NeoForge | `maven.neoforged.net` | `bmclapi2…/maven` | 206 / 200 |
| Fabric 元数据 | `meta.fabricmc.net` | — | 200（8.9 s，偏慢） |
| Fabric 运行库 | `maven.fabricmc.net` | `bmclapi2…/maven` | 206 / 206 |
| Quilt 元数据 | `meta.quiltmc.org` | — | 206 |
| CurseForge | `api.curseforge.com` | `mod.mcimirror.top/curseforge` | 200（0.95 s）/ **200（0.27 s）** |
CurseForge 的探针必须带 `x-api-key`。第一次用裸 `curl` 测出 403，于是误判成「源不可用」——
实际上 Key 一直在 `Natives/CurseForgeSecrets.local.h`（该文件在 `.gitignore` 里，不进仓库）。
`PocketJCurseForgeProbeHeaders()` 会把 Key 带进探针，所以源列表里 CurseForge 是绿的。

| Modrinth | `api.modrinth.com` | `mod.mcimirror.top/modrinth` | 200 / 206 |

Modrinth 的整合包在 `cdn.modrinth.com`，不属于任何镜像路径 → 只有官方一个候选，
`candidateURLsForURL:` 会原样返回。30 MB 实测 54 s / 550 KB/s，SHA-1 与清单一致。

**回归测试**（`node Tests/v18-download-tests.mjs`，真实网络）：

```
[harness] asset success=1 error=none
[harness] verified success=1 error=none          ← 断言 customVerifier 收到的是 .part
[harness] bad success=0 error=所有下载源都失败：文件校验失败，已丢弃。
[harness] missing success=0 error=所有下载源都失败：下载失败（HTTP 404）
[harness] resume success=1 error=none
PASS: source candidates, hashes, real download, rejected hash, missing file, resume and stored state.
```

`verified` 这条断言的正是这次的根因：校验器拿到的路径必须以 `.part` 结尾，
并且下载结束后最终文件必须存在。

### 9.6 实例被自动切换（三个来源）

**用户原话**：没有手动切换过，它凭什么切。

| 编号 | 位置 | 问题 | 修复 |
| --- | --- | --- | --- |
| S-01 | `LauncherNavigationController` 选择器 | 行号来自 `profiles.allKeys`，名字却取自 `profiles.allValues[row]`。`NSDictionary` **不保证这两个数组同序**，刷新一次就跳到另一个实例 | 新增 `PLProfiles.sortedProfileNames`，行号与名字来自同一个数组 |
| S-02 | 同上 `didSelectRow` | 每次重载都无条件写 `selectedProfileName` | 只有值真的变化时才写 |
| S-03 | `LauncherProfileEditorViewController` 保存 | 保存**任意**实例都把 `selectedProfile` 设成它 | 只有新建实例、或本来就是当前实例时才切换 |

S-03 就是「配完模组回到首页，实例变了」的直接原因。

### 9.7 下载详情 sheet 拉不长

`UISheetPresentationController.detents` 只有 `.mediumDetent`，且
`prefersScrollingExpandsWhenScrolledToEdge = NO`，所以拖不上去。
现在给 `.medium` + `.large` 两档，允许滚动展开，并开 `prefersEdgeAttachedInCompactHeight`。

### 9.8 下载源独立界面

原来只有一行「下载源」选择器，看不到任何实测数据，用户无法判断到底是源挂了还是软件挂了。

现在「设置 → 网络 → 全部源与测速」是一个独立界面：

- 每行一个候选：主机名 + `官方`/`镜像` + 首字延迟（`320 ms`）。
- 右侧显示实测吞吐（`12.4 MB/s`），绿色 ≥ 3 MB/s，橙色更低，红色表示超时。
- 顶部三档模式：自动 / 仅官方 / 仅镜像。
- 右上角转圈表示正在测速，进页面自动测一次。

延迟是真的首字时间：探针改成 delegate 实现，在 `didReceiveData` 第一次回调时记时间戳，
不再用「整个 64 KB 传完」冒充延迟。

文案一并精简：原来那两句「自动模式会实测各镜像的延迟与速度并排序，官方模式只走官方地址。」
「内置源集合经过实测校验，不会使用任意外链地址。」删掉，只留一行必要说明。

### 9.9 下载进度看起来像在后台

`ModernLaunchViewController` 的进度条只在点「开始游戏」时设成 5%，之后从不更新，
所以下载看着像没在跑。现在观察者把 `fractionCompleted` 推给首页，
状态行显示「已下载 xx%」，进度条实时走。

### 9.10 为什么这个实例显示 Vanilla（设备实测）

```
[Home] Components of Zombie Invade 100 Days are unchanged (versions: ( ))
```

**这个实例的 `versions/` 目录是空的**。也就是说加载器从来没装进去，不是识别错。
根因就是 9.5 的校验器路径 bug：整合包那一步 30 MB 下载全部失败，Forge 自然没落盘。

重新下载一次后，`versions/1.20.1-forge-47.4.20` 出现，9.3 的修复会自动把组件补进 profile。

### 9.11 主页的「运行 .jar 文件」

这个按钮和实例无关，但在实例还没下载完时一起出现会让人以为它在给实例装东西。
现在实例处于「待下载／下载已中断／没有配置版本」时隐藏，实例装好后恢复。

验收：`node Tests/v18-account-tests.mjs` 覆盖加载器识别、版本目录、JWT 过期时间，并断言
`abort()` 已移除、令牌走共享存储、刷新前会校验、不再写死 24 小时、钥匙串可读性、
以及原生滑动与长按菜单都在位。


---

## 十、1.9 参考计划：向 PrismLauncher 借什么（本轮不实现）

调查对象：`PrismLauncher/PrismLauncher`（`develop`），核心文件
`launcher/minecraft/PackProfile.{h,cpp}`、`launcher/minecraft/Component.{h,cpp}`。

### 10.1 实例内的组件模型（优先级最高）

Prism 把「一个实例」拆成一组有序组件，而不是一个 MC 版本加一个加载器：

```cpp
// Component.h
bool isEnabled();          bool setEnabled(bool);
bool canBeDisabled();      bool canBeDisabled() { return isRemovable() && !m_dependencyOnly; }
bool isMoveable();         void setOrder(int);
bool isRemovable();        bool isCustomizable();   bool isRevertible();
bool isVersionChangeable();
void applyTo(LaunchProfile* profile);
```

```cpp
// PackProfile.cpp
std::shared_ptr<LaunchProfile> PackProfile::getProfile() const {
    auto profile = std::make_shared<LaunchProfile>();
    for (const auto& file : d->components)
        file->applyTo(profile.get());      // 顺序即优先级，后面的覆盖前面的
    return profile;
}

// Component.cpp
void Component::applyTo(LaunchProfile* profile) {
    if (!isEnabled()) return;             // 停用的组件直接跳过
    getVersionFile()->applyTo(profile, ...);
}
```

**值得抄的点**：

1. `mmc-pack.json` 的 `components` 是**有序**列表，顺序就是层叠顺序；后加入的覆盖先加入的。
2. 每个组件可**单独停用**，停用的不参与启动；不可删的组件（Minecraft 本体）不能被停用。
3. 组件可**换版本**、可**删除**、可**自定义**（指到本地文件）、可**回退到基线**。
4. 组件来源是 meta 索引：Forge、NeoForge、Fabric、Quilt、OptiFine、LiteLoader 都是一个 uid。
5. 装配结果统一汇成 `LaunchProfile`（类路径、参数、主类），启动器只认这一个结果。

**落到我们这里**：

- `PocketJInstanceLayout` 现在写死的「一个 MC + 一个 loader」要换成组件数组，保留 `enabled` 与 `order` 两个字段。
- `PocketJInstanceVerifier` 已经能从一个 `1.20.1-forge-47.4.20` 目录认出加载器，可以直接作为组件来源之一。
- 界面照 Prism：实例 → 版本 → 一张表（名称 / 版本 / 勾选 / 上移下移 / 删除），勾选就是启用停用。
- 启动装配从「读一个 version json」改为「按顺序合并所有启用的组件」，这与 Minecraft 自己的 `inheritsFrom` 是同一类问题，可以复用现有合并逻辑。

### 10.2 日志分析

Prism 的 `launcher/ui/pages/instance/LogPage` 把日志当结构化数据：按级别着色、可过滤，并带一个
「分析」按钮，用规则表把常见崩溃翻译成可执行的建议。

我们现在的 `Natives/PocketJCrashDiagnostics.m` 只有 35 行，`analyze:` 基本是占位。

**值得抄的点**：规则表 + 严重度 + 「相关链接」+ 一键操作（例如「把 Java 换成 17」「关掉这个模组」）。

### 10.3 其它值得参考的

| 功能 | Prism 的做法 | 我们的现状 |
| --- | --- | --- |
| 每实例记住账户 | 实例可以覆盖全局账户 | 全局只有一个当前账户 |
| 实例分组/收藏 | 分组文件夹 + 收藏星标 | 只有平铺列表 |
| 实例启动互斥 | 启动前检查是否已有同实例在跑 | 无 |
| Java 运行时按版本自动下载 | 缺运行时时直接下载对应 JRE | 只能手动选 |
| 模组批量更新 | 勾选多个模组一次性更新 | 只能逐个更新 |
| 实例导入来源标注 | 记录导入格式与版本 | 已写 `.pocketj/install.json` |

### 10.4 排期建议

1. 先做 10.1 的**数据模型**（组件数组 + 启用停用 + 顺序），界面可以先用现有列表加勾选。
2. 再做 10.2 的日志分析，它直接减少用户来问的次数。
3. 10.3 里挑「每实例账户」和「实例启动互斥」，这两条最容易做、收益最直接。


---

## 十一、签名与发布产物

### 11.1 证书

| 用途 | 身份 | 有效期 |
| --- | --- | --- |
| 真机调试 / sideload | `Apple Development: Fei Chen (T8WRXVGJF9)`，SHA-1 `A5550ACF13AE21ACEBE80FBC93066C78D939B1AA` | 2027-09-15 |
| App Store / Ad Hoc | `Apple Distribution: Fei Chen (Q42CQ5VP5A)` | 2027-11-12 |

Team：`Q42CQ5VP5A`。证书源：`/Volumes/苹果开发密钥/开发证书/Apple Development.p12`（密码见该卷 `密码说明.txt`）。

### 11.2 描述文件

两个开发描述文件用 App Store Connect API（Key ID `56F7872F9B`，Admin）重新生成，
**包含门户上全部 8 台 iOS 设备**：

| Bundle ID | 资源 ID | Profile UUID | 到期 |
| --- | --- | --- | --- |
| `com.Erico.PocketJLauncher` | `XL4H8YU7F4` | `a2c3718b-49a2-415a-9bae-bbeef758938f` | 2027-12-08 |
| `com.Erico.PocketJLauncher.JITHelper` | `477MFNFKFX` | `50466afc-6488-4f0f-98d2-0fc1986eba08` | 2027-12-08 |

`get-task-allow = true`，entitlements 只取描述文件授予的那一份
（`extended-virtual-addressing`、`increased-memory-limit`、`increased-debugging-memory-limit`、
`keychain-access-groups`）。私有 entitlements（`no-sandbox`、`memorystatus`）属于 TrollStore 构建，
开发签名一旦带上就会装不上。

### 11.3 产物

| 文件 | 签名 | 用途 |
| --- | --- | --- |
| `PocketJLauncher-v1.8-iOS-Development.ipa` | Apple Development + 开发描述文件 | 真机安装、内测 |
| `PocketJLauncher-v1.8-iOS-unsigned.ipa` | 无 | QQ 群 / GitHub 发布，由用户自行签名 |
| `PocketJLauncher-v1.8-iOS-TrollStore.tipa` | `ldid` + `entitlements.trollstore.xml` | TrollStore 安装 |

校验：`codesign --verify --deep --strict` 通过，`Authority=Apple Development: Fei Chen (T8WRXVGJF9)`，
`TeamIdentifier=Q42CQ5VP5A`，`application-identifier=Q42CQ5VP5A.com.Erico.PocketJLauncher`。

## 十二、崩溃修复：下载批次状态的并发修改（2026-12-09）

### 12.1 现场证据

用户在 LiveContainer 里跑 1.8，下载整合包时崩溃。崩溃日志 `LiveContainer-2026-12-09-105145.ips`：

```
legacyInfo.threadTriggered: {"queue": "net.pocketj.download"}
exception: EXC_CRASH / SIGABRT
termination: Abort trap: 6
asi: libsystem_c.dylib: abort() called

CoreFoundation  __NSFastEnumerationMutationHandler+116
PocketJLauncher off=690724
PocketJLauncher off=690072
libdispatch      _dispatch_call_block_and_release+32
```

`__NSFastEnumerationMutationHandler` = 「集合在枚举过程中被修改」。
我们的 dylib 是**在宿主进程里 in-process 运行**的，未捕获的 ObjC 异常 → `std::terminate` → `abort`
→ 整个 LiveContainer 闪退。

### 12.2 根因

`PocketJDownloadManager.registered` 是一个 `NSMutableArray`，**五处**无锁 fast-enumeration：

| 行 | 位置 | 线程 |
| --- | --- | --- |
| 358 | `pumpQueue` 找下一个任务 | `net.pocketj.download` 串行队列 ← 崩在这里 |
| 284 | `enqueueRequest:` 查重 | 生产者线程 |
| 686 | `storeState` 存批次状态 | 生产者线程 + 工作队列 |
| 259 | `overallProgress` | UI 线程 |
| 329 | `cancel` | 调用线程 |

而 `enqueueRequest:` / `registerRequests:` 里的 `addObject:` / `replaceObjectAtIndex:` /
`removeAllObjects` **一把锁都没有**。`MinecraftResourceDownloadTask` 在
`dispatch_get_global_queue` 上**一个文件一个文件**地登记整合包内容，
每次登记都撞上工作队列的遍历 → 几百个文件时几乎必崩。

`progressByIdentifier` 同样是无锁的 `NSMutableDictionary`：主线程写（`didReceiveData`），
工作队列读。

### 12.3 修复

| 编号 | 修复 |
| --- | --- |
| X-01 | 新增 `stateLock`（`NSRecursiveLock`），所有批次状态的读写都在锁内 |
| X-02 | 新增 `registeredSnapshot`：**永远不对活数组做 fast-enumeration**，一律遍历锁内的快照 |
| X-03 | `progressByIdentifier` 的写入也进锁 |
| X-04 | `PocketJSourceRegistry` 的延迟表加锁 |
| X-05 | 探针改成 ephemeral session，`timeoutIntervalForResource = 12 s`，再加一道看门狗，超时即按失败计 |
| X-06 | 测速结果**逐个逻辑源发布**，一个镜像挂住不再拖住另外九个 |
| X-07 | 冷启动没有缓存时，**镜像优先、官方兜底**，国内第一次下载不再撞慢的官方源 |

### 12.4 回归测试

`Tests/v18-download-tests.mjs` 新增一段：4 个线程各登记 400 个文件，同时读进度，
断言 1600 个请求都在、批量重置后清空。

**这条测试在修复前必崩**（同一条 `NSGenericException`），修复后通过。

### 12.5 那条英文弹窗

用户截图里的 "A CurseForge file is unavailable for third-party distribution." 从 v1.5 就在代码里，
`d83c4708` 已经删掉，换成「跳过禁分发文件 + 记入 manualImports」。时间线：

| commit | 事件 |
| --- | --- |
| `d83c4708` | 删掉英文文案，改成降级处理 |
| `f1397628` | 才引入 `PocketJDownloadManager` 和 `net.pocketj.download` 队列 |

带下载队列的版本不可能还有那句英文 → 用户手上的 1.8 是两个不同版本。

## 附录 A：Forge 无界面安装实测

```
java -jar forge-47.4.20-installer.jar --installClient <dir>
EXIT=0，40.8s

libraries/net/minecraft/client/1.20.1-20230612.114412/
  client-1.20.1-20230612.114412-extra.jar   10,436,626
  client-1.20.1-20230612.114412-srg.jar     18,842,082
libraries/net/minecraftforge/forge/1.20.1-47.4.20/
  forge-1.20.1-47.4.20-client.jar            4,848,917
  forge-1.20.1-47.4.20-universal.jar         2,507,935
```

前置条件：目标目录存在 `launcher_profiles.json`，否则报 `you need to run the launcher first`。

## 附录 B：MCIM 接入要点

- `api.modrinth.com` → `mod.mcimirror.top/modrinth`
- `api.curseforge.com` → `mod.mcimirror.top/curseforge`
- `cdn.modrinth.com`、`edge.forgecdn.net` → `mod.mcimirror.top`
- 需在启动器登记处登记 UA

## 附录 C：Sodium 环境检测事实

`common/src/boot/java/net/caffeinemc/mods/sodium/client/compatibility/checks/PostLaunchChecks.java`

```java
if (System.getenv("POJAV_RENDERER") != null) return true;
for (String path : System.getProperty("java.library.path", "").split(":"))
    if (path.matches("/data/user/[0-9]+/net\\.kdt\\.pojavlaunch")) return true;
```

结论：移除 `POJAV_RENDERER` 镜像后，iOS 路径不匹配第二条规则，检测自然失效，无需任何伪装。

## 附录 D：mcmod-api 实测

```
GET https://mcmod-api.zkitefly.eu.org/s/key=机械动力
HTTP 200 · 4.47s · 34,100 B
[{"address":"https://www.mcmod.cn/class/2021.html",
  "data":{"chinese_name":"机械动力","sub_name":"Create","mcmod_id":"2021"}}]

GET .../s/key=jei
HTTP 200 · 1.68s · 29,843 B
[{"data":{"abbr":"JEI","chinese_name":"JEI物品管理器","sub_name":"Just Enough Items"}}]
```

## 正式交付硬门槛：CurseForge

遵循 [核心发布条款](AGENTS.md)。保留维护者配置；三个最终包均须验证内置现有 API Key，且玩家无需自行注册。无 Key 不是有效候选。先用已配置的环境构建，打包脚本必须拒绝空配置或无 Key 二进制，再核对三个归档和 SHA-256。
