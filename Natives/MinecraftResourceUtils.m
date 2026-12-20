#include "PocketJEnvironment.h"
#import "MinecraftResourceUtils.h"
extern NSMutableArray<NSDictionary *> *remoteVersionList;
extern NSMutableDictionary *parseJSONFromFile(NSString *path);

// Identity of a Maven library for inheritsFrom merging: group:artifact plus the
// optional classifier, never the version. Prefix matching is wrong here:
// "org.ow2.asm:asm" also prefixes "org.ow2.asm:asm-commons", and Forge 1.21+
// ships forge:universal and forge:client as two distinct jars.
static NSString *PocketJLibraryIdentity(NSString *name) {
    NSArray<NSString *> *parts = [name componentsSeparatedByString:@":"];
    if (parts.count < 3) return name;
    NSString *classifier = parts.count > 3 ? parts[3] : @"";
    NSRange extension = [classifier rangeOfString:@"@"];
    if (extension.location != NSNotFound) {
        classifier = [classifier substringToIndex:extension.location];
    }
    return [NSString stringWithFormat:@"%@:%@:%@", parts[0], parts[1], classifier];
}

@implementation MinecraftResourceUtils

// Handle inheritsFrom
+ (void)processVersion:(NSMutableDictionary *)json inheritsFrom:(NSMutableDictionary *)inheritsFrom {
    [self insertSafety:inheritsFrom from:json arr:@[
        @"assetIndex", @"assets", @"id",
        @"inheritsFrom",
        @"mainClass", @"minecraftArguments",
        @"optifineLib", @"releaseTime", @"time", @"type"
    ]];
    if (json[@"arguments"]) inheritsFrom[@"arguments"] = json[@"arguments"];

    for (NSMutableDictionary *lib in json[@"libraries"]) {
        NSString *libName = PocketJLibraryIdentity(lib[@"name"]);
        int i;
        for (i = 0; i < [inheritsFrom[@"libraries"] count]; i++) {
            NSMutableDictionary *libAdded = inheritsFrom[@"libraries"][i];

            if ([PocketJLibraryIdentity(libAdded[@"name"]) isEqualToString:libName]) {
                inheritsFrom[@"libraries"][i] = lib;
                i = -1;
                break;
            }
        }

        if (i != -1) {
            [inheritsFrom[@"libraries"] addObject:lib];
        }
    }

    //inheritsFrom[@"inheritsFrom"] = nil;
}

+ (void)insertSafety:(NSMutableDictionary *)targetVer from:(NSDictionary *)fromVer arr:(NSArray *)arr {
    for (NSString *key in arr) {
        id value = fromVer[key];
        if ([value isKindOfClass:NSString.class] && [value length]) targetVer[key] = value;
        else if ([key isEqual:@"assetIndex"] && [value isKindOfClass:NSDictionary.class] &&
                 [value[@"id"] isKindOfClass:NSString.class] && [value[@"id"] length]) targetVer[key] = value;
    }
}

+ (NSInteger)numberOfArgsToSkipForArg:(NSString *)arg {
    if (![arg isKindOfClass:NSString.class]) {
        // Skip non-string arg
        return 1;
    } else if ([arg hasPrefix:@"-cp"]) {
        // Skip "-cp <classpath>"
        return 2;
    } else if ([arg hasPrefix:@"-Djava.library.path="]) {
        return 1;
    } else if ([arg hasPrefix:@"-XX:HeapDumpPath"]) {
        return 1;
    } else {
        return 0;
    }
}

+ (void)tweakVersionJson:(NSMutableDictionary *)json {
    // Exclude some libraries
    for (NSMutableDictionary *library in json[@"libraries"]) {
        library[@"skip"] = @(
            // Exclude platform-dependant libraries
            library[@"downloads"][@"classifiers"] != nil ||
            library[@"natives"] != nil ||
            // Exclude LWJGL libraries
            [library[@"name"] hasPrefix:@"org.lwjgl"]
        );

        NSString *versionStr = [library[@"name"] componentsSeparatedByString:@":"][2];
        NSArray<NSString *> *version = [versionStr componentsSeparatedByString:@"."];
        if ([library[@"name"] hasPrefix:@"net.java.dev.jna:jna:"]) {
            // Special handling for LabyMod 1.8.9 and Forge 1.12.2(?)
            // we have libjnidispatch 5.13.0 in Frameworks directory
            uint32_t bundledVer = 5 << 16 | 13 << 8 | 0;
            if (version.count < 3) continue;
            uint32_t requiredVer = (char)version[0].intValue << 16 | (char)version[1].intValue << 8 | (char)version[2].intValue;
            if (requiredVer > bundledVer) {
                // Keep the established behavior for releases before 26.3.
                // Pinning all Minecraft versions to JNA 5.13 breaks versions
                // whose JNA/JNA-platform pair was already validated together.
                NSString *minecraftVersion = [json[@"id"] isKindOfClass:NSString.class]
                    ? json[@"id"] : @"";
                NSRegularExpression *versionExpression = [NSRegularExpression
                    regularExpressionWithPattern:@"(?<![0-9])26\\.(\\d+)"
                    options:0 error:nil];
                NSTextCheckingResult *versionMatch = [versionExpression
                    firstMatchInString:minecraftVersion options:0
                    range:NSMakeRange(0, minecraftVersion.length)];
                NSInteger minorVersion = versionMatch.numberOfRanges > 1
                    ? [[minecraftVersion substringWithRange:[versionMatch rangeAtIndex:1]] integerValue]
                    : 0;
                if (minorVersion < 3) {
                    NSLog(@"[MCDL] %@ requests JNA %@; preserving its declared version", minecraftVersion, versionStr);
                    continue;
                }
                NSLog(@"[MCDL] %@ requests JNA %@; using bundled iOS-compatible 5.13.0", minecraftVersion, versionStr);
            }
            if (![versionStr isEqual:@"5.13.0"]) [library[@"downloads"][@"artifact"] removeObjectForKey:@"size"];
            library[@"name"] = @"net.java.dev.jna:jna:5.13.0";
            library[@"downloads"][@"artifact"][@"path"] = @"net/java/dev/jna/jna/5.13.0/jna-5.13.0.jar";
            library[@"downloads"][@"artifact"][@"url"] = @"https://repo1.maven.org/maven2/net/java/dev/jna/jna/5.13.0/jna-5.13.0.jar";
            library[@"downloads"][@"artifact"][@"sha1"] = @"1200e7ebeedbe0d10062093f32925a912020e747";
        } else if ([library[@"name"] hasPrefix:@"org.ow2.asm:asm-all:"]) {
            // Early versions of the ASM library get repalced with 5.0.4 because the bundled LWJGL is compiled for
            // Java 8, which is not supported by old ASM versions. Mod loaders like Forge, which depend on this
            // library, often include lwjgl in their class transformations, which causes errors with old ASM versions.
            if(version[0].intValue >= 5) continue;
            [library[@"downloads"][@"artifact"] removeObjectForKey:@"size"];
            library[@"name"] = @"org.ow2.asm:asm-all:5.0.4";
            library[@"downloads"][@"artifact"][@"path"] = @"org/ow2/asm/asm-all/5.0.4/asm-all-5.0.4.jar";
            library[@"downloads"][@"artifact"][@"sha1"] = @"e6244859997b3d4237a552669279780876228909";
            library[@"downloads"][@"artifact"][@"url"] = @"https://repo1.maven.org/maven2/org/ow2/asm/asm-all/5.0.4/asm-all-5.0.4.jar";
        }
    }

    // Add the client as a library
    NSMutableDictionary *client = [[NSMutableDictionary alloc] init];
    client[@"downloads"] = [[NSMutableDictionary alloc] init];
    if (json[@"downloads"][@"client"] == nil) {
        client[@"downloads"][@"artifact"] = [[NSMutableDictionary alloc] init];
        client[@"skip"] = @YES;
    } else {
        client[@"downloads"][@"artifact"] = json[@"downloads"][@"client"];
    }
    client[@"downloads"][@"artifact"][@"path"] = [NSString stringWithFormat:@"../versions/%1$@/%1$@.jar", json[@"pocketjClientID"] ?: json[@"id"]];
    client[@"name"] = [NSString stringWithFormat:@"%@.jar", json[@"id"]];
    [json[@"libraries"] addObject:client];

    // Parse Forge 1.17+ additional JVM Arguments
    if (json[@"inheritsFrom"] == nil || json[@"arguments"][@"jvm"] == nil) {
        return;
    }
    json[@"arguments"][@"jvm_processed"] = [[NSMutableArray alloc] init];

    /*
     * Forge/NeoForge 1.17+ pass library and module paths through java.net.URI.
     * Their bootstrap currently rejects an otherwise valid iOS container path
     * when "Application Support" is present.  Keep the real instance layout
     * untouched and expose it through a short, URI-safe symlink used only by
     * the processed modern-loader JVM arguments.
     */
    NSString *gameDirectory = @(PocketJGetEnv("POCKETJ_GAME_DIR"));
    NSString *loaderGameDirectory = gameDirectory;
    NSString *pocketjHome = @(PocketJGetEnv("POCKETJ_HOME"));
    if (pocketjHome.length && gameDirectory.length) {
        NSString *aliasPath = [pocketjHome stringByAppendingPathComponent:@".pocketj-loader-runtime"];
        NSFileManager *fileManager = NSFileManager.defaultManager;
        NSString *existingTarget = [fileManager destinationOfSymbolicLinkAtPath:aliasPath error:nil];
        if (![existingTarget isEqualToString:gameDirectory]) {
            NSDictionary *attributes = [fileManager attributesOfItemAtPath:aliasPath error:nil];
            if ([attributes.fileType isEqualToString:NSFileTypeSymbolicLink]) {
                [fileManager removeItemAtPath:aliasPath error:nil];
            }
            if (![fileManager fileExistsAtPath:aliasPath]) {
                [fileManager createSymbolicLinkAtPath:aliasPath
                                  withDestinationPath:gameDirectory
                                                error:nil];
            }
        }
        if ([[fileManager destinationOfSymbolicLinkAtPath:aliasPath error:nil]
                isEqualToString:gameDirectory]) {
            loaderGameDirectory = aliasPath;
        }
    }
    NSDictionary *varArgMap = @{
        @"${classpath_separator}": @":",
        @"${library_directory}": [loaderGameDirectory stringByAppendingPathComponent:@"libraries"],
        @"${version_name}": json[@"id"]
    };
    if (![json[@"arguments"][@"jvm"] isKindOfClass:NSArray.class]) return;
    int argsToSkip = 0;
    for (NSString *arg in json[@"arguments"][@"jvm"]) {
        if (argsToSkip == 0) {
            argsToSkip = [self numberOfArgsToSkipForArg:arg];
        }
        if (argsToSkip == 0) {
            NSString *argStr = arg;
            for (NSString *key in varArgMap.allKeys) {
                argStr = [argStr stringByReplacingOccurrencesOfString:key withString:varArgMap[key]];
            }
            // BootstrapLauncher sees the physical parent JAR on java.class.path.
            // Forge's ${version_name} is the child ID, not that JAR's basename.
            NSString *clientID = json[@"pocketjClientID"];
            if ([argStr hasPrefix:@"-DignoreList="] && [clientID isKindOfClass:NSString.class] &&
                clientID.length && ![clientID containsString:@","] && ![clientID isEqual:json[@"id"]]) {
                NSString *jar = [clientID stringByAppendingPathExtension:@"jar"];
                NSString *list = [argStr substringFromIndex:@"-DignoreList=".length];
                if (![[list componentsSeparatedByString:@","] containsObject:jar])
                    argStr = [argStr stringByAppendingFormat:@"%@%@", list.length ? @"," : @"", jar];
            }
            if (![loaderGameDirectory isEqualToString:gameDirectory]) {
                argStr = [argStr stringByReplacingOccurrencesOfString:gameDirectory
                                                            withString:loaderGameDirectory];
            }
            [json[@"arguments"][@"jvm_processed"] addObject:argStr];
        } else {
            argsToSkip--;
        }
    }
}

+ (NSObject *)findVersion:(NSString *)version inList:(NSArray *)list {
    return [list filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"(id == %@)", version]].firstObject;
}

+ (NSObject *)findNearestVersion:(NSObject *)version expectedType:(int)type {
    if (type != TYPE_RELEASE && type != TYPE_SNAPSHOT) {
        // Only support finding for releases and snapshot for now
        return nil;
    }

    if ([version isKindOfClass:NSString.class]){
        // Find in inheritsFrom
        NSDictionary *versionDict = parseJSONFromFile([NSString stringWithFormat:@"%1$s/versions/%2$@/%2$@.json", PocketJGetEnv("POCKETJ_GAME_DIR"), version]);
        NSAssert(versionDict != nil, @"version should not be null");
        if (versionDict[@"inheritsFrom"] == nil) {
            // How then?
            return nil; 
        }
        NSObject *inheritsFrom = [self findVersion:versionDict[@"inheritsFrom"] inList:remoteVersionList];
        if (type == TYPE_RELEASE) {
            return inheritsFrom;
        } else if (type == TYPE_SNAPSHOT) {
            return [self findNearestVersion:inheritsFrom expectedType:type];
        }
    }

    NSString *versionType = [version valueForKey:@"type"];
    int index = [remoteVersionList indexOfObject:(NSDictionary *)version];
    if ([versionType isEqualToString:@"release"] && type == TYPE_SNAPSHOT) {
        // Returns the (possible) latest snapshot for the version
        NSDictionary *result = remoteVersionList[index + 1];
        // Sometimes, a release is followed with another release (1.16->1.16.1), go lower in this case
        if ([result[@"type"] isEqualToString:@"release"]) {
            return [self findNearestVersion:result expectedType:type];
        }
        return result;
    } else if ([versionType isEqualToString:@"snapshot"] && type == TYPE_RELEASE) {
        while (remoteVersionList.count > abs(index)) {
            // In case the snapshot has yet attached to a release, perform a reverse find
            NSDictionary *result = remoteVersionList[abs(index)];
            // Returns the corresponding release for the snapshot, or latest release if none found
            if ([result[@"type"] isEqualToString:@"release"]) {
                return result;
            }
            // Continue to decrement, later abs() it
            index--;
        }
    }

    // No idea on handling everything else
    return nil;
}

@end
