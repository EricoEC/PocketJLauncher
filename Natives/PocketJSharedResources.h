#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The shared library and asset root.
///
/// Every instance used to keep its own copy of the libraries and the assets,
/// so the same files were downloaded again for every instance and the disk
/// usage grew with the number of instances. The shared root holds one copy and
/// every instance links to it.
/// See PLAN_v1.8.md P1-01 and P1-03.
@interface PocketJSharedResources : NSObject

/// The shared root, or nil when the shared layout is not used.
+ (nullable NSString *)sharedRoot;
/// The folder that holds the libraries of every instance.
+ (nullable NSString *)sharedLibraryRoot;
/// The folder that holds the assets of every instance.
+ (nullable NSString *)sharedAssetRoot;
/// YES when the instance already links to the shared root.
+ (BOOL)instanceUsesSharedResources:(NSString *)instancePath;

/// Move the libraries and the assets of an instance into the shared root and
/// replace them with links.
///
/// The files are copied first and only removed when the copy is complete, so
/// an interrupted migration leaves the instance untouched. A log of every
/// step is written into the instance.
+ (BOOL)migrateInstanceAtPath:(NSString *)instancePath error:(NSError **)error;
/// The log of the last migration of an instance.
+ (nullable NSString *)migrationLogForInstance:(NSString *)instancePath;
/// YES when the instance still keeps its own libraries and the migration was
/// not tried yet. A failed migration is not repeated on every launch.
+ (BOOL)instanceNeedsSharedMigration:(NSString *)instancePath;

@end

NS_ASSUME_NONNULL_END
