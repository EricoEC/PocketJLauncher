#import "FabricUtils.h"
#import "PocketJSourceRegistry.h"
#import "PocketJPreferenceAccess.h"

@implementation FabricUtils

+ (NSDictionary *)endpoints {
    return @{
        @"Fabric": @{
            @"game": @"https://meta.fabricmc.net/v2/versions/game",
            @"loader": @"https://meta.fabricmc.net/v2/versions/loader",
            @"icon": @"https://avatars.githubusercontent.com/u/21025855?s=64",
            @"json": @"https://meta.fabricmc.net/v2/versions/loader/%@/%@/profile/json"
        },
        @"Quilt": @{
            @"game": @"https://meta.quiltmc.org/v3/versions/game",
            @"loader": @"https://meta.quiltmc.org/v3/versions/loader",
            @"icon": @"https://raw.githubusercontent.com/QuiltMC/art/master/brand/64png/quilt_logo_transparent.png",
            @"json": @"https://meta.quiltmc.org/v3/versions/loader/%@/%@/profile/json"
        }
    };
}

+ (BOOL)isLoaderVersion:(id)value {
    if (![value isKindOfClass:NSString.class] || ![value length]) return NO;
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._+-"];
    return ![value isEqual:@"."] && ![value isEqual:@".."] &&
        [value rangeOfCharacterFromSet:allowed.invertedSet].location == NSNotFound;
}

// NeoForge 21.0.x targets 1.21; 26.1.0.x targets 26.1, not 26.1.1.
+ (NSString *)neoForgePrefixForMinecraft:(NSString *)version {
    NSArray *parts = [version componentsSeparatedByString:@"."];
    if (parts.count < 2 || parts.count > 3) return nil;
    NSString *patch = parts.count == 3 ? parts[2] : @"0";
    if ([parts.firstObject isEqual:@"1"]) {
        return [NSString stringWithFormat:@"%@.%@.", parts[1], patch];
    }
    return [NSString stringWithFormat:@"%@.%@.%@.", parts[0], parts[1], patch];
}

+ (NSArray<NSString *> *)versionsFromMavenMetadata:(NSData *)data
                                             loader:(NSString *)loader
                                   minecraftVersion:(NSString *)minecraftVersion {
    BOOL forge = [loader isEqual:@"forge"];
    NSArray *mc = [minecraftVersion componentsSeparatedByString:@"-"];
    NSString *prefix = forge ? [minecraftVersion stringByAppendingString:@"-"]
        : [self neoForgePrefixForMinecraft:mc.firstObject];
    if (!prefix.length) return @[];
    NSString *qualifier = mc.count > 1 ? [minecraftVersion substringFromIndex:[mc.firstObject length] + 1] : nil;
    NSString *xml = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
    NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:@"<version>([^<]+)</version>" options:0 error:nil];
    NSMutableOrderedSet<NSString *> *result = [NSMutableOrderedSet orderedSet];
    for (NSTextCheckingResult *match in [regex matchesInString:xml options:0 range:NSMakeRange(0, xml.length)]) {
        NSString *value = [[xml substringWithRange:[match rangeAtIndex:1]]
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (![value hasPrefix:prefix]) continue;
        NSString *lower = value.lowercaseString;
        if ([lower containsString:@"mdk"] || [lower containsString:@"javadoc"] ||
            [lower containsString:@"sources"] || [lower containsString:@"installer"]) continue;
        if (forge) {
            value = [value substringFromIndex:prefix.length];
        } else {
            // Preview builds carry the MC qualifier as Maven build metadata.
            NSArray *build = [value componentsSeparatedByString:@"+"];
            if (qualifier ? ![build.lastObject isEqual:qualifier] : build.count > 1) continue;
        }
        if ([self isLoaderVersion:value]) [result addObject:value];
    }
    return result.reverseObjectEnumerator.allObjects;
}

+ (NSArray<NSString *> *)versionsFromLoaderJSON:(id)json {
    if (![json isKindOfClass:NSArray.class]) return nil;
    NSMutableOrderedSet<NSString *> *versions = [NSMutableOrderedSet orderedSet];
    for (id entry in json) {
        if (![entry isKindOfClass:NSDictionary.class]) continue;
        id info = entry[@"loader"];
        if (![info isKindOfClass:NSDictionary.class]) continue;
        id value = info[@"version"];
        if ([self isLoaderVersion:value]) [versions addObject:value];
    }
    return versions.array;
}

+ (void)fetchLoaderVersionsFor:(NSString *)loader
              minecraftVersion:(NSString *)minecraftVersion
                    completion:(void (^)(NSArray<NSString *> *, NSError *))completion {
    if ([minecraftVersion isEqual:@"latest-release"] || [minecraftVersion isEqual:@"latest-snapshot"]) {
        minecraftVersion = getPrefObject([minecraftVersion isEqual:@"latest-release"]
            ? @"internal.latest_version.release" : @"internal.latest_version.snapshot");
    }
    NSString *vendor = [loader isEqual:@"fabric"] ? @"Fabric" : [loader isEqual:@"quilt"] ? @"Quilt" : nil;
    NSString *url = nil;
    if ([self isLoaderVersion:minecraftVersion]) {
        if (vendor) {
            url = [NSString stringWithFormat:@"%@/%@", self.endpoints[vendor][@"loader"], minecraftVersion];
        } else if ([loader isEqual:@"forge"]) {
            url = @"https://maven.minecraftforge.net/net/minecraftforge/forge/maven-metadata.xml";
        } else if ([loader isEqual:@"neoforge"]) {
            url = @"https://maven.neoforged.net/releases/net/neoforged/neoforge/maven-metadata.xml";
        }
    }
    if (!url) {
        completion(@[], [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorBadURL userInfo:nil]);
        return;
    }
    NSURL *official = [NSURL URLWithString:url];
    NSArray *urls = [loader isEqual:@"neoforge"]
        ? [PocketJSourceRegistry.shared candidateURLsForURL:official identifier:@"minecraft-neoforge"]
        : @[official];
    if (![loader isEqual:@"neoforge"]) {
        [self fetchFromURLs:urls loader:loader minecraftVersion:minecraftVersion json:vendor != nil completion:completion];
        return;
    }
    // Coalesce the editor and variant picker. A strict-official request must
    // never inherit a mirror result. Cache only positive compatible lists.
    static NSMutableDictionary *pending;
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ pending = [NSMutableDictionary new]; cache = [NSCache new]; cache.countLimit = 48; });
    NSString *key = [NSString stringWithFormat:@"%@:%ld:%@", minecraftVersion,
        (long)PocketJSourceRegistry.shared.mode, urls];
    NSDictionary *hit;
    @synchronized (pending) {
        hit = [cache objectForKey:key];
        if (!hit || [hit[@"expires"] timeIntervalSinceNow] <= 0) {
            if (pending[key]) { [pending[key] addObject:[completion copy]]; return; }
            pending[key] = [NSMutableArray arrayWithObject:[completion copy]];
            hit = nil;
        }
    }
    if (hit) { completion(hit[@"versions"], nil); return; }
    [self fetchFromURLs:urls loader:loader minecraftVersion:minecraftVersion json:NO completion:^(NSArray *versions, NSError *error) {
        NSArray *callbacks;
        @synchronized (pending) {
            if (versions.count && !error) [cache setObject:@{@"versions":versions, @"expires":[NSDate dateWithTimeIntervalSinceNow:600]} forKey:key];
            callbacks = pending[key];
            [pending removeObjectForKey:key];
        }
        for (void (^callback)(NSArray *, NSError *) in callbacks) callback(versions,error);
    }];
}

+ (void)fetchFromURLs:(NSArray<NSURL *> *)urls loader:(NSString *)loader
     minecraftVersion:(NSString *)minecraftVersion json:(BOOL)isJSON
           completion:(void (^)(NSArray<NSString *> *, NSError *))completion {
    if (!urls.count) {
        completion(@[], [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorResourceUnavailable userInfo:nil]);
        return;
    }
    NSURLRequest *request = [NSURLRequest requestWithURL:urls.firstObject
        cachePolicy:NSURLRequestUseProtocolCachePolicy timeoutInterval:urls.count > 1 ? 4 : 15];
    [[[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class]
            ? [(NSHTTPURLResponse *)response statusCode] : 0;
        // Fabric/Quilt use 404 for a Minecraft version they do not support.
        if (isJSON && status == 404) { completion(@[], nil); return; }
        NSArray *versions = nil;
        if (!error && status == 200 && data.length) {
            if (isJSON) {
                id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                versions = [self versionsFromLoaderJSON:json];
            } else if ([data rangeOfData:[@"<versioning>" dataUsingEncoding:NSUTF8StringEncoding]
                                 options:0 range:NSMakeRange(0, data.length)].location != NSNotFound) {
                versions = [self versionsFromMavenMetadata:data loader:loader minecraftVersion:minecraftVersion];
            }
        }
        // A reachable mirror may still be behind the latest MC release.
        if (!versions.count && urls.count > 1) {
            [self fetchFromURLs:[urls subarrayWithRange:NSMakeRange(1, urls.count - 1)]
                         loader:loader minecraftVersion:minecraftVersion json:isJSON completion:completion];
            return;
        }
        completion(versions ?: @[], versions ? nil : error ?: [NSError errorWithDomain:NSURLErrorDomain
            code:status == 200 ? NSURLErrorCannotDecodeContentData : NSURLErrorBadServerResponse userInfo:nil]);
    }] resume];
}

@end
