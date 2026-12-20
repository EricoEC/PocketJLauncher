#include "PocketJEnvironment.h"
#import <Security/Security.h>
#import "BaseAuthenticator.h"
#import "../LauncherPreferences.h"
#import "../ios_uikit_bridge.h"
#import "../utils.h"
#import "YggdrasilAuthenticator.h"
#import "PocketJAccountIdentity.h"
#import "PocketJTokenStore.h"

NSString *const PocketJAuthCredentialExpiredKey = @"pjCredentialExpired";
NSString *const PocketJAuthKeychainLockedKey = @"pjKeychainLocked";

@implementation BaseAuthenticator

static BaseAuthenticator *current = nil;

+ (id)current {
    if (current == nil) {
        current = [self loadSavedName:getPrefObject(@"internal.selected_account")];
    }
    return current;
}

+ (void)setCurrent:(BaseAuthenticator *)auth {
    current = auth;
}
+ (NSDictionary *)tokenDataOfProfile:(NSString *)profile {
    if ([profile hasPrefix:@"microsoft__"]) return [MicrosoftAuthenticator tokenDataOfProfile:profile];
    if ([profile hasPrefix:@"yggdrasil__"]) return [YggdrasilAuthenticator tokenDataOfProfile:profile];
    return [PocketJTokenStore tokensForStorageKey:profile];
}

+ (NSString *)storageKeyForAuthData:(NSDictionary *)authData {
    return [PocketJAccountIdentity storageKey:authData];
}

+ (id)loadSavedName:(NSString *)name {
    if (name.length == 0) {
        return nil;
    }
    NSString *path = [NSString
        stringWithFormat:@"%s/accounts/%@.json", PocketJGetEnv("POCKETJ_HOME"), name];
    NSMutableDictionary *authData = parseJSONFromFile(path);
    if (authData[@"NSErrorObject"] != nil) {
        NSError *error = ((NSError *)authData[@"NSErrorObject"]);
        if (error.code != NSFileReadNoSuchFileError) {
            showDialog(localize(@"Error", nil), error.localizedDescription);
        }
        return nil;
    }

    NSString *storageKey = [self storageKeyForAuthData:authData];
    BOOL isMicrosoft = [storageKey hasPrefix:@"microsoft__"];
    BOOL isYggdrasil=[storageKey hasPrefix:@"yggdrasil__"];
    authData[@"accountType"] = isYggdrasil ? @"yggdrasil" : (isMicrosoft ? @"microsoft" : @"local");
    authData[@"storageKey"] = storageKey;

    // Migrate legacy username-based files to the stable identity key. Once the
    // new file is safely written, remove the stale username copy so refreshing
    // a Microsoft account cannot make it appear twice.
    if (![name isEqualToString:storageKey]) {
        NSString *migratedPath = [NSString
            stringWithFormat:@"%s/accounts/%@.json",
            PocketJGetEnv("POCKETJ_HOME"), storageKey];
        NSError *migrationError = nil;
        if (![NSFileManager.defaultManager fileExistsAtPath:migratedPath]) {
            migrationError = saveJSONToFile(authData, migratedPath);
        }
        if (migrationError == nil) {
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
        }
        if ([name isEqualToString:getPrefObject(@"internal.selected_account")]) {
            setPrefObject(@"internal.selected_account", storageKey);
        }
    }

    // Loading a row for a background refresh must not select that account.
    Class type = isYggdrasil ? YggdrasilAuthenticator.class :
        isMicrosoft ? MicrosoftAuthenticator.class : LocalAuthenticator.class;
    BaseAuthenticator *auth = [[type alloc] init];
    auth.authData = authData;
    return auth;
}

- (id)initWithData:(NSMutableDictionary *)data {
    current = self = [self init];
    self.authData = data;
    return self;
}

- (id)initWithInput:(NSString *)string {
    NSMutableDictionary *data = [[NSMutableDictionary alloc] init];
    data[@"input"] = string;
    return [self initWithData:data];
}

- (void)loginWithCallback:(Callback)callback {
}

- (void)refreshTokenWithCallback:(Callback)callback {
}

- (BOOL)saveChanges {
    NSError *error;

    [self.authData removeObjectForKey:@"input"];

    NSString *storageKey =
        [BaseAuthenticator storageKeyForAuthData:self.authData];
    BOOL isMicrosoft = [storageKey hasPrefix:@"microsoft__"];
    self.authData[@"accountType"] =
        [storageKey hasPrefix:@"yggdrasil__"] ? @"yggdrasil" : (isMicrosoft ? @"microsoft" : @"local");
    self.authData[@"storageKey"] = storageKey;
    NSString *newPath = [NSString
        stringWithFormat:@"%s/accounts/%@.json",
        PocketJGetEnv("POCKETJ_HOME"), storageKey];
    NSString *oldUsername = self.authData[@"oldusername"];
    NSMutableDictionary *persistedAuthData = self.authData.mutableCopy;
    [persistedAuthData removeObjectsForKeys:@[@"oldusername", @"accessToken", @"msaRefreshToken", @"refreshToken", @"clientToken"]];

    error = saveJSONToFile(persistedAuthData, newPath);

    if (error != nil) {
        showDialog(localize(@"localization.error.save_file", nil), error.localizedDescription);
    } else if (isMicrosoft) {
        // A refreshed Microsoft login may have previously been stored under its
        // username. Keep only the canonical xuid/profileId-backed JSON record.
        // Local accounts must never enter this cleanup path: a local account is
        // allowed to have the same username as a Microsoft Minecraft profile.
        NSString *accountsPath = [newPath stringByDeletingLastPathComponent];
        for (NSString *file in [NSFileManager.defaultManager
                contentsOfDirectoryAtPath:accountsPath error:nil]) {
            if (![file hasSuffix:@".json"] ||
                [file isEqualToString:newPath.lastPathComponent]) {
                continue;
            }
            NSString *candidatePath =
                [accountsPath stringByAppendingPathComponent:file];
            NSDictionary *candidate = parseJSONFromFile(candidatePath);
            if ([candidate[@"accountType"] isEqual:@"yggdrasil"]) continue;
            BOOL candidateIsMicrosoft =
                [candidate[@"accountType"] isEqualToString:@"microsoft"] ||
                [candidate[@"expiresAt"] longLongValue] > 0 ||
                [candidate[@"xuid"] length] > 0 ||
                [candidate[@"xboxGamertag"] length] > 0;
            BOOL sameIdentity =
                [[BaseAuthenticator storageKeyForAuthData:candidate]
                    isEqualToString:storageKey] ||
                ([self.authData[@"xuid"] length] > 0 &&
                    [candidate[@"xuid"] isEqual:self.authData[@"xuid"]]) ||
                ([self.authData[@"profileId"] length] > 0 &&
                    [candidate[@"profileId"] isEqual:self.authData[@"profileId"]]) ||
                (oldUsername.length > 0 &&
                    [candidate[@"username"] isEqualToString:oldUsername]);
            if (candidate[@"NSErrorObject"] == nil &&
                candidateIsMicrosoft && sameIdentity) {
                [NSFileManager.defaultManager
                    removeItemAtPath:candidatePath error:nil];
                NSDebugLog(@"[Account] Removed stale duplicate %@", file);
            }
        }
    }
    [self.authData removeObjectForKey:@"oldusername"];
    return error == nil;
}

@end
