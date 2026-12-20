#include "PocketJEnvironment.h"
#import "PocketJSharedResources.h"
#include <CommonCrypto/CommonDigest.h>
#include <errno.h>
#include <stdio.h>
#if __has_include(<sys/clonefile.h>)
#include <sys/clonefile.h>
#define PJ_HAS_CLONEFILE 1
#else
#define PJ_HAS_CLONEFILE 0
#endif

static NSString *const PocketJSharedErrorDomain = @"PocketJ.Shared";
static NSString *const PocketJSharedLogName = @".pocketj-migration.log";
static NSString *const PocketJSharedJournalName = @".pocketj-migration-journal.json";

@implementation PocketJSharedResources

#pragma mark - Helpers

+ (NSError *)errorWithCode:(NSInteger)code message:(NSString *)message {
    return [NSError errorWithDomain:PocketJSharedErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"共享资源操作失败。"}];
}

+ (nullable NSString *)effectiveHome:(nullable NSString *)homePath {
    if (homePath.length > 0) return homePath;
    const char *env = PocketJGetEnv("POCKETJ_HOME");
    if (!env || !env[0]) return nil;
    return @(env);
}

+ (BOOL)isSafeIdentifier:(NSString *)identifier {
    if (![identifier isKindOfClass:NSString.class] || identifier.length == 0) return NO;
    if ([identifier isEqualToString:@"."] || [identifier isEqualToString:@".."]) return NO;
    if ([identifier containsString:@"/"] || [identifier containsString:@"\\"]) return NO;
    if ([identifier rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return NO;
    return YES;
}

+ (BOOL)isSafeRelativePath:(NSString *)relativePath {
    if (![relativePath isKindOfClass:NSString.class] || relativePath.length == 0) return NO;
    if ([relativePath hasPrefix:@"/"] || [relativePath hasPrefix:@"\\"]) return NO;
    if ([relativePath containsString:@"\\"]) return NO;
    for (NSString *component in [relativePath pathComponents]) {
        if ([component isEqualToString:@".."] || [component isEqualToString:@"."]) return NO;
    }
    return YES;
}

+ (nullable NSDictionary *)readJSONDictionaryAtPath:(NSString *)path {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length) return nil;
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    return [parsed isKindOfClass:NSDictionary.class] ? parsed : nil;
}

+ (BOOL)writeJSONObject:(id)object toPath:(NSString *)path error:(NSError **)error {
    NSData *data = [NSJSONSerialization dataWithJSONObject:object
                                                   options:NSJSONWritingPrettyPrinted
                                                     error:error];
    if (!data) return NO;
    NSString *parent = [path stringByDeletingLastPathComponent];
    if (parent.length > 0 &&
        ![NSFileManager.defaultManager createDirectoryAtPath:parent
                                 withIntermediateDirectories:YES
                                                  attributes:nil
                                                       error:error]) {
        return NO;
    }
    return [data writeToFile:path options:NSDataWritingAtomic error:error];
}

#pragma mark - Shared Directories

+ (nullable NSString *)sharedRootForHome:(NSString *)homePath {
    NSString *home = [self effectiveHome:homePath];
    if (!home.length) return nil;
    return [home stringByAppendingPathComponent:@"shared"];
}

+ (nullable NSString *)sharedRoot {
    return [self sharedRootForHome:nil];
}

+ (nullable NSString *)sharedLibraryRootForHome:(NSString *)homePath {
    NSString *root = [self sharedRootForHome:homePath];
    return root.length ? [root stringByAppendingPathComponent:@"libraries"] : nil;
}

+ (nullable NSString *)sharedLibraryRoot {
    return [self sharedLibraryRootForHome:nil];
}

+ (nullable NSString *)sharedAssetRootForHome:(NSString *)homePath {
    NSString *root = [self sharedRootForHome:homePath];
    return root.length ? [root stringByAppendingPathComponent:@"assets"] : nil;
}

+ (nullable NSString *)sharedAssetRoot {
    return [self sharedAssetRootForHome:nil];
}

+ (nullable NSString *)sharedVersionsRootForHome:(NSString *)homePath {
    NSString *root = [self sharedRootForHome:homePath];
    return root.length ? [root stringByAppendingPathComponent:@"versions"] : nil;
}

+ (nullable NSString *)sharedVersionsRoot {
    return [self sharedVersionsRootForHome:nil];
}

+ (nullable NSString *)sharedLoadersRootForHome:(NSString *)homePath {
    NSString *root = [self sharedRootForHome:homePath];
    return root.length ? [root stringByAppendingPathComponent:@"loaders"] : nil;
}

+ (nullable NSString *)sharedLoadersRoot {
    return [self sharedLoadersRootForHome:nil];
}

+ (nullable NSString *)sharedObjectsRootForHome:(NSString *)homePath {
    NSString *root = [self sharedRootForHome:homePath];
    return root.length ? [root stringByAppendingPathComponent:@"objects"] : nil;
}

+ (nullable NSString *)sharedObjectsRoot {
    return [self sharedObjectsRootForHome:nil];
}

+ (nullable NSString *)sharedManifestsRootForHome:(NSString *)homePath {
    NSString *root = [self sharedRootForHome:homePath];
    return root.length ? [root stringByAppendingPathComponent:@"manifests"] : nil;
}

+ (nullable NSString *)sharedManifestsRoot {
    return [self sharedManifestsRootForHome:nil];
}

#pragma mark - Safe File & Content-Addressed Primitives

+ (nullable NSString *)sha256ForFileAtPath:(NSString *)path error:(NSError **)error {
    if (!path.length) {
        if (error) *error = [self errorWithCode:10 message:@"文件路径无效。"];
        return nil;
    }
    NSInputStream *stream = [NSInputStream inputStreamWithFileAtPath:path];
    if (!stream) {
        if (error) *error = [self errorWithCode:11 message:@"无法打开文件进行哈希校验。"];
        return nil;
    }
    [stream open];
    if (stream.streamStatus == NSStreamStatusError) {
        if (error) *error = stream.streamError ?: [self errorWithCode:11 message:@"无法读取文件进行哈希校验。"];
        [stream close];
        return nil;
    }

    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    uint8_t buffer[65536];
    while (YES) {
        NSInteger bytesRead = [stream read:buffer maxLength:sizeof(buffer)];
        if (bytesRead > 0) {
            CC_SHA256_Update(&context, buffer, (CC_LONG)bytesRead);
        } else if (bytesRead == 0) {
            break;
        } else {
            if (error) *error = stream.streamError ?: [self errorWithCode:12 message:@"读取文件时发生错误。"];
            [stream close];
            return nil;
        }
    }
    [stream close];

    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &context);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return hex;
}

+ (BOOL)cloneOrCopyItemAtPath:(NSString *)sourcePath
                       toPath:(NSString *)destinationPath
                        error:(NSError **)error {
    if (!sourcePath.length || !destinationPath.length) {
        if (error) *error = [self errorWithCode:20 message:@"复制源路径或目标路径无效。"];
        return NO;
    }
    NSFileManager *manager = NSFileManager.defaultManager;
    BOOL sourceIsDir = NO;
    if (![manager fileExistsAtPath:sourcePath isDirectory:&sourceIsDir]) {
        if (error) *error = [self errorWithCode:21 message:[NSString stringWithFormat:@"源文件不存在：%@", sourcePath]];
        return NO;
    }
    NSString *stdSrc = sourcePath.stringByStandardizingPath;
    NSString *stdDst = destinationPath.stringByStandardizingPath;
    if ([stdSrc isEqualToString:stdDst]) {
        return YES;
    }

    NSString *parent = [stdDst stringByDeletingLastPathComponent];
    if (![manager createDirectoryAtPath:parent
            withIntermediateDirectories:YES
                             attributes:nil
                                  error:error]) {
        return NO;
    }

    // Stage on the same volume so the final commit is atomic and never removes
    // an existing valid destination before the replacement is completely written.
    NSString *staging = [parent stringByAppendingPathComponent:
        [NSString stringWithFormat:@".pj-tmp-%@-%@", NSUUID.UUID.UUIDString, stdDst.lastPathComponent]];

    BOOL staged = NO;
#if PJ_HAS_CLONEFILE
    if (clonefile(stdSrc.fileSystemRepresentation, staging.fileSystemRepresentation, 0) == 0) {
        staged = YES;
    }
#endif
    if (!staged) {
        NSError *copyError = nil;
        if (![manager copyItemAtPath:stdSrc toPath:staging error:&copyError]) {
            [manager removeItemAtPath:staging error:NULL];
            if (error) *error = copyError;
            return NO;
        }
    }

    // Atomic commit. For regular files, rename(2) atomically replaces an existing
    // regular file or creates it without ever leaving a gap on disk.
    if (!sourceIsDir) {
        BOOL dstExists = [manager fileExistsAtPath:stdDst];
        BOOL dstIsDir = NO;
        if (dstExists) {
            [manager fileExistsAtPath:stdDst isDirectory:&dstIsDir];
        }
        if (!dstIsDir) {
            if (rename(staging.fileSystemRepresentation, stdDst.fileSystemRepresentation) == 0) {
                return YES;
            }
            NSError *replaceError = nil;
            NSURL *resultURL = nil;
            if ([manager replaceItemAtURL:[NSURL fileURLWithPath:stdDst]
                            withItemAtURL:[NSURL fileURLWithPath:staging]
                           backupItemName:nil
                                  options:0
                         resultingItemURL:&resultURL
                                    error:&replaceError]) {
                return YES;
            }
            [manager removeItemAtPath:staging error:NULL];
            if (error) *error = replaceError ?: [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
            return NO;
        }
    }

    // Directory destination replacement.
    if ([manager fileExistsAtPath:stdDst]) {
        NSURL *resultURL = nil;
        NSError *replaceError = nil;
        if (![manager replaceItemAtURL:[NSURL fileURLWithPath:stdDst]
                         withItemAtURL:[NSURL fileURLWithPath:staging]
                        backupItemName:nil
                               options:0
                      resultingItemURL:&resultURL
                                 error:&replaceError]) {
            [manager removeItemAtPath:staging error:NULL];
            if (error) *error = replaceError;
            return NO;
        }
        return YES;
    }

    NSError *moveError = nil;
    if (![manager moveItemAtPath:staging toPath:stdDst error:&moveError]) {
        [manager removeItemAtPath:staging error:NULL];
        if (error) *error = moveError;
        return NO;
    }
    return YES;
}

+ (nullable NSString *)storeContentAddressedFileAtPath:(NSString *)sourcePath
                                        expectedSHA256:(nullable NSString *)expectedSHA256
                                                inHome:(nullable NSString *)homePath
                                                 error:(NSError **)error {
    NSString *objectsRoot = [self sharedObjectsRootForHome:homePath];
    if (!objectsRoot.length) {
        if (error) *error = [self errorWithCode:2 message:@"启动器目录无效。"];
        return nil;
    }
    NSString *actualHash = [self sha256ForFileAtPath:sourcePath error:error];
    if (!actualHash.length) return nil;

    if (expectedSHA256.length > 0 &&
        [actualHash caseInsensitiveCompare:expectedSHA256] != NSOrderedSame) {
        if (error) {
            *error = [self errorWithCode:30
                                 message:[NSString stringWithFormat:@"文件 SHA-256 校验失败（预期 %@，实际 %@）。",
                                          expectedSHA256.lowercaseString, actualHash]];
        }
        return nil;
    }

    NSString *prefix = [actualHash substringToIndex:MIN((NSUInteger)2, actualHash.length)];
    NSString *objectPath = [[objectsRoot stringByAppendingPathComponent:prefix]
        stringByAppendingPathComponent:actualHash];

    NSFileManager *manager = NSFileManager.defaultManager;
    if ([manager fileExistsAtPath:objectPath]) {
        NSString *existingHash = [self sha256ForFileAtPath:objectPath error:NULL];
        if ([existingHash isEqualToString:actualHash]) {
            return objectPath;
        }
    }

    if (![self cloneOrCopyItemAtPath:sourcePath toPath:objectPath error:error]) {
        return nil;
    }
    return objectPath;
}

+ (BOOL)storeLibraryAtPath:(NSString *)sourcePath
              relativePath:(NSString *)relativePath
            expectedSHA256:(nullable NSString *)expectedSHA256
                    inHome:(nullable NSString *)homePath
              resolvedPath:(NSString * _Nullable * _Nullable)resolvedPath
        conflictObjectPath:(NSString * _Nullable * _Nullable)conflictObjectPath
                     error:(NSError **)error {
    if (resolvedPath) *resolvedPath = nil;
    if (conflictObjectPath) *conflictObjectPath = nil;

    if (![self isSafeRelativePath:relativePath]) {
        if (error) *error = [self errorWithCode:31 message:@"运行库相对路径不安全。"];
        return NO;
    }
    NSString *libraryRoot = [self sharedLibraryRootForHome:homePath];
    if (!libraryRoot.length) {
        if (error) *error = [self errorWithCode:2 message:@"启动器目录无效。"];
        return NO;
    }

    NSString *objectPath = [self storeContentAddressedFileAtPath:sourcePath
                                                  expectedSHA256:expectedSHA256
                                                          inHome:homePath
                                                           error:error];
    if (!objectPath.length) return NO;
    NSString *sourceHash = objectPath.lastPathComponent;

    NSString *targetPath = [libraryRoot stringByAppendingPathComponent:relativePath];
    NSFileManager *manager = NSFileManager.defaultManager;
    if ([manager fileExistsAtPath:targetPath]) {
        NSString *existingHash = [self sha256ForFileAtPath:targetPath error:NULL];
        if ([existingHash isEqualToString:sourceHash]) {
            // Identical content already present: deduplicate cleanly.
            if (resolvedPath) *resolvedPath = targetPath;
            return YES;
        }
        // Different content at the same Maven coordinate: never silently overwrite
        // the shared copy that other instances may depend on.
        if (conflictObjectPath) *conflictObjectPath = objectPath;
        if (resolvedPath) *resolvedPath = objectPath;
        return YES;
    }

    if (![self cloneOrCopyItemAtPath:objectPath toPath:targetPath error:error]) {
        return NO;
    }
    if (resolvedPath) *resolvedPath = targetPath;
    return YES;
}

#pragma mark - Shared Core Operations

+ (BOOL)isValidCoreDirectory:(NSString *)versionDir versionID:(NSString *)versionID {
    if (!versionDir.length || ![self isSafeIdentifier:versionID]) return NO;
    NSString *jsonPath = [versionDir stringByAppendingPathComponent:
        [versionID stringByAppendingPathExtension:@"json"]];
    NSString *jarPath = [versionDir stringByAppendingPathComponent:
        [versionID stringByAppendingPathExtension:@"jar"]];
    NSDictionary *json = [self readJSONDictionaryAtPath:jsonPath];
    if (!json || ![json[@"id"] isKindOfClass:NSString.class]) return NO;
    // Concrete Minecraft base cores do not inherit from another version.
    if ([json[@"inheritsFrom"] isKindOfClass:NSString.class] &&
        [json[@"inheritsFrom"] length] > 0) {
        return NO;
    }
    NSDictionary *jarAttrs = [NSFileManager.defaultManager attributesOfItemAtPath:jarPath error:NULL];
    if (![jarAttrs.fileType isEqualToString:NSFileTypeRegular] || jarAttrs.fileSize == 0) {
        return NO;
    }
    return YES;
}

+ (NSArray<NSString *> *)installedSharedCoreVersionsInHome:(nullable NSString *)homePath {
    NSString *versionsRoot = [self sharedVersionsRootForHome:homePath];
    if (!versionsRoot.length) return @[];
    NSArray<NSString *> *entries = [NSFileManager.defaultManager contentsOfDirectoryAtPath:versionsRoot error:NULL] ?: @[];
    NSMutableArray<NSString *> *valid = [NSMutableArray array];
    for (NSString *versionID in entries) {
        if (![self isSafeIdentifier:versionID]) continue;
        NSString *dir = [versionsRoot stringByAppendingPathComponent:versionID];
        if ([self isValidCoreDirectory:dir versionID:versionID]) {
            [valid addObject:versionID];
        }
    }
    [valid sortUsingSelector:@selector(localizedStandardCompare:)];
    return valid;
}

+ (NSArray<NSString *> *)installedSharedCoreVersions {
    return [self installedSharedCoreVersionsInHome:nil];
}

+ (BOOL)hasInstalledCoreVersion:(NSString *)versionID inHome:(nullable NSString *)homePath {
    if (![self isSafeIdentifier:versionID]) return NO;
    NSString *versionsRoot = [self sharedVersionsRootForHome:homePath];
    if (!versionsRoot.length) return NO;
    NSString *dir = [versionsRoot stringByAppendingPathComponent:versionID];
    return [self isValidCoreDirectory:dir versionID:versionID];
}

+ (BOOL)hasInstalledCoreVersion:(NSString *)versionID {
    return [self hasInstalledCoreVersion:versionID inHome:nil];
}

+ (BOOL)registerCoreVersion:(NSString *)versionID
           fromInstancePath:(NSString *)instancePath
                     inHome:(nullable NSString *)homePath
                      error:(NSError **)error {
    if (![self isSafeIdentifier:versionID] || !instancePath.length) {
        if (error) *error = [self errorWithCode:40 message:@"版本标识或实例路径无效。"];
        return NO;
    }
    NSString *sourceDir = [[instancePath stringByAppendingPathComponent:@"versions"]
        stringByAppendingPathComponent:versionID];
    if (![self isValidCoreDirectory:sourceDir versionID:versionID]) {
        if (error) {
            *error = [self errorWithCode:41
                                 message:[NSString stringWithFormat:@"实例中缺少有效的 %@ 核心文件。", versionID]];
        }
        return NO;
    }
    NSString *sharedVersions = [self sharedVersionsRootForHome:homePath];
    if (!sharedVersions.length) {
        if (error) *error = [self errorWithCode:2 message:@"启动器目录无效。"];
        return NO;
    }
    NSString *targetDir = [sharedVersions stringByAppendingPathComponent:versionID];
    if (![NSFileManager.defaultManager createDirectoryAtPath:targetDir
                                 withIntermediateDirectories:YES
                                                  attributes:nil
                                                       error:error]) {
        return NO;
    }

    for (NSString *ext in @[@"json", @"jar"]) {
        NSString *filename = [versionID stringByAppendingPathExtension:ext];
        NSString *srcFile = [sourceDir stringByAppendingPathComponent:filename];
        NSString *dstFile = [targetDir stringByAppendingPathComponent:filename];
        NSString *objectPath = [self storeContentAddressedFileAtPath:srcFile
                                                      expectedSHA256:nil
                                                              inHome:homePath
                                                               error:error];
        if (!objectPath.length) return NO;

        if ([NSFileManager.defaultManager fileExistsAtPath:dstFile]) {
            NSString *existingHash = [self sha256ForFileAtPath:dstFile error:NULL];
            if ([existingHash isEqualToString:objectPath.lastPathComponent]) {
                continue;
            }
            // Keep existing verified shared core intact when hashes conflict.
            continue;
        }
        if (![self cloneOrCopyItemAtPath:objectPath toPath:dstFile error:error]) {
            return NO;
        }
    }
    return YES;
}

// The game root can itself be the Application Support/minecraft alias.
// Relative links must be calculated from the physical instance, not that alias.
static NSString *PJSharedDestination(NSString *instance, NSString *target) {
    NSString *parent = instance.stringByResolvingSymlinksInPath.stringByDeletingLastPathComponent;
    NSString *home = target.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
    if ([parent isEqual:[home.stringByResolvingSymlinksInPath stringByAppendingPathComponent:@"instances"]]) {
        return [@"../../shared" stringByAppendingPathComponent:target.lastPathComponent];
    }
    return target;
}

+ (void)reconnectSharedLinksForInstance:(NSString *)instancePath inHome:(NSString *)homePath {
    NSString *home = [self effectiveHome:homePath].stringByResolvingSymlinksInPath;
    NSString *instance = instancePath.stringByResolvingSymlinksInPath;
    if (!home.length || ![instance.stringByDeletingLastPathComponent isEqual:
            [home stringByAppendingPathComponent:@"instances"]]) return;
    NSFileManager *manager = NSFileManager.defaultManager;
    NSString *shared = [self sharedRootForHome:home];
    if (![[manager attributesOfItemAtPath:shared error:NULL].fileType isEqual:NSFileTypeDirectory]) return;
    for (NSString *name in @[@"libraries", @"assets"]) {
        NSString *link = [instance stringByAppendingPathComponent:name];
        NSString *old = [manager destinationOfSymbolicLinkAtPath:link error:NULL];
        if (!old.isAbsolutePath) continue;
        NSString *target = [shared stringByAppendingPathComponent:name];
        if (![[manager attributesOfItemAtPath:target error:NULL].fileType isEqual:NSFileTypeDirectory]) continue;
        // Accept the exact current target or a dangling iOS sandbox UUID path.
        // In particular, a user's directory ending in /shared/libraries is not ours.
        if (![old isEqual:target]) {
            NSString *container = old.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
            if (![[NSUUID alloc] initWithUUIDString:container.lastPathComponent] ||
                ![@[@"/private/var/mobile/Containers/Data/Application", @"/var/mobile/Containers/Data/Application"]
                    containsObject:container.stringByDeletingLastPathComponent] ||
                ![old isEqual:[container stringByAppendingPathComponent:[@"Documents/shared" stringByAppendingPathComponent:name]]] ||
                [manager fileExistsAtPath:link]) continue;
        }
        NSString *relative = PJSharedDestination(instance, target);
        NSString *temp = [instance stringByAppendingPathComponent:[@".pj-link-" stringByAppendingString:NSUUID.UUID.UUIDString]];
        if (![manager createSymbolicLinkAtPath:temp withDestinationPath:relative error:NULL]) continue;
        if (![temp.stringByResolvingSymlinksInPath isEqual:target] ||
            ![[manager destinationOfSymbolicLinkAtPath:link error:NULL] isEqual:old] ||
            rename(temp.fileSystemRepresentation, link.fileSystemRepresentation) != 0) {
            [manager removeItemAtPath:temp error:NULL];
            continue;
        }
        NSLog(@"[Shared Resources] Reconnected %@ using a portable link", name);
    }
}

+ (BOOL)ensureSharedLinkNamed:(NSString *)folderName
               inInstancePath:(NSString *)instancePath
                     toTarget:(NSString *)sharedTarget
                        error:(NSError **)error {
    NSFileManager *manager = NSFileManager.defaultManager;
    if (![manager createDirectoryAtPath:sharedTarget
            withIntermediateDirectories:YES
                             attributes:nil
                                  error:error]) {
        return NO;
    }
    NSString *linkPath = [instancePath stringByAppendingPathComponent:folderName];
    NSDictionary *attrs = [manager attributesOfItemAtPath:linkPath error:NULL];
    if (attrs) {
        if ([attrs.fileType isEqualToString:NSFileTypeSymbolicLink]) {
            NSString *dest = [manager destinationOfSymbolicLinkAtPath:linkPath error:NULL];
            if ([dest isEqualToString:sharedTarget]) return YES;
        }
        // Do not overwrite an existing local directory without explicit migration.
        return YES;
    }
    return [manager createSymbolicLinkAtPath:linkPath withDestinationPath:PJSharedDestination(instancePath, sharedTarget) error:error];
}

+ (BOOL)deployCoreVersion:(NSString *)versionID
           toInstancePath:(NSString *)instancePath
                   inHome:(nullable NSString *)homePath
         reusedSharedCore:(nullable BOOL *)reusedSharedCore
                    error:(NSError **)error {
    if (reusedSharedCore) *reusedSharedCore = NO;
    if (![self isSafeIdentifier:versionID] || !instancePath.length) {
        if (error) *error = [self errorWithCode:42 message:@"版本标识或目标实例路径无效。"];
        return NO;
    }
    if (![self hasInstalledCoreVersion:versionID inHome:homePath]) {
        if (error) {
            *error = [self errorWithCode:43
                                 message:[NSString stringWithFormat:@"共享核心中尚未安装 %@。", versionID]];
        }
        return NO;
    }

    NSString *sharedDir = [[self sharedVersionsRootForHome:homePath]
        stringByAppendingPathComponent:versionID];
    NSString *destDir = [[instancePath stringByAppendingPathComponent:@"versions"]
        stringByAppendingPathComponent:versionID];
    if (![NSFileManager.defaultManager createDirectoryAtPath:destDir
                                 withIntermediateDirectories:YES
                                                  attributes:nil
                                                       error:error]) {
        return NO;
    }

    // Materialize <id>.json and <id>.jar as regular files via APFS clonefile/copy
    // so PJLaunchCoordinator sees NSFileTypeRegular and zero extra APFS blocks are used.
    for (NSString *ext in @[@"json", @"jar"]) {
        NSString *filename = [versionID stringByAppendingPathExtension:ext];
        NSString *srcFile = [sharedDir stringByAppendingPathComponent:filename];
        NSString *dstFile = [destDir stringByAppendingPathComponent:filename];
        if (![self cloneOrCopyItemAtPath:srcFile toPath:dstFile error:error]) {
            return NO;
        }
    }

    // Link libraries and assets to the shared store when not already present.
    NSString *sharedLibs = [self sharedLibraryRootForHome:homePath];
    NSString *sharedAssets = [self sharedAssetRootForHome:homePath];
    if (sharedLibs.length &&
        ![self ensureSharedLinkNamed:@"libraries" inInstancePath:instancePath toTarget:sharedLibs error:error]) {
        return NO;
    }
    if (sharedAssets.length &&
        ![self ensureSharedLinkNamed:@"assets" inInstancePath:instancePath toTarget:sharedAssets error:error]) {
        return NO;
    }

    if (reusedSharedCore) *reusedSharedCore = YES;
    return YES;
}

#pragma mark - Reference Counting & Pruning

+ (NSSet<NSString *> *)referencedVersionsForInstanceAtPath:(NSString *)instancePath {
    NSMutableSet<NSString *> *versions = [NSMutableSet set];
    NSFileManager *manager = NSFileManager.defaultManager;

    void (^recordVersion)(id) = ^(id candidate) {
        if ([candidate isKindOfClass:NSString.class] && [self isSafeIdentifier:candidate]) {
            if (![candidate isEqualToString:@"latest-release"] &&
                ![candidate isEqualToString:@"latest-snapshot"]) {
                [versions addObject:candidate];
            }
        }
    };

    // 1. instance.json / .pocketj/instance.json
    for (NSString *rel in @[@"instance.json", @".pocketj/instance.json"]) {
        NSDictionary *meta = [self readJSONDictionaryAtPath:[instancePath stringByAppendingPathComponent:rel]];
        recordVersion(meta[@"minecraftVersion"]);
        recordVersion(meta[@"versionID"]);
        if ([meta[@"variants"] isKindOfClass:NSArray.class]) {
            for (NSDictionary *variant in meta[@"variants"]) {
                if (![variant isKindOfClass:NSDictionary.class]) continue;
                recordVersion(variant[@"minecraftVersion"]);
                recordVersion(variant[@"versionID"]);
            }
        }
    }

    // 2. components.json & mmc-pack.json
    for (NSString *rel in @[@"components.json", @"mmc-pack.json"]) {
        NSDictionary *pack = [self readJSONDictionaryAtPath:[instancePath stringByAppendingPathComponent:rel]];
        if ([pack[@"components"] isKindOfClass:NSArray.class]) {
            for (NSDictionary *comp in pack[@"components"]) {
                if (![comp isKindOfClass:NSDictionary.class]) continue;
                NSString *uid = comp[@"uid"];
                if ([uid isEqualToString:@"net.minecraft"] || [uid isEqualToString:@"minecraft"]) {
                    recordVersion(comp[@"version"]);
                }
            }
        }
    }

    // 3. launcher_profiles.json
    NSDictionary *profilesDB = [self readJSONDictionaryAtPath:[instancePath stringByAppendingPathComponent:@"launcher_profiles.json"]];
    NSDictionary *profiles = [profilesDB[@"profiles"] isKindOfClass:NSDictionary.class] ? profilesDB[@"profiles"] : nil;
    for (NSDictionary *profile in profiles.allValues) {
        if (![profile isKindOfClass:NSDictionary.class]) continue;
        recordVersion(profile[@"pocketjMinecraftVersion"]);
        recordVersion(profile[@"lastVersionId"]);
    }

    // 4. variants/*/variant.json
    NSString *variantsRoot = [instancePath stringByAppendingPathComponent:@"variants"];
    NSArray<NSString *> *variantEntries = [manager contentsOfDirectoryAtPath:variantsRoot error:NULL] ?: @[];
    for (NSString *variantName in variantEntries) {
        NSString *vPath = [[variantsRoot stringByAppendingPathComponent:variantName]
            stringByAppendingPathComponent:@"variant.json"];
        NSDictionary *vDict = [self readJSONDictionaryAtPath:vPath];
        recordVersion(vDict[@"minecraftVersion"]);
        recordVersion(vDict[@"versionID"]);
    }

    // 5. versions/*/*.json (including inheritsFrom)
    NSString *versionsRoot = [instancePath stringByAppendingPathComponent:@"versions"];
    NSArray<NSString *> *versionEntries = [manager contentsOfDirectoryAtPath:versionsRoot error:NULL] ?: @[];
    for (NSString *entry in versionEntries) {
        if (![self isSafeIdentifier:entry]) continue;
        NSString *dir = [versionsRoot stringByAppendingPathComponent:entry];
        BOOL isDir = NO;
        if (![manager fileExistsAtPath:dir isDirectory:&isDir] || !isDir) continue;
        recordVersion(entry);
        NSDictionary *vJson = [self readJSONDictionaryAtPath:[dir stringByAppendingPathComponent:
            [entry stringByAppendingPathExtension:@"json"]]];
        recordVersion(vJson[@"inheritsFrom"]);
    }

    return versions;
}

+ (NSDictionary<NSString *, NSArray<NSString *> *> *)referencedCoreVersionsAcrossInstancesRoot:(NSString *)instancesRoot {
    NSMutableDictionary<NSString *, NSMutableArray<NSString *> *> *map = [NSMutableDictionary dictionary];
    if (!instancesRoot.length) return @{};
    NSFileManager *manager = NSFileManager.defaultManager;
    NSArray<NSString *> *entries = [manager contentsOfDirectoryAtPath:instancesRoot error:NULL] ?: @[];
    for (NSString *name in entries) {
        if ([name hasPrefix:@"."]) continue;
        NSString *path = [instancesRoot stringByAppendingPathComponent:name];
        BOOL isDir = NO;
        if (![manager fileExistsAtPath:path isDirectory:&isDir] || !isDir) continue;
        NSSet<NSString *> *refs = [self referencedVersionsForInstanceAtPath:path];
        for (NSString *versionID in refs) {
            NSMutableArray<NSString *> *holders = map[versionID];
            if (!holders) {
                holders = [NSMutableArray array];
                map[versionID] = holders;
            }
            [holders addObject:name];
        }
    }
    NSMutableDictionary<NSString *, NSArray<NSString *> *> *frozen = [NSMutableDictionary dictionaryWithCapacity:map.count];
    for (NSString *versionID in map) {
        frozen[versionID] = [map[versionID] sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
    }
    return frozen;
}

+ (NSUInteger)referenceCountForCoreVersion:(NSString *)versionID
                             instancesRoot:(NSString *)instancesRoot {
    if (!versionID.length || !instancesRoot.length) return 0;
    NSDictionary<NSString *, NSArray<NSString *> *> *refs = [self referencedCoreVersionsAcrossInstancesRoot:instancesRoot];
    return refs[versionID].count;
}

+ (BOOL)pruneUnreferencedSharedCoresForInstancesRoot:(NSString *)instancesRoot
                                              inHome:(nullable NSString *)homePath
                                              dryRun:(BOOL)dryRun
                                     removedVersions:(NSArray<NSString *> * _Nullable * _Nullable)removedVersions
                                               error:(NSError **)error {
    NSString *versionsRoot = [self sharedVersionsRootForHome:homePath];
    if (!versionsRoot.length) {
        if (error) *error = [self errorWithCode:2 message:@"启动器目录无效。"];
        return NO;
    }
    NSDictionary<NSString *, NSArray<NSString *> *> *refs =
        [self referencedCoreVersionsAcrossInstancesRoot:instancesRoot];
    NSArray<NSString *> *installed = [self installedSharedCoreVersionsInHome:homePath];
    NSMutableArray<NSString *> *removed = [NSMutableArray array];
    NSFileManager *manager = NSFileManager.defaultManager;

    for (NSString *versionID in installed) {
        if (refs[versionID].count > 0) continue;
        if (!dryRun) {
            NSString *dir = [versionsRoot stringByAppendingPathComponent:versionID];
            if (![manager removeItemAtPath:dir error:error]) {
                return NO;
            }
        }
        [removed addObject:versionID];
    }
    if (removedVersions) *removedVersions = removed.copy;
    return YES;
}

#pragma mark - Legacy Compatibility & Transactional Migration

+ (BOOL)instanceUsesSharedResources:(NSString *)instancePath {
    NSString *library = [self sharedLibraryRoot];
    if (!library.length || !instancePath.length) return NO;
    NSString *link = [instancePath stringByAppendingPathComponent:@"libraries"];
    NSString *destination = [NSFileManager.defaultManager destinationOfSymbolicLinkAtPath:link error:NULL];
    return destination.length && [NSFileManager.defaultManager fileExistsAtPath:link] &&
        [link.stringByResolvingSymlinksInPath isEqual:library.stringByResolvingSymlinksInPath];
}

/// Copy every regular file of `source` into `target` (never destructively moving
/// files out of `source`). When `protectConflicts` is YES, files that already
/// exist in `target` with a DIFFERENT SHA-256 are preserved in `objects/` and
/// recorded in `conflicts` instead of overwriting the existing shared copy.
+ (BOOL)copyDirectory:(NSString *)source
                 into:(NSString *)target
     protectConflicts:(BOOL)protectConflicts
               inHome:(nullable NSString *)homePath
            conflicts:(nullable NSMutableArray<NSString *> *)conflicts
                error:(NSError **)error {
    NSFileManager *manager = NSFileManager.defaultManager;
    if (![manager createDirectoryAtPath:target
            withIntermediateDirectories:YES
                             attributes:nil
                                  error:error]) {
        return NO;
    }
    NSDirectoryEnumerator *enumerator = [manager enumeratorAtPath:source];
    for (NSString *relative in enumerator) {
        NSString *from = [source stringByAppendingPathComponent:relative];
        NSString *to = [target stringByAppendingPathComponent:relative];
        NSDictionary *attributes = [manager attributesOfItemAtPath:from error:NULL];
        if (!attributes) continue;
        if (![attributes[NSFileType] isEqualToString:NSFileTypeRegular]) continue;

        if (protectConflicts && [manager fileExistsAtPath:to]) {
            NSString *srcHash = [self sha256ForFileAtPath:from error:NULL];
            NSString *dstHash = [self sha256ForFileAtPath:to error:NULL];
            if (srcHash.length && dstHash.length) {
                if ([srcHash isEqualToString:dstHash]) {
                    continue; // Identical content: already deduplicated.
                }
                // Conflict: preserve in objects/ without overwriting existing shared file.
                [self storeContentAddressedFileAtPath:from expectedSHA256:srcHash inHome:homePath error:NULL];
                [conflicts addObject:relative];
                continue;
            }
        }
        if (![self cloneOrCopyItemAtPath:from toPath:to error:error]) {
            return NO;
        }
    }
    return YES;
}

/// Replace a directory of the instance with a symlink to the shared copy,
/// keeping a reversible backup until the symlink is confirmed in place.
+ (BOOL)linkInstance:(NSString *)instancePath
                name:(NSString *)name
              toRoot:(NSString *)root
         journalDict:(NSMutableDictionary *)journal
               error:(NSError **)error {
    NSFileManager *manager = NSFileManager.defaultManager;
    NSString *link = [instancePath stringByAppendingPathComponent:name];
    NSDictionary *linkAttrs = [manager attributesOfItemAtPath:link error:NULL];
    if ([linkAttrs.fileType isEqualToString:NSFileTypeSymbolicLink]) {
        NSString *dest = [manager destinationOfSymbolicLinkAtPath:link error:NULL];
        if ([dest isEqual:root] || [dest isEqual:PJSharedDestination(instancePath, root)]) return YES;
    }

    NSMutableDictionary *backups = journal[@"backups"];
    NSString *temporary = backups[name];
    if (!temporary.length) {
        temporary = [link stringByAppendingPathExtension:
            [NSString stringWithFormat:@"migrating-%@", NSUUID.UUID.UUIDString]];
    }

    if (linkAttrs) {
        if ([manager attributesOfItemAtPath:temporary error:NULL]) {
            [manager removeItemAtPath:temporary error:NULL];
        }
        if (![manager moveItemAtPath:link toPath:temporary error:error]) return NO;
        backups[name] = temporary;
        [self writeJournal:journal toInstance:instancePath];
    }

    if (![manager createSymbolicLinkAtPath:link withDestinationPath:PJSharedDestination(instancePath, root) error:error]) {
        // Put the original folder back, the instance must stay usable.
        if ([manager attributesOfItemAtPath:temporary error:NULL]) {
            [manager moveItemAtPath:temporary toPath:link error:NULL];
            [backups removeObjectForKey:name];
            [self writeJournal:journal toInstance:instancePath];
        }
        return NO;
    }

    // Symlink is confirmed; remove reversible backup.
    if (temporary.length && [manager attributesOfItemAtPath:temporary error:NULL]) {
        [manager removeItemAtPath:temporary error:NULL];
    }
    [backups removeObjectForKey:name];
    [self writeJournal:journal toInstance:instancePath];
    return YES;
}

+ (void)writeJournal:(NSDictionary *)journal toInstance:(NSString *)instancePath {
    NSMutableDictionary *copy = [journal mutableCopy];
    copy[@"updatedAt"] = @([[NSDate date] timeIntervalSince1970]);
    NSString *path = [instancePath stringByAppendingPathComponent:PocketJSharedJournalName];
    [self writeJSONObject:copy toPath:path error:NULL];
}

+ (nullable NSDictionary *)migrationJournalForInstance:(NSString *)instancePath {
    if (!instancePath.length) return nil;
    NSString *path = [instancePath stringByAppendingPathComponent:PocketJSharedJournalName];
    return [self readJSONDictionaryAtPath:path];
}

+ (BOOL)resumeInterruptedMigrationAtPath:(NSString *)instancePath
                                  inHome:(nullable NSString *)homePath
                                   error:(NSError **)error {
    if (!instancePath.length) {
        if (error) *error = [self errorWithCode:1 message:@"实例路径无效。"];
        return NO;
    }
    NSDictionary *existing = [self migrationJournalForInstance:instancePath];
    if (!existing) return YES;
    NSString *state = [existing[@"state"] isKindOfClass:NSString.class] ? existing[@"state"] : @"";
    if ([state isEqualToString:@"committed"]) return YES;

    NSFileManager *manager = NSFileManager.defaultManager;
    NSDictionary *backups = [existing[@"backups"] isKindOfClass:NSDictionary.class] ? existing[@"backups"] : @{};
    NSDictionary *staging = [existing[@"staging"] isKindOfClass:NSDictionary.class] ? existing[@"staging"] : @{};

    // Clean up any leftover staging directories from an interrupted copy.
    for (NSString *stagePath in staging.allValues) {
        if ([stagePath isKindOfClass:NSString.class] && stagePath.length) {
            [manager removeItemAtPath:stagePath error:NULL];
        }
    }

    // Restore any backup folder whose primary path is missing so migrateInstanceAtPath
    // sees a clean, complete folder and can finish migration without losing data.
    for (NSString *name in @[@"libraries", @"assets"]) {
        NSString *primary = [instancePath stringByAppendingPathComponent:name];
        NSString *backupPath = [backups[name] isKindOfClass:NSString.class] ? backups[name] : nil;
        if (!backupPath.length) {
            // Also scan for orphaned `<name>.migrating-*` directories in case crash
            // occurred right before journal flush.
            NSArray<NSString *> *entries = [manager contentsOfDirectoryAtPath:instancePath error:NULL] ?: @[];
            NSString *prefix = [name stringByAppendingString:@".migrating-"];
            for (NSString *entry in entries) {
                if ([entry hasPrefix:prefix]) {
                    backupPath = [instancePath stringByAppendingPathComponent:entry];
                    break;
                }
            }
        }
        if (backupPath.length && [manager attributesOfItemAtPath:backupPath error:NULL]) {
            NSDictionary *primaryAttrs = [manager attributesOfItemAtPath:primary error:NULL];
            if (!primaryAttrs) {
                if (![manager moveItemAtPath:backupPath toPath:primary error:error]) {
                    return NO;
                }
            } else if ([primaryAttrs.fileType isEqualToString:NSFileTypeSymbolicLink]) {
                // Symlink already created before crash; safe to discard backup.
                [manager removeItemAtPath:backupPath error:NULL];
            }
        }
    }

    return [self migrateInstanceAtPath:instancePath inHome:homePath error:error];
}

+ (BOOL)migrateInstanceAtPath:(NSString *)instancePath error:(NSError **)error {
    return [self migrateInstanceAtPath:instancePath inHome:nil error:error];
}

+ (BOOL)migrateInstanceAtPath:(NSString *)instancePath
                       inHome:(nullable NSString *)homePath
                        error:(NSError **)error {
    NSFileManager *manager = NSFileManager.defaultManager;
    if (!instancePath.length) {
        if (error) *error = [self errorWithCode:1 message:@"实例路径无效。"];
        return NO;
    }
    NSString *sharedRoot = [self sharedRootForHome:homePath];
    if (!sharedRoot.length) {
        if (error) *error = [self errorWithCode:2 message:@"启动器目录无效。"];
        return NO;
    }
    if (![manager createDirectoryAtPath:sharedRoot
            withIntermediateDirectories:YES
                             attributes:nil
                                  error:error]) {
        return NO;
    }

    NSMutableArray<NSString *> *log = [NSMutableArray array];
    [log addObject:[NSString stringWithFormat:@"[Migration] %@", [NSDate date]]];
    [log addObject:[NSString stringWithFormat:@"Instance: %@", instancePath]];
    [log addObject:[NSString stringWithFormat:@"Shared root: %@", sharedRoot]];

    NSMutableDictionary *journal = [@{
        @"schemaVersion": @1,
        @"instancePath": instancePath,
        @"sharedRoot": sharedRoot,
        @"state": @"started",
        @"backups": [NSMutableDictionary dictionary],
        @"staging": [NSMutableDictionary dictionary],
        @"conflicts": [NSMutableArray array],
    } mutableCopy];
    [self writeJournal:journal toInstance:instancePath];

    NSDictionary *folders = @{
        @"libraries": [self sharedLibraryRootForHome:homePath],
        @"assets": [self sharedAssetRootForHome:homePath],
    };

    for (NSString *name in @[@"libraries", @"assets"]) {
        NSString *source = [instancePath stringByAppendingPathComponent:name];
        NSString *target = folders[name];

        NSDictionary *sourceAttrs = [manager attributesOfItemAtPath:source error:NULL];
        if ([sourceAttrs.fileType isEqualToString:NSFileTypeSymbolicLink]) {
            NSString *dest = [manager destinationOfSymbolicLinkAtPath:source error:NULL];
            if ([dest isEqual:target] || [dest isEqual:PJSharedDestination(instancePath, target)]) {
                [log addObject:[NSString stringWithFormat:@"%@: already shared", name]];
            }
            continue;
        }

        BOOL isDirectory = NO;
        if (![manager fileExistsAtPath:source isDirectory:&isDirectory] || !isDirectory) {
            [log addObject:[NSString stringWithFormat:@"%@: nothing to migrate", name]];
            continue;
        }

        journal[@"state"] = [NSString stringWithFormat:@"copying_%@", name];
        NSString *staging = [target stringByAppendingPathExtension:
            [NSString stringWithFormat:@"staging-%@", NSUUID.UUID.UUIDString]];
        journal[@"staging"][name] = staging;
        [self writeJournal:journal toInstance:instancePath];

        // Non-destructive copy into staging first so source remains 100% intact on failure.
        if (![self copyDirectory:source
                            into:staging
                protectConflicts:NO
                          inHome:homePath
                       conflicts:nil
                           error:error]) {
            [manager removeItemAtPath:staging error:NULL];
            [journal[@"staging"] removeObjectForKey:name];
            journal[@"state"] = @"failed";
            [self writeJournal:journal toInstance:instancePath];
            [log addObject:[NSString stringWithFormat:@"%@: copy failed, kept the instance copy", name]];
            [self writeLog:log toInstance:instancePath];
            return NO;
        }

        BOOL protectConflicts = [name isEqualToString:@"libraries"];
        NSMutableArray<NSString *> *conflicts = journal[@"conflicts"];
        if (![self copyDirectory:staging
                            into:target
                protectConflicts:protectConflicts
                          inHome:homePath
                       conflicts:conflicts
                           error:error]) {
            [manager removeItemAtPath:staging error:NULL];
            [journal[@"staging"] removeObjectForKey:name];
            journal[@"state"] = @"failed";
            [self writeJournal:journal toInstance:instancePath];
            [log addObject:[NSString stringWithFormat:@"%@: merge failed, kept the instance copy", name]];
            [self writeLog:log toInstance:instancePath];
            return NO;
        }
        [manager removeItemAtPath:staging error:NULL];
        [journal[@"staging"] removeObjectForKey:name];

        journal[@"state"] = [NSString stringWithFormat:@"linking_%@", name];
        [self writeJournal:journal toInstance:instancePath];

        if (![self linkInstance:instancePath name:name toRoot:target journalDict:journal error:error]) {
            journal[@"state"] = @"failed";
            [self writeJournal:journal toInstance:instancePath];
            [log addObject:[NSString stringWithFormat:@"%@: link failed, kept the instance copy", name]];
            [self writeLog:log toInstance:instancePath];
            return NO;
        }
        [log addObject:[NSString stringWithFormat:@"%@: shared", name]];
    }

    // Non-destructively register concrete Minecraft cores found in versions/ into shared/versions/.
    journal[@"state"] = @"registering_versions";
    [self writeJournal:journal toInstance:instancePath];
    NSString *versionsDir = [instancePath stringByAppendingPathComponent:@"versions"];
    NSArray<NSString *> *versionEntries = [manager contentsOfDirectoryAtPath:versionsDir error:NULL] ?: @[];
    for (NSString *versionID in versionEntries) {
        if (![self isSafeIdentifier:versionID]) continue;
        NSString *dir = [versionsDir stringByAppendingPathComponent:versionID];
        if ([self isValidCoreDirectory:dir versionID:versionID]) {
            if ([self registerCoreVersion:versionID fromInstancePath:instancePath inHome:homePath error:NULL]) {
                [log addObject:[NSString stringWithFormat:@"core %@: registered", versionID]];
            }
        }
    }

    journal[@"state"] = @"committed";
    [self writeJournal:journal toInstance:instancePath];
    [self writeLog:log toInstance:instancePath];
    NSLog(@"[Shared Resources] Migrated %@ to %@", instancePath, sharedRoot);
    return YES;
}

+ (void)writeLog:(NSArray<NSString *> *)log toInstance:(NSString *)instancePath {
    NSString *path = [instancePath stringByAppendingPathComponent:PocketJSharedLogName];
    [[log componentsJoinedByString:@"\n"] writeToFile:path
                                             atomically:YES
                                               encoding:NSUTF8StringEncoding
                                                  error:NULL];
}

+ (BOOL)instanceNeedsSharedMigration:(NSString *)instancePath {
    if (!instancePath.length) return NO;
    // Never migrate the contents of a user-supplied symlink.
    if ([NSFileManager.defaultManager destinationOfSymbolicLinkAtPath:
            [instancePath stringByAppendingPathComponent:@"libraries"] error:NULL]) return NO;
    NSDictionary *journal = [self migrationJournalForInstance:instancePath];
    if (journal) {
        NSString *state = [journal[@"state"] isKindOfClass:NSString.class] ? journal[@"state"] : @"";
        if ([state isEqualToString:@"committed"] || [state isEqualToString:@"failed"]) {
            return NO;
        }
    }
    NSString *log = [self migrationLogForInstance:instancePath];
    if (log.length) {
        // The migration already ran. A failed attempt is not repeated, so a
        // permanent problem does not copy the whole library folder again on
        // every launch.
        return NO;
    }
    NSString *libraries = [instancePath stringByAppendingPathComponent:@"libraries"];
    BOOL isDirectory = NO;
    return [NSFileManager.defaultManager fileExistsAtPath:libraries isDirectory:&isDirectory] && isDirectory;
}

+ (nullable NSString *)migrationLogForInstance:(NSString *)instancePath {
    NSString *path = [instancePath stringByAppendingPathComponent:PocketJSharedLogName];
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
}

@end
