#import "PocketJCompatPreflight.h"

@interface PJCompatIssue ()
@end

@implementation PJCompatIssue

- (instancetype)initWithSeverity:(PJCompatSeverity)severity
                        identifier:(NSString *)identifier
                             title:(NSString *)title
                            detail:(NSString *)detail
                        suggestion:(NSString *)suggestion {
    if ((self = [super init])) {
        _severity = severity;
        _identifier = [identifier copy];
        _title = [title copy];
        _detail = [detail copy];
        _suggestion = [suggestion copy];
    }
    return self;
}

- (NSString *)description {
    return [NSString stringWithFormat:@"<PJCompatIssue %@ %@>", self.identifier, self.title];
}

@end

@implementation PocketJCompatPreflight

+ (instancetype)shared {
    static PocketJCompatPreflight *preflight;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ preflight = [PocketJCompatPreflight new]; });
    return preflight;
}

#pragma mark - Version mapping

+ (NSString *)requiredLWJGLVersionForMinecraftVersion:(NSString *)minecraftVersion {
    NSString *version = minecraftVersion.lowercaseString ?: @"";
    if (!version.length) return @"3.3.3";
    if ([version hasPrefix:@"1."]) {
        NSArray *parts = [version componentsSeparatedByString:@"."];
        if (parts.count >= 2) {
            NSInteger minor = [parts[1] integerValue];
            NSInteger patch = parts.count >= 3 ? [parts[2] integerValue] : 0;
            // 1.20.5 switched the LWJGL version to 3.3.3.
            if (minor == 20 && patch >= 5) return @"3.3.3";
            return @"3.3.1";
        }
        return @"3.3.1";
    }
    // The 26.x line runs on the SDL3 based 3.4.1 bindings.
    return @"3.4.1";
}

+ (NSString *)activeLWJGLVersionForMinecraftVersion:(NSString *)minecraftVersion {
    NSString *required = [self requiredLWJGLVersionForMinecraftVersion:minecraftVersion];
    if ([required isEqualToString:@"3.4.1"]) return @"3.4.1";
    // The bundle carries a 3.3.3 build for the 1.20.5 and newer line. The
    // 1.20.1 line asks for 3.3.1, which is handled by disabling Sodium's own
    // version check instead of pretending the version is different.
    return @"3.3.3";
}

+ (NSString *)resolvedLWJGLVersionForMinecraftVersion:(NSString *)minecraftVersion
                                    declaredInManifest:(NSDictionary *)manifest
                                        pinnedVersion:(NSString *)pinnedVersion {
    // An instance can pin its own version, and a manifest that declares the
    // LWJGL version wins over the mapping table.
    if (pinnedVersion.length) return pinnedVersion;
    NSArray *libraries = [manifest[@"libraries"] isKindOfClass:NSArray.class]
        ? manifest[@"libraries"] : @[];
    for (NSDictionary *library in libraries) {
        if (![library isKindOfClass:NSDictionary.class]) continue;
        NSString *name = [library[@"name"] isKindOfClass:NSString.class] ? library[@"name"] : @"";
        if (![name isEqualToString:@"org.lwjgl:lwjgl"]) continue;
        NSString *version = [library[@"artifact"][@"version"] isKindOfClass:NSString.class]
            ? library[@"artifact"][@"version"] : @"";
        if (version.length) return version;
    }
    return [self requiredLWJGLVersionForMinecraftVersion:minecraftVersion];
}

+ (NSInteger)requiredJavaVersionForMinecraftVersion:(NSString *)minecraftVersion {
    NSString *version = minecraftVersion.lowercaseString ?: @"";
    if (!version.length) return 8;
    if ([version hasPrefix:@"1."]) {
        NSArray *parts = [version componentsSeparatedByString:@"."];
        if (parts.count >= 2) {
            NSInteger minor = [parts[1] integerValue];
            NSInteger patch = parts.count >= 3 ? [parts[2] integerValue] : 0;
            if (minor == 20 && patch >= 5) return 21;
            if (minor == 21) return 21;
            if (minor >= 17) return 17;
        }
        return 8;
    }
    return 25;
}

#pragma mark - Mods

+ (NSArray<NSString *> *)installedModNamesInGameDirectory:(NSString *)gameDirectory {
    if (!gameDirectory.length) return @[];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSFileManager *manager = NSFileManager.defaultManager;
    NSMutableArray<NSString *> *roots = [NSMutableArray arrayWithObject:gameDirectory];
    // Some layouts keep the mods next to the Minecraft directory.
    NSString *parent = [gameDirectory stringByDeletingLastPathComponent];
    if (parent.length) [roots addObject:parent];
    for (NSString *root in roots) {
        NSString *mods = [root stringByAppendingPathComponent:@"mods"];
        NSArray<NSString *> *entries = [manager contentsOfDirectoryAtPath:mods error:NULL];
        for (NSString *entry in entries) {
            if (![entry.pathExtension.lowercaseString isEqualToString:@"jar"]) continue;
            [names addObject:entry];
        }
    }
    return names;
}

+ (BOOL)modsContain:(NSArray<NSString *> *)names keyword:(NSString *)keyword {
    for (NSString *name in names) {
        NSString *lower = name.lowercaseString;
        if ([lower containsString:keyword]) return YES;
    }
    return NO;
}

+ (BOOL)needsSodiumLWJGLBypassInGameDirectory:(NSString *)gameDirectory
                              minecraftVersion:(NSString *)minecraftVersion
                                pinnedVersion:(NSString *)pinnedVersion {
    NSArray<NSString *> *mods = [self installedModNamesInGameDirectory:gameDirectory];
    if (![self modsContain:mods keyword:@"sodium"]) return NO;
    NSString *required = [self resolvedLWJGLVersionForMinecraftVersion:minecraftVersion
                                                   declaredInManifest:nil
                                                       pinnedVersion:pinnedVersion];
    NSString *active = [self activeLWJGLVersionForMinecraftVersion:minecraftVersion];
    return ![required isEqualToString:active];
}

#pragma mark - Preflight

+ (NSArray<PJCompatIssue *> *)checkGameDirectory:(NSString *)gameDirectory
                                 minecraftVersion:(NSString *)minecraftVersion
                                          loader:(NSString *)loader
                                   loaderVersion:(NSString *)loaderVersion
                                        renderer:(NSString *)renderer {
    NSMutableArray<PJCompatIssue *> *issues = [NSMutableArray array];
    NSArray<NSString *> *mods = [self installedModNamesInGameDirectory:gameDirectory];
    BOOL hasSodium = [self modsContain:mods keyword:@"sodium"];
    BOOL hasIris = [self modsContain:mods keyword:@"iris"];
    BOOL hasOptiFine = [self modsContain:mods keyword:@"optifine"];
    BOOL hasRendererMod = hasSodium || hasIris;

    // The desktop PhysX JNI binary in this specific pack cannot run on iOS.
    // Only inspect this variant, not sibling/parent mod folders.
    NSString *physics = @"physics-mod-3.0.14-mc-1.20.1-forge.jar";
    if ([loader.lowercaseString isEqual:@"forge"] && [minecraftVersion isEqual:@"1.20.1"] &&
        [NSFileManager.defaultManager fileExistsAtPath:[[gameDirectory stringByAppendingPathComponent:@"mods"] stringByAppendingPathComponent:physics]]) {
        [issues addObject:[[PJCompatIssue alloc] initWithSeverity:PJCompatSeverityCritical
            identifier:@"physx-desktop-3.0.14" title:@"Physics Mod 3.0.14 无法加载桌面版 PhysX"
            detail:@"该模组依赖 macOS 原生库，iOS 会拒绝加载。重新下载游戏资源无法解决。"
            suggestion:@"建议仅停用 Physics Mod，保留其他模组和存档。"]];
    }

    // 1. Sodium and the LWJGL version.
    if (hasSodium) {
        NSString *required = [self requiredLWJGLVersionForMinecraftVersion:minecraftVersion];
        NSString *active = [self activeLWJGLVersionForMinecraftVersion:minecraftVersion];
        if (![required isEqualToString:active]) {
            [issues addObject:[[PJCompatIssue alloc]
                initWithSeverity:PJCompatSeverityInfo
                        identifier:@"sodium-lwjgl"
                             title:@"已绕过 Sodium 的 LWJGL 版本检查"
                            detail:[NSString stringWithFormat:
                                @"Sodium 要求 LWJGL %@，当前使用 %@。", required, active]
                        suggestion:@"启动器已自动加入 -Dsodium.checks.issue2561=false，功能不受影响。"]];
        }
    }

    // 2. The renderer and the OpenGL version the game needs.
    BOOL mobileGlues = [renderer.lowercaseString containsString:@"angle"] ||
        [renderer.lowercaseString containsString:@"mobileglues"];
    // Auto selected MobileGlues in #6. Match the two base jars, not add-ons
    // such as Embeddium Extras, and never infer a specific GPU from a mod.
    if (mobileGlues || [renderer.lowercaseString isEqualToString:@"auto"]) {
        BOOL embeddium = NO, oculus = NO;
        for (NSString *jar in mods) {
            NSString *stem = jar.stringByDeletingPathExtension.lowercaseString;
            embeddium |= [stem rangeOfString:@"^embeddium($|[-_](mc|forge[-_]?)?[0-9])"
                                      options:NSRegularExpressionSearch].location != NSNotFound;
            oculus |= [stem rangeOfString:@"^oculus($|[-_](mc|forge[-_]?)?[0-9])"
                                   options:NSRegularExpressionSearch].location != NSNotFound;
        }
        if (embeddium && oculus) {
            [issues addObject:[[PJCompatIssue alloc]
                initWithSeverity:PJCompatSeverityWarning
                        identifier:@"metal-embeddium-oculus"
                             title:@"Embeddium 与 Oculus 同时启用时可能闪退"
                            detail:@"此组合在 MobileGlues / ANGLE 渲染下有进入世界时发生 Metal 驱动崩溃（AGXMetalG15）的报告。"
                        suggestion:@"建议先停用 Oculus 并关闭光影再试。若仍闪退，再停用 Embeddium 进行排查。"]];
        }
    }
    if (mobileGlues && [minecraftVersion.lowercaseString hasPrefix:@"1."]) {
        NSArray *parts = [minecraftVersion.lowercaseString componentsSeparatedByString:@"."];
        NSInteger minor = parts.count >= 2 ? [parts[1] integerValue] : 0;
        NSInteger patch = parts.count >= 3 ? [parts[2] integerValue] : 0;
        BOOL needsGL32 = (minor == 20 && patch >= 5) || minor >= 21;
        if (needsGL32) {
            [issues addObject:[[PJCompatIssue alloc]
                initWithSeverity:PJCompatSeverityWarning
                        identifier:@"renderer-gl-version"
                             title:@"当前渲染器的 OpenGL 版本可能不足"
                            detail:[NSString stringWithFormat:
                                @"Minecraft %@ 需要 OpenGL 3.2，ANGLE 路径通常只提供 OpenGL ES 3.0，"
                                @"会触发 GL_FRAMEBUFFER_INCOMPLETE_ATTACHMENT。", minecraftVersion]
                        suggestion:@"在实例设置里把渲染器改为 Mesa/Zink，或改用较低版本的 Minecraft。"]];
        }
    }

    // 3. Mesa Zink and the vertex attribute conversion.
    BOOL zink = [renderer.lowercaseString containsString:@"osmesa"] ||
        [renderer.lowercaseString containsString:@"zink"];
    if (zink && hasRendererMod) {
        [issues addObject:[[PJCompatIssue alloc]
            initWithSeverity:PJCompatSeverityWarning
                    identifier:@"zink-vertex-format"
                         title:@"Zink 与渲染模组可能无法创建管线"
                        detail:@"SPIRV-Cross 无法把 ushort3 顶点属性转换为有符号整型，"
                            @"管线创建失败后会在 libOSMesa 内部触发原生崩溃。"
                    suggestion:@"换用 MobileGlues 或 ANGLE 渲染器，或暂时移除 Sodium/Iris。"]];
    }

    // 4. Known conflicting mod combinations.
    if (hasSodium && hasOptiFine) {
        [issues addObject:[[PJCompatIssue alloc]
            initWithSeverity:PJCompatSeverityWarning
                    identifier:@"sodium-optifine"
                         title:@"Sodium 与 OptiFine 冲突"
                        detail:@"两者会同时修改渲染管线，常见结果是黑屏或崩溃。"
                    suggestion:@"二选一，保留其中一个。"]];
    }
    if (hasIris && !hasSodium) {
        [issues addObject:[[PJCompatIssue alloc]
            initWithSeverity:PJCompatSeverityWarning
                    identifier:@"iris-without-sodium"
                         title:@"Iris 需要 Sodium"
                        detail:@"只安装 Iris 时启动器无法保证其渲染管线正常工作。"
                    suggestion:@"同时安装匹配版本的 Sodium。"]];
    }

    // 5. The Java version the release needs.
    NSInteger requiredJava = [self requiredJavaVersionForMinecraftVersion:minecraftVersion];
    if (requiredJava >= 21 && minecraftVersion.length) {
        [issues addObject:[[PJCompatIssue alloc]
            initWithSeverity:PJCompatSeverityInfo
                    identifier:@"java-version"
                         title:[NSString stringWithFormat:@"需要 Java %ld", (long)requiredJava]
                        detail:[NSString stringWithFormat:
                            @"Minecraft %@ 至少需要 Java %ld。", minecraftVersion, (long)requiredJava]
                    suggestion:@"启动器会自动选择合适的运行时，无需手动设置。"]];
    }

    return issues;
}

+ (NSArray<PJCompatIssue *> *)userVisibleIssues:(NSArray<PJCompatIssue *> *)issues {
    NSMutableArray<PJCompatIssue *> *visible = [NSMutableArray array];
    for (PJCompatIssue *issue in issues) {
        if (issue.severity == PJCompatSeverityInfo) continue;
        [visible addObject:issue];
    }
    [visible sortUsingComparator:^NSComparisonResult(PJCompatIssue *a, PJCompatIssue *b) {
        if (a.severity == b.severity) return NSOrderedSame;
        return a.severity > b.severity ? NSOrderedAscending : NSOrderedDescending;
    }];
    return visible;
}

@end
