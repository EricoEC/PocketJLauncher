#import "PJInstallerProduct.h"
#import "PJResourceAudit.h"
#import "PJLaunchCoordinator.h"
#import "../PocketJDownloadManager.h"

static BOOL PJValidDigest(NSString *digest, NSUInteger length) {
    static NSCharacterSet *invalid;
    static dispatch_once_t token;
    dispatch_once(&token, ^{ invalid = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"].invertedSet; });
    return [digest isKindOfClass:NSString.class] && digest.length == length &&
        [digest rangeOfCharacterFromSet:invalid].location == NSNotFound;
}

@implementation PJResourceAudit
+ (NSDictionary<NSString *, NSDictionary *> *)auditMetadata:(NSDictionary *)metadata root:(NSString *)root {
    NSMutableDictionary *issues = [NSMutableDictionary dictionary];
    BOOL (^check)(NSString *, NSDictionary *) = ^BOOL(NSString *relative, NSDictionary *item) {
        NSString *path = [root stringByAppendingPathComponent:relative];
        NSString *sha = item[@"sha1"], *sha256 = item[@"sha256"];
        if ((sha && !PJValidDigest(sha, 40)) ||
            (sha256 && !PJValidDigest(sha256, 64)) ||
            (item[@"size"] && ![item[@"size"] respondsToSelector:@selector(longLongValue)])) {
            issues[relative] = @{};
            return NO;
        }
        if (![PocketJDownloadManager verifyFileAtPath:path sha1:sha sha256:sha256
            sha512:nil expectedSize:[item[@"size"] longLongValue] verifier:nil]) {
            issues[relative] = (sha.length || sha256.length) ? item : @{};
            return NO;
        }
        return YES;
    };
    for (NSDictionary *lib in metadata[@"libraries"]) {
        if ([lib[@"skip"] boolValue]) continue;
        NSDictionary *item = lib[@"downloads"][@"artifact"];
        NSString *path = item[@"path"];
        if (![path isKindOfClass:NSString.class] || !path.length) {
            // Fabric/Quilt frequently declare only a Maven coordinate. Report a
            // missing entry jar, but never overwrite a custom jar without a hash.
            NSString *relative = [PJLaunchCoordinator loaderJarForLibrary:lib];
            if (relative && ![NSFileManager.defaultManager isReadableFileAtPath:
                    [root stringByAppendingPathComponent:relative]]) issues[relative] = @{};
            continue;
        }
        if (lib == [metadata[@"libraries"] lastObject] && [path hasPrefix:@"../versions/"]) path = [path substringFromIndex:3];
        else path = [@"libraries" stringByAppendingPathComponent:path];
        if ([path.pathComponents containsObject:@".."] || [path containsString:@"\\"]) { issues[path] = @{}; continue; }
        if (!check(path, item) && PJIsInstallerProduct(lib)) issues[path] = @{@"installerProduct": @YES};
    }
    NSDictionary *index = metadata[@"assetIndex"];
    if (![index isKindOfClass:NSDictionary.class] || ![PJLaunchCoordinator validIdentifier:index[@"id"]]) return issues;
    NSString *relative = [NSString stringWithFormat:@"assets/indexes/%@.json", index[@"id"]];
    if (!check(relative, index)) return issues;
    NSData *data = [NSData dataWithContentsOfFile:[root stringByAppendingPathComponent:relative]];
    NSDictionary *assets = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    if (![assets isKindOfClass:NSDictionary.class] || ![assets[@"objects"] isKindOfClass:NSDictionary.class]) { issues[relative] = @{}; return issues; }
    for (NSString *name in assets[@"objects"]) @autoreleasepool {
        if ([name hasSuffix:@"/minecraft.icns"]) continue;
        NSDictionary *object = assets[@"objects"][name];
        NSString *hash = [object isKindOfClass:NSDictionary.class] ? object[@"hash"] : nil;
        if (!PJValidDigest(hash, 40) || [name.pathComponents containsObject:@".."] || name.isAbsolutePath) {
            issues[relative] = @{}; continue;
        }
        NSString *suffix = [NSString stringWithFormat:@"%@/%@", [hash substringToIndex:2], hash];
        NSString *path = [assets[@"map_to_resources"] boolValue] ? [@"resources" stringByAppendingPathComponent:name] :
            [@"assets/objects" stringByAppendingPathComponent:suffix];
        check(path, @{@"sha1":hash, @"size":object[@"size"] ?: @0,
            @"url":[@"https://resources.download.minecraft.net/" stringByAppendingString:suffix]});
    }
    return issues;
}

@end
