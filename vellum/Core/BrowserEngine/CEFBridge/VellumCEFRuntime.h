#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface VellumCEFRuntime : NSObject

@property (class, nonatomic, readonly) VellumCEFRuntime *shared;
@property (nonatomic, readonly) BOOL isInitialized;
@property (nonatomic, readonly, copy) NSString *chromiumVersion;
@property (nonatomic, readonly, copy) NSString *defaultUserAgent;
@property (nonatomic, readonly, copy) NSString *rootCachePath;

/// Configures extension directory paths to pass to Chromium on initialization.
/// Must be called before `initializeIfNeeded`.
- (void)configureExtensionDirectories:(NSArray<NSString *> *)directories;

/// Loads Chromium Embedded Framework and initializes CEF with external message pump.
/// Safe to call multiple times; returns YES if initialized.
- (BOOL)initializeIfNeeded;

/// Shuts down CEF cleanly during app termination.
- (void)shutdown;

/// Drives one slice of CEF work on the main thread when needed.
- (void)doMessageLoopWork;

/// Tracks active live CEF browser instances so shutdown drains OnBeforeClose cleanly.
- (void)registerActiveBrowser;
- (void)unregisterActiveBrowser;

@end

NS_ASSUME_NONNULL_END
