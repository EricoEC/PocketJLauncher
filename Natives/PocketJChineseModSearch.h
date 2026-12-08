#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// One MC百科 entry returned by the Chinese name lookup.
@interface PJChineseSearchResult : NSObject
/// Chinese display name, for example 机械动力.
@property(nonatomic, readonly, copy) NSString *chineseName;
/// English project name, for example Create. May be empty.
@property(nonatomic, readonly, copy) NSString *englishName;
/// Short name or abbreviation when the entry has one.
@property(nonatomic, readonly, copy) NSString *abbreviation;
/// Identifier inside MC百科.
@property(nonatomic, readonly, copy) NSString *identifier;
/// "class" for a mod, "modpack" for a modpack.
@property(nonatomic, readonly, copy) NSString *kind;
/// Page address inside MC百科.
@property(nonatomic, readonly, copy) NSString *pageURL;
/// One line summary.
@property(nonatomic, readonly, copy) NSString *summary;
@end

/// Resolves a Chinese mod name into the English project name the platform
/// APIs understand.
///
/// No local index is shipped and no registration is required: the lookup uses
/// a public, keyless HTTP interface and every answer is cached on disk. When
/// the service is unreachable the caller falls back to the plain English
/// search. See PLAN_v1.8.md P4-01 to P4-03.
@interface PocketJChineseModSearch : NSObject

+ (instancetype)shared;

/// The public interface used for the lookup.
@property(class, nonatomic, readonly) NSString *serviceURL;

/// YES when the text contains at least one Han character.
+ (BOOL)containsChinese:(nullable NSString *)text;

/// Look up a Chinese query. The completion runs on the main thread.
/// `results` is empty when the text has no Chinese characters, when the
/// service fails, or when nothing matched. `error` is only set for a real
/// failure; a plain miss is not an error.
- (void)translate:(NSString *)query
        completion:(void (^)(NSArray<PJChineseSearchResult *> *results,
                             NSError *_Nullable error))completion;

/// Cached answer for a query, or nil. Safe to call from any thread.
- (nullable NSArray<PJChineseSearchResult *> *)cachedResultsFor:(NSString *)query;

/// Drop the on-disk cache.
- (void)clearCache;

@end

NS_ASSUME_NONNULL_END
