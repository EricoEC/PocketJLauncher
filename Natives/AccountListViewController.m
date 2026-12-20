#include "PocketJEnvironment.h"
#import <AuthenticationServices/AuthenticationServices.h>
#import <objc/runtime.h>

#import "authenticator/BaseAuthenticator.h"
#import "PocketJSymbols.h"
#import "authenticator/PocketJTokenStore.h"
#import "authenticator/YggdrasilAuthenticator.h"
#import "AccountListViewController.h"
#import "AFNetworking.h"
#import "LauncherPreferences.h"
#import "ModernUITheme.h"
#import "UIImageView+AFNetworking.h"
#import "ios_uikit_bridge.h"
#import "utils.h"

/// The state of the sign-in token of an account.
typedef NS_ENUM(NSInteger, PJAccountTokenState) {
    PJAccountTokenStateOffline = 0,
    PJAccountTokenStateValid,
    PJAccountTokenStateExpiringSoon,
    PJAccountTokenStateExpired,
    PJAccountTokenStateNeedsRelogin,
    PJAccountTokenStateUnavailable,
};

static NSString *const PJAccountTokenStateKey = @"_tokenState";
static NSString *const PJAccountTokenDetailKey = @"_tokenDetail";

@interface AccountListViewController()<ASWebAuthenticationPresentationContextProviding>

@property(nonatomic, strong) NSMutableArray *accountList;
@property(nonatomic) ASWebAuthenticationSession *authVC;
/// Accounts whose token is being refreshed right now.
@property(nonatomic) NSMutableSet<NSString *> *refreshingKeys;
/// The step the refresh of an account is on, for example
/// "正在获取 XSTS". The row shows it while the refresh runs.
@property(nonatomic) NSMutableDictionary<NSString *, NSString *> *refreshSteps;
/// The profile the account had before a re-sign-in, so a different profile is
/// never accepted silently.
@property(nonatomic, copy) NSString *reloginProfileID;

- (void)refreshTokenStates;
- (NSArray<NSDictionary *> *)refreshableAccounts;
- (PJAccountTokenState)tokenStateForAccount:(NSDictionary *)account;
- (NSString *)detailForTokenState:(PJAccountTokenState)state;
- (UIColor *)colorForTokenState:(PJAccountTokenState)state;
- (void)refreshAccount:(NSString *)key;
- (void)refreshAccount:(NSString *)key notify:(BOOL)notify;
- (void)selectAccount:(NSDictionary *)account;
- (void)deleteAccountAtIndexPath:(NSIndexPath *)indexPath;
- (void)reloginAccount:(NSDictionary *)account;
- (NSMutableDictionary *)accountForKey:(NSString *)key;
- (void)saveAccountDictionary:(NSDictionary *)account key:(NSString *)key;

@end

static UIImage *PLCropSkinTile(CGImageRef source, CGFloat unit,
                               CGFloat x, CGFloat y) {
    CGImageRef tile = CGImageCreateWithImageInRect(
        source, CGRectMake(x * unit, y * unit, 8 * unit, 8 * unit));
    if (!tile) return nil;
    UIImage *image = [UIImage imageWithCGImage:tile scale:1
                                   orientation:UIImageOrientationUp];
    CGImageRelease(tile);
    return image;
}

static void PLDrawSkinTile(CGContextRef context, UIImage *tile,
                           CGPoint topLeft, CGPoint topRight,
                           CGPoint bottomLeft, CGFloat shade) {
    if (!context || !tile) return;
    CGPoint bottomRight = CGPointMake(
        topRight.x + bottomLeft.x - topLeft.x,
        topRight.y + bottomLeft.y - topLeft.y);
    UIBezierPath *face = [UIBezierPath bezierPath];
    [face moveToPoint:topLeft];
    [face addLineToPoint:topRight];
    [face addLineToPoint:bottomRight];
    [face addLineToPoint:bottomLeft];
    [face closePath];

    CGContextSaveGState(context);
    CGContextSetAllowsAntialiasing(context, NO);
    CGContextSetShouldAntialias(context, NO);
    [face addClip];
    CGAffineTransform transform = CGAffineTransformMake(
        (topRight.x - topLeft.x) / 8.0,
        (topRight.y - topLeft.y) / 8.0,
        (bottomLeft.x - topLeft.x) / 8.0,
        (bottomLeft.y - topLeft.y) / 8.0,
        topLeft.x, topLeft.y);
    CGContextConcatCTM(context, transform);
    [tile drawInRect:CGRectMake(0, 0, 8, 8)];
    CGContextRestoreGState(context);

    if (shade > 0) {
        CGContextSaveGState(context);
        CGContextSetAllowsAntialiasing(context, NO);
        CGContextSetShouldAntialias(context, NO);
        [face addClip];
        [[UIColor colorWithWhite:0 alpha:shade] setFill];
        UIRectFillUsingBlendMode(face.bounds, kCGBlendModeSourceAtop);
        CGContextRestoreGState(context);
    }
}

@implementation AccountListViewController

+ (UIImage *)normalizedAvatar:(UIImage *)image {
    if (!image) return nil;
    const CGFloat side = 40.0;
    CGSize source = image.size;
    if (source.width <= 0 || source.height <= 0) return image;
    CGFloat scale = MIN(side / source.width, side / source.height);
    CGSize drawSize =
        CGSizeMake(source.width * scale, source.height * scale);
    CGRect drawRect = CGRectMake((side - drawSize.width) / 2.0,
        (side - drawSize.height) / 2.0, drawSize.width, drawSize.height);
    UIGraphicsImageRendererFormat *format =
        [UIGraphicsImageRendererFormat preferredFormat];
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side)
                                               format:format];
    return [renderer imageWithActions:
        ^(UIGraphicsImageRendererContext *context) {
            CGContextSetInterpolationQuality(context.CGContext,
                                              kCGInterpolationNone);
            [image drawInRect:drawRect];
        }];
}

+ (NSString *)avatarCachePathForIdentity:(NSString *)identity {
    NSString *key = identity.length ? identity : @"account";
    NSCharacterSet *allowed = NSCharacterSet.alphanumericCharacterSet;
    NSMutableString *safe = [NSMutableString string];
    for (NSUInteger index = 0; index < key.length; index++) {
        unichar character = [key characterAtIndex:index];
        if ([allowed characterIsMember:character]) {
            [safe appendFormat:@"%C", character];
        } else {
            [safe appendString:@"_"];
        }
    }
    NSString *directory = [NSString stringWithFormat:
        @"%s/accounts/avatars", PocketJGetEnv("POCKETJ_HOME")];
    [NSFileManager.defaultManager createDirectoryAtPath:directory
                            withIntermediateDirectories:YES
                                             attributes:nil error:nil];
    return [directory stringByAppendingPathComponent:
        [[safe stringByAppendingString:@"_minecraft_3d"]
            stringByAppendingPathExtension:@"png"]];
}

+ (NSString *)legacyAvatarCachePathForIdentity:(NSString *)identity {
    NSString *path = [self avatarCachePathForIdentity:identity];
    return [path stringByReplacingOccurrencesOfString:@"_minecraft_3d.png"
                                           withString:@"_minecraft.png"];
}

+ (NSString *)oldOfficialAvatarCachePathForIdentity:(NSString *)identity {
    NSString *path = [self avatarCachePathForIdentity:identity];
    return [path stringByReplacingOccurrencesOfString:@"_minecraft_3d.png"
                                           withString:@"_official.png"];
}

+ (NSString *)avatarCachePathForAccount:(NSDictionary *)account {
    return [self avatarCachePathForIdentity:
        [BaseAuthenticator storageKeyForAuthData:account]];
}

+ (NSArray<NSString *> *)avatarCacheIdentitiesForAccount:(NSDictionary *)account {
    NSMutableOrderedSet<NSString *> *identities = [NSMutableOrderedSet orderedSet];
    NSString *storageKey = [BaseAuthenticator storageKeyForAuthData:account];
    if (storageKey.length) [identities addObject:storageKey];
    for (NSString *field in @[@"xuid", @"profileId", @"username", @"oldusername"]) {
        NSString *value = account[field];
        if (![value isKindOfClass:NSString.class] || value.length == 0) continue;
        [identities addObject:value];
        [identities addObject:[@"microsoft__" stringByAppendingString:value]];
        [identities addObject:[@"local__" stringByAppendingString:value]];
    }
    return identities.array;
}

+ (UIImage *)cachedAvatarForAccount:(NSDictionary *)account {
    NSString *canonicalPath = [self avatarCachePathForAccount:account];
    for (NSString *identity in [self avatarCacheIdentitiesForAccount:account]) {
        NSArray *paths = @[
            [self avatarCachePathForIdentity:identity],
            [self legacyAvatarCachePathForIdentity:identity],
            [self oldOfficialAvatarCachePathForIdentity:identity]
        ];
        for (NSString *candidatePath in paths) {
            NSData *data = [NSData dataWithContentsOfFile:candidatePath];
            UIImage *avatar = data ? [UIImage imageWithData:data] : nil;
            if (!avatar) continue;
            avatar = [self normalizedAvatar:avatar];
            // Only migrate another identity's 3D cache. Old flat avatars stay
            // as an offline fallback until a fresh skin produces a 3D head.
            if (![candidatePath isEqualToString:canonicalPath] &&
                [candidatePath hasSuffix:@"_minecraft_3d.png"]) {
                NSData *png = UIImagePNGRepresentation(avatar);
                if (png.length) {
                    [png writeToFile:canonicalPath options:NSDataWritingAtomic error:nil];
                }
            }
            return avatar;
        }
    }
    return nil;
}

/// YES when the cached avatar of an account is younger than six hours.
+ (BOOL)avatarCacheIsFreshForAccount:(NSDictionary *)account {
    NSString *path = [self avatarCachePathForAccount:account];
    NSDictionary *attributes = [NSFileManager.defaultManager
        attributesOfItemAtPath:path error:NULL];
    NSDate *modified = attributes[NSFileModificationDate];
    if (!modified) return NO;
    return [NSDate.date timeIntervalSinceDate:modified] < 6 * 60 * 60;
}

+ (void)cacheAvatar:(UIImage *)image forAccount:(NSDictionary *)account {
    image = [self normalizedAvatar:image];
    NSData *png = image ? UIImagePNGRepresentation(image) : nil;
    if (png.length > 0 && account) {
        [png writeToFile:[self avatarCachePathForAccount:account]
                 options:NSDataWritingAtomic error:nil];
    }
}

- (NSDictionary *)accountForStorageKey:(NSString *)storageKey {
    for (NSDictionary *account in self.accountList) {
        if ([[self accountKey:account] isEqualToString:storageKey]) {
            return account;
        }
    }
    return nil;
}

+ (UIImage *)minecraftHeadFromSkin:(UIImage *)skin {
    CGImageRef source = skin.CGImage;
    if (!source || CGImageGetWidth(source) < 64 ||
        CGImageGetHeight(source) < 32) {
        return skin;
    }

    CGFloat unit = (CGFloat)CGImageGetWidth(source) / 64.0;
    UIImage *top = PLCropSkinTile(source, unit, 8, 0);
    UIImage *front = PLCropSkinTile(source, unit, 8, 8);
    UIImage *right = PLCropSkinTile(source, unit, 0, 8);
    UIImage *hatTop = PLCropSkinTile(source, unit, 40, 0);
    UIImage *hatFront = PLCropSkinTile(source, unit, 40, 8);
    UIImage *hatRight = PLCropSkinTile(source, unit, 32, 8);
    if (!top || !front || !right) return skin;

    // Isometric cube matching the common launcher avatar: top, front and
    // right faces remain crisp, while the translucent hat layer sits slightly
    // outside the base head instead of being flattened into the face.
    CGSize outputSize = CGSizeMake(51, 51);
    UIGraphicsBeginImageContextWithOptions(outputSize, NO, 0);
    CGContextRef context = UIGraphicsGetCurrentContext();
    CGContextSetInterpolationQuality(context, kCGInterpolationNone);
    CGContextSetAllowsAntialiasing(context, NO);
    CGContextSetShouldAntialias(context, NO);

    PLDrawSkinTile(context, top,
        CGPointMake(3, 12), CGPointMake(25, 2), CGPointMake(25, 22), 0.02);
    PLDrawSkinTile(context, right,
        CGPointMake(25, 22), CGPointMake(47, 12), CGPointMake(25, 48), 0.16);
    PLDrawSkinTile(context, front,
        CGPointMake(3, 12), CGPointMake(25, 22), CGPointMake(3, 38), 0.03);

    PLDrawSkinTile(context, hatTop,
        CGPointMake(1, 11), CGPointMake(25, 0),
        CGPointMake(25, 23), 0.02);
    PLDrawSkinTile(context, hatRight,
        CGPointMake(25, 23), CGPointMake(49, 12),
        CGPointMake(25, 50), 0.16);
    PLDrawSkinTile(context, hatFront,
        CGPointMake(1, 11), CGPointMake(25, 23),
        CGPointMake(1, 38), 0.03);

    UIImage *head = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return head ?: skin;
}

+ (void)loadBestAvatarForAccount:(NSDictionary *)account
                      completion:(void (^)(UIImage *avatar))completion {
    UIImage *cached = [self cachedAvatarForAccount:account];
    if (cached && completion) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(cached); });
    }
    // A fresh cache is good enough. Refreshing the avatar on every cell made
    // the list fire two requests per online account on every reload.
    if (cached && [self avatarCacheIsFreshForAccount:account]) return;
    void (^deliver)(UIImage *) = ^(UIImage *image) {
        if (!image) return;
        image = [self normalizedAvatar:image];
        [self cacheAvatar:image forAccount:account];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(image);
        });
    };
    void (^loadSkin)(NSString *) = ^(NSString *skinURL) {
        skinURL = [self secureSkinURL:skinURL];
        NSURL *url = [NSURL URLWithString:skinURL];
        if (!url) return;
        [[[NSURLSession sharedSession] dataTaskWithURL:url
            completionHandler:^(NSData *data, NSURLResponse *response,
                                NSError *error) {
                UIImage *skin = data ? [UIImage imageWithData:data] : nil;
                UIImage *head = skin ? [self minecraftHeadFromSkin:skin] : nil;
                if (head) deliver(head);
            }] resume];
    };

    NSString *savedSkinURL = account[@"skinTextureURL"];
    NSString *profileId = [account[@"profileId"]
        stringByReplacingOccurrencesOfString:@"-" withString:@""];
    if (profileId.length != 32) {
        loadSkin(savedSkinURL);
        return;
    }

    // Refresh the official Minecraft skin on every launcher session. Failure
    // never touches the on-disk avatar; the saved skin URL remains a fallback.
    BOOL thirdParty=[account[@"accountType"] isEqual:@"yggdrasil"];
    NSString *endpoint=thirdParty ? [[YggdrasilAuthenticator normalizedServer:account[@"authServer"]] stringByAppendingFormat:@"sessionserver/session/minecraft/profile/%@",profileId]
        : [NSString stringWithFormat:@"https://sessionserver.mojang.com/session/minecraft/profile/%@",profileId];
    NSURL *profileURL = [NSURL URLWithString:endpoint];
    [[[NSURLSession sharedSession] dataTaskWithURL:profileURL
        completionHandler:^(NSData *data, NSURLResponse *response,
                            NSError *error) {
            NSDictionary *profile = data ? [NSJSONSerialization
                JSONObjectWithData:data options:0 error:nil] : nil;
            if (![profile isKindOfClass:NSDictionary.class]) profile=nil;
            NSString *encoded = nil;
            NSArray *properties=[profile[@"properties"] isKindOfClass:NSArray.class] ? profile[@"properties"]:@[];
            for (NSDictionary *property in properties) {
                if (![property isKindOfClass:NSDictionary.class]) continue;
                if ([property[@"name"] isEqualToString:@"textures"]) {
                    encoded = property[@"value"];
                    break;
                }
            }
            NSData *decoded = [[NSData alloc]
                initWithBase64EncodedString:encoded ?: @""
                options:NSDataBase64DecodingIgnoreUnknownCharacters];
            NSDictionary *textures = decoded ? [NSJSONSerialization
                JSONObjectWithData:decoded options:0 error:nil] : nil;
            NSString *freshSkinURL = textures[@"textures"][@"SKIN"][@"url"];
            if (freshSkinURL.length) {
                loadSkin(freshSkinURL);
            } else {
                loadSkin(savedSkinURL);
            }
        }] resume];
}

+ (NSString *)secureSkinURL:(NSString *)skinURL {
    if (skinURL.length == 0) {
        return nil;
    }
    return [skinURL stringByReplacingOccurrencesOfString:@"http://"
                                              withString:@"https://"];
}

- (void)loadSkinURL:(NSString *)skinURL
            forCell:(UITableViewCell *)cell
         accountKey:(NSString *)accountKey
        placeholder:(UIImage *)placeholder {
    NSString *secureURL = [AccountListViewController secureSkinURL:skinURL];
    NSURL *url = [NSURL URLWithString:secureURL];
    if (url == nil) {
        cell.imageView.image = placeholder;
        return;
    }

    NSURLRequest *request = [NSURLRequest requestWithURL:url
        cachePolicy:NSURLRequestReturnCacheDataElseLoad
        timeoutInterval:15];
    __weak UITableViewCell *weakCell = cell;
    [cell.imageView setImageWithURLRequest:request
        placeholderImage:placeholder
        success:^(NSURLRequest *request, NSHTTPURLResponse *response,
                  UIImage *image) {
            UITableViewCell *strongCell = weakCell;
            if (strongCell &&
                [[objc_getAssociatedObject(strongCell,
                    @"AccountStorageKey") description]
                    isEqualToString:accountKey]) {
                strongCell.imageView.image =
                    [AccountListViewController normalizedAvatar:
                        [AccountListViewController minecraftHeadFromSkin:image]];
                [AccountListViewController
                    cacheAvatar:strongCell.imageView.image
                    forAccount:[self accountForStorageKey:accountKey]];
                [strongCell setNeedsLayout];
            }
        }
        failure:^(NSURLRequest *request, NSHTTPURLResponse *response,
                  NSError *error) {
            NSLog(@"[AccountAvatar] Failed to load official skin for %@: %@",
                accountKey, error.localizedDescription);
        }];
}

- (void)loadRenderedHeadURL:(NSString *)headURL
                    forCell:(UITableViewCell *)cell
                 accountKey:(NSString *)accountKey
                placeholder:(UIImage *)placeholder {
    NSURL *url = [NSURL URLWithString:headURL];
    if (url == nil) {
        cell.imageView.image = placeholder;
        return;
    }

    NSURLRequest *request = [NSURLRequest requestWithURL:url
        cachePolicy:NSURLRequestReturnCacheDataElseLoad
        timeoutInterval:15];
    __weak UITableViewCell *weakCell = cell;
    [cell.imageView setImageWithURLRequest:request
        placeholderImage:placeholder
        success:^(NSURLRequest *request, NSHTTPURLResponse *response,
                  UIImage *image) {
            UITableViewCell *strongCell = weakCell;
            if (strongCell &&
                [[objc_getAssociatedObject(strongCell,
                    @"AccountStorageKey") description]
                    isEqualToString:accountKey]) {
                strongCell.imageView.image =
                    [AccountListViewController normalizedAvatar:image];
                [AccountListViewController cacheAvatar:image
                    forAccount:[self accountForStorageKey:accountKey]];
                [strongCell setNeedsLayout];
            }
        }
        failure:^(NSURLRequest *request, NSHTTPURLResponse *response,
                  NSError *error) {
            NSLog(@"[AccountAvatar] Failed to load rendered head for %@: %@",
                accountKey, error.localizedDescription);
        }];
}

- (void)fetchOfficialSkinForAccount:(NSMutableDictionary *)account
                                cell:(UITableViewCell *)cell
                          accountKey:(NSString *)accountKey
                         placeholder:(UIImage *)placeholder {
    NSString *profileId =
        [account[@"profileId"] stringByReplacingOccurrencesOfString:@"-"
                                                         withString:@""];
    if (profileId.length != 32) {
        cell.imageView.image = placeholder;
        return;
    }

    NSString *endpoint = [NSString stringWithFormat:
        @"https://sessionserver.mojang.com/session/minecraft/profile/%@",
        profileId];
    __weak typeof(self) weakSelf = self;
    [AFHTTPSessionManager.manager GET:endpoint parameters:nil headers:nil
        progress:nil
        success:^(NSURLSessionDataTask *task, NSDictionary *response) {
            NSString *encodedTextures = nil;
            for (NSDictionary *property in response[@"properties"]) {
                if ([property[@"name"] isEqualToString:@"textures"]) {
                    encodedTextures = property[@"value"];
                    break;
                }
            }
            NSData *decoded = [[NSData alloc]
                initWithBase64EncodedString:encodedTextures ?: @""
                options:NSDataBase64DecodingIgnoreUnknownCharacters];
            NSDictionary *textures = decoded
                ? [NSJSONSerialization JSONObjectWithData:decoded
                    options:0 error:nil] : nil;
            NSString *skinURL =
                textures[@"textures"][@"SKIN"][@"url"];
            skinURL = [AccountListViewController secureSkinURL:skinURL];
            if (skinURL.length == 0) {
                return;
            }

            account[@"skinTextureURL"] = skinURL;
            NSMutableDictionary *savedAccount = account.mutableCopy;
            [savedAccount removeObjectForKey:@"_sourceFile"];
            NSString *path = [NSString stringWithFormat:
                @"%s/accounts/%@.json", PocketJGetEnv("POCKETJ_HOME"), accountKey];
            NSError *saveError = saveJSONToFile(savedAccount, path);
            if (saveError) {
                NSLog(@"[AccountAvatar] Failed to cache skin URL for %@: %@",
                    accountKey, saveError.localizedDescription);
            }
            [weakSelf loadSkinURL:skinURL forCell:cell
                accountKey:accountKey placeholder:placeholder];
        }
        failure:^(NSURLSessionDataTask *task, NSError *error) {
            NSLog(@"[AccountAvatar] Failed to fetch official profile for %@: %@",
                accountKey, error.localizedDescription);
        }];
}

- (void)viewDidLoad {
    [super viewDidLoad];

    if (self.accountList == nil) {
        self.accountList = [NSMutableArray array];
    } else {
        [self.accountList removeAllObjects];
    }

    // List accounts
    NSString *listPath = [NSString stringWithFormat:@"%s/accounts", PocketJGetEnv("POCKETJ_HOME")];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray *files = [fm contentsOfDirectoryAtPath:listPath error:nil];
    for(NSString *file in files) {
        NSString *path = [listPath stringByAppendingPathComponent:file];
        BOOL isDir = NO;
        [fm fileExistsAtPath:path isDirectory:(&isDir)];
        if(!isDir && [file hasSuffix:@".json"]) {
            NSMutableDictionary *account =
                [parseJSONFromFile(path) mutableCopy];
            if (account[@"NSErrorObject"]) {
                continue;
            }
            NSString *storageKey =
                [BaseAuthenticator storageKeyForAuthData:account];
            account[@"storageKey"] = storageKey;
            account[@"accountType"] =
                [storageKey hasPrefix:@"yggdrasil__"] ? @"yggdrasil" : ([storageKey hasPrefix:@"microsoft__"] ? @"microsoft" : @"local");
            account[@"_sourceFile"] = file;
            [self addOrReplaceAccount:account];
        }
    }

    if (self.refreshingKeys == nil) {
        self.refreshingKeys = [NSMutableSet set];
    }
    if (self.refreshSteps == nil) {
        self.refreshSteps = [NSMutableDictionary dictionary];
    }
    [self refreshTokenStates];

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    self.title = localize(@"账户", nil);
    [ModernUITheme styleController:self];
    [ModernUITheme styleTableView:self.tableView];

    self.refreshControl = [UIRefreshControl new];
    [self.refreshControl addTarget:self
                            action:@selector(refreshAllAccounts:)
                  forControlEvents:UIControlEventValueChanged];
    self.tableView.refreshControl = self.refreshControl;
}

#pragma mark - Token state

/// The token state of an account, computed from its saved expiry and the
/// keychain. The state is shown next to the account so the user can tell a
/// working account from one that has to be signed in again.
- (PJAccountTokenState)tokenStateForAccount:(NSDictionary *)account {
    NSString *kind = account[@"accountType"];
    if (![kind isEqual:@"microsoft"] && ![kind isEqual:@"yggdrasil"]) {
        return PJAccountTokenStateOffline;
    }
    if ([account[@"pjNeedsRelogin"] boolValue]) {
        return PJAccountTokenStateNeedsRelogin;
    }
    NSDictionary *tokens = [BaseAuthenticator
        tokenDataOfProfile:[self accountKey:account]];
    if (![tokens[@"accessToken"] length] || ([kind isEqual:@"microsoft"] && ![tokens[@"refreshToken"] length])) {
        NSString *reason = [PocketJTokenStore lastFailureReason];
        if (reason && ![reason isEqual:@"missing"] && ![reason isEqual:@"unreadable"]) return PJAccountTokenStateUnavailable;
        return PJAccountTokenStateNeedsRelogin;
    }
    long long expiresAt = [account[@"expiresAt"] longLongValue];
    if (expiresAt <= 0) {
        // A third party account does not publish an expiry; the token is
        // valid until the server rejects it.
        return PJAccountTokenStateValid;
    }
    NSTimeInterval remaining = (NSTimeInterval)expiresAt - NSDate.date.timeIntervalSince1970;
    if (remaining <= 0) return PJAccountTokenStateExpired;
    if (remaining < 3600) return PJAccountTokenStateExpiringSoon;
    return PJAccountTokenStateValid;
}

- (NSString *)detailForTokenState:(PJAccountTokenState)state {
    switch (state) {
        case PJAccountTokenStateUnavailable: return localize(@"钥匙串暂不可用", nil);
        case PJAccountTokenStateValid: return localize(@"令牌有效", nil);
        case PJAccountTokenStateExpiringSoon: return localize(@"即将过期", nil);
        case PJAccountTokenStateExpired: return localize(@"已过期", nil);
        case PJAccountTokenStateNeedsRelogin: return localize(@"需重新登录", nil);
        case PJAccountTokenStateOffline:
        default: break;
    }
    return localize(@"离线", nil);
}

- (UIColor *)colorForTokenState:(PJAccountTokenState)state {
    switch (state) {
        case PJAccountTokenStateUnavailable: return UIColor.systemOrangeColor;
        case PJAccountTokenStateValid: return UIColor.systemGreenColor;
        case PJAccountTokenStateExpiringSoon: return UIColor.systemOrangeColor;
        case PJAccountTokenStateExpired: return UIColor.systemOrangeColor;
        case PJAccountTokenStateNeedsRelogin: return UIColor.systemRedColor;
        case PJAccountTokenStateOffline:
        default: break;
    }
    return UIColor.secondaryLabelColor;
}

/// Recompute the token state of every account.
- (void)refreshTokenStates {
    for (NSUInteger index = 0; index < self.accountList.count; index++) {
        NSMutableDictionary *account = [self.accountList[index] mutableCopy];
        PJAccountTokenState state = [self tokenStateForAccount:account];
        account[PJAccountTokenStateKey] = @(state);
        account[PJAccountTokenDetailKey] = [self detailForTokenState:state];
        self.accountList[index] = account;
    }
}

/// The accounts that can be refreshed automatically.
- (NSArray<NSDictionary *> *)refreshableAccounts {
    NSMutableArray *result = [NSMutableArray array];
    for (NSDictionary *account in self.accountList) {
        PJAccountTokenState state = [account[PJAccountTokenStateKey] integerValue];
        if (state == PJAccountTokenStateExpired ||
            state == PJAccountTokenStateExpiringSoon) {
            [result addObject:account];
        }
    }
    return result;
}

- (NSString *)accountKey:(NSDictionary *)account {
    return account[@"storageKey"] ?:
        [BaseAuthenticator storageKeyForAuthData:account];
}

- (void)addOrReplaceAccount:(NSDictionary *)account {
    NSString *storageKey = [self accountKey:account];
    if ([storageKey hasPrefix:@"microsoft__"]) {
        NSIndexSet *stale = [self.accountList indexesOfObjectsPassingTest:
            ^BOOL(NSDictionary *candidate, NSUInteger index, BOOL *stop) {
                NSString *candidateKey = [self accountKey:candidate];
                if ([candidateKey hasPrefix:@"yggdrasil__"]) return NO;
                if ([candidateKey isEqualToString:storageKey]) return NO;
                BOOL candidateIsMicrosoft =
                    [candidateKey hasPrefix:@"microsoft__"] ||
                    [candidate[@"expiresAt"] longLongValue] > 0 ||
                    [candidate[@"xuid"] length] > 0 ||
                    [candidate[@"xboxGamertag"] length] > 0;
                if (!candidateIsMicrosoft) return NO;
                return ([account[@"xuid"] length] > 0 &&
                        [candidate[@"xuid"] isEqual:account[@"xuid"]]) ||
                    ([account[@"profileId"] length] > 0 &&
                        [candidate[@"profileId"] isEqual:account[@"profileId"]]) ||
                    ([account[@"oldusername"] length] > 0 &&
                        [candidate[@"username"] isEqual:account[@"oldusername"]]);
            }];
        if (stale.count) [self.accountList removeObjectsAtIndexes:stale];
    }
    NSUInteger existing = [self.accountList
        indexOfObjectPassingTest:
            ^BOOL(NSDictionary *candidate, NSUInteger index, BOOL *stop) {
                return [[self accountKey:candidate]
                    isEqualToString:storageKey];
            }];
    if (existing == NSNotFound) {
        [self.accountList addObject:account];
        return;
    }

    // Prefer the new identity-keyed file over its legacy username copy.
    NSString *expectedFile =
        [storageKey stringByAppendingPathExtension:@"json"];
    if (!account[@"_sourceFile"] ||
        [account[@"_sourceFile"] isEqualToString:expectedFile]) {
        // Authentication refreshes can omit optional profile fields while
        // offline. Merge instead of replacing so the last valid avatar URL and
        // identity metadata survive until a newer valid response arrives.
        NSMutableDictionary *merged = [self.accountList[existing] mutableCopy];
        [merged addEntriesFromDictionary:account];
        self.accountList[existing] = merged;
    }
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return MAX(self.accountList.count, 1);
    return 3;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return section == 0 ? localize(@"账户", nil) : localize(@"添加账户", nil);
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 1) {
        return localize(@"无需购买正版账号也可使用离线模式，游玩单人世界或允许离线验证的服务器；正版服务器和正版身份需要 Microsoft 账户，我们仍建议购买正版 Minecraft。", nil);
    }
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"cell"];

    if (cell == nil) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"cell"];
    }

    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;

    if (indexPath.section == 0 && self.accountList.count == 0) {
        cell.imageView.image = [UIImage pj_symbolNamed:@"person.crop.circle.badge.plus"];
        cell.textLabel.text = localize(@"还没有账户", nil);
        cell.detailTextLabel.text = localize(@"离线账户无需微软登录，可立即创建。", nil);
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        [ModernUITheme styleCell:cell destructive:NO];
        return cell;
    }

    if (indexPath.section == 1) {
        if (indexPath.row==2) {
            cell.imageView.image=[UIImage pj_symbolNamed:@"person.crop.circle.badge.checkmark"];
            cell.textLabel.text=localize(@"登录第三方账户",nil);
            cell.detailTextLabel.text=localize(@"LittleSkin / 自定义 Yggdrasil",nil);
            cell.accessoryType=UITableViewCellAccessoryDisclosureIndicator;
            [ModernUITheme styleCell:cell destructive:NO]; return cell;
        }
        BOOL offline = indexPath.row == 0;
        cell.imageView.image = [UIImage pj_symbolNamed:offline ? @"person.badge.plus" : @"globe"];
        cell.textLabel.text = offline ? localize(@"添加离线账户", nil) : localize(@"登录 Microsoft", nil);
        cell.detailTextLabel.text = offline ? localize(@"使用 Minecraft 用户名", nil) : localize(@"使用正版账户登录", nil);
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        [ModernUITheme styleCell:cell destructive:NO];
        return cell;
    }

    NSDictionary *selected = self.accountList[indexPath.row];
    // By default, display the saved username
    cell.textLabel.text = selected[@"username"];
    // The row keeps its original look. The token state is not drawn here; it
    // decides when to refresh and it is reported by the native swipe action
    // and the context menu.
    cell.detailTextLabel.attributedText = nil;
    if ([selected[@"username"] hasPrefix:@"Demo."]) {
        // Remove the prefix "Demo."
        cell.textLabel.text = [selected[@"username"] substringFromIndex:5];
        cell.detailTextLabel.text = localize(@"login.option.demo", nil);
    } else if ([[self accountKey:selected] hasPrefix:@"local__"]) {
        cell.detailTextLabel.text = localize(@"离线账户", nil);
    } else if ([selected[@"accountType"] isEqual:@"yggdrasil"]) {
        cell.detailTextLabel.text=[NSString stringWithFormat:@"Yggdrasil · %@",[NSURL URLWithString:selected[@"authServer"]].host ?: @""];
    } else {
        NSString *gamertag = selected[@"xboxGamertag"];
        cell.detailTextLabel.text = gamertag.length
            ? [NSString stringWithFormat:localize(@"Microsoft 正版账户 · %@", nil), gamertag]
            : localize(@"Microsoft 正版账户", nil);
    }

    cell.imageView.contentMode = UIViewContentModeScaleAspectFit;
    UIImage *placeholder =
        [AccountListViewController cachedAvatarForAccount:selected] ?:
        [UIImage imageNamed:@"DefaultAccount"];
    NSString *accountKey = [self accountKey:selected];
    objc_setAssociatedObject(cell, @"AccountStorageKey", accountKey,
        OBJC_ASSOCIATION_COPY_NONATOMIC);
    if ([accountKey hasPrefix:@"microsoft__"] || [accountKey hasPrefix:@"yggdrasil__"]) {
        cell.imageView.image = placeholder;
        [AccountListViewController loadBestAvatarForAccount:selected
            completion:^(UIImage *avatar) {
                if ([[objc_getAssociatedObject(cell, @"AccountStorageKey")
                        description] isEqualToString:accountKey]) {
                    cell.imageView.image = avatar;
                    [cell setNeedsLayout];
                }
            }];
    } else {
        NSString *profileURL = [selected[@"profilePicURL"]
            stringByReplacingOccurrencesOfString:@"\\/" withString:@"/"];
        [cell.imageView setImageWithURL:[NSURL URLWithString:profileURL]
            placeholderImage:placeholder];
    }

    NSString *selectedKey = getPrefObject(@"internal.selected_account");
    NSString *key = [self accountKey:selected];
    BOOL isCurrent = [key isEqualToString:selectedKey] ||
        [selected[@"username"] isEqualToString:selectedKey];
    if ([self.refreshingKeys containsObject:key]) {
        // The authentication runs five steps: access token, Xbox Live token,
        // XSTS, Minecraft token and the profile check. Show which one is
        // running instead of an unexplained spinner.
        NSString *step = self.refreshSteps[key];
        if (step.length) cell.detailTextLabel.text = step;
        UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc]
            initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        [spinner startAnimating];
        cell.accessoryView = spinner;
        cell.accessoryType = UITableViewCellAccessoryNone;
    } else {
        cell.accessoryView = nil;
        cell.accessoryType = isCurrent ? UITableViewCellAccessoryCheckmark
                                       : UITableViewCellAccessoryNone;
    }
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    [ModernUITheme styleCell:cell destructive:NO];

    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:NO];
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:indexPath];
    if (indexPath.section == 1) {
        if (indexPath.row == 0) {
            [self actionLoginLocal:cell];
        } else if (indexPath.row==2) {
            [self actionLoginYggdrasil:cell];
        } else {
            [self actionLoginMicrosoft:cell];
        }
        return;
    }
    if (self.accountList.count == 0) {
        return;
    }

    // Selecting an account used to block the table, spend the token and pop an
    // error dialog. Selecting is now instant: the token refresh runs in the
    // background and only updates the row.
    [self selectAccount:self.accountList[indexPath.row]];
}

/// Refresh one account in the background. A silent refresh only changes the
/// row; a refresh the user asked for reports a failure.
- (void)refreshAccount:(NSString *)key {
    [self refreshAccount:key notify:NO];
}

- (void)refreshAccount:(NSString *)key notify:(BOOL)notify {
    if (!key.length) return;
    @synchronized (self) {
        if ([self.refreshingKeys containsObject:key]) return;
        [self.refreshingKeys addObject:key];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.tableView reloadData];
    });
    BaseAuthenticator *auth = [BaseAuthenticator loadSavedName:key];
    if (!auth) {
        @synchronized (self) { [self.refreshingKeys removeObject:key]; }
        return;
    }
    __weak typeof(self) weakSelf = self;
    [auth refreshTokenWithCallback:^(id status, BOOL success) {
        if (success && [status isKindOfClass:NSString.class]) {
            // A step of the authentication, not the result.
            dispatch_async(dispatch_get_main_queue(), ^{
                typeof(self) strongSelf = weakSelf;
                if (!strongSelf) return;
                [strongSelf.refreshSteps setObject:(NSString *)status forKey:key];
                [strongSelf reloadRowForKey:key];
            });
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf) return;
            @synchronized (strongSelf) { [strongSelf.refreshingKeys removeObject:key]; }
            [strongSelf.refreshSteps removeObjectForKey:key];
            if (!success && [status isKindOfClass:NSError.class]) {
                NSError *error = status;
                if (error.userInfo[PocketJAuthCredentialExpiredKey]) {
                    NSMutableDictionary *updated = [strongSelf accountForKey:key];
                    if (updated) {
                        updated[@"pjNeedsRelogin"] = @YES;
                        [strongSelf saveAccountDictionary:updated key:key];
                    }
                    NSLog(@"[Account] %@ has to be signed in again.", key);
                    if (notify) {
                        showDialog(localize(@"需要重新登录", nil),
                            localize(@"该账户的登录已失效，长按账户选择「重新登录」。", nil));
                    }
                } else {
                    NSLog(@"[Account] Refresh of %@ failed: %@", key,
                        error.localizedDescription);
                    if (notify) {
                        showDialog(localize(@"刷新失败", nil),
                            error.localizedDescription ?: localize(@"请检查网络后重试。", nil));
                    }
                }
            } else if (success && notify) {
                // The refresh worked, there is nothing to report.
            }
            [strongSelf refreshTokenStates];
            [strongSelf.tableView reloadData];
        });
    }];
}

/// Refresh every account whose token is expired or about to expire.
- (void)refreshAllAccounts:(UIRefreshControl *)sender {
    [self refreshTokenStates];
    NSArray<NSDictionary *> *targets = [self refreshableAccounts];
    if (!targets.count) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [sender endRefreshing];
        });
        return;
    }
    __block NSUInteger remaining = targets.count;
    for (NSDictionary *account in targets) {
        NSString *key = [self accountKey:account];
        if ([self.refreshingKeys containsObject:key]) {
            if (--remaining == 0) [sender endRefreshing];
            continue;
        }
        BaseAuthenticator *auth = [BaseAuthenticator loadSavedName:key];
        if (!auth) {
            if (--remaining == 0) [sender endRefreshing];
            continue;
        }
        @synchronized (self) { [self.refreshingKeys addObject:key]; }
        [auth refreshTokenWithCallback:^(id status, BOOL success) {
            if (success && [status isKindOfClass:NSString.class]) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self.refreshSteps setObject:(NSString *)status forKey:key];
                    [self reloadRowForKey:key];
                });
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                @synchronized (self) { [self.refreshingKeys removeObject:key]; }
                [self.refreshSteps removeObjectForKey:key];
                if (--remaining == 0) {
                    [self refreshTokenStates];
                    [self.tableView reloadData];
                    [sender endRefreshing];
                }
            });
        }];
    }
    [self.tableView reloadData];
}

/// Reload the row of one account. The step text changes several times, so the
/// row is updated in place instead of reloading the table.
- (void)reloadRowForKey:(NSString *)key {
    for (NSUInteger index = 0; index < self.accountList.count; index++) {
        if (![[self accountKey:self.accountList[index]] isEqualToString:key]) continue;
        [self.tableView reloadRowsAtIndexPaths:
            @[[NSIndexPath indexPathForRow:index inSection:0]]
            withRowAnimation:UITableViewRowAnimationNone];
        return;
    }
    [self.tableView reloadData];
}

/// The stored dictionary of an account, mutable.
- (NSMutableDictionary *)accountForKey:(NSString *)key {
    for (NSUInteger index = 0; index < self.accountList.count; index++) {
        NSDictionary *account = self.accountList[index];
        if (![[self accountKey:account] isEqualToString:key]) continue;
        NSMutableDictionary *copy = [account mutableCopy];
        self.accountList[index] = copy;
        return copy;
    }
    return nil;
}

/// Write an account back to its file.
- (void)saveAccountDictionary:(NSDictionary *)account key:(NSString *)key {
    NSMutableDictionary *persisted = [account mutableCopy];
    [persisted removeObjectsForKeys:@[@"_sourceFile", @"accessToken", @"refreshToken", @"msaRefreshToken", @"clientToken"]];
    [persisted removeObjectForKey:PJAccountTokenStateKey];
    [persisted removeObjectForKey:PJAccountTokenDetailKey];
    NSString *path = [NSString stringWithFormat:@"%s/accounts/%@.json",
        PocketJGetEnv("POCKETJ_HOME"), key];
    NSError *error = saveJSONToFile(persisted, path);
    if (error) {
        NSLog(@"[Account] Could not save %@: %@", key, error.localizedDescription);
    }
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle != UITableViewCellEditingStyleDelete) return;
    if (indexPath.section != 0 || indexPath.row >= self.accountList.count) return;
    [self deleteAccountAtIndexPath:indexPath];
}

/// Delete an account and its tokens.
///
/// The old code removed the entry and then asked the table to delete the row.
/// When the list changed between the two steps the table threw an
/// inconsistency exception. The reload keeps the two in step.
- (void)deleteAccountAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.row >= self.accountList.count) return;
    [self refreshTokenStates];
    NSDictionary *account = self.accountList[indexPath.row];
    NSString *storageKey = [self accountKey:account];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (self.whenDelete != nil) {
        self.whenDelete(storageKey);
    }
    [MicrosoftAuthenticator clearTokenDataOfProfile:storageKey];
    [YggdrasilAuthenticator clearTokenDataOfProfile:storageKey];
    NSString *accountsPath =
        [NSString stringWithFormat:@"%s/accounts", PocketJGetEnv("POCKETJ_HOME")];
    for (NSString *file in
            [fm contentsOfDirectoryAtPath:accountsPath error:nil]) {
        if (![file hasSuffix:@".json"]) {
            continue;
        }
        NSString *path =
            [accountsPath stringByAppendingPathComponent:file];
        NSDictionary *saved = parseJSONFromFile(path);
        if ([[BaseAuthenticator storageKeyForAuthData:saved]
                isEqualToString:storageKey]) {
            [fm removeItemAtPath:path error:nil];
        }
    }
    // The deleted account may have been the selected one.
    if ([getPrefObject(@"internal.selected_account") isEqual:storageKey]) {
        setPrefObject(@"internal.selected_account", @"");
    }
    [self.accountList removeObjectAtIndex:indexPath.row];
    [self refreshTokenStates];
    [self.tableView reloadData];
}

/// Swipe from the trailing edge: refresh and delete.
- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section != 0 || indexPath.row >= self.accountList.count) return nil;
    NSDictionary *account = self.accountList[indexPath.row];
    NSString *key = [self accountKey:account];
    PJAccountTokenState state = [account[PJAccountTokenStateKey] integerValue];
    BOOL canRefresh = state != PJAccountTokenStateOffline;

    __weak typeof(self) weakSelf = self;
    UIContextualAction *refresh = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleNormal
        title:localize(@"刷新令牌", nil)
        handler:^(UIContextualAction *action, UIView *sourceView,
                  void (^completionHandler)(BOOL)) {
            [weakSelf refreshAccount:key notify:YES];
            completionHandler(YES);
        }];
    refresh.backgroundColor = UIColor.systemBlueColor;
    refresh.image = [UIImage pj_symbolNamed:@"arrow.clockwise"];

    UIContextualAction *delete = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleDestructive
        title:localize(@"删除", nil)
        handler:^(UIContextualAction *action, UIView *sourceView,
                  void (^completionHandler)(BOOL)) {
            [weakSelf deleteAccountAtIndexPath:indexPath];
            completionHandler(YES);
        }];
    delete.image = [UIImage pj_symbolNamed:@"trash"];

    UISwipeActionsConfiguration *configuration = [UISwipeActionsConfiguration
        configurationWithActions:canRefresh ? @[delete, refresh] : @[delete]];
    configuration.performsFirstActionWithFullSwipe = NO;
    return configuration;
}

/// Swipe from the leading edge: make this account the current one.
- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    leadingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section != 0 || indexPath.row >= self.accountList.count) return nil;
    NSDictionary *account = self.accountList[indexPath.row];
    NSString *key = [self accountKey:account];
    if ([key isEqualToString:getPrefObject(@"internal.selected_account")]) return nil;
    __weak typeof(self) weakSelf = self;
    UIContextualAction *select = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleNormal
        title:localize(@"设为当前", nil)
        handler:^(UIContextualAction *action, UIView *sourceView,
                  void (^completionHandler)(BOOL)) {
            [weakSelf selectAccount:account];
            completionHandler(YES);
        }];
    select.backgroundColor = UIColor.systemGreenColor;
    select.image = [UIImage pj_symbolNamed:@"checkmark.circle"];
    UISwipeActionsConfiguration *configuration =
        [UISwipeActionsConfiguration configurationWithActions:@[select]];
    configuration.performsFirstActionWithFullSwipe = YES;
    return configuration;
}

/// Make an account the current one without refreshing it.
- (void)selectAccount:(NSDictionary *)account {
    NSString *key = [self accountKey:account];
    BaseAuthenticator *auth = [BaseAuthenticator loadSavedName:key];
    if (!auth) return;
    [BaseAuthenticator setCurrent:auth];
    setPrefObject(@"internal.selected_account", key);
    if (self.whenItemSelected) self.whenItemSelected();
    [self refreshTokenStates];
    [self.tableView reloadData];
    PJAccountTokenState state = [account[PJAccountTokenStateKey] integerValue];
    if (state == PJAccountTokenStateExpired ||
        state == PJAccountTokenStateExpiringSoon) {
        [self refreshAccount:key];
    }
}

/// Long press: the same actions plus the identity details.
- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
                        point:(CGPoint)point {
    if (indexPath.section != 0 || indexPath.row >= self.accountList.count) return nil;
    NSDictionary *account = self.accountList[indexPath.row];
    NSString *key = [self accountKey:account];
    PJAccountTokenState state = [account[PJAccountTokenStateKey] integerValue];
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:key
        previewProvider:nil
        actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
            NSMutableArray<UIMenuElement *> *actions = [NSMutableArray array];
            if (state != PJAccountTokenStateOffline) {
                UIAction *refresh = [UIAction actionWithTitle:localize(@"刷新令牌", nil)
                    image:[UIImage pj_symbolNamed:@"arrow.clockwise"]
                    identifier:nil handler:^(__unused UIAction *action) {
                        [weakSelf refreshAccount:key notify:YES];
                    }];
                [actions addObject:refresh];
                UIAction *relogin = [UIAction actionWithTitle:localize(@"重新登录", nil)
                    image:[UIImage pj_symbolNamed:@"person.badge.key"]
                    identifier:nil handler:^(__unused UIAction *action) {
                        [weakSelf reloginAccount:account];
                    }];
                [actions addObject:relogin];
            }
            NSString *profileId = account[@"profileId"];
            if ([profileId isKindOfClass:NSString.class] && profileId.length) {
                [actions addObject:[UIAction actionWithTitle:localize(@"复制 UUID", nil)
                    image:[UIImage pj_symbolNamed:@"doc.on.doc"]
                    identifier:nil handler:^(__unused UIAction *action) {
                        UIPasteboard.generalPasteboard.string = profileId;
                    }]];
            }
            NSString *skin = [AccountListViewController secureSkinURL:account[@"skinTextureURL"]];
            if (skin.length) {
                [actions addObject:[UIAction actionWithTitle:localize(@"复制皮肤链接", nil)
                    image:[UIImage pj_symbolNamed:@"link"]
                    identifier:nil handler:^(__unused UIAction *action) {
                        UIPasteboard.generalPasteboard.string = skin;
                    }]];
            }
            UIAction *remove = [UIAction actionWithTitle:localize(@"删除", nil)
                image:[UIImage pj_symbolNamed:@"trash"]
                identifier:nil handler:^(__unused UIAction *action) {
                    [weakSelf deleteAccountAtIndexPath:indexPath];
                }];
            remove.attributes = UIMenuElementAttributesDestructive;
            [actions addObject:remove];
            return [UIMenu menuWithTitle:account[@"username"] ?: @"" children:actions];
        }];
}

/// Sign in again with the same account, then check that the profile did not
/// change.
- (void)reloginAccount:(NSDictionary *)account {
    NSString *expectedProfile = account[@"profileId"];
    NSString *expectedKey = [self accountKey:account];
    if ([account[@"accountType"] isEqual:@"yggdrasil"]) {
        [self actionLoginYggdrasil:self.tableView];
        return;
    }
    NSLog(@"[Account] Re-signing in %@", expectedKey);
    // A re-login must finish with the original profile.
    self.reloginProfileID = expectedProfile;
    NSUInteger row = [self.accountList indexOfObjectPassingTest:^BOOL(NSDictionary *item, NSUInteger idx, BOOL *stop) {
        return [[self accountKey:item] isEqual:expectedKey];
    }];
    if (row == NSNotFound) { self.reloginProfileID = nil; return; }
    [self actionLoginMicrosoft:[self.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:row inSection:0]]];
}

- (UITableViewCellEditingStyle)tableView:(UITableView *)tableView editingStyleForRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (indexPath.section != 0 || self.accountList.count == 0) {
        return UITableViewCellEditingStyleNone;
    } else {
        return UITableViewCellEditingStyleDelete;
    }
}

- (NSDictionary *)parseQueryItems:(NSString *)url {
    NSMutableDictionary *result = [NSMutableDictionary new];
    NSArray<NSURLQueryItem *> *queryItems = [NSURLComponents componentsWithString:url].queryItems;
    for (NSURLQueryItem *item in queryItems) {
        result[item.name] = item.value;
    }
    return result;
}

- (void)actionAddAccount:(UITableViewCell *)sender {
    UIAlertController *picker = [UIAlertController alertControllerWithTitle:nil message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    UIAlertAction *actionMicrosoft = [UIAlertAction actionWithTitle:localize(@"login.option.microsoft", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
        [self actionLoginMicrosoft:sender];
    }];
    [picker addAction:actionMicrosoft];
    UIAlertAction *actionLocal = [UIAlertAction actionWithTitle:localize(@"login.option.local", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
        [self actionLoginLocal:sender];
    }];
    [picker addAction:actionLocal];
    UIAlertAction *cancel = [UIAlertAction actionWithTitle:localize(@"Cancel", nil) style:UIAlertActionStyleCancel handler:nil];
    [picker addAction:cancel];

    picker.popoverPresentationController.sourceView = sender;
    picker.popoverPresentationController.sourceRect = sender.bounds;

    [self presentViewController:picker animated:YES completion:nil];
}

- (void)actionLoginLocal:(UIView *)sender {
    if (getPrefBool(@"warnings.local_warn")) {
        setPrefBool(@"warnings.local_warn", NO);
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:localize(@"login.warn.title.localmode", nil) message:localize(@"login.warn.message.localmode", nil) preferredStyle:UIAlertControllerStyleActionSheet];
        alert.popoverPresentationController.sourceView = sender;
        alert.popoverPresentationController.sourceRect = sender.bounds;
        UIAlertAction *ok = [UIAlertAction actionWithTitle:localize(@"OK", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {[self actionLoginLocal:sender];}];
        [alert addAction:ok];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    UIAlertController *controller = [UIAlertController alertControllerWithTitle:localize(@"Sign in", nil) message:localize(@"login.option.local", nil) preferredStyle:UIAlertControllerStyleAlert];
    [controller addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = localize(@"login.alert.field.username", nil);
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
        textField.borderStyle = UITextBorderStyleRoundedRect;
    }];
    [controller addAction:[UIAlertAction actionWithTitle:localize(@"OK", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSArray *textFields = controller.textFields;
        UITextField *usernameField = textFields[0];
        if (usernameField.text.length < 3 || usernameField.text.length > 16) {
            controller.message = localize(@"login.error.username.outOfRange", nil);
            [self presentViewController:controller animated:YES completion:nil];
        } else {
            id callback = ^(id status, BOOL success) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (!success) return;
                    if (self.whenItemSelected) self.whenItemSelected();
                    NSString *storageKey = [BaseAuthenticator
                        storageKeyForAuthData:BaseAuthenticator.current.authData];
                    setPrefObject(@"internal.selected_account", storageKey);
                    if (BaseAuthenticator.current.authData) {
                        [self addOrReplaceAccount:
                            BaseAuthenticator.current.authData.copy];
                    }
                    [self.tableView reloadData];
                });
            };
            [[[LocalAuthenticator alloc] initWithInput:usernameField.text] loginWithCallback:callback];
        }
    }]];
    [controller addAction:[UIAlertAction actionWithTitle:localize(@"Cancel", nil) style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:controller animated:YES completion:nil];
}

- (void)actionLoginYggdrasil:(UIView *)sender {
    UIAlertController *form=[UIAlertController alertControllerWithTitle:localize(@"登录第三方账户",nil)
        message:localize(@"账户密码只发送给填写的 HTTPS 认证服务器，不保存密码。LittleSkin 可使用下方默认地址。",nil) preferredStyle:UIAlertControllerStyleAlert];
    [form addTextFieldWithConfigurationHandler:^(UITextField *field) { field.text=@"https://littleskin.cn/api/yggdrasil/"; field.placeholder=localize(@"认证服务器地址",nil); field.keyboardType=UIKeyboardTypeURL; field.autocapitalizationType=UITextAutocapitalizationTypeNone; }];
    [form addTextFieldWithConfigurationHandler:^(UITextField *field) { field.placeholder=localize(@"用户名或邮箱",nil); field.autocapitalizationType=UITextAutocapitalizationTypeNone; field.textContentType=UITextContentTypeUsername; }];
    [form addTextFieldWithConfigurationHandler:^(UITextField *field) { field.placeholder=localize(@"密码",nil); field.secureTextEntry=YES; field.textContentType=UITextContentTypePassword; }];
    [form addAction:[UIAlertAction actionWithTitle:localize(@"取消",nil) style:UIAlertActionStyleCancel handler:nil]];
    [form addAction:[UIAlertAction actionWithTitle:localize(@"登录",nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        self.tableView.userInteractionEnabled=NO;
        [YggdrasilAuthenticator authenticateServer:form.textFields[0].text username:form.textFields[1].text password:form.textFields[2].text completion:^(NSDictionary *response,NSString *server,NSError *error) {
            form.textFields[2].text=@""; self.tableView.userInteractionEnabled=YES;
            if (error) { showDialog(localize(@"登录失败",nil),error.localizedDescription); return; }
            NSArray *profiles=[response[@"availableProfiles"] isKindOfClass:NSArray.class] ? response[@"availableProfiles"] : @[];
            if (!profiles.count && [response[@"selectedProfile"] isKindOfClass:NSDictionary.class]) profiles=@[response[@"selectedProfile"]];
            if (!profiles.count || ![response[@"accessToken"] isKindOfClass:NSString.class]) { showDialog(localize(@"登录失败",nil),localize(@"该账户没有可用的 Minecraft 角色。",nil)); return; }
            UIAlertController *picker=[UIAlertController alertControllerWithTitle:localize(@"选择角色",nil) message:nil preferredStyle:UIAlertControllerStyleActionSheet];
            for (NSDictionary *profile in profiles) {
                if (![profile[@"name"] isKindOfClass:NSString.class]) continue;
                [picker addAction:[UIAlertAction actionWithTitle:profile[@"name"] style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
                    BaseAuthenticator *previous=BaseAuthenticator.current;
                    NSMutableDictionary *data=[@{@"accountType":@"yggdrasil",@"authServer":server,@"accessToken":response[@"accessToken"],@"clientToken":response[@"clientToken"] ?: @""} mutableCopy];
                    NSDictionary *bound=[response[@"selectedProfile"] isKindOfClass:NSDictionary.class] ? response[@"selectedProfile"]:@{};
                    if ([bound[@"id"] isKindOfClass:NSString.class]) data[@"boundProfileID"]=bound[@"id"];
                    YggdrasilAuthenticator *auth=[[YggdrasilAuthenticator alloc] initWithData:data];
                    self.tableView.userInteractionEnabled=NO;
                    [auth selectProfile:profile callback:^(id status,BOOL success) {
                        self.tableView.userInteractionEnabled=YES;
                        if (!success) { BaseAuthenticator.current=previous; showDialog(localize(@"登录失败",nil),[status isKindOfClass:NSError.class] ? [status localizedDescription]:localize(@"无法保存账户凭据。",nil)); return; }
                        setPrefObject(@"internal.selected_account",[BaseAuthenticator storageKeyForAuthData:auth.authData]);
                        [self addOrReplaceAccount:auth.authData.copy]; [self.tableView reloadData]; if (self.whenItemSelected) self.whenItemSelected();
                    }];
                }]];
            }
            [picker addAction:[UIAlertAction actionWithTitle:localize(@"取消",nil) style:UIAlertActionStyleCancel handler:nil]];
            picker.popoverPresentationController.sourceView=sender; picker.popoverPresentationController.sourceRect=sender.bounds;
            [self presentViewController:picker animated:YES completion:nil];
        }];
    }]];
    [self presentViewController:form animated:YES completion:nil];
}

- (void)actionLoginMicrosoft:(UITableViewCell *)sender {
    NSURL *url = [NSURL URLWithString:@"https://login.live.com/oauth20_authorize.srf?client_id=00000000402b5328&response_type=code&scope=service%3A%3Auser.auth.xboxlive.com%3A%3AMBI_SSL&redirect_url=https%3A%2F%2Flogin.live.com%2Foauth20_desktop.srf"];

    self.authVC =
        [[ASWebAuthenticationSession alloc] initWithURL:url
        callbackURLScheme:@"ms-xal-00000000402b5328"
        completionHandler:^(NSURL * _Nullable callbackURL, NSError * _Nullable error)
    {
        if (callbackURL == nil) {
            self.reloginProfileID = nil;
            if (error.code != ASWebAuthenticationSessionErrorCodeCanceledLogin) {
                showDialog(localize(@"Error", nil), error.localizedDescription);
            }
            return;
        }
        // NSLog(@"URL returned = %@", [callbackURL absoluteString]);

        NSDictionary *queryItems = [self parseQueryItems:callbackURL.absoluteString];
        if (queryItems[@"code"]) {
            dispatch_async(dispatch_get_main_queue(), ^(){
                self.modalInPresentation = YES;
                self.tableView.userInteractionEnabled = NO;
                [self addActivityIndicatorTo:sender];
            });
            id callback = ^(id status, BOOL success) {
                if ([status isKindOfClass:NSString.class] && [status isEqualToString:@"DEMO"] && success) {
                    showDialog(localize(@"login.warn.title.demomode", nil), localize(@"login.warn.message.demomode", nil));
                }
                dispatch_async(dispatch_get_main_queue(), ^(){
                    [self callbackMicrosoftAuth:status success:success forCell:sender];
                });
            };
            [[[MicrosoftAuthenticator alloc] initWithInput:queryItems[@"code"]] loginWithCallback:callback];
        } else {
            self.reloginProfileID = nil;
            if ([queryItems[@"error"] hasPrefix:@"access_denied"]) {
                // Ignore access denial responses
                return;
            }
            showDialog(localize(@"Error", nil), queryItems[@"error_description"]);
        }
    }];

    self.authVC.prefersEphemeralWebBrowserSession = YES;
    self.authVC.presentationContextProvider = self;

    if ([self.authVC start] == NO) {
        self.reloginProfileID = nil;
        showDialog(localize(@"Error", nil), localize(@"localization.error.open_safari", nil));
    }
}

- (void)addActivityIndicatorTo:(UITableViewCell *)cell {
    UIActivityIndicatorViewStyle indicatorStyle = UIActivityIndicatorViewStyleMedium;
    UIActivityIndicatorView *indicator = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:indicatorStyle];
    cell.accessoryView = indicator;
    [indicator sizeToFit];
    [indicator startAnimating];
}

- (void)removeActivityIndicatorFrom:(UITableViewCell *)cell {
    if (![cell.accessoryView isKindOfClass:UIActivityIndicatorView.class]) return;
    UIActivityIndicatorView *indicator = (id)cell.accessoryView;
    [indicator stopAnimating];
    cell.accessoryView = nil;
}

- (void)callbackMicrosoftAuth:(id)status success:(BOOL)success forCell:(UITableViewCell *)cell {
    if (!success && ![status isKindOfClass:NSError.class]) {
        NSString *message = [status isKindOfClass:NSString.class] ? status : localize(@"无法完成登录，请重试。", nil);
        status = [NSError errorWithDomain:@"PocketJ.Auth" code:1 userInfo:@{NSLocalizedDescriptionKey:message}];
    }
    if (status != nil) {
        if (success) {
            cell.detailTextLabel.text = status;
        } else {
            self.reloginProfileID = nil;
            self.modalInPresentation = NO;
            self.tableView.userInteractionEnabled = YES;
            [self removeActivityIndicatorFrom:cell];
            cell.detailTextLabel.text = [status localizedDescription];
            showDialog(localize(@"Error", nil), [status localizedDescription]);
        }
    } else if (success) {
        // A re-sign-in must return the same Minecraft profile. Accepting a
        // different one would silently switch the account.
        NSString *expectedProfile = self.reloginProfileID;
        NSString *actualProfile = BaseAuthenticator.current.authData[@"profileId"];
        if (expectedProfile.length && actualProfile.length &&
            ![expectedProfile isEqualToString:actualProfile]) {
            self.reloginProfileID = nil;
            self.modalInPresentation = NO;
            self.tableView.userInteractionEnabled = YES;
            [self removeActivityIndicatorFrom:cell];
            showDialog(localize(@"账户不匹配", nil),
                localize(@"登录返回的是另一个 Minecraft 账户，已取消。请选择原来的账户登录。", nil));
            return;
        }
        self.reloginProfileID = nil;
        if (self.whenItemSelected) self.whenItemSelected();
        NSString *storageKey = [BaseAuthenticator
            storageKeyForAuthData:BaseAuthenticator.current.authData];
        setPrefObject(@"internal.selected_account", storageKey);
        BaseAuthenticator.current.authData[@"pjNeedsRelogin"] = @NO;
        [BaseAuthenticator.current saveChanges];
        [self removeActivityIndicatorFrom:cell];
        self.modalInPresentation = NO;
        self.tableView.userInteractionEnabled = YES;
        if (BaseAuthenticator.current.authData) {
            [self addOrReplaceAccount:
                BaseAuthenticator.current.authData.copy];
        }
        [self.tableView reloadData];
    }
}

#pragma mark - UIPopoverPresentationControllerDelegate
- (UIModalPresentationStyle)adaptivePresentationStyleForPresentationController:(UIPresentationController *)controller traitCollection:(UITraitCollection *)traitCollection {
    return UIModalPresentationNone;
}

#pragma mark - ASWebAuthenticationPresentationContextProviding
- (ASPresentationAnchor)presentationAnchorForWebAuthenticationSession:(ASWebAuthenticationSession *)session {
    return UIApplication.sharedApplication.windows.firstObject;
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [ModernUITheme playIconEntranceInTableView:self.tableView];
    // Refresh the accounts whose token is about to expire. The refresh runs in
    // the background and only updates the rows.
    [self refreshTokenStates];
    [self.tableView reloadData];
    for (NSDictionary *account in [self refreshableAccounts]) {
        [self refreshAccount:[self accountKey:account]];
    }
}

@end
