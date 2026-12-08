#include "PocketJEnvironment.h"
#import "PocketJSharedResources.h"

static NSString *const PocketJSharedLogName = @".pocketj-migration.log";

@implementation PocketJSharedResources

+ (NSString *)sharedRoot {
    NSString *home = @(PocketJGetEnv("POCKETJ_HOME"));
    if (!home.length) return nil;
    return [home stringByAppendingPathComponent:@"shared"];
}

+ (NSString *)sharedLibraryRoot {
    NSString *root = [self sharedRoot];
    return root.length ? [root stringByAppendingPathComponent:@"libraries"] : nil;
}

+ (NSString *)sharedAssetRoot {
    NSString *root = [self sharedRoot];
    return root.length ? [root stringByAppendingPathComponent:@"assets"] : nil;
}

+ (BOOL)instanceUsesSharedResources:(NSString *)instancePath {
    NSString *library = [self sharedLibraryRoot];
    if (!library.length || !instancePath.length) return NO;
    NSString *link = [instancePath stringByAppendingPathComponent:@"libraries"];
    NSString *destination = [NSFileManager.defaultManager destinationOfSymbolicLinkAtPath:link error:NULL];
    return destination.length > 0;
}

/// Move every file of `source` into `target`. Files that already exist in the
/// target are replaced, because the instance copy is the newer one.
+ (BOOL)mergeDirectory:(NSString *)source into:(NSString *)target error:(NSError **)error {
    NSFileManager *manager = NSFileManager.defaultManager;
    if (![manager createDirectoryAtPath:target
            withIntermediateDirectories:YES attributes:nil error:error]) {
        return NO;
    }
    NSDirectoryEnumerator *enumerator = [manager enumeratorAtPath:source];
    for (NSString *relative in enumerator) {
        NSString *from = [source stringByAppendingPathComponent:relative];
        NSString *to = [target stringByAppendingPathComponent:relative];
        NSDictionary *attributes = [manager attributesOfItemAtPath:from error:NULL];
        if (!attributes) continue;
        if (![attributes[NSFileType] isEqualToString:NSFileTypeRegular]) continue;
        [manager createDirectoryAtPath:[to stringByDeletingLastPathComponent]
            withIntermediateDirectories:YES attributes:nil error:NULL];
        if ([manager fileExistsAtPath:to]) {
            if (![manager removeItemAtPath:to error:error]) return NO;
        }
        if (![manager moveItemAtPath:from toPath:to error:error]) return NO;
    }
    return YES;
}

/// Replace a directory of the instance with a link to the shared copy.
+ (BOOL)linkInstance:(NSString *)instancePath
                  name:(NSString *)name
                 toRoot:(NSString *)root
                 error:(NSError **)error {
    NSFileManager *manager = NSFileManager.defaultManager;
    NSString *link = [instancePath stringByAppendingPathComponent:name];
    NSString *temporary = [link stringByAppendingPathExtension:
        [NSString stringWithFormat:@"migrating-%@", NSUUID.UUID.UUIDString]];
    if ([manager fileExistsAtPath:link] || [manager attributesOfItemAtPath:link error:NULL]) {
        if (![manager moveItemAtPath:link toPath:temporary error:error]) return NO;
    }
    if (![manager createSymbolicLinkAtPath:link withDestinationPath:root error:error]) {
        // Put the original folder back, the instance must stay usable.
        if ([manager attributesOfItemAtPath:temporary error:NULL]) {
            [manager moveItemAtPath:temporary toPath:link error:NULL];
        }
        return NO;
    }
    [manager removeItemAtPath:temporary error:NULL];
    return YES;
}

+ (BOOL)migrateInstanceAtPath:(NSString *)instancePath error:(NSError **)error {
    NSFileManager *manager = NSFileManager.defaultManager;
    if (!instancePath.length) {
        if (error) *error = [NSError errorWithDomain:@"PocketJ.Shared" code:1
            userInfo:@{NSLocalizedDescriptionKey: @"实例路径无效。"}];
        return NO;
    }
    NSString *sharedRoot = [self sharedRoot];
    if (!sharedRoot.length) {
        if (error) *error = [NSError errorWithDomain:@"PocketJ.Shared" code:2
            userInfo:@{NSLocalizedDescriptionKey: @"启动器目录无效。"}];
        return NO;
    }
    if (![manager createDirectoryAtPath:sharedRoot
            withIntermediateDirectories:YES attributes:nil error:error]) {
        return NO;
    }

    NSMutableArray<NSString *> *log = [NSMutableArray array];
    [log addObject:[NSString stringWithFormat:@"[Migration] %@", [NSDate date]]];
    [log addObject:[NSString stringWithFormat:@"Instance: %@", instancePath]];
    [log addObject:[NSString stringWithFormat:@"Shared root: %@", sharedRoot]];

    NSDictionary *folders = @{
        @"libraries": [self sharedLibraryRoot],
        @"assets": [self sharedAssetRoot],
    };
    for (NSString *name in @[@"libraries", @"assets"]) {
        NSString *source = [instancePath stringByAppendingPathComponent:name];
        NSString *target = folders[name];
        BOOL isDirectory = NO;
        if (![manager fileExistsAtPath:source isDirectory:&isDirectory] || !isDirectory) {
            [log addObject:[NSString stringWithFormat:@"%@: nothing to migrate", name]];
            continue;
        }
        // The files are copied into the shared copy first. The instance folder
        // is only replaced once the copy is complete.
        NSString *staging = [target stringByAppendingPathExtension:
            [NSString stringWithFormat:@"staging-%@", NSUUID.UUID.UUIDString]];
        if (![self mergeDirectory:source into:staging error:error]) {
            [manager removeItemAtPath:staging error:NULL];
            [log addObject:[NSString stringWithFormat:@"%@: copy failed, kept the instance copy", name]];
            [self writeLog:log toInstance:instancePath];
            return NO;
        }
        if (![self mergeDirectory:staging into:target error:error]) {
            [manager removeItemAtPath:staging error:NULL];
            [log addObject:[NSString stringWithFormat:@"%@: merge failed, kept the instance copy", name]];
            [self writeLog:log toInstance:instancePath];
            return NO;
        }
        [manager removeItemAtPath:staging error:NULL];
        if (![self linkInstance:instancePath name:name toRoot:target error:error]) {
            [log addObject:[NSString stringWithFormat:@"%@: link failed, kept the instance copy", name]];
            [self writeLog:log toInstance:instancePath];
            return NO;
        }
        [log addObject:[NSString stringWithFormat:@"%@: shared", name]];
    }
    [self writeLog:log toInstance:instancePath];
    NSLog(@"[Shared Resources] Migrated %@ to %@", instancePath, sharedRoot);
    return YES;
}

+ (void)writeLog:(NSArray<NSString *> *)log toInstance:(NSString *)instancePath {
    NSString *path = [instancePath stringByAppendingPathComponent:PocketJSharedLogName];
    [[log componentsJoinedByString:@"\n"] writeToFile:path
                                             atomically:YES
                                               encoding:NSUTF8StringEncoding
                                                  error:NULL];
}

+ (BOOL)instanceNeedsSharedMigration:(NSString *)instancePath {
    if (!instancePath.length) return NO;
    if ([self instanceUsesSharedResources:instancePath]) return NO;
    NSString *log = [self migrationLogForInstance:instancePath];
    if (log.length) {
        // The migration already ran. A failed attempt is not repeated, so a
        // permanent problem does not copy the whole library folder again on
        // every launch.
        return NO;
    }
    NSString *libraries = [instancePath stringByAppendingPathComponent:@"libraries"];
    BOOL isDirectory = NO;
    return [NSFileManager.defaultManager fileExistsAtPath:libraries isDirectory:&isDirectory] && isDirectory;
}

+ (NSString *)migrationLogForInstance:(NSString *)instancePath {
    NSString *path = [instancePath stringByAppendingPathComponent:PocketJSharedLogName];
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
}

@end
