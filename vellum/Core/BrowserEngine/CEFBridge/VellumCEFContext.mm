#import "VellumCEFContext+Internal.h"
#import "VellumCEFRuntime.h"

#include <atomic>
#include <string>

#include "include/base/cef_callback.h"
#include "include/cef_cookie.h"
#include "include/cef_request_context_handler.h"
#include "include/cef_task.h"
#include "include/wrapper/cef_closure_task.h"

namespace {

class BlockCompletionCallback : public CefCompletionCallback {
public:
    explicit BlockCompletionCallback(void (^block)(void)) : block_([block copy]) {}

    void OnComplete() override {
        if (block_) {
            void (^b)(void) = block_;
            dispatch_async(dispatch_get_main_queue(), ^{
                b();
            });
        }
    }

private:
    void (^block_)(void);
    IMPLEMENT_REFCOUNTING(BlockCompletionCallback);
};

class BlockDeleteCookiesCallback : public CefDeleteCookiesCallback {
public:
    explicit BlockDeleteCookiesCallback(void (^block)(void)) : block_([block copy]) {}

    void OnComplete(int num_deleted) override {
        if (block_) {
            void (^b)(void) = block_;
            dispatch_async(dispatch_get_main_queue(), ^{
                b();
            });
        }
    }

private:
    void (^block_)(void);
    IMPLEMENT_REFCOUNTING(BlockDeleteCookiesCallback);
};

class HostCookieDeletingVisitor : public CefCookieVisitor {
public:
    HostCookieDeletingVisitor(std::string targetHost, void (^completion)(void))
        : target_host_(std::move(targetHost)),
          completion_([completion copy]),
          finished_(false) {}

    ~HostCookieDeletingVisitor() override {
        finishIfNeeded();
    }

    bool Visit(const CefCookie &cookie, int count, int total, bool &deleteCookie) override {
        std::string domain = CefString(&cookie.domain).ToString();
        if (!domain.empty() && domain.front() == '.') {
            domain.erase(domain.begin());
        }
        std::string lowerDomain = domain;
        std::transform(lowerDomain.begin(), lowerDomain.end(), lowerDomain.begin(), [](unsigned char c) {
            return static_cast<char>(std::tolower(c));
        });

        if (lowerDomain == target_host_ ||
            (lowerDomain.size() > target_host_.size() &&
             lowerDomain.compare(lowerDomain.size() - target_host_.size(), target_host_.size(), target_host_) == 0 &&
             lowerDomain[lowerDomain.size() - target_host_.size() - 1] == '.') ||
            (target_host_.size() > lowerDomain.size() &&
             target_host_.compare(target_host_.size() - lowerDomain.size(), lowerDomain.size(), lowerDomain) == 0 &&
             target_host_[target_host_.size() - lowerDomain.size() - 1] == '.')) {
            deleteCookie = true;
        }

        if (count + 1 >= total) {
            finishIfNeeded();
        }
        return true;
    }

private:
    void finishIfNeeded() {
        bool expected = false;
        if (finished_.compare_exchange_strong(expected, true) && completion_) {
            void (^b)(void) = completion_;
            dispatch_async(dispatch_get_main_queue(), ^{
                b();
            });
        }
    }

    std::string target_host_;
    void (^completion_)(void);
    std::atomic<bool> finished_;
    IMPLEMENT_REFCOUNTING(HostCookieDeletingVisitor);
};

void RunOnUIThread(void (^block)(void)) {
    if (![[VellumCEFRuntime shared] isInitialized]) {
        dispatch_async(dispatch_get_main_queue(), block);
        return;
    }
    if (CefCurrentlyOn(TID_UI)) {
        block();
    } else {
        void (^copied)(void) = [block copy];
        CefPostTask(TID_UI, base::BindOnce(^(void (^b)(void)) {
            b();
        }, copied));
    }
}

} // namespace

@interface VellumCEFContext () {
    CefRefPtr<CefRequestContext> _requestContext;
    BOOL _contextInitialized;
    NSMutableArray<void (^)(CefRefPtr<CefRequestContext>)> *_pendingReadyBlocks;
    NSString *_identifier;
    BOOL _isPrivate;
    NSString *_cachePath;
    VellumCEFCookiePolicy _cookiePolicy;
}
- (void)handleRequestContextInitialized:(CefRefPtr<CefRequestContext>)context;
@end

namespace {

class VellumCEFRequestContextHandler : public CefRequestContextHandler {
public:
    explicit VellumCEFRequestContextHandler(VellumCEFContext *owner) : owner_(owner) {}

    void OnRequestContextInitialized(CefRefPtr<CefRequestContext> request_context) override {
        VellumCEFContext *owner = owner_;
        if (owner) {
            [owner handleRequestContextInitialized:request_context];
        }
    }

private:
    __weak VellumCEFContext *owner_;
    IMPLEMENT_REFCOUNTING(VellumCEFRequestContextHandler);
};

} // namespace

@implementation VellumCEFContext

- (instancetype)initWithIdentifier:(NSString *)identifier isPrivate:(BOOL)isPrivate {
    self = [super init];
    if (self) {
        _identifier = [identifier copy];
        _isPrivate = isPrivate;
        _cookiePolicy = VellumCEFCookiePolicyAllowAll;
        _contextInitialized = NO;
        _pendingReadyBlocks = [NSMutableArray array];

        if (!isPrivate) {
            NSString *root = [VellumCEFRuntime shared].rootCachePath;
            NSString *spaceDir = [root stringByAppendingPathComponent:identifier];
            [[NSFileManager defaultManager] createDirectoryAtPath:spaceDir
                                      withIntermediateDirectories:YES
                                                       attributes:nil
                                                            error:nil];
            _cachePath = spaceDir;
        }
    }
    return self;
}

- (NSString *)identifier {
    return _identifier;
}

- (BOOL)isPrivate {
    return _isPrivate;
}

- (NSString *)cachePath {
    return _cachePath;
}

- (VellumCEFCookiePolicy)cookiePolicy {
    return _cookiePolicy;
}

- (CefRefPtr<CefRequestContext>)cefRequestContext {
    if (_requestContext) {
        return _requestContext;
    }
    if (![[VellumCEFRuntime shared] isInitialized]) {
        if ([NSThread isMainThread]) {
            [[VellumCEFRuntime shared] initializeIfNeeded];
        }
        if (![[VellumCEFRuntime shared] isInitialized]) {
            return nullptr;
        }
    }

    CefRequestContextSettings settings;
    settings.persist_session_cookies = !_isPrivate;
    if (!_isPrivate && _cachePath.length > 0) {
        CefString(&settings.cache_path) = _cachePath.UTF8String;
    }

    CefRefPtr<VellumCEFRequestContextHandler> handler = new VellumCEFRequestContextHandler(self);
    _requestContext = CefRequestContext::CreateContext(settings, handler);
    return _requestContext;
}

- (void)handleRequestContextInitialized:(CefRefPtr<CefRequestContext>)context {
    _contextInitialized = YES;
    if (!_requestContext && context) {
        _requestContext = context;
    }
    NSArray<void (^)(CefRefPtr<CefRequestContext>)> *queued = [_pendingReadyBlocks copy];
    [_pendingReadyBlocks removeAllObjects];
    CefRefPtr<CefRequestContext> readyCtx = _requestContext ?: context;
    for (void (^block)(CefRefPtr<CefRequestContext>) in queued) {
        block(readyCtx);
    }
}

- (void)withInitializedContext:(void (^)(CefRefPtr<CefRequestContext> ctx))block {
    __weak VellumCEFContext *weakSelf = self;
    void (^copiedBlock)(CefRefPtr<CefRequestContext>) = [block copy];
    RunOnUIThread(^{
        VellumCEFContext *strongSelf = weakSelf;
        if (!strongSelf) {
            copiedBlock(nullptr);
            return;
        }
        CefRefPtr<CefRequestContext> ctx = [strongSelf cefRequestContext];
        if (!ctx) {
            copiedBlock(nullptr);
            return;
        }
        if (strongSelf->_contextInitialized) {
            copiedBlock(ctx);
        } else {
            [strongSelf->_pendingReadyBlocks addObject:copiedBlock];
        }
    });
}

- (void)applyProxyMode:(VellumCEFProxyMode)mode
            socks5Port:(NSInteger)port
            completion:(void (^)(void))completion {
    [self withInitializedContext:^(CefRefPtr<CefRequestContext> ctx) {
        if (ctx) {
            CefRefPtr<CefDictionaryValue> proxyDict = CefDictionaryValue::Create();
            switch (mode) {
                case VellumCEFProxyModeSystem:
                    proxyDict->SetString("mode", "system");
                    break;
                case VellumCEFProxyModeDirect:
                    proxyDict->SetString("mode", "direct");
                    break;
                case VellumCEFProxyModeSocks5: {
                    proxyDict->SetString("mode", "fixed_servers");
                    std::string server = "socks5://127.0.0.1:" + std::to_string(port);
                    proxyDict->SetString("server", server);
                    break;
                }
                case VellumCEFProxyModeFailClosed:
                    proxyDict->SetString("mode", "fixed_servers");
                    proxyDict->SetString("server", "socks5://127.0.0.1:1");
                    break;
            }

            CefRefPtr<CefValue> val = CefValue::Create();
            val->SetDictionary(proxyDict);
            CefString err;
            ctx->SetPreference("proxy", val, err);
        }

        if (completion) {
            dispatch_async(dispatch_get_main_queue(), completion);
        }
    }];
}

- (void)applyCookiePolicy:(VellumCEFCookiePolicy)policy
               completion:(void (^)(void))completion {
    _cookiePolicy = policy;
    [self withInitializedContext:^(CefRefPtr<CefRequestContext> ctx) {
        if (ctx) {
            CefRefPtr<CefValue> modeVal = CefValue::Create();
            cef_content_setting_values_t cookieSetting = CEF_CONTENT_SETTING_VALUE_ALLOW;
            switch (policy) {
                case VellumCEFCookiePolicyAllowAll:
                    modeVal->SetInt(0); // kOff
                    cookieSetting = CEF_CONTENT_SETTING_VALUE_ALLOW;
                    break;
                case VellumCEFCookiePolicyBlockThirdParty:
                    modeVal->SetInt(1); // kBlockThirdParty
                    cookieSetting = CEF_CONTENT_SETTING_VALUE_ALLOW;
                    break;
                case VellumCEFCookiePolicyBlockAll:
                    modeVal->SetInt(1);
                    cookieSetting = CEF_CONTENT_SETTING_VALUE_BLOCK;
                    break;
            }
            CefString err;
            ctx->SetPreference("profile.cookie_controls_mode", modeVal, err);
            ctx->SetContentSetting("", "", CEF_CONTENT_SETTING_TYPE_COOKIES, cookieSetting);
        }

        if (completion) {
            dispatch_async(dispatch_get_main_queue(), completion);
        }
    }];
}

- (void)applyAcceptLanguages:(NSString *)acceptLanguages {
    // Chromium's intl.accept_languages pref expects bare comma-separated BCP-47 tags (no ";q=" weights).
    NSString *effective = nil;
    if (acceptLanguages.length > 0) {
        NSArray<NSString *> *parts = [acceptLanguages componentsSeparatedByString:@","];
        NSMutableArray<NSString *> *cleaned = [NSMutableArray arrayWithCapacity:parts.count];
        for (NSString *part in parts) {
            NSString *tag = [[part componentsSeparatedByString:@";"].firstObject
                stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (tag.length > 0 && ![cleaned containsObject:tag]) {
                [cleaned addObject:tag];
            }
        }
        if (cleaned.count > 0) {
            effective = [cleaned componentsJoinedByString:@","];
        }
    }
    if (effective.length == 0) {
        NSArray<NSString *> *preferred = [NSLocale preferredLanguages];
        if (preferred.count > 0) {
            NSUInteger count = MIN(preferred.count, (NSUInteger)3);
            effective = [[preferred subarrayWithRange:NSMakeRange(0, count)] componentsJoinedByString:@","];
        } else {
            effective = @"en-US,en";
        }
    }
    NSString *copied = [effective copy];
    [self withInitializedContext:^(CefRefPtr<CefRequestContext> ctx) {
        if (!ctx) return;

        CefRefPtr<CefValue> val = CefValue::Create();
        val->SetString(copied.UTF8String);
        CefString err;
        ctx->SetPreference("intl.accept_languages", val, err);
    }];
}

- (void)clearDataTypes:(VellumCEFClearDataOptions)types
               forHost:(NSString *)host
            completion:(void (^)(void))completion {
    NSString *cleanHost = [[host ?: @"" stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];

    [self withInitializedContext:^(CefRefPtr<CefRequestContext> ctx) {
        if (!ctx) {
            if (completion) dispatch_async(dispatch_get_main_queue(), completion);
            return;
        }

        dispatch_group_t group = dispatch_group_create();

        BOOL shouldClearCookies = (types & VellumCEFClearDataCookies) != 0 || (types & VellumCEFClearDataAll) == VellumCEFClearDataAll;
        BOOL shouldClearCache = (types & VellumCEFClearDataCache) != 0 || (types & VellumCEFClearDataAll) == VellumCEFClearDataAll;

        if (shouldClearCookies) {
            CefRefPtr<CefCookieManager> cookieManager = ctx->GetCookieManager(nullptr);
            if (cookieManager) {
                dispatch_group_enter(group);
                if (cleanHost.length == 0) {
                    CefRefPtr<BlockDeleteCookiesCallback> cb = new BlockDeleteCookiesCallback(^{
                        dispatch_group_leave(group);
                    });
                    if (!cookieManager->DeleteCookies("", "", cb)) {
                        dispatch_group_leave(group);
                    }
                } else {
                    std::string targetHost = cleanHost.UTF8String;
                    CefRefPtr<HostCookieDeletingVisitor> visitor = new HostCookieDeletingVisitor(targetHost, ^{
                        dispatch_group_leave(group);
                    });
                    if (!cookieManager->VisitAllCookies(visitor)) {
                        dispatch_group_leave(group);
                    }
                }
            }
        }

        if (shouldClearCache) {
            dispatch_group_enter(group);
            CefRefPtr<BlockCompletionCallback> cb = new BlockCompletionCallback(^{
                dispatch_group_leave(group);
            });
            ctx->ClearHttpCache(cb);
        }

        dispatch_group_notify(group, dispatch_get_main_queue(), ^{
            if (completion) {
                completion();
            }
        });
    }];
}

@end
