#include "PocketJEnvironment.h"
#import "PocketJInstanceLayout.h"

@implementation PocketJInstanceLayout

+ (NSString *)instanceRootForName:(NSString *)name {
    NSString *home = @(PocketJGetEnv("POCKETJ_HOME"));
    if (!home.length) return nil;
    NSString *instances = [home stringByAppendingPathComponent:@"instances"];
    return [instances stringByAppendingPathComponent:name ?: @""];
}

+ (NSString *)gameDirectoryInInstance:(NSString *)instancePath
                              profile:(NSDictionary *)profile {
    NSString *relative = [profile[@"gameDir"] isKindOfClass:NSString.class] ? profile[@"gameDir"] : @"";
    if (!relative.length || [relative isEqualToString:@"."]) relative = @"minecraft";
    if ([relative hasPrefix:@"/"] || [relative containsString:@".."]) relative = @"minecraft";
    return [instancePath stringByAppendingPathComponent:relative];
}

+ (NSString *)componentIdentifierForLoader:(NSString *)loader {
    NSDictionary *uids = @{
        @"fabric": @"net.fabricmc.fabric-loader",
        @"quilt": @"org.quiltmc.quilt-loader",
        @"forge": @"net.minecraftforge",
        @"neoforge": @"net.neoforged",
    };
    return uids[loader.lowercaseString ?: @""] ?: @"";
}

+ (BOOL)writeMetadataInInstance:(NSString *)instancePath
                            name:(NSString *)name
                minecraftVersion:(NSString *)minecraftVersion
                         loader:(NSString *)loader
                  loaderVersion:(NSString *)loaderVersion
                          error:(NSError **)error {
    if (!instancePath.length) {
        if (error) *error = [NSError errorWithDomain:@"PocketJ.Layout" code:1
            userInfo:@{NSLocalizedDescriptionKey: @"实例路径无效。"}];
        return NO;
    }
    NSFileManager *manager = NSFileManager.defaultManager;
    if (![manager createDirectoryAtPath:instancePath
            withIntermediateDirectories:YES attributes:nil error:error]) {
        return NO;
    }

    NSMutableArray *components = [NSMutableArray array];
    if (minecraftVersion.length) {
        [components addObject:@{@"uid": @"net.minecraft", @"version": minecraftVersion}];
    }
    NSString *component = [self componentIdentifierForLoader:loader];
    if (component.length && loaderVersion.length) {
        [components addObject:@{@"uid": component, @"version": loaderVersion}];
    }
    NSDictionary *pack = @{
        @"formatVersion": @1,
        @"components": components,
    };
    NSData *packData = [NSJSONSerialization dataWithJSONObject:pack
        options:NSJSONWritingPrettyPrinted error:error];
    if (!packData) return NO;
    NSString *packPath = [instancePath stringByAppendingPathComponent:@"mmc-pack.json"];
    if (![packData writeToFile:packPath options:NSDataWritingAtomic error:error]) {
        return NO;
    }

    // The Prism configuration file. The name has to stay on one line.
    NSString *safeName = [(name ?: instancePath.lastPathComponent)
        stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    NSString *configuration = [NSString stringWithFormat:
        @"[General]\nname=%@\nInstanceType=OneSix\n", safeName];
    NSString *configurationPath = [instancePath stringByAppendingPathComponent:@"instance.cfg"];
    if (![configuration writeToFile:configurationPath
                          atomically:YES encoding:NSUTF8StringEncoding error:error]) {
        return NO;
    }
    return YES;
}

+ (NSDictionary *)componentsInInstance:(NSString *)instancePath {
    NSString *packPath = [instancePath stringByAppendingPathComponent:@"mmc-pack.json"];
    NSData *data = [NSData dataWithContentsOfFile:packPath];
    if (!data.length) return @{};
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![parsed isKindOfClass:NSDictionary.class]) return @{};
    NSArray *components = [parsed[@"components"] isKindOfClass:NSArray.class]
        ? parsed[@"components"] : @[];
    NSString *minecraftVersion = @"";
    NSString *loader = @"vanilla";
    NSString *loaderVersion = @"";
    NSDictionary *uids = @{
        @"net.fabricmc.fabric-loader": @"fabric",
        @"org.quiltmc.quilt-loader": @"quilt",
        @"net.minecraftforge": @"forge",
        @"net.neoforged": @"neoforge",
    };
    for (NSDictionary *component in components) {
        if (![component isKindOfClass:NSDictionary.class]) continue;
        NSString *uid = [component[@"uid"] isKindOfClass:NSString.class] ? component[@"uid"] : @"";
        NSString *version = [component[@"version"] isKindOfClass:NSString.class] ? component[@"version"] : @"";
        if (!uid.length || !version.length) continue;
        if ([uid isEqualToString:@"net.minecraft"] || [uid isEqualToString:@"minecraft"]) {
            minecraftVersion = version;
            continue;
        }
        NSString *kind = uids[uid];
        if (kind) {
            loader = kind;
            loaderVersion = version;
        }
    }
    return @{
        @"minecraftVersion": minecraftVersion,
        @"loader": loader,
        @"loaderVersion": loaderVersion,
    };
}

@end
