# PocketJ iOS v1.8 实施计划

基线：`iOS版本/v1.8`（由 v1.7 改名，`HEAD 025c8371`）。v1.7 源码归档在 `iOS版本/Archives/v1.7.tar.gz`。

本文是 v1.8 的唯一任务清单。所有条目带编号，提交信息、验收记录、日志引用统一用编号。

## 维护规则

- `- [ ]` 未开始，`- [x]` 已完成，`- [~]` 进行中，`- [!]` 阻塞（必须在条目末尾写明阻塞原因）。
- 完成一条必须补「验收」结果：命令、真机日志片段、或产物哈希。没有证据不算完成。
- 需求变更直接改本文，不另开文档；废弃条目移到文末「已否决」并写明理由。
- 条目一旦开工，编号不重排。

---

## 一、核心认知：整合包到底是什么

后续所有实现都以此为准。

一个整合包 = 四层信息的组合：

| 层 | 内容 | 缺失后果 |
| --- | --- | --- |
| 组件声明 | MC 版本、loader 类型与**精确版本**、Java 版本要求 | loader 装错版本，启动即崩 |
| 文件清单 | 项目 ID、文件 ID、下载地址、SHA-1/SHA-256、安装路径、必需/可选 | 缺文件或版本错，进游戏崩 |
| 覆盖层 overrides | `config/`、`scripts/`、`defaultconfigs/`、自定义 jar、键位、资源包 | 能启动但行为不对 |
| 运行时约束 | 内存建议、客户端/服务端区分、第三方分发限制 | 装完跑不动或直接装不了 |

因此"指定版本 + 装模组"只是第 1、2 层。真正决定成败的是：

1. **loader 必须按清单里的精确版本安装**，不能"这个 MC 版本最新的 Forge"。
2. **文件清单里的哈希必须校验**，否则中途失败的文件会让游戏在半途崩。
3. **被作者禁止第三方分发的文件拿不到**，只能降级为手动导入，不能整包失败。
4. **覆盖层必须在文件装完之后写入**，否则会被解压覆盖。

---

## 二、现状诊断（证据）

| 编号 | 现象 | 证据 | 结论 |
| --- | --- | --- | --- |
| D-01 | Forge 1.20.1 启动崩在 `MinecraftLocator.scanMods`，报三个 jar 不存在 | `latestlog (3).txt:3806` | 安装器 processor 未跑完，我们仍判定安装成功 |
| D-02 | 安装成功判定只检查 versions 目录出现 json | `Natives/LauncherProfilesViewController.m:522-543` | 缺少产物校验 |
| D-03 | Sodium 0.8 报「using PojavLauncher 不受支持」 | `latestlog (4).txt:4854`、Sodium `PostLaunchChecks.isUsingPojavLauncher()` | 我们镜像了 `POJAV_RENDERER`，属自伤 |
| D-04 | 每个实例各存一份 libraries/assets | `Natives/MinecraftResourceDownloadTask.m:299` 以 `POCKETJ_GAME_DIR` 为根 | 空间成倍浪费，版本目录混乱 |
| D-05 | CurseForge 单文件被禁导致整包失败 | 用户反馈原文 | 无逐文件降级 |
| D-06 | Prism 导出包导入后无游戏文件 | `Natives/PocketJArchiveService.m:134` 只认 `.minecraft`/根目录 | 不认 `minecraft/` 布局 |
| D-07 | DDI 哈希写死在固定 commit | `Natives/PocketJDiskImageManager.m:37-63` | 上游更新即校验失败 |
| D-08 | 本地库无哈希时静默放行 | `latestlog (4).txt:170-171` | 完整性校验有洞 |
| D-09 | 实例名与实际 loader 版本不一致（0.19.3 / 0.20.1） | `latestlog (4).txt:4796` | 目录名不参与版本决策，但会误导用户 |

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
    ├── mmc-pack.json              MC 版本 + loader 组件（唯一权威来源）
    ├── minecraft/                 游戏目录｜mods config saves options.txt
    └── .pocketj/                  PocketJ 私有：渲染器、Java、校验状态、安装记录
```

原则：

- **共享层只有一份**：`libraries`、`assets`、`meta` 不进实例。
- **实例目录可被 Prism 直接导入**：`instance.cfg` + `mmc-pack.json` + `minecraft/` 就是标准。
- **`.pocketj/` 不参与游戏**，删除不破坏实例，只丢我们的缓存。
- **旧的每实例 libraries 迁移时上提**，同卷 rename，不复制。

---

## 四、阶段 0：安装正确性

目标：装得对、跑得起来。不解决这一层，其他优化都是给坏流程加速。

### P0-01 Forge / NeoForge 改无界面安装

- [ ] 安装改走 `java -jar <installer>.jar --installClient <gameDir>`，不再起 AWT 窗口、不再模拟回车
- [ ] 目标目录缺 `launcher_profiles.json` 时自动写入最小骨架 `{"profiles":{},"settings":{},"version":2}`
- [ ] 捕获安装器 stdout/stderr，实时映射为进度阶段
- [ ] 以退出码为准，非 0 直接失败并展示安装器原始输出尾部
- [ ] 安装器支持 `--mirror <URL>` 时，按下载源设置传入镜像

验收：本机 `forge-1.20.1-47.4.20` 安装 40s 完成，产出 `client-*-srg.jar`、`client-*-extra.jar`、`forge-*-client.jar`（已实测通过，见附录 A）。

### P0-02 加载器产物校验

- [ ] 安装后解析 version json，逐项检查 `libraries` 声明文件存在且非空
- [ ] Forge/NeoForge 额外检查 processor 产物（srg / extra / client）
- [ ] 校验失败不写入 profile，弹「安装未完成」并提供「重新安装」
- [ ] 版本 json 与 `mmc-pack.json` 的组件版本必须一致，不一致视为安装失败

验收：人为删掉 `client-*-srg.jar` 后启动，必须在启动前拦住并明确指到缺失文件。

### P0-03 启动前依赖校验

- [ ] 启动前按 version json 校验 `libraries`、`assets` 索引、client jar
- [ ] 有哈希的必须校验；本地无哈希的库记录为「未校验」而不是「通过」
- [ ] 缺失走补全下载，补不到则中止并列出清单
- [ ] 校验结果缓存到实例，资源变更后失效

### P0-04 去掉 POJAV_RENDERER 环境镜像

- [ ] `Natives/PocketJEnvironment.c` 不再把 `POCKETJ_RENDERER` 写入 `POJAV_RENDERER`
- [ ] 保留读取回退（老配置仍能读）
- [ ] 确认 `JavaApp/libs/lwjgl` 两处读取在 iOS 上不生效（`Platform.LINUX` 分支 + `"opengles2"` 判断），改动后渲染无回归

验收：`1.21.11 + Fabric + Sodium 0.8` 不再报 Pojav 检测错误；MobileGlues 下若仍因 GL 版本失败，报错必须是 GL 能力而不是启动器身份。

### P0-05 渲染器能力提示

- [ ] 检测到 Sodium/Iris 且当前渲染器为 MobileGlues/ANGLE 时，启动前提示 GL 版本不满足
- [ ] 引导切换到 Mesa/Zink 渲染器，或说明该模组组合不支持
- [ ] 提示只出现一次，可「不再提示」

### P0-06 整合包文件级容错

- [ ] CurseForge `isAvailable:false` 或 API 无下载地址的文件逐条登记为「需手动导入」
- [ ] 其余文件照常下载，不回滚
- [ ] 手动导入支持从「文件」App 选择 jar，校验 SHA-1 后归位
- [ ] 清单页显示：文件名、项目页直链、目标版本、缺失原因
- [ ] 全部归位才允许标记完成

验收：构造含 1 个被禁文件的包，装完后实例可用，缺失项可一键打开项目页。

---

## 五、阶段 1：目录重构与迁移

### P1-01 共享运行库

- [ ] `libraries`、`assets`、`meta` 上提到 `<AppData>` 根
- [ ] 资源解析统一走「共享根」，实例只解析 `minecraft/`
- [ ] 保留旧路径读取兼容一个版本周期

### P1-02 实例元数据标准化

- [ ] 新实例写 `instance.cfg` + `mmc-pack.json` + `minecraft/`
- [ ] `mmc-pack.json` 成为版本权威来源，`versions/` 仅作兼容产物
- [ ] 保留 `.pocketj/` 存渲染器、Java、校验状态

### P1-03 老实例迁移

- [ ] 首次启动检测旧布局（实例根含 `versions/`、`libraries/`、`assets/`）
- [ ] 库与资源上提为符号链接或硬链接，失败则保留原样继续运行
- [ ] 迁移写入日志章节 `[Migration]`，可回滚
- [ ] 迁移失败不得阻止启动

### P1-04 完整性检查改为清单驱动

- [ ] 有 manifest（CF/mrpack/Prism）：按 manifest 校验
- [ ] 整包（自带 `versions/`、`libraries/`）：按自带 version json 校验
- [ ] 裸游戏目录：按 `versions/<id>/<id>.json` 校验
- [ ] 不再假设固定目录列表

---

## 六、阶段 2：下载器与镜像

### P2-01 统一下载器

- [ ] 单一下载器承载：游戏文件、库、资源、模组、整合包、loader 安装器
- [ ] 并发上限 4–6，可配置
- [ ] 断点续传，跨启动恢复
- [ ] 每文件校验（Mojang SHA-1、Forge/NeoForge SHA-1/SHA-256、Modrinth/CF SHA-1）
- [ ] 失败重试 3 次后切换下一个源
- [ ] 下载前登记全部任务，避免进度先到 100%

### P2-02 源解析器

- [ ] 每个逻辑源维护候选 URL 列表
- [ ] 启动后与首次下载前做轻量探测，按实测吞吐排序，结果缓存 6 小时
- [ ] 支持「自动 / 官方 / 镜像」三档设置
- [ ] 任一源连续失败两次自动降级并记录

### P2-03 镜像接入

- [ ] Mojang：manifest、libraries、assets（BMCLAPI）
- [ ] Forge / NeoForge：maven（BMCLAPI）
- [ ] Fabric / Quilt：meta 与 maven（BMCLAPI）
- [ ] Java 运行时：随包内置，不联网下载
- [ ] CurseForge / Modrinth：API 与 CDN（MCIM `mod.mcimirror.top`）
- [ ] DDI：沿用现有 9 源逻辑
- [ ] 全部镜像默认开启，可在设置关闭

注意：BMCLAPI 在开发机不可达（`000`），必须靠运行时探测，不能写死。

### P2-04 界面

- [ ] 不新增一级 Tab
- [ ] 安装页顶部显示「总进度 / 当前文件 / 剩余数量」
- [ ] 仅当并发任务 ≥2 时，显示「下载 (n)」入口，点开为 sheet
- [ ] 任务项支持暂停、取消、重试

---

## 七、阶段 3：整合包全格式

### P3-01 格式识别

- [ ] CurseForge `manifest.json`
- [ ] Modrinth `modrinth.index.json`
- [ ] MultiMC/Prism `mmc-pack.json` + `instance.cfg` + `minecraft/`
- [ ] HMCL 导出（`.minecraft` 或 `versions/` 根）
- [ ] 整包（含 `libraries/`、`assets/` 的完整目录）
- [ ] MCBBS 格式
- [ ] 裸 zip（仅 mods/config）

### P3-02 安装流水线

- [ ] 解析清单 → 校验格式 → 解析 loader 与 MC 版本
- [ ] 安装 loader（走 P0-01）
- [ ] 下载文件清单（走 P2-01）
- [ ] 写入 overrides（最后一步，避免被覆盖）
- [ ] 依赖补全：Fabric/Quilt 读 `depends`；Forge/NeoForge 读 `dependencies`
- [ ] 可选文件默认不装，提供开关
- [ ] 服务端专用文件不装进客户端

### P3-03 导入路径归一

- [ ] 单根 ZIP 自动剥离公共前缀
- [ ] `./` 前缀、`__MACOSX`、`.DS_Store` 忽略
- [ ] 拒绝原因细分：路径越界、符号链接、加密、超 4 GB、重复条目

### P3-04 实例命名与冲突

- [ ] 重名自动加后缀并提示
- [ ] 导入失败清理半成品目录
- [ ] 导入成功写入 `.pocketj/install.json`（来源、清单哈希、时间）

---

## 八、阶段 4：中文搜索

### P4-01 索引构建

- [ ] 数据源：MC百科中文名（需授权与署名），MCIM 译名兜底
- [ ] 字段：中文名、英文名、别名、拼音首字母、平台、项目 ID
- [ ] 体积目标 ≤ 3 MB（压缩后）
- [ ] 构建脚本进仓库，可复现

### P4-02 客户端检索

- [ ] 本地索引分片加载，首屏不阻塞
- [ ] 中文命中 → 项目 ID → 走正常安装流程
- [ ] 未命中回退英文检索（Modrinth/CurseForge）
- [ ] 拼音首字母可搜（`xdt` → 小地图）

### P4-03 索引更新

- [ ] 随版本内置一份
- [ ] 支持从 GitHub Release 拉取增量，离线可用
- [ ] 更新失败不影响搜索，只是不增新条目

---

## 九、阶段 5：互操作

- [ ] 导出 MultiMC/Prism zip（`instance.cfg` + `mmc-pack.json` + `minecraft/`）
- [ ] 导出 mrpack（仅声明文件，不打包二进制）
- [ ] 导入导出往返一致性测试

---

## 十、格式兼容矩阵

| 来源 | 清单文件 | 版本权威 | 覆盖层 | 状态 |
| --- | --- | --- | --- | --- |
| CurseForge | `manifest.json` | `minecraft.version` + `modLoaders` | `overrides/` | 待做 |
| Modrinth | `modrinth.index.json` | `dependencies` | `overrides/` | 已有，需加固 |
| Prism/MultiMC | `mmc-pack.json` | `components` | `minecraft/` | 待做 |
| HMCL | `versions/` 或 `.minecraft` | version json | 根目录 | 待做 |
| 整包 | version json | version json | 自身 | 待做 |
| MCBBS | `mcbbs.packmeta` | 内嵌 | 根目录 | 待做 |
| 裸 zip | 无 | 需用户指定 | 根目录 | 待做 |

---

## 十一、网络源矩阵

| 逻辑源 | 官方 | 镜像 | 校验 |
| --- | --- | --- | --- |
| 版本 manifest | piston-meta.mojang.com | BMCLAPI | 无 |
| 游戏库 | libraries.minecraft.net | BMCLAPI | SHA-1 |
| 资源文件 | resources.download.minecraft.net | BMCLAPI | SHA-1 |
| Forge | maven.minecraftforge.net | BMCLAPI | SHA-1 |
| NeoForge | maven.neoforged.net | 待验证 | SHA-1 |
| Fabric | meta.fabricmc.net / maven.fabricmc.net | BMCLAPI | SHA-1 |
| Quilt | meta.quiltmc.org | 待验证 | SHA-1 |
| CurseForge | api.curseforge.com / edge.forgecdn.net | MCIM | SHA-1 |
| Modrinth | api.modrinth.com / cdn.modrinth.com | MCIM | SHA-1 |
| DDI | raw.githubusercontent.com | jsDelivr / 代理 | 清单 Digest |

---

## 十二、回归与验收

- [ ] `Tests/run-addon-tests.sh` 通过
- [ ] `node Tests/*.mjs` 全部通过
- [ ] Release 构建成功，版本号与包内一致
- [ ] 真机：原版 1.20.1 冷启到首帧
- [ ] 真机：Fabric 1.21.11 冷启到首帧
- [ ] 真机：Forge 1.20.1 安装 + 冷启到首帧
- [ ] 真机：NeoForge 1.21.1 安装 + 冷启到首帧
- [ ] 真机：CurseForge 包导入（含 1 个被禁文件）
- [ ] 真机：mrpack 导入
- [ ] 真机：Prism 实例包导入
- [ ] 真机：整包导入
- [ ] 真机：断网续传
- [ ] 真机：切换镜像源后下载
- [ ] 签名诊断与 JIT 流程无回归

---

## 十三、风险与不做清单

| 项 | 结论 | 理由 |
| --- | --- | --- |
| 接入 PCL 后端 | 不做 | VB.NET/WPF、仅 Windows、自定义许可，无可用后端 |
| 复制 PCL/HMCL 代码 | 不做 | 许可不允许；只借鉴数据源与流程 |
| 统一到"PCL/HMCL 格式" | 不做 | 二者并未统一；以 Prism 容器为规范 |
| 绕过 CurseForge 分发限制 | 不做 | 作者明确禁止，只能手动导入 |
| 全量中文语义搜索 | 不做 | 需要服务端索引，成本与收益不匹配 |

已知风险：

- 目录重构影响所有路径解析（Java + native），必须有回退开关。
- 镜像可达性因网络而异，只能在真机验证。
- MC 百科授权未落地前，中文索引降级为「英文 + 少量人工整理」。

---

## 十四、变更记录

| 日期 | 变更 |
| --- | --- |
| 2026-12-06 | 初版，阶段 0–5 立项 |

---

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

- 域名替换：`api.modrinth.com` → `mod.mcimirror.top/modrinth`；`api.curseforge.com` → `mod.mcimirror.top/curseforge`；`cdn.modrinth.com`、`edge.forgecdn.net` → `mod.mcimirror.top`
- 需在启动器登记处登记 UA
- 中文查询只能命中本身含中文的元数据，中文搜索必须自带索引
