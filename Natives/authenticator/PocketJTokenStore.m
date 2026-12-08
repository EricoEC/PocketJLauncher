#import "PocketJTokenStore.h"

#import <Security/Security.h>

static NSString *const PocketJTokenService = @"PocketJ.AccountToken";
/// The service the accounts used before the key was unified.
static NSString *const PocketJLegacyMicrosoftService = @"AccountToken";
/// The service the third party accounts used before the key was unified.
static NSString *const PocketJLegacyYggdrasilService = @"PocketJ.Yggdrasil";

static NSString *PocketJTokenLastFailure;

@interface PocketJTokenStore ()
+ (NSMutableDictionary *)queryForService:(NSString *)service account:(NSString *)account;
+ (void)removeTokensForService:(NSString *)service account:(NSString *)account;
+ (NSDictionary *)tokensFromLegacyData:(NSData *)data;
+ (NSDictionary *)stringDictionaryFrom:(NSDictionary *)input;
@end

@implementation PocketJTokenStore

+ (NSMutableDictionary *)queryForService:(NSString *)service account:(NSString *)account {
    return [@{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: service,
        (__bridge id)kSecAttrAccount: account ?: @"",
    } mutableCopy];
}

+ (BOOL)isReadable {
    // The keychain reports this state when the device has not been unlocked
    // since the last restart.
    NSMutableDictionary *query = [self queryForService:PocketJTokenService account:@"pocketj-readability-probe"];
    query[(__bridge id)kSecReturnData] = @NO;
    query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (result) CFRelease(result);
    return status != errSecInteractionNotAllowed;
}

+ (NSString *)lastFailureReason {
    return PocketJTokenLastFailure;
}

+ (BOOL)storeTokens:(NSDictionary<NSString *, NSString *> *)tokens
      forStorageKey:(NSString *)storageKey {
    if (!storageKey.length || !tokens.count) return NO;
    NSData *data = [NSJSONSerialization dataWithJSONObject:tokens options:0 error:NULL];
    if (!data.length) return NO;
    NSMutableDictionary *query = [self queryForService:PocketJTokenService account:storageKey];
    NSDictionary *values = @{
        (__bridge id)kSecValueData: data,
        // The tokens have to be readable while the device is locked, so the
        // launcher can refresh an account in the background.
        (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    };
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)query,
                                     (__bridge CFDictionaryRef)values);
    if (status == errSecItemNotFound) {
        [query addEntriesFromDictionary:values];
        status = SecItemAdd((__bridge CFDictionaryRef)query, NULL);
    }
    if (status != errSecSuccess) {
        NSLog(@"[TokenStore] Could not store the tokens of %@ (OSStatus %d)",
            storageKey, (int)status);
        return NO;
    }
    return YES;
}

+ (NSDictionary<NSString *, NSString *> *)tokensForStorageKey:(NSString *)storageKey {
    if (!storageKey.length) return nil;
    NSMutableDictionary *query = [self queryForService:PocketJTokenService account:storageKey];
    query[(__bridge id)kSecReturnData] = @YES;
    query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (status != errSecSuccess) {
        if (status == errSecInteractionNotAllowed) {
            PocketJTokenLastFailure = @"locked";
        } else if (status == errSecItemNotFound) {
            PocketJTokenLastFailure = @"missing";
        } else {
            PocketJTokenLastFailure = [NSString stringWithFormat:@"keychain-%d", (int)status];
        }
        return nil;
    }
    NSData *data = CFBridgingRelease(result);
    id parsed = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    if (![parsed isKindOfClass:NSDictionary.class]) {
        PocketJTokenLastFailure = @"unreadable";
        return nil;
    }
    PocketJTokenLastFailure = nil;
    return parsed;
}

+ (BOOL)removeTokensForStorageKey:(NSString *)storageKey {
    if (!storageKey.length) return NO;
    NSDictionary *query = [self queryForService:PocketJTokenService account:storageKey];
    OSStatus status = SecItemDelete((__bridge CFDictionaryRef)query);
    return status == errSecSuccess || status == errSecItemNotFound;
}

+ (BOOL)migrateTokensFromKey:(NSString *)legacyKey
                serviceName:(NSString *)serviceName
              toStorageKey:(NSString *)storageKey {
    if (!legacyKey.length || !storageKey.length) return NO;
    if ([legacyKey isEqualToString:storageKey]) return YES;
    NSMutableDictionary *query = [self queryForService:serviceName account:legacyKey];
    query[(__bridge id)kSecReturnData] = @YES;
    query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (status != errSecSuccess) {
        if (result) CFRelease(result);
        return NO;
    }
    NSData *data = CFBridgingRelease(result);
    NSDictionary *tokens = [self tokensFromLegacyData:data];
    if (!tokens.count) return NO;
    if (![self storeTokens:tokens forStorageKey:storageKey]) return NO;
    [self removeTokensForService:serviceName account:legacyKey];
    NSLog(@"[TokenStore] Moved the tokens of %@ to %@.", legacyKey, storageKey);
    return YES;
}

/// The tokens of an older build were written in two different formats: a JSON
/// object and an NSKeyedArchiver blob. Both have to be readable, otherwise the
/// migration silently fails and the account loses its tokens.
+ (NSDictionary *)tokensFromLegacyData:(NSData *)data {
    if (!data.length) return nil;
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if ([parsed isKindOfClass:NSDictionary.class]) {
        return [self stringDictionaryFrom:parsed];
    }
    NSError *error = nil;
    NSSet<Class> *classes = [NSSet setWithObjects:
        NSDictionary.class, NSMutableDictionary.class, NSString.class, nil];
    @try {
        id unarchived = [NSKeyedUnarchiver unarchivedObjectOfClasses:classes
                                                            fromData:data
                                                               error:&error];
        if ([unarchived isKindOfClass:NSDictionary.class]) {
            return [self stringDictionaryFrom:unarchived];
        }
    } @catch (NSException *exception) {
        NSLog(@"[TokenStore] Legacy archive could not be read: %@", exception.reason);
        return nil;
    }
    if (error) {
        NSLog(@"[TokenStore] Legacy archive could not be read: %@",
            error.localizedDescription);
    }
    return nil;
}

+ (NSDictionary *)stringDictionaryFrom:(NSDictionary *)input {
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    for (id key in input) {
        if (![key isKindOfClass:NSString.class]) continue;
        id value = input[key];
        if ([value isKindOfClass:NSString.class]) result[key] = value;
    }
    return result.count ? result : nil;
}

+ (long long)expiryForAccessToken:(NSString *)token fallback:(long long)fallback {
    if (!token.length) return fallback;
    NSArray<NSString *> *parts = [token componentsSeparatedByString:@"."];
    if (parts.count < 2) return fallback;
    NSString *payload = [parts[1] stringByReplacingOccurrencesOfString:@"-" withString:@"+"];
    payload = [payload stringByReplacingOccurrencesOfString:@"_" withString:@"/"];
    while (payload.length % 4) payload = [payload stringByAppendingString:@"="];
    NSData *data = [[NSData alloc] initWithBase64EncodedString:payload
        options:NSDataBase64DecodingIgnoreUnknownCharacters];
    if (!data.length) return fallback;
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![parsed isKindOfClass:NSDictionary.class]) return fallback;
    NSNumber *expiry = parsed[@"exp"];
    if (![expiry isKindOfClass:NSNumber.class] || expiry.longLongValue <= 0) return fallback;
    return expiry.longLongValue;
}

+ (void)removeTokensForService:(NSString *)service account:(NSString *)account {
    NSDictionary *query = [self queryForService:service account:account];
    SecItemDelete((__bridge CFDictionaryRef)query);
}

@end
