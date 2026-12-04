# PocketJ iOS v1.7 日志调查与修复计划

基线为 `iOS版本/v1.6`，修改在 `iOS版本/v1.7`。下载目录中的四份日志和截图作为只读证据，文档只引用必要片段。`latestlog.txt` 和 `latestlog.old.txt` 内容并非逐字节相同，但缺失的三个 JAR 和退出栈一致，归为同一故障。

| 样本 | 已确认 | v1.7 处理及验收 |
| --- | --- | --- |
| `latestlog.txt`、`latestlog.old.txt` | `sponge-mixin`、`intermediary` 和 Fabric Loader 的 JAR 均被 classpath 跳过，随后报告 `ClassNotFoundException: net.fabricmc.loader.impl.launch.knot.KnotClient`。官方 Loader 0.20.1 JAR 包含该类，官方配置未声明该库的文件大小。旧队列等网络响应才登记未知大小的任务，可能在任务启动前便把进度标为完成。 | 下载前登记全部任务，文件移动并校验成功才计为完成，恢复中断的下载时继续检查缺失项。Fabric Loader JAR 还要能读取配置指定的入口类。用 `1.21.11 + Fabric 0.20.1` 冷启和中断续跑，确认三个依赖入齐并到达首帧。 |
| `latestlog 2.txt:3914` | Forge 1.20.1 / 47.4.29 在 `ebe.mixins.json:LevelRendererMixin` 的 `addPostRebuildTask` 注入失败时退出，栈中同时出现 OptiFine。日志不足以证明 OptiFine 单独导致冲突。 | 增加明确诊断。固定存档、Forge 与渲染器，用原模组组合复现，再单独停用 EBE，最后验证 EBE 单开与 EBE + OptiFine。依据结果选兼容版本或替代模组。 |
| `latestlog 3.txt:3729–3732` | iPhone 11 / iOS 27.2 反复报 `Failed to add observer`。本地 v1.6 IPA 和 TIPA 内都有匹配 Helper 的 `.appexpt`，用户安装后的签名与系统注册状态未知。 | 新增包内声明和可执行文件校验，区分扩展校验、发现、Helper 启动、XPC 连接和请求阶段，并记录错误域和错误码。在同系统分别验证开发签名与用户原侧载方式。若只有侧载失败，比较安装工具处理后的包标识、扩展点绑定、嵌套签名和系统注册日志。 |
| `截屏2026-12-03 下午8.30.40.png` | 用户描述 Minecraft 1.21.11 首次黑屏，划掉后台后重进报错。截图没有首启日志或退出报告，不能确认是否与缺失依赖有关。 | 加入 `[Startup]` 时间戳，覆盖窗口、Runtime、JVM、JNI、渲染器、首帧和退出。分别保留第一次及重开的日志，按停留阶段决定检查资源、JVM/JNI、图形呈现或系统终止原因。 |
| 更新提示反馈 | 首页横幅直接读取 release 缓存，点击又按手动查询处理，导致它绕过跳过和延后。旧代码只保存最近一次跳过的版本。 | 跳过按规范化版本保留历史并兼容旧记录。延后立即隐藏横幅及弹窗三小时，手动查询仍可查看。验收覆盖刷新、切前台、重启、别名 `v1.7.0`、新版本和离线缓存。 |

`hw.cpufrequency` 查询、`minVersion` 警告和反馈页的 `sandbox_extension_issue_file` 在样本中不是确立退出因果的最后错误。复测反馈入口时，单独记录链接是否成功打开。

通用 iOS Release 构建返回 `** BUILD SUCCEEDED **`。从产物读取主 App 和 JIT Helper 的显示版本及构建号均为 `1.7`，并核对了 Helper 可执行文件、扩展点、StikJIT、本机配对模块及主程序的 `_main`。更新提示、启动状态、加载项诊断和下载进度回归已通过。真机验收按上表逐项记录。

上游参考

- [Fabric Loader 0.20.1 Maven 发布目录](https://maven.fabricmc.net/net/fabricmc/fabric-loader/0.20.1/)
- [Fabric 官方 1.21.11 / 0.20.1 配置](https://meta.fabricmc.net/v2/versions/loader/1.21.11/0.20.1/profile/json)
- [Apple 的 ExtensionFoundation 扩展点定义](https://developer.apple.com/documentation/extensionfoundation/appextensionpoint/definition)
