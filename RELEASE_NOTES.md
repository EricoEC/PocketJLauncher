# PocketJ Launcher v1.8

在 iPhone 和 iPad 上管理 Minecraft: Java Edition。一个游戏核心可以用于多个实例；同一实例可以保存多套加载器配置。

## 选择安装包

| 文件 | 适用场景 |
| --- | --- |
| `PocketJLauncher-v1.8-iOS-unsigned.ipa` | 用 AltStore、SideStore 等工具自行重签。主程序和 JIT Helper 需匹配。 |
| `PocketJLauncher-v1.8-iOS-TrollStore.tipa` | 仅限支持 TrollStore 的设备和系统。 |
| `SHA256SUMS.txt` | 把两个包和校验文件放到同一目录，运行 `shasum -a 256 -c SHA256SUMS.txt`。 |

覆盖安装前请备份重要世界和自定义控制布局。签名身份变化可能影响钥匙串访问；JIT 和内存权限由系统与签名共同决定。

> **CurseForge**：公开包不内置开发者的私人 API Key。需要官方密钥的搜索与下载入口可能不可用；可使用 Modrinth，或在私有构建中配置 `Natives/CurseForgeSecrets.local.h`。
> Public builds omit private CurseForge credentials. Key-dependent features may be unavailable; use Modrinth or configure your own key for a private build.

## 从实例开始

- 点「游戏」里的实例进入组件、模组、加载器、资源四个页面。创建运行配置时从兼容列表选择版本，不用手填版本号。
- 快速复制适合重新搭配模组，完整复制可以选择需要保留的数据。共享游戏核心和运行库，切回已安装版本时可直接复用。
- 资源页读取世界自己的 `icon.png`。同实例的运行配置可共享世界，但不同模组组合不一定能安全读取同一存档。
- 账户列表支持滑动刷新和长按操作；微软账户刷新时显示登录阶段。中文模组搜索结合本地别名和在线名称查询。

## 整合包与加载器

- 支持 Modrinth、CurseForge 清单和 Prism / MultiMC 组件识别。按清单选择游戏和加载器版本，在依赖就绪后应用覆盖文件。
- 受限文件单独列出，可从项目页面获取后批量导入。请核对版本，不要用名称相似的 JAR 代替。
- Forge / NeoForge 在本机生成客户端，显示处理阶段和耗时。暂停、取消会等待安全节点；如需重新打开应用，PocketJ 会继续校验安装结果。
- NeoForge 21.11.x 使用 Minecraft 原版加载画面，不显示狐狸动画。Forge 启动时按实际客户端文件名排除重复模块。iOS 跳过 FancyMenu 的 macOS 专用 Dock 图标；检测到 Physics Mod 3.0.14 的桌面 PhysX 不兼容时，可选择停用该模组，之后可重新启用。

## 下载与启动

- 自动选择、官方优先、镜像优先、仅官方四种策略。文件失败时可切换候选地址，校验通过才替换目标文件。
- 下载详情用圆环和描边对勾显示完成状态。未完成文件排在前面，两组各自保留原顺序。点文件可查看提供方和实际域名。
- 游戏资源默认按网络并发；弱网可在「设置 → 网络」切换单线程。iOS 26 及以上向系统申请后台持续处理，系统可能限制时长。JIT 和游戏启动等待回到前台。
- 普通启动默认跳过全面校验。想主动排查时使用「检查与修复实例」。对可识别的渲染模组组合，可在提示中选择停用指定文件，之后在模组管理中重新启用。

- 首页可打开对应的游戏诊断日志。历史记录仅保存在本机：正常退出的日志默认保留 7 天，可调整期限或关闭自动清理；异常退出和中断的日志保留至手动删除。

## 兼容性与反馈

第三方整合包、特殊 Forge 分支、光影和桌面原生库受设备内存与图形接口限制。若启动失败，请从游戏日志历史打开对应记录，并在 [Issues](https://github.com/EricoEC/PocketJLauncher/issues) 提供机型、系统、Minecraft、加载器、渲染器和复现步骤。请先移除账户标识、令牌和私人服务器地址。

---

## English

- Reuse installed cores and switch between loader profiles with separate mods and settings. Back up worlds before changing mod sets.
- Import Modrinth and CurseForge packs, inspect Prism components and supply restricted files through the system picker. Forge and NeoForge show local patch progress; pause and cancellation take effect at safe boundaries. Reopen PocketJ if prompted to finish verification.
- NeoForge 21.11.x uses the vanilla loading screen. Forge excludes the inherited client JAR from duplicate module discovery. Selected compatibility warnings offer reversible mod disabling.
- Inspect per-file sources and retries. Pending files stay above completed files. Automatic concurrency is the default; serial downloads are available in Network settings. Background execution on iOS 26+ depends on system approval.
- iOS skips FancyMenu’s macOS-only Dock icon. When incompatible desktop PhysX from Physics Mod 3.0.14 is detected, the launcher can offer to disable that mod reversibly.
- Open the relevant diagnostic log from the home screen. History stays on the device. Logs from normal exits are kept for seven days by default; change the period or turn off automatic cleanup. Logs from failed or interrupted launches are kept until manually deleted. Review logs for personal information before sharing.
- Re-sign the unsigned IPA with a compatible installer, or use the TIPA on supported TrollStore devices. Check the public packages against `SHA256SUMS.txt`. JIT availability depends on signing and OS support.
