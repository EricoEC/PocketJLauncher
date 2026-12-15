#import <Foundation/Foundation.h>
#import "ModpackAPI.h"

@interface ModrinthAPI : ModpackAPI

/// Batch-query Modrinth `POST /v2/version_files` by exact SHA-1 hash.
/// Returns a map of lowercase SHA-1 -> @{ @"url", @"sha1", @"sha512", @"size", @"filename" }.
- (NSDictionary<NSString *, NSDictionary *> *)lookupFilesBySHA1:(NSArray<NSString *> *)sha1Hashes;

@end
