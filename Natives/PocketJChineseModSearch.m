#include "PocketJEnvironment.h"
#import "PocketJChineseModSearch.h"

static NSString *const PocketJChineseSearchHost = @"https://mcmod-api.zkitefly.eu.org";
static const NSTimeInterval PocketJChineseSearchTimeout = 8.0;
static const NSUInteger PocketJChineseSearchCacheLimit = 200;
/// How long a cached answer is used before it is fetched again.
static const NSTimeInterval PocketJChineseSearchCacheLifetime = 7 * 24 * 60 * 60;

@interface PJChineseSearchResult ()
- (instancetype)initWithDictionary:(NSDictionary *)dictionary;
- (NSDictionary *)dictionaryRepresentation;
@end

@implementation PJChineseSearchResult

- (instancetype)initWithDictionary:(NSDictionary *)dictionary {
    if ((self = [super init])) {
        _chineseName = [dictionary[@"chineseName"] isKindOfClass:NSString.class]
            ? [dictionary[@"chineseName"] copy] : @"";
        _englishName = [dictionary[@"englishName"] isKindOfClass:NSString.class]
            ? [dictionary[@"englishName"] copy] : @"";
        _abbreviation = [dictionary[@"abbreviation"] isKindOfClass:NSString.class]
            ? [dictionary[@"abbreviation"] copy] : @"";
        _identifier = [dictionary[@"identifier"] isKindOfClass:NSString.class]
            ? [dictionary[@"identifier"] copy] : @"";
        _kind = [dictionary[@"kind"] isKindOfClass:NSString.class]
            ? [dictionary[@"kind"] copy] : @"class";
        _pageURL = [dictionary[@"pageURL"] isKindOfClass:NSString.class]
            ? [dictionary[@"pageURL"] copy] : @"";
        _summary = [dictionary[@"summary"] isKindOfClass:NSString.class]
            ? [dictionary[@"summary"] copy] : @"";
    }
    return self;
}

- (NSDictionary *)dictionaryRepresentation {
    return @{
        @"chineseName": self.chineseName ?: @"",
        @"englishName": self.englishName ?: @"",
        @"abbreviation": self.abbreviation ?: @"",
        @"identifier": self.identifier ?: @"",
        @"kind": self.kind ?: @"class",
        @"pageURL": self.pageURL ?: @"",
        @"summary": self.summary ?: @"",
    };
}

- (NSString *)description {
    return [NSString stringWithFormat:@"<PJChineseSearchResult %@ / %@>", self.chineseName, self.englishName];
}

@end

@interface PocketJChineseModSearch ()
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSArray<NSDictionary *> *> *cache;
@property(nonatomic) BOOL cacheLoaded;
@property(nonatomic, strong) NSMutableSet<NSString *> *inFlight;
@property(nonatomic) NSLock *lock;
@end

@implementation PocketJChineseModSearch

+ (instancetype)shared {
    static PocketJChineseModSearch *search;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ search = [PocketJChineseModSearch new]; });
    return search;
}

+ (NSString *)serviceURL {
    return PocketJChineseSearchHost;
}

+ (BOOL)containsChinese:(NSString *)text {
    if (!text.length) return NO;
    static NSRegularExpression *expression;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        expression = [NSRegularExpression regularExpressionWithPattern:@"\\p{Han}"
                                                                options:0 error:NULL];
    });
    return [expression numberOfMatchesInString:text
                                        options:0
                                          range:NSMakeRange(0, text.length)] > 0;
}

- (instancetype)init {
    if ((self = [super init])) {
        _cache = [NSMutableDictionary dictionary];
        _inFlight = [NSMutableSet set];
        _lock = [NSLock new];
    }
    return self;
}

#pragma mark - Cache

- (NSString *)cachePath {
    NSString *home = @(PocketJGetEnv("POCKETJ_HOME"));
    return [home stringByAppendingPathComponent:@"cache/chinese-search.json"];
}

- (void)loadCacheIfNeeded {
    if (self.cacheLoaded) return;
    self.cacheLoaded = YES;
    NSData *data = [NSData dataWithContentsOfFile:self.cachePath];
    if (!data.length) return;
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![parsed isKindOfClass:NSDictionary.class]) return;
    NSDictionary *entries = parsed;
    [self.lock lock];
    for (NSString *key in entries) {
        id value = entries[key];
        if (![value isKindOfClass:NSArray.class]) continue;
        NSMutableArray *rows = [NSMutableArray array];
        for (NSDictionary *row in value) {
            if ([row isKindOfClass:NSDictionary.class]) [rows addObject:row];
        }
        self.cache[key] = rows;
    }
    [self.lock unlock];
}

- (void)persistCache {
    [self.lock lock];
    NSDictionary *snapshot = [self.cache copy];
    [self.lock unlock];
    if (![NSJSONSerialization isValidJSONObject:snapshot]) return;
    NSData *data = [NSJSONSerialization dataWithJSONObject:snapshot options:0 error:NULL];
    if (!data.length) return;
    NSString *path = self.cachePath;
    [NSFileManager.defaultManager createDirectoryAtPath:[path stringByDeletingLastPathComponent]
                            withIntermediateDirectories:YES attributes:nil error:NULL];
    [data writeToFile:path options:NSDataWritingAtomic error:NULL];
}

- (NSArray<PJChineseSearchResult *> *)cachedResultsFor:(NSString *)query {
    if (!query.length) return nil;
    [self loadCacheIfNeeded];
    [self.lock lock];
    NSDictionary *entry = self.cache[query.lowercaseString];
    [self.lock unlock];
    if (![entry isKindOfClass:NSDictionary.class]) return nil;
    NSArray *rows = [entry[@"results"] isKindOfClass:NSArray.class] ? entry[@"results"] : nil;
    NSTimeInterval stored = [entry[@"stored"] doubleValue];
    if (!rows.count) return nil;
    if (stored > 0 && [[NSDate date] timeIntervalSince1970] - stored > PocketJChineseSearchCacheLifetime) {
        // The answer is too old, the next lookup fetches it again.
        return nil;
    }
    NSMutableArray<PJChineseSearchResult *> *results = [NSMutableArray array];
    for (NSDictionary *row in rows) {
        if (![row isKindOfClass:NSDictionary.class]) continue;
        [results addObject:[[PJChineseSearchResult alloc] initWithDictionary:row]];
    }
    return results;
}

- (void)clearCache {
    [self.lock lock];
    [self.cache removeAllObjects];
    [self.lock unlock];
    [NSFileManager.defaultManager removeItemAtPath:self.cachePath error:NULL];
}

#pragma mark - Lookup

- (void)translate:(NSString *)query
        completion:(void (^)(NSArray<PJChineseSearchResult *> *, NSError *_Nullable))completion {
    NSString *clean = [query stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!clean.length || ![PocketJChineseModSearch containsChinese:clean]) {
        if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(@[], nil); });
        return;
    }

    NSArray<PJChineseSearchResult *> *cached = [self cachedResultsFor:clean];
    if (cached.count) {
        if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(cached, nil); });
        return;
    }

    [self.lock lock];
    BOOL running = [self.inFlight containsObject:clean.lowercaseString];
    if (!running) [self.inFlight addObject:clean.lowercaseString];
    [self.lock unlock];
    if (running) {
        if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(@[], nil); });
        return;
    }

    NSString *encoded = [clean stringByAddingPercentEncodingWithAllowedCharacters:
        NSCharacterSet.URLQueryAllowedCharacterSet] ?: clean;
    NSString *urlString = [NSString stringWithFormat:@"%@/s/key=%@", PocketJChineseSearchHost, encoded];
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) {
        [self.lock lock];
        [self.inFlight removeObject:clean.lowercaseString];
        [self.lock unlock];
        if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(@[], nil); });
        return;
    }

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url
        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:PocketJChineseSearchTimeout];
    [request setValue:@"PocketJLauncher/1.8 (mod name lookup)" forHTTPHeaderField:@"User-Agent"];

    [[NSURLSession.sharedSession dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            [self.lock lock];
            [self.inFlight removeObject:clean.lowercaseString];
            [self.lock unlock];

            NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class]
                ? [(NSHTTPURLResponse *)response statusCode] : 0;
            if (error || !data.length || status < 200 || status >= 300) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(@[], error ?: [NSError errorWithDomain:@"PocketJ.ChineseSearch"
                        code:status userInfo:@{NSLocalizedDescriptionKey:
                            [NSString stringWithFormat:@"MC百科 查询失败（HTTP %ld）", (long)status]}]);
                });
                return;
            }

            NSArray<PJChineseSearchResult *> *results = [self parseResponse:data];
            if (results.count) {
                [self storeResults:results forQuery:clean];
            }
            dispatch_async(dispatch_get_main_queue(), ^{ completion(results, nil); });
        }] resume];
}

- (NSArray<PJChineseSearchResult *> *)parseResponse:(NSData *)data {
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![parsed isKindOfClass:NSArray.class]) return @[];
    NSMutableArray<PJChineseSearchResult *> *results = [NSMutableArray array];
    for (id item in (NSArray *)parsed) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *entry = item[@"data"];
        if (![entry isKindOfClass:NSDictionary.class]) entry = item;
        NSString *chinese = [entry[@"chinese_name"] isKindOfClass:NSString.class] ? entry[@"chinese_name"] : @"";
        NSString *english = [entry[@"sub_name"] isKindOfClass:NSString.class] ? entry[@"sub_name"] : @"";
        NSString *abbr = [entry[@"abbr"] isKindOfClass:NSString.class] ? entry[@"abbr"] : @"";
        NSString *identifier = [entry[@"mcmod_id"] isKindOfClass:NSString.class] ? entry[@"mcmod_id"] : @"";
        NSString *address = [item[@"address"] isKindOfClass:NSString.class] ? item[@"address"] : @"";
        NSString *summary = [item[@"description"] isKindOfClass:NSString.class] ? item[@"description"] : @"";
        if (!chinese.length && !english.length) continue;
        // MC百科 addresses look like https://www.mcmod.cn/class/2021.html
        NSString *kind = [address containsString:@"/modpack/"] ? @"modpack" : @"class";
        NSMutableDictionary *row = [@{
            @"chineseName": chinese,
            @"englishName": english,
            @"abbreviation": abbr,
            @"identifier": identifier,
            @"kind": kind,
            @"pageURL": address,
            @"summary": summary,
        } mutableCopy];
        PJChineseSearchResult *result = [[PJChineseSearchResult alloc] initWithDictionary:row];
        [results addObject:result];
        if (results.count >= 20) break;
    }
    return results;
}

- (void)storeResults:(NSArray<PJChineseSearchResult *> *)results forQuery:(NSString *)query {
    [self loadCacheIfNeeded];
    NSMutableArray *rows = [NSMutableArray array];
    for (PJChineseSearchResult *result in results) {
        [rows addObject:[result dictionaryRepresentation]];
    }
    if (!rows.count) return;
    [self.lock lock];
    self.cache[query.lowercaseString] = @{
        @"results": rows,
        @"stored": @([[NSDate date] timeIntervalSince1970]),
    };
    if (self.cache.count > PocketJChineseSearchCacheLimit) {
        // Drop the oldest half. The dictionary has no order, so any subset
        // that keeps the most recent lookups is enough; the entries are
        // refreshed on every hit anyway.
        NSArray *keys = self.cache.allKeys;
        for (NSUInteger index = 0; index < keys.count / 2; index++) {
            [self.cache removeObjectForKey:keys[index]];
        }
    }
    [self.lock unlock];
    [self persistCache];
}

@end
