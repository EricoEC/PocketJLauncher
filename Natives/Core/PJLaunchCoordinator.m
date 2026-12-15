#import "PJLaunchCoordinator.h"
#import "../MinecraftResourceUtils.h"

@implementation PJLaunchCoordinator
+ (BOOL)validIdentifier:(NSString *)name {
    return [name isKindOfClass:NSString.class] && name.length && ![name isEqual:@"."] &&
        ![name isEqual:@".."] && ![name containsString:@"/"] && ![name containsString:@"\\"] &&
        [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location == NSNotFound;
}

static id failure(NSError **error, NSString *path) {
    if (error) *error = [NSError errorWithDomain:@"PocketJ.LocalLaunch" code:1 userInfo:@{
        NSLocalizedDescriptionKey: path ?: @"Invalid version", NSFilePathErrorKey:path ?: @"" }];
    return nil;
}

+ (NSMutableDictionary *)resolveVersion:(NSString *)version root:(NSString *)root error:(NSError **)error {
    if (!root.length) return failure(error, root);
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
