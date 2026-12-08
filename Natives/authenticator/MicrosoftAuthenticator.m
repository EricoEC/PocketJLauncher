#import "AFNetworking.h"
#import "BaseAuthenticator.h"
#import "../ios_uikit_bridge.h"
#import "../utils.h"
#import "PocketJTokenStore.h"
#include "jni.h"

typedef void(^XSTSCallback)(NSString *xsts, NSString *uhs);

/// The result of checking an access token against the Minecraft service.
typedef NS_ENUM(NSInteger, PJTokenValidation) {
    PJTokenValidationRejected = 0,
    PJTokenValidationValid = 1,
    PJTokenValidationUnreachable = 2,
};

@implementation MicrosoftAuthenticator

- (void)acquireAccessToken:(NSString *)authcode refresh:(BOOL)refresh callback:(Callback)callback {
    callback(localize(@"login.msa.progress.acquireAccessToken", nil), YES);

    NSDictionary *data = @{
        @"client_id": @"00000000402b5328",
        (refresh ? @"refresh_token" : @"code"): authcode,
        @"grant_type": refresh ? @"refresh_token" : @"authorization_code",
        @"redirect_url": @"https://login.live.com/oauth20_desktop.srf",
        @"scope": @"service::user.auth.xboxlive.com::MBI_SSL"
    };

    AFHTTPSessionManager *manager = AFHTTPSessionManager.manager;
    [manager GET:@"https://login.live.com/oauth20_token.srf" parameters:data headers:nil progress:nil success:^(NSURLSessionDataTask *task, NSDictionary *response) {
        self.authData[@"msaRefreshToken"] = response[@"refresh_token"];
        [self acquireXBLToken:response[@"access_token"] callback:callback];
    } failure:^(NSURLSessionDataTask *task, NSError *error) {
        if (error.code == NSURLErrorDataNotAllowed) {
            // The account token is expired and offline
            self.authData[@"accessToken"] = @"offline";
            callback(nil, YES);
            return;
        }
        // The server answered with an OAuth error. The refresh token is
        // spent, so the account has to be signed in again. A transport
        // failure is only temporary and must not throw the token away.
        BOOL credentialExpired = NO;
        NSData *body = error.userInfo[AFNetworkingOperationFailingURLResponseDataErrorKey];
        if (body.length) {
            id parsed = [NSJSONSerialization JSONObjectWithData:body options:0 error:NULL];
            if ([parsed isKindOfClass:NSDictionary.class] && [parsed[@"error"] length]) {
                credentialExpired = YES;
            }
        }
        if (credentialExpired) {
            NSMutableDictionary *info = [error.userInfo mutableCopy] ?: [NSMutableDictionary dictionary];
            info[PocketJAuthCredentialExpiredKey] = @YES;
            callback([NSError errorWithDomain:error.domain code:error.code userInfo:info], NO);
            return;
        }
        callback(error, NO);
    }];
}

- (void)acquireXBLToken:(NSString *)accessToken callback:(Callback)callback {
    callback(localize(@"login.msa.progress.acquireXBLToken", nil), YES);

    NSDictionary *data = @{
        @"Properties": @{
            @"AuthMethod": @"RPS",
            @"SiteName": @"user.auth.xboxlive.com",
            @"RpsTicket": accessToken
        },
        @"RelyingParty": @"http://auth.xboxlive.com",
        @"TokenType": @"JWT"
    };

    AFHTTPSessionManager *manager = AFHTTPSessionManager.manager;
    manager.requestSerializer = AFJSONRequestSerializer.serializer;
    [manager POST:@"https://user.auth.xboxlive.com/user/authenticate" parameters:data headers:nil progress:nil success:^(NSURLSessionDataTask *task, NSDictionary *response) {
        Callback innerCallback = ^(NSString* status, BOOL success) {
            if (!success) {
                callback(status, NO);
                return;
            } else if (status) {
                return;
            }
            // Obtain XSTS for authenticating to Minecraft
            [self acquireXSTSFor:@"rp://api.minecraftservices.com/" token:response[@"Token"] xstsCallback:^(NSString *xsts, NSString *uhs){
                if (xsts == nil) {
                    callback(nil, NO);
                    return;
                }
                self.authData[@"xuid"] = uhs;
                [self acquireMinecraftToken:uhs xstsToken:xsts callback:callback];
            } callback:callback];
        };

        // Obtain XSTS for getting the Xbox gamertag
        [self acquireXSTSFor:@"http://xboxlive.com" token:response[@"Token"] xstsCallback:^(NSString *xsts, NSString *uhs){
            if (xsts == nil) {
                callback(nil, NO);
                return;
            }
            [self acquireXboxProfile:uhs xstsToken:xsts callback:innerCallback];
        } callback:callback];
    } failure:^(NSURLSessionDataTask *task, NSError *error) {
        callback(error, NO);
    }];
}

- (void)acquireXSTSFor:(NSString *)replyingParty token:(NSString *)xblToken xstsCallback:(XSTSCallback)xstsCallback callback:(Callback)callback {
    callback(localize(@"login.msa.progress.acquireXSTS", nil), YES);

    NSDictionary *data = @{
       @"Properties": @{
           @"SandboxId": @"RETAIL",
           @"UserTokens": @[
               xblToken
           ]
       },
       @"RelyingParty": replyingParty,
       @"TokenType": @"JWT",
    };

    AFHTTPSessionManager *manager = AFHTTPSessionManager.manager;
    manager.requestSerializer = AFJSONRequestSerializer.serializer;
    [manager POST:@"https://xsts.auth.xboxlive.com/xsts/authorize" parameters:data headers:nil progress:nil success:^(NSURLSessionDataTask *task, NSDictionary *response) {
        NSString *uhs = response[@"DisplayClaims"][@"xui"][0][@"uhs"];
        xstsCallback(response[@"Token"], uhs);
    } failure:^(NSURLSessionDataTask *task, NSError *error) {
        NSString *errorString;
        NSData *errorData = error.userInfo[AFNetworkingOperationFailingURLResponseDataErrorKey];
        if (errorData == nil) {
            callback(error, NO);
            return;
        }
        NSDictionary *errorDict = [NSJSONSerialization JSONObjectWithData:errorData options:kNilOptions error:nil];
        switch ((int)([errorDict[@"XErr"] longValue]-2148916230l)) {
            case 3:
                errorString = @"login.msa.error.xsts.noxboxacc";
                break;
            case 5:
                errorString = @"login.msa.error.xsts.noxbox";
                break;
            case 6:
            case 7:
                errorString = @"login.msa.error.xsts.krverify";
                break;
            case 8:
                errorString = @"login.msa.error.xsts.underage";
                break;
            default:
                errorString = [NSString stringWithFormat:@"%@\n\nUnknown XErr code, response:\n%@", error.localizedDescription, errorDict];
                break;
        }
        callback(localize(errorString, nil), NO);
    }];
}


- (void)acquireXboxProfile:(NSString *)xblUhs xstsToken:(NSString *)xblXsts callback:(Callback)callback {
    callback(localize(@"login.msa.progress.acquireXboxProfile", nil), YES);

    NSDictionary *headers = @{
        @"x-xbl-contract-version": @"2",
        @"Authorization": [NSString stringWithFormat:@"XBL3.0 x=%@;%@", xblUhs, xblXsts]
    };

    AFHTTPSessionManager *manager = AFHTTPSessionManager.manager;
    [manager GET:@"https://profile.xboxlive.com/users/me/profile/settings?settings=PublicGamerpic,Gamertag" parameters:nil headers:headers progress:nil success:^(NSURLSessionDataTask *task, NSDictionary *response) {
        id rawSettings = response[@"profileUsers"][0][@"settings"];
        NSArray *settings = [rawSettings isKindOfClass:NSArray.class]
            ? rawSettings : @[];
        NSString *gamerpic = nil;
        NSString *gamertag = nil;
        for (NSDictionary *setting in settings) {
            NSString *identifier = setting[@"id"];
            NSString *value = setting[@"value"];
            if (![value isKindOfClass:NSString.class] || value.length == 0) continue;
            if ([identifier isEqualToString:@"PublicGamerpic"]) gamerpic = value;
            if ([identifier isEqualToString:@"Gamertag"]) gamertag = value;
        }
        NSURLComponents *components = gamerpic.length
            ? [NSURLComponents componentsWithString:gamerpic] : nil;
        if (components.URL) {
            NSMutableArray<NSURLQueryItem *> *query =
                [components.queryItems mutableCopy] ?: [NSMutableArray array];
            [query addObject:[NSURLQueryItem queryItemWithName:@"h" value:@"120"]];
            [query addObject:[NSURLQueryItem queryItemWithName:@"w" value:@"120"]];
            components.queryItems = query;
            // Only a verified new URL may replace the last saved avatar URL.
            self.authData[@"profilePicURL"] = components.URL.absoluteString;
        }
        if (gamertag.length) self.authData[@"xboxGamertag"] = gamertag;
        callback(nil, YES);
    } failure:^(NSURLSessionDataTask *task, NSError *error) {
        callback(error, NO);
    }];
}

- (void)acquireMinecraftToken:(NSString *)xblUhs xstsToken:(NSString *)xblXsts callback:(Callback)callback {
    callback(localize(@"login.msa.progress.acquireMCToken", nil), YES);

    NSDictionary *data = @{
        @"identityToken": [NSString stringWithFormat:@"XBL3.0 x=%@;%@", xblUhs, xblXsts]
    };

    AFHTTPSessionManager *manager = AFHTTPSessionManager.manager;
    manager.requestSerializer = AFJSONRequestSerializer.serializer;
    [manager POST:@"https://api.minecraftservices.com/authentication/login_with_xbox" parameters:data headers:nil progress:nil success:^(NSURLSessionDataTask *task, NSDictionary *response) {
        self.authData[@"accessToken"] = response[@"access_token"];
        [self checkMCProfile:response[@"access_token"] callback:callback];
    } failure:^(NSURLSessionDataTask *task, NSError *error) {
        callback(error, NO);
    }];
}

- (void)checkMCProfile:(NSString *)mcAccessToken callback:(Callback)callback {
    // The Minecraft access token is a JWT and carries its own expiry. The
    // previous fixed 24 hours were wrong: the token lives about an hour, so
    // the launcher believed it was still valid long after it had expired.
    long long expiry = [PocketJTokenStore expiryForAccessToken:mcAccessToken fallback:3600];
    self.authData[@"expiresAt"] = @(expiry);

    callback(localize(@"login.msa.progress.checkMCProfile", nil), YES);

    NSDictionary *headers = @{
        @"Authorization": [NSString stringWithFormat:@"Bearer %@", mcAccessToken]
    };
    AFHTTPSessionManager *manager = AFHTTPSessionManager.manager;
    manager.requestSerializer = AFJSONRequestSerializer.serializer;
    [manager GET:@"https://api.minecraftservices.com/minecraft/profile" parameters:nil headers:headers progress:nil success:^(NSURLSessionDataTask *task, NSDictionary *response) {
        NSString *uuid = response[@"id"];
        self.authData[@"profileId"] = [NSString stringWithFormat:@"%@-%@-%@-%@-%@",
            [uuid substringWithRange:NSMakeRange(0, 8)],
            [uuid substringWithRange:NSMakeRange(8, 4)],
            [uuid substringWithRange:NSMakeRange(12, 4)],
            [uuid substringWithRange:NSMakeRange(16, 4)],
            [uuid substringWithRange:NSMakeRange(20, 12)]
        ];
        NSArray *skins = response[@"skins"];
        NSString *skinTextureURL =
            [skins.firstObject isKindOfClass:NSDictionary.class]
                ? skins.firstObject[@"url"] : nil;
        if (skinTextureURL.length > 0) {
            self.authData[@"skinTextureURL"] =
                [skinTextureURL stringByReplacingOccurrencesOfString:@"http://"
                                                          withString:@"https://"];
        }
        // Keep profilePicURL from the official Xbox profile response. Do not
        // replace it with a launcher-generated or third-party rendered head.
        self.authData[@"oldusername"] = self.authData[@"username"];
        self.authData[@"username"] = response[@"name"];
        callback(nil, [self saveChanges]);
    } failure:^(NSURLSessionDataTask *task, NSError *error) {
        NSData *errorData = error.userInfo[AFNetworkingOperationFailingURLResponseDataErrorKey];
        NSDictionary *errorDict = [NSJSONSerialization JSONObjectWithData: errorData options:kNilOptions error:nil];
        if ([errorDict[@"error"] isEqualToString:@"NOT_FOUND"]) {
            // If there is no profile, use the Xbox gamertag as username with Demo mode
            self.authData[@"profileId"] = @"00000000-0000-0000-0000-000000000000";
            self.authData[@"username"] = [NSString stringWithFormat:@"Demo.%@", self.authData[@"xboxGamertag"]];

            if ([self saveChanges]) {
                callback(@"DEMO", YES);
                callback(nil, YES);
            } else {
                callback(nil, NO);
            }
            return;
        }

        callback(error, NO);
    }];
}

- (void)loginWithCallback:(Callback)callback {
    [self acquireAccessToken:self.authData[@"input"] refresh:NO callback:callback];
}

- (void)refreshTokenWithCallback:(Callback)callback {
    NSDictionary *tokens = self.tokenData;
    if (!tokens.count) {
        // Either the account never stored a token, or the keychain cannot be
        // read because the device has not been unlocked since the restart.
        // A locked keychain is not a failure of the account, so it must not
        // raise an error dialog.
        NSString *reason = [PocketJTokenStore lastFailureReason];
        BOOL locked = [reason isEqualToString:@"locked"];
        if (locked) {
            NSLog(@"[MicrosoftAuthenticator] The keychain is locked, the refresh is postponed.");
            callback(nil, YES);
            return;
        }
        self.authData[@"pjNeedsRelogin"] = @YES;
        [super saveChanges];
        showDialog(localize(@"Error", nil), localize(@"localization.error.keychain_load", nil));
        callback(nil, YES);
        return;
    }
    self.authData[@"pjNeedsRelogin"] = @NO;
    // The refresh can finish without touching the network when the token is
    // still valid, so it reports a step of its own.
    callback(localize(@"login.msa.progress.validate", nil), YES);

    NSString *accessToken = tokens[@"accessToken"];
    NSString *refreshToken = tokens[@"refreshToken"];
    long long expiresAt = [PocketJTokenStore expiryForAccessToken:accessToken
        fallback:[self.authData[@"expiresAt"] longValue]];
    self.authData[@"expiresAt"] = @(expiresAt);
    BOOL expired = [NSDate.date timeIntervalSince1970] >= (NSTimeInterval)expiresAt;

    if (!expired) {
        // The access token may still work. Microsoft rotates the refresh
        // token, so spending it while the old token is alive can invalidate
        // the account. Check the token before it is thrown away.
        [self validateAccessToken:accessToken completion:^(PJTokenValidation outcome) {
            self.authData[@"accessToken"] = accessToken;
            self.authData[@"msaRefreshToken"] = refreshToken;
            if (outcome == PJTokenValidationRejected) {
                [self acquireAccessToken:refreshToken refresh:YES callback:callback];
                return;
            }
            if (outcome == PJTokenValidationUnreachable) {
                // A transport failure says nothing about the credential. The
                // token has not expired, so it is kept and the refresh token
                // is not spent on a guess.
                NSLog(@"[MicrosoftAuthenticator] Could not validate the token, keeping it.");
                callback(nil, YES);
                return;
            }
            if ([self.authData[@"skinTextureURL"] length] == 0) {
                // Upgrade older saved accounts by fetching the official
                // Minecraft skin texture.
                [self checkMCProfile:accessToken callback:callback];
                return;
            }
            [self saveChanges];
            callback(nil, YES);
        }];
        return;
    }
    [self acquireAccessToken:refreshToken refresh:YES callback:callback];
}

/// Ask Minecraft whether the access token still works. A token that is not
/// expired can be rejected earlier, for example after a password change.
///
/// A transport failure is not a rejection: the refresh token must not be spent
/// because a request timed out.
- (void)validateAccessToken:(NSString *)accessToken
                 completion:(void (^)(PJTokenValidation outcome))completion {
    if (!accessToken.length) {
        completion(PJTokenValidationRejected);
        return;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:
        [NSURL URLWithString:@"https://api.minecraftservices.com/minecraft/profile"]];
    [request setValue:[NSString stringWithFormat:@"Bearer %@", accessToken]
        forHTTPHeaderField:@"Authorization"];
    request.timeoutInterval = 15;
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class]
                ? [(NSHTTPURLResponse *)response statusCode] : 0;
            PJTokenValidation outcome = PJTokenValidationUnreachable;
            if (!error) {
                outcome = status == 200 ? PJTokenValidationValid
                                        : PJTokenValidationRejected;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(outcome);
            });
        }];
    [task resume];
}

- (BOOL)saveChanges {
    // A metadata-only save carries no token, for example when the account is
    // marked as needing a new sign-in. Writing the keychain in that case
    // would fail and raise a dialog for nothing.
    NSString *accessToken = self.authData[@"accessToken"];
    NSString *refreshToken = self.authData[@"msaRefreshToken"];
    if (accessToken.length || refreshToken.length) {
        BOOL savedToKeychain = [self setAccessToken:accessToken refreshToken:refreshToken];
        if (!savedToKeychain) {
            showDialog(localize(@"Error", nil), localize(@"localization.error.keychain_save", nil));
            return NO;
        }
    }
    [self.authData removeObjectsForKeys:@[@"accessToken", @"msaRefreshToken"]];
    return [super saveChanges];
}

#pragma mark Token store

+ (NSDictionary *)tokenDataOfProfile:(NSString *)profile {
    // The tokens are stored under the stable storage key. Accounts that were
    // saved before the key was unified still use the raw Xbox user id.
    NSDictionary *tokens = [PocketJTokenStore tokensForStorageKey:profile];
    if (tokens.count) return tokens;
    if ([profile hasPrefix:@"microsoft__"]) {
        NSString *legacy = [profile substringFromIndex:@"microsoft__".length];
        if ([PocketJTokenStore migrateTokensFromKey:legacy
                                        serviceName:@"AccountToken"
                                      toStorageKey:profile]) {
            return [PocketJTokenStore tokensForStorageKey:profile];
        }
    }
    return nil;
}

+ (void)clearTokenDataOfProfile:(NSString *)profile {
    [PocketJTokenStore removeTokensForStorageKey:profile];
}

- (BOOL)setAccessToken:(NSString *)accessToken refreshToken:(NSString *)refreshToken {
    if (!accessToken || !refreshToken) {
        NSDebugLog(@"[MicrosoftAuthenticator] BUG: nil accessToken:%d, refreshToken:%d", !accessToken, !refreshToken);
        return NO;
    }
    NSString *storageKey = [BaseAuthenticator storageKeyForAuthData:self.authData];
    return [PocketJTokenStore storeTokens:@{@"accessToken": accessToken,
                                            @"refreshToken": refreshToken}
                            forStorageKey:storageKey];
}

- (NSDictionary *)tokenData {
    NSString *storageKey = [BaseAuthenticator storageKeyForAuthData:self.authData];
    NSDictionary *tokens = [PocketJTokenStore tokensForStorageKey:storageKey];
    if (tokens.count) return tokens;
    // Move the tokens of an account that was saved before the key was
    // unified.
    NSString *legacy = self.authData[@"xuid"];
    if (legacy.length && [PocketJTokenStore migrateTokensFromKey:legacy
                                                       serviceName:@"AccountToken"
                                                     toStorageKey:storageKey]) {
        return [PocketJTokenStore tokensForStorageKey:storageKey];
    }
    return nil;
}

@end
