#import "Foundation/Foundation.h"

typedef void(^Callback)(id status, BOOL success);

/// Set on an error when the stored refresh token is no longer valid and the
/// account has to be signed in again in the browser.
extern NSString *const PocketJAuthCredentialExpiredKey;
/// Set on an error when the keychain could not be read because the device has
/// not been unlocked since the last restart.
extern NSString *const PocketJAuthKeychainLockedKey;

@interface BaseAuthenticator : NSObject

@property(class) BaseAuthenticator *current;

@property NSMutableDictionary *authData;

+ (id)loadSavedName:(NSString *)name;
+ (NSString *)storageKeyForAuthData:(NSDictionary *)authData;
+ (NSDictionary *)tokenDataOfProfile:(NSString *)profile;

- (id)initWithInput:(NSString *)string;
- (id)initWithData:(NSMutableDictionary *)data;
- (void)loginWithCallback:(Callback)callback;
- (void)refreshTokenWithCallback:(Callback)callback;
- (BOOL)saveChanges;

@end

@interface LocalAuthenticator : BaseAuthenticator
@end

@interface MicrosoftAuthenticator : BaseAuthenticator

+ (void)clearTokenDataOfProfile:(NSString *)profile;

@end
