#include "PocketJEnvironment.h"
#import "PocketJDownloadManager.h"
#import "PocketJSourceRegistry.h"
#import "PocketJPreferenceAccess.h"

NSNotificationName const PocketJDownloadConcurrencyDidChange = @"PocketJDownloadConcurrencyDidChange";

#import <CommonCrypto/CommonDigest.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static NSString *const PJDownloadErrorDomain = @"PocketJ.Download";
static NSString *const PJDownloadStateKey = @"pocketj.download.state";
NSNotificationName const PocketJDownloadSourceDidChangeNotification =
    @"PocketJDownloadSourceDidChangeNotification";
static const NSUInteger PJDownloadAttemptsPerSource = 3;
static const NSUInteger PJDownloadFailuresBeforeFallback = 2;
static const NSTimeInterval PJDownloadRetryBaseDelay = 0.15;
static const NSTimeInterval PJDownloadRetryMaxDelay = 5.0;

typedef struct {
    BOOL valid;
    long long start;
    long long end;
    long long total; // -1 when '*'
} PJContentRange;

static NSString *PJTrimmedString(NSString *_Nullable value) {
    if (![value isKindOfClass:NSString.class] || !value.length) return @"";
    return [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static BOOL PJParseNonNegativeLongLong(NSString *text, long long *outValue) {
    NSString *trimmed = PJTrimmedString(text);
    if (!trimmed.length) return NO;
    const char *cstr = trimmed.UTF8String;
    if (!cstr || cstr[0] < '0' || cstr[0] > '9') return NO;
    errno = 0;
    char *endPtr = NULL;
    long long parsed = strtoll(cstr, &endPtr, 10);
    if (errno != 0 || endPtr == cstr || *endPtr != '\0' || parsed < 0) return NO;
    if (outValue) *outValue = parsed;
    return YES;
}

static PJContentRange PJParseContentRange(NSString *_Nullable header) {
    PJContentRange invalid = {NO, 0, 0, -1};
    NSString *trimmed = PJTrimmedString(header);
    if (!trimmed.length) return invalid;
    NSRange space = [trimmed rangeOfString:@" "];
    if (space.location == NSNotFound) return invalid;
    NSString *unit = [trimmed substringToIndex:space.location];
    if ([unit caseInsensitiveCompare:@"bytes"] != NSOrderedSame) return invalid;
    NSString *spec = PJTrimmedString([trimmed substringFromIndex:space.location + 1]);
    NSRange slash = [spec rangeOfString:@"/"];
    if (slash.location == NSNotFound) return invalid;
    NSString *rangePart = PJTrimmedString([spec substringToIndex:slash.location]);
    NSString *totalPart = PJTrimmedString([spec substringFromIndex:slash.location + 1]);
    NSRange dash = [rangePart rangeOfString:@"-"];
    if (dash.location == NSNotFound) return invalid;
    NSString *startPart = [rangePart substringToIndex:dash.location];
    NSString *endPart = [rangePart substringFromIndex:dash.location + 1];

    long long start = 0;
    long long end = 0;
    long long total = -1;
    if (!PJParseNonNegativeLongLong(startPart, &start)) return invalid;
    if (!PJParseNonNegativeLongLong(endPart, &end)) return invalid;
    if (end < start) return invalid;
    if (![totalPart isEqualToString:@"*"]) {
        if (!PJParseNonNegativeLongLong(totalPart, &total)) return invalid;
        if (total <= 0 || end >= total) return invalid;
    }
    PJContentRange result = {YES, start, end, total};
    return result;
}

static NSString *_Nullable PJHTTPHeaderValue(NSHTTPURLResponse *response, NSString *name) {
    if (![response isKindOfClass:NSHTTPURLResponse.class] || !name.length) return nil;
    if ([response respondsToSelector:@selector(valueForHTTPHeaderField:)]) {
        NSString *value = [response valueForHTTPHeaderField:name];
        if (value.length) return value;
    }
    for (id key in response.allHeaderFields) {
        if ([key isKindOfClass:NSString.class] &&
            [(NSString *)key caseInsensitiveCompare:name] == NSOrderedSame) {
            id raw = response.allHeaderFields[key];
            if ([raw isKindOfClass:NSString.class]) return raw;
        }
    }
    return nil;
}

static NSTimeInterval PJParseRetryAfterSeconds(NSHTTPURLResponse *response) {
    NSString *raw = PJTrimmedString(PJHTTPHeaderValue(response, @"Retry-After"));
    if (!raw.length) return 0;
    long long seconds = 0;
    if (PJParseNonNegativeLongLong(raw, &seconds)) {
        return MIN(PJDownloadRetryMaxDelay, (NSTimeInterval)seconds);
    }
    return 0;
}

static NSError *PJDownloadError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:PJDownloadErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"下载失败。"}];
}

static NSError *PJCancelledError(void) {
    return PJDownloadError(NSURLErrorCancelled, @"下载已取消。");
}

static BOOL PJIsCancelledError(NSError *_Nullable error) {
    if (!error) return NO;
    if ([error.domain isEqualToString:NSURLErrorDomain] && error.code == NSURLErrorCancelled) return YES;
    if ([error.domain isEqualToString:PJDownloadErrorDomain] &&
        (error.code == NSURLErrorCancelled || error.code == NSUserCancelledError)) return YES;
    return NO;
}

static BOOL PJIsFatalLocalError(NSError *_Nullable error) {
    if (!error) return NO;
    if ([error.domain isEqualToString:NSPOSIXErrorDomain]) {
        return error.code == EISDIR || error.code == EACCES || error.code == EPERM ||
               error.code == EROFS || error.code == ENAMETOOLONG || error.code == ENOTDIR;
    }
    return NO;
}

static BOOL PJIsRetryableFailure(NSError *_Nullable error, NSInteger httpStatus) {
    if (!error) return NO;
    if (PJIsCancelledError(error)) return NO;
    if (PJIsFatalLocalError(error)) return NO;
    if (httpStatus > 0) {
        if (httpStatus == 408 || httpStatus == 429 || httpStatus >= 500) return YES;
        if (httpStatus >= 400 && httpStatus < 500) return NO;
    }
    if ([error.domain isEqualToString:PJDownloadErrorDomain]) {
        if (error.code == 422) return YES; // Corrupted .part or transient bad payload.
        if (error.code == 408 || error.code == 429 || error.code >= 500) return YES;
        if (error.code >= 400 && error.code < 500) return NO;
        return YES;
    }
    if ([error.domain isEqualToString:NSURLErrorDomain]) {
        switch (error.code) {
            case NSURLErrorBadURL:
            case NSURLErrorUnsupportedURL:
            case NSURLErrorUserCancelledAuthentication:
                return NO;
            default:
                return YES;
        }
    }
    return YES;
}

static NSString *PJHexString(const unsigned char *bytes, NSUInteger length) {
    NSMutableString *result = [NSMutableString stringWithCapacity:length * 2];
    for (NSUInteger index = 0; index < length; index++) {
        [result appendFormat:@"%02x", bytes[index]];
    }
    return result;
}

static BOOL PJVerifyHashesAndSize(NSString *path,
                                  NSString *_Nullable sha1,
                                  NSString *_Nullable sha256,
                                  NSString *_Nullable sha512,
                                  long long expectedSize,
                                  BOOL (^_Nullable verifier)(NSString *path)) {
    if (!path.length) return NO;
    struct stat st;
    if (stat(path.fileSystemRepresentation, &st) != 0) return NO;
    if (!S_ISREG(st.st_mode)) return NO;
    long long actualSize = (long long)st.st_size;
    if (actualSize <= 0) return NO;
    if (expectedSize > 0 && actualSize != expectedSize) return NO;

    NSString *needSHA1 = PJTrimmedString(sha1);
    NSString *needSHA256 = PJTrimmedString(sha256);
    NSString *needSHA512 = PJTrimmedString(sha512);
    BOOL checkSHA1 = needSHA1.length > 0;
    BOOL checkSHA256 = needSHA256.length > 0;
    BOOL checkSHA512 = needSHA512.length > 0;

    if (checkSHA1 || checkSHA256 || checkSHA512) {
        int fd = open(path.fileSystemRepresentation, O_RDONLY);
        if (fd < 0) return NO;

        CC_SHA1_CTX sha1Ctx;
        CC_SHA256_CTX sha256Ctx;
        CC_SHA512_CTX sha512Ctx;
        if (checkSHA1) CC_SHA1_Init(&sha1Ctx);
        if (checkSHA256) CC_SHA256_Init(&sha256Ctx);
        if (checkSHA512) CC_SHA512_Init(&sha512Ctx);

        uint8_t buffer[65536];
        BOOL readFailed = NO;
        while (YES) {
            ssize_t n = read(fd, buffer, sizeof(buffer));
            if (n > 0) {
                if (checkSHA1) CC_SHA1_Update(&sha1Ctx, buffer, (CC_LONG)n);
                if (checkSHA256) CC_SHA256_Update(&sha256Ctx, buffer, (CC_LONG)n);
                if (checkSHA512) CC_SHA512_Update(&sha512Ctx, buffer, (CC_LONG)n);
            } else if (n == 0) {
                break;
            } else if (errno == EINTR) {
                continue;
            } else {
                readFailed = YES;
                break;
            }
        }
        close(fd);
        if (readFailed) return NO;

        if (checkSHA256) {
            unsigned char digest[CC_SHA256_DIGEST_LENGTH];
            CC_SHA256_Final(digest, &sha256Ctx);
            NSString *actual = PJHexString(digest, CC_SHA256_DIGEST_LENGTH);
            if ([actual caseInsensitiveCompare:needSHA256] != NSOrderedSame) return NO;
        }
        if (checkSHA1) {
            unsigned char digest[CC_SHA1_DIGEST_LENGTH];
            CC_SHA1_Final(digest, &sha1Ctx);
            NSString *actual = PJHexString(digest, CC_SHA1_DIGEST_LENGTH);
            if ([actual caseInsensitiveCompare:needSHA1] != NSOrderedSame) return NO;
        }
        if (checkSHA512) {
            unsigned char digest[CC_SHA512_DIGEST_LENGTH];
            CC_SHA512_Final(digest, &sha512Ctx);
            NSString *actual = PJHexString(digest, CC_SHA512_DIGEST_LENGTH);
            if ([actual caseInsensitiveCompare:needSHA512] != NSOrderedSame) return NO;
        }
    }

    if (verifier && !verifier(path)) return NO;
    return YES;
}

static BOOL PJCommitPartialFileAtomically(NSString *partialPath, NSString *localPath, NSError **outError) {
    if (!partialPath.length || !localPath.length) {
        if (outError) *outError = PJDownloadError(400, @"目标文件路径无效。");
        return NO;
    }

    const char *src = partialPath.fileSystemRepresentation;
    const char *dst = localPath.fileSystemRepresentation;

    // Never replace a directory or delete an existing file before rename succeeds.
    struct stat dstStat;
    if (lstat(dst, &dstStat) == 0 && S_ISDIR(dstStat.st_mode)) {
        if (outError) {
            *outError = [NSError errorWithDomain:NSPOSIXErrorDomain
                                            code:EISDIR
                                        userInfo:@{NSLocalizedDescriptionKey: @"目标路径是目录，无法覆盖。"}];
        }
        return NO;
    }

    struct stat srcStat;
    if (lstat(src, &srcStat) != 0 || !S_ISREG(srcStat.st_mode)) {
        int code = errno ?: ENOENT;
        if (outError) {
            *outError = [NSError errorWithDomain:NSPOSIXErrorDomain
                                            code:code
                                        userInfo:@{NSLocalizedDescriptionKey: @"临时文件缺失或类型异常。"}];
        }
        return NO;
    }

    if (rename(src, dst) != 0) {
        int err = errno;
        if (outError) {
            *outError = [NSError errorWithDomain:NSPOSIXErrorDomain
                                            code:err
                                        userInfo:@{NSLocalizedDescriptionKey:
                [NSString stringWithFormat:@"原子提交文件失败：%s", strerror(err)]}];
        }
        return NO;
    }

    // Best-effort directory fsync so the directory entry rename is durable.
    NSString *parentDir = [localPath stringByDeletingLastPathComponent];
    if (parentDir.length) {
        int dirFD = open(parentDir.fileSystemRepresentation, O_RDONLY);
        if (dirFD >= 0) {
            (void)fsync(dirFD);
            close(dirFD);
        }
    }
    return YES;
}

#pragma mark - PJDownloadSourceInfo

@interface PJDownloadSourceInfo ()
@property(nonatomic, readwrite, copy) NSString *requestIdentifier;
@property(nonatomic, readwrite) PJDownloadSourceKind kind;
@property(nonatomic, readwrite, copy) NSString *host;
@property(nonatomic, readwrite, copy, nullable) NSURL *candidateURL;
@property(nonatomic, readwrite, copy, nullable) NSURL *effectiveURL;
@property(nonatomic, readwrite, copy) NSString *providerKey;
@property(nonatomic, readwrite, copy) NSString *providerName;
@property(nonatomic, readwrite) NSUInteger candidateIndex;
@property(nonatomic, readwrite) NSUInteger candidateCount;
@property(nonatomic, readwrite) BOOL didFallback;
@property(nonatomic, readwrite) NSUInteger fallbackCount;
@property(nonatomic, readwrite, copy, nullable) NSString *previousHost;
@property(nonatomic, readwrite, copy, nullable) NSString *previousProviderName;
@property(nonatomic, readwrite) PJDownloadSourceKind previousKind;
- (instancetype)copyWithRequestIdentifier:(NSString *)requestIdentifier;
- (instancetype)copyWithEffectiveURL:(NSURL *)effectiveURL;
@end

@implementation PJDownloadSourceInfo

- (BOOL)isMirror {
    return self.kind == PJDownloadSourceKindMirror;
}

- (NSString *)kindLabel {
    switch (self.kind) {
        case PJDownloadSourceKindMirror:
            return @"镜像";
        case PJDownloadSourceKindOfficial:
            return @"官方";
        case PJDownloadSourceKindUnknown:
        default:
            return @"";
    }
}

- (instancetype)copyWithRequestIdentifier:(NSString *)requestIdentifier {
    PJDownloadSourceInfo *copy = [PJDownloadSourceInfo new];
    copy.requestIdentifier = requestIdentifier ?: @"";
    copy.kind = self.kind;
    copy.host = self.host ?: @"";
    copy.candidateURL = self.candidateURL;
    copy.effectiveURL = self.effectiveURL;
    copy.providerKey = self.providerKey ?: @"";
    copy.providerName = self.providerName ?: @"";
    copy.candidateIndex = self.candidateIndex;
    copy.candidateCount = self.candidateCount;
    copy.didFallback = self.didFallback;
    copy.fallbackCount = self.fallbackCount;
    copy.previousHost = self.previousHost;
    copy.previousProviderName = self.previousProviderName;
    copy.previousKind = self.previousKind;
    return copy;
}

- (instancetype)copyWithEffectiveURL:(NSURL *)effectiveURL {
    PJDownloadSourceInfo *copy = [self copyWithRequestIdentifier:self.requestIdentifier];
    copy.effectiveURL = effectiveURL ?: self.effectiveURL;
    NSString *newHost = effectiveURL.host.lowercaseString;
    if (newHost.length) {
        copy.host = newHost;
    }
    return copy;
}

- (NSString *)description {
    return [NSString stringWithFormat:@"<PJDownloadSourceInfo %@ %@ (%@ @ %@) fallback=%lu>",
            self.requestIdentifier, self.kindLabel, self.providerName, self.host,
            (unsigned long)self.fallbackCount];
}

@end

static NSDictionary<NSString *, NSDictionary<NSString *, id> *> *PJCuratedHostMetadataTable(void) {
    static NSDictionary<NSString *, NSDictionary<NSString *, id> *> *table;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableDictionary<NSString *, NSDictionary<NSString *, id> *> *map = [NSMutableDictionary dictionary];
        NSMutableDictionary<NSString *, NSString *> *displayByKey = [NSMutableDictionary dictionary];

        PocketJSourceRegistry *registry = PocketJSourceRegistry.shared;
        if ([registry respondsToSelector:@selector(providerOverviews)]) {
            for (PJSourceProviderOverview *overview in [registry providerOverviews]) {
                if (overview.providerKey.length && overview.displayName.length) {
                    displayByKey[overview.providerKey] = overview.displayName;
                }
                for (PJSourceHealthSnapshot *snap in overview.endpointSnapshots) {
                    NSString *host = [NSURL URLWithString:snap.baseURL].host.lowercaseString;
                    if (!host.length) continue;
                    NSString *name = overview.displayName ?: overview.providerKey ?: @"";
                    if (!overview.isMirrorProvider) {
                        if ([host hasSuffix:@"neoforged.net"]) {
                            name = @"NeoForge";
                        } else if ([host hasSuffix:@"minecraftforge.net"]) {
                            name = @"Forge";
                        }
                    }
                    map[host] = @{
                        @"providerKey": overview.providerKey ?: @"",
                        @"providerName": name,
                        @"isMirror": @(overview.isMirrorProvider),
                    };
                }
            }
        }

        NSArray<PJSourceEndpoint *> *endpoints = [PocketJSourceRegistry builtInEndpoints];
        for (PJSourceEndpoint *endpoint in endpoints) {
            for (NSString *mirrorBase in endpoint.mirrorBases) {
                NSString *host = [NSURL URLWithString:mirrorBase].host.lowercaseString;
                if (!host.length || map[host]) continue;
                map[host] = @{
                    @"providerKey": @"mirror",
                    @"providerName": host,
                    @"isMirror": @YES,
                };
            }
            NSMutableArray<NSString *> *officialBases = [NSMutableArray array];
            if (endpoint.officialBase.length) [officialBases addObject:endpoint.officialBase];
            if (endpoint.additionalOfficialBases.count) {
                [officialBases addObjectsFromArray:endpoint.additionalOfficialBases];
            }
            for (NSString *officialBase in officialBases) {
                NSString *host = [NSURL URLWithString:officialBase].host.lowercaseString;
                if (!host.length || map[host]) continue;
                NSString *pKey = endpoint.providerKey ?: @"official";
                NSString *pName = displayByKey[pKey] ?: pKey;
                if ([host hasSuffix:@"neoforged.net"]) {
                    pName = @"NeoForge";
                } else if ([host hasSuffix:@"minecraftforge.net"]) {
                    pName = @"Forge";
                }
                map[host] = @{
                    @"providerKey": pKey,
                    @"providerName": pName,
                    @"isMirror": @NO,
                };
            }
        }
        table = [map copy];
    });
    return table;
}

static void PJClassifySourceHost(NSString *host,
                                 BOOL *outIsMirror,
                                 NSString *_Nonnull *_Nonnull outProviderKey,
                                 NSString *_Nonnull *_Nonnull outProviderName) {
    NSString *lower = host.lowercaseString ?: @"";
    if (!lower.length) {
        *outIsMirror = NO;
        *outProviderKey = @"";
        *outProviderName = @"";
        return;
    }

    NSDictionary<NSString *, id> *meta = PJCuratedHostMetadataTable()[lower];
    if (meta) {
        *outIsMirror = [meta[@"isMirror"] boolValue];
        *outProviderKey = meta[@"providerKey"] ?: @"";
        *outProviderName = meta[@"providerName"] ?: @"";
        return;
    }

    if ([lower isEqualToString:@"bmclapi2.bangbang93.com"] || [lower hasSuffix:@".bangbang93.com"]) {
        *outIsMirror = YES;
        *outProviderKey = @"bmclapi";
        *outProviderName = @"BMCLAPI";
        return;
    }
    if ([lower isEqualToString:@"mod.mcimirror.top"] || [lower hasSuffix:@".mcimirror.top"]) {
        *outIsMirror = YES;
        *outProviderKey = @"mcim";
        *outProviderName = @"MCIM";
        return;
    }
    if ([lower hasSuffix:@".mojang.com"] || [lower hasSuffix:@".minecraft.net"]) {
        *outIsMirror = NO;
        *outProviderKey = @"minecraft";
        *outProviderName = @"Minecraft";
        return;
    }
    if ([lower hasSuffix:@".forgecdn.net"] || [lower hasSuffix:@".curseforge.com"]) {
        *outIsMirror = NO;
        *outProviderKey = @"curseforge";
        *outProviderName = @"CurseForge";
        return;
    }
    if ([lower hasSuffix:@".modrinth.com"]) {
        *outIsMirror = NO;
        *outProviderKey = @"modrinth";
        *outProviderName = @"Modrinth";
        return;
    }
    if ([lower hasSuffix:@".fabricmc.net"]) {
        *outIsMirror = NO;
        *outProviderKey = @"fabric";
        *outProviderName = @"Fabric";
        return;
    }
    if ([lower hasSuffix:@".neoforged.net"]) {
        *outIsMirror = NO;
        *outProviderKey = @"forge";
        *outProviderName = @"NeoForge";
        return;
    }
    if ([lower hasSuffix:@".minecraftforge.net"]) {
        *outIsMirror = NO;
        *outProviderKey = @"forge";
        *outProviderName = @"Forge";
        return;
    }
    if ([lower hasSuffix:@".quiltmc.org"]) {
        *outIsMirror = NO;
        *outProviderKey = @"quilt";
        *outProviderName = @"Quilt";
        return;
    }

    *outIsMirror = NO;
    *outProviderKey = @"direct";
    *outProviderName = lower;
}

#pragma mark - PJDownloadRequest

@interface PJDownloadRequest ()
@property(atomic, strong, readwrite, nullable) PJDownloadSourceInfo *activeSourceInfo;
- (instancetype)initWithIdentifier:(NSString *)identifier
                          remoteURL:(NSString *)remoteURL
                          localPath:(NSString *)localPath
                    sourceIdentifier:(nullable NSString *)sourceIdentifier;
@end

@implementation PJDownloadRequest

- (instancetype)initWithIdentifier:(NSString *)identifier
                          remoteURL:(NSString *)remoteURL
                          localPath:(NSString *)localPath
                    sourceIdentifier:(NSString *)sourceIdentifier {
    if ((self = [super init])) {
        _identifier = [identifier copy];
        _remoteURL = [remoteURL copy] ?: @"";
        _localPath = [localPath copy] ?: @"";
        _sourceIdentifier = [sourceIdentifier copy] ?: @"";
        _sha1 = @"";
        _sha256 = @"";
        _sha512 = @"";
        _expectedSize = @0;
    }
    return self;
}

- (NSString *)description {
    return [NSString stringWithFormat:@"<PJDownloadRequest %@ -> %@>", self.identifier, self.localPath.lastPathComponent];
}

@end

#pragma mark - PJTransfer & PJTransferGroup

@class PJTransferGroup;

/// One HTTP transfer attempt in flight. NSURLSession reports through delegate
/// callbacks, so bytes stream directly to the .part file via POSIX write(2)
/// instead of buffering in RAM.
@interface PJTransfer : NSObject
@property(nonatomic, strong) PJTransferGroup *group;
@property(nonatomic) NSUInteger generation;
@property(nonatomic) int fd;
@property(nonatomic, copy) NSString *partialPath;
@property(nonatomic, copy) NSArray<NSURL *> *candidates;
@property(nonatomic) NSUInteger index;
@property(nonatomic) NSUInteger attempt;
@property(nonatomic, strong) NSURL *url;
@property(nonatomic) long long written;
@property(nonatomic) long long receivedBytes;
@property(nonatomic) long long expectedResponseBytes; // -1 when unknown or content-encoded
@property(nonatomic) long long total;
@property(nonatomic) unsigned long long existing;
@property(nonatomic) BOOL sentRange;
@property(nonatomic) BOOL rangeRestarted;
/// Set when Range negotiation fails (416 / invalid Content-Range) so the file
/// is cleanly restarted from byte 0 without a Range header.
@property(nonatomic) BOOL restartFromZero;
@property(nonatomic) NSInteger httpStatus;
@property(nonatomic) NSTimeInterval retryAfterSeconds;
@property(nonatomic) NSTimeInterval startTime;
@property(nonatomic) NSTimeInterval firstByteTime;
@property(nonatomic, strong, nullable) NSError *error;

- (BOOL)writeData:(NSData *)data error:(NSError **)outError;
- (BOOL)truncateToZeroError:(NSError **)outError;
- (BOOL)syncAndCloseError:(NSError **)outError;
- (void)closeOnly;
@end

@implementation PJTransfer

- (instancetype)init {
    if ((self = [super init])) {
        _fd = -1;
        _expectedResponseBytes = -1;
    }
    return self;
}

- (void)dealloc {
    [self closeOnly];
}

- (BOOL)writeData:(NSData *)data error:(NSError **)outError {
    if (!data.length) return YES;
    @synchronized (self) {
        if (self.fd < 0) {
            if (outError) *outError = PJDownloadError(500, @"临时文件句柄已关闭。");
            return NO;
        }
        const uint8_t *bytes = (const uint8_t *)data.bytes;
        size_t remaining = data.length;
        while (remaining > 0) {
            ssize_t n = write(self.fd, bytes, remaining);
            if (n > 0) {
                bytes += n;
                remaining -= (size_t)n;
            } else if (n < 0 && errno == EINTR) {
                continue;
            } else {
                int err = errno ?: EIO;
                if (outError) {
                    *outError = [NSError errorWithDomain:NSPOSIXErrorDomain
                                                    code:err
                                                userInfo:@{NSLocalizedDescriptionKey:
                        [NSString stringWithFormat:@"写入下载文件失败：%s", strerror(err)]}];
                }
                return NO;
            }
        }
        return YES;
    }
}

- (BOOL)truncateToZeroError:(NSError **)outError {
    @synchronized (self) {
        if (self.fd < 0) {
            if (outError) *outError = PJDownloadError(500, @"临时文件句柄已关闭。");
            return NO;
        }
        if (ftruncate(self.fd, 0) != 0 || lseek(self.fd, 0, SEEK_SET) != 0) {
            int err = errno ?: EIO;
            if (outError) {
                *outError = [NSError errorWithDomain:NSPOSIXErrorDomain
                                                code:err
                                            userInfo:@{NSLocalizedDescriptionKey:
                    [NSString stringWithFormat:@"重置临时文件失败：%s", strerror(err)]}];
            }
            return NO;
        }
        return YES;
    }
}

- (BOOL)syncAndCloseError:(NSError **)outError {
    @synchronized (self) {
        if (self.fd < 0) return YES;
        int currentFD = self.fd;
        self.fd = -1;
        int syncRC = fsync(currentFD);
        int syncErr = errno;
        int closeRC = close(currentFD);
        int closeErr = errno;
        if (syncRC != 0 && syncErr != EINVAL && syncErr != ENOTSUP && syncErr != EROFS) {
            if (outError) {
                *outError = [NSError errorWithDomain:NSPOSIXErrorDomain
                                                code:syncErr
                                            userInfo:@{NSLocalizedDescriptionKey:
                    [NSString stringWithFormat:@"刷盘失败：%s", strerror(syncErr)]}];
            }
            return NO;
        }
        if (closeRC != 0) {
            if (outError) {
                *outError = [NSError errorWithDomain:NSPOSIXErrorDomain
                                                code:closeErr
                                            userInfo:@{NSLocalizedDescriptionKey:
                    [NSString stringWithFormat:@"关闭临时文件失败：%s", strerror(closeErr)]}];
            }
            return NO;
        }
        return YES;
    }
}

- (void)closeOnly {
    @synchronized (self) {
        if (self.fd >= 0) {
            close(self.fd);
            self.fd = -1;
        }
    }
}

@end

/// One logical in-flight download owning a single normalized destination path.
/// Concurrent requests for the same path and compatible source coalesce onto
/// one group so only a single HTTP transfer runs and .part is never shared by
/// concurrent writers.
@interface PJTransferGroup : NSObject
@property(nonatomic, copy) NSString *normalizedPath;
@property(nonatomic, copy) NSString *canonicalURLKey;
@property(nonatomic, strong) PJDownloadRequest *primaryRequest;
@property(nonatomic, strong) NSMutableArray<PJDownloadRequest *> *requests;
@property(nonatomic) NSUInteger generation;
@property(nonatomic, copy) NSArray<NSURL *> *candidates;
@property(nonatomic, copy, nullable) NSString *etag;
@property(nonatomic, copy, nullable) NSString *lastModified;
@property(nonatomic, strong, nullable) NSURLSessionDataTask *currentTask;
@property(nonatomic, strong, nullable) PJTransfer *currentTransfer;
@property(nonatomic, strong, nullable) PJDownloadSourceInfo *currentSourceInfo;
@property(nonatomic, strong, nullable) dispatch_source_t retryTimer;
@property(nonatomic, copy, nullable) dispatch_block_t pendingRetryBlock;
@property(nonatomic) double lastFraction;
@property(nonatomic) BOOL finished;
@end

@implementation PJTransferGroup
@end

#pragma mark - PocketJDownloadManager

@interface PocketJDownloadManager () <NSURLSessionDataDelegate>
@property(nonatomic, strong) NSMutableArray<PJDownloadRequest *> *registered;
@property(nonatomic, strong) NSMutableDictionary<NSString *, PJDownloadRequest *> *registeredByIdentifier;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *progressByIdentifier;
@property(nonatomic, strong) NSMutableSet<NSString *> *finishedIdentifiers;
@property(nonatomic, strong) NSMutableSet<NSString *> *failedIdentifiers;
@property(nonatomic, strong) NSMutableSet<NSString *> *handledIdentifiers;
/// Latest observed source info per request identifier.
@property(nonatomic, strong) NSMutableDictionary<NSString *, PJDownloadSourceInfo *> *sourceInfoByIdentifier;
@property(nonatomic, strong, nullable) PJDownloadSourceInfo *latestSourceInfo;
/// Active logical transfers keyed by normalized localPath.
@property(nonatomic, strong) NSMutableDictionary<NSString *, PJTransferGroup *> *activeGroupsByPath;
/// Active logical transfers keyed by request identifier.
@property(nonatomic, strong) NSMutableDictionary<NSString *, PJTransferGroup *> *activeGroupByIdentifier;
@property(nonatomic, strong) dispatch_queue_t workQueue;
@property(nonatomic, strong) dispatch_queue_t verifyQueue;
@property(nonatomic, strong) NSURLSession *session;
@property(nonatomic) NSUInteger batchGeneration;
@property(nonatomic) BOOL cancelled;
@property(nonatomic) BOOL paused;
/// The tasks that are running right now, so they can be paused or cancelled.
@property(nonatomic, strong) NSMutableSet<NSURLSessionDataTask *> *tasks;
/// Running transfers, keyed by task identifier.
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, PJTransfer *> *transfers;
@property(nonatomic, strong) NSOperationQueue *delegateQueue;
/// Single recursive lock guarding all mutable batch/transfer state.
@property(nonatomic, strong) NSRecursiveLock *stateLock;
/// Serializes atomic writes to download-state.json without blocking stateLock.
@property(nonatomic, strong) NSObject *stateFileLock;
@property(nonatomic) BOOL checkpointPending;
// Index of the first non-terminal registration. Protected by stateLock.
@property(nonatomic) NSUInteger queueHead;
@property(nonatomic) BOOL usesUserConcurrencyPolicy;
@end

@implementation PocketJDownloadManager

+ (instancetype)shared {
    static PocketJDownloadManager *manager;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        manager = [PocketJDownloadManager new];
        [manager enableUserConcurrencyPolicy];
    });
    return manager;
}

- (instancetype)init {
    if ((self = [super init])) {
        _registered = [NSMutableArray array];
        _registeredByIdentifier = [NSMutableDictionary dictionary];
        _progressByIdentifier = [NSMutableDictionary dictionary];
        _finishedIdentifiers = [NSMutableSet set];
        _failedIdentifiers = [NSMutableSet set];
        _handledIdentifiers = [NSMutableSet set];
        _sourceInfoByIdentifier = [NSMutableDictionary dictionary];
        _activeGroupsByPath = [NSMutableDictionary dictionary];
        _activeGroupByIdentifier = [NSMutableDictionary dictionary];
        _tasks = [NSMutableSet set];
        _transfers = [NSMutableDictionary dictionary];
        _stateLock = [NSRecursiveLock new];
        _stateFileLock = [NSObject new];
        _maxConcurrentDownloads = 5;
        _workQueue = dispatch_queue_create("net.pocketj.download", DISPATCH_QUEUE_SERIAL);
        _verifyQueue = dispatch_queue_create("net.pocketj.download.verify", DISPATCH_QUEUE_CONCURRENT);
        _delegateQueue = [NSOperationQueue new];
        _delegateQueue.maxConcurrentOperationCount = 1;
        _delegateQueue.name = @"net.pocketj.download.delegate";
        _session = [self createSession];
    }
    return self;
}

- (void)enableUserConcurrencyPolicy {
    self.usesUserConcurrencyPolicy = YES;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(concurrencyPreferenceChanged:)
        name:PocketJDownloadConcurrencyDidChange object:nil];
}

- (void)concurrencyPreferenceChanged:(NSNotification *)notification {
    [self pumpQueue];
}

- (NSInteger)effectiveConcurrencyLimit {
    if (!self.usesUserConcurrencyPolicy) return MAX(1, self.maxConcurrentDownloads);
    if (getPrefBool(@"network.serial_downloads")) return 1;
    return PocketJSourceRegistry.shared.isOnCellularNetwork ? 4 : 12;
}

- (NSURLSession *)createSession {
    NSURLSessionConfiguration *configuration =
        [NSURLSessionConfiguration defaultSessionConfiguration];
    configuration.URLCache = nil;
    configuration.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    configuration.HTTPMaximumConnectionsPerHost = 12;
    configuration.timeoutIntervalForRequest = 30;
    configuration.timeoutIntervalForResource = 60 * 30;
    return [NSURLSession sessionWithConfiguration:configuration
                                         delegate:self
                                    delegateQueue:self.delegateQueue];
}

- (NSArray<PJDownloadRequest *> *)requests {
    [self.stateLock lock];
    NSArray<PJDownloadRequest *> *snapshot = [self.registered copy];
    [self.stateLock unlock];
    return snapshot;
}

/// A snapshot of the batch. The live array is never enumerated: the producer
/// thread may add or replace entries at any moment.
- (NSArray<PJDownloadRequest *> *)registeredSnapshot {
    [self.stateLock lock];
    NSArray<PJDownloadRequest *> *snapshot = [self.registered copy];
    [self.stateLock unlock];
    return snapshot;
}

- (BOOL)running {
    [self.stateLock lock];
    BOOL active = (self.activeGroupsByPath.count > 0);
    [self.stateLock unlock];
    return active;
}

#pragma mark - Source Tracking

+ (PJDownloadSourceInfo *)sourceInfoForURL:(nullable NSURL *)candidateURL
                              effectiveURL:(nullable NSURL *)effectiveURL
                          sourceIdentifier:(nullable NSString *)sourceIdentifier {
    (void)sourceIdentifier;
    NSURL *effective = effectiveURL ?: candidateURL;
    NSString *candidateHost = candidateURL.host.lowercaseString ?: @"";
    NSString *effectiveHost = effective.host.lowercaseString ?: candidateHost;

    PJDownloadSourceInfo *info = [PJDownloadSourceInfo new];
    info.requestIdentifier = @"";
    info.candidateURL = candidateURL;
    info.effectiveURL = effective;
    info.host = effectiveHost;

    if (!candidateHost.length && !effectiveHost.length) {
        info.kind = PJDownloadSourceKindUnknown;
        info.providerKey = @"";
        info.providerName = @"";
        return info;
    }

    NSString *classifyHost = candidateHost.length ? candidateHost : effectiveHost;
    BOOL isMirror = NO;
    NSString *providerKey = @"";
    NSString *providerName = @"";
    PJClassifySourceHost(classifyHost, &isMirror, &providerKey, &providerName);
    // If the candidate host was an unknown direct host, check whether a redirect
    // resolved to a known provider host.
    if ([providerKey isEqualToString:@"direct"] && effectiveHost.length &&
        ![effectiveHost isEqualToString:classifyHost]) {
        BOOL effMirror = NO;
        NSString *effKey = @"";
        NSString *effName = @"";
        PJClassifySourceHost(effectiveHost, &effMirror, &effKey, &effName);
        if (![effKey isEqualToString:@"direct"] && effKey.length) {
            isMirror = effMirror;
            providerKey = effKey;
            providerName = effName;
        }
    }

    info.kind = [providerKey isEqual:@"direct"] ? PJDownloadSourceKindUnknown :
        (isMirror ? PJDownloadSourceKindMirror : PJDownloadSourceKindOfficial);
    info.providerKey = providerKey;
    info.providerName = providerName;
    return info;
}

- (nullable PJDownloadSourceInfo *)sourceInfoForIdentifier:(NSString *)identifier {
    if (!identifier.length) return nil;
    [self.stateLock lock];
    PJDownloadSourceInfo *info = self.sourceInfoByIdentifier[identifier];
    if (!info) {
        PJDownloadRequest *req = self.registeredByIdentifier[identifier];
        info = req.activeSourceInfo;
    }
    [self.stateLock unlock];
    return info;
}

- (nullable PJDownloadSourceInfo *)sourceInfoForDisplayName:(NSString *)displayName {
    if (!displayName.length) return nil;
    [self.stateLock lock];
    PJDownloadSourceInfo *direct = self.sourceInfoByIdentifier[displayName];
    if (direct) {
        [self.stateLock unlock];
        return direct;
    }

    NSString *stdDisplay = [displayName stringByStandardizingPath];
    PJDownloadSourceInfo *altMatch = nil;
    PJDownloadSourceInfo *lastCompNoAltMatch = nil;
    PJDownloadSourceInfo *lastCompAnyMatch = nil;
    for (PJDownloadRequest *req in self.registered) {
        PJDownloadSourceInfo *info = self.sourceInfoByIdentifier[req.identifier] ?: req.activeSourceInfo;
        if (!info) continue;
        if ([req.localPath isEqualToString:displayName] ||
            [req.localPath.stringByStandardizingPath isEqualToString:stdDisplay]) {
            [self.stateLock unlock];
            return info;
        }
        NSString *stdPath = req.localPath.stringByStandardizingPath ?: @"";
        NSString *prefix = [NSString stringWithFormat:@"mcdl:%@:", stdPath];
        NSString *altName = nil;
        if ([req.identifier hasPrefix:prefix]) {
            altName = [req.identifier substringFromIndex:prefix.length];
        }
        if (altName.length && [altName isEqualToString:displayName] && !altMatch) {
            altMatch = info;
        }
        if ([req.localPath.lastPathComponent isEqualToString:displayName]) {
            if (!altName.length && !lastCompNoAltMatch) {
                lastCompNoAltMatch = info;
            }
            if (!lastCompAnyMatch) {
                lastCompAnyMatch = info;
            }
        }
    }
    [self.stateLock unlock];
    return altMatch ?: lastCompNoAltMatch ?: lastCompAnyMatch;
}

- (nullable PJDownloadSourceInfo *)currentBatchSourceInfo {
    [self.stateLock lock];
    PJDownloadSourceInfo *info = self.latestSourceInfo;
    [self.stateLock unlock];
    return info;
}

- (void)dispatchSourceUpdates:(NSArray<NSDictionary *> *)updates {
    if (!updates.count) return;
    void (^globalSourceChange)(PJDownloadRequest *, PJDownloadSourceInfo *) = self.sourceChangeHandler;
    dispatch_async(dispatch_get_main_queue(), ^{
        for (NSDictionary *item in updates) {
            PJDownloadRequest *req = item[@"request"];
            PJDownloadSourceInfo *info = item[@"sourceInfo"];
            if (!req || !info) continue;
            void (^callback)(PJDownloadSourceInfo *) = req.sourceDidChange;
            if (callback) callback(info);
            if (globalSourceChange) globalSourceChange(req, info);
            [NSNotificationCenter.defaultCenter postNotificationName:PocketJDownloadSourceDidChangeNotification
                                                              object:self
                                                            userInfo:@{
                @"request": req,
                @"sourceInfo": info,
                @"identifier": req.identifier ?: @"",
                @"didFallback": @(info.didFallback),
            }];
        }
    });
}

/// Caller must hold self.stateLock.
- (void)propagateGroupSourceInfoLocked:(PJTransferGroup *)group
                             toRequest:(PJDownloadRequest *)request
                        pendingUpdates:(NSMutableArray<NSDictionary *> *)pendingUpdates {
    if (!group.currentSourceInfo || !request || request.cancelled || !request.identifier.length) return;
    PJDownloadSourceInfo *reqInfo = [group.currentSourceInfo copyWithRequestIdentifier:request.identifier];
    request.activeSourceInfo = reqInfo;
    self.sourceInfoByIdentifier[request.identifier] = reqInfo;
    [pendingUpdates addObject:@{@"request": request, @"sourceInfo": reqInfo}];
}

- (void)recordActiveCandidateURL:(NSURL *)url forGroup:(PJTransferGroup *)group index:(NSUInteger)index {
    if (!url || !group) return;
    PJDownloadSourceInfo *base = [PocketJDownloadManager sourceInfoForURL:url
                                                             effectiveURL:url
                                                         sourceIdentifier:group.primaryRequest.sourceIdentifier];
    NSMutableArray<NSDictionary *> *updates = nil;

    [self.stateLock lock];
    if (group.finished || self.cancelled || group.generation != self.batchGeneration) {
        [self.stateLock unlock];
        return;
    }

    PJDownloadSourceInfo *previous = group.currentSourceInfo;
    BOOL sameCandidate = previous &&
                         previous.candidateIndex == index &&
                         [previous.candidateURL.absoluteString isEqualToString:url.absoluteString];
    if (!sameCandidate) {
        base.requestIdentifier = group.primaryRequest.identifier ?: @"";
        base.candidateIndex = index;
        base.candidateCount = group.candidates.count;
        if (previous) {
            base.didFallback = YES;
            base.fallbackCount = previous.fallbackCount + 1;
            base.previousHost = previous.host;
            base.previousProviderName = previous.providerName;
            base.previousKind = previous.kind;
        } else if (index > 0) {
            base.didFallback = YES;
            base.fallbackCount = index;
        }
        group.currentSourceInfo = base;
        self.latestSourceInfo = base;

        updates = [NSMutableArray arrayWithCapacity:group.requests.count];
        for (PJDownloadRequest *req in group.requests) {
            if (req.cancelled || !req.identifier.length) continue;
            PJDownloadSourceInfo *reqInfo = (req == group.primaryRequest)
                ? base
                : [base copyWithRequestIdentifier:req.identifier];
            req.activeSourceInfo = reqInfo;
            self.sourceInfoByIdentifier[req.identifier] = reqInfo;
            [updates addObject:@{@"request": req, @"sourceInfo": reqInfo}];
        }
    }
    [self.stateLock unlock];

    [self dispatchSourceUpdates:updates];
}

- (void)updateEffectiveURL:(NSURL *)effectiveURL forTransfer:(PJTransfer *)transfer {
    if (!effectiveURL.host.length || !transfer) return;
    NSString *newHost = effectiveURL.host.lowercaseString;
    NSMutableArray<NSDictionary *> *updates = nil;

    [self.stateLock lock];
    PJTransferGroup *group = transfer.group;
    if (!group || group.finished || self.cancelled ||
        transfer.generation != self.batchGeneration ||
        group.currentTransfer != transfer) {
        [self.stateLock unlock];
        return;
    }
    PJDownloadSourceInfo *cur = group.currentSourceInfo;
    if (cur && ![cur.effectiveURL.absoluteString isEqualToString:effectiveURL.absoluteString]) {
        BOOL hostChanged = ![cur.host isEqualToString:newHost];
        PJDownloadSourceInfo *updated = [cur copyWithEffectiveURL:effectiveURL];
        group.currentSourceInfo = updated;
        self.latestSourceInfo = updated;
        if (hostChanged) {
            updates = [NSMutableArray arrayWithCapacity:group.requests.count];
        }
        for (PJDownloadRequest *req in group.requests) {
            if (req.cancelled || !req.identifier.length) continue;
            PJDownloadSourceInfo *reqInfo = (req == group.primaryRequest)
                ? updated
                : [updated copyWithRequestIdentifier:req.identifier];
            req.activeSourceInfo = reqInfo;
            self.sourceInfoByIdentifier[req.identifier] = reqInfo;
            if (hostChanged) {
                [updates addObject:@{@"request": req, @"sourceInfo": reqInfo}];
            }
        }
    }
    [self.stateLock unlock];

    [self dispatchSourceUpdates:updates];
}

#pragma mark - Hashing & Verification

+ (nullable NSString *)sha1ForFileAtPath:(NSString *)path {
    return [self digestForFileAtPath:path algorithm:1];
}

+ (nullable NSString *)sha256ForFileAtPath:(NSString *)path {
    return [self digestForFileAtPath:path algorithm:256];
}

+ (nullable NSString *)sha512ForFileAtPath:(NSString *)path {
    return [self digestForFileAtPath:path algorithm:512];
}

+ (nullable NSString *)digestForFileAtPath:(NSString *)path algorithm:(NSInteger)algorithm {
    if (!path.length) return nil;
    struct stat st;
    if (stat(path.fileSystemRepresentation, &st) != 0 || !S_ISREG(st.st_mode)) return nil;
    int fd = open(path.fileSystemRepresentation, O_RDONLY);
    if (fd < 0) return nil;

    CC_SHA1_CTX sha1Ctx;
    CC_SHA256_CTX sha256Ctx;
    CC_SHA512_CTX sha512Ctx;
    if (algorithm == 1) CC_SHA1_Init(&sha1Ctx);
    else if (algorithm == 256) CC_SHA256_Init(&sha256Ctx);
    else CC_SHA512_Init(&sha512Ctx);

    uint8_t buffer[65536];
    BOOL readFailed = NO;
    while (YES) {
        ssize_t n = read(fd, buffer, sizeof(buffer));
        if (n > 0) {
            if (algorithm == 1) CC_SHA1_Update(&sha1Ctx, buffer, (CC_LONG)n);
            else if (algorithm == 256) CC_SHA256_Update(&sha256Ctx, buffer, (CC_LONG)n);
            else CC_SHA512_Update(&sha512Ctx, buffer, (CC_LONG)n);
        } else if (n == 0) {
            break;
        } else if (errno == EINTR) {
            continue;
        } else {
            readFailed = YES;
            break;
        }
    }
    close(fd);
    if (readFailed) return nil;

    unsigned char digest[CC_SHA512_DIGEST_LENGTH];
    NSUInteger length = 0;
    if (algorithm == 1) {
        CC_SHA1_Final(digest, &sha1Ctx);
        length = CC_SHA1_DIGEST_LENGTH;
    } else if (algorithm == 256) {
        CC_SHA256_Final(digest, &sha256Ctx);
        length = CC_SHA256_DIGEST_LENGTH;
    } else {
        CC_SHA512_Final(digest, &sha512Ctx);
        length = CC_SHA512_DIGEST_LENGTH;
    }
    return PJHexString(digest, length);
}

+ (BOOL)verifyFileAtPath:(NSString *)path sha1:(NSString *)sha1 sha256:(NSString *)sha256 {
    return [self verifyFileAtPath:path sha1:sha1 sha256:sha256 sha512:nil expectedSize:0 verifier:nil];
}

+ (BOOL)verifyFileAtPath:(NSString *)path
                    sha1:(NSString *)sha1
                  sha256:(NSString *)sha256
                  sha512:(NSString *)sha512
            expectedSize:(long long)expectedSize
                verifier:(BOOL (^)(NSString *))verifier {
    return PJVerifyHashesAndSize(path, sha1, sha256, sha512, expectedSize, verifier);
}

#pragma mark - Candidate & Deduplication Helpers

- (NSString *)normalizedPathForPath:(nullable NSString *)path {
    if (!path.length) return @"";
    return [path stringByStandardizingPath];
}

- (NSArray<NSURL *> *)resolvedCandidatesForRequest:(PJDownloadRequest *)request {
    NSMutableArray<NSURL *> *resolved = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    PocketJSourceRegistry *registry = PocketJSourceRegistry.shared;

    void (^appendExpanded)(NSURL *) = ^(NSURL *url) {
        if (![url isKindOfClass:NSURL.class]) return;
        if (!url.absoluteString.length || !url.scheme.length) return;
        NSString *effectiveSource = request.sourceIdentifier.length
            ? request.sourceIdentifier
            : [registry identifierForURL:url];
        NSArray<NSURL *> *expanded = [registry candidateURLsForURL:url identifier:effectiveSource];
        if (!expanded.count) expanded = @[url];
        for (NSURL *candidate in expanded) {
            if (![candidate isKindOfClass:NSURL.class]) continue;
            NSString *abs = candidate.absoluteString;
            if (!abs.length || [seen containsObject:abs]) continue;
            [seen addObject:abs];
            [resolved addObject:candidate];
        }
    };

    if (request.candidateURLs.count > 0) {
        for (id item in request.candidateURLs) {
            if (![item isKindOfClass:NSURL.class]) continue;
            appendExpanded((NSURL *)item);
        }
        if (resolved.count > 0) return resolved;
    }

    NSURL *primaryURL = request.remoteURL.length ? [NSURL URLWithString:request.remoteURL] : nil;
    if (!primaryURL) return @[];
    appendExpanded(primaryURL);
    return resolved;
}

- (NSString *)canonicalURLKeyForCandidates:(NSArray<NSURL *> *)candidates {
    NSMutableArray<NSString *> *strings = [NSMutableArray arrayWithCapacity:candidates.count];
    for (NSURL *url in candidates) {
        if (url.absoluteString.length) [strings addObject:url.absoluteString];
    }
    return [strings componentsJoinedByString:@"\n"];
}

- (BOOL)isHash:(nullable NSString *)a compatibleWithHash:(nullable NSString *)b {
    NSString *ta = PJTrimmedString(a);
    NSString *tb = PJTrimmedString(b);
    if (!ta.length || !tb.length) return YES;
    return [ta caseInsensitiveCompare:tb] == NSOrderedSame;
}

- (BOOL)isGroupAllCancelled:(PJTransferGroup *)group {
    if (!group.requests.count) return YES;
    for (PJDownloadRequest *req in group.requests) {
        if (!req.cancelled) return NO;
    }
    return YES;
}

- (BOOL)canCoalesceRequest:(PJDownloadRequest *)request
                candidates:(NSArray<NSURL *> *)candidates
                 withGroup:(PJTransferGroup *)group {
    if (!group || group.finished || [self isGroupAllCancelled:group]) return NO;
    NSString *urlKey = [self canonicalURLKeyForCandidates:candidates];
    if (!urlKey.length || ![urlKey isEqualToString:group.canonicalURLKey]) return NO;

    PJDownloadRequest *primary = group.primaryRequest;
    if (![self isHash:request.sha1 compatibleWithHash:primary.sha1]) return NO;
    if (![self isHash:request.sha256 compatibleWithHash:primary.sha256]) return NO;
    if (![self isHash:request.sha512 compatibleWithHash:primary.sha512]) return NO;
    long long s1 = request.expectedSize.longLongValue;
    long long s2 = primary.expectedSize.longLongValue;
    if (s1 > 0 && s2 > 0 && s1 != s2) return NO;
    return YES;
}

- (BOOL)request:(PJDownloadRequest *)waiter needsExtraVerificationBeyond:(PJDownloadRequest *)primary {
    if (waiter == primary) return NO;
    if (waiter.customVerifier) return YES;
    if (PJTrimmedString(waiter.sha1).length && !PJTrimmedString(primary.sha1).length) return YES;
    if (PJTrimmedString(waiter.sha256).length && !PJTrimmedString(primary.sha256).length) return YES;
    if (PJTrimmedString(waiter.sha512).length && !PJTrimmedString(primary.sha512).length) return YES;
    if (waiter.expectedSize.longLongValue > 0 && primary.expectedSize.longLongValue <= 0) return YES;
    return NO;
}

- (BOOL)requestHasStrongVerification:(PJDownloadRequest *)request existingSize:(unsigned long long)existing {
    if (PJTrimmedString(request.sha1).length) return YES;
    if (PJTrimmedString(request.sha256).length) return YES;
    if (PJTrimmedString(request.sha512).length) return YES;
    long long expected = request.expectedSize.longLongValue;
    if (expected > 0 && (long long)existing == expected) return YES;
    return NO;
}

/// Caller must hold self.stateLock.
- (void)cancelAllActiveWorkLocked {
    self.batchGeneration++;
    NSArray<PJTransferGroup *> *groups = [self.activeGroupsByPath.allValues copy];
    NSArray<NSURLSessionDataTask *> *tasksToCancel = [self.tasks.allObjects copy];
    [self.activeGroupsByPath removeAllObjects];
    [self.activeGroupByIdentifier removeAllObjects];
    [self.tasks removeAllObjects];
    [self.transfers removeAllObjects];

    for (PJTransferGroup *group in groups) {
        group.finished = YES;
        if (group.retryTimer) {
            dispatch_source_cancel(group.retryTimer);
            group.retryTimer = nil;
        }
        group.pendingRetryBlock = nil;
        [group.currentTransfer closeOnly];
        group.currentTransfer = nil;
        group.currentTask = nil;
    }
    for (NSURLSessionDataTask *task in tasksToCancel) {
        [task cancel];
    }
}

#pragma mark - Batch

- (void)registerRequests:(NSArray<PJDownloadRequest *> *)requests {
    [self.stateLock lock];
    [self cancelAllActiveWorkLocked];
    self.cancelled = NO;
    self.paused = NO;
    self.queueHead = 0;
    [self.registered removeAllObjects];
    [self.registeredByIdentifier removeAllObjects];
    [self.progressByIdentifier removeAllObjects];
    [self.finishedIdentifiers removeAllObjects];
    [self.failedIdentifiers removeAllObjects];
    [self.handledIdentifiers removeAllObjects];
    [self.sourceInfoByIdentifier removeAllObjects];
    self.latestSourceInfo = nil;

    for (PJDownloadRequest *request in requests) {
        if (!request.identifier.length) continue;
        if (self.registeredByIdentifier[request.identifier]) continue;
        request.activeSourceInfo = nil;
        [self.registered addObject:request];
        self.registeredByIdentifier[request.identifier] = request;
        self.progressByIdentifier[request.identifier] = @0;
    }
    [self.stateLock unlock];
    [self storeState];
}

- (double)overallProgress {
    [self.stateLock lock];
    NSUInteger count = self.registered.count;
    if (!count) {
        [self.stateLock unlock];
        return 1.0;
    }
    double total = 0;
    for (PJDownloadRequest *request in self.registered) {
        double value = self.progressByIdentifier[request.identifier].doubleValue;
        total += MAX(0.0, MIN(1.0, value));
    }
    [self.stateLock unlock];
    return total / (double)count;
}

- (NSInteger)finishedCount {
    [self.stateLock lock];
    NSInteger count = (NSInteger)self.finishedIdentifiers.count;
    [self.stateLock unlock];
    return count;
}

- (NSInteger)failedCount {
    [self.stateLock lock];
    NSInteger count = (NSInteger)self.failedIdentifiers.count;
    [self.stateLock unlock];
    return count;
}

- (void)start {
    [self.stateLock lock];
    BOOL alreadyRunning = (self.activeGroupsByPath.count > 0);
    if (alreadyRunning) {
        [self.stateLock unlock];
        return;
    }
    self.cancelled = NO;
    self.paused = NO;
    [self.stateLock unlock];
    [self pumpQueue];
}

- (void)enqueueRequest:(PJDownloadRequest *)request {
    if (!request.identifier.length) return;
    NSString *normPath = [self normalizedPathForPath:request.localPath];
    NSArray<NSURL *> *candidates = [self resolvedCandidatesForRequest:request];
    BOOL shouldPump = YES;
    NSMutableArray<NSDictionary *> *coalescedSourceUpdates = [NSMutableArray array];

    [self.stateLock lock];
    if (!request.cancelled) {
        self.cancelled = NO;
    }

    PJDownloadRequest *existing = self.registeredByIdentifier[request.identifier];
    if (existing && [self.handledIdentifiers containsObject:request.identifier]) self.queueHead = 0;
    PJTransferGroup *activeByID = self.activeGroupByIdentifier[request.identifier];

    // Case 1: Same identifier is already actively transferring.
    if (activeByID && !activeByID.finished && ![self isGroupAllCancelled:activeByID]) {
        if (existing == request) {
            // Exact duplicate enqueue while in flight: keep the running transfer.
            [self.stateLock unlock];
            return;
        }
        if (existing) {
            NSUInteger index = [self.registered indexOfObject:existing];
            if (index != NSNotFound) {
                [self.registered replaceObjectAtIndex:index withObject:request];
            }
            self.registeredByIdentifier[request.identifier] = request;
        }
        if ([normPath isEqualToString:activeByID.normalizedPath] &&
            [self canCoalesceRequest:request candidates:candidates withGroup:activeByID]) {
            if (![activeByID.requests containsObject:request]) {
                [activeByID.requests addObject:request];
            }
            self.progressByIdentifier[request.identifier] = @(activeByID.lastFraction);
            [self propagateGroupSourceInfoLocked:activeByID
                                       toRequest:request
                                  pendingUpdates:coalescedSourceUpdates];
            [self.stateLock unlock];
            [self dispatchSourceUpdates:coalescedSourceUpdates];
            [self scheduleCheckpoint];
            return;
        }
        // Different path or incompatible URL/hash for the same identifier while
        // in-flight: keep queued behind the active transfer without spawning a
        // parallel writer.
        self.progressByIdentifier[request.identifier] = @0;
        [self.handledIdentifiers removeObject:request.identifier];
        [self.finishedIdentifiers removeObject:request.identifier];
        [self.failedIdentifiers removeObject:request.identifier];
        [self.stateLock unlock];
        [self scheduleCheckpoint];
        return;
    }

    // Two objects for the same file are one file. Appending both downloaded
    // it twice and reported the batch finished only after the second copy.
    if (existing && existing != request) {
        NSUInteger index = [self.registered indexOfObject:existing];
        if (index != NSNotFound) {
            [self.registered replaceObjectAtIndex:index withObject:request];
        }
    } else if (!existing) {
        [self.registered addObject:request];
    }
    self.registeredByIdentifier[request.identifier] = request;
    self.progressByIdentifier[request.identifier] = @0;
    request.activeSourceInfo = nil;
    [self.sourceInfoByIdentifier removeObjectForKey:request.identifier];
    [self.handledIdentifiers removeObject:request.identifier];
    [self.finishedIdentifiers removeObject:request.identifier];
    [self.failedIdentifiers removeObject:request.identifier];

    // Case 2: Different identifier targeting the SAME localPath currently in flight.
    PJTransferGroup *activeByPath = normPath.length ? self.activeGroupsByPath[normPath] : nil;
    if (activeByPath && !activeByPath.finished &&
        [self canCoalesceRequest:request candidates:candidates withGroup:activeByPath]) {
        if (![activeByPath.requests containsObject:request]) {
            [activeByPath.requests addObject:request];
        }
        self.activeGroupByIdentifier[request.identifier] = activeByPath;
        self.progressByIdentifier[request.identifier] = @(activeByPath.lastFraction);
        [self propagateGroupSourceInfoLocked:activeByPath
                                   toRequest:request
                              pendingUpdates:coalescedSourceUpdates];
        shouldPump = NO;
    }
    [self.stateLock unlock];

    [self dispatchSourceUpdates:coalescedSourceUpdates];
    [self scheduleCheckpoint];
    if (shouldPump) {
        [self pumpQueue];
    }
}

- (void)cancelRequest:(PJDownloadRequest *)request {
    if (!request) return;
    NSMutableArray *updates = [NSMutableArray array];
    NSURLSessionDataTask *taskToCancel = nil;
    PJTransferGroup *groupToFinishImmediately = nil;
    BOOL finishQueuedRequestDirectly = NO;

    [self.stateLock lock];
    PJTransferGroup *group = request.identifier.length ? self.activeGroupByIdentifier[request.identifier] : nil;
    // Another producer may have enqueued a compatible waiter while the worker
    // was checking the first file, before its group became visible. Attach it
    // before cancelling the primary so we don't abort and fetch the file twice.
    if (group && !group.finished && group.requests.count == 1 && group.primaryRequest == request) {
        for (PJDownloadRequest *other in self.registered) {
            if (other == request || other.cancelled || self.activeGroupByIdentifier[other.identifier] ||
                [self.handledIdentifiers containsObject:other.identifier] ||
                ![[self normalizedPathForPath:other.localPath] isEqual:group.normalizedPath]) continue;
            if (![self canCoalesceRequest:other candidates:[self resolvedCandidatesForRequest:other] withGroup:group]) continue;
            [group.requests addObject:other];
            self.activeGroupByIdentifier[other.identifier] = group;
            self.progressByIdentifier[other.identifier] = @(group.lastFraction);
            [self propagateGroupSourceInfoLocked:group toRequest:other pendingUpdates:updates];
        }
    }
    request.cancelled = YES;
    if (group && !group.finished) {
        if ([self isGroupAllCancelled:group]) {
            if (group.retryTimer) {
                dispatch_source_cancel(group.retryTimer);
                group.retryTimer = nil;
            }
            group.pendingRetryBlock = nil;
            if (group.currentTask) {
                taskToCancel = group.currentTask;
            } else {
                groupToFinishImmediately = group;
            }
        } else {
            // Other coalesced waiters are still active: detach only this request.
            [group.requests removeObject:request];
            if (group.primaryRequest == request && group.requests.count > 0) {
                group.primaryRequest = group.requests.firstObject;
            }
            BOOL stillReferencedByGroup = NO;
            for (PJDownloadRequest *other in group.requests) {
                if ([other.identifier isEqualToString:request.identifier]) {
                    stillReferencedByGroup = YES;
                    break;
                }
            }
            if (!stillReferencedByGroup) {
                [self.activeGroupByIdentifier removeObjectForKey:request.identifier];
            }
            finishQueuedRequestDirectly = YES;
        }
    } else if (request.identifier.length &&
               ![self.handledIdentifiers containsObject:request.identifier] &&
               self.registeredByIdentifier[request.identifier] == request) {
        finishQueuedRequestDirectly = YES;
    }
    [self.stateLock unlock];

    [self dispatchSourceUpdates:updates];
    if (taskToCancel) {
        [taskToCancel cancel];
    } else if (groupToFinishImmediately) {
        [self finishGroup:groupToFinishImmediately success:NO error:PJCancelledError()];
    } else if (finishQueuedRequestDirectly) {
        [self finishSingleRequest:request success:NO error:PJCancelledError()];
    }
}

- (void)pause {
    [self.stateLock lock];
    self.paused = YES;
    NSArray<NSURLSessionDataTask *> *runningTasks = [self.tasks.allObjects copy];
    [self.stateLock unlock];
    for (NSURLSessionDataTask *task in runningTasks) {
        [task suspend];
    }
}

- (void)resume {
    NSMutableArray<dispatch_block_t> *pendingRetries = [NSMutableArray array];
    NSArray<NSURLSessionDataTask *> *runningTasks = nil;

    [self.stateLock lock];
    self.paused = NO;
    runningTasks = [self.tasks.allObjects copy];
    for (PJTransferGroup *group in self.activeGroupsByPath.allValues) {
        if (group.pendingRetryBlock && !group.finished) {
            [pendingRetries addObject:group.pendingRetryBlock];
            group.pendingRetryBlock = nil;
        }
    }
    [self.stateLock unlock];

    for (NSURLSessionDataTask *task in runningTasks) {
        [task resume];
    }
    for (dispatch_block_t block in pendingRetries) {
        dispatch_async(self.workQueue, block);
    }
    [self pumpQueue];
}

- (void)cancel {
    [self.stateLock lock];
    self.cancelled = YES;
    self.paused = NO;
    for (PJDownloadRequest *request in self.registered) {
        request.cancelled = YES;
    }
    [self cancelAllActiveWorkLocked];
    [self.stateLock unlock];
    [self storeState];
}

#pragma mark - Scheduling

/// Start as many queued requests as the concurrency limit allows. A request
/// that is already on disk and verified is not fetched again.
- (void)pumpQueue {
    dispatch_async(self.workQueue, ^{
        while (YES) {
            PJDownloadRequest *candidateToCheck = nil;
            NSUInteger generation = 0;

            [self.stateLock lock];
            NSInteger limit = [self effectiveConcurrencyLimit];
            if (self.cancelled || self.paused || (NSInteger)self.activeGroupsByPath.count >= limit) {
                [self.stateLock unlock];
                break;
            }
            generation = self.batchGeneration;
            // Skip the completed prefix without copying and rescanning thousands of files
            // on every completion. No array iterator survives the lock boundary.
            while (self.queueHead < self.registered.count &&
                   [self.handledIdentifiers containsObject:self.registered[self.queueHead].identifier]) {
                self.queueHead++;
            }

            PJDownloadRequest *cancelledToFinish = nil;
            NSMutableArray<NSDictionary *> *coalescedSourceUpdates = [NSMutableArray array];
            for (NSUInteger i = self.queueHead; i < self.registered.count; i++) {
                PJDownloadRequest *request = self.registered[i];
                if ([self.handledIdentifiers containsObject:request.identifier]) continue;
                if (self.activeGroupByIdentifier[request.identifier]) continue;

                if (request.cancelled) {
                    cancelledToFinish = request;
                    break;
                }

                NSString *normPath = [self normalizedPathForPath:request.localPath];
                PJTransferGroup *activeByPath = normPath.length ? self.activeGroupsByPath[normPath] : nil;
                if (activeByPath && !activeByPath.finished) {
                    NSArray<NSURL *> *urls = [self resolvedCandidatesForRequest:request];
                    if ([self canCoalesceRequest:request candidates:urls withGroup:activeByPath]) {
                        if (![activeByPath.requests containsObject:request]) {
                            [activeByPath.requests addObject:request];
                        }
                        self.activeGroupByIdentifier[request.identifier] = activeByPath;
                        self.progressByIdentifier[request.identifier] = @(activeByPath.lastFraction);
                        [self propagateGroupSourceInfoLocked:activeByPath
                                                   toRequest:request
                                              pendingUpdates:coalescedSourceUpdates];
                    }
                    // Either coalesced or path is busy with another URL: do not start a parallel writer.
                    continue;
                }

                candidateToCheck = request;
                break;
            }
            [self.stateLock unlock];
            [self dispatchSourceUpdates:coalescedSourceUpdates];

            if (cancelledToFinish) {
                [self finishSingleRequest:cancelledToFinish success:NO error:PJCancelledError()];
                continue;
            }
            if (!candidateToCheck) break;

            // Check on-disk satisfaction outside stateLock so disk I/O never stalls UI readers.
            BOOL satisfied = [self isRequestSatisfied:candidateToCheck];
            if (satisfied) {
                [self.stateLock lock];
                BOOL stillValid = (self.batchGeneration == generation) &&
                                  !self.cancelled &&
                                  ![self.handledIdentifiers containsObject:candidateToCheck.identifier] &&
                                  !self.activeGroupByIdentifier[candidateToCheck.identifier];
                [self.stateLock unlock];
                if (stillValid) {
                    [self finishSingleRequest:candidateToCheck success:YES error:nil];
                }
                continue;
            }

            NSString *normPath = [self normalizedPathForPath:candidateToCheck.localPath];
            NSArray<NSURL *> *candidates = [self resolvedCandidatesForRequest:candidateToCheck];
            NSString *urlKey = [self canonicalURLKeyForCandidates:candidates];

            PJTransferGroup *groupToStart = nil;
            BOOL coalesceRetryLoop = NO;

            [self.stateLock lock];
            if (self.batchGeneration != generation || self.cancelled || self.paused) {
                [self.stateLock unlock];
                break;
            }
            if ([self.handledIdentifiers containsObject:candidateToCheck.identifier] ||
                self.activeGroupByIdentifier[candidateToCheck.identifier]) {
                [self.stateLock unlock];
                continue;
            }
            if (!normPath.length) {
                [self.stateLock unlock];
                [self finishSingleRequest:candidateToCheck
                                  success:NO
                                    error:PJDownloadError(400, @"目标文件路径为空。")];
                continue;
            }
            if ((NSInteger)self.activeGroupsByPath.count >= [self effectiveConcurrencyLimit]) {
                [self.stateLock unlock];
                break;
            }

            PJTransferGroup *existingPathGroup = self.activeGroupsByPath[normPath];
            NSMutableArray<NSDictionary *> *lateCoalescedUpdates = nil;
            if (existingPathGroup && !existingPathGroup.finished) {
                if ([self canCoalesceRequest:candidateToCheck candidates:candidates withGroup:existingPathGroup]) {
                    if (![existingPathGroup.requests containsObject:candidateToCheck]) {
                        [existingPathGroup.requests addObject:candidateToCheck];
                    }
                    self.activeGroupByIdentifier[candidateToCheck.identifier] = existingPathGroup;
                    self.progressByIdentifier[candidateToCheck.identifier] = @(existingPathGroup.lastFraction);
                    lateCoalescedUpdates = [NSMutableArray array];
                    [self propagateGroupSourceInfoLocked:existingPathGroup
                                               toRequest:candidateToCheck
                                          pendingUpdates:lateCoalescedUpdates];
                }
                coalesceRetryLoop = YES;
            } else {
                PJTransferGroup *group = [PJTransferGroup new];
                group.normalizedPath = normPath;
                group.canonicalURLKey = urlKey;
                group.primaryRequest = candidateToCheck;
                group.requests = [NSMutableArray arrayWithObject:candidateToCheck];
                group.generation = generation;
                group.candidates = candidates;
                self.activeGroupsByPath[normPath] = group;
                self.activeGroupByIdentifier[candidateToCheck.identifier] = group;
                groupToStart = group;
            }
            [self.stateLock unlock];

            [self dispatchSourceUpdates:lateCoalescedUpdates];
            if (coalesceRetryLoop) continue;
            if (groupToStart) {
                [self startGroup:groupToStart];
            }
        }
    });
}

- (BOOL)isRequestSatisfied:(PJDownloadRequest *)request {
    if (request.forceRefresh || !request.localPath.length) return NO;
    return [PocketJDownloadManager verifyFileAtPath:request.localPath
                                               sha1:request.sha1
                                             sha256:request.sha256
                                             sha512:request.sha512
                                       expectedSize:request.expectedSize.longLongValue
                                           verifier:request.customVerifier];
}

#pragma mark - Transfer Execution

- (void)startGroup:(PJTransferGroup *)group {
    PJDownloadRequest *request = group.primaryRequest;
    if (!group.candidates.count) {
        [self finishGroup:group
                  success:NO
                    error:PJDownloadError(404, @"没有可用的下载地址。")];
        return;
    }

    // Reject a destination that is an existing directory before writing anything.
    struct stat dstStat;
    if (lstat(request.localPath.fileSystemRepresentation, &dstStat) == 0 && S_ISDIR(dstStat.st_mode)) {
        NSError *dirError = [NSError errorWithDomain:NSPOSIXErrorDomain
                                                code:EISDIR
                                            userInfo:@{NSLocalizedDescriptionKey: @"目标路径是目录，无法写入。"}];
        [self finishGroup:group success:NO error:dirError];
        return;
    }

    // If a complete verified .part file already exists (e.g., crash right before
    // atomic commit), commit it immediately without hitting the network.
    NSString *partialPath = [request.localPath stringByAppendingString:@".part"];
    struct stat partStat;
    if (lstat(partialPath.fileSystemRepresentation, &partStat) == 0 && S_ISREG(partStat.st_mode) && partStat.st_size > 0) {
        unsigned long long existing = (unsigned long long)partStat.st_size;
        if ([self requestHasStrongVerification:request existingSize:existing]) {
            if ([PocketJDownloadManager verifyFileAtPath:partialPath
                                                    sha1:request.sha1
                                                  sha256:request.sha256
                                                  sha512:request.sha512
                                            expectedSize:request.expectedSize.longLongValue
                                                verifier:request.customVerifier]) {
                NSError *commitError = nil;
                if (PJCommitPartialFileAtomically(partialPath, request.localPath, &commitError)) {
                    [self finishGroup:group success:YES error:nil];
                    return;
                }
                [self finishGroup:group success:NO error:commitError];
                return;
            }
            long long expected = request.expectedSize.longLongValue;
            if (expected > 0 && (long long)existing >= expected) {
                unlink(partialPath.fileSystemRepresentation);
            }
        }
    }

    [self attemptSourceForGroup:group index:0];
}

- (void)attemptSourceForGroup:(PJTransferGroup *)group index:(NSUInteger)index {
    [self.stateLock lock];
    BOOL active = (!group.finished && !self.cancelled && group.generation == self.batchGeneration);
    BOOL allCancelled = [self isGroupAllCancelled:group];
    if (active && !allCancelled) {
        // ETag / Last-Modified belong to the previous mirror host, not the next one.
        group.etag = nil;
        group.lastModified = nil;
    }
    [self.stateLock unlock];

    if (!active) return;
    if (allCancelled) {
        [self finishGroup:group success:NO error:PJCancelledError()];
        return;
    }

    PJDownloadRequest *request = group.primaryRequest;
    if (index >= group.candidates.count) {
        NSString *reason = @"所有下载源都失败。";
        if (request.lastError.localizedDescription.length) {
            reason = [NSString stringWithFormat:@"所有下载源都失败：%@",
                request.lastError.localizedDescription];
        }
        [self finishGroup:group success:NO error:PJDownloadError(500, reason)];
        return;
    }

    NSURL *url = group.candidates[index];
    [self attemptURL:url
            forGroup:group
               index:index
             attempt:0
          allowRange:YES
      rangeRestarted:NO];
}

- (void)attemptURL:(NSURL *)url
          forGroup:(PJTransferGroup *)group
             index:(NSUInteger)index
           attempt:(NSUInteger)attempt
        allowRange:(BOOL)allowRange
    rangeRestarted:(BOOL)rangeRestarted {
    NSString *etag = nil;
    NSString *lastModified = nil;
    [self.stateLock lock];
    BOOL active = (!group.finished && !self.cancelled && group.generation == self.batchGeneration);
    BOOL allCancelled = [self isGroupAllCancelled:group];
    etag = group.etag;
    lastModified = group.lastModified;
    [self.stateLock unlock];

    if (!active) return;
    if (allCancelled) {
        [self finishGroup:group success:NO error:PJCancelledError()];
        return;
    }

    PJDownloadRequest *request = group.primaryRequest;
    NSString *partialPath = [request.localPath stringByAppendingString:@".part"];
    NSFileManager *manager = NSFileManager.defaultManager;
    NSError *dirError = nil;
    NSString *parentDir = [request.localPath stringByDeletingLastPathComponent];
    if (parentDir.length &&
        ![manager createDirectoryAtPath:parentDir withIntermediateDirectories:YES attributes:nil error:&dirError]) {
        [self finishGroup:group
                  success:NO
                    error:dirError ?: PJDownloadError(500, @"无法创建下载目录。")];
        return;
    }

    // Inspect .part safely using lstat to refuse symlinks or directories.
    unsigned long long existing = 0;
    const char *partCStr = partialPath.fileSystemRepresentation;
    struct stat partStat;
    if (lstat(partCStr, &partStat) == 0) {
        if (S_ISLNK(partStat.st_mode)) {
            unlink(partCStr);
        } else if (S_ISDIR(partStat.st_mode)) {
            [self finishGroup:group
                      success:NO
                        error:[NSError errorWithDomain:NSPOSIXErrorDomain
                                                  code:EISDIR
                                              userInfo:@{NSLocalizedDescriptionKey: @"临时文件路径是目录，无法写入。"}]];
            return;
        } else if (S_ISREG(partStat.st_mode)) {
            existing = (unsigned long long)partStat.st_size;
        }
    }

    long long expectedSize = request.expectedSize.longLongValue;
    if (!allowRange || (expectedSize > 0 && (long long)existing >= expectedSize)) {
        if (existing > 0) {
            unlink(partCStr);
            existing = 0;
        }
    }

    int flags = O_WRONLY | O_CREAT | O_NOFOLLOW | (existing > 0 ? 0 : O_TRUNC);
    int fd = open(partCStr, flags, 0644);
    if (fd < 0) {
        int err = errno ?: EIO;
        [self finishGroup:group
                  success:NO
                    error:[NSError errorWithDomain:NSPOSIXErrorDomain
                                              code:err
                                          userInfo:@{NSLocalizedDescriptionKey:
            [NSString stringWithFormat:@"无法写入临时文件：%s", strerror(err)]}]];
        return;
    }
    if (existing > 0) {
        if (lseek(fd, (off_t)existing, SEEK_SET) != (off_t)existing) {
            int err = errno ?: EIO;
            close(fd);
            [self finishGroup:group
                      success:NO
                        error:[NSError errorWithDomain:NSPOSIXErrorDomain
                                                  code:err
                                              userInfo:@{NSLocalizedDescriptionKey:
                [NSString stringWithFormat:@"定位临时文件偏移失败：%s", strerror(err)]}]];
            return;
        }
    }

    NSMutableURLRequest *urlRequest = [NSMutableURLRequest requestWithURL:url
        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:(index + 1 < group.candidates.count ? 10 : 60)];
    // Disable transparent gzip/br encoding so byte offsets and Content-Length stay exact.
    [urlRequest setValue:@"identity" forHTTPHeaderField:@"Accept-Encoding"];
    BOOL sentRange = NO;
    if (allowRange && existing > 0) {
        [urlRequest setValue:[NSString stringWithFormat:@"bytes=%llu-", existing]
          forHTTPHeaderField:@"Range"];
        if (etag.length) {
            [urlRequest setValue:etag forHTTPHeaderField:@"If-Range"];
        } else if (lastModified.length) {
            [urlRequest setValue:lastModified forHTTPHeaderField:@"If-Range"];
        }
        sentRange = YES;
    }

    PJTransfer *transfer = [PJTransfer new];
    transfer.group = group;
    transfer.generation = group.generation;
    transfer.fd = fd;
    transfer.partialPath = partialPath;
    transfer.candidates = group.candidates;
    transfer.index = index;
    transfer.attempt = attempt;
    transfer.url = url;
    transfer.existing = existing;
    transfer.written = (long long)existing;
    transfer.receivedBytes = 0;
    transfer.expectedResponseBytes = -1;
    transfer.total = expectedSize;
    transfer.sentRange = sentRange;
    transfer.rangeRestarted = rangeRestarted;
    transfer.startTime = [NSDate date].timeIntervalSince1970;

    NSURLSessionDataTask *task = nil;
    BOOL shouldSuspend = NO;

    [self.stateLock lock];
    if (group.finished || self.cancelled || group.generation != self.batchGeneration || [self isGroupAllCancelled:group]) {
        [self.stateLock unlock];
        [transfer closeOnly];
        if (!group.finished && !self.cancelled && group.generation == self.batchGeneration) {
            [self finishGroup:group success:NO error:PJCancelledError()];
        }
        return;
    }
    task = [self.session dataTaskWithRequest:urlRequest];
    self.transfers[@(task.taskIdentifier)] = transfer;
    [self.tasks addObject:task];
    group.currentTask = task;
    group.currentTransfer = transfer;
    shouldSuspend = self.paused;
    [self.stateLock unlock];

    [self recordActiveCandidateURL:url forGroup:group index:index];

    if (!shouldSuspend) {
        [task resume];
    }
}

#pragma mark - NSURLSessionDataDelegate

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest *_Nullable))completionHandler {
    PocketJSourceRegistry *registry = PocketJSourceRegistry.shared;
    NSURLRequest *finalRequest = request;
    if ([registry respondsToSelector:@selector(sanitizedRedirectRequest:fromOriginalRequest:)]) {
        finalRequest = [registry sanitizedRedirectRequest:request
                                      fromOriginalRequest:task.originalRequest ?: request];
    }
    if (finalRequest.URL.host.length) {
        PJTransfer *transfer = nil;
        [self.stateLock lock];
        transfer = self.transfers[@(task.taskIdentifier)];
        [self.stateLock unlock];
        if (transfer) {
            [self updateEffectiveURL:finalRequest.URL forTransfer:transfer];
        }
    }
    completionHandler(finalRequest);
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    PJTransfer *transfer = nil;
    BOOL cancelledOrStale = NO;

    [self.stateLock lock];
    transfer = self.transfers[@(dataTask.taskIdentifier)];
    if (!transfer ||
        transfer.group.finished ||
        self.cancelled ||
        transfer.generation != self.batchGeneration ||
        [self isGroupAllCancelled:transfer.group]) {
        cancelledOrStale = YES;
    }
    [self.stateLock unlock];

    if (!transfer || cancelledOrStale) {
        completionHandler(NSURLSessionResponseCancel);
        return;
    }

    NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class]
        ? (NSHTTPURLResponse *)response : nil;
    NSInteger status = http ? http.statusCode : 0;
    transfer.httpStatus = status;

    if (http) {
        NSString *etag = PJTrimmedString(PJHTTPHeaderValue(http, @"ETag"));
        NSString *lastModified = PJTrimmedString(PJHTTPHeaderValue(http, @"Last-Modified"));
        NSTimeInterval retryAfter = PJParseRetryAfterSeconds(http);
        transfer.retryAfterSeconds = retryAfter;
        if (etag.length || lastModified.length) {
            [self.stateLock lock];
            if (etag.length) transfer.group.etag = etag;
            if (lastModified.length) transfer.group.lastModified = lastModified;
            [self.stateLock unlock];
        }
    }

    // 416 Range Not Satisfiable: discard stale/oversized .part and restart once from byte 0.
    if (status == 416) {
        if (transfer.sentRange && !transfer.rangeRestarted) {
            transfer.restartFromZero = YES;
        } else {
            transfer.error = PJDownloadError(416, @"下载失败（HTTP 416）");
        }
        completionHandler(NSURLSessionResponseCancel);
        return;
    }

    if (status != 200 && status != 206) {
        transfer.error = PJDownloadError(status ?: 0,
            [NSString stringWithFormat:@"下载失败（HTTP %ld）", (long)status]);
        completionHandler(NSURLSessionResponseCancel);
        return;
    }

    if (response.URL.host.length) {
        [self updateEffectiveURL:response.URL forTransfer:transfer];
    }

    NSString *contentEncoding = PJTrimmedString(PJHTTPHeaderValue(http, @"Content-Encoding")).lowercaseString;
    BOOL hasTransformEncoding = contentEncoding.length > 0 && ![contentEncoding isEqualToString:@"identity"];
    long long expectedRequestSize = transfer.group.primaryRequest.expectedSize.longLongValue;

    if (status == 200) {
        if (transfer.existing > 0) {
            // The server ignored Range (or If-Range failed) and returned the full
            // body from byte 0. Truncate .part in place and stream cleanly.
            NSError *truncateError = nil;
            if (![transfer truncateToZeroError:&truncateError]) {
                transfer.restartFromZero = YES;
                completionHandler(NSURLSessionResponseCancel);
                return;
            }
            transfer.existing = 0;
            transfer.written = 0;
            transfer.receivedBytes = 0;
        }

        long long contentLength = response.expectedContentLength;
        if (!hasTransformEncoding && contentLength >= 0) {
            transfer.expectedResponseBytes = contentLength;
            if (expectedRequestSize > 0 && contentLength > 0 && contentLength != expectedRequestSize) {
                transfer.error = PJDownloadError(422, @"文件大小与声明不符，已拒绝。");
                completionHandler(NSURLSessionResponseCancel);
                return;
            }
            if (transfer.total <= 0 && contentLength > 0) {
                transfer.total = contentLength;
            }
        } else {
            transfer.expectedResponseBytes = -1;
        }
        completionHandler(NSURLSessionResponseAllow);
        return;
    }

    // status == 206 Partial Content: strictly validate Content-Range.
    NSString *contentRangeHeader = PJHTTPHeaderValue(http, @"Content-Range");
    PJContentRange range = PJParseContentRange(contentRangeHeader);

    if (transfer.sentRange) {
        if (!range.valid) {
            if (!transfer.rangeRestarted) {
                transfer.restartFromZero = YES;
            } else {
                transfer.error = PJDownloadError(206, @"服务器返回了无效的 Content-Range。");
            }
            completionHandler(NSURLSessionResponseCancel);
            return;
        }

        if (range.total > 0 && expectedRequestSize > 0 && range.total != expectedRequestSize) {
            transfer.error = PJDownloadError(422, @"文件大小与声明不符，已拒绝。");
            completionHandler(NSURLSessionResponseCancel);
            return;
        }

        if (range.start == (long long)transfer.existing) {
            if (range.total > 0) {
                transfer.total = range.total;
            } else if (transfer.total <= 0) {
                transfer.total = range.end + 1;
            }
            if (!hasTransformEncoding) {
                transfer.expectedResponseBytes = (range.end - range.start) + 1;
            }
            completionHandler(NSURLSessionResponseAllow);
            return;
        }

        if (range.start == 0 && (range.total < 0 || range.end + 1 == range.total)) {
            NSError *truncateError = nil;
            if (![transfer truncateToZeroError:&truncateError]) {
                transfer.restartFromZero = YES;
                completionHandler(NSURLSessionResponseCancel);
                return;
            }
            transfer.existing = 0;
            transfer.written = 0;
            transfer.receivedBytes = 0;
            transfer.total = range.total > 0 ? range.total : (range.end + 1);
            if (!hasTransformEncoding) {
                transfer.expectedResponseBytes = (range.end - range.start) + 1;
            }
            completionHandler(NSURLSessionResponseAllow);
            return;
        }

        // Mismatched range offset: never append corrupt bytes.
        if (!transfer.rangeRestarted) {
            transfer.restartFromZero = YES;
        } else {
            transfer.error = PJDownloadError(416, @"服务器返回的分片偏移与本地缓存不一致。");
        }
        completionHandler(NSURLSessionResponseCancel);
        return;
    }

    // We did not send Range, yet server replied 206: only accept a complete file range.
    if (range.valid && range.start == 0 && range.total > 0 && range.end + 1 == range.total) {
        if (expectedRequestSize > 0 && range.total != expectedRequestSize) {
            transfer.error = PJDownloadError(422, @"文件大小与声明不符，已拒绝。");
            completionHandler(NSURLSessionResponseCancel);
            return;
        }
        transfer.total = range.total;
        if (!hasTransformEncoding) {
            transfer.expectedResponseBytes = range.total;
        }
        completionHandler(NSURLSessionResponseAllow);
        return;
    }

    transfer.error = PJDownloadError(206, @"服务器在未请求分片时返回了不完整的 HTTP 206。");
    completionHandler(NSURLSessionResponseCancel);
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveData:(NSData *)data {
    PJTransfer *transfer = nil;
    NSArray<PJDownloadRequest *> *activeWaiters = nil;
    BOOL skip = NO;

    [self.stateLock lock];
    transfer = self.transfers[@(dataTask.taskIdentifier)];
    if (!transfer ||
        !data.length ||
        transfer.group.finished ||
        self.cancelled ||
        transfer.generation != self.batchGeneration ||
        [self isGroupAllCancelled:transfer.group]) {
        skip = YES;
    } else {
        activeWaiters = [transfer.group.requests copy];
    }
    [self.stateLock unlock];

    if (skip) return;

    NSError *writeError = nil;
    if (![transfer writeData:data error:&writeError]) {
        transfer.error = writeError ?: PJDownloadError(500, @"写入下载文件失败。");
        [dataTask cancel];
        return;
    }

    if (transfer.firstByteTime <= 0) {
        transfer.firstByteTime = [NSDate date].timeIntervalSince1970;
    }
    transfer.written += (long long)data.length;
    transfer.receivedBytes += (long long)data.length;
    if (transfer.total <= 0) transfer.total = transfer.written;
    double fraction = transfer.total > 0
        ? MIN(1.0, (double)transfer.written / (double)transfer.total) : 0.0;

    [self.stateLock lock];
    if (transfer.generation == self.batchGeneration && !transfer.group.finished) {
        transfer.group.lastFraction = fraction;
        for (PJDownloadRequest *req in activeWaiters) {
            if (!req.cancelled) {
                self.progressByIdentifier[req.identifier] = @(fraction);
            }
        }
    }
    [self.stateLock unlock];

    void (^globalProgress)(PJDownloadRequest *, double) = self.progressHandler;
    dispatch_async(dispatch_get_main_queue(), ^{
        for (PJDownloadRequest *req in activeWaiters) {
            if (req.cancelled) continue;
            void (^callback)(double) = req.progress;
            if (callback) callback(fraction);
            if (globalProgress) globalProgress(req, fraction);
        }
    });
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
didCompleteWithError:(NSError *)error {
    PJTransfer *transfer = nil;
    BOOL stale = NO;
    BOOL allCancelled = NO;

    [self.stateLock lock];
    transfer = self.transfers[@(task.taskIdentifier)];
    [self.transfers removeObjectForKey:@(task.taskIdentifier)];
    [self.tasks removeObject:(NSURLSessionDataTask *)task];
    if (transfer) {
        if (transfer.group.currentTask == task) {
            transfer.group.currentTask = nil;
            transfer.group.currentTransfer = nil;
        }
        stale = (transfer.group.finished || self.cancelled || transfer.generation != self.batchGeneration);
        allCancelled = [self isGroupAllCancelled:transfer.group];
    }
    [self.stateLock unlock];

    if (!transfer) return;

    if (stale) {
        [transfer closeOnly];
        return;
    }

    if (allCancelled) {
        // Keep .part on disk so the next run can resume.
        [transfer closeOnly];
        [self finishGroup:transfer.group success:NO error:PJCancelledError()];
        return;
    }

    if (transfer.restartFromZero) {
        [transfer closeOnly];
        unlink(transfer.partialPath.fileSystemRepresentation);
        [self attemptURL:transfer.url
                forGroup:transfer.group
                   index:transfer.index
                 attempt:transfer.attempt
              allowRange:NO
          rangeRestarted:YES];
        return;
    }

    NSError *failure = transfer.error;
    if (!failure && error) {
        failure = error;
    }

    // Detect truncated or overrun response body even when transport reports nil error.
    if (!failure && transfer.expectedResponseBytes >= 0 && transfer.receivedBytes != transfer.expectedResponseBytes) {
        if (transfer.receivedBytes > transfer.expectedResponseBytes) {
            [transfer closeOnly];
            unlink(transfer.partialPath.fileSystemRepresentation);
        } else {
            // Truncated: keep .part on disk so the retry resumes via Range.
            [transfer closeOnly];
        }
        failure = [NSError errorWithDomain:NSURLErrorDomain
                                      code:NSURLErrorNetworkConnectionLost
                                  userInfo:@{NSLocalizedDescriptionKey: @"下载连接提前中断，数据不完整。"}];
    }

    if (failure) {
        [transfer closeOnly];
        [self handleAttemptFailureForTransfer:transfer error:failure];
        return;
    }

    // Flush bytes to disk before verifying and atomically committing.
    NSError *syncError = nil;
    if (![transfer syncAndCloseError:&syncError]) {
        [self handleAttemptFailureForTransfer:transfer error:syncError ?: PJDownloadError(500, @"临时文件刷盘失败。")];
        return;
    }

    // Offload hashing + customVerifier + atomic rename off delegateQueue so other
    // concurrent downloads keep streaming without stalling.
    dispatch_async(self.verifyQueue, ^{
        [self verifyAndCommitTransfer:transfer];
    });
}

- (void)verifyAndCommitTransfer:(PJTransfer *)transfer {
    PJTransferGroup *group = transfer.group;
    PJDownloadRequest *request = group.primaryRequest;

    [self.stateLock lock];
    BOOL stale = (group.finished || self.cancelled || transfer.generation != self.batchGeneration);
    BOOL allCancelled = [self isGroupAllCancelled:group];
    [self.stateLock unlock];

    if (stale) return;
    if (allCancelled) {
        [self finishGroup:group success:NO error:PJCancelledError()];
        return;
    }

    NSString *partialPath = transfer.partialPath;
    BOOL verified = [PocketJDownloadManager verifyFileAtPath:partialPath
                                                        sha1:request.sha1
                                                      sha256:request.sha256
                                                      sha512:request.sha512
                                                expectedSize:request.expectedSize.longLongValue
                                                    verifier:request.customVerifier];
    if (!verified) {
        // Discard corrupted .part while leaving any existing localPath untouched.
        unlink(partialPath.fileSystemRepresentation);
        NSError *verifyError = PJDownloadError(422, @"文件校验失败，已丢弃。");
        [self handleAttemptFailureForTransfer:transfer error:verifyError];
        return;
    }

    [self.stateLock lock];
    BOOL cancelledBeforeCommit = (group.finished || self.cancelled || transfer.generation != self.batchGeneration || [self isGroupAllCancelled:group]);
    [self.stateLock unlock];
    if (cancelledBeforeCommit) {
        if (!group.finished && !self.cancelled && transfer.generation == self.batchGeneration) {
            [self finishGroup:group success:NO error:PJCancelledError()];
        }
        return;
    }

    NSError *commitError = nil;
    if (!PJCommitPartialFileAtomically(partialPath, request.localPath, &commitError)) {
        [self handleAttemptFailureForTransfer:transfer
                                        error:commitError ?: PJDownloadError(500, @"提交下载文件失败。")];
        return;
    }

    PocketJSourceRegistry *registry = PocketJSourceRegistry.shared;
    if ([registry respondsToSelector:@selector(recordTransferSuccessForURL:identifier:firstByteLatency:throughputBytesPerSecond:httpStatus:hashVerified:)]) {
        NSTimeInterval now = [NSDate date].timeIntervalSince1970;
        NSTimeInterval elapsed = MAX(0.001, now - transfer.startTime);
        NSTimeInterval latency = transfer.firstByteTime > transfer.startTime
            ? (transfer.firstByteTime - transfer.startTime) : 0.0;
        double throughput = transfer.receivedBytes > 0 ? ((double)transfer.receivedBytes / elapsed) : 0.0;
        BOOL hasHash = PJTrimmedString(request.sha1).length > 0 ||
                       PJTrimmedString(request.sha256).length > 0 ||
                       PJTrimmedString(request.sha512).length > 0;
        [registry recordTransferSuccessForURL:transfer.url
                                   identifier:request.sourceIdentifier.length ? request.sourceIdentifier : nil
                             firstByteLatency:latency
                     throughputBytesPerSecond:throughput
                                   httpStatus:transfer.httpStatus ?: 200
                                 hashVerified:hasHash];
    }

    [self finishGroup:group success:YES error:nil];
}

- (void)handleAttemptFailureForTransfer:(PJTransfer *)transfer error:(NSError *)error {
    PJTransferGroup *group = transfer.group;
    PJDownloadRequest *request = group.primaryRequest;

    [self.stateLock lock];
    BOOL stale = (group.finished || self.cancelled || transfer.generation != self.batchGeneration);
    BOOL allCancelled = [self isGroupAllCancelled:group];
    [self.stateLock unlock];

    if (stale) return;
    if (allCancelled || PJIsCancelledError(error)) {
        [self finishGroup:group success:NO error:PJCancelledError()];
        return;
    }

    request.lastError = error;

    // Fatal local filesystem error (e.g. target is a directory / read-only FS):
    // retrying or switching remote mirrors cannot resolve it.
    if (PJIsFatalLocalError(error)) {
        [self finishGroup:group success:NO error:error];
        return;
    }

    PocketJSourceRegistry *registry = PocketJSourceRegistry.shared;
    if ([registry respondsToSelector:@selector(recordTransferFailureForURL:identifier:httpStatus:error:hashMismatch:)]) {
        BOOL hashMismatch = ([error.domain isEqualToString:PJDownloadErrorDomain] && error.code == 422);
        [registry recordTransferFailureForURL:transfer.url
                                   identifier:request.sourceIdentifier.length ? request.sourceIdentifier : nil
                                   httpStatus:transfer.httpStatus
                                        error:error
                                 hashMismatch:hashMismatch];
    }

    NSUInteger failures = transfer.attempt + 1;
    BOOL retryable = PJIsRetryableFailure(error, transfer.httpStatus);

    if (failures >= PJDownloadFailuresBeforeFallback) {
        NSLog(@"[Download] %@ failed %lu times on %@ (%@).",
              request.identifier, (unsigned long)failures, transfer.url.host ?: transfer.url.absoluteString,
              error.localizedDescription ?: @"unknown error");
    }

    // Do not spend three timeouts or retry a bad payload on a known-bad
    // route while an independent candidate is waiting. Keep the normal retry
    // budget for the last route and interrupted transfers with resumable bytes.
    BOOL alternate = transfer.index + 1 < transfer.candidates.count;
    BOOL failOver = alternate && (transfer.httpStatus == 429 || transfer.httpStatus >= 500 ||
        ([error.domain isEqual:NSURLErrorDomain] && error.code == NSURLErrorTimedOut) ||
        ([error.domain isEqual:PJDownloadErrorDomain] && error.code == 422));
    if (!failOver && retryable && failures < PJDownloadAttemptsPerSource) {
        NSTimeInterval backoff = MIN(PJDownloadRetryMaxDelay,
                                     PJDownloadRetryBaseDelay * (double)(1ULL << MIN((NSUInteger)6, transfer.attempt)));
        if (transfer.retryAfterSeconds > 0) {
            backoff = MIN(PJDownloadRetryMaxDelay, MAX(backoff, transfer.retryAfterSeconds));
        }
        [self scheduleRetryForGroup:group
                                url:transfer.url
                              index:transfer.index
                        nextAttempt:transfer.attempt + 1
                              delay:backoff];
        return;
    }

    if (transfer.index + 1 < transfer.candidates.count) {
        NSLog(@"[Download] %@ switching from %@ to next candidate (%lu/%lu).",
              request.identifier,
              transfer.url.host ?: transfer.url.absoluteString,
              (unsigned long)(transfer.index + 2),
              (unsigned long)transfer.candidates.count);
    }
    [self attemptSourceForGroup:group index:transfer.index + 1];
}

- (void)scheduleRetryForGroup:(PJTransferGroup *)group
                          url:(NSURL *)url
                        index:(NSUInteger)index
                  nextAttempt:(NSUInteger)nextAttempt
                        delay:(NSTimeInterval)delay {
    NSUInteger generation = group.generation;
    __weak typeof(self) weakSelf = self;

    dispatch_block_t runRetry = ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf attemptURL:url
                      forGroup:group
                         index:index
                       attempt:nextAttempt
                    allowRange:YES
                rangeRestarted:NO];
    };

    [self.stateLock lock];
    if (group.finished || self.cancelled || group.generation != self.batchGeneration) {
        [self.stateLock unlock];
        return;
    }
    if ([self isGroupAllCancelled:group]) {
        [self.stateLock unlock];
        [self finishGroup:group success:NO error:PJCancelledError()];
        return;
    }
    if (group.retryTimer) {
        dispatch_source_cancel(group.retryTimer);
        group.retryTimer = nil;
    }

    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self.workQueue);
    int64_t delayNs = (int64_t)(MAX(0.0, delay) * (double)NSEC_PER_SEC);
    dispatch_source_set_timer(timer,
                              dispatch_time(DISPATCH_TIME_NOW, delayNs),
                              DISPATCH_TIME_FOREVER,
                              10 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(timer, ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;

        BOOL shouldRun = NO;
        [strongSelf.stateLock lock];
        if (group.retryTimer == timer) {
            dispatch_source_cancel(timer);
            group.retryTimer = nil;
        }
        if (!group.finished && !strongSelf.cancelled && strongSelf.batchGeneration == generation) {
            if (strongSelf.paused) {
                group.pendingRetryBlock = runRetry;
            } else {
                shouldRun = YES;
            }
        }
        [strongSelf.stateLock unlock];

        if (shouldRun) {
            runRetry();
        }
    });
    group.retryTimer = timer;
    [self.stateLock unlock];

    dispatch_resume(timer);
}

#pragma mark - Completion

- (void)finishSingleRequest:(PJDownloadRequest *)request success:(BOOL)success error:(nullable NSError *)error {
    if (!request.identifier.length) return;

    [self.stateLock lock];
    if ([self.handledIdentifiers containsObject:request.identifier]) {
        [self.stateLock unlock];
        return;
    }
    [self.handledIdentifiers addObject:request.identifier];
    if (success) {
        request.finished = YES;
        [self.finishedIdentifiers addObject:request.identifier];
        self.progressByIdentifier[request.identifier] = @1;
    } else {
        if (error) request.lastError = error;
        if (!request.optional) {
            [self.failedIdentifiers addObject:request.identifier];
        }
    }
    [self.stateLock unlock];

    [self checkpointAfterCompletion];
    [self pumpQueue];

    void (^globalCompletion)(PJDownloadRequest *, BOOL, NSError *) = self.completionHandler;
    dispatch_async(dispatch_get_main_queue(), ^{
        void (^callback)(BOOL, NSError *) = request.completion;
        if (callback) callback(success, error);
        if (globalCompletion) globalCompletion(request, success, error);
    });
}

- (void)finishGroup:(PJTransferGroup *)group success:(BOOL)success error:(nullable NSError *)error {
    NSArray<PJDownloadRequest *> *waiters = nil;
    PJDownloadRequest *primary = group.primaryRequest;

    [self.stateLock lock];
    if (group.finished || group.generation != self.batchGeneration) {
        [self.stateLock unlock];
        return;
    }
    group.finished = YES;
    if (group.retryTimer) {
        dispatch_source_cancel(group.retryTimer);
        group.retryTimer = nil;
    }
    group.pendingRetryBlock = nil;
    group.currentTask = nil;
    group.currentTransfer = nil;
    if (self.activeGroupsByPath[group.normalizedPath] == group) {
        [self.activeGroupsByPath removeObjectForKey:group.normalizedPath];
    }
    waiters = [group.requests copy];
    for (PJDownloadRequest *req in waiters) {
        if (self.activeGroupByIdentifier[req.identifier] == group) {
            [self.activeGroupByIdentifier removeObjectForKey:req.identifier];
        }
    }
    [self.stateLock unlock];

    // Evaluate per-waiter outcomes outside stateLock (in case a coalesced waiter
    // requires extra verification beyond primaryRequest).
    NSMutableArray<NSDictionary *> *deliveries = [NSMutableArray arrayWithCapacity:waiters.count];
    for (PJDownloadRequest *req in waiters) {
        BOOL reqSuccess = success;
        NSError *reqError = error;
        if (req.cancelled) {
            reqSuccess = NO;
            reqError = PJCancelledError();
        } else if (success && [self request:req needsExtraVerificationBeyond:primary]) {
            BOOL extraOK = [PocketJDownloadManager verifyFileAtPath:req.localPath
                                                               sha1:req.sha1
                                                             sha256:req.sha256
                                                             sha512:req.sha512
                                                       expectedSize:req.expectedSize.longLongValue
                                                           verifier:req.customVerifier];
            if (!extraOK) {
                reqSuccess = NO;
                reqError = PJDownloadError(422, @"文件校验失败，已丢弃。");
            }
        }
        NSMutableDictionary *item = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            req, @"request", @(reqSuccess), @"success", nil];
        if (reqError) item[@"error"] = reqError;
        [deliveries addObject:item];
    }

    [self.stateLock lock];
    if (group.generation == self.batchGeneration) {
        for (NSDictionary *item in deliveries) {
            PJDownloadRequest *req = item[@"request"];
            BOOL reqSuccess = [item[@"success"] boolValue];
            NSError *reqError = item[@"error"];
            if (!req.identifier.length) continue;

            if (reqSuccess) {
                req.finished = YES;
            } else if (reqError) {
                req.lastError = reqError;
            }
            if (self.registeredByIdentifier[req.identifier] != req) {
                // Superseded by a newer incompatible request with the same identifier;
                // let pumpQueue schedule the replacement cleanly.
                continue;
            }
            [self.handledIdentifiers addObject:req.identifier];
            if (reqSuccess) {
                [self.finishedIdentifiers addObject:req.identifier];
                [self.failedIdentifiers removeObject:req.identifier];
                self.progressByIdentifier[req.identifier] = @1;
            } else if (!req.optional) {
                [self.failedIdentifiers addObject:req.identifier];
            }
        }
    }
    [self.stateLock unlock];

    // Persist state before notifying callers so a crash right after completion
    // cannot lose progress or duplicate completed items.
    [self checkpointAfterCompletion];
    [self pumpQueue];

    void (^globalCompletion)(PJDownloadRequest *, BOOL, NSError *) = self.completionHandler;
    dispatch_async(dispatch_get_main_queue(), ^{
        for (NSDictionary *item in deliveries) {
            PJDownloadRequest *req = item[@"request"];
            BOOL reqSuccess = [item[@"success"] boolValue];
            NSError *reqError = item[@"error"];
            void (^callback)(BOOL, NSError *) = req.completion;
            if (callback) callback(reqSuccess, reqError);
            if (globalCompletion) globalCompletion(req, reqSuccess, reqError);
        }
    });
}

#pragma mark - Persisted state

- (NSString *)statePath {
    NSString *home = @(PocketJGetEnv("POCKETJ_HOME"));
    return [home stringByAppendingPathComponent:@"download-state.json"];
}

// Coalesce bursts of thousands of registrations. Terminal writes still flush synchronously.
- (void)scheduleCheckpoint {
    [self.stateLock lock];
    BOOL schedule = !self.checkpointPending;
    self.checkpointPending = YES;
    NSUInteger generation = self.batchGeneration;
    [self.stateLock unlock];
    if (!schedule) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1000LL * NSEC_PER_MSEC), self.workQueue, ^{
        [self.stateLock lock];
        BOOL pending = self.checkpointPending && generation == self.batchGeneration;
        [self.stateLock unlock];
        if (pending) [self storeState];
    });
}

- (void)checkpointAfterCompletion {
    [self.stateLock lock];
    BOOL terminal = self.handledIdentifiers.count >= self.registered.count;
    [self.stateLock unlock];
    if (terminal) [self storeState];
    else [self scheduleCheckpoint];
}

- (void)storeState {
    @synchronized (self.stateFileLock) {
        [self writeCurrentState];
    }
}

- (void)writeCurrentState {

    NSMutableArray *entries = [NSMutableArray array];
    [self.stateLock lock];
    self.checkpointPending = NO;
    NSArray *remaining = [self.registered copy];
    NSSet *finished = [self.finishedIdentifiers copy];
    [self.stateLock unlock];
    for (PJDownloadRequest *request in remaining) {
        if ([finished containsObject:request.identifier]) continue;
        NSMutableDictionary *entry = [NSMutableDictionary dictionaryWithDictionary:@{
            @"identifier": request.identifier,
            @"remoteURL": request.remoteURL ?: @"",
            @"localPath": request.localPath ?: @"",
            @"source": request.sourceIdentifier ?: @"",
            @"sha1": request.sha1 ?: @"",
            @"sha256": request.sha256 ?: @"",
            @"sha512": request.sha512 ?: @"",
            @"size": request.expectedSize ?: @0,
            @"optional": @(request.optional),
        }];
        if (request.candidateURLs.count > 0) {
            NSMutableArray<NSString *> *urlStrings = [NSMutableArray arrayWithCapacity:request.candidateURLs.count];
            for (NSURL *candidate in request.candidateURLs) {
                if ([candidate isKindOfClass:NSURL.class] && candidate.absoluteString.length) {
                    [urlStrings addObject:candidate.absoluteString];
                }
            }
            if (urlStrings.count > 0) {
                entry[@"candidateURLs"] = urlStrings;
            }
        }
        [entries addObject:entry];
    }

    NSDictionary *state = @{@"requests": entries, @"date": @([[NSDate date] timeIntervalSince1970])};
    NSData *data = [NSJSONSerialization dataWithJSONObject:state options:0 error:NULL];
    if (!data.length) return;
    NSString *path = self.statePath;
    [NSFileManager.defaultManager createDirectoryAtPath:[path stringByDeletingLastPathComponent]
                             withIntermediateDirectories:YES attributes:nil error:NULL];
    [data writeToFile:path options:NSDataWritingAtomic error:NULL];
}

+ (NSArray<PJDownloadRequest *> *)restorableRequests {
    NSString *home = @(PocketJGetEnv("POCKETJ_HOME"));
    NSString *path = [home stringByAppendingPathComponent:@"download-state.json"];
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length) return @[];
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![parsed isKindOfClass:NSDictionary.class]) return @[];
    NSArray *entries = [parsed[@"requests"] isKindOfClass:NSArray.class] ? parsed[@"requests"] : @[];
    NSMutableArray<PJDownloadRequest *> *requests = [NSMutableArray array];
    for (NSDictionary *entry in entries) {
        if (![entry isKindOfClass:NSDictionary.class]) continue;
        NSString *identifier = [entry[@"identifier"] isKindOfClass:NSString.class] ? entry[@"identifier"] : @"";
        NSString *remoteURL = [entry[@"remoteURL"] isKindOfClass:NSString.class] ? entry[@"remoteURL"] : @"";
        NSString *localPath = [entry[@"localPath"] isKindOfClass:NSString.class] ? entry[@"localPath"] : @"";

        NSMutableArray<NSURL *> *candidateURLs = nil;
        if ([entry[@"candidateURLs"] isKindOfClass:NSArray.class]) {
            candidateURLs = [NSMutableArray array];
            for (id raw in (NSArray *)entry[@"candidateURLs"]) {
                if (![raw isKindOfClass:NSString.class]) continue;
                NSURL *url = [NSURL URLWithString:(NSString *)raw];
                if (url && url.absoluteString.length) [candidateURLs addObject:url];
            }
            if (!candidateURLs.count) candidateURLs = nil;
        }
        if (!remoteURL.length && candidateURLs.firstObject.absoluteString.length) {
            remoteURL = candidateURLs.firstObject.absoluteString;
        }
        if (!identifier.length || !remoteURL.length || !localPath.length) continue;

        PJDownloadRequest *request = [[PJDownloadRequest alloc] initWithIdentifier:identifier
                                                                         remoteURL:remoteURL
                                                                         localPath:localPath
                                                                  sourceIdentifier:entry[@"source"] ?: @""];
        request.candidateURLs = candidateURLs;
        request.sha1 = [entry[@"sha1"] isKindOfClass:NSString.class] ? entry[@"sha1"] : @"";
        request.sha256 = [entry[@"sha256"] isKindOfClass:NSString.class] ? entry[@"sha256"] : @"";
        request.sha512 = [entry[@"sha512"] isKindOfClass:NSString.class] ? entry[@"sha512"] : @"";
        request.expectedSize = [entry[@"size"] isKindOfClass:NSNumber.class] ? entry[@"size"] : @0;
        request.optional = [entry[@"optional"] boolValue];
        [requests addObject:request];
    }
    return requests;
}

+ (void)clearStoredState {
    NSString *home = @(PocketJGetEnv("POCKETJ_HOME"));
    NSString *path = [home stringByAppendingPathComponent:@"download-state.json"];
    [NSFileManager.defaultManager removeItemAtPath:path error:NULL];
}

@end
