#import "PJLoaderInstallCoordinator.h"
#import "PJLoaderDependencies.h"
#import <CommonCrypto/CommonDigest.h>

static BOOL component(id value) {
    return [value isKindOfClass:NSString.class] && [value length] && ![value isEqual:@"."] &&
        ![value isEqual:@".."] && ![value containsString:@"/"] && ![value containsString:@"\\"];
}
static BOOL validFile(NSString *path, NSDictionary *artifact) {
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    if (artifact[@"size"] && ![artifact[@"size"] isKindOfClass:NSNumber.class]) return NO;
    unsigned long long size = [artifact[@"size"] unsignedLongLongValue];
    if (![attrs.fileType isEqual:NSFileTypeRegular] || !attrs.fileSize || (size && size != attrs.fileSize)) return NO;
    NSString *sha = artifact[@"sha1"];
    if (!sha) return YES; // Legacy artifacts only have size information.
    if (![sha isKindOfClass:NSString.class] || sha.length != 40 || attrs.fileSize > UINT32_MAX) return NO;
    NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
    if (!data || data.length != attrs.fileSize) return NO;
    unsigned char digest[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString string];
    for (int i=0; i<CC_SHA1_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x",digest[i]];
    return [hex isEqual:sha.lowercaseString];
}

@implementation PJLoaderInstallCoordinator
+ (BOOL)handles:(NSString *)kind { return [kind isEqual:@"forge"] || [kind isEqual:@"neoforge"]; }
- (instancetype)initAt:(NSString *)root identity:(NSString *)identity profile:(NSDictionary *)profile repair:(BOOL)repair {
    if (!(self = [super init])) return nil;
    NSString *mc = profile[@"pocketjMinecraftVersion"], *kind = profile[@"pocketjLoader"], *build = profile[@"pocketjLoaderVersion"];
    if (!root.length || !identity.length || !component(mc) || !component(build) || ![self.class handles:kind]) return nil;
    _root = root.copy;
    NSString *prefix = [mc stringByAppendingString:@"-"];
    BOOL forge = [kind isEqual:@"forge"];
    NSString *shortBuild = forge && [build hasPrefix:prefix] ? [build substringFromIndex:prefix.length] : build;
    if (!component(shortBuild)) return nil;
    _versionID = forge ? [NSString stringWithFormat:@"%@-forge-%@",mc,shortBuild] : [@"neoforge-" stringByAppendingString:build];
    _job = @{@"identity":identity,@"pocketjMinecraftVersion":mc,@"pocketjLoader":kind,@"pocketjLoaderVersion":build,
             @"variant":profile[@"pocketjActiveVariant"] ?: @"",@"repair":@(repair),@"token":NSUUID.UUID.UUIDString};
    return self;
}
- (NSString *)path { return [_root stringByAppendingPathComponent:@".pocketj-loader-job.json"]; }
+ (instancetype)resumeAt:(NSString *)root identity:(NSString *)identity {
    NSDictionary *entry = PJLoaderJSONDictionary([NSData dataWithContentsOfFile:[root stringByAppendingPathComponent:@".pocketj-loader-job.json"]]);
    if (![entry[@"identity"] isEqual:identity] || !component(entry[@"token"]) ||
        ![[NSUUID alloc] initWithUUIDString:entry[@"token"]] || ![entry[@"repair"] isKindOfClass:NSNumber.class] ||
        ![entry[@"stage"] isKindOfClass:NSString.class]) return nil;
    PJLoaderInstallCoordinator *result = [[self alloc] initAt:root identity:identity profile:entry repair:[entry[@"repair"] boolValue]];
    if (result) result->_job = entry;
    return result;
}
- (BOOL)checkpoint:(NSString *)stage error:(NSError **)error {
    NSMutableDictionary *next = _job.mutableCopy;
    next[@"stage"] = stage;
    NSData *data = [NSJSONSerialization dataWithJSONObject:next options:0 error:error];
    if (![data writeToFile:self.path options:NSDataWritingAtomic error:error]) return NO;
    _job = next.copy;
    return YES;
}
- (void)clear {
    NSDictionary *stored = PJLoaderJSONDictionary([NSData dataWithContentsOfFile:self.path]);
    if ([stored[@"token"] isEqual:_job[@"token"]]) {
        [NSFileManager.defaultManager removeItemAtPath:self.path error:nil];
        if ([[NSUUID alloc] initWithUUIDString:_job[@"token"]]) {
            NSString *dir = [_root stringByAppendingPathComponent:[@".pocketj-forge-" stringByAppendingString:_job[@"token"]]];
            [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
        }
    }
}
- (BOOL)matchesManifest:(NSDictionary *)manifest {
    if (![manifest[@"id"] isEqual:_versionID] || ![manifest[@"inheritsFrom"] isEqual:_job[@"pocketjMinecraftVersion"]] ||
        ![manifest[@"mainClass"] isKindOfClass:NSString.class] || ![manifest[@"mainClass"] length] ||
        ![manifest[@"libraries"] isKindOfClass:NSArray.class]) return NO;
    BOOL forge = [_job[@"pocketjLoader"] isEqual:@"forge"];
    NSString *mc = _job[@"pocketjMinecraftVersion"], *build = _job[@"pocketjLoaderVersion"];
    if (forge && ![build hasPrefix:[mc stringByAppendingString:@"-"]]) build = [NSString stringWithFormat:@"%@-%@",mc,build];
    NSArray *args = [manifest[@"arguments"] isKindOfClass:NSDictionary.class] ? manifest[@"arguments"][@"game"] : nil;
    if ([args isKindOfClass:NSArray.class]) {
        NSUInteger index = [args indexOfObject:forge ? @"--fml.forgeVersion" : @"--fml.neoForgeVersion"];
        if (index != NSNotFound && index+1 < args.count && [args[index+1] isEqual:forge ? [build substringFromIndex:mc.length+1] : build]) return YES;
    }
    for (id lib in manifest[@"libraries"]) {
        if (![lib isKindOfClass:NSDictionary.class] || ![lib[@"name"] isKindOfClass:NSString.class]) continue;
        NSArray *parts = [lib[@"name"] componentsSeparatedByString:@":"];
        if (parts.count >= 3 && [parts[0] isEqual:(forge ? @"net.minecraftforge" : @"net.neoforged")] &&
            [parts[1] isEqual:(forge ? @"forge" : @"neoforge")] && [parts[2] isEqual:build]) return YES;
    }
    return NO;
}
- (NSString *)receiptPath {
    return [_root stringByAppendingPathComponent:[NSString stringWithFormat:@".pocketj-cache/loaders/%@.receipt.json",_versionID]];
}
- (BOOL)recordInstaller:(NSDictionary *)installer version:(NSDictionary *)version error:(NSError **)error {
    if (![self matchesManifest:version]) return NO;
    NSMutableDictionary *receipt = [@{@"manifest":version} mutableCopy];
    NSDictionary *data = installer[@"data"];
    if ([_job[@"pocketjLoader"] isEqual:@"neoforge"] && [data isKindOfClass:NSDictionary.class] &&
        [data[@"PATCHED"] isKindOfClass:NSDictionary.class]) {
        NSString *build = _job[@"pocketjLoaderVersion"];
        NSString *output = data[@"PATCHED"][@"client"];
        if ([output isEqual:[NSString stringWithFormat:@"[net.neoforged:minecraft-client-patched:%@]",build]])
            receipt[@"patchedLayout"] = @"minecraft-client-patched";
        else if ([output isEqual:[NSString stringWithFormat:@"[net.neoforged:neoforge:%@:client]",build]])
            receipt[@"patchedLayout"] = @"classifier";
        else if (output) return NO;
    }
    if ([data isKindOfClass:NSDictionary.class] && [data[@"PATCHED_SHA"] isKindOfClass:NSDictionary.class]) {
        NSString *quoted = data[@"PATCHED_SHA"][@"client"];
        if ([quoted isKindOfClass:NSString.class]) {
            NSString *hash = [quoted stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"'"]];
            if (hash.length == 40) receipt[@"sha1"] = hash.lowercaseString;
        }
    }
    if (![NSFileManager.defaultManager createDirectoryAtPath:self.receiptPath.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:error]) return NO;
    return [[NSJSONSerialization dataWithJSONObject:receipt options:0 error:error] writeToFile:self.receiptPath options:NSDataWritingAtomic error:error];
}
- (NSString *)invalidFile {
    NSString *mc = _job[@"pocketjMinecraftVersion"];
    NSString *base = [_root stringByAppendingPathComponent:[NSString stringWithFormat:@"versions/%1$@/%1$@",mc]];
    NSDictionary *vanilla = PJLoaderJSONDictionary([NSData dataWithContentsOfFile:[base stringByAppendingPathExtension:@"json"]]);
    if (![vanilla[@"downloads"] isKindOfClass:NSDictionary.class]) return base.lastPathComponent;
    NSDictionary *client = vanilla[@"downloads"][@"client"];
    if (![client isKindOfClass:NSDictionary.class]) return base.lastPathComponent;
    if (![vanilla[@"id"] isEqual:mc] || !client[@"sha1"] || !validFile([base stringByAppendingPathExtension:@"jar"],client)) return base.lastPathComponent;
    NSString *json = [_root stringByAppendingPathComponent:[NSString stringWithFormat:@"versions/%1$@/%1$@.json",_versionID]];
    NSDictionary *manifest = PJLoaderJSONDictionary([NSData dataWithContentsOfFile:json]);
    if (![self matchesManifest:manifest]) return json.lastPathComponent;
    NSDictionary *receipt = PJLoaderJSONDictionary([NSData dataWithContentsOfFile:self.receiptPath]);
    NSDictionary *expected = receipt[@"manifest"];
    if (expected) {
        if (![expected isKindOfClass:NSDictionary.class]) return json.lastPathComponent;
        for (NSString *key in @[@"libraries",@"mainClass",@"arguments",@"minecraftArguments"]) {
            if (expected[key] && ![manifest[key] isEqual:expected[key]]) return json.lastPathComponent;
        }
    }
    BOOL product = NO;
    for (id lib in manifest[@"libraries"]) {
        if (![lib isKindOfClass:NSDictionary.class]) return json.lastPathComponent;
        if (lib[@"downloads"] && ![lib[@"downloads"] isKindOfClass:NSDictionary.class]) return json.lastPathComponent;
        NSDictionary *artifact = lib[@"downloads"][@"artifact"];
        if (artifact && ![artifact isKindOfClass:NSDictionary.class]) return json.lastPathComponent;
        if (!artifact && !lib[@"downloads"]) continue; // Legacy, checked by the game downloader.
        NSString *rel = artifact[@"path"];
        if (![rel isKindOfClass:NSString.class] || !rel.length || rel.isAbsolutePath || [rel.pathComponents containsObject:@".."] || [rel containsString:@"\\"]) return json.lastPathComponent;
        if ([artifact[@"url"] isEqual:@""] && [rel hasSuffix:@"-client.jar"]) {
            if (receipt[@"sha1"] && ![receipt[@"sha1"] isEqual:artifact[@"sha1"]]) return rel;
            product = YES;
        }
        if (!validFile([[_root stringByAppendingPathComponent:@"libraries"] stringByAppendingPathComponent:rel],artifact)) return rel;
    }
    // LaunchWrapper-era Forge embeds a plain loader JAR, not a patched classifier.
    if (!product && [manifest[@"mainClass"] isEqual:@"net.minecraft.launchwrapper.Launch"]) {
        NSString *build = _job[@"pocketjLoaderVersion"];
        if (![build hasPrefix:[mc stringByAppendingString:@"-"]]) build = [NSString stringWithFormat:@"%@-%@",mc,build];
        NSString *plain = [NSString stringWithFormat:@"libraries/net/minecraftforge/forge/%1$@/forge-%1$@.jar",build];
        return validFile([_root stringByAppendingPathComponent:plain],@{}) ? nil : plain;
    }
    if (!product) {
        NSString *build = _job[@"pocketjLoaderVersion"];
        BOOL neo = [_job[@"pocketjLoader"] isEqual:@"neoforge"];
        if (!neo && ![build hasPrefix:[mc stringByAppendingString:@"-"]]) build = [NSString stringWithFormat:@"%@-%@",mc,build];
        NSString *jar = [NSString stringWithFormat:neo ? @"libraries/net/neoforged/neoforge/%1$@/neoforge-%1$@-client.jar" : @"libraries/net/minecraftforge/forge/%1$@/forge-%1$@-client.jar",build];
        if (neo) {
            NSString *modern = [NSString stringWithFormat:@"libraries/net/neoforged/minecraft-client-patched/%1$@/minecraft-client-patched-%1$@.jar",build];
            // Older receipts did not record PATCHED. Accept only the exact build.
            if ([receipt[@"patchedLayout"] isEqual:@"minecraft-client-patched"] ||
                (!receipt[@"patchedLayout"] && validFile([_root stringByAppendingPathComponent:modern],receipt ?: @{}))) jar = modern;
        }
        if (!validFile([_root stringByAppendingPathComponent:jar],receipt ?: @{})) return jar;
        if (neo && !receipt[@"sha1"]) {
            // NeoForge publishes no PATCHED_SHA. Reject unfinished ZIPs rather
            // than treating any nonempty partial output as an installed client.
            NSFileHandle *file = [NSFileHandle fileHandleForReadingAtPath:[_root stringByAppendingPathComponent:jar]];
            unsigned long long length = [file seekToEndOfFile];
            [file seekToFileOffset:length > 65557 ? length - 65557 : 0];
            NSData *tail = [file readDataOfLength:65557];
            [file closeFile];
            NSData *end = [NSData dataWithBytes:"PK\005\006" length:4];
            if (tail.length < 22 || [tail rangeOfData:end options:NSDataSearchBackwards range:NSMakeRange(0,tail.length-18)].location == NSNotFound) return jar;
        }
    }
    if (!receipt && [_versionID isEqual:@"1.21.11-forge-61.2.5"]) {
        NSString *jar = @"libraries/net/minecraftforge/forge/1.21.11-61.2.5/forge-1.21.11-61.2.5-client.jar";
        if (!product || !validFile([_root stringByAppendingPathComponent:jar],@{@"sha1":@"f2a31288eeb181a9004f90c8921fe76196e72bf1"})) return jar;
    }
    return nil;
}
// Forge writes its own launcher_profiles.json. Never let it rewrite PocketJ profiles.
- (NSString *)stagingDirectory:(NSError **)error {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dir = [_root stringByAppendingPathComponent:[@".pocketj-forge-" stringByAppendingString:_job[@"token"]]];
    if (![fm createDirectoryAtPath:dir withIntermediateDirectories:NO attributes:nil error:error]) return nil;
    for (NSString *key in @[@"versions",@"libraries"]) {
        NSString *target = [_root stringByAppendingPathComponent:key];
        if (![fm createDirectoryAtPath:target withIntermediateDirectories:YES attributes:nil error:error] ||
            ![fm createSymbolicLinkAtPath:[dir stringByAppendingPathComponent:key] withDestinationPath:target error:error]) return nil;
    }
    if (![@"{\"profiles\":{}}" writeToFile:[dir stringByAppendingPathComponent:@"launcher_profiles.json"] atomically:YES encoding:NSUTF8StringEncoding error:error]) return nil;
    return dir;
}
@end
