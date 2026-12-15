#import <Foundation/Foundation.h>

// An explicit empty URL in a modern Forge/NeoForge artifact means the
// installer supplies this file, not the default Minecraft Maven repository.
static inline BOOL PJIsInstallerProduct(NSDictionary *library) {
    NSString *name = library[@"name"];
    NSDictionary *artifact = library[@"downloads"][@"artifact"];
    if (![name isKindOfClass:NSString.class] || ![artifact isKindOfClass:NSDictionary.class] ||
        ![artifact[@"path"] isKindOfClass:NSString.class]) return NO;
    return ([name hasPrefix:@"net.minecraftforge:"] || [name hasPrefix:@"net.neoforged:"] ||
            [name hasPrefix:@"net.minecraft:client:"]) &&
        [artifact[@"url"] isEqual:@""] && [artifact[@"path"] length] > 0;
}
