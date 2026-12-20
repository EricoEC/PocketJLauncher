cmake_minimum_required(VERSION 3.6)
project(PocketJLauncher)

configure_file(${CMAKE_CURRENT_LIST_DIR}/config.h.in ${CMAKE_CURRENT_LIST_DIR}/config.h)

set(CMAKE_C_FLAGS "${CMAKE_C_FLAGS} -target arm64-apple-ios -mcpu=apple-a8 -fcommon -fobjc-arc -ObjC -F'${CMAKE_OSX_SYSROOT}/System/Cryptexes/OS/System/Library/Frameworks'")
set(CMAKE_C_FLAGS_DEBUG "-funwind-tables -g")

if("${CMAKE_HOST_SYSTEM_NAME}" MATCHES "Linux|^GNU$|Android")
set(GLOBAL_LDFLAGS "-isysroot ${CMAKE_OSX_SYSROOT} -Wl,-syslibroot,${CMAKE_OSX_SYSROOT} -fuse-ld=lld")
set(CMAKE_EXE_LINKER_FLAGS "${CMAKE_EXE_LINKER_FLAGS} ${GLOBAL_LDFLAGS}")
set(CMAKE_SHARED_LINKER_FLAGS "${CMAKE_SHARED_LINKER_FLAGS} ${GLOBAL_LDFLAGS}")
endif()

include_directories(
  "."
  "external/AFNetworking/AFNetworking"
  "external/AFNetworking/UIKit+AFNetworking"
  "external/DBNumberedSlider/Classes"
  "external/NRFileManager"
  "external/UnzipKit"
  "external/fishhook"
  "external/lzma"
  "external/mesa"
  "external/AltKit"
  "external/Apple"
  "external/ballpa1n"
  "external/ballpa1n/wrapped"
  "external/mach"
  "stikdebug"
)

# For cacio support library
set(CMAKE_SHARED_LINKER_FLAGS "${CMAKE_SHARED_LINKER_FLAGS} -rpath @loader_path -rpath @executable_path/java_runtimes/java-8-openjdk/lib -rpath /usr/lib/jvm/java-8-openjdk/lib")

# EXT: stub library, delete after compile awt_xawt
add_library(awt_headless SHARED
  awt_xawt/empty.m
)
target_link_libraries(awt_headless)

# EXT: cacio support library
add_library(awt_xawt SHARED
  awt_xawt/xawt_fake.m
)
target_link_libraries(awt_xawt
  "-L'${CMAKE_CURRENT_LIST_DIR}/build'"
  awt_headless
)

set(CMAKE_FRAMEWORK_PATH "${CMAKE_CURRENT_LIST_DIR}/resources/Frameworks")

set(CMAKE_EXE_LINKER_FLAGS "${CMAKE_EXE_LINKER_FLAGS} -rpath @executable_path/Frameworks -rpath @loader_path/Frameworks")
set(CMAKE_SHARED_LINKER_FLAGS "${CMAKE_SHARED_LINKER_FLAGS} -rpath @executable_path/Frameworks -rpath @loader_path/Frameworks")

# ANGLE wrapper for 1.17+
add_library(tinygl4angle SHARED
  external/gl4es/string_utils.c
  external/gl4es/tinygl4angle.c
)
target_link_libraries(tinygl4angle
  "${GLOBAL_LDFLAGS}"
  "-F'${CMAKE_CURRENT_LIST_DIR}/resources/Frameworks'"
  "-framework libEGL"
  "-framework libGLESv2"
)

# AFNetworking
add_library(AFNetworking SHARED
  external/AFNetworking/AFNetworking/AFSecurityPolicy.m
  external/AFNetworking/AFNetworking/AFHTTPSessionManager.m
  external/AFNetworking/AFNetworking/AFURLRequestSerialization.m
  external/AFNetworking/AFNetworking/AFURLSessionManager.m
  external/AFNetworking/AFNetworking/AFNetworkReachabilityManager.m
  external/AFNetworking/AFNetworking/AFURLResponseSerialization.m
  external/AFNetworking/UIKit+AFNetworking/AFNetworkActivityIndicatorManager.m
  external/AFNetworking/UIKit+AFNetworking/AFAutoPurgingImageCache.m
  external/AFNetworking/UIKit+AFNetworking/AFImageDownloader.m
  external/AFNetworking/UIKit+AFNetworking/UIButton+AFNetworking.m
  external/AFNetworking/UIKit+AFNetworking/UIImageView+AFNetworking.m
)
target_link_libraries(AFNetworking
  "-framework CoreGraphics"
  "-framework CoreServices"
  "-framework Security"
  "-framework SystemConfiguration"
  "-framework UIKit"
)

# MinecraftAccount JNI
add_library(PocketJAccountJNI SHARED
  authenticator/MinecraftAccountJNI.m
)
target_link_libraries(PocketJAccountJNI)

# LWJGL 3.4.1 moved callback dispatch from Callback to Upcalls. Keep the
# proven iOS libffi/native core and provide only the new callback entry point.
add_library(lwjgl341compat SHARED
  lwjgl341_compat.c
)
target_link_libraries(lwjgl341compat)

# PocketJ Launcher
add_library(proxy_server_ios SHARED touchcontroller/PocketJTouchTransport.c)

add_executable(PocketJLauncher
  dyld_bypass_validation.m
  dyld_patch_platform.m
  main.m
  main_hook.m
  PocketJEnvironment.c
  PocketJLegacyRenderAliases.m
  JavaLauncher.m
  external/fishhook/fishhook.c
  UIKit+hook.m

  authenticator/BaseAuthenticator.m
  authenticator/LocalAuthenticator.m
  authenticator/MicrosoftAuthenticator.m
  authenticator/YggdrasilAuthenticator.m
  authenticator/PocketJAccountIdentity.m
  authenticator/PocketJTokenStore.m

  ctxbridges/gl_bridge.m
  ctxbridges/osm_bridge.m
  ctxbridges/vk_bridge.m
 
  customcontrols/ControlButton.m
  customcontrols/ControlDrawer.m
  customcontrols/ControlJoystick.m
  customcontrols/ControlLayout.m
  customcontrols/ControlSubButton.m
  customcontrols/CustomControlsUtils.m
  customcontrols/NSPredicateUtilitiesExternal.m

  external/DBNumberedSlider/Classes/DBNumberedSlider.m
  external/NRFileManager/NSFileManager+NRFileManager.m
  external/ballpa1n/HostManager.c
  external/ballpa1n/wrapped/HostManagerBridge.m
  external/mach/mach_excServer.c

  installer/FabricInstallViewController.m
  installer/ForgeInstallViewController.m
  installer/PJLoaderInstallCoordinator.m
  installer/PJLoaderProgressViewController.m
  installer/ModpackInstallViewController.m
  installer/FabricUtils.m
  installer/modpack/ModpackUtils.m
  installer/modpack/ModpackAPI.m
  installer/modpack/CurseForgeAPI.m
  installer/modpack/ModrinthAPI.m

  input/ControllerInput.m
  input/GyroInput.m
  input/KeyboardInput.m
  input/PocketJMainThreadGuard.m
  input/PocketJMainThreadUIKit.m

  AccountListViewController.m
  AppDelegate.m
  CustomControlsViewController.m
  CustomControlsViewController+UndoManager.m
  DownloadProgressViewController.m
  FileListViewController.m
  GameSurfaceView.m
  PocketJGameStartup.c
  PocketJStartupOverlay.m
  JavaGUIViewController.m
  LauncherMenuViewController.m
  LauncherNavigationController.m
  LauncherPreferences.m
  LauncherPreferencesViewController.m
  LauncherPrefContCfgViewController.m
  LauncherPrefGameDirViewController.m
  LauncherPrefManageJREViewController.m
  LauncherProfileEditorViewController.m
  LauncherProfilesViewController.m
  LauncherSplitViewController.m
  MinecraftOptionUtils.m
  MinecraftResourceDownloadTask.m
  MinecraftResourceUtils.m
  Core/PJDownloadActivity.m
  Core/PJLaunchCoordinator.m
  Core/PJResourceAudit.m
  Core/PJInstanceManager.m
  Core/PJComponentResolver.m
  Core/PJInstanceSnapshot.m
  Core/PJResourceStore.m
  PJInstanceCopyViewController.m
  PJInstanceVariantsViewController.m
  PJInstanceDetailViewController.m
  ModManagerViewController.m
  PocketJModStore.m
  PocketJDownloadClient.m
  PocketJDownloadManager.m
  PocketJAddonService.m
  PocketJInstanceContext.m
  PocketJInstanceVerifier.m
  PocketJInstanceLayout.m
  PocketJSharedResources.m
  PocketJCompatPreflight.m
  PocketJArchiveService.m
  PocketJCrashDiagnostics.m
  Core/PJGameLogs.m
  PJLogHistoryController.m
  PocketJModSearchIndex.m
  PocketJChineseModSearch.m
  PocketJModpackImporter.m
  touchcontroller/PocketJTouchController.m
    ModernRootTabBarController.m
    ModernLaunchViewController.m
    ModernSettingsViewController.m
  ModernUITheme.m
  PocketJSymbols.m
  PocketJMotion.m
  PocketJCommunity.m
  PocketJDiskImageManager.m
  PocketJSourceRegistry.m
  PocketJUpdateChecker.m
  PocketJStarPrompt.m
  PocketJSourceListViewController.m
  PocketJUpdatePrompt.m
  PocketJBackgroundManager.m
  PocketJBackgroundSettingsViewController.m
  PocketJResourceLibraryViewController.m
  stikdebug/StikDebugEngine.m
  stikdebug/PocketJPairingHost.m
  stikdebug/PocketJPairingViewController.m
  stikdebug/PocketJPairingFileViewController.m
  stikdebug/StikDebugViewController.m
  PickTextField.m
  PLLogOutputView.m
  PLPickerView.m
  PLPreferences.m
  PLPrefTableViewController.m
  PLProfiles.m
  SceneDelegate.m
  SceneExternalDelegate.m
  SurfaceViewController.m
  SurfaceViewController+ExternalDisplay.m
  SurfaceViewController+LogView.m
  SurfaceViewController+Navigation.m
  TrackedTextField.m
  egl_bridge.m
  ZinkConfig.m
  input_bridge_v3.m
  ios_uikit_bridge.m
  utils.m
)

if("${CMAKE_HOST_SYSTEM_NAME}" MATCHES "Linux|^GNU$|Android")
target_sources(PocketJLauncher PUBLIC non_darwin_utils.m)
endif()

target_link_libraries(PocketJLauncher
  PUBLIC AFNetworking
  proxy_server_ios
  lzma
  "-F'${CMAKE_CURRENT_LIST_DIR}/build'"
  "-F'${CMAKE_CURRENT_LIST_DIR}/resources/Frameworks'"
  "-framework AltKit"
  "-framework BackgroundTasks"
  "-framework AuthenticationServices"
  "-framework AVFoundation"
  "-framework CAltKit"
  "-framework CoreFoundation"
  "-framework CoreGraphics"
  "-framework ImageIO"

  "-framework CoreImage"
  "-framework CoreMotion"
  "-framework GameController"
  "-framework IOKit"
  "-framework Metal"
  "-framework MessageUI"
  "-framework QuartzCore"
  "-framework UIKit"
  "-framework UserNotifications"
  "-framework UniformTypeIdentifiers"
  "${CMAKE_CURRENT_LIST_DIR}/stikdebug/libidevice_ffi.a"
  "-framework Security"
  "-framework SystemConfiguration"
  "-framework UnzipKit"
  "-framework WebKit"
  "-weak_framework SafariServices"
)
set_target_properties(PocketJLauncher PROPERTIES
  MACOSX_BUNDLE TRUE
  MACOSX_FRAMEWORK_IDENTIFIER org.cmake.ExecutableTarget
  MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_LIST_DIR}/Info.plist")

# Java 25 libjli locates the host entry point through dlsym(RTLD_DEFAULT,
# "main"). Export it on the actual native executable, not the Xcode wrapper.
# Keep dynamic exports available (including callbacks discovered with dlsym).
target_link_options(PocketJLauncher PRIVATE "-Wl,-export_dynamic" "-Wl,-u,_main")
