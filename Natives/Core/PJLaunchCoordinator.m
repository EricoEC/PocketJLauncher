#import "PJLaunchCoordinator.h"
#import "PJInstallerProduct.h"
#import "../MinecraftResourceUtils.h"

@implementation PJLaunchCoordinator
+ (BOOL)validIdentifier:(NSString *)name {
    return [name isKindOfClass:NSString.class] && name.length && ![name isEqual:@"."] &&
        ![name isEqual:@".."] && ![name containsString:@"/"] && ![name containsString:@"\\"] &&
        [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location == NSNotFound;
}

+ (NSString *)loaderJarForLibrary:(NSDictionary *)library {
    NSString *name = library[@"name"];
    if (![name isKindOfClass:NSString.class] ||
        (![name hasPrefix:@"net.fabricmc:fabric-loader:"] && ![name hasPrefix:@"org.quiltmc:quilt-loader:"])) return nil;
    NSArray *parts = [name componentsSeparatedByString:@":"];
    if (parts.count != 3 || ![self validIdentifier:parts[2]]) return nil;
    NSString *path = library[@"downloads"][@"artifact"][@"path"];
    if (!path) path = [NSString stringWithFormat:@"%@/%@/%@/%@-%@.jar",
        [parts[0] stringByReplacingOccurrencesOfString:@"." withString:@"/"], parts[1], parts[2], parts[1], parts[2]];
    if (![path isKindOfClass:NSString.class] || !path.length || path.isAbsolutePath ||
        [path.pathComponents containsObject:@".."] || [path containsString:@"\\"]) return nil;
    return [@"libraries" stringByAppendingPathComponent:path];
}

+ (NSString *)runtimeIssueForMetadata:(NSDictionary *)metadata root:(NSString *)root {
    NSFileManager *manager = NSFileManager.defaultManager;
    BOOL directory = NO;
    NSString *libraries = [root stringByAppendingPathComponent:@"libraries"];
    if (![manager fileExistsAtPath:libraries isDirectory:&directory] || !directory)
        return @"运行库目录不可用：libraries";
    NSString *assets = [root stringByAppendingPathComponent:@"assets"];
    if ([manager destinationOfSymbolicLinkAtPath:assets error:NULL] &&
        (![manager fileExistsAtPath:assets isDirectory:&directory] || !directory))
        return @"资源目录链接失效：assets";
    for (NSDictionary *library in metadata[@"libraries"]) {
        if ([library[@"skip"] boolValue] || !PJIsInstallerProduct(library)) continue;
        NSDictionary *artifact = library[@"downloads"][@"artifact"];
        NSString *relative = artifact[@"path"];
        if (relative.isAbsolutePath || [relative.pathComponents containsObject:@".."] || [relative containsString:@"\\"]) return @"加载器生成文件的路径无效";
        NSString *path = [[root stringByAppendingPathComponent:@"libraries"] stringByAppendingPathComponent:relative];
        NSDictionary *attrs = [manager attributesOfItemAtPath:path.stringByResolvingSymlinksInPath error:NULL];
        unsigned long long size = [artifact[@"size"] unsignedLongLongValue];
        if (![attrs.fileType isEqual:NSFileTypeRegular] || !attrs.fileSize || (size && attrs.fileSize != size))
            return [@"缺少加载器生成的文件：" stringByAppendingString:relative];
    }
    NSString *entry = metadata[@"mainClass"];
    BOOL fabric = [entry hasPrefix:@"net.fabricmc.loader."];
    BOOL quilt = [entry hasPrefix:@"org.quiltmc.loader."];
    if (!fabric && !quilt) return nil;
    NSString *prefix = fabric ? @"net.fabricmc:fabric-loader:" : @"org.quiltmc:quilt-loader:";
    for (NSDictionary *library in metadata[@"libraries"]) {
        if (![library[@"name"] hasPrefix:prefix]) continue;
        NSString *relative = [self loaderJarForLibrary:library];
        if (!relative) break;
        NSString *path = [root stringByAppendingPathComponent:relative];
        NSDictionary *attrs = [manager attributesOfItemAtPath:path.stringByResolvingSymlinksInPath error:NULL];
        if ([attrs.fileType isEqual:NSFileTypeRegular] && attrs.fileSize && [manager isReadableFileAtPath:path]) return nil;
        return [@"无法读取加载器：" stringByAppendingString:relative];
    }
    return @"版本清单缺少加载器入口依赖";
}

static id failure(NSError **error, NSString *path) {
    if (error) *error = [NSError errorWithDomain:@"PocketJ.LocalLaunch" code:1 userInfo:@{
        NSLocalizedDescriptionKey: path ?: @"Invalid version", NSFilePathErrorKey:path ?: @"" }];
    return nil;
}

+ (NSMutableDictionary *)resolveVersion:(NSString *)version root:(NSString *)root error:(NSError **)error {
    if (!root.length || ![self validIdentifier:version]) return failure(error, root);
    NSMutableSet *visited = [NSMutableSet set];
    NSMutableArray *chain = [NSMutableArray array];
    NSString *versions = [root stringByAppendingPathComponent:@"versions"];
    NSString *current = version;
    while (current) {
        if (![self validIdentifier:current] || visited.count >= 32 || [visited containsObject:current])
            return failure(error, versions);
        [visited addObject:current];
        NSString *path = [[versions stringByAppendingPathComponent:current]
            stringByAppendingPathComponent:[current stringByAppendingPathExtension:@"json"]];
        NSData *data = [NSData dataWithContentsOfFile:path options:0 error:error];
        if (!data) return nil;
        NSMutableDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:error];
        if (!json) return nil;
        if (![json isKindOfClass:NSDictionary.class] || ![json[@"id"] isEqual:current] ||
            (json[@"libraries"] && ![json[@"libraries"] isKindOfClass:NSArray.class]) ||
            (json[@"arguments"] && ![json[@"arguments"] isKindOfClass:NSDictionary.class]) ||
            (json[@"downloads"] && ![json[@"downloads"] isKindOfClass:NSDictionary.class]) ||
            (json[@"downloads"][@"client"] && ![json[@"downloads"][@"client"] isKindOfClass:NSDictionary.class]))
            return failure(error, path);
        for (NSDictionary *lib in json[@"libraries"]) {
            if (![lib isKindOfClass:NSDictionary.class] || ![lib[@"name"] isKindOfClass:NSString.class] ||
                [lib[@"name"] componentsSeparatedByString:@":"].count < 3 ||
                (lib[@"downloads"] && ![lib[@"downloads"] isKindOfClass:NSDictionary.class]) ||
                (lib[@"downloads"][@"artifact"] && ![lib[@"downloads"][@"artifact"] isKindOfClass:NSDictionary.class]))
                return failure(error, path);
        }
        [chain addObject:json];
        current = json[@"inheritsFrom"];
    }
    NSMutableDictionary *result = chain.lastObject;
    if (!result || !result[@"libraries"]) return failure(error, versions);
    NSString *baseID = result[@"id"];
    for (NSInteger i = (NSInteger)chain.count - 2; i >= 0; i--)
        [MinecraftResourceUtils processVersion:chain[i] inheritsFrom:result];
    if (![result[@"mainClass"] isKindOfClass:NSString.class] || ![result[@"mainClass"] length])
        return failure(error, versions);
    // Existing installations may use the child's jar or a shared parent jar.
    NSString *jarID = [chain.firstObject objectForKey:@"jar"];
    NSArray *choices = jarID ? @[jarID] : @[version, baseID];
    for (NSString *choice in choices) {
        if (![self validIdentifier:choice]) return failure(error, versions);
        NSString *jar = [[versions stringByAppendingPathComponent:choice]
            stringByAppendingPathComponent:[choice stringByAppendingPathExtension:@"jar"]];
        NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:jar error:NULL];
        if (![attrs.fileType isEqual:NSFileTypeRegular] || !attrs.fileSize) continue;
        result[@"pocketjClientID"] = choice;
        [MinecraftResourceUtils tweakVersionJson:result];
        return result;
    }
    return failure(error, [versions stringByAppendingPathComponent:[version stringByAppendingPathComponent:[version stringByAppendingPathExtension:@"jar"]]]);
}
@end
