#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The keychain store of the account tokens.
///
/// Every account keeps its tokens under its stable storage key, for example
/// `microsoft__2533274800000000`. The two implementations used different
/// services, different key names and different accessibility classes, so a
/// token written by one of them could not be read by the other and a token
/// written while the device was locked could not be read at all.
/// See PLAN_v1.8.md, the account rework.
@interface PocketJTokenStore : NSObject

/// Store the tokens of an account. The values are stored as a JSON object.
+ (BOOL)storeTokens:(NSDictionary<NSString *, NSString *> *)tokens
      forStorageKey:(NSString *)storageKey;

/// The stored tokens, or nil when the account has none.
+ (nullable NSDictionary<NSString *, NSString *> *)tokensForStorageKey:(NSString *)storageKey;

/// Remove the tokens of an account.
+ (BOOL)removeTokensForStorageKey:(NSString *)storageKey;

/// Move the tokens of a legacy key to the stable storage key. Used once for
/// the accounts that were saved before the key was unified.
+ (BOOL)migrateTokensFromKey:(NSString *)legacyKey
                serviceName:(NSString *)serviceName
              toStorageKey:(NSString *)storageKey;

/// YES when the keychain can be read right now. The keychain is locked until
/// the user unlocks the device once after a restart.
+ (BOOL)isReadable;

/// The reason the last read failed, for the user interface.
+ (nullable NSString *)lastFailureReason;

/// The expiry of a Minecraft access token. The token is a JWT and carries the
/// expiry in its payload. Returns `fallback` when the token does not.
+ (long long)expiryForAccessToken:(nullable NSString *)token fallback:(long long)fallback;

@end

NS_ASSUME_NONNULL_END
