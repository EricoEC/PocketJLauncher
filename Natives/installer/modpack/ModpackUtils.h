#import <Foundation/Foundation.h>
#import "UnzipKit.h"

extern NSString *const PJModpackErrorDomain;
extern const unsigned long long PJModpackDefaultMaxOverrideBytes;

@interface ModpackUtils : NSObject

+ (void)archive:(UZKArchive *)archive extractDirectory:(NSString *)dir toPath:(NSString *)path error:(NSError **)error;
+ (NSDictionary *)infoForDependencies:(NSDictionary *)dependency;

+ (NSString *)normalizeArchiveEntryPath:(NSString *)path;
+ (BOOL)isIgnoredArchiveEntryPath:(NSString *)path;
+ (BOOL)isSafeSingleFileName:(NSString *)fileName;

+ (NSString *)sanitizedRelativePath:(NSString *)relativePath error:(NSError **)error;
+ (NSString *)safeDestinationPathForRelativePath:(NSString *)relativePath
                                       underRoot:(NSString *)rootPath
                                           error:(NSError **)error;

+ (NSString *)detectArchiveRootPrefix:(UZKArchive *)archive
                     manifestFilename:(NSString *)manifestFilename
                       explicitPrefix:(NSString *)explicitPrefix
                                error:(NSError **)error;

+ (NSData *)extractFileDataFromArchive:(UZKArchive *)archive
                        normalizedPath:(NSString *)normalizedPath
                                 error:(NSError **)error;

+ (BOOL)archive:(UZKArchive *)archive
extractDirectory:(NSString *)dir
          toPath:(NSString *)path
   maxTotalBytes:(unsigned long long)maxTotalBytes
  extractedCount:(NSUInteger *)extractedCount
           error:(NSError **)error;

+ (BOOL)isValidDownloadURLString:(id)candidate;
+ (NSArray<NSString *> *)validDownloadURLsFromArray:(id)candidates;

+ (NSString *)sha1ForFileAtPath:(NSString *)path;
+ (NSString *)sha512ForFileAtPath:(NSString *)path;
+ (NSString *)md5ForFileAtPath:(NSString *)path;
+ (BOOL)isValidHexHash:(NSString *)hash expectedLength:(NSUInteger)length;

+ (BOOL)verifyFileAtPath:(NSString *)path
            expectedSize:(unsigned long long)expectedSize
                    sha1:(NSString *)sha1
                  sha512:(NSString *)sha512
                     md5:(NSString *)md5;

+ (NSString *)defaultContentCacheRootForGameRoot:(NSString *)gameRoot;

+ (BOOL)materializeCachedFileToPath:(NSString *)destPath
                       expectedSize:(unsigned long long)expectedSize
                               sha1:(NSString *)sha1
                             sha512:(NSString *)sha512
                                md5:(NSString *)md5
                          cacheRoot:(NSString *)cacheRoot
                              error:(NSError **)error;

+ (BOOL)storeVerifiedFileAtPath:(NSString *)sourcePath
                           sha1:(NSString *)sha1
                         sha512:(NSString *)sha512
                            md5:(NSString *)md5
                      cacheRoot:(NSString *)cacheRoot;

+ (BOOL)atomicCopyFileAtPath:(NSString *)sourcePath
                      toPath:(NSString *)destPath
                       error:(NSError **)error;

+ (BOOL)applyProfileValues:(NSDictionary *)values
                removeKeys:(NSArray<NSString *> *)removeKeys
           toTargetProfile:(NSMutableDictionary *)targetProfile
                  gameRoot:(NSString *)gameRoot;

@end
