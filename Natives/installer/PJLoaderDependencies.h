#import <Foundation/Foundation.h>

static inline NSDictionary *PJLoaderJSONDictionary(NSData *data) {
    id value = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    return [value isKindOfClass:NSDictionary.class] ? value : nil;
}

// Modern installers use the coordinate as their local Maven path and the
// artifact metadata for the download and checksum. Leave legacy entries,
// embedded artifacts and generated outputs to the installer.
static inline NSArray<NSDictionary *> *PJLoaderDependencyPlan(NSArray<NSDictionary *> *manifests, NSSet<NSString *> *embeddedFiles) {
    NSMutableDictionary<NSString *, NSDictionary *> *byPath = [NSMutableDictionary dictionary];
    NSCharacterSet *unsafe = [[NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._+-"] invertedSet];
    NSCharacterSet *notHex = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"] invertedSet];
    for (NSDictionary *manifest in manifests) {
        NSArray *libraries = manifest[@"libraries"];
        if (![libraries isKindOfClass:NSArray.class]) continue;
        for (id item in libraries) {
            if (![item isKindOfClass:NSDictionary.class]) continue;
            NSDictionary *library = item;
            NSDictionary *downloads = library[@"downloads"];
            if (![downloads isKindOfClass:NSDictionary.class]) continue;
            NSDictionary *artifact = downloads[@"artifact"];
            if (![artifact isKindOfClass:NSDictionary.class]) continue;
            NSString *rawURL = artifact[@"url"], *sha = artifact[@"sha1"], *name = library[@"name"];
            if (![rawURL isKindOfClass:NSString.class] || !rawURL.length ||
                ![sha isKindOfClass:NSString.class] || sha.length != 40 ||
                [sha rangeOfCharacterFromSet:notHex].location != NSNotFound ||
                ![name isKindOfClass:NSString.class]) continue;
            NSURL *url = [NSURL URLWithString:rawURL];
            if (![url.scheme.lowercaseString isEqual:@"https"] || !url.host.length || url.user || url.password) continue;
            NSArray *extensionParts = [name componentsSeparatedByString:@"@"];
            NSArray<NSString *> *parts = [extensionParts.firstObject componentsSeparatedByString:@":"];
            if (extensionParts.count > 2 || parts.count < 3 || parts.count > 4) continue;
            NSString *extension = extensionParts.count == 2 ? extensionParts.lastObject : @"jar";
            NSArray<NSString *> *group = [parts[0] componentsSeparatedByString:@"."];
            NSArray<NSString *> *segments = [[group arrayByAddingObjectsFromArray:[parts subarrayWithRange:NSMakeRange(1, parts.count - 1)]] arrayByAddingObject:extension];
            BOOL safe = YES;
            for (NSString *segment in segments) {
                if (!segment.length || [segment isEqual:@"."] || [segment isEqual:@".."] ||
                    [segment rangeOfCharacterFromSet:unsafe].location != NSNotFound) { safe = NO; break; }
            }
            if (!safe) continue;
            NSString *suffix = parts.count == 4 ? [@"-" stringByAppendingString:parts[3]] : @"";
            NSString *path = [NSString stringWithFormat:@"%@/%@/%@/%@-%@%@.%@",
                [group componentsJoinedByString:@"/"], parts[1], parts[2], parts[1], parts[2], suffix, extension];
            if (![path isEqual:artifact[@"path"]] || [embeddedFiles containsObject:[@"maven/" stringByAppendingString:path]]) continue;
            // Conflicting checksums at the same Maven path cannot both be satisfied.
            if (byPath[path] && ![byPath[path][@"sha1"] isEqual:sha.lowercaseString]) return nil;
            NSNumber *size = [artifact[@"size"] isKindOfClass:NSNumber.class] ? artifact[@"size"] : @0;
            if (byPath[path]) {
                long long previous = [byPath[path][@"size"] longLongValue];
                if (previous && size.longLongValue > 0 && previous != size.longLongValue) return nil;
                if (previous || size.longLongValue <= 0) continue;
            }
            NSMutableDictionary *entry = [@{@"name":name, @"path":path, @"url":url,
                @"sha1":sha.lowercaseString, @"size":@(MAX(0, size.longLongValue))} mutableCopy];
            if ([url.host.lowercaseString isEqual:@"libraries.minecraft.net"] &&
                [url.path isEqual:[@"/" stringByAppendingString:path]]) {
                // Maven Central is another upstream repository for published
                // artifacts such as Gson. Accept only the installer's exact hash.
                entry[@"alternate"] = [NSURL URLWithString:[@"https://repo.maven.apache.org/maven2/" stringByAppendingString:path]];
            }
            byPath[path] = entry;
        }
    }
    NSMutableArray *plan = [NSMutableArray arrayWithCapacity:byPath.count];
    for (NSString *path in [byPath.allKeys sortedArrayUsingSelector:@selector(compare:)]) [plan addObject:byPath[path]];
    return plan;
}

// NeoForge's unsanitized DOWNLOAD_MOJMAPS is byte-identical to the official
// client_mappings file. Forge --sanitize is a transformation, not a download.
static inline NSDictionary *PJLoaderMapping(NSDictionary *profile, NSDictionary *vanilla) {
    NSString *mc = profile[@"minecraft"];
    if (![mc isKindOfClass:NSString.class] || ![mc isEqual:vanilla[@"id"]] ||
        ![profile[@"processors"] isKindOfClass:NSArray.class] || ![profile[@"data"] isKindOfClass:NSDictionary.class]) return nil;
    id maps = profile[@"data"][@"MOJMAPS"];
    NSString *coord = [maps isKindOfClass:NSDictionary.class] ? maps[@"client"] : nil;
    if (![coord isKindOfClass:NSString.class] || ![coord hasPrefix:@"[net.minecraft:client:"] || ![coord hasSuffix:@":mappings@txt]"]) return nil;
    NSString *version = [coord componentsSeparatedByString:@":"][2];
    if (![version isEqual:mc] && ![version hasPrefix:[mc stringByAppendingString:@"-"]]) return nil;
    if ([version rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789.-_abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"] invertedSet]].location != NSNotFound) return nil;
    NSDictionary *asset = [vanilla[@"downloads"] isKindOfClass:NSDictionary.class] ? vanilla[@"downloads"][@"client_mappings"] : nil;
    if (![asset isKindOfClass:NSDictionary.class] || ![asset[@"sha1"] isKindOfClass:NSString.class] || [asset[@"sha1"] length] != 40 ||
        ![asset[@"url"] isKindOfClass:NSString.class] || ![asset[@"size"] isKindOfClass:NSNumber.class]) return nil;
    NSURL *url = [NSURL URLWithString:asset[@"url"]];
    if (![url.scheme isEqual:@"https"] || ![url.host isEqual:@"piston-data.mojang.com"] || url.user || url.password) return nil;
    for (id step in profile[@"processors"]) {
        if (![step isKindOfClass:NSDictionary.class] || ![step[@"args"] isEqual:@[@"--task",@"DOWNLOAD_MOJMAPS",@"--version",mc,@"--side",@"{SIDE}",@"--output",@"{MOJMAPS}"]]) continue;
        return @{@"name":coord, @"url":url, @"sha1":asset[@"sha1"], @"size":asset[@"size"],
                 @"path":[NSString stringWithFormat:@"net/minecraft/client/%1$@/client-%1$@-mappings.txt",version]};
    }
    return nil;
}
