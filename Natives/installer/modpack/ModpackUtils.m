#include "PocketJEnvironment.h"
#include <CommonCrypto/CommonDigest.h>
#include <sys/stat.h>

#import "installer/FabricUtils.h"
#import "ModpackUtils.h"
#import "PLProfiles.h"
#import "PocketJArchiveService.h"
#import "PocketJSharedResources.h"

NSString *const PJModpackErrorDomain = @"PocketJ.Modpack";
const unsigned long long PJModpackDefaultMaxOverrideBytes = 4ULL * 1024ULL * 1024ULL * 1024ULL;
enum {
    PJModpackMaxOverrideFileCount = 100000,
    PJModpackHashChunkSize = 64 * 1024
};

static NSError *PJArchiveSecurityError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:@"PocketJ.Archive"
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"Unsafe modpack archive."}];
}

static BOOL PJContainsControlOrNulCharacter(NSString *value) {
    if (![value isKindOfClass:NSString.class]) return YES;
    NSUInteger length = value.length;
    for (NSUInteger i = 0; i < length; i++) {
        unichar ch = [value characterAtIndex:i];
        if (ch < 0x20 || ch == 0x7F) {
            return YES;
        }
    }
    return NO;
}

static NSString *PJCanonicalizePathWithExistingAncestors(NSString *path) {
    if (!path.length) return @"";
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *standardized = [path stringByStandardizingPath];
    NSMutableArray<NSString *> *pending = [NSMutableArray array];
    NSString *cursor = standardized;
    while (cursor.length > 1 && ![fm fileExistsAtPath:cursor]) {
        [pending addObject:cursor.lastPathComponent];
        NSString *parent = cursor.stringByDeletingLastPathComponent;
        if ([parent isEqualToString:cursor]) break;
        cursor = parent;
    }
    NSString *resolved = [[NSURL fileURLWithPath:cursor] URLByResolvingSymlinksInPath].path ?: cursor;
    for (NSInteger i = (NSInteger)pending.count - 1; i >= 0; i--) {
        resolved = [resolved stringByAppendingPathComponent:pending[(NSUInteger)i]];
    }
    return [resolved stringByStandardizingPath];
}

static NSString *PJHexString(const unsigned char *bytes, NSUInteger length) {
    NSMutableString *hex = [NSMutableString stringWithCapacity:length * 2];
    for (NSUInteger i = 0; i < length; i++) {
        [hex appendFormat:@"%02x", bytes[i]];
    }
    return hex;
}

static BOOL PJIsRegularNonSymlinkFile(NSString *path, unsigned long long *fileSizeOut) {
    if (!path.length) return NO;
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0) return NO;
    if (!S_ISREG(st.st_mode)) return NO;
    if (fileSizeOut) *fileSizeOut = (unsigned long long)st.st_size;
    return YES;
}

@implementation ModpackUtils

#pragma mark - Path Normalization & Security

+ (NSString *)normalizeArchiveEntryPath:(NSString *)path {
    if (![path isKindOfClass:NSString.class]) return @"";
    NSString *normalized = path;
    while ([normalized hasPrefix:@"./"]) {
        normalized = [normalized substringFromIndex:2];
    }
    return normalized;
}

+ (BOOL)isIgnoredArchiveEntryPath:(NSString *)path {
    if (![path isKindOfClass:NSString.class] || !path.length) return YES;
    NSString *normalized = [self normalizeArchiveEntryPath:path];
    for (NSString *part in normalized.pathComponents) {
        if ([part isEqualToString:@"__MACOSX"] || [part isEqualToString:@".DS_Store"]) {
            return YES;
        }
    }
    return NO;
}

+ (BOOL)isSafeSingleFileName:(NSString *)fileName {
    if (![fileName isKindOfClass:NSString.class] || !fileName.length) return NO;
    if (PJContainsControlOrNulCharacter(fileName)) return NO;
    if ([fileName containsString:@"/"] || [fileName containsString:@"\\"] || [fileName containsString:@":"]) return NO;
    if ([fileName isEqualToString:@"."] || [fileName isEqualToString:@".."] || [fileName isEqualToString:@".DS_Store"]) return NO;
    if (![fileName isEqualToString:fileName.lastPathComponent]) return NO;
    return YES;
}

+ (NSString *)sanitizedRelativePath:(NSString *)relativePath error:(NSError **)error {
    if (![relativePath isKindOfClass:NSString.class] || !relativePath.length) {
        if (error) *error = PJArchiveSecurityError(1, @"Empty modpack file path.");
        return nil;
    }
    if (PJContainsControlOrNulCharacter(relativePath)) {
        if (error) *error = PJArchiveSecurityError(1, @"Unsafe control character in modpack path.");
        return nil;
    }
    if ([relativePath hasPrefix:@"/"] || [relativePath containsString:@"\\"] || [relativePath containsString:@":"]) {
        if (error) *error = PJArchiveSecurityError(1, @"Unsafe modpack path.");
        return nil;
    }
    NSString *trimmed = relativePath;
    while ([trimmed hasPrefix:@"./"]) {
        trimmed = [trimmed substringFromIndex:2];
    }
    if (!trimmed.length || [trimmed hasPrefix:@"/"] || [trimmed hasSuffix:@"/"]) {
        if (error) *error = PJArchiveSecurityError(1, @"Unsafe modpack path.");
        return nil;
    }
    NSArray<NSString *> *rawComponents = [trimmed componentsSeparatedByString:@"/"];
    NSMutableArray<NSString *> *clean = [NSMutableArray arrayWithCapacity:rawComponents.count];
    for (NSString *part in rawComponents) {
        if (!part.length || [part isEqualToString:@"."] || [part isEqualToString:@".."]) {
            if (error) *error = PJArchiveSecurityError(1, @"Unsafe modpack path traversal.");
            return nil;
        }
        [clean addObject:part];
    }
    return [clean componentsJoinedByString:@"/"];
}

+ (NSString *)safeDestinationPathForRelativePath:(NSString *)relativePath
                                       underRoot:(NSString *)rootPath
                                           error:(NSError **)error {
    if (![rootPath isKindOfClass:NSString.class] || !rootPath.length) {
        if (error) *error = PJArchiveSecurityError(1, @"Invalid destination root path.");
        return nil;
    }
    NSString *sanitized = [self sanitizedRelativePath:relativePath error:error];
    if (!sanitized) return nil;

    NSString *top = [sanitized.pathComponents.firstObject lowercaseString];
    if ([top hasPrefix:@".pocketj"] || [@[@"launcher_profiles.json", @"launcher_accounts.json", @"versions", @"libraries", @"assets", @"variants"] containsObject:top]) {
        if (error) *error = PJArchiveSecurityError(1, @"A package may not replace launcher metadata or shared runtime files.");
        return nil;
    }
    NSString *canonicalRoot = PJCanonicalizePathWithExistingAncestors(rootPath);
    if (!canonicalRoot.length) {
        if (error) *error = PJArchiveSecurityError(1, @"Invalid destination root path.");
        return nil;
    }

    NSString *cursor = canonicalRoot;
    NSArray<NSString *> *parts = [sanitized componentsSeparatedByString:@"/"];
    for (NSString *part in parts) {
        cursor = [cursor stringByAppendingPathComponent:part];
        struct stat st;
        if (lstat(cursor.fileSystemRepresentation, &st) == 0 && S_ISLNK(st.st_mode)) {
            if (error) *error = PJArchiveSecurityError(2, @"Destination path traverses a symbolic link.");
            return nil;
        }
    }

    NSString *canonicalTarget = PJCanonicalizePathWithExistingAncestors(cursor);
    NSString *rootPrefix = [canonicalRoot hasSuffix:@"/"]
        ? canonicalRoot : [canonicalRoot stringByAppendingString:@"/"];
    if (![canonicalTarget hasPrefix:rootPrefix]) {
        if (error) *error = PJArchiveSecurityError(1, @"Destination path escapes the instance folder.");
        return nil;
    }
    return canonicalTarget;
}

#pragma mark - Archive Prefix Detection & Extraction

+ (NSString *)detectArchiveRootPrefix:(UZKArchive *)archive
                     manifestFilename:(NSString *)manifestFilename
                       explicitPrefix:(NSString *)explicitPrefix
                                error:(NSError **)error {
    if (!archive || !manifestFilename.length) {
        if (error) *error = PJArchiveSecurityError(1, @"Invalid modpack archive or manifest name.");
        return nil;
    }
    NSError *listError = nil;
    NSArray<UZKFileInfo *> *entries = [archive listFileInfo:&listError];
    if (!entries.count) {
        if (error) *error = listError ?: PJArchiveSecurityError(1, @"Modpack archive is empty or unreadable.");
        return nil;
    }

    NSMutableSet<NSString *> *normalizedFiles = [NSMutableSet setWithCapacity:entries.count];
    NSMutableArray<NSString *> *manifestMatches = [NSMutableArray array];

    for (UZKFileInfo *info in entries) {
        if (!info.filename.length) continue;
        if ([self isIgnoredArchiveEntryPath:info.filename]) continue;
        if (info.isDirectory || [info.filename hasSuffix:@"/"]) continue;
        NSString *normalized = [self normalizeArchiveEntryPath:info.filename];
        if (!normalized.length) continue;
        [normalizedFiles addObject:normalized];
        if ([normalized isEqualToString:manifestFilename] ||
            [normalized hasSuffix:[@"/" stringByAppendingString:manifestFilename]]) {
            [manifestMatches addObject:normalized];
        }
    }

    if ([explicitPrefix isKindOfClass:NSString.class] && explicitPrefix.length > 0) {
        NSString *cleanPrefix = [self normalizeArchiveEntryPath:explicitPrefix];
        while ([cleanPrefix hasSuffix:@"/"]) {
            cleanPrefix = [cleanPrefix substringToIndex:cleanPrefix.length - 1];
        }
        if (cleanPrefix.length > 0) {
            NSError *prefixErr = nil;
            NSString *sanitizedPrefix = [self sanitizedRelativePath:cleanPrefix error:&prefixErr];
            if (!sanitizedPrefix) {
                if (error) *error = prefixErr;
                return nil;
            }
            NSString *candidateManifest = [sanitizedPrefix stringByAppendingPathComponent:manifestFilename];
            if ([normalizedFiles containsObject:candidateManifest]) {
                return sanitizedPrefix;
            }
        }
    }

    if (!manifestMatches.count) {
        if (error) {
            *error = [NSError errorWithDomain:PJModpackErrorDomain
                                         code:404
                                     userInfo:@{NSLocalizedDescriptionKey:
                                         [NSString stringWithFormat:@"Missing %@ in modpack archive.", manifestFilename]}];
        }
        return nil;
    }

    [manifestMatches sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        NSUInteger depthA = a.pathComponents.count;
        NSUInteger depthB = b.pathComponents.count;
        if (depthA != depthB) return depthA < depthB ? NSOrderedAscending : NSOrderedDescending;
        return [a compare:b];
    }];

    NSString *best = manifestMatches.firstObject;
    if (manifestMatches.count > 1 &&
        [manifestMatches[1] pathComponents].count == best.pathComponents.count) {
        if (error) {
            *error = [NSError errorWithDomain:PJModpackErrorDomain
                                         code:422
                                     userInfo:@{NSLocalizedDescriptionKey:
                                         [NSString stringWithFormat:@"Ambiguous modpack archive: multiple %@ files found.", manifestFilename]}];
        }
        return nil;
    }

    if ([best isEqualToString:manifestFilename]) {
        return @"";
    }
    NSString *prefix = best.stringByDeletingLastPathComponent;
    NSError *prefixErr = nil;
    NSString *sanitized = [self sanitizedRelativePath:prefix error:&prefixErr];
    if (!sanitized) {
        if (error) *error = prefixErr;
        return nil;
    }
    return sanitized;
}

+ (NSData *)extractFileDataFromArchive:(UZKArchive *)archive
                        normalizedPath:(NSString *)normalizedPath
                                 error:(NSError **)error {
    if (!archive || !normalizedPath.length) {
        if (error) *error = PJArchiveSecurityError(1, @"Invalid archive lookup path.");
        return nil;
    }
    NSString *cleanTarget = [self normalizeArchiveEntryPath:normalizedPath];
    NSError *listError = nil;
    NSArray<UZKFileInfo *> *entries = [archive listFileInfo:&listError];
    for (UZKFileInfo *info in entries) {
        if (info.isDirectory || [self isIgnoredArchiveEntryPath:info.filename]) continue;
        if ([[self normalizeArchiveEntryPath:info.filename] isEqualToString:cleanTarget]) {
            if ((info.posixPermissions & S_IFMT) == S_IFLNK) {
                if (error) *error = PJArchiveSecurityError(2, @"Archive manifest entry is a symbolic link.");
                return nil;
            }
            if (info.isEncryptedWithPassword) {
                if (error) *error = PJArchiveSecurityError(3, @"Archive is password protected.");
                return nil;
            }
            return [archive extractData:info error:error];
        }
    }
    return [archive extractDataFromFile:cleanTarget error:error];
}

+ (void)archive:(UZKArchive *)archive extractDirectory:(NSString *)dir toPath:(NSString *)path error:(NSError *__autoreleasing *)error {
    [self archive:archive
 extractDirectory:dir
           toPath:path
    maxTotalBytes:PJModpackDefaultMaxOverrideBytes
   extractedCount:NULL
            error:error];
}

+ (BOOL)archive:(UZKArchive *)archive
extractDirectory:(NSString *)dir
          toPath:(NSString *)path
   maxTotalBytes:(unsigned long long)maxTotalBytes
  extractedCount:(NSUInteger *)extractedCount
           error:(NSError **)error {
    if (extractedCount) *extractedCount = 0;
    if (!archive || ![dir isKindOfClass:NSString.class] || ![path isKindOfClass:NSString.class] || !path.length) {
        if (error) *error = PJArchiveSecurityError(1, @"Invalid override extraction arguments.");
        return NO;
    }

    NSString *cleanDir = [self normalizeArchiveEntryPath:dir];
    while ([cleanDir hasSuffix:@"/"]) {
        cleanDir = [cleanDir substringToIndex:cleanDir.length - 1];
    }
    NSError *dirError = nil;
    NSString *sanitizedDir = [self sanitizedRelativePath:cleanDir error:&dirError];
    if (!sanitizedDir) {
        if (error) *error = dirError ?: PJArchiveSecurityError(1, @"Unsafe modpack override directory.");
        return NO;
    }

    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:error]) {
        return NO;
    }

    NSString *prefix = [sanitizedDir stringByAppendingString:@"/"];
    NSError *listError = nil;
    NSArray<UZKFileInfo *> *entries = [archive listFileInfo:&listError];
    if (!entries) {
        if (error) *error = listError ?: PJArchiveSecurityError(1, @"Failed to inspect modpack archive entries.");
        return NO;
    }

    unsigned long long totalDeclaredBytes = 0;
    unsigned long long totalActualBytes = 0;
    NSUInteger filesExtracted = 0;
    unsigned long long effectiveMaxBytes = maxTotalBytes > 0 ? maxTotalBytes : PJModpackDefaultMaxOverrideBytes;
    BOOL supportsStreaming = [archive respondsToSelector:@selector(extractBufferedDataFromFile:error:action:)];

    for (UZKFileInfo *fileInfo in entries) {
        if (!fileInfo.filename.length) continue;
        if ([self isIgnoredArchiveEntryPath:fileInfo.filename]) continue;

        NSString *normalizedName = [self normalizeArchiveEntryPath:fileInfo.filename];
        if (![normalizedName hasPrefix:prefix] || normalizedName.length <= prefix.length) {
            continue;
        }

        if ((fileInfo.posixPermissions & S_IFMT) == S_IFLNK) {
            if (error) *error = PJArchiveSecurityError(2, @"Archive override contains a symbolic link.");
            return NO;
        }
        if (fileInfo.isEncryptedWithPassword) {
            if (error) *error = PJArchiveSecurityError(3, @"Archive override is password protected.");
            return NO;
        }

        NSString *relative = [normalizedName substringFromIndex:prefix.length];
        BOOL isDir = fileInfo.isDirectory || [relative hasSuffix:@"/"];
        while (isDir && [relative hasSuffix:@"/"]) {
            relative = [relative substringToIndex:relative.length - 1];
        }
        if (!relative.length) continue;

        NSString *destItemPath = [self safeDestinationPathForRelativePath:relative underRoot:path error:error];
        if (!destItemPath) {
            return NO;
        }

        NSString *destDirPath = isDir ? destItemPath : destItemPath.stringByDeletingLastPathComponent;
        if (![fm createDirectoryAtPath:destDirPath withIntermediateDirectories:YES attributes:nil error:error]) {
            return NO;
        }
        if (isDir) {
            continue;
        }

        filesExtracted++;
        if (filesExtracted > PJModpackMaxOverrideFileCount) {
            if (error) *error = PJArchiveSecurityError(4, @"Override directory contains too many files.");
            return NO;
        }
        if (fileInfo.uncompressedSize > effectiveMaxBytes ||
            totalDeclaredBytes > effectiveMaxBytes - fileInfo.uncompressedSize) {
            if (error) *error = PJArchiveSecurityError(5, @"Override uncompressed size exceeds the safety limit.");
            return NO;
        }
        totalDeclaredBytes += fileInfo.uncompressedSize;

        // Re-check destination symlink right before writing.
        struct stat existingStat;
        if (lstat(destItemPath.fileSystemRepresentation, &existingStat) == 0 && S_ISLNK(existingStat.st_mode)) {
            if (error) *error = PJArchiveSecurityError(2, @"Refusing to overwrite a symbolic link.");
            return NO;
        }

        NSString *tempName = [NSString stringWithFormat:@".%@.pocketj.tmp.%@",
            destItemPath.lastPathComponent, NSUUID.UUID.UUIDString];
        NSString *tempPath = [destDirPath stringByAppendingPathComponent:tempName];

        if (supportsStreaming) {
            if (![fm createFileAtPath:tempPath contents:nil attributes:nil]) {
                if (error) *error = PJArchiveSecurityError(6, @"Failed to create temporary override file.");
                return NO;
            }
            NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:tempPath];
            if (!handle) {
                [fm removeItemAtPath:tempPath error:nil];
                if (error) *error = PJArchiveSecurityError(6, @"Failed to open temporary override file.");
                return NO;
            }
            __block BOOL limitExceeded = NO;
            __block NSError *writeError = nil;
            __block unsigned long long runningBytes = totalActualBytes;
            NSError *extractError = nil;
            BOOL ok = [archive extractBufferedDataFromFile:fileInfo.filename
                                                     error:&extractError
                                                    action:^(NSData *chunk, CGFloat percent) {
                (void)percent;
                if (limitExceeded || writeError || !chunk.length) return;
                if (chunk.length > effectiveMaxBytes || runningBytes > effectiveMaxBytes - chunk.length) {
                    limitExceeded = YES;
                    return;
                }
                runningBytes += chunk.length;
                @try {
                    [handle writeData:chunk];
                } @catch (NSException *exception) {
                    writeError = PJArchiveSecurityError(6, exception.reason ?: @"Failed to write override file.");
                }
            }];
            [handle closeFile];
            if (!ok || limitExceeded || writeError) {
                [fm removeItemAtPath:tempPath error:nil];
                if (error) {
                    if (limitExceeded) {
                        *error = PJArchiveSecurityError(5, @"Override extraction exceeded the maximum allowed size.");
                    } else {
                        *error = writeError ?: extractError ?: PJArchiveSecurityError(6, @"Failed to extract override file.");
                    }
                }
                return NO;
            }
            totalActualBytes = runningBytes;
        } else {
            NSError *extractError = nil;
            NSData *data = [archive extractData:fileInfo error:&extractError];
            if (!data) {
                if (error) *error = extractError ?: PJArchiveSecurityError(6, @"Failed to extract override data.");
                return NO;
            }
            if (data.length > effectiveMaxBytes || totalActualBytes > effectiveMaxBytes - data.length) {
                if (error) *error = PJArchiveSecurityError(5, @"Override extraction exceeded the maximum allowed size.");
                return NO;
            }
            totalActualBytes += data.length;
            if (![data writeToFile:tempPath options:NSDataWritingAtomic error:error]) {
                [fm removeItemAtPath:tempPath error:nil];
                return NO;
            }
        }

        NSError *replaceError = nil;
        BOOL committed = NO;
        if ([fm fileExistsAtPath:destItemPath]) {
            NSURL *resultURL = nil;
            committed = [fm replaceItemAtURL:[NSURL fileURLWithPath:destItemPath]
                               withItemAtURL:[NSURL fileURLWithPath:tempPath]
                              backupItemName:nil
                                     options:NSFileManagerItemReplacementUsingNewMetadataOnly
                            resultingItemURL:&resultURL
                                       error:&replaceError];
        } else {
            committed = [fm moveItemAtPath:tempPath toPath:destItemPath error:&replaceError];
        }
        if (!committed) {
            [fm removeItemAtPath:tempPath error:nil];
            if (error) *error = replaceError ?: PJArchiveSecurityError(6, @"Failed to commit override file.");
            return NO;
        }
        NSLog(@"[ModpackDL] Extracted %@", normalizedName);
    }

    if (extractedCount) *extractedCount = filesExtracted;
    return YES;
}

#pragma mark - URL Validation

+ (BOOL)isValidDownloadURLString:(id)candidate {
    if (![candidate isKindOfClass:NSString.class]) return NO;
    NSString *trimmed = [(NSString *)candidate stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!trimmed.length) return NO;
    NSURL *url = [NSURL URLWithString:trimmed];
    if (!url || !url.host.length) return NO;
    NSString *scheme = url.scheme.lowercaseString;
    return [scheme isEqualToString:@"https"] || [scheme isEqualToString:@"http"];
}

+ (NSArray<NSString *> *)validDownloadURLsFromArray:(id)candidates {
    if (![candidates isKindOfClass:NSArray.class]) return @[];
    NSMutableArray<NSString *> *result = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (id item in (NSArray *)candidates) {
        if (![self isValidDownloadURLString:item]) continue;
        NSString *trimmed = [(NSString *)item stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if ([seen containsObject:trimmed]) continue;
        [seen addObject:trimmed];
        [result addObject:trimmed];
    }
    return result;
}

#pragma mark - Dependencies

+ (NSDictionary *)infoForDependencies:(NSDictionary *)dependency {
    NSMutableDictionary *info = [NSMutableDictionary new];
    if (![dependency isKindOfClass:NSDictionary.class]) {
        return info;
    }
    NSString *minecraftVersion = [dependency[@"minecraft"] isKindOfClass:NSString.class]
        ? dependency[@"minecraft"] : @"";
    if (!minecraftVersion.length) {
        return info;
    }
    NSString *forge = [dependency[@"forge"] isKindOfClass:NSString.class] ? dependency[@"forge"] : @"";
    NSString *neoforge = [dependency[@"neoforge"] isKindOfClass:NSString.class] ? dependency[@"neoforge"] : @"";
    NSString *fabric = [dependency[@"fabric-loader"] isKindOfClass:NSString.class] ? dependency[@"fabric-loader"] : @"";
    NSString *quilt = [dependency[@"quilt-loader"] isKindOfClass:NSString.class] ? dependency[@"quilt-loader"] : @"";

    if (forge.length) {
        info[@"id"] = [NSString stringWithFormat:@"%@-forge-%@", minecraftVersion, forge];
    } else if (neoforge.length) {
        info[@"id"] = [NSString stringWithFormat:@"neoforge-%@", neoforge];
    } else if (fabric.length) {
        info[@"id"] = [NSString stringWithFormat:@"fabric-loader-%@-%@", fabric, minecraftVersion];
        info[@"json"] = [NSString stringWithFormat:FabricUtils.endpoints[@"Fabric"][@"json"], minecraftVersion, fabric];
    } else if (quilt.length) {
        info[@"id"] = [NSString stringWithFormat:@"quilt-loader-%@-%@", quilt, minecraftVersion];
        info[@"json"] = [NSString stringWithFormat:FabricUtils.endpoints[@"Quilt"][@"json"], minecraftVersion, quilt];
    }
    return info;
}

#pragma mark - Streaming Hashes & Verified Content Cache

+ (BOOL)isValidHexHash:(NSString *)hash expectedLength:(NSUInteger)length {
    if (![hash isKindOfClass:NSString.class] || hash.length != length) return NO;
    static NSCharacterSet *nonHex = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        nonHex = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"] invertedSet];
    });
    return [hash rangeOfCharacterFromSet:nonHex].location == NSNotFound;
}

+ (NSString *)sha1ForFileAtPath:(NSString *)path {
    if (!PJIsRegularNonSymlinkFile(path, NULL)) return nil;
    NSInputStream *stream = [NSInputStream inputStreamWithFileAtPath:path];
    if (!stream) return nil;
    [stream open];
    CC_SHA1_CTX ctx;
    CC_SHA1_Init(&ctx);
    uint8_t buffer[PJModpackHashChunkSize];
    BOOL failed = NO;
    while (YES) {
        NSInteger read = [stream read:buffer maxLength:sizeof(buffer)];
        if (read < 0) { failed = YES; break; }
        if (read == 0) break;
        CC_SHA1_Update(&ctx, buffer, (CC_LONG)read);
    }
    [stream close];
    if (failed) return nil;
    unsigned char digest[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1_Final(digest, &ctx);
    return PJHexString(digest, CC_SHA1_DIGEST_LENGTH);
}

+ (NSString *)sha512ForFileAtPath:(NSString *)path {
    if (!PJIsRegularNonSymlinkFile(path, NULL)) return nil;
    NSInputStream *stream = [NSInputStream inputStreamWithFileAtPath:path];
    if (!stream) return nil;
    [stream open];
    CC_SHA512_CTX ctx;
    CC_SHA512_Init(&ctx);
    uint8_t buffer[PJModpackHashChunkSize];
    BOOL failed = NO;
    while (YES) {
        NSInteger read = [stream read:buffer maxLength:sizeof(buffer)];
        if (read < 0) { failed = YES; break; }
        if (read == 0) break;
        CC_SHA512_Update(&ctx, buffer, (CC_LONG)read);
    }
    [stream close];
    if (failed) return nil;
    unsigned char digest[CC_SHA512_DIGEST_LENGTH];
    CC_SHA512_Final(digest, &ctx);
    return PJHexString(digest, CC_SHA512_DIGEST_LENGTH);
}

+ (NSString *)md5ForFileAtPath:(NSString *)path {
    if (!PJIsRegularNonSymlinkFile(path, NULL)) return nil;
    NSInputStream *stream = [NSInputStream inputStreamWithFileAtPath:path];
    if (!stream) return nil;
    [stream open];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    CC_MD5_CTX ctx;
    CC_MD5_Init(&ctx);
    uint8_t buffer[PJModpackHashChunkSize];
    BOOL failed = NO;
    while (YES) {
        NSInteger read = [stream read:buffer maxLength:sizeof(buffer)];
        if (read < 0) { failed = YES; break; }
        if (read == 0) break;
        CC_MD5_Update(&ctx, buffer, (CC_LONG)read);
    }
    [stream close];
    if (failed) return nil;
    unsigned char digest[CC_MD5_DIGEST_LENGTH];
    CC_MD5_Final(digest, &ctx);
#pragma clang diagnostic pop
    return PJHexString(digest, CC_MD5_DIGEST_LENGTH);
}

+ (BOOL)verifyFileAtPath:(NSString *)path
            expectedSize:(unsigned long long)expectedSize
                    sha1:(NSString *)sha1
                  sha512:(NSString *)sha512
                     md5:(NSString *)md5 {
    unsigned long long actualSize = 0;
    if (!PJIsRegularNonSymlinkFile(path, &actualSize)) return NO;
    if (expectedSize > 0 && actualSize != expectedSize) return NO;

    BOOL hasSha512 = [self isValidHexHash:sha512 expectedLength:128];
    BOOL hasSha1 = [self isValidHexHash:sha1 expectedLength:40];
    BOOL hasMd5 = [self isValidHexHash:md5 expectedLength:32];
    if (!hasSha512 && !hasSha1 && !hasMd5) {
        return NO;
    }
    if (hasSha512) {
        NSString *actual = [self sha512ForFileAtPath:path];
        if (!actual || [actual caseInsensitiveCompare:sha512] != NSOrderedSame) return NO;
    }
    if (hasSha1) {
        NSString *actual = [self sha1ForFileAtPath:path];
        if (!actual || [actual caseInsensitiveCompare:sha1] != NSOrderedSame) return NO;
    }
    if (hasMd5 && (!hasSha512 && !hasSha1)) {
        NSString *actual = [self md5ForFileAtPath:path];
        if (!actual || [actual caseInsensitiveCompare:md5] != NSOrderedSame) return NO;
    } else if (hasMd5) {
        NSString *actual = [self md5ForFileAtPath:path];
        if (!actual || [actual caseInsensitiveCompare:md5] != NSOrderedSame) return NO;
    }
    return YES;
}

+ (NSString *)defaultContentCacheRootForGameRoot:(NSString *)gameRoot {
    NSString *sharedRoot = [PocketJSharedResources sharedRoot];
    if (sharedRoot.length) {
        return [sharedRoot stringByAppendingPathComponent:@"modpack-objects"];
    }
    if (gameRoot.length) {
        return [gameRoot stringByAppendingPathComponent:@".pocketj-cache/objects"];
    }
    return nil;
}

+ (NSString *)cachePathForAlgorithm:(NSString *)algorithm hash:(NSString *)hash cacheRoot:(NSString *)cacheRoot {
    if (!cacheRoot.length || hash.length < 4) return nil;
    NSString *lower = hash.lowercaseString;
    NSString *bucket = [lower substringToIndex:2];
    return [[[cacheRoot stringByAppendingPathComponent:algorithm]
        stringByAppendingPathComponent:bucket]
        stringByAppendingPathComponent:lower];
}

+ (BOOL)atomicCopyFileAtPath:(NSString *)sourcePath toPath:(NSString *)destPath error:(NSError **)error {
    if (!sourcePath.length || !destPath.length) {
        if (error) *error = PJArchiveSecurityError(6, @"Invalid copy paths.");
        return NO;
    }
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *destDir = destPath.stringByDeletingLastPathComponent;
    if (![fm createDirectoryAtPath:destDir withIntermediateDirectories:YES attributes:nil error:error]) {
        return NO;
    }
    NSString *tempPath = [destDir stringByAppendingPathComponent:
        [NSString stringWithFormat:@".%@.pocketj.copy.%@", destPath.lastPathComponent, NSUUID.UUID.UUIDString]];
    if (![fm copyItemAtPath:sourcePath toPath:tempPath error:error]) {
        [fm removeItemAtPath:tempPath error:nil];
        return NO;
    }
    BOOL committed = NO;
    if ([fm fileExistsAtPath:destPath]) {
        NSURL *resultURL = nil;
        committed = [fm replaceItemAtURL:[NSURL fileURLWithPath:destPath]
                           withItemAtURL:[NSURL fileURLWithPath:tempPath]
                          backupItemName:nil
                                 options:NSFileManagerItemReplacementUsingNewMetadataOnly
                        resultingItemURL:&resultURL
                                   error:error];
    } else {
        committed = [fm moveItemAtPath:tempPath toPath:destPath error:error];
    }
    if (!committed) {
        [fm removeItemAtPath:tempPath error:nil];
        return NO;
    }
    return YES;
}

+ (BOOL)materializeCachedFileToPath:(NSString *)destPath
                       expectedSize:(unsigned long long)expectedSize
                               sha1:(NSString *)sha1
                             sha512:(NSString *)sha512
                                md5:(NSString *)md5
                          cacheRoot:(NSString *)cacheRoot
                              error:(NSError **)error {
    if (!destPath.length) return NO;
    BOOL hasHash = [self isValidHexHash:sha512 expectedLength:128] ||
                   [self isValidHexHash:sha1 expectedLength:40] ||
                   [self isValidHexHash:md5 expectedLength:32];
    if (!hasHash) return NO;

    // Already valid on disk at destination.
    if ([self verifyFileAtPath:destPath expectedSize:expectedSize sha1:sha1 sha512:sha512 md5:md5]) {
        if (cacheRoot.length) {
            [self storeVerifiedFileAtPath:destPath sha1:sha1 sha512:sha512 md5:md5 cacheRoot:cacheRoot];
        }
        return YES;
    }

    if (!cacheRoot.length) return NO;

    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    if ([self isValidHexHash:sha512 expectedLength:128]) {
        NSString *p = [self cachePathForAlgorithm:@"sha512" hash:sha512 cacheRoot:cacheRoot];
        if (p) [candidates addObject:p];
    }
    if ([self isValidHexHash:sha1 expectedLength:40]) {
        NSString *p = [self cachePathForAlgorithm:@"sha1" hash:sha1 cacheRoot:cacheRoot];
        if (p) [candidates addObject:p];
    }
    if ([self isValidHexHash:md5 expectedLength:32] && !candidates.count) {
        NSString *p = [self cachePathForAlgorithm:@"md5" hash:md5 cacheRoot:cacheRoot];
        if (p) [candidates addObject:p];
    }

    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *cachedPath in candidates) {
        if (![fm fileExistsAtPath:cachedPath]) continue;
        if ([self verifyFileAtPath:cachedPath expectedSize:expectedSize sha1:sha1 sha512:sha512 md5:md5]) {
            if ([self atomicCopyFileAtPath:cachedPath toPath:destPath error:error]) {
                return YES;
            }
        } else {
            // Corrupt cache object: discard it instead of poisoning future installs.
            [fm removeItemAtPath:cachedPath error:nil];
        }
    }
    return NO;
}

+ (BOOL)storeVerifiedFileAtPath:(NSString *)sourcePath
                           sha1:(NSString *)sha1
                         sha512:(NSString *)sha512
                            md5:(NSString *)md5
                      cacheRoot:(NSString *)cacheRoot {
    if (!sourcePath.length || !cacheRoot.length) return NO;
    if (![self verifyFileAtPath:sourcePath expectedSize:0 sha1:sha1 sha512:sha512 md5:md5]) {
        return NO;
    }
    NSFileManager *fm = NSFileManager.defaultManager;
    BOOL storedAny = NO;

    if ([self isValidHexHash:sha512 expectedLength:128]) {
        NSString *target = [self cachePathForAlgorithm:@"sha512" hash:sha512 cacheRoot:cacheRoot];
        if (target && ![fm fileExistsAtPath:target]) {
            if ([self atomicCopyFileAtPath:sourcePath toPath:target error:nil]) storedAny = YES;
        } else if (target) {
            storedAny = YES;
        }
    }
    if ([self isValidHexHash:sha1 expectedLength:40]) {
        NSString *target = [self cachePathForAlgorithm:@"sha1" hash:sha1 cacheRoot:cacheRoot];
        if (target && ![fm fileExistsAtPath:target]) {
            if ([self atomicCopyFileAtPath:sourcePath toPath:target error:nil]) storedAny = YES;
        } else if (target) {
            storedAny = YES;
        }
    }
    if ([self isValidHexHash:md5 expectedLength:32] &&
        ![self isValidHexHash:sha512 expectedLength:128] &&
        ![self isValidHexHash:sha1 expectedLength:40]) {
        NSString *target = [self cachePathForAlgorithm:@"md5" hash:md5 cacheRoot:cacheRoot];
        if (target && ![fm fileExistsAtPath:target]) {
            if ([self atomicCopyFileAtPath:sourcePath toPath:target error:nil]) storedAny = YES;
        } else if (target) {
            storedAny = YES;
        }
    }
    return storedAny;
}

#pragma mark - Pinned Profile Persistence

+ (BOOL)applyProfileValues:(NSDictionary *)values
                removeKeys:(NSArray<NSString *> *)removeKeys
           toTargetProfile:(NSMutableDictionary *)targetProfile
                  gameRoot:(NSString *)gameRoot {
    NSDictionary *safeValues = [values isKindOfClass:NSDictionary.class] ? values : @{};
    NSArray<NSString *> *safeRemovals = [removeKeys isKindOfClass:NSArray.class] ? removeKeys : @[];

    // The coordinator owns the disk commit after transfers and overrides succeed.
    // Providers receive a detached copy, never the live global profile.
    if (![targetProfile isKindOfClass:NSMutableDictionary.class]) return NO;
    [targetProfile addEntriesFromDictionary:safeValues];
    for (NSString *key in safeRemovals) [targetProfile removeObjectForKey:key];
    return YES;
}

@end
