import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { execFileSync } from 'node:child_process';

const root = fileURLToPath(new URL('../', import.meta.url));
const build = mkdtempSync(join(tmpdir(), 'pocketj-modpack-providers-'));

// Build real ZIP test fixtures with Python's zipfile so we can exercise
// real ZIP central-directory permissions (S_IFLNK), encryption bits,
// nested directories, ./ prefixes, __MACOSX, traversal names, and overrides.
const fixtureScript = `
import hashlib, json, os, sys, zipfile

out_dir = sys.argv[1]

def write_zip(name, entries):
    path = os.path.join(out_dir, name)
    with zipfile.ZipFile(path, 'w', compression=zipfile.ZIP_DEFLATED) as zf:
        for entry in entries:
            fname = entry['name']
            data = entry.get('data', b'')
            if isinstance(data, str):
                data = data.encode('utf-8')
            zi = zipfile.ZipInfo(fname)
            zi.compress_type = zipfile.ZIP_DEFLATED
            mode = entry.get('mode', 0o100644)
            zi.external_attr = (mode & 0xFFFF) << 16
            if entry.get('encrypted'):
                zi.flag_bits |= 0x1
            zf.writestr(zi, data)
    if any(e.get('encrypted') for e in entries):
        raw = bytearray(open(path, 'rb').read())
        # Set bit 0 (encrypted) in every local file header (0x04034b50) and central directory header (0x02014b50).
        idx = 0
        while True:
            pos = raw.find(b'PK\\x03\\x04', idx)
            if pos < 0: break
            raw[pos + 6] |= 0x01
            idx = pos + 4
        idx = 0
        while True:
            pos = raw.find(b'PK\\x01\\x02', idx)
            if pos < 0: break
            raw[pos + 8] |= 0x01
            idx = pos + 4
        open(path, 'wb').write(raw)
    return path

def h1(b): return hashlib.sha1(b).hexdigest()
def h512(b): return hashlib.sha512(b).hexdigest()

# 1. Standard Modrinth pack (Fabric, multiple candidates, sha1+sha512, required/optional/unsupported, overrides + client-overrides)
mr_index = {
    "formatVersion": 1,
    "game": "minecraft",
    "versionId": "1.0.0",
    "name": "Test MR Pack",
    "dependencies": {
        "minecraft": "1.20.1",
        "fabric-loader": "0.16.9"
    },
    "files": [
        {
            "path": "mods/sodium.jar",
            "hashes": {
                "sha1": h1(b"hello world"),
                "sha512": h512(b"hello world")
            },
            "env": {"client": "required", "server": "unsupported"},
            "downloads": [
                "not-a-url",
                "ftp://bad.example/sodium.jar",
                "https://cdn.modrinth.com/data/AANobbMI/versions/1/sodium.jar",
                "https://mirror.example.org/sodium.jar",
                "https://cdn.modrinth.com/data/AANobbMI/versions/1/sodium.jar"
            ],
            "fileSize": len(b"hello world")
        },
        {
            "path": "mods/optional-zoom.jar",
            "hashes": {
                "sha1": h1(b"hello"),
                "sha512": h512(b"hello")
            },
            "env": {"client": "optional", "server": "unsupported"},
            "downloads": ["https://cdn.modrinth.com/data/zoom/1/zoom.jar"],
            "fileSize": len(b"hello")
        },
        {
            "path": "mods/server-only.jar",
            "hashes": {
                "sha1": h1(b"")
            },
            "env": {"client": "unsupported", "server": "required"},
            "downloads": ["https://cdn.modrinth.com/data/srv/1/server.jar"],
            "fileSize": 0
        },
        {
            "path": "config/a/shared.json",
            "hashes": {
                "sha1": h1(b"test")
            },
            "downloads": ["https://cdn.modrinth.com/data/cfg/a/shared.json"],
            "fileSize": len(b"test")
        },
        {
            "path": "config/b/shared.json",
            "hashes": {
                "sha1": h1(b"test")
            },
            "downloads": ["https://cdn.modrinth.com/data/cfg/b/shared.json"],
            "fileSize": len(b"test")
        }
    ]
}
write_zip("modrinth_standard.mrpack", [
    {"name": "./modrinth.index.json", "data": json.dumps(mr_index)},
    {"name": "./overrides/config/common.cfg", "data": "from=overrides\\n"},
    {"name": "./overrides/options.txt", "data": "lang:en_us\\n"},
    {"name": "./client-overrides/config/common.cfg", "data": "from=client-overrides\\n"},
    {"name": "./client-overrides/client-only.txt", "data": "yes\\n"},
    {"name": "__MACOSX/._modrinth.index.json", "data": "junk"},
    {"name": "overrides/.DS_Store", "data": "junk"},
])

# 2. Modrinth overrides-only + multi-level nested directory (Forge)
mr_nested = {
    "formatVersion": 1,
    "game": "minecraft",
    "versionId": "2.0",
    "name": "Overrides Only Nested",
    "dependencies": {"minecraft": "1.20.1", "forge": "47.4.20"},
    "files": []
}
write_zip("modrinth_nested_overrides_only.mrpack", [
    {"name": "OuterWrap/InnerWrap/modrinth.index.json", "data": json.dumps(mr_nested)},
    {"name": "OuterWrap/InnerWrap/overrides/config/nested.toml", "data": "ok = true\\n"},
    {"name": "OuterWrap/InnerWrap/client-overrides/config/nested.toml", "data": "ok = client\\n"},
])

# 3. Modrinth unsupported formatVersion
mr_bad_fmt = {
    "formatVersion": 2,
    "game": "minecraft",
    "dependencies": {"minecraft": "1.20.1"},
    "files": []
}
write_zip("modrinth_bad_format.mrpack", [
    {"name": "modrinth.index.json", "data": json.dumps(mr_bad_fmt)},
])

# 4. Modrinth unsafe file path traversal
mr_traversal = {
    "formatVersion": 1,
    "game": "minecraft",
    "dependencies": {"minecraft": "1.20.1"},
    "files": [{
        "path": "../../evil.jar",
        "hashes": {"sha1": "2ef7bde608ce5404e97d5f042f95f89f1c232871"},
        "downloads": ["https://cdn.modrinth.com/evil.jar"],
        "fileSize": 11
    }]
}
write_zip("modrinth_traversal.mrpack", [
    {"name": "modrinth.index.json", "data": json.dumps(mr_traversal)},
])

# 5. Archive with symlink inside overrides
write_zip("override_symlink.zip", [
    {"name": "overrides/badlink", "data": "/etc/passwd", "mode": 0o120777},
])

# 6. Archive with large payload to test maxTotalBytes streaming cap
write_zip("override_oversized.zip", [
    {"name": "overrides/big.bin", "data": b"A" * (64 * 1024)},
])

# 7. Archive with encrypted override
write_zip("override_encrypted.zip", [
    {"name": "overrides/secret.txt", "data": b"secret", "encrypted": True},
])

# 8. CurseForge comprehensive pack (nested wrapper, omitted required=true, optional=false, 7-stage files)
cf_manifest = {
    "minecraft": {
        "version": "1.20.1",
        "modLoaders": [
            {"id": "forge-47.4.20"}  # omitted primary -> fallback still picks Forge
        ]
    },
    "manifestType": "minecraftModpack",
    "manifestVersion": 1,
    "name": "CF Comprehensive",
    "version": "1.0",
    "overrides": "overrides",
    "files": [
        {"projectID": 1001, "fileID": 5001},  # Stage 1: cached mod (omitted required -> true)
        {"projectID": 1002, "fileID": 5002, "required": True},  # Stage 2: direct downloadUrl, classId=12 (resourcepacks)
        {"projectID": 1003, "fileID": 5003, "required": True},  # Stage 3: download-url API, classId=6552 (shaderpacks)
        {"projectID": 1004, "fileID": 5004, "required": True},  # Stage 5: restricted on CF, exact SHA1 on Modrinth -> mods
        {"projectID": 1005, "fileID": 5005, "required": True},  # Stage 6/7: restricted, no Modrinth match -> manualImports
        {"projectID": 1006, "fileID": 5006, "required": True},  # Mismatched modId in metadata -> project_mismatch manualImport
        {"projectID": 1007, "fileID": 5007, "required": True},  # Missing from POST mods/files -> missing_metadata manualImport
        {"projectID": 1008, "fileID": 5008, "required": False}, # Optional -> skipped by default
    ]
}
write_zip("curseforge_comprehensive.zip", [
    {"name": "PackWrap/manifest.json", "data": json.dumps(cf_manifest)},
    {"name": "PackWrap/overrides/config/cf.cfg", "data": "cf_override=1\\n"},
    {"name": "PackWrap/overrides/mods/local-extra.txt", "data": "kept\\n"},
])

# 9. CurseForge unsafe overrides path
cf_bad_ov = {
    "minecraft": {"version": "1.20.1", "modLoaders": [{"id": "neoforge-21.1.77", "primary": True}]},
    "overrides": "../escape",
    "files": []
}
write_zip("curseforge_bad_overrides.zip", [
    {"name": "manifest.json", "data": json.dumps(cf_bad_ov)},
])

# 10. CurseForge overrides-only (0 files) + NeoForge
cf_ov_only = {
    "minecraft": {"version": "1.21.1", "modLoaders": [{"id": "neoforge-21.1.77", "primary": True}]},
    "overrides": "overrides",
    "files": []
}
write_zip("curseforge_neoforge_overrides_only.zip", [
    {"name": "manifest.json", "data": json.dumps(cf_ov_only)},
    {"name": "overrides/config/nf.toml", "data": "nf=true\\n"},
])
`;

const fixturePath = join(build, 'make_fixtures.py');
writeFileSync(fixturePath, fixtureScript);
execFileSync('python3', [fixturePath, build], { stdio: 'inherit' });

const harness = `
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>
#import <Foundation/Foundation.h>

#import "UnzipKit.h"
#import "PocketJArchiveService.h"
#import "PocketJSourceRegistry.h"
#import "PocketJInstanceVerifier.h"
#import "PocketJSharedResources.h"
#import "PLProfiles.h"
#import "installer/FabricUtils.h"
#import "installer/modpack/ModpackUtils.h"
#import "installer/modpack/ModpackAPI.h"
#import "installer/modpack/ModrinthAPI.h"
#import "installer/modpack/CurseForgeAPI.h"

/* =====================================================================
 * Preference & JSON helpers needed by PLProfiles and PocketJSourceRegistry
 * ===================================================================== */
static NSMutableDictionary *gPrefs;
id getPrefObject(NSString *key) { return gPrefs[key]; }
void setPrefObject(NSString *key, id value) {
    if (!gPrefs) gPrefs = [NSMutableDictionary dictionary];
    if (value) gPrefs[key] = value; else [gPrefs removeObjectForKey:key];
}
BOOL getPrefBool(NSString *key) { return [gPrefs[key] boolValue]; }

NSMutableDictionary *parseJSONFromFile(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) return [@{@"NSErrorObject": [NSError errorWithDomain:@"Test" code:1 userInfo:nil]} mutableCopy];
    NSError *err = nil;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:&err];
    if (![obj isKindOfClass:NSMutableDictionary.class] || err) {
        return [@{@"NSErrorObject": err ?: [NSError errorWithDomain:@"Test" code:2 userInfo:nil]} mutableCopy];
    }
    return obj;
}

NSError *saveJSONToFile(NSDictionary *dict, NSString *path) {
    NSError *err = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:dict options:NSJSONWritingPrettyPrinted error:&err];
    if (!data) return err;
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
                            withIntermediateDirectories:YES attributes:nil error:nil];
    [data writeToFile:path options:NSDataWritingAtomic error:&err];
    return err;
}

/* =====================================================================
 * Minimal real-ZIP-backed UZKArchive / UZKFileInfo using system zlib
 * ===================================================================== */
NSString *UZKErrorDomain = @"UZKErrorDomain";

@interface UZKFileInfo ()
@property(readwrite, strong) NSString *filename;
@property(readwrite, nonatomic) NSDate *timestamp;
@property(readwrite) NSUInteger CRC;
@property(readwrite) unsigned long long int uncompressedSize;
@property(readwrite) unsigned long long int compressedSize;
@property(readwrite) BOOL isEncryptedWithPassword;
@property(readwrite) BOOL isDirectory;
@property(readwrite) UZKCompressionMethod compressionMethod;
@property(nonatomic, readwrite) short posixPermissions;
@property(nonatomic) uint32_t localHeaderOffset;
@property(nonatomic) uint16_t rawMethod;
@end

@implementation UZKFileInfo
@end

static uint16_t rd16(const uint8_t *p) { return (uint16_t)p[0] | ((uint16_t)p[1] << 8); }
static uint32_t rd32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

@interface UZKArchive ()
@property(nonatomic, copy) NSString *archivePath;
@property(nonatomic, strong) NSData *zipData;
@property(nonatomic, strong) NSArray<UZKFileInfo *> *parsedEntries;
@end

@implementation UZKArchive

- (instancetype)initWithPath:(NSString *)filePath error:(NSError **)error {
    self = [super init];
    if (!self) return nil;
    _archivePath = [filePath copy];
    _zipData = [NSData dataWithContentsOfFile:filePath options:0 error:error];
    if (!_zipData) return nil;
    if (![self parseCentralDirectory:error]) return nil;
    return self;
}

- (instancetype)initWithURL:(NSURL *)fileURL error:(NSError **)error {
    return [self initWithPath:fileURL.path error:error];
}

- (BOOL)parseCentralDirectory:(NSError **)error {
    const uint8_t *bytes = self.zipData.bytes;
    NSUInteger len = self.zipData.length;
    if (len < 22) {
        if (error) *error = [NSError errorWithDomain:UZKErrorDomain code:UZKErrorCodeBadZipFile userInfo:nil];
        return NO;
    }
    NSInteger eocd = -1;
    NSUInteger minPos = len > 65557 ? len - 65557 : 0;
    for (NSInteger i = (NSInteger)len - 22; i >= (NSInteger)minPos; i--) {
        if (rd32(bytes + i) == 0x06054b50) { eocd = i; break; }
    }
    if (eocd < 0) {
        if (error) *error = [NSError errorWithDomain:UZKErrorDomain code:UZKErrorCodeBadZipFile userInfo:nil];
        return NO;
    }
    uint16_t totalEntries = rd16(bytes + eocd + 10);
    uint32_t cdOffset = rd32(bytes + eocd + 16);
    NSMutableArray<UZKFileInfo *> *list = [NSMutableArray arrayWithCapacity:totalEntries];
    NSUInteger pos = cdOffset;
    for (uint16_t i = 0; i < totalEntries && pos + 46 <= len; i++) {
        if (rd32(bytes + pos) != 0x02014b50) break;
        uint16_t flags = rd16(bytes + pos + 8);
        uint16_t method = rd16(bytes + pos + 10);
        uint32_t crc = rd32(bytes + pos + 16);
        uint32_t compSize = rd32(bytes + pos + 20);
        uint32_t uncompSize = rd32(bytes + pos + 24);
        uint16_t nameLen = rd16(bytes + pos + 28);
        uint16_t extraLen = rd16(bytes + pos + 30);
        uint16_t commentLen = rd16(bytes + pos + 32);
        uint32_t extAttr = rd32(bytes + pos + 38);
        uint32_t localOff = rd32(bytes + pos + 42);
        if (pos + 46 + nameLen > len) break;
        NSString *name = [[NSString alloc] initWithBytes:bytes + pos + 46 length:nameLen encoding:NSUTF8StringEncoding];
        UZKFileInfo *info = [UZKFileInfo new];
        info.filename = name ?: @"";
        info.CRC = crc;
        info.compressedSize = compSize;
        info.uncompressedSize = uncompSize;
        info.isEncryptedWithPassword = (flags & 0x1) != 0;
        info.isDirectory = [info.filename hasSuffix:@"/"];
        info.posixPermissions = (short)((extAttr >> 16) & 0xFFFF);
        info.localHeaderOffset = localOff;
        info.rawMethod = method;
        [list addObject:info];
        pos += 46 + nameLen + extraLen + commentLen;
    }
    self.parsedEntries = list;
    return YES;
}

- (NSArray<UZKFileInfo *> *)listFileInfo:(NSError **)error {
    (void)error;
    return self.parsedEntries;
}

- (NSData *)extractData:(UZKFileInfo *)fileInfo error:(NSError **)error {
    const uint8_t *bytes = self.zipData.bytes;
    NSUInteger len = self.zipData.length;
    NSUInteger off = fileInfo.localHeaderOffset;
    if (off + 30 > len || rd32(bytes + off) != 0x04034b50) {
        if (error) *error = [NSError errorWithDomain:UZKErrorDomain code:UZKErrorCodeBadZipFile userInfo:nil];
        return nil;
    }
    uint16_t nameLen = rd16(bytes + off + 26);
    uint16_t extraLen = rd16(bytes + off + 28);
    NSUInteger dataOff = off + 30 + nameLen + extraLen;
    if (dataOff + fileInfo.compressedSize > len) {
        if (error) *error = [NSError errorWithDomain:UZKErrorDomain code:UZKErrorCodeBadZipFile userInfo:nil];
        return nil;
    }
    if (fileInfo.rawMethod == 0) {
        return [NSData dataWithBytes:bytes + dataOff length:(NSUInteger)fileInfo.compressedSize];
    }
    if (fileInfo.rawMethod == 8) {
        z_stream strm;
        memset(&strm, 0, sizeof(strm));
        if (inflateInit2(&strm, -MAX_WBITS) != Z_OK) return nil;
        strm.next_in = (Bytef *)(bytes + dataOff);
        strm.avail_in = (uInt)fileInfo.compressedSize;
        NSMutableData *out = [NSMutableData dataWithCapacity:(NSUInteger)fileInfo.uncompressedSize];
        uint8_t chunk[8192];
        int ret = Z_OK;
        while (ret == Z_OK) {
            strm.next_out = chunk;
            strm.avail_out = sizeof(chunk);
            ret = inflate(&strm, Z_NO_FLUSH);
            NSUInteger produced = sizeof(chunk) - strm.avail_out;
            if (produced > 0) [out appendBytes:chunk length:produced];
        }
        inflateEnd(&strm);
        if (ret != Z_STREAM_END) {
            if (error) *error = [NSError errorWithDomain:UZKErrorDomain code:UZKErrorCodeZLibError userInfo:nil];
            return nil;
        }
        return out;
    }
    if (error) *error = [NSError errorWithDomain:UZKErrorDomain code:UZKErrorCodeInternalError userInfo:nil];
    return nil;
}

- (NSData *)extractDataFromFile:(NSString *)filePath error:(NSError **)error {
    for (UZKFileInfo *info in self.parsedEntries) {
        if ([info.filename isEqualToString:filePath]) {
            return [self extractData:info error:error];
        }
    }
    if (error) *error = [NSError errorWithDomain:UZKErrorDomain code:UZKErrorCodeFileNotFoundInArchive userInfo:nil];
    return nil;
}

- (BOOL)extractBufferedDataFromFile:(NSString *)filePath
                              error:(NSError **)error
                             action:(void (^)(NSData *, CGFloat))action {
    NSData *full = [self extractDataFromFile:filePath error:error];
    if (!full) return NO;
    NSUInteger offset = 0;
    const NSUInteger step = 4096;
    if (full.length == 0) {
        action([NSData data], 1.0);
        return YES;
    }
    while (offset < full.length) {
        NSUInteger take = MIN(step, full.length - offset);
        NSData *slice = [full subdataWithRange:NSMakeRange(offset, take)];
        offset += take;
        action(slice, (CGFloat)offset / (CGFloat)full.length);
    }
    return YES;
}

@end

/* =====================================================================
 * Minimal PocketJArchiveService + PocketJModStore stubs matching real behavior
 * ===================================================================== */
@implementation PocketJArchiveService
+ (BOOL)validateArchive:(NSString *)path error:(NSError **)error {
    UZKArchive *archive = [[UZKArchive alloc] initWithPath:path error:error];
    NSArray<UZKFileInfo *> *entries = [archive listFileInfo:error];
    if (!entries.count) {
        if (error && !*error) *error = [NSError errorWithDomain:@"PocketJ.Archive" code:1 userInfo:@{NSLocalizedDescriptionKey: @"Invalid archive."}];
        return NO;
    }
    for (UZKFileInfo *entry in entries) {
        if ([ModpackUtils isIgnoredArchiveEntryPath:entry.filename]) continue;
        if ((entry.posixPermissions & S_IFMT) == S_IFLNK) {
            if (error) *error = [NSError errorWithDomain:@"PocketJ.Archive" code:2 userInfo:@{NSLocalizedDescriptionKey: @"Archive contains symbolic links."}];
            return NO;
        }
        if (entry.isEncryptedWithPassword) {
            if (error) *error = [NSError errorWithDomain:@"PocketJ.Archive" code:3 userInfo:@{NSLocalizedDescriptionKey: @"Archive is password protected."}];
            return NO;
        }
    }
    return YES;
}
@end

/* =====================================================================
 * Mock MinecraftResourceDownloadTask implementing the EXACT v1.8 contract
 * ===================================================================== */
@interface MockDownloader : NSObject
@property(nonatomic, strong) NSProgress *progress;
@property(nonatomic, copy) void (^batchCompletion)(void);
@property(nonatomic, readonly, strong) NSMutableDictionary *targetProfile;
@property(nonatomic, readonly, copy) NSString *gameRoot;
@property(nonatomic, strong) NSMutableArray<NSDictionary *> *submittedTasks;
@property(nonatomic, copy) NSString *lastErrorMessage;
@property(nonatomic) BOOL batchCompletionWasSetBeforeFirstTask;
@property(nonatomic) BOOL finishPackageRegistrationCalled;
@property(nonatomic) NSUInteger batchCompletionCallCount;
@property(nonatomic) BOOL autoCompleteTasksOnFinish;
@property(nonatomic, copy) NSData *(^downloadContentProvider)(NSString *url, NSString *toPath);
- (instancetype)initWithTargetProfile:(NSMutableDictionary *)profile gameRoot:(NSString *)gameRoot;
@end

@implementation MockDownloader
- (instancetype)initWithTargetProfile:(NSMutableDictionary *)profile gameRoot:(NSString *)gameRoot {
    if ((self = [super init])) {
        _progress = [NSProgress progressWithTotalUnitCount:1];
        _targetProfile = profile;
        _gameRoot = [gameRoot copy];
        _submittedTasks = [NSMutableArray array];
        _autoCompleteTasksOnFinish = YES;
    }
    return self;
}

- (NSURLSessionDownloadTask *)createDownloadTask:(NSString *)url
                                            size:(NSUInteger)size
                                             sha:(NSString *)sha
                                         altName:(NSString *)name
                                          toPath:(NSString *)path
                                      candidates:(NSArray<NSString *> *)urls
                                          sha512:(NSString *)sha512
                                         success:(void (^)(void))success {
    if (self.submittedTasks.count == 0) {
        self.batchCompletionWasSetBeforeFirstTask = (self.batchCompletion != nil);
    }
    [self.submittedTasks addObject:@{
        @"url": url ?: @"",
        @"size": @(size),
        @"sha": sha ?: @"",
        @"altName": name ?: @"",
        @"toPath": path ?: @"",
        @"candidates": urls ?: @[],
        @"sha512": sha512 ?: @"",
        @"success": success ? [success copy] : (id)NSNull.null
    }];
    return nil;
}

- (void)finishPackageRegistration {
    self.finishPackageRegistrationCalled = YES;
    if (self.autoCompleteTasksOnFinish) {
        for (NSDictionary *task in self.submittedTasks) {
            NSString *toPath = task[@"toPath"];
            NSString *url = task[@"url"];
            if (self.downloadContentProvider) {
                NSData *bytes = self.downloadContentProvider(url, toPath);
                if (bytes) {
                    [NSFileManager.defaultManager createDirectoryAtPath:toPath.stringByDeletingLastPathComponent
                                            withIntermediateDirectories:YES attributes:nil error:nil];
                    [bytes writeToFile:toPath atomically:YES];
                }
            }
            id cb = task[@"success"];
            if (cb && cb != NSNull.null) {
                ((void (^)(void))cb)();
            }
        }
        if (self.batchCompletion) {
            void (^block)(void) = self.batchCompletion;
            self.batchCompletion = nil;
            self.batchCompletionCallCount++;
            block();
        }
    }
}

- (void)finishDownloadWithErrorString:(NSString *)error {
    self.lastErrorMessage = error;
    [self.progress cancel];
}
@end

/* =====================================================================
 * Deterministic NSURLProtocol Mock Server for API Routing & Failover
 * ===================================================================== */
typedef NSDictionary *(^PJMockHTTPHandler)(NSURLRequest *request, NSData *bodyData);
static PJMockHTTPHandler gMockHandler;
static NSMutableArray<NSDictionary *> *gRecordedRequests;

@interface PJMockURLProtocol : NSURLProtocol
@end

@implementation PJMockURLProtocol
+ (BOOL)canInitWithRequest:(NSURLRequest *)request { return YES; }
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }
- (void)startLoading {
    NSData *body = self.request.HTTPBody;
    if (!body && self.request.HTTPBodyStream) {
        NSInputStream *s = self.request.HTTPBodyStream;
        [s open];
        NSMutableData *buf = [NSMutableData data];
        uint8_t tmp[4096];
        NSInteger n = 0;
        while ((n = [s read:tmp maxLength:sizeof(tmp)]) > 0) [buf appendBytes:tmp length:(NSUInteger)n];
        [s close];
        body = buf;
    }
    @synchronized (gRecordedRequests) {
        [gRecordedRequests addObject:@{
            @"url": self.request.URL.absoluteString ?: @"",
            @"host": self.request.URL.host ?: @"",
            @"method": self.request.HTTPMethod ?: @"GET",
            @"headers": self.request.allHTTPHeaderFields ?: @{},
            @"body": body ? [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding] : @""
        }];
    }
    NSDictionary *resp = gMockHandler ? gMockHandler(self.request, body) : @{@"status": @404, @"body": @"{}"};
    NSInteger status = [resp[@"status"] integerValue] ?: 200;
    NSDictionary *headers = resp[@"headers"] ?: @{@"Content-Type": @"application/json"};
    NSHTTPURLResponse *http = [[NSHTTPURLResponse alloc] initWithURL:self.request.URL
                                                          statusCode:status
                                                         HTTPVersion:@"HTTP/1.1"
                                                        headerFields:headers];
    if (status == 302 && headers[@"Location"]) {
        NSURL *redirURL = [NSURL URLWithString:headers[@"Location"]];
        NSMutableURLRequest *redirReq = [self.request mutableCopy];
        redirReq.URL = redirURL;
        [self.client URLProtocol:self wasRedirectedToRequest:redirReq redirectResponse:http];
        return;
    }
    NSData *data = [resp[@"body"] isKindOfClass:NSData.class]
        ? resp[@"body"]
        : [(resp[@"body"] ?: @"{}") dataUsingEncoding:NSUTF8StringEncoding];
    [self.client URLProtocol:self didReceiveResponse:http cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    [self.client URLProtocol:self didLoadData:data];
    [self.client URLProtocolDidFinishLoading:self];
}
- (void)stopLoading {}
@end

static NSURLSession *makeMockSession(id<NSURLSessionTaskDelegate> delegate) {
    NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    cfg.protocolClasses = @[PJMockURLProtocol.class];
    return [NSURLSession sessionWithConfiguration:cfg delegate:delegate delegateQueue:nil];
}

static void runOnWorker(void (^block)(void)) {
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        block();
        dispatch_semaphore_signal(sem);
    });
    assert(dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC)) == 0);
}

int main(void) {
    @autoreleasepool {
        NSString *root = @"@@ROOT@@";
        NSFileManager *fm = NSFileManager.defaultManager;
        gPrefs = [NSMutableDictionary dictionary];
        gRecordedRequests = [NSMutableArray array];

        NSString *homeDir = [root stringByAppendingPathComponent:@"home"];
        [fm createDirectoryAtPath:homeDir withIntermediateDirectories:YES attributes:nil error:nil];
        setenv("POCKETJ_HOME", homeDir.fileSystemRepresentation, 1);

        /* ==============================================================
         * TEST GROUP A: ModpackUtils Security, Prefix & Overrides
         * ============================================================== */
        NSError *err = nil;
        assert([ModpackUtils sanitizedRelativePath:@"../etc/passwd" error:&err] == nil);
        assert([ModpackUtils sanitizedRelativePath:@"/etc/passwd" error:&err] == nil);
        assert([ModpackUtils sanitizedRelativePath:@"mods\\\\evil.jar" error:&err] == nil);
        assert([ModpackUtils sanitizedRelativePath:@"mods/a:b.jar" error:&err] == nil);
        assert([ModpackUtils sanitizedRelativePath:@"mods/../evil.jar" error:&err] == nil);
        assert([ModpackUtils sanitizedRelativePath:@"./mods/good.jar" error:&err] != nil);
        assert([[ModpackUtils sanitizedRelativePath:@"./mods/good.jar" error:&err] isEqualToString:@"mods/good.jar"]);
        assert(![ModpackUtils isSafeSingleFileName:@"../evil.jar"]);
        assert(![ModpackUtils isSafeSingleFileName:@"sub/evil.jar"]);
        assert([ModpackUtils isSafeSingleFileName:@"good-1.0.jar"]);

        // Disk symlink escape test
        NSString *outsideDir = [root stringByAppendingPathComponent:@"outside_secret"];
        [fm createDirectoryAtPath:outsideDir withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *symlinkInst = [root stringByAppendingPathComponent:@"symlink_inst"];
        [fm createDirectoryAtPath:symlinkInst withIntermediateDirectories:YES attributes:nil error:nil];
        assert([fm createSymbolicLinkAtPath:[symlinkInst stringByAppendingPathComponent:@"config"]
                        withDestinationPath:outsideDir error:nil]);
        err = nil;
        assert([ModpackUtils safeDestinationPathForRelativePath:@"config/pwn.cfg" underRoot:symlinkInst error:&err] == nil);
        assert(err != nil);

        // Symlink inside ZIP overrides rejected
        UZKArchive *symZip = [[UZKArchive alloc] initWithPath:[root stringByAppendingPathComponent:@"override_symlink.zip"] error:&err];
        assert(symZip != nil);
        NSString *symOut = [root stringByAppendingPathComponent:@"sym_out"];
        err = nil;
        assert(![ModpackUtils archive:symZip extractDirectory:@"overrides" toPath:symOut maxTotalBytes:1024*1024 extractedCount:NULL error:&err]);
        assert(err != nil);

        // Encrypted override rejected
        UZKArchive *encZip = [[UZKArchive alloc] initWithPath:[root stringByAppendingPathComponent:@"override_encrypted.zip"] error:&err];
        assert(encZip != nil);
        err = nil;
        assert(![ModpackUtils archive:encZip extractDirectory:@"overrides" toPath:symOut maxTotalBytes:1024*1024 extractedCount:NULL error:&err]);
        assert(err != nil);

        // Streaming zip-bomb size cap preserves existing file untouched
        NSString *capOut = [root stringByAppendingPathComponent:@"cap_out"];
        [fm createDirectoryAtPath:capOut withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *existingBig = [capOut stringByAppendingPathComponent:@"big.bin"];
        [@"ORIGINAL_GOOD" writeToFile:existingBig atomically:YES encoding:NSUTF8StringEncoding error:nil];
        UZKArchive *bigZip = [[UZKArchive alloc] initWithPath:[root stringByAppendingPathComponent:@"override_oversized.zip"] error:&err];
        err = nil;
        assert(![ModpackUtils archive:bigZip extractDirectory:@"overrides" toPath:capOut maxTotalBytes:16384 extractedCount:NULL error:&err]);
        assert(err != nil);
        assert([[NSString stringWithContentsOfFile:existingBig encoding:NSUTF8StringEncoding error:nil] isEqualToString:@"ORIGINAL_GOOD"]);

        puts("PASS A: ModpackUtils security, symlink escape, encryption, and streaming size cap.");

        /* ==============================================================
         * TEST GROUP B: ModpackAPI Source Routing, Query Preservation,
         *               Header Isolation, 5xx/HTML Failover, 429 Retry
         * ============================================================== */
        // Set registry mode to automatic (mirror first, then official).
        PocketJSourceRegistry.shared.mode = PJSourceModeAutomatic;
        __block NSInteger retryCount = 0;
        [gRecordedRequests removeAllObjects];
        gMockHandler = ^NSDictionary *(NSURLRequest *req, NSData *body) {
            NSString *host = req.URL.host.lowercaseString;
            // Mirror returns HTTP 200 HTML error page -> must NOT receive x-api-key and must fail over to official!
            if ([host isEqualToString:@"mod.mcimirror.top"]) {
                assert(req.allHTTPHeaderFields[@"x-api-key"] == nil);
                assert([req.URL.query containsString:@"gameId=432"]);
                return @{@"status": @200, @"body": @"<html>502 Bad Gateway</html>"};
            }
            // Official gets x-api-key, first returns 429 with Retry-After, second succeeds!
            if ([host isEqualToString:@"api.curseforge.com"]) {
                assert([req.allHTTPHeaderFields[@"x-api-key"] isEqualToString:@"TEST-KEY-ONLY"]);
                assert([req.URL.query containsString:@"gameId=432"]);
                retryCount++;
                if (retryCount == 1) {
                    return @{@"status": @429, @"headers": @{@"Retry-After": @"0.05"}, @"body": @"{}"};
                }
                return @{@"status": @200, @"body": @"{\\"data\\":[{\\"id\\":42,\\"name\\":\\"Pack\\",\\"summary\\":\\"Desc\\"}],\\"pagination\\":{\\"totalCount\\":1}}"};
            }
            return @{@"status": @404, @"body": @"{}"};
        };

        CurseForgeAPI *cfSearch = [CurseForgeAPI new];
        cfSearch.apiKeyOverride = @"TEST-KEY-ONLY";
        cfSearch.maxRetryAfterDelay = 0.05;
        cfSearch.urlSession = makeMockSession(nil);
        __block NSMutableArray *searchResults = nil;
        runOnWorker(^{
            searchResults = [cfSearch searchModWithFilters:@{@"name": @"Create"} previousPageResult:nil];
        });
        assert(searchResults.count == 1);
        assert([searchResults[0][@"id"] isEqualToString:@"42"]);
        assert(retryCount == 2);
        // Verify mirror was tried without x-api-key and official was tried with x-api-key.
        BOOL sawMirrorWithoutKey = NO, sawOfficialWithKey = NO;
        for (NSDictionary *rec in gRecordedRequests) {
            if ([rec[@"host"] isEqualToString:@"mod.mcimirror.top"]) {
                assert(rec[@"headers"][@"x-api-key"] == nil);
                sawMirrorWithoutKey = YES;
            }
            if ([rec[@"host"] isEqualToString:@"api.curseforge.com"]) {
                assert([rec[@"headers"][@"x-api-key"] isEqualToString:@"TEST-KEY-ONLY"]);
                sawOfficialWithKey = YES;
            }
        }
        assert(sawMirrorWithoutKey && sawOfficialWithKey);

        // Verify cross-host 302 redirect strips x-api-key & Authorization via ModpackAPI's delegate
        [gRecordedRequests removeAllObjects];
        gMockHandler = ^NSDictionary *(NSURLRequest *req, NSData *body) {
            if ([req.URL.host.lowercaseString isEqualToString:@"api.curseforge.com"]) {
                assert([req.allHTTPHeaderFields[@"x-api-key"] isEqualToString:@"SECRET-CF-KEY"]);
                return @{@"status": @302, @"headers": @{@"Location": @"https://cdn.other-host.example/redirected.json"}, @"body": @""};
            }
            if ([req.URL.host.lowercaseString isEqualToString:@"cdn.other-host.example"]) {
                assert(req.allHTTPHeaderFields[@"x-api-key"] == nil);
                assert(req.allHTTPHeaderFields[@"Authorization"] == nil);
                return @{@"status": @200, @"body": @"{\\"ok\\":true}"};
            }
            return @{@"status": @404, @"body": @"{}"};
        };
        PocketJSourceRegistry.shared.mode = PJSourceModeOfficial;
        Class redirectDelegateClass = NSClassFromString(@"PJModpackSessionDelegate");
        assert(redirectDelegateClass != nil);
        CurseForgeAPI *cfRedir = [CurseForgeAPI new];
        cfRedir.apiKeyOverride = @"SECRET-CF-KEY";
        cfRedir.urlSession = makeMockSession([redirectDelegateClass new]);
        __block id redirResult = nil;
        runOnWorker(^{
            redirResult = [cfRedir requestEndpoint:@"mods/123"
                                            method:@"GET"
                                              body:nil
                                            params:nil
                                           headers:@{@"x-api-key": @"SECRET-CF-KEY", @"Authorization": @"Bearer tok"}
                                  sourceIdentifier:@"curseforge"];
        });
        assert([redirResult isKindOfClass:NSDictionary.class] && [redirResult[@"ok"] boolValue]);

        puts("PASS B: ModpackAPI mirror routing, query preservation, x-api-key isolation, HTML-200 failover, 429 retry & cross-host redirect stripping.");

        /* ==============================================================
         * TEST GROUP C: ModrinthAPI S5 (Parsing, Candidates, SHA-512,
         *               Overrides Order, All-Cached, Nested, A07 Pinning)
         * ============================================================== */
        NSString *instA = [root stringByAppendingPathComponent:@"instA"];
        NSString *instB = [root stringByAppendingPathComponent:@"instB"];
        [fm createDirectoryAtPath:instA withIntermediateDirectories:YES attributes:nil error:nil];
        [fm createDirectoryAtPath:instB withIntermediateDirectories:YES attributes:nil error:nil];

        // Create launcher_profiles.json in BOTH instA and instB, then point global env to instB
        // to prove A07: installing into instA never mutates instB!
        NSMutableDictionary *profileA = [@{@"name": @"PackA", @"lastVersionId": @"latest-release", @"gameDir": @"."} mutableCopy];
        saveJSONToFile(@{@"profiles": @{@"PackA": profileA}, @"selectedProfile": @"PackA"},
                       [instA stringByAppendingPathComponent:@"launcher_profiles.json"]);
        NSMutableDictionary *profileB = [@{@"name": @"OtherB", @"lastVersionId": @"1.21.11", @"pocketjLoader": @"vanilla"} mutableCopy];
        saveJSONToFile(@{@"profiles": @{@"OtherB": profileB}, @"selectedProfile": @"OtherB"},
                       [instB stringByAppendingPathComponent:@"launcher_profiles.json"]);
        setenv("POCKETJ_GAME_DIR", instB.fileSystemRepresentation, 1);
        [PLProfiles updateCurrent];

        NSString *cacheDir = [root stringByAppendingPathComponent:@"shared_cache"];
        MockDownloader *mrDown = [[MockDownloader alloc] initWithTargetProfile:profileA gameRoot:instA];
        mrDown.downloadContentProvider = ^NSData *(NSString *url, NSString *toPath) {
            if ([toPath hasSuffix:@"sodium.jar"]) return [@"hello world" dataUsingEncoding:NSUTF8StringEncoding];
            if ([toPath hasSuffix:@"optional-zoom.jar"]) return [@"hello" dataUsingEncoding:NSUTF8StringEncoding];
            if ([toPath hasSuffix:@"shared.json"]) return [@"test" dataUsingEncoding:NSUTF8StringEncoding];
            if ([toPath hasSuffix:@".json"]) return [@"{\\"id\\":\\"fabric-loader-0.16.9-1.20.1\\"}" dataUsingEncoding:NSUTF8StringEncoding];
            return [NSData data];
        };

        ModrinthAPI *mr = [ModrinthAPI new];
        mr.cacheRootDirectory = cacheDir;
        [mr downloader:(id)mrDown
            submitDownloadTasksFromPackage:[root stringByAppendingPathComponent:@"modrinth_standard.mrpack"]
                                    toPath:instA];

        assert(mrDown.lastErrorMessage == nil);
        assert(mrDown.batchCompletionWasSetBeforeFirstTask == YES);
        assert(mrDown.finishPackageRegistrationCalled == YES);
        assert(mrDown.batchCompletionCallCount == 1);
        // 4 pack files (sodium + optional-zoom + config/a/shared.json + config/b/shared.json; server-only skipped) + 1 fabric json = 5 tasks
        assert(mrDown.submittedTasks.count == 5);

        NSDictionary *sodiumTask = mrDown.submittedTasks[0];
        assert([sodiumTask[@"altName"] isEqualToString:@"mods/sodium.jar"]);
        assert([sodiumTask[@"candidates"] count] == 2); // filtered bad/ftp/duplicate URLs!
        assert([sodiumTask[@"candidates"][0] isEqualToString:@"https://cdn.modrinth.com/data/AANobbMI/versions/1/sodium.jar"]);
        assert([sodiumTask[@"candidates"][1] isEqualToString:@"https://mirror.example.org/sodium.jar"]);
        assert([sodiumTask[@"sha"] isEqualToString:@"2aae6c35c94fcfb415dbe95f408b9ce91ee846ed"]);
        assert([sodiumTask[@"sha512"] length] == 128);

        // Two same-filename files in different subdirs received distinct altNames!
        assert([mrDown.submittedTasks[2][@"altName"] isEqualToString:@"config/a/shared.json"]);
        assert([mrDown.submittedTasks[3][@"altName"] isEqualToString:@"config/b/shared.json"]);

        // Fabric JSON went to pinned instA gameRoot, NOT global instB!
        NSDictionary *fabricTask = mrDown.submittedTasks[4];
        assert([fabricTask[@"toPath"] hasPrefix:instA]);
        assert(![fabricTask[@"toPath"] hasPrefix:instB]);

        // client-overrides took precedence over overrides, and __MACOSX/.DS_Store were ignored!
        NSString *commonCfg = [NSString stringWithContentsOfFile:[instA stringByAppendingPathComponent:@"config/common.cfg"]
                                                        encoding:NSUTF8StringEncoding error:nil];
        assert([commonCfg isEqualToString:@"from=client-overrides\\n"]);
        assert([fm fileExistsAtPath:[instA stringByAppendingPathComponent:@"options.txt"]]);
        assert([fm fileExistsAtPath:[instA stringByAppendingPathComponent:@"client-only.txt"]]);
        assert(![fm fileExistsAtPath:[instA stringByAppendingPathComponent:@".DS_Store"]]);

        // The provider stages A in memory; neither disk profile is committed before the coordinator.
        assert([profileA[@"pocketjLoader"] isEqualToString:@"fabric"]);
        assert([profileA[@"pocketjLoaderVersion"] isEqualToString:@"0.16.9"]);
        assert([profileA[@"lastVersionId"] isEqualToString:@"fabric-loader-0.16.9-1.20.1"]);
        NSDictionary *diskA = parseJSONFromFile([instA stringByAppendingPathComponent:@"launcher_profiles.json"]);
        assert(!diskA[@"profiles"][@"PackA"][@"pocketjLoader"]);
        assert([diskA[@"profiles"][@"PackA"][@"lastVersionId"] isEqualToString:@"latest-release"]);
        NSDictionary *diskB = parseJSONFromFile([instB stringByAppendingPathComponent:@"launcher_profiles.json"]);
        assert([diskB[@"profiles"][@"OtherB"][@"lastVersionId"] isEqualToString:@"1.21.11"]);
        assert([diskB[@"profiles"][@"OtherB"][@"pocketjLoader"] isEqualToString:@"vanilla"]);

        // Reinstall same Modrinth pack into a brand-new instA2 -> ALL 4 mod files hit shared cache!
        // Only fabric JSON (1 task) is submitted; all 4 mod files materialize from cache + overrides still apply!
        NSString *instA2 = [root stringByAppendingPathComponent:@"instA2"];
        [fm createDirectoryAtPath:instA2 withIntermediateDirectories:YES attributes:nil error:nil];
        NSMutableDictionary *profileA2 = [@{@"name": @"PackA2"} mutableCopy];
        MockDownloader *mrCachedDown = [[MockDownloader alloc] initWithTargetProfile:profileA2 gameRoot:instA2];
        [mr downloader:(id)mrCachedDown
            submitDownloadTasksFromPackage:[root stringByAppendingPathComponent:@"modrinth_standard.mrpack"]
                                    toPath:instA2];
        assert(mrCachedDown.lastErrorMessage == nil);
        assert(mrCachedDown.submittedTasks.count == 1); // Only Fabric JSON; all 4 pack files came from cache!
        assert([fm fileExistsAtPath:[instA2 stringByAppendingPathComponent:@"mods/sodium.jar"]]);
        assert([fm fileExistsAtPath:[instA2 stringByAppendingPathComponent:@"config/a/shared.json"]]);
        assert([fm fileExistsAtPath:[instA2 stringByAppendingPathComponent:@"config/b/shared.json"]]);
        assert([[NSString stringWithContentsOfFile:[instA2 stringByAppendingPathComponent:@"config/common.cfg"]
                                          encoding:NSUTF8StringEncoding error:nil] isEqualToString:@"from=client-overrides\\n"]);

        // Nested multi-level wrapper + overrides-only (0 download tasks submitted!) -> overrides STILL execute!
        NSString *instNested = [root stringByAppendingPathComponent:@"instNested"];
        [fm createDirectoryAtPath:instNested withIntermediateDirectories:YES attributes:nil error:nil];
        NSMutableDictionary *profileNested = [@{@"name": @"NestedForge"} mutableCopy];
        MockDownloader *nestedDown = [[MockDownloader alloc] initWithTargetProfile:profileNested gameRoot:instNested];
        [mr downloader:(id)nestedDown
            submitDownloadTasksFromPackage:[root stringByAppendingPathComponent:@"modrinth_nested_overrides_only.mrpack"]
                                    toPath:instNested];
        assert(nestedDown.lastErrorMessage == nil);
        assert(nestedDown.submittedTasks.count == 0);
        assert(nestedDown.finishPackageRegistrationCalled == YES);
        assert(nestedDown.batchCompletionCallCount == 1);
        assert([[NSString stringWithContentsOfFile:[instNested stringByAppendingPathComponent:@"config/nested.toml"]
                                          encoding:NSUTF8StringEncoding error:nil] isEqualToString:@"ok = client\\n"]);
        assert([profileNested[@"pocketjLoader"] isEqualToString:@"forge"]);
        assert([profileNested[@"pocketjLoaderVersion"] isEqualToString:@"47.4.20"]);
        assert([profileNested[@"pocketjLoaderInstallPending"] boolValue] == YES);

        // Unsupported formatVersion & path traversal rejected cleanly
        MockDownloader *badFmtDown = [[MockDownloader alloc] initWithTargetProfile:[NSMutableDictionary dictionary] gameRoot:instNested];
        [mr downloader:(id)badFmtDown
            submitDownloadTasksFromPackage:[root stringByAppendingPathComponent:@"modrinth_bad_format.mrpack"]
                                    toPath:instNested];
        assert([badFmtDown.lastErrorMessage containsString:@"formatVersion"]);
        assert(badFmtDown.finishPackageRegistrationCalled == NO);

        MockDownloader *travDown = [[MockDownloader alloc] initWithTargetProfile:[NSMutableDictionary dictionary] gameRoot:instNested];
        [mr downloader:(id)travDown
            submitDownloadTasksFromPackage:[root stringByAppendingPathComponent:@"modrinth_traversal.mrpack"]
                                    toPath:instNested];
        assert(travDown.lastErrorMessage != nil);
        assert(travDown.finishPackageRegistrationCalled == NO);
        assert(travDown.submittedTasks.count == 0);

        puts("PASS C: ModrinthAPI S5 parsing, candidates, SHA-512, cache reuse, nested overrides-only & A07 pinning.");

        /* ==============================================================
         * TEST GROUP D: CurseForgeAPI S6 (7-Stage Resolution, ClassId
         *               Routing, Modrinth SHA-1 Fallback, Manual Imports,
         *               Wrong-Version Rejection, Cache Re-Run Closure)
         * ============================================================== */
        // Pre-populate Stage 1 cache with file 5001 ("cached-mod-bytes")
        NSString *cfCache = [root stringByAppendingPathComponent:@"cf_cache"];
        NSString *seedFile = [root stringByAppendingPathComponent:@"seed_5001.jar"];
        [@"cached-mod-bytes" writeToFile:seedFile atomically:YES encoding:NSUTF8StringEncoding error:nil];
        NSString *sha5001 = [ModpackUtils sha1ForFileAtPath:seedFile];
        assert(sha5001.length == 40);
        assert([ModpackUtils storeVerifiedFileAtPath:seedFile sha1:sha5001 sha512:nil md5:nil cacheRoot:cfCache]);

        // Prepare known bytes & SHA-1 for file 5004 (Modrinth cross-platform match) and 5005 (manual import)
        NSString *tmp5004 = [root stringByAppendingPathComponent:@"tmp_5004.jar"];
        [@"cross-platform-jar-5004" writeToFile:tmp5004 atomically:YES encoding:NSUTF8StringEncoding error:nil];
        NSString *sha5004 = [ModpackUtils sha1ForFileAtPath:tmp5004];
        NSString *sha512_5004 = [ModpackUtils sha512ForFileAtPath:tmp5004];

        NSString *manualGoodFile = [root stringByAppendingPathComponent:@"user_downloads/restricted-5005.jar"];
        [fm createDirectoryAtPath:manualGoodFile.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        [@"restricted-mod-real-bytes-5005" writeToFile:manualGoodFile atomically:YES encoding:NSUTF8StringEncoding error:nil];
        NSString *sha5005 = [ModpackUtils sha1ForFileAtPath:manualGoodFile];

        NSString *manualWrongFile = [root stringByAppendingPathComponent:@"user_wrong/restricted-5005.jar"];
        [fm createDirectoryAtPath:manualWrongFile.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        [@"WRONG-VERSION-BYTES" writeToFile:manualWrongFile atomically:YES encoding:NSUTF8StringEncoding error:nil];

        PocketJSourceRegistry.shared.mode = PJSourceModeOfficial;
        gMockHandler = ^NSDictionary *(NSURLRequest *req, NSData *body) {
            NSString *path = req.URL.path;
            NSString *host = req.URL.host.lowercaseString;
            if ([host isEqualToString:@"api.curseforge.com"] && [path hasSuffix:@"/mods/files"]) {
                NSDictionary *payload = @{
                    @"data": @[
                        @{@"id": @5001, @"modId": @1001, @"fileName": @"cached.jar", @"fileLength": @16,
                          @"downloadUrl": [NSNull null], @"isAvailable": @NO,
                          @"hashes": @[@{@"algo": @1, @"value": sha5001}]},
                        @{@"id": @5002, @"modId": @1002, @"fileName": @"faithful.zip", @"fileLength": @9,
                          @"downloadUrl": @"https://edge.forgecdn.net/files/5002/faithful.zip", @"isAvailable": @YES,
                          @"hashes": @[@{@"algo": @1, @"value": @"a94a8fe5ccb19ba61c4c0873d391e987982fbbd3"}]},
                        @{@"id": @5003, @"modId": @1003, @"fileName": @"complementary.zip", @"fileLength": @10,
                          @"downloadUrl": [NSNull null], @"isAvailable": @YES,
                          @"hashes": @[@{@"algo": @1, @"value": @"a94a8fe5ccb19ba61c4c0873d391e987982fbbd3"}]},
                        @{@"id": @5004, @"modId": @1004, @"fileName": @"crossmod.jar", @"fileLength": @23,
                          @"downloadUrl": [NSNull null], @"isAvailable": @YES,
                          @"hashes": @[@{@"algo": @1, @"value": sha5004}]},
                        @{@"id": @5005, @"modId": @1005, @"fileName": @"restricted-5005.jar", @"fileLength": @30,
                          @"displayName": @"RestrictedMod 1.2.3",
                          @"downloadUrl": [NSNull null], @"isAvailable": @YES,
                          @"hashes": @[@{@"algo": @1, @"value": sha5005}]},
                        @{@"id": @5006, @"modId": @999999, @"fileName": @"wrongmod.jar", @"fileLength": @10,
                          @"downloadUrl": @"https://edge.forgecdn.net/files/5006/wrongmod.jar", @"isAvailable": @YES}
                        // 5007 intentionally omitted -> missing_metadata
                    ]
                };
                NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
                return @{@"status": @200, @"body": json};
            }
            if ([host isEqualToString:@"api.curseforge.com"] && [path hasSuffix:@"/mods"]) {
                NSDictionary *payload = @{
                    @"data": @[
                        @{@"id": @1001, @"classId": @6, @"name": @"CachedMod"},
                        @{@"id": @1002, @"classId": @12, @"name": @"FaithfulRP"},
                        @{@"id": @1003, @"classId": @6552, @"name": @"ComplementaryShaders"},
                        @{@"id": @1004, @"classId": @6, @"name": @"CrossMod"},
                        @{@"id": @1005, @"classId": @6, @"name": @"RestrictedMod", @"allowModDistribution": @NO,
                          @"links": @{@"websiteUrl": @"https://www.curseforge.com/minecraft/mc-mods/restricted-mod"},
                          @"logo": @{@"thumbnailUrl": @"https://media.forgecdn.net/icon.png"}},
                        @{@"id": @1006, @"classId": @6, @"name": @"MismatchMod"},
                        @{@"id": @1007, @"classId": @6, @"name": @"DeletedMod"}
                    ]
                };
                NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
                return @{@"status": @200, @"body": json};
            }
            assert(![path containsString:@"/mods/1005/files/5005/download-url"]);
            if ([host isEqualToString:@"api.curseforge.com"] && [path containsString:@"/mods/1003/files/5003/download-url"]) {
                return @{@"status": @200, @"body": @"{\\"data\\":\\"https://edge.forgecdn.net/files/5003/complementary.zip\\"}"};
            }
            if ([host isEqualToString:@"api.curseforge.com"] && [path containsString:@"/download-url"]) {
                return @{@"status": @403, @"body": @"{\\"error\\":\\"distribution disabled\\"}"};
            }
            if ([host isEqualToString:@"api.modrinth.com"] && [path hasSuffix:@"/version_files"]) {
                NSDictionary *payload = @{
                    sha5004: @{
                        @"files": @[
                            @{@"url": @"https://cdn.modrinth.com/data/cross/1/crossmod.jar",
                              @"filename": @"crossmod.jar",
                              @"size": @23,
                              @"hashes": @{@"sha1": sha5004, @"sha512": sha512_5004}}
                        ]
                    }
                };
                NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
                return @{@"status": @200, @"body": json};
            }
            return @{@"status": @404, @"body": @"{}"};
        };

        NSString *cfInst = [root stringByAppendingPathComponent:@"cfInst"];
        [fm createDirectoryAtPath:cfInst withIntermediateDirectories:YES attributes:nil error:nil];
        NSMutableDictionary *cfProfile = [@{@"name": @"CFPack"} mutableCopy];
        saveJSONToFile(@{@"profiles": @{@"CFPack": cfProfile}, @"selectedProfile": @"CFPack"},
                       [cfInst stringByAppendingPathComponent:@"launcher_profiles.json"]);

        MockDownloader *cfDown = [[MockDownloader alloc] initWithTargetProfile:cfProfile gameRoot:cfInst];
        CurseForgeAPI *cf = [CurseForgeAPI new];
        cf.apiKeyOverride = @"TEST-CF-KEY";
        cf.cacheRootDirectory = cfCache;
        cf.maxRetryAfterDelay = 0.05;
        cf.urlSession = makeMockSession(nil);

        runOnWorker(^{
            [cf downloader:(id)cfDown
                submitDownloadTasksFromPackage:[root stringByAppendingPathComponent:@"curseforge_comprehensive.zip"]
                                        toPath:cfInst];
        });

        assert(cfDown.lastErrorMessage == nil);
        assert(cfDown.batchCompletionWasSetBeforeFirstTask == YES);
        assert(cfDown.finishPackageRegistrationCalled == YES);
        assert(cfDown.batchCompletionCallCount == 1);

        // Stage 1 hit: cached.jar materialized directly into mods/ without being queued!
        assert([fm fileExistsAtPath:[cfInst stringByAppendingPathComponent:@"mods/cached.jar"]]);

        // 3 files queued: 5002 (resourcepacks), 5003 (shaderpacks), 5004 (mods via Modrinth exact SHA-1)
        assert(cfDown.submittedTasks.count == 3);
        assert([cfDown.submittedTasks[0][@"altName"] isEqualToString:@"resourcepacks/faithful.zip"]);
        assert([cfDown.submittedTasks[1][@"altName"] isEqualToString:@"shaderpacks/complementary.zip"]);
        assert([cfDown.submittedTasks[2][@"altName"] isEqualToString:@"mods/crossmod.jar"]);
        assert([cfDown.submittedTasks[2][@"url"] isEqualToString:@"https://cdn.modrinth.com/data/cross/1/crossmod.jar"]);
        assert([cfDown.submittedTasks[2][@"sha512"] isEqualToString:sha512_5004]);

        // Overrides from nested PackWrap/overrides applied!
        assert([[NSString stringWithContentsOfFile:[cfInst stringByAppendingPathComponent:@"config/cf.cfg"]
                                          encoding:NSUTF8StringEncoding error:nil] isEqualToString:@"cf_override=1\\n"]);

        // Loader detected even when primary flag was omitted!
        assert([cfProfile[@"pocketjMinecraftVersion"] isEqualToString:@"1.20.1"]);
        assert([cfProfile[@"pocketjLoader"] isEqualToString:@"forge"]);
        assert([cfProfile[@"pocketjLoaderVersion"] isEqualToString:@"47.4.20"]);
        assert([cfProfile[@"pocketjLoaderInstallPending"] boolValue] == YES);

        // 3 structured manual imports: 5005 (distribution_restricted), 5006 (project_mismatch), 5007 (missing_metadata)
        NSArray<NSDictionary *> *manual = cfProfile[@"pocketjManualImports"];
        assert(manual.count == 3);
        assert([cfProfile[@"pocketjManualImportsCount"] unsignedIntegerValue] == 3);

        NSDictionary *entry5005 = nil, *entry5006 = nil, *entry5007 = nil;
        for (NSDictionary *m in manual) {
            if ([m[@"fileID"] integerValue] == 5005) entry5005 = m;
            if ([m[@"fileID"] integerValue] == 5006) entry5006 = m;
            if ([m[@"fileID"] integerValue] == 5007) entry5007 = m;
        }
        assert(entry5005 && [entry5005[@"reason"] isEqualToString:@"distribution_restricted"]);
        assert([entry5005[@"displayName"] isEqualToString:@"RestrictedMod"]);
        assert([entry5005[@"downloadPageUrl"] isEqualToString:@"https://www.curseforge.com/minecraft/mc-mods/restricted-mod/files/5005"]);
        assert([entry5005[@"targetPath"] isEqualToString:@"mods/restricted-5005.jar"]);
        assert(entry5006 && [entry5006[@"reason"] isEqualToString:@"project_mismatch"]);
        assert(entry5007 && [entry5007[@"reason"] isEqualToString:@"missing_metadata"]);

        // Stage 6/7: Wrong version file (same filename, wrong SHA-1) MUST be rejected!
        NSDictionary *wrongImport = [CurseForgeAPI matchAndImportLocalFiles:@[manualWrongFile]
                                                       againstManualImports:@[entry5005]
                                                            toGameDirectory:cfInst
                                                                  cacheRoot:cfCache];
        assert([wrongImport[@"imported"] count] == 0);
        assert([wrongImport[@"remaining"] count] == 1);
        assert([wrongImport[@"mismatched"] count] == 1);
        assert(![fm fileExistsAtPath:[cfInst stringByAppendingPathComponent:@"mods/restricted-5005.jar"]]);

        // Stage 6/7: Importing the folder containing the real SHA-1-matching file succeeds & caches it!
        NSDictionary *goodImport = [CurseForgeAPI matchAndImportLocalFiles:@[manualGoodFile.stringByDeletingLastPathComponent]
                                                      againstManualImports:@[entry5005]
                                                           toGameDirectory:cfInst
                                                                 cacheRoot:cfCache];
        assert([goodImport[@"imported"] count] == 1);
        assert([goodImport[@"remaining"] count] == 0);
        assert([fm fileExistsAtPath:[cfInst stringByAppendingPathComponent:@"mods/restricted-5005.jar"]]);

        // Re-installing into a fresh cfInst2 now resolves 5005 AUTOMATICALLY from Stage 1 verified cache!
        NSString *cfInst2 = [root stringByAppendingPathComponent:@"cfInst2"];
        [fm createDirectoryAtPath:cfInst2 withIntermediateDirectories:YES attributes:nil error:nil];
        NSArray *stillPending = nil;
        NSArray *resolvedFromCache = [CurseForgeAPI resolveCachedManualImports:@[entry5005]
                                                               toGameDirectory:cfInst2
                                                                     cacheRoot:cfCache
                                                                     remaining:&stillPending];
        assert(resolvedFromCache.count == 1);
        assert(stillPending.count == 0);
        assert([fm fileExistsAtPath:[cfInst2 stringByAppendingPathComponent:@"mods/restricted-5005.jar"]]);

        // CurseForge NeoForge overrides-only pack clears stale manualImports & applies overrides!
        NSString *cfNfInst = [root stringByAppendingPathComponent:@"cfNfInst"];
        [fm createDirectoryAtPath:cfNfInst withIntermediateDirectories:YES attributes:nil error:nil];
        NSMutableDictionary *cfNfProfile = [@{
            @"name": @"NFPack",
            @"pocketjManualImports": @[entry5005],
            @"pocketjManualImportsCount": @1
        } mutableCopy];
        MockDownloader *cfNfDown = [[MockDownloader alloc] initWithTargetProfile:cfNfProfile gameRoot:cfNfInst];
        runOnWorker(^{
            [cf downloader:(id)cfNfDown
                submitDownloadTasksFromPackage:[root stringByAppendingPathComponent:@"curseforge_neoforge_overrides_only.zip"]
                                        toPath:cfNfInst];
        });
        assert(cfNfDown.lastErrorMessage == nil);
        assert(cfNfDown.submittedTasks.count == 0);
        assert(cfNfDown.finishPackageRegistrationCalled == YES);
        assert(cfNfDown.batchCompletionCallCount == 1);
        assert([cfNfProfile[@"pocketjLoader"] isEqualToString:@"neoforge"]);
        assert([cfNfProfile[@"pocketjLoaderVersion"] isEqualToString:@"21.1.77"]);
        assert(cfNfProfile[@"pocketjManualImports"] == nil);
        assert(cfNfProfile[@"pocketjManualImportsCount"] == nil);
        assert([[NSString stringWithContentsOfFile:[cfNfInst stringByAppendingPathComponent:@"config/nf.toml"]
                                          encoding:NSUTF8StringEncoding error:nil] isEqualToString:@"nf=true\\n"]);

        // Unsafe overrides path in CurseForge manifest rejected cleanly
        MockDownloader *cfBadOvDown = [[MockDownloader alloc] initWithTargetProfile:[NSMutableDictionary dictionary] gameRoot:cfNfInst];
        runOnWorker(^{
            [cf downloader:(id)cfBadOvDown
                submitDownloadTasksFromPackage:[root stringByAppendingPathComponent:@"curseforge_bad_overrides.zip"]
                                        toPath:cfNfInst];
        });
        assert(cfBadOvDown.lastErrorMessage != nil);
        assert(cfBadOvDown.finishPackageRegistrationCalled == NO);

        puts("PASS D: CurseForgeAPI S6 7-stage resolution, classId routing, Modrinth SHA-1 fallback, manual import verification & cache reuse.");
        puts("PASS: All S5/S6 Modrinth and CurseForge provider tests passed.");
    }
    return 0;
}
`;

const testSource = join(build, 'modpack-providers-tests.m');
writeFileSync(testSource, harness.replaceAll('@@ROOT@@', build));

const stubDir = join(build, 'stubs');
mkdirSync(join(stubDir, 'UIKit'), { recursive: true });
writeFileSync(join(stubDir, 'UIKit/UIKit.h'), '#import <Foundation/Foundation.h>\ntypedef NSEdgeInsets UIEdgeInsets;\n@class UIViewController, UIButton, UIView, UIWindow;\n');
writeFileSync(join(stubDir, 'utils.h'), '#import <Foundation/Foundation.h>\nNSMutableDictionary *parseJSONFromFile(NSString *path);\nNSError *saveJSONToFile(NSDictionary *dict, NSString *path);\n');

const binary = join(build, 'modpack-providers-tests');
execFileSync('xcrun', [
    '--sdk', 'macosx', 'clang',
    '-fobjc-arc', '-fblocks', '-Wno-deprecated-declarations', '-Wno-incomplete-implementation',
    '-framework', 'Foundation', '-lz',
    '-I', stubDir,
    '-I', join(root, 'Natives'),
    '-I', join(root, 'Natives/external/UnzipKit'),
    join(root, 'Natives/PocketJEnvironment.c'),
    join(root, 'Natives/PocketJSourceRegistry.m'),
    join(root, 'Natives/PocketJInstanceVerifier.m'),
    join(root, 'Natives/PocketJSharedResources.m'),
    join(root, 'Natives/PocketJAddonService.m'),
    join(root, 'Natives/PocketJModStore.m'),
    join(root, 'Natives/PLProfiles.m'),
    join(root, 'Natives/installer/FabricUtils.m'),
    join(root, 'Natives/installer/modpack/ModpackUtils.m'),
    join(root, 'Natives/installer/modpack/ModpackAPI.m'),
    join(root, 'Natives/installer/modpack/ModrinthAPI.m'),
    join(root, 'Natives/installer/modpack/CurseForgeAPI.m'),
    testSource,
    '-o', binary
], { stdio: 'inherit' });

execFileSync(binary, { stdio: 'inherit' });
rmSync(build, { recursive: true, force: true });
