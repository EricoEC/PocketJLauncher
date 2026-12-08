#import <Foundation/Foundation.h>
#include "jni.h"

/// Read the access token of an account.
///
/// The call used to abort the process on the second invocation. The launcher
/// reads the token of the selected account once per launch, but the account
/// screen also reads the token of every account to show its state, and the
/// legacy package declares the same native method, so a second read is a
/// perfectly normal thing to happen.
JNIEXPORT jstring JNICALL Java_com_erico_pocketj_value_MinecraftAccount_getAccessTokenFromKeychain(JNIEnv *env, jclass clazz, jstring identityString) {
    if (!identityString) return (*env)->NewStringUTF(env, "0");

    const char *identityC = (*env)->GetStringUTFChars(env, identityString, 0);
    if (!identityC) return (*env)->NewStringUTF(env, "0");
    NSString *identity = @(identityC);
    (*env)->ReleaseStringUTFChars(env, identityString, identityC);

    // The identity is the stable storage key of the account. An older account
    // file only carries its raw Xbox user id, so both spellings are accepted.
    //
    // The class is looked up by name: this JNI library is loaded next to the
    // launcher and must not link against the app binary.
    Class storeClass = NSClassFromString(@"PocketJTokenStore");
    NSDictionary *tokens = nil;
    SEL selector = @selector(tokensForStorageKey:);
    if (storeClass && [storeClass respondsToSelector:selector]) {
        typedef NSDictionary *(*PocketJTokenLookup)(id, SEL, NSString *);
        PocketJTokenLookup lookup = (PocketJTokenLookup)[storeClass methodForSelector:selector];
        if (lookup) tokens = lookup(storeClass, selector, identity);
    }
    NSString *accessToken = tokens[@"accessToken"];
    return (*env)->NewStringUTF(env, (accessToken.length ? accessToken : @"0").UTF8String);
}

// Historical JNI symbol forwards to the same guarded token-read implementation.
JNIEXPORT jstring JNICALL Java_net_kdt_pojavlaunch_value_MinecraftAccount_getAccessTokenFromKeychain(JNIEnv *env, jclass clazz, jstring xuid) {
    return Java_com_erico_pocketj_value_MinecraftAccount_getAccessTokenFromKeychain(env, clazz, xuid);
}
