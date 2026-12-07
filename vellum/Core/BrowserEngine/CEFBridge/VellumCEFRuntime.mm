#import "VellumCEFRuntime.h"

#import <AppKit/AppKit.h>
#import <Security/Security.h>

#include <atomic>
#include <memory>
#include <string>
#include <vector>

#include "include/cef_app.h"
#include "include/cef_browser_process_handler.h"
#include "include/cef_command_line.h"
#include "include/cef_version.h"
#include "include/wrapper/cef_library_loader.h"

namespace {

BOOL IsAdHocOrUnsignedBinary(void) {
#if DEBUG
    return YES;
#else
    static BOOL cached = NO;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        SecCodeRef code = NULL;
        if (SecCodeCopySelf(kSecCSDefaultFlags, &code) != errSecSuccess || code == NULL) {
            cached = YES;
            return;
        }
        CFDictionaryRef info = NULL;
        OSStatus status = SecCodeCopySigningInformation(code, kSecCSSigningInformation, &info);
        CFRelease(code);
        if (status != errSecSuccess || info == NULL) {
            cached = YES;
            return;
        }
        NSString *teamID = (__bridge NSString *)CFDictionaryGetValue(info, kSecCodeInfoTeamIdentifier);
        cached = (teamID == nil || teamID.length == 0);
        CFRelease(info);
    });
    return cached;
#endif
}

class VellumCEFApp : public CefApp, public CefBrowserProcessHandler {
public:
    explicit VellumCEFApp(std::vector<std::string> extensionDirs, BOOL useMockKeychain)
        : extension_dirs_(std::move(extensionDirs)),
          use_mock_keychain_(useMockKeychain) {}

    CefRefPtr<CefBrowserProcessHandler> GetBrowserProcessHandler() override {
        return this;
    }

    void OnBeforeCommandLineProcessing(
        const CefString &process_type,
        CefRefPtr<CefCommandLine> command_line
    ) override {
        if (!process_type.empty()) {
            return;
        }

        // Enable modern WebAuthn hybrid/QR passkey transport and conditional UI (merge if already present)
        const std::string requiredFeatures =
            "WebAuthenticationCableV2Support,WebAuthenticationHybridTransport,WebAuthenticationConditionalUI";
        if (command_line->HasSwitch("enable-features")) {
            std::string existing = command_line->GetSwitchValue("enable-features").ToString();
            if (!existing.empty()) {
                command_line->AppendSwitchWithValue("enable-features", existing + "," + requiredFeatures);
            } else {
                command_line->AppendSwitchWithValue("enable-features", requiredFeatures);
            }
        } else {
            command_line->AppendSwitchWithValue("enable-features", requiredFeatures);
        }

        // Suppress background Chromium telemetry/sync/component-updater noise competing with startup & page loads
        command_line->AppendSwitch("disable-background-networking");
        command_line->AppendSwitch("disable-component-update");
        command_line->AppendSwitch("disable-domain-reliability");
        command_line->AppendSwitch("disable-sync");
        command_line->AppendSwitch("no-first-run");
        command_line->AppendSwitch("no-default-browser-check");

        // Avoid Keychain password spam on unsigned / ad-hoc local builds
        if (use_mock_keychain_) {
            command_line->AppendSwitch("use-mock-keychain");
        }

        // Ensure per-context proxy preferences are never locked by a global flag
        if (command_line->HasSwitch("proxy-server")) {
            // Keep explicit user CLI overrides if passed externally, otherwise leave unset
        }

        // Load bundled uBOL + enabled local unpacked Chrome extensions
        if (!extension_dirs_.empty()) {
            std::string joined;
            for (size_t i = 0; i < extension_dirs_.size(); ++i) {
                if (i > 0) joined.push_back(',');
                joined += extension_dirs_[i];
            }
            command_line->AppendSwitchWithValue("load-extension", joined);
        }
    }

    void OnScheduleMessagePumpWork(int64_t delay_ms) override;

private:
    std::vector<std::string> extension_dirs_;
    BOOL use_mock_keychain_;

    IMPLEMENT_REFCOUNTING(VellumCEFApp);
};

} // namespace

@interface VellumCEFRuntime () {
    std::unique_ptr<CefScopedLibraryLoader> _libraryLoader;
    CefRefPtr<VellumCEFApp> _cefApp;
    BOOL _isInitialized;
    BOOL _isShuttingDown;
    BOOL _isPumping;
    BOOL _pendingPumpWork;
    std::atomic<bool> _immediatePumpQueued;
    std::atomic<int64_t> _pendingMinDelayMs;
    std::atomic<bool> _delayedPumpDispatchQueued;
    std::atomic<int> _activeBrowserCount;
    CFAbsoluteTime _scheduledFireTime;
    CFAbsoluteTime _lastActiveTime;
    NSTimer *_pumpTimer;
    NSArray<NSString *> *_extensionDirectories;
    NSString *_rootCachePath;
}
- (void)handleScheduledMessagePumpWorkFromBackground:(int64_t)delayMs;
- (void)scheduleMessagePumpWorkWithDelayMs:(int64_t)delayMs;
@end

namespace {
void VellumCEFApp::OnScheduleMessagePumpWork(int64_t delay_ms) {
    [[VellumCEFRuntime shared] handleScheduledMessagePumpWorkFromBackground:delay_ms];
}
} // namespace

@implementation VellumCEFRuntime

+ (VellumCEFRuntime *)shared {
    static VellumCEFRuntime *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[VellumCEFRuntime alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _extensionDirectories = @[];
        _immediatePumpQueued.store(false);
        _pendingMinDelayMs.store(INT64_MAX);
        _delayedPumpDispatchQueued.store(false);
        _activeBrowserCount.store(0);
        _scheduledFireTime = 0;
        _lastActiveTime = CFAbsoluteTimeGetCurrent();
        NSDictionary<NSString *, NSString *> *env = [[NSProcessInfo processInfo] environment];
        BOOL isXCTest = env[@"XCTestConfigurationFilePath"].length > 0
            || env[@"XCTestBundlePath"].length > 0
            || env[@"XCTestSessionIdentifier"].length > 0
            || NSClassFromString(@"XCTestCase") != nil;
        NSURL *profilesDir = nil;
        if (isXCTest) {
            NSString *tmpPath = [NSString stringWithFormat:@"/tmp/vcef-test-%d", getpid()];
            profilesDir = [NSURL fileURLWithPath:tmpPath isDirectory:YES];
        } else {
            NSURL *appSupport = [[[NSFileManager defaultManager]
                URLsForDirectory:NSApplicationSupportDirectory
                       inDomains:NSUserDomainMask] firstObject];
            profilesDir = [[appSupport URLByAppendingPathComponent:@"Vellum" isDirectory:YES]
                URLByAppendingPathComponent:@"ChromiumProfiles" isDirectory:YES];
        }
        [[NSFileManager defaultManager] createDirectoryAtURL:profilesDir
                                 withIntermediateDirectories:YES
                                                  attributes:nil
                                                       error:nil];
        _rootCachePath = profilesDir.path;
    }
    return self;
}

- (BOOL)isInitialized {
    return _isInitialized;
}

- (NSString *)chromiumVersion {
    return [NSString stringWithFormat:@"%d.%d.%d.%d",
            CHROME_VERSION_MAJOR,
            CHROME_VERSION_MINOR,
            CHROME_VERSION_BUILD,
            CHROME_VERSION_PATCH];
}

- (NSString *)defaultUserAgent {
    return [NSString stringWithFormat:
            @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/%d.0.0.0 Safari/537.36",
            CHROME_VERSION_MAJOR];
}

- (NSString *)rootCachePath {
    return _rootCachePath;
}

- (void)configureExtensionDirectories:(NSArray<NSString *> *)directories {
    _extensionDirectories = [directories copy];
}

- (BOOL)initializeIfNeeded {
    if (_isInitialized) {
        return YES;
    }
    if (_isShuttingDown) {
        return NO;
    }

    NSBundle *mainBundle = [NSBundle mainBundle];
    NSString *frameworkPath = [[mainBundle privateFrameworksPath]
        stringByAppendingPathComponent:@"Chromium Embedded Framework.framework"];
    NSString *frameworkLibPath = [frameworkPath
        stringByAppendingPathComponent:@"Chromium Embedded Framework"];

    if (![[NSFileManager defaultManager] fileExistsAtPath:frameworkLibPath]) {
        NSLog(@"[VellumCEF] Chromium Embedded Framework not found at %@", frameworkLibPath);
        return NO;
    }

    _libraryLoader = std::make_unique<CefScopedLibraryLoader>();
    if (!_libraryLoader->LoadInMain()) {
        NSLog(@"[VellumCEF] Failed to load Chromium Embedded Framework via CefScopedLibraryLoader");
        _libraryLoader.reset();
        return NO;
    }

    NSArray<NSString *> *args = [[NSProcessInfo processInfo] arguments];
    std::vector<std::string> argStrings;
    argStrings.reserve(args.count);
    for (NSString *arg in args) {
        argStrings.emplace_back([arg UTF8String] ?: "");
    }
    std::vector<char *> argvPtrs;
    argvPtrs.reserve(argStrings.size());
    for (auto &s : argStrings) {
        argvPtrs.push_back(s.data());
    }

    CefMainArgs mainArgs(static_cast<int>(argvPtrs.size()), argvPtrs.data());

    CefSettings settings;
    settings.no_sandbox = true;
    settings.external_message_pump = true;
    settings.multi_threaded_message_loop = false;
    settings.persist_session_cookies = true;
    NSAppearance *appearance = [NSApp effectiveAppearance];
    BOOL isDark = [[appearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]]
        isEqualToString:NSAppearanceNameDarkAqua];
    settings.background_color = isDark
        ? CefColorSetARGB(0xFF, 0x1E, 0x1E, 0x1E)
        : CefColorSetARGB(0xFF, 0xFF, 0xFF, 0xFF);
    settings.log_severity = LOGSEVERITY_WARNING;

    CefString(&settings.framework_dir_path) = frameworkPath.UTF8String;
    CefString(&settings.main_bundle_path) = mainBundle.bundlePath.UTF8String;
    CefString(&settings.root_cache_path) = _rootCachePath.UTF8String;

    NSString *globalCachePath = [_rootCachePath stringByAppendingPathComponent:@"Default"];
    [[NSFileManager defaultManager] createDirectoryAtPath:globalCachePath
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    CefString(&settings.cache_path) = globalCachePath.UTF8String;

    std::vector<std::string> validExtDirs;
    for (NSString *dir in _extensionDirectories) {
        NSString *manifestPath = [dir stringByAppendingPathComponent:@"manifest.json"];
        if ([[NSFileManager defaultManager] fileExistsAtPath:manifestPath]) {
            validExtDirs.emplace_back(dir.UTF8String);
        }
    }

    _cefApp = new VellumCEFApp(std::move(validExtDirs), IsAdHocOrUnsignedBinary());

    if (!CefInitialize(mainArgs, settings, _cefApp.get(), nullptr)) {
        NSLog(@"[VellumCEF] CefInitialize failed.");
        _cefApp = nullptr;
        _libraryLoader.reset();
        return NO;
    }

    _isInitialized = YES;
    // Start the required external_message_pump heartbeat (max 33ms interval per CEF docs)
    [self scheduleMessagePumpWorkWithDelayMs:0];
    return YES;
}

- (NSTimeInterval)currentMaxTimerDelay {
    CFAbsoluteTime elapsed = CFAbsoluteTimeGetCurrent() - _lastActiveTime;
    if (elapsed < 0.8) {
        return 0.020; // Active browsing/loading/scrolling: 50Hz ceiling (zero pump stalls)
    } else if (elapsed < 2.0) {
        return 0.060; // Warm cooldown
    } else {
        return 0.250; // Deep idle: 4Hz heartbeat (7.5x fewer wakeups than 30Hz)
    }
}

- (void)handleScheduledMessagePumpWorkFromBackground:(int64_t)delayMs {
    if (delayMs <= 0) {
        if ([NSThread isMainThread] && _isPumping) {
            _pendingPumpWork = YES;
            return;
        }
        bool expected = false;
        if (_immediatePumpQueued.compare_exchange_strong(expected, true, std::memory_order_acq_rel)) {
            dispatch_async(dispatch_get_main_queue(), ^{
                self->_immediatePumpQueued.store(false, std::memory_order_release);
                [self scheduleMessagePumpWorkWithDelayMs:0];
            });
        }
        return;
    }

    if ([NSThread isMainThread] && !_isPumping) {
        [self scheduleMessagePumpWorkWithDelayMs:delayMs];
        return;
    }

    // Coalesce multiple delayed schedule requests keeping the earliest requested delay.
    // Clear _delayedPumpDispatchQueued BEFORE consuming _pendingMinDelayMs (and re-check)
    // so a concurrent background thread posting a shorter delay is never stranded.
    int64_t prev = _pendingMinDelayMs.load(std::memory_order_relaxed);
    while (delayMs < prev && !_pendingMinDelayMs.compare_exchange_weak(prev, delayMs, std::memory_order_acq_rel)) {
    }
    bool expected = false;
    if (_delayedPumpDispatchQueued.compare_exchange_strong(expected, true, std::memory_order_acq_rel)) {
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_delayedPumpDispatchQueued.store(false, std::memory_order_release);
            int64_t minDelay = self->_pendingMinDelayMs.exchange(INT64_MAX, std::memory_order_acq_rel);
            if (minDelay < INT64_MAX) {
                [self scheduleMessagePumpWorkWithDelayMs:minDelay];
            }
        });
    }
}

- (void)scheduleTimerWithInterval:(NSTimeInterval)seconds {
    if (!_isInitialized || _isShuttingDown) {
        return;
    }
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    CFAbsoluteTime targetFire = now + seconds;
    // Never overwrite an already-scheduled timer that will fire sooner
    if (_pumpTimer != nil && _scheduledFireTime > now && _scheduledFireTime <= targetFire + 0.0005) {
        return;
    }

    [_pumpTimer invalidate];
    _pumpTimer = nil;
    _scheduledFireTime = targetFire;

    __weak VellumCEFRuntime *weakSelf = self;
    _pumpTimer = [NSTimer timerWithTimeInterval:seconds
                                        repeats:NO
                                          block:^(__unused NSTimer *timer) {
        VellumCEFRuntime *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf->_pumpTimer = nil;
        strongSelf->_scheduledFireTime = 0;
        [strongSelf doMessageLoopWork];
    }];
    _pumpTimer.tolerance = MIN(seconds * 0.1, 0.002);
    [[NSRunLoop mainRunLoop] addTimer:_pumpTimer forMode:NSRunLoopCommonModes];
}

- (void)scheduleMessagePumpWorkWithDelayMs:(int64_t)delayMs {
    if (!_isInitialized || _isShuttingDown) {
        return;
    }

    if (delayMs <= 0) {
        _lastActiveTime = CFAbsoluteTimeGetCurrent();
        if (_isPumping) {
            _pendingPumpWork = YES;
            return;
        }
        [_pumpTimer invalidate];
        _pumpTimer = nil;
        _scheduledFireTime = 0;
        [self doMessageLoopWork];
        return;
    }

    NSTimeInterval maxDelay = [self currentMaxTimerDelay];
    NSTimeInterval clampedSeconds = MIN(MAX((double)delayMs / 1000.0, 0.001), maxDelay);
    [self scheduleTimerWithInterval:clampedSeconds];
}

- (void)doMessageLoopWork {
    if (!_isInitialized || _isShuttingDown) {
        return;
    }

    if (_isPumping) {
        _pendingPumpWork = YES;
        return;
    }

    [_pumpTimer invalidate];
    _pumpTimer = nil;
    _scheduledFireTime = 0;

    _isPumping = YES;
    CFAbsoluteTime batchStart = CFAbsoluteTimeGetCurrent();
    int iterations = 0;
    do {
        _pendingPumpWork = NO;
        CFAbsoluteTime iterStart = CFAbsoluteTimeGetCurrent();
        CefDoMessageLoopWork();
        CFAbsoluteTime iterEnd = CFAbsoluteTimeGetCurrent();
        if ((iterEnd - iterStart) >= 0.002) {
            _lastActiveTime = iterEnd;
        }
        iterations++;
        // Drain short bursts synchronously (up to 4 iterations within 6ms) to eliminate RunLoop bounce latency
    } while (_pendingPumpWork && _isInitialized && !_isShuttingDown && iterations < 4 && (CFAbsoluteTimeGetCurrent() - batchStart) < 0.006);
    _isPumping = NO;

    if (!_isInitialized || _isShuttingDown) {
        return;
    }

    if (_pendingPumpWork) {
        _pendingPumpWork = NO;
        _lastActiveTime = CFAbsoluteTimeGetCurrent();
        bool expected = false;
        if (_immediatePumpQueued.compare_exchange_strong(expected, true, std::memory_order_acq_rel)) {
            dispatch_async(dispatch_get_main_queue(), ^{
                self->_immediatePumpQueued.store(false, std::memory_order_release);
                [self doMessageLoopWork];
            });
        }
    } else if (_pumpTimer == nil) {
        [self scheduleTimerWithInterval:[self currentMaxTimerDelay]];
    }
}

- (void)registerActiveBrowser {
    _activeBrowserCount.fetch_add(1, std::memory_order_relaxed);
}

- (void)unregisterActiveBrowser {
    int prev = _activeBrowserCount.fetch_sub(1, std::memory_order_relaxed);
    if (prev <= 0) {
        _activeBrowserCount.store(0, std::memory_order_relaxed);
    }
}

- (void)shutdown {
    if (!_isInitialized || _isShuttingDown) {
        return;
    }
    _isShuttingDown = YES;

    [_pumpTimer invalidate];
    _pumpTimer = nil;

    // Drain pending CEF close/OnBeforeClose work until all active browsers finish closing (bounded).
    CFAbsoluteTime deadline = CFAbsoluteTimeGetCurrent() + 0.35;
    int minPasses = 8;
    for (int i = 0; i < 64; ++i) {
        CefDoMessageLoopWork();
        if (i + 1 >= minPasses && _activeBrowserCount.load(std::memory_order_acquire) <= 0) {
            break;
        }
        if (CFAbsoluteTimeGetCurrent() >= deadline) {
            break;
        }
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    }

    CefShutdown();
    _cefApp = nullptr;
    _libraryLoader.reset();
    _isInitialized = NO;
}

@end
