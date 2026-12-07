#import "VellumCEFBrowser.h"
#import "VellumCEFContext+Internal.h"
#import "VellumCEFRuntime.h"

#include <atomic>
#include <cmath>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

#include "include/base/cef_callback.h"
#include "include/cef_browser.h"
#include "include/cef_client.h"
#include "include/cef_context_menu_handler.h"
#include "include/cef_devtools_message_observer.h"
#include "include/cef_dialog_handler.h"
#include "include/cef_display_handler.h"
#include "include/cef_download_handler.h"
#include "include/cef_find_handler.h"
#include "include/cef_focus_handler.h"
#include "include/cef_jsdialog_handler.h"
#include "include/cef_life_span_handler.h"
#include "include/cef_load_handler.h"
#include "include/cef_parser.h"
#include "include/cef_permission_handler.h"
#include "include/cef_process_message.h"
#include "include/cef_request_handler.h"
#include "include/cef_resource_request_handler.h"
#include "include/cef_task.h"
#include "include/wrapper/cef_closure_task.h"

NSErrorDomain const VellumCEFErrorDomain = @"com.vellumbrowser.cef.error";

static const int kMenuIdBack = MENU_ID_USER_FIRST + 1;
static const int kMenuIdForward = MENU_ID_USER_FIRST + 2;
static const int kMenuIdReload = MENU_ID_USER_FIRST + 3;
static const int kMenuIdOpenLinkNewTab = MENU_ID_USER_FIRST + 4;
static const int kMenuIdCopyLink = MENU_ID_USER_FIRST + 5;
static const int kMenuIdDownloadLink = MENU_ID_USER_FIRST + 6;
static const int kMenuIdDownloadImage = MENU_ID_USER_FIRST + 7;
static const int kMenuIdDownloadMedia = MENU_ID_USER_FIRST + 8;
static const int kMenuIdInspect = MENU_ID_USER_FIRST + 9;

#pragma mark - Helpers

namespace {

std::string LowercaseString(std::string s) {
    std::transform(s.begin(), s.end(), s.begin(), [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
    return s;
}

std::string ExtractHostFromURL(const std::string &url) {
    CefURLParts parts;
    if (!CefParseURL(url, parts)) {
        return "";
    }
    return LowercaseString(CefString(&parts.host).ToString());
}

bool IsIPv4Literal(const std::string &host) {
    if (host.empty()) return false;
    int dots = 0;
    for (char c : host) {
        if (c == '.') {
            dots++;
        } else if (c < '0' || c > '9') {
            return false;
        }
    }
    return dots == 3;
}

std::string RegistrableDomainApprox(const std::string &rawHost) {
    std::string host = rawHost;
    while (!host.empty() && host.back() == '.') {
        host.pop_back();
    }
    if (host.empty() || IsIPv4Literal(host) || host.find(':') != std::string::npos) {
        return host;
    }
    auto dot1 = host.rfind('.');
    if (dot1 == std::string::npos || dot1 == 0) return host;
    auto dot2 = host.rfind('.', dot1 - 1);
    if (dot2 == std::string::npos) return host;

    static const std::unordered_set<std::string> kTwoPartPublicSuffixes = {
        "co.uk", "org.uk", "ac.uk", "gov.uk", "me.uk",
        "com.au", "net.au", "org.au", "edu.au",
        "co.jp", "ne.jp", "or.jp", "ac.jp", "go.jp",
        "com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn",
        "com.hk", "com.tw", "com.sg", "com.br", "com.mx",
        "co.kr", "co.nz", "co.in", "co.za", "github.io"
    };
    std::string lastTwo = host.substr(dot2 + 1);
    if (kTwoPartPublicSuffixes.find(lastTwo) != kTwoPartPublicSuffixes.end()) {
        auto dot3 = host.rfind('.', dot2 - 1);
        if (dot3 == std::string::npos) return host;
        return host.substr(dot3 + 1);
    }
    return lastTwo;
}

NSString *NormalizeAcceptLanguageForChromium(NSString *acceptLanguage) {
    if (acceptLanguage.length == 0) return nil;
    NSArray<NSString *> *parts = [acceptLanguage componentsSeparatedByString:@","];
    NSMutableArray<NSString *> *cleaned = [NSMutableArray arrayWithCapacity:parts.count];
    for (NSString *part in parts) {
        NSString *tag = [[part componentsSeparatedByString:@";"].firstObject
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (tag.length > 0 && ![cleaned containsObject:tag]) {
            [cleaned addObject:tag];
        }
    }
    return cleaned.count > 0 ? [cleaned componentsJoinedByString:@","] : nil;
}

bool IsThirdParty(const std::string &requestHost, const std::string &firstPartyHost) {
    if (requestHost.empty() || firstPartyHost.empty()) return false;
    return RegistrableDomainApprox(requestHost) != RegistrableDomainApprox(firstPartyHost);
}

const std::unordered_set<std::string> &TrackerDomains() {
    static const std::unordered_set<std::string> kDomains = {
        "google-analytics.com",
        "googletagmanager.com",
        "doubleclick.net",
        "googleadservices.com",
        "facebook.net",
        "connect.facebook.net",
        "analytics.twitter.com",
        "ads-twitter.com",
        "snap.licdn.com",
        "px.ads.linkedin.com",
        "bat.bing.com",
        "clarity.ms",
        "cdn.segment.com",
        "api.segment.io",
        "api.amplitude.com",
        "cdn.amplitude.com",
        "mixpanel.com",
        "api.mixpanel.com",
        "fullstory.com",
        "edge.fullstory.com",
        "static.hotjar.com",
        "script.hotjar.com",
        "intercom.io",
        "widget.intercom.io",
        "static.intercomassets.com"
    };
    return kDomains;
}

bool IsKnownTrackerHost(const std::string &host) {
    if (host.empty()) return false;
    const auto &domains = TrackerDomains();
    std::string candidate = host;
    while (!candidate.empty()) {
        if (domains.find(candidate) != domains.end()) {
            return true;
        }
        auto dot = candidate.find('.');
        if (dot == std::string::npos) break;
        candidate = candidate.substr(dot + 1);
    }
    return false;
}

NSError *MapCEFError(cef_errorcode_t code, const std::string &errorText, NSString *failingURL) {
    NSInteger mappedNSURLError = NSURLErrorUnknown;
    switch (code) {
        case ERR_INTERNET_DISCONNECTED:
        case ERR_NETWORK_CHANGED:
        case ERR_ADDRESS_UNREACHABLE:
            mappedNSURLError = NSURLErrorNotConnectedToInternet;
            break;
        case ERR_CONNECTION_REFUSED:
        case ERR_CONNECTION_FAILED:
        case ERR_PROXY_CONNECTION_FAILED:
            mappedNSURLError = NSURLErrorCannotConnectToHost;
            break;
        case ERR_CONNECTION_RESET:
        case ERR_CONNECTION_CLOSED:
        case ERR_CONNECTION_ABORTED:
            mappedNSURLError = NSURLErrorNetworkConnectionLost;
            break;
        case ERR_NAME_NOT_RESOLVED:
        case ERR_NAME_RESOLUTION_FAILED:
            mappedNSURLError = NSURLErrorCannotFindHost;
            break;
        case ERR_INVALID_URL:
            mappedNSURLError = NSURLErrorBadURL;
            break;
        case ERR_TIMED_OUT:
        case ERR_CONNECTION_TIMED_OUT:
            mappedNSURLError = NSURLErrorTimedOut;
            break;
        case ERR_CERT_COMMON_NAME_INVALID:
        case ERR_CERT_DATE_INVALID:
        case ERR_CERT_AUTHORITY_INVALID:
        case ERR_CERT_CONTAINS_ERRORS:
        case ERR_CERT_REVOKED:
        case ERR_CERT_INVALID:
        case ERR_CERT_WEAK_SIGNATURE_ALGORITHM:
        case ERR_CERT_NON_UNIQUE_NAME:
        case ERR_CERT_WEAK_KEY:
        case ERR_CERT_NAME_CONSTRAINT_VIOLATION:
        case ERR_CERT_VALIDITY_TOO_LONG:
            mappedNSURLError = NSURLErrorServerCertificateUntrusted;
            break;
        case ERR_SSL_PROTOCOL_ERROR:
        case ERR_SSL_VERSION_OR_CIPHER_MISMATCH:
            mappedNSURLError = NSURLErrorSecureConnectionFailed;
            break;
        case ERR_ABORTED:
            mappedNSURLError = NSURLErrorCancelled;
            break;
        default:
            break;
    }

    NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
    userInfo[NSLocalizedDescriptionKey] = errorText.empty()
        ? [NSString stringWithFormat:@"CEF Error (%d)", (int)code]
        : [NSString stringWithUTF8String:errorText.c_str()];
    if (failingURL.length > 0) {
        userInfo[NSURLErrorFailingURLStringErrorKey] = failingURL;
        NSURL *urlObj = [NSURL URLWithString:failingURL];
        if (urlObj) {
            userInfo[NSURLErrorFailingURLErrorKey] = urlObj;
        }
    }

    if (mappedNSURLError != NSURLErrorUnknown) {
        return [NSError errorWithDomain:NSURLErrorDomain code:mappedNSURLError userInfo:userInfo];
    }
    return [NSError errorWithDomain:VellumCEFErrorDomain code:(NSInteger)code userInfo:userInfo];
}

CefRefPtr<CefDictionaryValue> DictionaryFromJSONObject(NSDictionary *dict);
CefRefPtr<CefListValue> ListFromJSONArray(NSArray *array);

CefRefPtr<CefValue> CefValueFromObjC(id obj) {
    CefRefPtr<CefValue> val = CefValue::Create();
    if (!obj || obj == [NSNull null]) {
        val->SetNull();
    } else if ([obj isKindOfClass:[NSNumber class]]) {
        NSNumber *num = (NSNumber *)obj;
        if (CFGetTypeID((__bridge CFTypeRef)num) == CFBooleanGetTypeID()) {
            val->SetBool(num.boolValue);
        } else if (strcmp(num.objCType, @encode(double)) == 0 || strcmp(num.objCType, @encode(float)) == 0) {
            val->SetDouble(num.doubleValue);
        } else {
            val->SetInt(num.intValue);
        }
    } else if ([obj isKindOfClass:[NSString class]]) {
        val->SetString([(NSString *)obj UTF8String] ?: "");
    } else if ([obj isKindOfClass:[NSDictionary class]]) {
        val->SetDictionary(DictionaryFromJSONObject((NSDictionary *)obj));
    } else if ([obj isKindOfClass:[NSArray class]]) {
        val->SetList(ListFromJSONArray((NSArray *)obj));
    }
    return val;
}

CefRefPtr<CefDictionaryValue> DictionaryFromJSONObject(NSDictionary *dict) {
    CefRefPtr<CefDictionaryValue> cefDict = CefDictionaryValue::Create();
    for (id key in dict) {
        if (![key isKindOfClass:[NSString class]]) continue;
        cefDict->SetValue([(NSString *)key UTF8String], CefValueFromObjC(dict[key]));
    }
    return cefDict;
}

CefRefPtr<CefListValue> ListFromJSONArray(NSArray *array) {
    CefRefPtr<CefListValue> cefList = CefListValue::Create();
    for (NSUInteger i = 0; i < array.count; ++i) {
        cefList->SetValue(i, CefValueFromObjC(array[i]));
    }
    return cefList;
}

void RunOnCEFUI(void (^block)(void)) {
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

CefRefPtr<CefDictionaryValue> ExtraInfoFromUserScripts(NSArray<VellumCEFUserScript *> *scripts) {
    CefRefPtr<CefDictionaryValue> dict = CefDictionaryValue::Create();
    CefRefPtr<CefListValue> list = CefListValue::Create();
    size_t idx = 0;
    for (VellumCEFUserScript *script in scripts) {
        // Main-world scripts run natively in VellumCEFHelperMain without CDP.
        if (script.worldName.length > 0 || script.source.length == 0) continue;
        CefRefPtr<CefDictionaryValue> item = CefDictionaryValue::Create();
        item->SetString("name", script.name.length > 0 ? script.name.UTF8String : "");
        item->SetString("source", script.source.UTF8String);
        item->SetBool("atDocumentStart", script.atDocumentStart);
        item->SetBool("forMainFrameOnly", script.forMainFrameOnly);
        list->SetDictionary(idx++, item);
    }
    dict->SetList("scripts", list);
    return dict;
}

cef_color_t AdaptiveBackgroundColor() {
    NSAppearance *appearance = [NSApp effectiveAppearance];
    BOOL isDark = [[appearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]]
        isEqualToString:NSAppearanceNameDarkAqua];
    return isDark
        ? CefColorSetARGB(0xFF, 0x1E, 0x1E, 0x1E)
        : CefColorSetARGB(0xFF, 0xFF, 0xFF, 0xFF);
}

} // namespace

#pragma mark - VellumCEFUserScript

@implementation VellumCEFUserScript

- (instancetype)initWithName:(NSString *)name
                      source:(NSString *)source
             atDocumentStart:(BOOL)atDocumentStart
            forMainFrameOnly:(BOOL)forMainFrameOnly
                   worldName:(NSString *)worldName {
    self = [super init];
    if (self) {
        _name = [name copy];
        _source = [source copy];
        _atDocumentStart = atDocumentStart;
        _forMainFrameOnly = forMainFrameOnly;
        _worldName = [worldName copy];
    }
    return self;
}

@end

#pragma mark - VellumCEFDownloadHandle

@interface VellumCEFDownloadHandle () {
    uint32_t _downloadID;
    int64_t _expectedSize;
    NSProgress *_progress;
    CefRefPtr<CefDownloadItemCallback> _cancelCallback;
    BOOL _cancelled;
}
- (instancetype)initWithDownloadID:(uint32_t)downloadID
                       originalURL:(NSURL *)originalURL
                 suggestedFilename:(NSString *)suggestedFilename
                 preferredFilename:(nullable NSString *)preferredFilename
                          mimeType:(nullable NSString *)mimeType
                      expectedSize:(int64_t)expectedSize;
- (void)updateWithReceivedBytes:(int64_t)received
                     totalBytes:(int64_t)total
                     currentURL:(nullable NSURL *)currentURL
                     isComplete:(BOOL)isComplete
                     isCanceled:(BOOL)isCanceled
                 cancelCallback:(CefRefPtr<CefDownloadItemCallback>)callback;
@end

@implementation VellumCEFDownloadHandle

- (instancetype)initWithDownloadID:(uint32_t)downloadID
                       originalURL:(NSURL *)originalURL
                 suggestedFilename:(NSString *)suggestedFilename
                 preferredFilename:(NSString *)preferredFilename
                          mimeType:(NSString *)mimeType
                      expectedSize:(int64_t)expectedSize {
    self = [super init];
    if (self) {
        _downloadID = downloadID;
        _originalURL = [originalURL copy];
        _suggestedFilename = [suggestedFilename copy];
        _preferredFilename = [preferredFilename copy];
        _mimeType = [mimeType copy];
        _expectedSize = MAX(0, expectedSize);
        _progress = [NSProgress progressWithTotalUnitCount:MAX(0, expectedSize)];
    }
    return self;
}

- (uint32_t)downloadID { return _downloadID; }
- (int64_t)expectedSize { return _expectedSize; }
- (NSProgress *)progress { return _progress; }

- (void)cancel {
    _cancelled = YES;
    CefRefPtr<CefDownloadItemCallback> cb = _cancelCallback;
    if (cb) {
        RunOnCEFUI(^{
            cb->Cancel();
        });
    }
}

- (void)clearHandlers {
    self.onDestinationRequest = nil;
    self.onRedirect = nil;
    self.onFinish = nil;
    self.onFail = nil;
    _cancelCallback = nullptr;
}

- (void)updateWithReceivedBytes:(int64_t)received
                     totalBytes:(int64_t)total
                     currentURL:(NSURL *)currentURL
                     isComplete:(BOOL)isComplete
                     isCanceled:(BOOL)isCanceled
                 cancelCallback:(CefRefPtr<CefDownloadItemCallback>)callback {
    _cancelCallback = callback;
    if (total > 0) {
        _expectedSize = total;
        _progress.totalUnitCount = total;
    }
    if (received >= 0) {
        _progress.completedUnitCount = received;
    }

    if (currentURL && ![currentURL isEqual:self.originalURL]) {
        self.originalURL = currentURL;
        void (^onRedirect)(NSURL *) = self.onRedirect;
        if (onRedirect) {
            dispatch_async(dispatch_get_main_queue(), ^{
                onRedirect(currentURL);
            });
        }
    }

    if (isComplete) {
        if (_expectedSize > 0) {
            _progress.completedUnitCount = _expectedSize;
        }
        void (^onFinish)(void) = self.onFinish;
        _cancelCallback = nullptr;
        if (onFinish) {
            dispatch_async(dispatch_get_main_queue(), ^{
                onFinish();
            });
        }
    } else if (isCanceled && !_cancelled) {
        void (^onFail)(NSError *) = self.onFail;
        _cancelCallback = nullptr;
        if (onFail) {
            NSError *err = [NSError errorWithDomain:VellumCEFErrorDomain
                                               code:ERR_ABORTED
                                           userInfo:@{NSLocalizedDescriptionKey: @"Download interrupted or cancelled."}];
            dispatch_async(dispatch_get_main_queue(), ^{
                onFail(err);
            });
        }
    }
}

@end

#pragma mark - Offscreen Window Host for Detached/Background Tabs

@interface VellumCEFOffscreenHost : NSObject
+ (NSWindow *)sharedWindow;
+ (void)attachIfDetached:(NSView *)view;
+ (void)detachIfHosted:(NSView *)view;
@end

@implementation VellumCEFOffscreenHost

+ (NSWindow *)sharedWindow {
    static NSWindow *window = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        // Place within the main screen's visible frame (alpha=0, ignoresMouseEvents, ordered back)
        // so Chromium always inherits a real NSScreen, 2x Retina backingScaleFactor, and valid DisplayLink.
        NSScreen *screen = [NSScreen mainScreen] ?: NSScreen.screens.firstObject;
        NSPoint origin = screen ? screen.visibleFrame.origin : NSMakePoint(0, 0);
        NSRect rect = NSMakeRect(origin.x, origin.y, 1280, 800);
        window = [[NSWindow alloc] initWithContentRect:rect
                                             styleMask:NSWindowStyleMaskBorderless
                                               backing:NSBackingStoreBuffered
                                                 defer:NO];
        window.releasedWhenClosed = NO;
        window.alphaValue = 0.0;
        window.ignoresMouseEvents = YES;
        window.excludedFromWindowsMenu = YES;
        window.collectionBehavior = NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle;
        window.contentView = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 1280, 800)];
        [window orderBack:nil];
    });
    return window;
}

+ (void)attachIfDetached:(NSView *)view {
    if (!view || view.window != nil) return;
    NSWindow *win = [self sharedWindow];
    NSView *root = win.contentView;
    if (view.frame.size.width <= 0 || view.frame.size.height <= 0) {
        view.frame = root.bounds;
    }
    if (view.superview != root) {
        [view removeFromSuperview];
        [root addSubview:view];
    }
}

+ (void)detachIfHosted:(NSView *)view {
    if (!view) return;
    NSWindow *win = [self sharedWindow];
    if (view.superview == win.contentView) {
        [view removeFromSuperview];
    }
}

@end

#pragma mark - VellumCEFContainerView

@interface VellumCEFBrowser (ContainerCallbacks)
- (void)handleMovedToVisibleWindow;
- (void)focusBrowser;
@end

@interface VellumCEFContainerView : NSView
@property (nonatomic, weak, nullable) VellumCEFBrowser *ownerBrowser;
@property (nonatomic, weak, nullable) NSView *cefChildView;
@property (nonatomic, assign) BOOL hasBeenInOffscreenHost;
@end

@implementation VellumCEFContainerView

- (void)applyAdaptiveLayerBackground {
    BOOL isDark = [[self.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]]
        isEqualToString:NSAppearanceNameDarkAqua];
    self.layer.backgroundColor = isDark
        ? [NSColor colorWithSRGBRed:0x1E / 255.0 green:0x1E / 255.0 blue:0x1E / 255.0 alpha:1.0].CGColor
        : NSColor.whiteColor.CGColor;
}

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        self.wantsLayer = YES;
        self.autoresizesSubviews = YES;
        [self applyAdaptiveLayerBackground];
    }
    return self;
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self applyAdaptiveLayerBackground];
}

- (void)layout {
    [super layout];
    if (self.cefChildView &&
        self.bounds.size.width > 0 &&
        self.bounds.size.height > 0 &&
        !NSEqualRects(self.cefChildView.frame, self.bounds)) {
        self.cefChildView.frame = self.bounds;
    }
}

- (void)setFrameSize:(NSSize)newSize {
    [super setFrameSize:newSize];
    if (self.cefChildView && newSize.width > 0 && newSize.height > 0) {
        self.cefChildView.frame = self.bounds;
    }
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (self.cefChildView && self.bounds.size.width > 0 && self.bounds.size.height > 0 &&
        !NSEqualRects(self.cefChildView.frame, self.bounds)) {
        self.cefChildView.frame = self.bounds;
    }
    NSWindow *offscreenWin = [VellumCEFOffscreenHost sharedWindow];
    if (self.window == offscreenWin) {
        self.hasBeenInOffscreenHost = YES;
        return;
    }
    VellumCEFBrowser *browser = self.ownerBrowser;
    if (browser && self.window != nil && self.hasBeenInOffscreenHost) {
        self.hasBeenInOffscreenHost = NO;
        [browser handleMovedToVisibleWindow];
    }
}

- (BOOL)acceptsFirstResponder {
    return YES;
}

- (BOOL)acceptsFirstMouse:(NSEvent *)event {
    return YES;
}

- (BOOL)becomeFirstResponder {
    BOOL result = [super becomeFirstResponder];
    if (self.cefChildView && self.window) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.cefChildView && self.window && !self.isHiddenOrHasHiddenAncestor) {
                [self.window makeFirstResponder:self.cefChildView];
                [self.ownerBrowser focusBrowser];
            }
        });
    } else {
        [self.ownerBrowser focusBrowser];
    }
    return result;
}

- (void)magnifyWithEvent:(NSEvent *)event {
    VellumCEFBrowser *browser = self.ownerBrowser;
    if (!browser) {
        [super magnifyWithEvent:event];
        return;
    }
    CGFloat nextZoom = MIN(MAX(browser.pageZoom * (1.0 + event.magnification), 0.25), 4.0);
    [browser setPageZoom:nextZoom];
}

- (void)swipeWithEvent:(NSEvent *)event {
    VellumCEFBrowser *browser = self.ownerBrowser;
    if (!browser) {
        [super swipeWithEvent:event];
        return;
    }
    if (event.deltaX > 0 && browser.canGoBack) {
        [browser goBack];
    } else if (event.deltaX < 0 && browser.canGoForward) {
        [browser goForward];
    }
}

@end

#pragma mark - VellumCEFBrowser Internal Declarations

@interface VellumCEFBrowser ()
- (void)handleAfterCreated:(CefRefPtr<CefBrowser>)browser;
- (void)handleBeforeClose:(CefRefPtr<CefBrowser>)browser;
- (void)handleMovedToVisibleWindow;
- (void)focusBrowser;
- (BOOL)isDesiredHidden;
- (BOOL)isPopupBrowser;
- (void)updateCachedTitle:(NSString *)title;
- (void)updateCachedLoadingState:(BOOL)isLoading canGoBack:(BOOL)canGoBack canGoForward:(BOOL)canGoForward;
- (void)updateCachedProgress:(double)progress;
- (void)syncScriptsToRendererIfDirty:(CefRefPtr<CefBrowser>)browser;
- (void)handleMainFrameNavigated;
- (void)handleDevToolsMethodResult:(int)messageID success:(BOOL)success resultJSON:(nullable NSString *)resultJSON;
- (void)handleDevToolsEvent:(NSString *)method paramsJSON:(nullable NSString *)paramsJSON;
- (BOOL)isSSLBypassedForHost:(const std::string &)host;
- (BOOL)isLiteResourceBlockingEnabled;
- (BOOL)isTrackerBlockingEnabled;
- (VellumCEFCookiePolicy)currentCookiePolicy;
- (std::string)currentAcceptLanguage;
- (BOOL)isInspectableDebuggingEnabled;
- (nullable NSString *)consumePreferredFilenameForURL:(NSString *)urlString;
- (void)registerDownloadHandle:(VellumCEFDownloadHandle *)handle forID:(uint32_t)downloadID;
- (nullable VellumCEFDownloadHandle *)downloadHandleForID:(uint32_t)downloadID;
- (void)removeDownloadHandleForID:(uint32_t)downloadID;
- (CefRefPtr<CefClient>)cefClient;
- (VellumCEFContext *)context;
- (NSArray<VellumCEFUserScript *> *)currentUserScripts;
- (nullable NSString *)currentClientHintsJSON;
- (nullable NSString *)currentTimezone;
@end

#pragma mark - C++ Handlers (CookieFilter, ResourceHandler, DevToolsObserver, Client)

namespace {

struct VellumRequestFilterState {
    std::atomic<bool> block_trackers{false};
    std::atomic<bool> lite_blocking{false};
    std::atomic<VellumCEFCookiePolicy> cookie_policy{VellumCEFCookiePolicyAllowAll};
    std::atomic<bool> has_accept_lang{false};
    std::mutex lang_mutex;
    std::string accept_lang;

    bool needsInterception() const {
        return lite_blocking.load(std::memory_order_relaxed) ||
               block_trackers.load(std::memory_order_relaxed) ||
               cookie_policy.load(std::memory_order_relaxed) != VellumCEFCookiePolicyAllowAll ||
               has_accept_lang.load(std::memory_order_relaxed);
    }

    void setAcceptLanguage(const std::string &lang) {
        std::lock_guard<std::mutex> lock(lang_mutex);
        accept_lang = lang;
        has_accept_lang.store(!lang.empty(), std::memory_order_release);
    }

    std::string copyAcceptLanguage() {
        if (!has_accept_lang.load(std::memory_order_acquire)) {
            return {};
        }
        std::lock_guard<std::mutex> lock(lang_mutex);
        return accept_lang;
    }
};

class VellumCookieAccessFilter : public CefCookieAccessFilter {
public:
    explicit VellumCookieAccessFilter(std::shared_ptr<VellumRequestFilterState> state)
        : state_(std::move(state)) {}

    bool CanSendCookie(CefRefPtr<CefBrowser> browser,
                       CefRefPtr<CefFrame> frame,
                       CefRefPtr<CefRequest> request,
                       const CefCookie &cookie) override {
        return allowCookie(request);
    }

    bool CanSaveCookie(CefRefPtr<CefBrowser> browser,
                       CefRefPtr<CefFrame> frame,
                       CefRefPtr<CefRequest> request,
                       CefRefPtr<CefResponse> response,
                       const CefCookie &cookie) override {
        return allowCookie(request);
    }

private:
    bool allowCookie(CefRefPtr<CefRequest> request) {
        if (!state_) return true;
        VellumCEFCookiePolicy policy = state_->cookie_policy.load(std::memory_order_relaxed);
        if (policy == VellumCEFCookiePolicyAllowAll) return true;
        if (policy == VellumCEFCookiePolicyBlockAll) return false;
        if (!request) return true;
        // Main-frame navigations (including cross-origin OAuth popups like x.com -> accounts.google.com)
        // are always first-party to their own destination origin and must never have cookies stripped.
        if (request->GetResourceType() == RT_MAIN_FRAME) {
            return true;
        }
        std::string reqHost = ExtractHostFromURL(request->GetURL().ToString());
        std::string firstPartyHost = ExtractHostFromURL(request->GetFirstPartyForCookies().ToString());
        if (firstPartyHost.empty()) {
            return true;
        }
        return !IsThirdParty(reqHost, firstPartyHost);
    }

    std::shared_ptr<VellumRequestFilterState> state_;
    IMPLEMENT_REFCOUNTING(VellumCookieAccessFilter);
};

class VellumResourceRequestHandler : public CefResourceRequestHandler {
public:
    explicit VellumResourceRequestHandler(std::shared_ptr<VellumRequestFilterState> state)
        : state_(std::move(state)),
          cookie_filter_(new VellumCookieAccessFilter(state_)) {}

    CefRefPtr<CefCookieAccessFilter> GetCookieAccessFilter(
        CefRefPtr<CefBrowser> browser,
        CefRefPtr<CefFrame> frame,
        CefRefPtr<CefRequest> request
    ) override {
        // For BlockThirdParty, Chromium's native profile.cookie_controls_mode = 1 already
        // enforces third-party cookie blocking while preserving CHIPS, Storage Access API,
        // Related Website Sets, and OAuth/SSO iframe handoffs. Only intercept here for BlockAll.
        if (!state_ || state_->cookie_policy.load(std::memory_order_relaxed) != VellumCEFCookiePolicyBlockAll) {
            return nullptr;
        }
        return cookie_filter_;
    }

    ReturnValue OnBeforeResourceLoad(
        CefRefPtr<CefBrowser> browser,
        CefRefPtr<CefFrame> frame,
        CefRefPtr<CefRequest> request,
        CefRefPtr<CefCallback> callback
    ) override {
        if (!state_ || !request) return RV_CONTINUE;

        const bool liteOn = state_->lite_blocking.load(std::memory_order_relaxed);
        const bool trackerOn = state_->block_trackers.load(std::memory_order_relaxed);
        const bool hasLang = state_->has_accept_lang.load(std::memory_order_acquire);

        if (!liteOn && !trackerOn && !hasLang) {
            return RV_CONTINUE;
        }

        const cef_resource_type_t rtype = request->GetResourceType();

        // 1. Agent Lite Mode: block heavy non-essential media/images/fonts/SVGs
        if (liteOn) {
            if (rtype == RT_IMAGE || rtype == RT_MEDIA || rtype == RT_FONT_RESOURCE) {
                return RV_CANCEL;
            }
            if (rtype != RT_MAIN_FRAME) {
                std::string lowerURL = LowercaseString(request->GetURL().ToString());
                if (lowerURL.find(".svg") != std::string::npos) {
                    return RV_CANCEL;
                }
            }
        }

        // 2. Built-in third-party tracker blocking
        if (trackerOn && rtype != RT_MAIN_FRAME) {
            std::string reqHost = ExtractHostFromURL(request->GetURL().ToString());
            if (IsKnownTrackerHost(reqHost)) {
                std::string firstPartyHost = ExtractHostFromURL(request->GetFirstPartyForCookies().ToString());
                if (IsThirdParty(reqHost, firstPartyHost)) {
                    return RV_CANCEL;
                }
            }
        }

        // 3. Space Accept-Language header override (only for navigations/XHR/fetch; Chromium applies intl.accept_languages broadly)
        if (hasLang && (rtype == RT_MAIN_FRAME || rtype == RT_SUB_FRAME || rtype == RT_XHR)) {
            std::string acceptLang = state_->copyAcceptLanguage();
            if (!acceptLang.empty()) {
                request->SetHeaderByName("Accept-Language", acceptLang, true);
            }
        }

        return RV_CONTINUE;
    }

private:
    std::shared_ptr<VellumRequestFilterState> state_;
    CefRefPtr<VellumCookieAccessFilter> cookie_filter_;
    IMPLEMENT_REFCOUNTING(VellumResourceRequestHandler);
};

class VellumDevToolsObserver : public CefDevToolsMessageObserver {
public:
    explicit VellumDevToolsObserver(VellumCEFBrowser *owner) : owner_(owner) {}

    void OnDevToolsMethodResult(CefRefPtr<CefBrowser> browser,
                                int message_id,
                                bool success,
                                const void *result,
                                size_t result_size) override {
        VellumCEFBrowser *owner = owner_;
        if (!owner) return;
        NSString *json = nil;
        if (result && result_size > 0) {
            json = [[NSString alloc] initWithBytes:result length:result_size encoding:NSUTF8StringEncoding];
        }
        [owner handleDevToolsMethodResult:message_id success:success resultJSON:json];
    }

    void OnDevToolsEvent(CefRefPtr<CefBrowser> browser,
                         const CefString &method,
                         const void *params,
                         size_t params_size) override {
        VellumCEFBrowser *owner = owner_;
        if (!owner) return;
        NSString *methodStr = [NSString stringWithUTF8String:method.ToString().c_str()];
        NSString *paramsJSON = nil;
        if (params && params_size > 0) {
            paramsJSON = [[NSString alloc] initWithBytes:params length:params_size encoding:NSUTF8StringEncoding];
        }
        [owner handleDevToolsEvent:methodStr paramsJSON:paramsJSON];
    }

private:
    __weak VellumCEFBrowser *owner_;
    IMPLEMENT_REFCOUNTING(VellumDevToolsObserver);
};

class VellumCEFClient : public CefClient,
                        public CefLifeSpanHandler,
                        public CefLoadHandler,
                        public CefDisplayHandler,
                        public CefRequestHandler,
                        public CefDownloadHandler,
                        public CefContextMenuHandler,
                        public CefJSDialogHandler,
                        public CefDialogHandler,
                        public CefPermissionHandler,
                        public CefFindHandler,
                        public CefFocusHandler {
public:
    explicit VellumCEFClient(VellumCEFBrowser *owner,
                             NSView *containerView,
                             std::shared_ptr<VellumRequestFilterState> filterState)
        : owner_(owner),
          retained_container_view_(containerView),
          filter_state_(std::move(filterState)),
          resource_handler_(new VellumResourceRequestHandler(filter_state_)),
          torn_down_(false),
          browser_create_issued_(false),
          has_committed_url_(false) {}

    void markBrowserCreateIssued() {
        browser_create_issued_.store(true);
    }

    bool isBrowserCreateIssued() const {
        return browser_create_issued_.load();
    }

    void markTornDown() {
        torn_down_.store(true);
    }

    bool isTornDown() const {
        return torn_down_.load();
    }

    void moveContainerToOffscreenIfNeeded() {
        NSView *view = nil;
        {
            std::lock_guard<std::mutex> lock(view_mutex_);
            view = retained_container_view_;
        }
        if (!view) return;
        CefRefPtr<VellumCEFClient> selfRef(this);
        void (^moveBlock)(void) = ^{
            NSView *currentView = nil;
            {
                std::lock_guard<std::mutex> lock(selfRef->view_mutex_);
                currentView = selfRef->retained_container_view_;
            }
            if (!currentView || currentView != view) return;
            if (currentView.superview != [VellumCEFOffscreenHost sharedWindow].contentView) {
                [currentView removeFromSuperview];
            }
            [VellumCEFOffscreenHost attachIfDetached:currentView];
        };
        if ([NSThread isMainThread]) {
            moveBlock();
        } else {
            dispatch_async(dispatch_get_main_queue(), moveBlock);
        }
    }

    void releaseContainerView() {
        NSView *view = nil;
        {
            std::lock_guard<std::mutex> lock(view_mutex_);
            view = retained_container_view_;
            retained_container_view_ = nil;
        }
        if (!view) return;
        void (^detachBlock)(void) = ^{
            [VellumCEFOffscreenHost detachIfHosted:view];
            [view removeFromSuperview];
        };
        if ([NSThread isMainThread]) {
            detachBlock();
        } else {
            dispatch_async(dispatch_get_main_queue(), detachBlock);
        }
    }

    CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
    CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
    CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
    CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }
    CefRefPtr<CefDownloadHandler> GetDownloadHandler() override { return this; }
    CefRefPtr<CefContextMenuHandler> GetContextMenuHandler() override { return this; }
    CefRefPtr<CefJSDialogHandler> GetJSDialogHandler() override { return this; }
    CefRefPtr<CefDialogHandler> GetDialogHandler() override { return this; }
    CefRefPtr<CefPermissionHandler> GetPermissionHandler() override { return this; }
    CefRefPtr<CefFindHandler> GetFindHandler() override { return this; }
    CefRefPtr<CefFocusHandler> GetFocusHandler() override { return this; }

    // MARK: CefFocusHandler

    bool OnSetFocus(CefRefPtr<CefBrowser> browser, FocusSource source) override {
        VellumCEFBrowser *owner = owner_;
        if (owner && [owner isDesiredHidden]) {
            // Never let background tab navigations/autofocus yank focus away from the active tab.
            if (source == FOCUS_SOURCE_NAVIGATION) {
                return true;
            }
            if ([owner isPopupBrowser]) {
                id<VellumCEFBrowserDelegate> delegate = owner.delegate;
                if ([delegate respondsToSelector:@selector(cefBrowserDidRequestActivate:)]) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [delegate cefBrowserDidRequestActivate:owner];
                    });
                }
            }
        }
        return false;
    }

    void OnGotFocus(CefRefPtr<CefBrowser> browser) override {
        VellumCEFBrowser *owner = owner_;
        if (owner && [owner isDesiredHidden] && [owner isPopupBrowser]) {
            id<VellumCEFBrowserDelegate> delegate = owner.delegate;
            if ([delegate respondsToSelector:@selector(cefBrowserDidRequestActivate:)]) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [delegate cefBrowserDidRequestActivate:owner];
                });
            }
        }
    }

    // MARK: Native Renderer IPC (zero-CDP bridge)

    bool OnProcessMessageReceived(CefRefPtr<CefBrowser> browser,
                                  CefRefPtr<CefFrame> frame,
                                  CefProcessId source_process,
                                  CefRefPtr<CefProcessMessage> message) override {
        if (!message) return false;
        VellumCEFBrowser *owner = owner_;
        if (!owner) return false;

        const std::string name = message->GetName().ToString();
        if (name == "vellum.bridgePost") {
            CefRefPtr<CefListValue> args = message->GetArgumentList();
            if (!args || args->GetSize() < 1) return true;
            std::string payloadUTF8 = args->GetString(0).ToString();
            std::string frameIDUTF8 = args->GetSize() >= 2 ? args->GetString(1).ToString() : "";
            std::string frameURLUTF8 = args->GetSize() >= 3 ? args->GetString(2).ToString() : "";
            if (frameURLUTF8.empty() && frame) {
                frameURLUTF8 = frame->GetURL().ToString();
            }
            if (payloadUTF8.empty()) return true;

            NSData *data = [NSData dataWithBytes:payloadUTF8.data() length:payloadUTF8.size()];
            id envelope = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([envelope isKindOfClass:[NSDictionary class]]) {
                NSString *channel = envelope[@"name"];
                id body = envelope[@"body"];
                // Only passkey bridge messages are permitted from subframes; all other
                // channels (navigation listener, password manager, media, theme) are main-frame only.
                BOOL isMainFrame = (frame != nullptr && frame->IsMain());
                if (!isMainFrame && ![channel isEqualToString:@"passkey"]) {
                    return true;
                }
                NSString *frameID = frameIDUTF8.empty() ? nil : [NSString stringWithUTF8String:frameIDUTF8.c_str()];
                NSURL *frameURL = frameURLUTF8.empty()
                    ? nil
                    : [NSURL URLWithString:[NSString stringWithUTF8String:frameURLUTF8.c_str()]];
                if (channel.length > 0) {
                    id<VellumCEFBrowserDelegate> delegate = owner.delegate;
                    if ([delegate respondsToSelector:@selector(cefBrowser:didReceiveScriptMessageName:body:frameID:frameURL:)]) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [delegate cefBrowser:owner
                     didReceiveScriptMessageName:channel
                                            body:body
                                         frameID:frameID
                                        frameURL:frameURL];
                        });
                    } else if ([delegate respondsToSelector:@selector(cefBrowser:didReceiveScriptMessageName:body:frameID:)]) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [delegate cefBrowser:owner didReceiveScriptMessageName:channel body:body frameID:frameID];
                        });
                    } else if ([delegate respondsToSelector:@selector(cefBrowser:didReceiveScriptMessageName:body:)]) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [delegate cefBrowser:owner didReceiveScriptMessageName:channel body:body];
                        });
                    }
                }
            }
            return true;
        }

        if (name == "vellum.domReady") {
            CefRefPtr<CefListValue> args = message->GetArgumentList();
            NSString *urlStr = (args && args->GetSize() >= 1)
                ? [NSString stringWithUTF8String:args->GetString(0).ToString().c_str()]
                : nil;
            NSURL *curURL = urlStr.length > 0 ? [NSURL URLWithString:urlStr] : owner.currentURL;
            id<VellumCEFBrowserDelegate> delegate = owner.delegate;
            if ([delegate respondsToSelector:@selector(cefBrowser:didReceiveDOMReadyForURL:)]) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [delegate cefBrowser:owner didReceiveDOMReadyForURL:curURL];
                });
            }
            return true;
        }

        return false;
    }

    // MARK: CefFindHandler

    void OnFindResult(CefRefPtr<CefBrowser> browser,
                      int identifier,
                      int count,
                      const CefRect &selectionRect,
                      int activeMatchOrdinal,
                      bool finalUpdate) override {
        VellumCEFBrowser *owner = owner_;
        if (!owner) return;
        id<VellumCEFBrowserDelegate> delegate = owner.delegate;
        if ([delegate respondsToSelector:@selector(cefBrowser:didUpdateFindResultCount:activeMatchOrdinal:finalUpdate:)]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [delegate cefBrowser:owner
            didUpdateFindResultCount:count
                  activeMatchOrdinal:activeMatchOrdinal
                         finalUpdate:finalUpdate];
            });
        }
    }

    // MARK: CefLifeSpanHandler

    void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
        [[VellumCEFRuntime shared] registerActiveBrowser];
        if (torn_down_.load()) {
            browser->GetHost()->CloseBrowser(true);
            return;
        }
        VellumCEFBrowser *owner = owner_;
        if (owner) {
            [owner handleAfterCreated:browser];
        } else {
            browser->GetHost()->CloseBrowser(true);
        }
    }

    void OnBeforePopupAborted(CefRefPtr<CefBrowser> browser, int popup_id) override {
        VellumCEFBrowser *abortedPopup = nil;
        {
            std::lock_guard<std::mutex> lock(pending_popups_mutex_);
            auto it = pending_popups_.find(popup_id);
            if (it != pending_popups_.end()) {
                abortedPopup = it->second;
                pending_popups_.erase(it);
            }
        }
        if (abortedPopup) {
            dispatch_async(dispatch_get_main_queue(), ^{
                id<VellumCEFBrowserDelegate> popupDelegate = abortedPopup.delegate;
                if ([popupDelegate respondsToSelector:@selector(cefBrowserDidRequestClose:)]) {
                    [popupDelegate cefBrowserDidRequestClose:abortedPopup];
                }
                [abortedPopup teardown];
            });
        }
    }

    bool OnBeforePopup(CefRefPtr<CefBrowser> browser,
                       CefRefPtr<CefFrame> frame,
                       int popup_id,
                       const CefString &target_url,
                       const CefString &target_frame_name,
                       WindowOpenDisposition target_disposition,
                       bool user_gesture,
                       const CefPopupFeatures &popupFeatures,
                       CefWindowInfo &windowInfo,
                       CefRefPtr<CefClient> &client,
                       CefBrowserSettings &settings,
                       CefRefPtr<CefDictionaryValue> &extra_info,
                       bool *no_javascript_access) override {
        VellumCEFBrowser *owner = owner_;
        if (!owner) return true;

        NSString *urlString = [NSString stringWithUTF8String:target_url.ToString().c_str()];
        NSURL *url = urlString.length > 0 ? [NSURL URLWithString:urlString] : nil;
        id<VellumCEFBrowserDelegate> delegate = owner.delegate;

        // Middle-click / Cmd+click / rel="noopener" target="_blank" -> open as independent tab.
        // Preserve popup adoption (with window.opener) whenever JavaScript opener access is requested
        // (no_javascript_access == false), or for named popups / blank deferred popups.
        const std::string frameNameStr = target_frame_name.ToString();
        const bool isNamedPopup = !frameNameStr.empty() && frameNameStr != "_blank";
        const bool isBlankTarget = urlString.length == 0 || [urlString isEqualToString:@"about:blank"];
        const bool openerNotRequired = (no_javascript_access != nullptr && *no_javascript_access);
        const bool shouldOpenDetachedTab =
            (target_disposition == CEF_WOD_NEW_BACKGROUND_TAB) ||
            (target_disposition == CEF_WOD_NEW_FOREGROUND_TAB && openerNotRequired);
        if (shouldOpenDetachedTab && !isNamedPopup && !isBlankTarget) {
            if (url && [delegate respondsToSelector:@selector(cefBrowser:didRequestOpenInNewTab:)]) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [delegate cefBrowser:owner didRequestOpenInNewTab:url];
                });
                return true;
            }
        }

        // OAuth / window.open popups: adopt into a Vellum popup BrowserPage to preserve window.opener!
        if ([delegate respondsToSelector:@selector(cefBrowser:didCreatePopupBrowser:forURL:)]) {
            VellumCEFBrowser *popupBrowser = [[VellumCEFBrowser alloc]
                initForPopupWithContext:[owner context]
                            userScripts:[owner currentUserScripts]
                              userAgent:owner.customUserAgent
                        clientHintsJSON:[owner currentClientHintsJSON]
                         acceptLanguage:[NSString stringWithUTF8String:[owner currentAcceptLanguage].c_str()]
                               timezone:[owner currentTimezone]
                          blockTrackers:[owner isTrackerBlockingEnabled]
                           cookiePolicy:[owner currentCookiePolicy]
                   inspectableDebugging:[owner isInspectableDebuggingEnabled]];

            BOOL adopted = [delegate cefBrowser:owner didCreatePopupBrowser:popupBrowser forURL:url];
            if (adopted) {
                NSView *hostView = popupBrowser.contentView;
                // Attach directly to the opener's visible BrowserPageHostView ONLY when the popup
                // is intended to be visible (not background/hidden), so background popups never
                // cover the active tab.
                NSView *ownerSuperview = owner.contentView.superview;
                NSWindow *offscreenWin = [VellumCEFOffscreenHost sharedWindow];
                if (hostView.window == nil &&
                    ![popupBrowser isDesiredHidden] &&
                    ownerSuperview != nil &&
                    ownerSuperview.window != nil &&
                    ownerSuperview.window != offscreenWin &&
                    ownerSuperview.bounds.size.width > 0 &&
                    ownerSuperview.bounds.size.height > 0) {
                    hostView.wantsLayer = YES;
                    hostView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
                    hostView.frame = ownerSuperview.bounds;
                    hostView.hidden = NO;
                    [ownerSuperview addSubview:hostView];
                } else {
                    [VellumCEFOffscreenHost attachIfDetached:hostView];
                }
                NSRect bounds = hostView.bounds;
                if (bounds.size.width <= 0 || bounds.size.height <= 0) {
                    bounds = NSMakeRect(0, 0, 1280, 800);
                    hostView.frame = bounds;
                }
                CefRect cefRect(0, 0, static_cast<int>(bounds.size.width), static_cast<int>(bounds.size.height));
                windowInfo.SetAsChild(CAST_NSVIEW_TO_CEF_WINDOW_HANDLE(hostView), cefRect);
                settings.background_color = AdaptiveBackgroundColor();
                extra_info = ExtraInfoFromUserScripts([popupBrowser currentUserScripts]);
                CefRefPtr<VellumCEFClient> popupClient = static_cast<VellumCEFClient *>([popupBrowser cefClient].get());
                if (popupClient) {
                    popupClient->markBrowserCreateIssued();
                }
                {
                    std::lock_guard<std::mutex> lock(pending_popups_mutex_);
                    pending_popups_[popup_id] = popupBrowser;
                }
                client = [popupBrowser cefClient];
                return false;
            } else {
                [popupBrowser teardown];
            }
        }

        if (url && [delegate respondsToSelector:@selector(cefBrowser:didRequestOpenInNewTab:)]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [delegate cefBrowser:owner didRequestOpenInNewTab:url];
            });
        }
        return true;
    }

    bool DoClose(CefRefPtr<CefBrowser> browser) override {
        VellumCEFBrowser *owner = owner_;
        if (owner && !torn_down_.load()) {
            id<VellumCEFBrowserDelegate> delegate = owner.delegate;
            if ([delegate respondsToSelector:@selector(cefBrowserDidRequestClose:)]) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [delegate cefBrowserDidRequestClose:owner];
                });
            }
        }

        // Vellum hosts multiple CEF child browsers inside a shared NSWindow (and moves detached
        // tabs into the borderless VellumCEFOffscreenHost window). Returning false from DoClose()
        // tells CEF to send performClose: to the top-level NSWindow, which closes the entire
        // Vellum browser window whenever a tab/popup calls window.close(). Return true to handle
        // close ourselves and asynchronously detach CEF's native CefBrowserHostView so its
        // deallocation triggers WindowDestroyed() -> OnBeforeClose().
        cef_window_handle_t handle = browser ? browser->GetHost()->GetWindowHandle() : kNullWindowHandle;
        NSView *childView = (handle != kNullWindowHandle) ? CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(handle) : nil;
        __weak NSView *weakChildView = childView;
        __weak NSView *weakContainerView = nil;
        {
            std::lock_guard<std::mutex> lock(view_mutex_);
            weakContainerView = retained_container_view_;
        }

        if (childView) {
            void (^detachBlock)(void) = [^{
                @autoreleasepool {
                    NSView *viewToDetach = weakChildView;
                    NSView *container = weakContainerView;
                    if ([container isKindOfClass:[VellumCEFContainerView class]]) {
                        VellumCEFContainerView *cefContainer = (VellumCEFContainerView *)container;
                        if (cefContainer.cefChildView == viewToDetach) {
                            cefContainer.cefChildView = nil;
                        }
                    }
                    if (viewToDetach && viewToDetach.superview != nil) {
                        [viewToDetach removeFromSuperview];
                    }
                }
            } copy];
            CefPostTask(TID_UI, base::BindOnce(^(void (^b)(void)) {
                b();
            }, detachBlock));
        }

        return true;
    }

    void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
        [[VellumCEFRuntime shared] unregisterActiveBrowser];
        {
            std::lock_guard<std::mutex> lock(pending_popups_mutex_);
            pending_popups_.clear();
        }
        VellumCEFBrowser *owner = owner_;
        if (owner) {
            [owner handleBeforeClose:browser];
        }
        releaseContainerView();
    }

    // MARK: CefLoadHandler

    void OnLoadingStateChange(CefRefPtr<CefBrowser> browser,
                              bool isLoading,
                              bool canGoBack,
                              bool canGoForward) override {
        VellumCEFBrowser *owner = owner_;
        if (!owner) return;
        [owner updateCachedLoadingState:isLoading canGoBack:canGoBack canGoForward:canGoForward];
        id<VellumCEFBrowserDelegate> delegate = owner.delegate;
        if ([delegate respondsToSelector:@selector(cefBrowser:didUpdateLoadingState:canGoBack:canGoForward:)]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [delegate cefBrowser:owner
               didUpdateLoadingState:isLoading
                           canGoBack:canGoBack
                        canGoForward:canGoForward];
            });
        }
    }

    void OnLoadStart(CefRefPtr<CefBrowser> browser,
                     CefRefPtr<CefFrame> frame,
                     TransitionType transition_type) override {
        if (!frame || !frame->IsMain()) return;
        VellumCEFBrowser *owner = owner_;
        if (!owner) return;
        [owner syncScriptsToRendererIfDirty:browser];
        // When an opener re-targets an already-open hidden named popup (e.g. clicking "Continue with Google"
        // again while the OAuth tab is still open in the background), bring that popup tab back to front.
        if ([owner isPopupBrowser] && [owner isDesiredHidden]) {
            id<VellumCEFBrowserDelegate> activateDelegate = owner.delegate;
            if ([activateDelegate respondsToSelector:@selector(cefBrowserDidRequestActivate:)]) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [activateDelegate cefBrowserDidRequestActivate:owner];
                });
            }
        }
        NSString *urlStr = [NSString stringWithUTF8String:frame->GetURL().ToString().c_str()];
        NSURL *url = urlStr.length > 0 ? [NSURL URLWithString:urlStr] : nil;
        id<VellumCEFBrowserDelegate> delegate = owner.delegate;
        if ([delegate respondsToSelector:@selector(cefBrowser:didStartLoadURL:)]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [delegate cefBrowser:owner didStartLoadURL:url];
            });
        }
    }

    void OnLoadEnd(CefRefPtr<CefBrowser> browser,
                   CefRefPtr<CefFrame> frame,
                   int httpStatusCode) override {
        if (!frame || !frame->IsMain()) return;
        VellumCEFBrowser *owner = owner_;
        if (!owner) return;
        NSString *urlStr = [NSString stringWithUTF8String:frame->GetURL().ToString().c_str()];
        NSURL *url = urlStr.length > 0 ? [NSURL URLWithString:urlStr] : nil;
        id<VellumCEFBrowserDelegate> delegate = owner.delegate;
        if ([delegate respondsToSelector:@selector(cefBrowser:didFinishLoadURL:statusCode:)]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [delegate cefBrowser:owner didFinishLoadURL:url statusCode:httpStatusCode];
            });
        }
    }

    void OnLoadError(CefRefPtr<CefBrowser> browser,
                     CefRefPtr<CefFrame> frame,
                     ErrorCode errorCode,
                     const CefString &errorText,
                     const CefString &failedUrl) override {
        if (!frame || !frame->IsMain()) return;
        if (errorCode == ERR_ABORTED) return;
        VellumCEFBrowser *owner = owner_;
        if (!owner) return;

        NSString *failingStr = [NSString stringWithUTF8String:failedUrl.ToString().c_str()];
        NSURL *failingURL = failingStr.length > 0 ? [NSURL URLWithString:failingStr] : nil;
        NSError *error = MapCEFError(errorCode, errorText.ToString(), failingStr);
        id<VellumCEFBrowserDelegate> delegate = owner.delegate;
        if ([delegate respondsToSelector:@selector(cefBrowser:didFailLoadWithError:failingURL:)]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [delegate cefBrowser:owner didFailLoadWithError:error failingURL:failingURL];
            });
        }
    }

    // MARK: CefDisplayHandler

    void OnAddressChange(CefRefPtr<CefBrowser> browser,
                         CefRefPtr<CefFrame> frame,
                         const CefString &url) override {
        if (!frame || !frame->IsMain()) return;
        VellumCEFBrowser *owner = owner_;
        if (!owner) return;
        NSString *urlStr = [NSString stringWithUTF8String:url.ToString().c_str()];
        NSURL *urlObj = urlStr.length > 0 ? [NSURL URLWithString:urlStr] : nil;
        if (urlStr.length > 0 && ![urlStr isEqualToString:@"about:blank"]) {
            has_committed_url_.store(true, std::memory_order_relaxed);
        }
        [owner handleMainFrameNavigated];
        id<VellumCEFBrowserDelegate> delegate = owner.delegate;
        if ([delegate respondsToSelector:@selector(cefBrowser:didCommitURL:)]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [delegate cefBrowser:owner didCommitURL:urlObj];
            });
        }
    }

    void OnTitleChange(CefRefPtr<CefBrowser> browser, const CefString &title) override {
        VellumCEFBrowser *owner = owner_;
        if (!owner) return;
        NSString *titleStr = [NSString stringWithUTF8String:title.ToString().c_str()] ?: @"";
        [owner updateCachedTitle:titleStr];
        id<VellumCEFBrowserDelegate> delegate = owner.delegate;
        if ([delegate respondsToSelector:@selector(cefBrowser:didUpdateTitle:)]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [delegate cefBrowser:owner didUpdateTitle:titleStr];
            });
        }
    }

    void OnLoadingProgressChange(CefRefPtr<CefBrowser> browser, double progress) override {
        VellumCEFBrowser *owner = owner_;
        if (!owner) return;
        [owner updateCachedProgress:progress];
        id<VellumCEFBrowserDelegate> delegate = owner.delegate;
        if ([delegate respondsToSelector:@selector(cefBrowser:didUpdateProgress:)]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [delegate cefBrowser:owner didUpdateProgress:progress];
            });
        }
    }

    // MARK: CefRequestHandler

    bool OnBeforeBrowse(CefRefPtr<CefBrowser> browser,
                        CefRefPtr<CefFrame> frame,
                        CefRefPtr<CefRequest> request,
                        bool user_gesture,
                        bool is_redirect) override {
        if (!frame || !frame->IsMain() || !request) return false;
        VellumCEFBrowser *owner = owner_;
        if (!owner) return false;
        if ([owner isPopupBrowser] && [owner isDesiredHidden] && !is_redirect) {
            id<VellumCEFBrowserDelegate> activateDelegate = owner.delegate;
            if ([activateDelegate respondsToSelector:@selector(cefBrowserDidRequestActivate:)]) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [activateDelegate cefBrowserDidRequestActivate:owner];
                });
            }
        }
        id<VellumCEFBrowserDelegate> delegate = owner.delegate;
        if (![delegate respondsToSelector:@selector(cefBrowser:decidePolicyForURLString:modifierFlags:)]) {
            return false;
        }
        NSString *urlStr = [NSString stringWithUTF8String:request->GetURL().ToString().c_str()] ?: @"";
        // Only apply Command-click modifier flags to genuine user-initiated GET link clicks,
        // never to OAuth redirects, form POSTs, or programmatic navigations.
        const std::string method = request->GetMethod().ToString();
        NSEventModifierFlags flags = (user_gesture && !is_redirect && method == "GET")
            ? [NSEvent modifierFlags]
            : 0;
        VellumCEFNavigationDisposition disposition = [delegate cefBrowser:owner
                                                 decidePolicyForURLString:urlStr
                                                            modifierFlags:flags];
        if (disposition == VellumCEFNavigationDispositionCancel) {
            return true;
        }
        if (disposition == VellumCEFNavigationDispositionOpenInNewTab) {
            NSURL *url = [NSURL URLWithString:urlStr];
            if (url && [delegate respondsToSelector:@selector(cefBrowser:didRequestOpenInNewTab:)]) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [delegate cefBrowser:owner didRequestOpenInNewTab:url];
                });
            }
            return true;
        }
        return false;
    }

    bool OnOpenURLFromTab(CefRefPtr<CefBrowser> browser,
                          CefRefPtr<CefFrame> frame,
                          const CefString &target_url,
                          WindowOpenDisposition target_disposition,
                          bool user_gesture) override {
        if (target_disposition == CEF_WOD_NEW_BACKGROUND_TAB ||
            target_disposition == CEF_WOD_NEW_FOREGROUND_TAB ||
            target_disposition == CEF_WOD_NEW_WINDOW) {
            VellumCEFBrowser *owner = owner_;
            if (!owner) return false;
            NSString *urlStr = [NSString stringWithUTF8String:target_url.ToString().c_str()];
            NSURL *url = urlStr.length > 0 ? [NSURL URLWithString:urlStr] : nil;
            id<VellumCEFBrowserDelegate> delegate = owner.delegate;
            if (url && [delegate respondsToSelector:@selector(cefBrowser:didRequestOpenInNewTab:)]) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [delegate cefBrowser:owner didRequestOpenInNewTab:url];
                });
                return true;
            }
        }
        return false;
    }

    CefRefPtr<CefResourceRequestHandler> GetResourceRequestHandler(
        CefRefPtr<CefBrowser> browser,
        CefRefPtr<CefFrame> frame,
        CefRefPtr<CefRequest> request,
        bool is_navigation,
        bool is_download,
        const CefString &request_initiator,
        bool &disable_default_handling
    ) override {
        // Zero-allocation fast path when no filtering/cookie/language override is active
        if (!filter_state_ || !filter_state_->needsInterception()) {
            return nullptr;
        }
        return resource_handler_;
    }

    bool GetAuthCredentials(CefRefPtr<CefBrowser> browser,
                            const CefString &origin_url,
                            bool isProxy,
                            const CefString &host,
                            int port,
                            const CefString &realm,
                            const CefString &scheme,
                            CefRefPtr<CefAuthCallback> callback) override {
        if (isProxy) return false;
        __weak VellumCEFBrowser *weakOwner = owner_;
        if (!weakOwner) return false;

        NSString *hostStr = [NSString stringWithUTF8String:host.ToString().c_str()] ?: @"";
        NSString *realmStr = realm.empty() ? nil : [NSString stringWithUTF8String:realm.ToString().c_str()];
        CefRefPtr<CefAuthCallback> cb = callback;
        // GetAuthCredentials is called on TID_IO; read weak ObjC delegate only on the main thread.
        dispatch_async(dispatch_get_main_queue(), ^{
            VellumCEFBrowser *strongOwner = weakOwner;
            id<VellumCEFBrowserDelegate> delegate = strongOwner.delegate;
            if (!strongOwner || ![delegate respondsToSelector:@selector(cefBrowser:requestHTTPAuthForHost:port:realm:previousFailureCount:completion:)]) {
                RunOnCEFUI(^{
                    cb->Cancel();
                });
                return;
            }
            [delegate cefBrowser:strongOwner
          requestHTTPAuthForHost:hostStr
                            port:port
                           realm:realmStr
             previousFailureCount:0
                      completion:^(NSString *username, NSString *password) {
                RunOnCEFUI(^{
                    if (username != nil) {
                        cb->Continue(username.UTF8String ?: "", password.UTF8String ?: "");
                    } else {
                        cb->Cancel();
                    }
                });
            }];
        });
        return true;
    }

    bool OnCertificateError(CefRefPtr<CefBrowser> browser,
                            cef_errorcode_t cert_error,
                            const CefString &request_url,
                            CefRefPtr<CefSSLInfo> ssl_info,
                            CefRefPtr<CefCallback> callback) override {
        VellumCEFBrowser *owner = owner_;
        if (!owner) return false;
        std::string host = ExtractHostFromURL(request_url.ToString());
        if ([owner isSSLBypassedForHost:host]) {
            callback->Continue();
            return true;
        }
        return false;
    }

    // MARK: CefDownloadHandler

    bool CanDownload(CefRefPtr<CefBrowser> browser,
                     const CefString &url,
                     const CefString &request_method) override {
        return true;
    }

    bool OnBeforeDownload(CefRefPtr<CefBrowser> browser,
                          CefRefPtr<CefDownloadItem> download_item,
                          const CefString &suggested_name,
                          CefRefPtr<CefBeforeDownloadCallback> callback) override {
        VellumCEFBrowser *owner = owner_;
        if (!owner || !download_item) return false;

        uint32_t downloadID = download_item->GetId();
        NSString *urlStr = [NSString stringWithUTF8String:download_item->GetOriginalUrl().ToString().c_str()];
        if (urlStr.length == 0) {
            urlStr = [NSString stringWithUTF8String:download_item->GetURL().ToString().c_str()];
        }
        NSURL *originalURL = urlStr.length > 0 ? [NSURL URLWithString:urlStr] : [NSURL URLWithString:@"about:blank"];
        NSString *suggested = [NSString stringWithUTF8String:suggested_name.ToString().c_str()] ?: @"download";
        NSString *mimeType = download_item->GetMimeType().empty()
            ? nil
            : [NSString stringWithUTF8String:download_item->GetMimeType().ToString().c_str()];
        int64_t expectedSize = download_item->GetTotalBytes();
        NSString *preferred = [owner consumePreferredFilenameForURL:urlStr ?: @""];

        VellumCEFDownloadHandle *handle = [[VellumCEFDownloadHandle alloc]
            initWithDownloadID:downloadID
                   originalURL:originalURL
             suggestedFilename:suggested
             preferredFilename:preferred
                      mimeType:mimeType
                  expectedSize:expectedSize];
        [owner registerDownloadHandle:handle forID:downloadID];

        id<VellumCEFBrowserDelegate> delegate = owner.delegate;
        BOOL isDownloadNav = !has_committed_url_.load(std::memory_order_relaxed);
        if ([delegate respondsToSelector:@selector(cefBrowser:didStartDownload:isDownloadNavigation:)]) {
            [delegate cefBrowser:owner didStartDownload:handle isDownloadNavigation:isDownloadNav];
        } else if ([delegate respondsToSelector:@selector(cefBrowser:didStartDownload:)]) {
            [delegate cefBrowser:owner didStartDownload:handle];
        }

        if (handle.onDestinationRequest) {
            CefRefPtr<CefBeforeDownloadCallback> cb = callback;
            handle.onDestinationRequest(suggested, expectedSize, mimeType, ^(NSURL *destinationURL) {
                RunOnCEFUI(^{
                    if (destinationURL && destinationURL.path.length > 0) {
                        cb->Continue(destinationURL.path.UTF8String, false);
                    } else {
                        [owner removeDownloadHandleForID:downloadID];
                    }
                });
            });
            return true;
        }

        [owner removeDownloadHandleForID:downloadID];
        return false;
    }

    void OnDownloadUpdated(CefRefPtr<CefBrowser> browser,
                           CefRefPtr<CefDownloadItem> download_item,
                           CefRefPtr<CefDownloadItemCallback> callback) override {
        VellumCEFBrowser *owner = owner_;
        if (!owner || !download_item) return;

        uint32_t downloadID = download_item->GetId();
        VellumCEFDownloadHandle *handle = [owner downloadHandleForID:downloadID];
        if (!handle) return;

        NSString *curURLStr = [NSString stringWithUTF8String:download_item->GetURL().ToString().c_str()];
        NSURL *curURL = curURLStr.length > 0 ? [NSURL URLWithString:curURLStr] : nil;

        BOOL complete = download_item->IsComplete();
        BOOL canceled = download_item->IsCanceled() || download_item->IsInterrupted();

        [handle updateWithReceivedBytes:download_item->GetReceivedBytes()
                             totalBytes:download_item->GetTotalBytes()
                             currentURL:curURL
                             isComplete:complete
                             isCanceled:canceled
                         cancelCallback:callback];

        if (complete || canceled) {
            [owner removeDownloadHandleForID:downloadID];
        }
    }

    // MARK: CefContextMenuHandler

    void OnBeforeContextMenu(CefRefPtr<CefBrowser> browser,
                             CefRefPtr<CefFrame> frame,
                             CefRefPtr<CefContextMenuParams> params,
                             CefRefPtr<CefMenuModel> model) override {
        if (!model || !params) return;
        VellumCEFBrowser *owner = owner_;

        model->Clear();

        if (!params->GetLinkUrl().empty()) {
            model->AddItem(kMenuIdOpenLinkNewTab, "Open Link in New Tab");
            model->AddItem(kMenuIdCopyLink, "Copy Link Address");
            model->AddItem(kMenuIdDownloadLink, "Download Linked File");
            model->AddSeparator();
        }

        cef_context_menu_media_type_t mediaType = params->GetMediaType();
        if (mediaType == CM_MEDIATYPE_IMAGE && !params->GetSourceUrl().empty()) {
            model->AddItem(kMenuIdDownloadImage, "Download Image");
            model->AddSeparator();
        } else if ((mediaType == CM_MEDIATYPE_VIDEO || mediaType == CM_MEDIATYPE_AUDIO) && !params->GetSourceUrl().empty()) {
            model->AddItem(kMenuIdDownloadMedia, "Download Media");
            model->AddSeparator();
        }

        if (params->IsEditable()) {
            model->AddItem(MENU_ID_UNDO, "Undo");
            model->AddItem(MENU_ID_REDO, "Redo");
            model->AddSeparator();
            model->AddItem(MENU_ID_CUT, "Cut");
            model->AddItem(MENU_ID_COPY, "Copy");
            model->AddItem(MENU_ID_PASTE, "Paste");
            model->AddItem(MENU_ID_SELECT_ALL, "Select All");
            model->AddSeparator();
        } else if (!params->GetSelectionText().empty()) {
            model->AddItem(MENU_ID_COPY, "Copy");
            model->AddSeparator();
        }

        model->AddItem(kMenuIdBack, "Back");
        model->SetEnabled(kMenuIdBack, browser->CanGoBack());
        model->AddItem(kMenuIdForward, "Forward");
        model->SetEnabled(kMenuIdForward, browser->CanGoForward());
        model->AddItem(kMenuIdReload, "Reload");

        if (owner && [owner isInspectableDebuggingEnabled]) {
            model->AddSeparator();
            model->AddItem(kMenuIdInspect, "Inspect Element");
        }
    }

    bool OnContextMenuCommand(CefRefPtr<CefBrowser> browser,
                              CefRefPtr<CefFrame> frame,
                              CefRefPtr<CefContextMenuParams> params,
                              int command_id,
                              EventFlags event_flags) override {
        VellumCEFBrowser *owner = owner_;
        if (!owner || !params) return false;

        switch (command_id) {
            case kMenuIdBack:
                browser->GoBack();
                return true;
            case kMenuIdForward:
                browser->GoForward();
                return true;
            case kMenuIdReload:
                browser->Reload();
                return true;
            case kMenuIdOpenLinkNewTab: {
                NSString *urlStr = [NSString stringWithUTF8String:params->GetLinkUrl().ToString().c_str()];
                NSURL *url = urlStr.length > 0 ? [NSURL URLWithString:urlStr] : nil;
                id<VellumCEFBrowserDelegate> delegate = owner.delegate;
                if (url && [delegate respondsToSelector:@selector(cefBrowser:didRequestOpenInNewTab:)]) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [delegate cefBrowser:owner didRequestOpenInNewTab:url];
                    });
                }
                return true;
            }
            case kMenuIdCopyLink: {
                NSString *urlStr = [NSString stringWithUTF8String:params->GetLinkUrl().ToString().c_str()];
                if (urlStr.length > 0) {
                    [[NSPasteboard generalPasteboard] clearContents];
                    [[NSPasteboard generalPasteboard] setString:urlStr forType:NSPasteboardTypeString];
                }
                return true;
            }
            case kMenuIdDownloadLink: {
                NSString *urlStr = [NSString stringWithUTF8String:params->GetLinkUrl().ToString().c_str()];
                NSURL *url = urlStr.length > 0 ? [NSURL URLWithString:urlStr] : nil;
                if (url) {
                    [owner startDownloadURL:url preferredFilename:nil];
                }
                return true;
            }
            case kMenuIdDownloadImage:
            case kMenuIdDownloadMedia: {
                NSString *urlStr = [NSString stringWithUTF8String:params->GetSourceUrl().ToString().c_str()];
                NSURL *url = urlStr.length > 0 ? [NSURL URLWithString:urlStr] : nil;
                if (url) {
                    [owner startDownloadURL:url preferredFilename:nil];
                }
                return true;
            }
            case kMenuIdInspect:
                [owner openDevTools];
                return true;
            default:
                return false;
        }
    }

    // MARK: CefJSDialogHandler

    bool OnJSDialog(CefRefPtr<CefBrowser> browser,
                    const CefString &origin_url,
                    JSDialogType dialog_type,
                    const CefString &message_text,
                    const CefString &default_prompt_text,
                    CefRefPtr<CefJSDialogCallback> callback,
                    bool &suppress_message) override {
        VellumCEFBrowser *owner = owner_;
        if (!owner) return false;
        id<VellumCEFBrowserDelegate> delegate = owner.delegate;
        NSString *message = [NSString stringWithUTF8String:message_text.ToString().c_str()] ?: @"";
        CefRefPtr<CefJSDialogCallback> cb = callback;

        if (dialog_type == JSDIALOGTYPE_ALERT &&
            [delegate respondsToSelector:@selector(cefBrowser:runJavaScriptAlert:completion:)]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [delegate cefBrowser:owner runJavaScriptAlert:message completion:^{
                    RunOnCEFUI(^{ cb->Continue(true, ""); });
                }];
            });
            return true;
        }

        if (dialog_type == JSDIALOGTYPE_CONFIRM &&
            [delegate respondsToSelector:@selector(cefBrowser:runJavaScriptConfirm:completion:)]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [delegate cefBrowser:owner runJavaScriptConfirm:message completion:^(BOOL confirmed) {
                    RunOnCEFUI(^{ cb->Continue(confirmed, ""); });
                }];
            });
            return true;
        }

        if (dialog_type == JSDIALOGTYPE_PROMPT &&
            [delegate respondsToSelector:@selector(cefBrowser:runJavaScriptPrompt:defaultText:completion:)]) {
            NSString *defText = default_prompt_text.empty()
                ? nil
                : [NSString stringWithUTF8String:default_prompt_text.ToString().c_str()];
            dispatch_async(dispatch_get_main_queue(), ^{
                [delegate cefBrowser:owner
                 runJavaScriptPrompt:message
                         defaultText:defText
                          completion:^(NSString *result) {
                    RunOnCEFUI(^{
                        if (result != nil) {
                            cb->Continue(true, result.UTF8String ?: "");
                        } else {
                            cb->Continue(false, "");
                        }
                    });
                }];
            });
            return true;
        }

        return false;
    }

    // MARK: CefDialogHandler

    bool OnFileDialog(CefRefPtr<CefBrowser> browser,
                      FileDialogMode mode,
                      const CefString &title,
                      const CefString &default_file_path,
                      const std::vector<CefString> &accept_filters,
                      const std::vector<CefString> &accept_extensions,
                      const std::vector<CefString> &accept_descriptions,
                      CefRefPtr<CefFileDialogCallback> callback) override {
        VellumCEFBrowser *owner = owner_;
        if (!owner) return false;
        id<VellumCEFBrowserDelegate> delegate = owner.delegate;
        if (![delegate respondsToSelector:@selector(cefBrowser:runOpenPanelAllowsDirectories:allowsMultipleSelection:completion:)]) {
            return false;
        }

        BOOL allowsDirectories = (mode == FILE_DIALOG_OPEN_FOLDER);
        BOOL allowsMultiple = (mode == FILE_DIALOG_OPEN_MULTIPLE);
        CefRefPtr<CefFileDialogCallback> cb = callback;

        dispatch_async(dispatch_get_main_queue(), ^{
            [delegate cefBrowser:owner
   runOpenPanelAllowsDirectories:allowsDirectories
         allowsMultipleSelection:allowsMultiple
                      completion:^(NSArray<NSURL *> *urls) {
                RunOnCEFUI(^{
                    if (urls.count > 0) {
                        std::vector<CefString> paths;
                        paths.reserve(urls.count);
                        for (NSURL *u in urls) {
                            if (u.path.length > 0) {
                                paths.emplace_back(u.path.UTF8String);
                            }
                        }
                        cb->Continue(paths);
                    } else {
                        cb->Cancel();
                    }
                });
            }];
        });
        return true;
    }

    // MARK: CefPermissionHandler

    bool OnRequestMediaAccessPermission(CefRefPtr<CefBrowser> browser,
                                        CefRefPtr<CefFrame> frame,
                                        const CefString &requesting_origin,
                                        uint32_t requested_permissions,
                                        CefRefPtr<CefMediaAccessCallback> callback) override {
        VellumCEFBrowser *owner = owner_;
        if (!owner) return false;
        id<VellumCEFBrowserDelegate> delegate = owner.delegate;
        if (![delegate respondsToSelector:@selector(cefBrowser:requestMediaPermissionForOrigin:completion:)]) {
            return false;
        }

        NSString *originStr = [NSString stringWithUTF8String:requesting_origin.ToString().c_str()];
        NSURL *originURL = originStr.length > 0 ? [NSURL URLWithString:originStr] : nil;
        CefRefPtr<CefMediaAccessCallback> cb = callback;
        uint32_t perms = requested_permissions;

        dispatch_async(dispatch_get_main_queue(), ^{
            [delegate cefBrowser:owner requestMediaPermissionForOrigin:originURL completion:^(BOOL granted) {
                RunOnCEFUI(^{
                    if (granted) {
                        cb->Continue(perms);
                    } else {
                        cb->Cancel();
                    }
                });
            }];
        });
        return true;
    }

    bool OnShowPermissionPrompt(CefRefPtr<CefBrowser> browser,
                                uint64_t prompt_id,
                                const CefString &requesting_origin,
                                uint32_t requested_permissions,
                                CefRefPtr<CefPermissionPromptCallback> callback) override {
        if (!callback) return false;

        const uint32_t mediaMask =
            CEF_PERMISSION_TYPE_CAMERA_STREAM |
            CEF_PERMISSION_TYPE_MIC_STREAM |
            CEF_PERMISSION_TYPE_CAMERA_PAN_TILT_ZOOM;
        if ((requested_permissions & mediaMask) != 0) {
            VellumCEFBrowser *owner = owner_;
            id<VellumCEFBrowserDelegate> delegate = owner.delegate;
            if (owner && [delegate respondsToSelector:@selector(cefBrowser:requestMediaPermissionForOrigin:completion:)]) {
                NSString *originStr = [NSString stringWithUTF8String:requesting_origin.ToString().c_str()];
                NSURL *originURL = originStr.length > 0 ? [NSURL URLWithString:originStr] : nil;
                CefRefPtr<CefPermissionPromptCallback> cb = callback;
                dispatch_async(dispatch_get_main_queue(), ^{
                    [delegate cefBrowser:owner requestMediaPermissionForOrigin:originURL completion:^(BOOL granted) {
                        RunOnCEFUI(^{
                            cb->Continue(granted ? CEF_PERMISSION_RESULT_ACCEPT : CEF_PERMISSION_RESULT_DENY);
                        });
                    }];
                });
                return true;
            }
            callback->Continue(CEF_PERMISSION_RESULT_DENY);
            return true;
        }

        const uint32_t autoAllowMask =
            CEF_PERMISSION_TYPE_CLIPBOARD |
            CEF_PERMISSION_TYPE_STORAGE_ACCESS |
            CEF_PERMISSION_TYPE_TOP_LEVEL_STORAGE_ACCESS |
            CEF_PERMISSION_TYPE_MULTIPLE_DOWNLOADS |
            CEF_PERMISSION_TYPE_PROTECTED_MEDIA_IDENTIFIER |
            CEF_PERMISSION_TYPE_POINTER_LOCK |
            CEF_PERMISSION_TYPE_KEYBOARD_LOCK |
            CEF_PERMISSION_TYPE_WINDOW_MANAGEMENT |
            CEF_PERMISSION_TYPE_IDENTITY_PROVIDER |
            CEF_PERMISSION_TYPE_AMBIENT_LOGIN;
        if (requested_permissions != 0 && (requested_permissions & ~autoAllowMask) == 0) {
            callback->Continue(CEF_PERMISSION_RESULT_ACCEPT);
            return true;
        }

        // Prompt user for sensitive permissions (geolocation, notifications, MIDI, local fonts, etc.)
        NSString *originStr = [NSString stringWithUTF8String:requesting_origin.ToString().c_str()] ?: @"This site";
        NSURL *originURL = [NSURL URLWithString:originStr];
        NSString *displayHost = originURL.host.length > 0 ? originURL.host : originStr;
        NSMutableArray<NSString *> *labels = [NSMutableArray array];
        if (requested_permissions & CEF_PERMISSION_TYPE_GEOLOCATION) [labels addObject:@"location"];
        if (requested_permissions & CEF_PERMISSION_TYPE_NOTIFICATIONS) [labels addObject:@"notifications"];
        if (requested_permissions & CEF_PERMISSION_TYPE_MIDI_SYSEX) [labels addObject:@"MIDI devices"];
        if (requested_permissions & CEF_PERMISSION_TYPE_LOCAL_FONTS) [labels addObject:@"local fonts"];
        if (requested_permissions & CEF_PERMISSION_TYPE_FILE_SYSTEM_ACCESS) [labels addObject:@"files"];
        if (requested_permissions & CEF_PERMISSION_TYPE_SENSORS) [labels addObject:@"device sensors"];
        if (labels.count == 0) [labels addObject:@"additional browser permissions"];
        NSString *permSummary = [labels componentsJoinedByString:@", "];
        CefRefPtr<CefPermissionPromptCallback> cb = callback;
        dispatch_async(dispatch_get_main_queue(), ^{
            NSAlert *alert = [[NSAlert alloc] init];
            alert.messageText = [NSString stringWithFormat:@"Allow %@ to access %@?", displayHost, permSummary];
            alert.alertStyle = NSAlertStyleInformational;
            [alert addButtonWithTitle:@"Allow"];
            [alert addButtonWithTitle:@"Deny"];
            BOOL granted = ([alert runModal] == NSAlertFirstButtonReturn);
            RunOnCEFUI(^{
                cb->Continue(granted ? CEF_PERMISSION_RESULT_ACCEPT : CEF_PERMISSION_RESULT_DENY);
            });
        });
        return true;
    }

private:
    __weak VellumCEFBrowser *owner_;
    std::mutex view_mutex_;
    NSView *retained_container_view_;
    std::mutex pending_popups_mutex_;
    std::unordered_map<int, __weak VellumCEFBrowser *> pending_popups_;
    std::shared_ptr<VellumRequestFilterState> filter_state_;
    CefRefPtr<VellumResourceRequestHandler> resource_handler_;
    std::atomic<bool> torn_down_;
    std::atomic<bool> browser_create_issued_;
    std::atomic<bool> has_committed_url_;
    IMPLEMENT_REFCOUNTING(VellumCEFClient);
};

} // namespace

#pragma mark - VellumCEFBrowser Implementation

@interface VellumCEFBrowser () {
    VellumCEFContext *_context;
    VellumCEFContainerView *_containerView;
    std::shared_ptr<VellumRequestFilterState> _filterState;
    CefRefPtr<VellumCEFClient> _client;
    CefRefPtr<CefBrowser> _browser;
    CefRefPtr<CefRegistration> _devToolsRegistration;
    BOOL _cdpAttached;
    BOOL _cdpIsolatedDomainsEnabled;
    BOOL _desiredHidden;
    BOOL _hasAppliedHidden;
    BOOL _lastAppliedHidden;
    BOOL _isPopupBrowser;
    NSURL *_initialURL;

    NSArray<VellumCEFUserScript *> *_userScripts;
    NSString *_userAgent;
    NSString *_clientHintsJSON;
    NSString *_acceptLanguage;
    NSString *_timezone;

    std::atomic<bool> _blockTrackers;
    std::atomic<VellumCEFCookiePolicy> _cookiePolicy;
    std::atomic<bool> _liteResourceBlocking;
    std::atomic<bool> _inspectableDebugging;
    BOOL _isTornDown;
    BOOL _didClose;
    BOOL _scriptsDirty;
    BOOL _hasAppliedTimezoneOverride;

    std::mutex _stateMutex;
    std::unordered_set<std::string> _sslBypassedHosts;
    std::string _acceptLanguageCopy;

    NSURL *_pendingURL;
    NSDictionary<NSString *, NSString *> *_pendingHeaders;
    NSMutableArray<dispatch_block_t> *_pendingAfterCreatedBlocks;

    std::atomic<int> _nextCDPMessageID;
    NSMutableDictionary<NSNumber *, void (^)(BOOL success, NSString * _Nullable resultJSON)> *_cdpCallbacks;
    NSMutableArray<NSString *> *_registeredDocStartScriptIDs;
    NSMutableDictionary<NSString *, NSNumber *> *_isolatedWorldContextIDs;
    NSString *_mainFrameID;

    NSMutableDictionary<NSNumber *, VellumCEFDownloadHandle *> *_activeDownloads;
    NSMutableDictionary<NSString *, NSString *> *_pendingDownloadFilenames;

    NSURL *_lastURL;
    NSString *_lastTitle;
    BOOL _lastCanGoBack;
    BOOL _lastCanGoForward;
    BOOL _lastIsLoading;
    double _lastProgress;
    CGFloat _pageZoom;
}
@end

@implementation VellumCEFBrowser

- (instancetype)initCommonWithContext:(VellumCEFContext *)context
                          userScripts:(NSArray<VellumCEFUserScript *> *)userScripts
                            userAgent:(NSString *)userAgent
                      clientHintsJSON:(NSString *)clientHintsJSON
                       acceptLanguage:(NSString *)acceptLanguage
                             timezone:(NSString *)timezone
                        blockTrackers:(BOOL)blockTrackers
                         cookiePolicy:(VellumCEFCookiePolicy)cookiePolicy
                 inspectableDebugging:(BOOL)inspectableDebugging {
    self = [super init];
    if (self) {
        _context = context;
        _userScripts = [userScripts copy] ?: @[];
        _userAgent = [userAgent copy];
        _clientHintsJSON = [clientHintsJSON copy];
        _acceptLanguage = [acceptLanguage copy];
        _timezone = [timezone copy];
        _blockTrackers.store(blockTrackers);
        _cookiePolicy.store(cookiePolicy);
        _liteResourceBlocking.store(false);
        _inspectableDebugging.store(inspectableDebugging);
        _acceptLanguageCopy = acceptLanguage.length > 0 ? acceptLanguage.UTF8String : "";

        _containerView = [[VellumCEFContainerView alloc] initWithFrame:NSMakeRect(0, 0, 1280, 800)];
        _containerView.ownerBrowser = self;

        _pendingAfterCreatedBlocks = [NSMutableArray array];
        _cdpCallbacks = [NSMutableDictionary dictionary];
        _registeredDocStartScriptIDs = [NSMutableArray array];
        _isolatedWorldContextIDs = [NSMutableDictionary dictionary];
        _activeDownloads = [NSMutableDictionary dictionary];
        _pendingDownloadFilenames = [NSMutableDictionary dictionary];
        _nextCDPMessageID.store(1);
        _pageZoom = 1.0;

        _filterState = std::make_shared<VellumRequestFilterState>();
        _filterState->block_trackers.store(blockTrackers, std::memory_order_relaxed);
        _filterState->cookie_policy.store(cookiePolicy, std::memory_order_relaxed);
        _filterState->lite_blocking.store(false, std::memory_order_relaxed);
        _filterState->setAcceptLanguage(acceptLanguage.length > 0 ? acceptLanguage.UTF8String : "");
        _cdpAttached = NO;
        _desiredHidden = NO;
        _hasAppliedHidden = NO;
        _lastAppliedHidden = NO;
        _isPopupBrowser = NO;

        _client = new VellumCEFClient(self, _containerView, _filterState);
    }
    return self;
}

- (instancetype)initWithContext:(VellumCEFContext *)context
                    userScripts:(NSArray<VellumCEFUserScript *> *)userScripts
                      userAgent:(NSString *)userAgent
                clientHintsJSON:(NSString *)clientHintsJSON
                 acceptLanguage:(NSString *)acceptLanguage
                       timezone:(NSString *)timezone
                  blockTrackers:(BOOL)blockTrackers
                   cookiePolicy:(VellumCEFCookiePolicy)cookiePolicy
           inspectableDebugging:(BOOL)inspectableDebugging {
    return [self initWithContext:context
                     userScripts:userScripts
                       userAgent:userAgent
                 clientHintsJSON:clientHintsJSON
                  acceptLanguage:acceptLanguage
                        timezone:timezone
                   blockTrackers:blockTrackers
                    cookiePolicy:cookiePolicy
            inspectableDebugging:inspectableDebugging
                      initialURL:nil];
}

- (instancetype)initWithContext:(VellumCEFContext *)context
                    userScripts:(NSArray<VellumCEFUserScript *> *)userScripts
                      userAgent:(NSString *)userAgent
                clientHintsJSON:(NSString *)clientHintsJSON
                 acceptLanguage:(NSString *)acceptLanguage
                       timezone:(NSString *)timezone
                  blockTrackers:(BOOL)blockTrackers
                   cookiePolicy:(VellumCEFCookiePolicy)cookiePolicy
           inspectableDebugging:(BOOL)inspectableDebugging
                     initialURL:(NSURL *)initialURL {
    self = [self initCommonWithContext:context
                           userScripts:userScripts
                             userAgent:userAgent
                       clientHintsJSON:clientHintsJSON
                        acceptLanguage:acceptLanguage
                              timezone:timezone
                         blockTrackers:blockTrackers
                          cookiePolicy:cookiePolicy
                  inspectableDebugging:inspectableDebugging];
    if (self) {
        _initialURL = [initialURL copy];
        if (initialURL) {
            _lastURL = initialURL;
        }
        [self createUnderlyingBrowser];
    }
    return self;
}

- (instancetype)initForPopupWithContext:(VellumCEFContext *)context
                            userScripts:(NSArray<VellumCEFUserScript *> *)userScripts
                              userAgent:(NSString *)userAgent
                        clientHintsJSON:(NSString *)clientHintsJSON
                         acceptLanguage:(NSString *)acceptLanguage
                               timezone:(NSString *)timezone
                          blockTrackers:(BOOL)blockTrackers
                           cookiePolicy:(VellumCEFCookiePolicy)cookiePolicy
                   inspectableDebugging:(BOOL)inspectableDebugging {
    self = [self initCommonWithContext:context
                           userScripts:userScripts
                             userAgent:userAgent
                       clientHintsJSON:clientHintsJSON
                        acceptLanguage:acceptLanguage
                              timezone:timezone
                         blockTrackers:blockTrackers
                          cookiePolicy:cookiePolicy
                  inspectableDebugging:inspectableDebugging];
    if (self) {
        _isPopupBrowser = YES;
    }
    return self;
}

- (void)createUnderlyingBrowser {
    [[VellumCEFRuntime shared] initializeIfNeeded];
    if (![[VellumCEFRuntime shared] isInitialized]) {
        return;
    }

    __weak VellumCEFBrowser *weakSelf = self;
    CefRefPtr<VellumCEFClient> client = _client;
    RunOnCEFUI(^{
        VellumCEFBrowser *strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_isTornDown || (client && client->isTornDown())) {
            if (client) {
                client->releaseContainerView();
            }
            return;
        }

        // macOS CEF requires parent_view to belong to a valid NSWindow when creating a child browser.
        [VellumCEFOffscreenHost attachIfDetached:strongSelf->_containerView];

        CefWindowInfo windowInfo;
        NSRect bounds = strongSelf->_containerView.bounds;
        CefRect cefRect(0, 0, MAX(1, static_cast<int>(bounds.size.width)), MAX(1, static_cast<int>(bounds.size.height)));
        windowInfo.SetAsChild(CAST_NSVIEW_TO_CEF_WINDOW_HANDLE(strongSelf->_containerView), cefRect);

        CefBrowserSettings settings;
        settings.background_color = AdaptiveBackgroundColor();

        CefRefPtr<CefRequestContext> reqCtx = [strongSelf->_context cefRequestContext];
        CefRefPtr<CefDictionaryValue> extraInfo = ExtraInfoFromUserScripts(strongSelf->_userScripts);
        std::string startURL = strongSelf->_initialURL.absoluteString.length > 0
            ? strongSelf->_initialURL.absoluteString.UTF8String
            : "";
        if (client) {
            client->markBrowserCreateIssued();
        }
        CefBrowserHost::CreateBrowser(
            windowInfo,
            strongSelf->_client,
            startURL,
            settings,
            extraInfo,
            reqCtx
        );
    });
}

#pragma mark - Accessors

- (NSView *)contentView { return _containerView; }
- (NSURL *)currentURL {
    if (_browser && _browser->GetMainFrame()) {
        std::string url = _browser->GetMainFrame()->GetURL().ToString();
        if (!url.empty()) {
            NSURL *parsed = [NSURL URLWithString:[NSString stringWithUTF8String:url.c_str()]];
            if (parsed) return parsed;
        }
    }
    return _lastURL;
}
- (NSString *)title { return _lastTitle; }
- (BOOL)canGoBack { return _browser ? _browser->CanGoBack() : _lastCanGoBack; }
- (BOOL)canGoForward { return _browser ? _browser->CanGoForward() : _lastCanGoForward; }
- (BOOL)isLoading { return _browser ? _browser->IsLoading() : _lastIsLoading; }
- (double)estimatedProgress { return _lastProgress; }
- (CGFloat)pageZoom { return _pageZoom; }
- (NSString *)customUserAgent { return _userAgent; }
- (CefRefPtr<CefClient>)cefClient { return _client; }
- (VellumCEFContext *)context { return _context; }
- (NSArray<VellumCEFUserScript *> *)currentUserScripts { return _userScripts; }
- (NSString *)currentClientHintsJSON { return _clientHintsJSON; }
- (NSString *)currentTimezone { return _timezone; }

- (BOOL)isSSLBypassedForHost:(const std::string &)host {
    std::lock_guard<std::mutex> lock(_stateMutex);
    return _sslBypassedHosts.find(LowercaseString(host)) != _sslBypassedHosts.end();
}
- (BOOL)isLiteResourceBlockingEnabled { return _liteResourceBlocking.load(); }
- (BOOL)isTrackerBlockingEnabled { return _blockTrackers.load(); }
- (VellumCEFCookiePolicy)currentCookiePolicy { return _cookiePolicy.load(); }
- (BOOL)isInspectableDebuggingEnabled { return _inspectableDebugging.load(); }
- (std::string)currentAcceptLanguage {
    std::lock_guard<std::mutex> lock(_stateMutex);
    return _acceptLanguageCopy;
}

#pragma mark - Lifecycle Callbacks from C++

- (void)handleAfterCreated:(CefRefPtr<CefBrowser>)browser {
    if (_isTornDown) {
        browser->GetHost()->CloseBrowser(true);
        return;
    }

    _browser = browser;

    // Attach CEF native NSView handle into containerView synchronously on main thread to avoid a 1-frame layout flash
    cef_window_handle_t handle = browser->GetHost()->GetWindowHandle();
    if (handle != kNullWindowHandle) {
        NSView *childView = CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(handle);
        if (childView) {
            void (^attachBlock)(void) = ^{
                self->_containerView.cefChildView = childView;
                childView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
                if (self->_containerView.bounds.size.width > 0 &&
                    self->_containerView.bounds.size.height > 0 &&
                    !NSEqualRects(childView.frame, self->_containerView.bounds)) {
                    childView.frame = self->_containerView.bounds;
                }
            };
            if ([NSThread isMainThread]) {
                attachBlock();
            } else {
                dispatch_async(dispatch_get_main_queue(), attachBlock);
            }
        }
    }

    // Apply desired visibility state without triggering a gratuitous NotifyMoveOrResizeStarted surface eviction
    _hasAppliedHidden = YES;
    _lastAppliedHidden = _desiredHidden;
    if (_desiredHidden) {
        browser->GetHost()->WasHidden(true);
    } else if (_containerView.hasBeenInOffscreenHost) {
        browser->GetHost()->WasHidden(false);
        browser->GetHost()->WasResized();
    }

    // Lazy CDP: ONLY attach DevTools if non-default emulation or isolated-world scripts are required.
    // Main-world scripts & __vellumNativePost run natively in VellumCEFHelperMain with zero CDP overhead.
    if ([self requiresCDPEmulation]) {
        [self applyCurrentEmulationToCDP];
    }
    if ([self hasIsolatedWorldScripts]) {
        [self syncDocumentStartScriptsToCDP];
    }

    // Flush queued navigation or commands
    if (_pendingURL) {
        NSURL *url = _pendingURL;
        NSDictionary *headers = _pendingHeaders;
        _pendingURL = nil;
        _pendingHeaders = nil;
        [self loadURL:url extraHeaders:headers];
    }

    NSArray<dispatch_block_t> *queued = [_pendingAfterCreatedBlocks copy];
    [_pendingAfterCreatedBlocks removeAllObjects];
    for (dispatch_block_t block in queued) {
        block();
    }
}

- (BOOL)requiresCDPEmulation {
    if (_timezone.length > 0) return YES;
    if (_acceptLanguage.length > 0) return YES;
    NSString *defaultUA = [VellumCEFRuntime shared].defaultUserAgent;
    if (_userAgent.length > 0 && ![_userAgent isEqualToString:defaultUA]) {
        return YES;
    }
    return NO;
}

- (BOOL)hasIsolatedWorldScripts {
    for (VellumCEFUserScript *script in _userScripts) {
        if (script.worldName.length > 0 && script.source.length > 0) {
            return YES;
        }
    }
    return NO;
}

- (void)ensureCDPAttachedOnUI {
    if (_cdpAttached || !_browser || _isTornDown || _didClose) return;
    _cdpAttached = YES;

    // Attach only the passive DevTools message observer here.
    // Do NOT send Runtime.enable or Page.enable for normal browsing / Emulation.* overrides:
    // enabling the CDP Runtime domain causes Chromium's V8 Inspector to evaluate Error.stack
    // getters during console.debug(new Error()), which triggers anti-bot CDP detectors (e.g. X.com).
    CefRefPtr<VellumDevToolsObserver> observer = new VellumDevToolsObserver(self);
    _devToolsRegistration = _browser->GetHost()->AddDevToolsMessageObserver(observer);
}

- (void)ensureIsolatedWorldDomainsEnabledOnUI {
    if (_cdpIsolatedDomainsEnabled || !_browser || _isTornDown || _didClose) return;
    [self ensureCDPAttachedOnUI];
    _cdpIsolatedDomainsEnabled = YES;

    [self sendCDPMethodDirectOnUI:@"Page.enable" params:@{} completion:nil];
    [self sendCDPMethodDirectOnUI:@"Runtime.enable" params:@{} completion:nil];
    [self sendCDPMethodDirectOnUI:@"Runtime.addBinding"
                           params:@{@"name": @"__vellumNativePost", @"executionContextName": @"vellum.agent"}
                       completion:nil];
    [self refreshMainFrameIDWithCompletion:nil];
}

- (void)handleMainFrameNavigated {
    _mainFrameID = nil;
    [_isolatedWorldContextIDs removeAllObjects];
}

- (BOOL)isDesiredHidden { return _desiredHidden; }
- (BOOL)isPopupBrowser { return _isPopupBrowser; }

- (void)focusBrowser {
    __weak VellumCEFBrowser *weakSelf = self;
    RunOnCEFUI(^{
        VellumCEFBrowser *strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_isTornDown || !strongSelf->_browser) return;
        strongSelf->_browser->GetHost()->SetFocus(true);
    });
}

- (void)handleMovedToVisibleWindow {
    __weak VellumCEFBrowser *weakSelf = self;
    RunOnCEFUI(^{
        VellumCEFBrowser *strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_isTornDown || !strongSelf->_browser) return;
        if (!strongSelf->_desiredHidden) {
            // Re-sync Chromium's macOS compositor surface after moving from offscreen host into the visible window
            strongSelf->_browser->GetHost()->WasHidden(false);
            strongSelf->_lastAppliedHidden = NO;
            strongSelf->_hasAppliedHidden = YES;
            strongSelf->_browser->GetHost()->WasResized();
        }
    });
}

- (void)failPendingCDPCallbacks {
    if (_cdpCallbacks.count == 0) return;
    NSArray<void (^)(BOOL, NSString * _Nullable)> *callbacks = [_cdpCallbacks.allValues copy];
    [_cdpCallbacks removeAllObjects];
    dispatch_async(dispatch_get_main_queue(), ^{
        for (void (^cb)(BOOL, NSString * _Nullable) in callbacks) {
            cb(NO, nil);
        }
    });
}

- (void)updateCachedTitle:(NSString *)title {
    _lastTitle = [title copy];
}

- (void)updateCachedLoadingState:(BOOL)isLoading canGoBack:(BOOL)canGoBack canGoForward:(BOOL)canGoForward {
    _lastIsLoading = isLoading;
    _lastCanGoBack = canGoBack;
    _lastCanGoForward = canGoForward;
}

- (void)updateCachedProgress:(double)progress {
    _lastProgress = progress;
}

- (void)syncScriptsToRendererIfDirty:(CefRefPtr<CefBrowser>)browser {
    if (!_scriptsDirty || !browser) return;
    CefRefPtr<CefFrame> mainFrame = browser->GetMainFrame();
    if (!mainFrame) return;
    CefRefPtr<CefProcessMessage> msg = CefProcessMessage::Create("vellum.updateScripts");
    msg->GetArgumentList()->SetDictionary(0, ExtraInfoFromUserScripts(_userScripts));
    mainFrame->SendProcessMessage(PID_RENDERER, msg);
}

- (void)handleBeforeClose:(CefRefPtr<CefBrowser>)browser {
    _didClose = YES;
    _devToolsRegistration = nullptr;
    _browser = nullptr;
    NSArray<dispatch_block_t> *queued = [_pendingAfterCreatedBlocks copy];
    [_pendingAfterCreatedBlocks removeAllObjects];
    for (dispatch_block_t block in queued) {
        block();
    }
    [self failPendingCDPCallbacks];
}

#pragma mark - Navigation & Controls

- (void)loadURL:(NSURL *)url extraHeaders:(NSDictionary<NSString *, NSString *> *)headers {
    if (!url || _isTornDown) return;
    _lastURL = url;

    // Preserve any Accept-Language override for VellumResourceRequestHandler::OnBeforeResourceLoad
    // instead of calling CefFrame::LoadRequest (which Chromium rejects with INVALID_INITIATOR_ORIGIN
    // on initial / cross-origin navigations).
    NSString *headerAcceptLang = headers[@"Accept-Language"];
    if (headerAcceptLang.length > 0) {
        std::string langStr = headerAcceptLang.UTF8String;
        std::lock_guard<std::mutex> lock(_stateMutex);
        if (_acceptLanguageCopy.empty()) {
            _acceptLanguageCopy = langStr;
            if (_filterState) {
                _filterState->setAcceptLanguage(langStr);
            }
        }
    }

    __weak VellumCEFBrowser *weakSelf = self;
    RunOnCEFUI(^{
        VellumCEFBrowser *strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_isTornDown || strongSelf->_didClose) return;
        if (!strongSelf->_browser) {
            strongSelf->_pendingURL = url;
            strongSelf->_pendingHeaders = [headers copy];
            return;
        }
        CefRefPtr<CefFrame> mainFrame = strongSelf->_browser->GetMainFrame();
        if (!mainFrame) return;

        mainFrame->LoadURL(url.absoluteString.UTF8String);
    });
}

- (void)reload {
    BOOL ignoreCache = ([NSEvent modifierFlags] & NSEventModifierFlagShift) != 0;
    __weak VellumCEFBrowser *weakSelf = self;
    RunOnCEFUI(^{
        VellumCEFBrowser *strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_isTornDown || strongSelf->_didClose) return;
        if (!strongSelf->_browser) {
            [strongSelf->_pendingAfterCreatedBlocks addObject:^{
                [weakSelf reload];
            }];
            return;
        }

        // Stop any stalled in-flight navigation first so Chromium never drops the reload request.
        if (strongSelf->_browser->IsLoading()) {
            strongSelf->_browser->StopLoad();
        }

        CefRefPtr<CefFrame> mainFrame = strongSelf->_browser->GetMainFrame();
        std::string currentURL = mainFrame ? mainFrame->GetURL().ToString() : "";
        bool hasCommittedRealURL = !currentURL.empty() && currentURL != "about:blank";

        if (!hasCommittedRealURL) {
            NSURL *fallback = strongSelf->_lastURL ?: strongSelf->_initialURL ?: strongSelf->_pendingURL;
            if (mainFrame && fallback.absoluteString.length > 0 && ![fallback.absoluteString isEqualToString:@"about:blank"]) {
                mainFrame->LoadURL(fallback.absoluteString.UTF8String);
                return;
            }
        }

        if (ignoreCache) {
            strongSelf->_browser->ReloadIgnoreCache();
        } else {
            strongSelf->_browser->Reload();
        }
    });
}

- (void)goBack {
    __weak VellumCEFBrowser *weakSelf = self;
    RunOnCEFUI(^{
        VellumCEFBrowser *strongSelf = weakSelf;
        if (strongSelf && strongSelf->_browser && strongSelf->_browser->CanGoBack()) {
            strongSelf->_browser->GoBack();
        }
    });
}

- (void)goForward {
    __weak VellumCEFBrowser *weakSelf = self;
    RunOnCEFUI(^{
        VellumCEFBrowser *strongSelf = weakSelf;
        if (strongSelf && strongSelf->_browser && strongSelf->_browser->CanGoForward()) {
            strongSelf->_browser->GoForward();
        }
    });
}

- (void)stopLoading {
    __weak VellumCEFBrowser *weakSelf = self;
    RunOnCEFUI(^{
        VellumCEFBrowser *strongSelf = weakSelf;
        if (strongSelf && strongSelf->_browser) {
            strongSelf->_browser->StopLoad();
        }
    });
}

- (void)setPageZoom:(CGFloat)zoom {
    CGFloat clamped = MIN(MAX(zoom, 0.25), 4.0);
    _pageZoom = clamped;
    double cefZoomLevel = std::log(clamped) / std::log(1.2);
    __weak VellumCEFBrowser *weakSelf = self;
    RunOnCEFUI(^{
        VellumCEFBrowser *strongSelf = weakSelf;
        if (strongSelf && strongSelf->_browser) {
            strongSelf->_browser->GetHost()->SetZoomLevel(cefZoomLevel);
        }
    });
}

- (void)setHidden:(BOOL)hidden {
    _desiredHidden = hidden;
    __weak VellumCEFBrowser *weakSelf = self;
    RunOnCEFUI(^{
        VellumCEFBrowser *strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_isTornDown || !strongSelf->_browser) return;
        if (strongSelf->_hasAppliedHidden && strongSelf->_lastAppliedHidden == hidden) {
            return;
        }
        BOOL wasPreviouslyHidden = strongSelf->_hasAppliedHidden && strongSelf->_lastAppliedHidden;
        strongSelf->_hasAppliedHidden = YES;
        strongSelf->_lastAppliedHidden = hidden;
        strongSelf->_browser->GetHost()->WasHidden(hidden);
        if (!hidden && wasPreviouslyHidden) {
            strongSelf->_browser->GetHost()->WasResized();
        }
    });
}

- (void)bypassSSLForHost:(NSString *)host {
    if (host.length == 0) return;
    std::lock_guard<std::mutex> lock(_stateMutex);
    _sslBypassedHosts.insert(LowercaseString(host.UTF8String));
}

- (void)startDownloadURL:(NSURL *)url preferredFilename:(NSString *)preferredFilename {
    if (!url) return;
    NSString *urlString = url.absoluteString;
    if (preferredFilename.length > 0 && urlString.length > 0) {
        @synchronized (_pendingDownloadFilenames) {
            _pendingDownloadFilenames[urlString] = preferredFilename;
        }
    }
    __weak VellumCEFBrowser *weakSelf = self;
    RunOnCEFUI(^{
        VellumCEFBrowser *strongSelf = weakSelf;
        if (strongSelf && strongSelf->_browser && urlString.length > 0) {
            strongSelf->_browser->GetHost()->StartDownload(urlString.UTF8String);
        }
    });
}

- (void)openDevTools {
    __weak VellumCEFBrowser *weakSelf = self;
    RunOnCEFUI(^{
        VellumCEFBrowser *strongSelf = weakSelf;
        if (!strongSelf || !strongSelf->_browser) return;
        CefWindowInfo windowInfo;
        CefBrowserSettings settings;
        CefPoint inspectPoint(0, 0);
        strongSelf->_browser->GetHost()->ShowDevTools(windowInfo, nullptr, settings, inspectPoint);
    });
}

- (void)findText:(NSString *)searchText forward:(BOOL)forward matchCase:(BOOL)matchCase findNext:(BOOL)findNext {
    NSString *copied = [searchText copy] ?: @"";
    __weak VellumCEFBrowser *weakSelf = self;
    RunOnCEFUI(^{
        VellumCEFBrowser *strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_isTornDown || !strongSelf->_browser) return;
        if (copied.length == 0) {
            strongSelf->_browser->GetHost()->StopFinding(true);
            return;
        }
        strongSelf->_browser->GetHost()->Find(copied.UTF8String, forward, matchCase, findNext);
    });
}

- (void)stopFindingAndClearSelection:(BOOL)clearSelection {
    __weak VellumCEFBrowser *weakSelf = self;
    RunOnCEFUI(^{
        VellumCEFBrowser *strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_isTornDown || !strongSelf->_browser) return;
        strongSelf->_browser->GetHost()->StopFinding(clearSelection);
    });
}

- (void)evaluateJavaScript:(NSString *)script inFrameID:(NSString *)frameID {
    if (script.length == 0 || _isTornDown || _didClose) return;
    NSString *copiedScript = [script copy];
    NSString *copiedFrameID = [frameID copy] ?: @"";
    __weak VellumCEFBrowser *weakSelf = self;
    RunOnCEFUI(^{
        VellumCEFBrowser *strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_isTornDown || strongSelf->_didClose || !strongSelf->_browser) return;
        if (copiedFrameID.length == 0) {
            CefRefPtr<CefFrame> mainFrame = strongSelf->_browser->GetMainFrame();
            if (mainFrame && mainFrame->IsValid()) {
                mainFrame->ExecuteJavaScript(copiedScript.UTF8String, "", 0);
            }
            return;
        }
        // Route directly to the target frame (works across OOPIFs without falling back to mainFrame).
        CefRefPtr<CefFrame> targetFrame = strongSelf->_browser->GetFrameByIdentifier(copiedFrameID.UTF8String);
        if (targetFrame && targetFrame->IsValid()) {
            targetFrame->ExecuteJavaScript(copiedScript.UTF8String, "", 0);
        }
    });
}

#pragma mark - Configuration Hot-Swap

- (void)updateUserScripts:(NSArray<VellumCEFUserScript *> *)userScripts {
    _userScripts = [userScripts copy] ?: @[];
    _scriptsDirty = YES;
    __weak VellumCEFBrowser *weakSelf = self;
    RunOnCEFUI(^{
        VellumCEFBrowser *strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_isTornDown || strongSelf->_didClose) return;
        if (!strongSelf->_browser) {
            [strongSelf->_pendingAfterCreatedBlocks addObject:^{
                VellumCEFBrowser *s2 = weakSelf;
                if (s2 && !s2->_isTornDown && !s2->_didClose && s2->_browser) {
                    [s2 syncScriptsToRendererIfDirty:s2->_browser];
                    if (s2->_cdpAttached || [s2 hasIsolatedWorldScripts]) {
                        [s2 syncDocumentStartScriptsToCDP];
                    }
                }
            }];
            return;
        }
        [strongSelf syncScriptsToRendererIfDirty:strongSelf->_browser];
        if (strongSelf->_cdpAttached || [strongSelf hasIsolatedWorldScripts]) {
            [strongSelf syncDocumentStartScriptsToCDP];
        }
    });
}

- (void)updateEmulationUserAgent:(NSString *)userAgent
                 clientHintsJSON:(NSString *)clientHintsJSON
                  acceptLanguage:(NSString *)acceptLanguage
                        timezone:(NSString *)timezone {
    _userAgent = [userAgent copy];
    _clientHintsJSON = [clientHintsJSON copy];
    _acceptLanguage = [acceptLanguage copy];
    _timezone = [timezone copy];
    {
        std::lock_guard<std::mutex> lock(_stateMutex);
        _acceptLanguageCopy = acceptLanguage.length > 0 ? acceptLanguage.UTF8String : "";
    }
    if (_filterState) {
        _filterState->setAcceptLanguage(acceptLanguage.length > 0 ? acceptLanguage.UTF8String : "");
    }
    __weak VellumCEFBrowser *weakSelf = self;
    RunOnCEFUI(^{
        VellumCEFBrowser *strongSelf = weakSelf;
        if (!strongSelf || !strongSelf->_browser) return;
        if (strongSelf->_cdpAttached || [strongSelf requiresCDPEmulation]) {
            [strongSelf applyCurrentEmulationToCDP];
        }
    });
}

- (void)updatePrivacyBlockTrackers:(BOOL)blockTrackers cookiePolicy:(VellumCEFCookiePolicy)cookiePolicy {
    _blockTrackers.store(blockTrackers);
    _cookiePolicy.store(cookiePolicy);
    if (_filterState) {
        _filterState->block_trackers.store(blockTrackers, std::memory_order_relaxed);
        _filterState->cookie_policy.store(cookiePolicy, std::memory_order_relaxed);
    }
}

- (void)setLiteResourceBlocking:(BOOL)enabled {
    _liteResourceBlocking.store(enabled);
    if (_filterState) {
        _filterState->lite_blocking.store(enabled, std::memory_order_relaxed);
    }
}

- (void)setInspectableDebugging:(BOOL)enabled {
    _inspectableDebugging.store(enabled);
}

#pragma mark - In-Process CDP Engine

- (void)sendCDPMethodDirectOnUI:(NSString *)method
                         params:(NSDictionary *)params
                     completion:(nullable void (^)(BOOL success, NSString * _Nullable resultJSON))completion {
    if (_isTornDown || _didClose || !_browser) {
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(NO, nil); });
        }
        return;
    }

    int msgID = _nextCDPMessageID.fetch_add(1);
    if (completion) {
        _cdpCallbacks[@(msgID)] = [completion copy];
    }

    CefRefPtr<CefDictionaryValue> cefParams = params ? DictionaryFromJSONObject(params) : nullptr;
    int sentID = _browser->GetHost()->ExecuteDevToolsMethod(
        msgID,
        method.UTF8String,
        cefParams
    );
    if (sentID == 0) {
        [_cdpCallbacks removeObjectForKey:@(msgID)];
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(NO, nil); });
        }
        return;
    }
    if (sentID != msgID && completion) {
        id cb = _cdpCallbacks[@(msgID)];
        if (cb) {
            [_cdpCallbacks removeObjectForKey:@(msgID)];
            _cdpCallbacks[@(sentID)] = cb;
        }
    }
}

- (void)sendCDPMethod:(NSString *)method
               params:(NSDictionary *)params
           completion:(nullable void (^)(BOOL success, NSString * _Nullable resultJSON))completion {
    __weak VellumCEFBrowser *weakSelf = self;
    RunOnCEFUI(^{
        VellumCEFBrowser *strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_isTornDown || strongSelf->_didClose) {
            if (completion) {
                dispatch_async(dispatch_get_main_queue(), ^{ completion(NO, nil); });
            }
            return;
        }
        if (!strongSelf->_browser) {
            [strongSelf->_pendingAfterCreatedBlocks addObject:^{
                [weakSelf sendCDPMethod:method params:params completion:completion];
            }];
            return;
        }

        [strongSelf ensureCDPAttachedOnUI];
        [strongSelf sendCDPMethodDirectOnUI:method params:params completion:completion];
    });
}

- (void)handleDevToolsMethodResult:(int)messageID success:(BOOL)success resultJSON:(NSString *)resultJSON {
    void (^callback)(BOOL, NSString *) = _cdpCallbacks[@(messageID)];
    if (callback) {
        [_cdpCallbacks removeObjectForKey:@(messageID)];
        dispatch_async(dispatch_get_main_queue(), ^{
            callback(success, resultJSON);
        });
    }
}

- (void)handleDevToolsEvent:(NSString *)method paramsJSON:(NSString *)paramsJSON {
    // Fast-path filter BEFORE JSON deserialization to avoid decoding noisy console/lifecycle events
    BOOL isBinding = [method isEqualToString:@"Runtime.bindingCalled"];
    BOOL isFrameNav = !isBinding && [method isEqualToString:@"Page.frameNavigated"];
    BOOL isDomReady = !isBinding && !isFrameNav && [method isEqualToString:@"Page.domContentEventFired"];
    if (!isBinding && !isFrameNav && !isDomReady) {
        return;
    }

    if (isDomReady) {
        [self injectIsolatedDocumentEndScripts];
        return;
    }

    NSDictionary *params = nil;
    if (paramsJSON.length > 0) {
        NSData *data = [paramsJSON dataUsingEncoding:NSUTF8StringEncoding];
        id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if ([parsed isKindOfClass:[NSDictionary class]]) {
            params = parsed;
        }
    }

    if (isBinding) {
        NSString *bindingName = params[@"name"];
        NSString *payloadStr = params[@"payload"];
        if ([bindingName isEqualToString:@"__vellumNativePost"] && payloadStr.length > 0) {
            NSData *data = [payloadStr dataUsingEncoding:NSUTF8StringEncoding];
            id envelope = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([envelope isKindOfClass:[NSDictionary class]]) {
                NSString *channel = envelope[@"name"];
                id body = envelope[@"body"];
                if (channel.length > 0) {
                    id<VellumCEFBrowserDelegate> delegate = self.delegate;
                    if ([delegate respondsToSelector:@selector(cefBrowser:didReceiveScriptMessageName:body:)]) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [delegate cefBrowser:self didReceiveScriptMessageName:channel body:body];
                        });
                    }
                }
            }
        }
        return;
    }

    if (isFrameNav) {
        NSDictionary *frame = params[@"frame"];
        if ([frame isKindOfClass:[NSDictionary class]] && frame[@"parentId"] == nil) {
            NSString *frameId = frame[@"id"];
            if ([frameId isKindOfClass:[NSString class]] && frameId.length > 0) {
                _mainFrameID = frameId;
                [_isolatedWorldContextIDs removeAllObjects];
            }
        }
        return;
    }
}

- (void)refreshMainFrameIDWithCompletion:(nullable void (^)(NSString * _Nullable frameID))completion {
    __weak VellumCEFBrowser *weakSelf = self;
    [self sendCDPMethod:@"Page.getFrameTree" params:@{} completion:^(BOOL success, NSString *resultJSON) {
        VellumCEFBrowser *strongSelf = weakSelf;
        if (!strongSelf) return;
        NSString *foundID = nil;
        if (success && resultJSON.length > 0) {
            NSDictionary *dict = [NSJSONSerialization JSONObjectWithData:[resultJSON dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
            foundID = dict[@"frameTree"][@"frame"][@"id"];
            if ([foundID isKindOfClass:[NSString class]] && foundID.length > 0) {
                strongSelf->_mainFrameID = foundID;
            }
        }
        if (completion) {
            completion(strongSelf->_mainFrameID);
        }
    }];
}

- (void)syncDocumentStartScriptsToCDP {
    if ([self hasIsolatedWorldScripts]) {
        [self ensureIsolatedWorldDomainsEnabledOnUI];
    }
    NSArray<NSString *> *oldIDs = [_registeredDocStartScriptIDs copy];
    [_registeredDocStartScriptIDs removeAllObjects];
    for (NSString *identifier in oldIDs) {
        [self sendCDPMethod:@"Page.removeScriptToEvaluateOnNewDocument"
                     params:@{@"identifier": identifier}
                 completion:nil];
    }

    for (VellumCEFUserScript *script in _userScripts) {
        // Main-world doc-start scripts are handled natively by VellumCEFHelperMain
        if (!script.atDocumentStart || script.worldName.length == 0 || script.source.length == 0) continue;
        NSMutableDictionary *params = [NSMutableDictionary dictionary];
        params[@"source"] = script.source;
        params[@"worldName"] = script.worldName;
        __weak VellumCEFBrowser *weakSelf = self;
        [self sendCDPMethod:@"Page.addScriptToEvaluateOnNewDocument"
                     params:params
                 completion:^(BOOL success, NSString *resultJSON) {
            VellumCEFBrowser *strongSelf = weakSelf;
            if (!strongSelf || !success || resultJSON.length == 0) return;
            NSDictionary *dict = [NSJSONSerialization JSONObjectWithData:[resultJSON dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
            NSString *ident = dict[@"identifier"];
            if ([ident isKindOfClass:[NSString class]] && ident.length > 0) {
                [strongSelf->_registeredDocStartScriptIDs addObject:ident];
            }
        }];
    }
}

- (void)injectIsolatedDocumentEndScripts {
    for (VellumCEFUserScript *script in _userScripts) {
        if (script.atDocumentStart || script.worldName.length == 0 || script.source.length == 0) continue;
        [self evaluateJavaScript:script.source inWorld:script.worldName completion:nil];
    }
}

- (void)applyCurrentEmulationToCDP {
    if (_userAgent.length > 0) {
        NSMutableDictionary *params = [NSMutableDictionary dictionary];
        params[@"userAgent"] = _userAgent;
        // navigator.platform on macOS Chromium is "MacIntel" (userAgentMetadata.platform is "macOS").
        params[@"platform"] = @"MacIntel";
        NSString *normalizedLang = NormalizeAcceptLanguageForChromium(_acceptLanguage);
        if (normalizedLang.length > 0) {
            params[@"acceptLanguage"] = normalizedLang;
        }
        if (_clientHintsJSON.length > 0) {
            id metadata = [NSJSONSerialization JSONObjectWithData:[_clientHintsJSON dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
            if ([metadata isKindOfClass:[NSDictionary class]]) {
                params[@"userAgentMetadata"] = metadata;
            }
        }
        [self sendCDPMethod:@"Emulation.setUserAgentOverride" params:params completion:nil];
    }

    if (_timezone.length > 0) {
        _hasAppliedTimezoneOverride = YES;
        [self sendCDPMethod:@"Emulation.setTimezoneOverride"
                     params:@{@"timezoneId": _timezone}
                 completion:nil];
    } else if (_hasAppliedTimezoneOverride) {
        _hasAppliedTimezoneOverride = NO;
        [self sendCDPMethod:@"Emulation.setTimezoneOverride"
                     params:@{@"timezoneId": @""}
                 completion:nil];
    }
}

- (void)resolveExecutionContextForWorld:(NSString *)worldName
                             completion:(void (^)(NSNumber * _Nullable contextID))completion {
    if (worldName.length == 0) {
        completion(nil);
        return;
    }
    NSNumber *cached = _isolatedWorldContextIDs[worldName];
    if (cached != nil) {
        completion(cached);
        return;
    }

    __weak VellumCEFBrowser *weakSelf = self;
    void (^createWithFrameID)(NSString *) = ^(NSString *frameID) {
        VellumCEFBrowser *strongSelf = weakSelf;
        if (!strongSelf || frameID.length == 0) {
            completion(nil);
            return;
        }
        [strongSelf sendCDPMethod:@"Page.createIsolatedWorld"
                           params:@{
                               @"frameId": frameID,
                               @"worldName": worldName,
                               @"grantUniveralAccess": @YES
                           }
                       completion:^(BOOL success, NSString *resultJSON) {
            VellumCEFBrowser *s2 = weakSelf;
            if (!s2 || !success || resultJSON.length == 0) {
                completion(nil);
                return;
            }
            NSDictionary *dict = [NSJSONSerialization JSONObjectWithData:[resultJSON dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
            NSNumber *ctxID = dict[@"executionContextId"];
            if ([ctxID isKindOfClass:[NSNumber class]]) {
                s2->_isolatedWorldContextIDs[worldName] = ctxID;
                completion(ctxID);
            } else {
                completion(nil);
            }
        }];
    };

    if (_mainFrameID.length > 0) {
        createWithFrameID(_mainFrameID);
    } else {
        [self refreshMainFrameIDWithCompletion:^(NSString *frameID) {
            createWithFrameID(frameID);
        }];
    }
}

- (void)evaluateJavaScript:(NSString *)script
                   inWorld:(NSString *)worldName
                completion:(void (^)(id _Nullable result, NSError * _Nullable error))completion {
    if (script.length == 0) {
        if (completion) completion(nil, nil);
        return;
    }

    // Fast path: fire-and-forget main-world JS executes directly via CefFrame without attaching CDP
    if (worldName.length == 0 && completion == nil) {
        NSString *copied = [script copy];
        __weak VellumCEFBrowser *weakSelf = self;
        RunOnCEFUI(^{
            VellumCEFBrowser *strongSelf = weakSelf;
            if (!strongSelf || strongSelf->_isTornDown || strongSelf->_didClose) return;
            if (!strongSelf->_browser) {
                [strongSelf->_pendingAfterCreatedBlocks addObject:^{
                    [weakSelf evaluateJavaScript:copied inWorld:nil completion:nil];
                }];
                return;
            }
            CefRefPtr<CefFrame> mainFrame = strongSelf->_browser->GetMainFrame();
            if (mainFrame && mainFrame->IsValid()) {
                mainFrame->ExecuteJavaScript(copied.UTF8String, "", 0);
            }
        });
        return;
    }

    __weak VellumCEFBrowser *weakSelf = self;
    [self resolveExecutionContextForWorld:worldName completion:^(NSNumber *contextID) {
        VellumCEFBrowser *strongSelf = weakSelf;
        if (!strongSelf) {
            if (completion) completion(nil, nil);
            return;
        }
        // Never fall back to the untrusted page main world when an isolated world was explicitly requested.
        if (worldName.length > 0 && contextID == nil) {
            if (completion) {
                NSError *err = [NSError errorWithDomain:VellumCEFErrorDomain
                                                   code:-3
                                               userInfo:@{NSLocalizedDescriptionKey: @"Failed to resolve isolated execution context."}];
                completion(nil, err);
            }
            return;
        }
        NSMutableDictionary *params = [@{
            @"expression": script,
            @"returnByValue": @YES,
            @"awaitPromise": @YES,
            @"userGesture": @YES
        } mutableCopy];
        if (contextID != nil) {
            params[@"contextId"] = contextID;
        }
        [strongSelf sendCDPMethod:@"Runtime.evaluate"
                           params:params
                       completion:^(BOOL success, NSString *resultJSON) {
            if (!completion) return;
            if (!success || resultJSON.length == 0) {
                NSError *err = [NSError errorWithDomain:VellumCEFErrorDomain
                                                   code:-1
                                               userInfo:@{NSLocalizedDescriptionKey: @"JavaScript evaluation failed."}];
                completion(nil, err);
                return;
            }
            NSDictionary *dict = [NSJSONSerialization JSONObjectWithData:[resultJSON dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
            NSDictionary *exception = dict[@"exceptionDetails"];
            if ([exception isKindOfClass:[NSDictionary class]]) {
                NSString *desc = exception[@"exception"][@"description"]
                    ?: exception[@"text"]
                    ?: @"JavaScript exception";
                NSError *err = [NSError errorWithDomain:VellumCEFErrorDomain
                                                   code:-2
                                               userInfo:@{NSLocalizedDescriptionKey: desc}];
                completion(nil, err);
                return;
            }
            NSDictionary *remoteObj = dict[@"result"];
            id value = remoteObj[@"value"];
            if (value == [NSNull null]) {
                value = nil;
            }
            completion(value, nil);
        }];
    }];
}

- (void)callAsyncJavaScript:(NSString *)functionBody
              argumentsJSON:(NSString *)argumentsJSON
                    inWorld:(NSString *)worldName
                 completion:(void (^)(id _Nullable result, NSError * _Nullable error))completion {
    NSMutableArray<NSString *> *paramNames = [NSMutableArray array];
    NSMutableArray<NSString *> *paramValues = [NSMutableArray array];

    if (argumentsJSON.length > 0) {
        id parsed = [NSJSONSerialization JSONObjectWithData:[argumentsJSON dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        if ([parsed isKindOfClass:[NSDictionary class]]) {
            NSDictionary *dict = (NSDictionary *)parsed;
            for (NSString *key in dict) {
                if (![key isKindOfClass:[NSString class]]) continue;
                id val = dict[key];
                NSData *valData = [NSJSONSerialization dataWithJSONObject:@[val] options:0 error:nil];
                if (valData) {
                    NSString *arrStr = [[NSString alloc] initWithData:valData encoding:NSUTF8StringEncoding];
                    if (arrStr.length >= 2) {
                        NSString *literal = [arrStr substringWithRange:NSMakeRange(1, arrStr.length - 2)];
                        [paramNames addObject:key];
                        [paramValues addObject:literal];
                    }
                }
            }
        }
    }

    NSString *wrapped = [NSString stringWithFormat:@"(async function(%@) {\n%@\n})(%@);",
                         [paramNames componentsJoinedByString:@", "],
                         functionBody,
                         [paramValues componentsJoinedByString:@", "]];
    [self evaluateJavaScript:wrapped inWorld:worldName completion:completion];
}

- (void)captureScreenshotWithRect:(CGRect)rect
                          hasClip:(BOOL)hasClip
                            scale:(CGFloat)scale
                       completion:(void (^)(NSImage * _Nullable image, NSError * _Nullable error))completion {
    NSMutableDictionary *params = [@{@"format": @"png"} mutableCopy];
    if (hasClip && rect.size.width > 0 && rect.size.height > 0) {
        params[@"clip"] = @{
            @"x": @(rect.origin.x),
            @"y": @(rect.origin.y),
            @"width": @(rect.size.width),
            @"height": @(rect.size.height),
            @"scale": @(scale > 0 ? scale : 1.0)
        };
    }

    [self sendCDPMethod:@"Page.captureScreenshot" params:params completion:^(BOOL success, NSString *resultJSON) {
        if (!success || resultJSON.length == 0) {
            completion(nil, [NSError errorWithDomain:VellumCEFErrorDomain
                                                code:-3
                                            userInfo:@{NSLocalizedDescriptionKey: @"Screenshot capture failed."}]);
            return;
        }
        NSDictionary *dict = [NSJSONSerialization JSONObjectWithData:[resultJSON dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        NSString *b64 = dict[@"data"];
        if (![b64 isKindOfClass:[NSString class]] || b64.length == 0) {
            completion(nil, nil);
            return;
        }
        NSData *pngData = [[NSData alloc] initWithBase64EncodedString:b64 options:0];
        NSImage *img = pngData ? [[NSImage alloc] initWithData:pngData] : nil;
        completion(img, nil);
    }];
}

- (void)setOffscreenViewportSize:(CGSize)size {
    if (size.width <= 0 || size.height <= 0) return;
    [self sendCDPMethod:@"Emulation.setDeviceMetricsOverride"
                 params:@{
                     @"width": @(static_cast<int>(size.width)),
                     @"height": @(static_cast<int>(size.height)),
                     @"deviceScaleFactor": @(2.0),
                     @"mobile": @NO
                 }
             completion:nil];
}

- (void)clearOffscreenViewport {
    [self sendCDPMethod:@"Emulation.clearDeviceMetricsOverride" params:@{} completion:nil];
}

#pragma mark - Download Tracking

- (NSString *)consumePreferredFilenameForURL:(NSString *)urlString {
    @synchronized (_pendingDownloadFilenames) {
        NSString *name = _pendingDownloadFilenames[urlString];
        if (name) {
            [_pendingDownloadFilenames removeObjectForKey:urlString];
        }
        return name;
    }
}

- (void)registerDownloadHandle:(VellumCEFDownloadHandle *)handle forID:(uint32_t)downloadID {
    @synchronized (_activeDownloads) {
        _activeDownloads[@(downloadID)] = handle;
    }
}

- (VellumCEFDownloadHandle *)downloadHandleForID:(uint32_t)downloadID {
    @synchronized (_activeDownloads) {
        return _activeDownloads[@(downloadID)];
    }
}

- (void)removeDownloadHandleForID:(uint32_t)downloadID {
    @synchronized (_activeDownloads) {
        [_activeDownloads removeObjectForKey:@(downloadID)];
    }
}

#pragma mark - Teardown

- (void)teardown {
    if (_isTornDown) return;
    _isTornDown = YES;
    self.delegate = nil;

    NSArray<dispatch_block_t> *queued = [_pendingAfterCreatedBlocks copy];
    [_pendingAfterCreatedBlocks removeAllObjects];
    for (dispatch_block_t block in queued) {
        block();
    }
    [self failPendingCDPCallbacks];

    CefRefPtr<CefBrowser> browser = _browser;
    CefRefPtr<VellumCEFClient> client = _client;
    _devToolsRegistration = nullptr;
    _browser = nullptr;

    VellumCEFContainerView *containerView = _containerView;
    containerView.ownerBrowser = nil;

    if (client) {
        client->markTornDown();
    }

    if (browser) {
        // Keep the parent NSView alive in the hidden offscreen host until OnBeforeClose completes.
        if (client) {
            client->moveContainerToOffscreenIfNeeded();
        }
        RunOnCEFUI(^{
            browser->GetHost()->CloseBrowser(true);
        });
    } else if (client && client->isBrowserCreateIssued()) {
        // CreateBrowser is already in flight; OnAfterCreated will close it and OnBeforeClose will detach.
        client->moveContainerToOffscreenIfNeeded();
    } else if (client) {
        // CreateBrowser was never issued (e.g. rejected popup); detach immediately.
        client->releaseContainerView();
    }
}

- (void)dealloc {
    if (!_isTornDown) {
        [self teardown];
    }
}

@end
