# PocketJ iOS 核心发布条款

- 保留维护者的 CurseForge API Key；未经维护者明确指示，不得删除、清空、替换 `Natives/CurseForgeSecrets.local.h`，也不得将无 Key 构建当成正式包交付。清理目录时该文件不是垃圾。
- 正式交付的自签 IPA、TrollStore TIPA、已签 IPA 必须全部内置维护者配置的现有 Key。缺失时从维护者配置恢复并重编；配置无法恢复就停止交付。不得要求玩家自行注册补救。不要在源码仓库、日志或说明中写入密钥原文。
- 验收三个包中的最终可执行文件和 SHA-256；验证 CurseForge 实际搜索或记录阻塞。只有维护者可以更改这条发布约定。
