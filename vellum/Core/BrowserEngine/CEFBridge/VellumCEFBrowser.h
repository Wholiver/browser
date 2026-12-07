#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import "VellumCEFContext.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const VellumCEFErrorDomain;

typedef NS_ENUM(NSInteger, VellumCEFNavigationDisposition) {
    VellumCEFNavigationDispositionAllow = 0,
    VellumCEFNavigationDispositionCancel = 1,
    VellumCEFNavigationDispositionOpenInNewTab = 2,
};

@interface VellumCEFUserScript : NSObject
@property (nonatomic, copy, nullable) NSString *name;
@property (nonatomic, copy) NSString *source;
@property (nonatomic, assign) BOOL atDocumentStart;
@property (nonatomic, assign) BOOL forMainFrameOnly;
@property (nonatomic, copy, nullable) NSString *worldName;

- (instancetype)initWithName:(nullable NSString *)name
                      source:(NSString *)source
             atDocumentStart:(BOOL)atDocumentStart
            forMainFrameOnly:(BOOL)forMainFrameOnly
                   worldName:(nullable NSString *)worldName;
@end

@interface VellumCEFDownloadHandle : NSObject
@property (nonatomic, readonly) uint32_t downloadID;
@property (nonatomic, copy) NSURL *originalURL;
@property (nonatomic, copy) NSString *suggestedFilename;
@property (nonatomic, copy, nullable) NSString *preferredFilename;
@property (nonatomic, copy, nullable) NSString *mimeType;
@property (nonatomic, readonly) int64_t expectedSize;
@property (nonatomic, readonly) NSProgress *progress;

@property (nonatomic, copy, nullable) void (^onDestinationRequest)(NSString *suggestedFilename, int64_t expectedSize, NSString * _Nullable mimeType, void (^completion)(NSURL * _Nullable destinationURL));
@property (nonatomic, copy, nullable) void (^onRedirect)(NSURL *newURL);
@property (nonatomic, copy, nullable) void (^onFinish)(void);
@property (nonatomic, copy, nullable) void (^onFail)(NSError *error);

- (void)cancel;
- (void)clearHandlers;
@end

@class VellumCEFBrowser;

@protocol VellumCEFBrowserDelegate <NSObject>
@optional
- (VellumCEFNavigationDisposition)cefBrowser:(VellumCEFBrowser *)browser
                     decidePolicyForURLString:(NSString *)urlString
                                modifierFlags:(NSEventModifierFlags)modifierFlags;
- (void)cefBrowser:(VellumCEFBrowser *)browser didRequestOpenInNewTab:(NSURL *)url;
- (BOOL)cefBrowser:(VellumCEFBrowser *)browser
 didCreatePopupBrowser:(VellumCEFBrowser *)popupBrowser
            forURL:(nullable NSURL *)url;
- (void)cefBrowser:(VellumCEFBrowser *)browser
didUpdateLoadingState:(BOOL)isLoading
         canGoBack:(BOOL)canGoBack
      canGoForward:(BOOL)canGoForward;
- (void)cefBrowser:(VellumCEFBrowser *)browser didStartLoadURL:(nullable NSURL *)url;
- (void)cefBrowser:(VellumCEFBrowser *)browser didCommitURL:(nullable NSURL *)url;
- (void)cefBrowser:(VellumCEFBrowser *)browser didFinishLoadURL:(nullable NSURL *)url statusCode:(NSInteger)statusCode;
- (void)cefBrowser:(VellumCEFBrowser *)browser didFailLoadWithError:(NSError *)error failingURL:(nullable NSURL *)failingURL;
- (void)cefBrowser:(VellumCEFBrowser *)browser didUpdateTitle:(NSString *)title;
- (void)cefBrowser:(VellumCEFBrowser *)browser didUpdateProgress:(double)progress;
- (void)cefBrowser:(VellumCEFBrowser *)browser didReceiveDOMReadyForURL:(nullable NSURL *)url;
- (void)cefBrowser:(VellumCEFBrowser *)browser didReceiveScriptMessageName:(NSString *)name body:(nullable id)body;
- (void)cefBrowser:(VellumCEFBrowser *)browser didReceiveScriptMessageName:(NSString *)name body:(nullable id)body frameID:(nullable NSString *)frameID;
- (void)cefBrowser:(VellumCEFBrowser *)browser didReceiveScriptMessageName:(NSString *)name body:(nullable id)body frameID:(nullable NSString *)frameID frameURL:(nullable NSURL *)frameURL;
- (void)cefBrowser:(VellumCEFBrowser *)browser
didUpdateFindResultCount:(NSInteger)count
activeMatchOrdinal:(NSInteger)activeMatchOrdinal
       finalUpdate:(BOOL)finalUpdate;
- (void)cefBrowser:(VellumCEFBrowser *)browser
requestMediaPermissionForOrigin:(nullable NSURL *)origin
         completion:(void (^)(BOOL granted))completion;
- (void)cefBrowser:(VellumCEFBrowser *)browser
runOpenPanelAllowsDirectories:(BOOL)allowsDirectories
      allowsMultipleSelection:(BOOL)allowsMultipleSelection
                   completion:(void (^)(NSArray<NSURL *> * _Nullable urls))completion;
- (void)cefBrowser:(VellumCEFBrowser *)browser runJavaScriptAlert:(NSString *)message completion:(void (^)(void))completion;
- (void)cefBrowser:(VellumCEFBrowser *)browser runJavaScriptConfirm:(NSString *)message completion:(void (^)(BOOL confirmed))completion;
- (void)cefBrowser:(VellumCEFBrowser *)browser
runJavaScriptPrompt:(NSString *)prompt
        defaultText:(nullable NSString *)defaultText
         completion:(void (^)(NSString * _Nullable result))completion;
- (void)cefBrowser:(VellumCEFBrowser *)browser
requestHTTPAuthForHost:(NSString *)host
                  port:(NSInteger)port
                 realm:(nullable NSString *)realm
   previousFailureCount:(NSInteger)previousFailureCount
            completion:(void (^)(NSString * _Nullable username, NSString * _Nullable password))completion;
- (void)cefBrowser:(VellumCEFBrowser *)browser didStartDownload:(VellumCEFDownloadHandle *)download;
- (void)cefBrowser:(VellumCEFBrowser *)browser didStartDownload:(VellumCEFDownloadHandle *)download isDownloadNavigation:(BOOL)isDownloadNavigation;
- (void)cefBrowserDidRequestClose:(VellumCEFBrowser *)browser;
- (void)cefBrowserDidRequestActivate:(VellumCEFBrowser *)browser;
@end

@interface VellumCEFBrowser : NSObject

@property (nonatomic, weak, nullable) id<VellumCEFBrowserDelegate> delegate;
@property (nonatomic, readonly) NSView *contentView;
@property (nonatomic, readonly, nullable) NSURL *currentURL;
@property (nonatomic, readonly, copy, nullable) NSString *title;
@property (nonatomic, readonly) BOOL canGoBack;
@property (nonatomic, readonly) BOOL canGoForward;
@property (nonatomic, readonly) BOOL isLoading;
@property (nonatomic, readonly) double estimatedProgress;
@property (nonatomic, readonly) CGFloat pageZoom;
@property (nonatomic, readonly, copy, nullable) NSString *customUserAgent;

- (instancetype)initWithContext:(VellumCEFContext *)context
                    userScripts:(NSArray<VellumCEFUserScript *> *)userScripts
                      userAgent:(nullable NSString *)userAgent
                clientHintsJSON:(nullable NSString *)clientHintsJSON
                 acceptLanguage:(nullable NSString *)acceptLanguage
                       timezone:(nullable NSString *)timezone
                  blockTrackers:(BOOL)blockTrackers
                   cookiePolicy:(VellumCEFCookiePolicy)cookiePolicy
           inspectableDebugging:(BOOL)inspectableDebugging;

- (instancetype)initWithContext:(VellumCEFContext *)context
                    userScripts:(NSArray<VellumCEFUserScript *> *)userScripts
                      userAgent:(nullable NSString *)userAgent
                clientHintsJSON:(nullable NSString *)clientHintsJSON
                 acceptLanguage:(nullable NSString *)acceptLanguage
                       timezone:(nullable NSString *)timezone
                  blockTrackers:(BOOL)blockTrackers
                   cookiePolicy:(VellumCEFCookiePolicy)cookiePolicy
           inspectableDebugging:(BOOL)inspectableDebugging
                     initialURL:(nullable NSURL *)initialURL;

/// Creates an unattached browser shell intended to adopt a CEF popup (`OnBeforePopup`).
- (instancetype)initForPopupWithContext:(VellumCEFContext *)context
                            userScripts:(NSArray<VellumCEFUserScript *> *)userScripts
                              userAgent:(nullable NSString *)userAgent
                        clientHintsJSON:(nullable NSString *)clientHintsJSON
                         acceptLanguage:(nullable NSString *)acceptLanguage
                               timezone:(nullable NSString *)timezone
                          blockTrackers:(BOOL)blockTrackers
                           cookiePolicy:(VellumCEFCookiePolicy)cookiePolicy
                   inspectableDebugging:(BOOL)inspectableDebugging;

- (void)loadURL:(NSURL *)url extraHeaders:(nullable NSDictionary<NSString *, NSString *> *)headers;
- (void)reload;
- (void)goBack;
- (void)goForward;
- (void)stopLoading;

- (void)updateUserScripts:(NSArray<VellumCEFUserScript *> *)userScripts
    NS_SWIFT_NAME(updateUserScripts(_:));
- (void)updateEmulationUserAgent:(nullable NSString *)userAgent
                 clientHintsJSON:(nullable NSString *)clientHintsJSON
                  acceptLanguage:(nullable NSString *)acceptLanguage
                        timezone:(nullable NSString *)timezone;
- (void)updatePrivacyBlockTrackers:(BOOL)blockTrackers cookiePolicy:(VellumCEFCookiePolicy)cookiePolicy;
- (void)setLiteResourceBlocking:(BOOL)enabled;
- (void)setInspectableDebugging:(BOOL)enabled;
- (void)setPageZoom:(CGFloat)zoom;
- (void)setHidden:(BOOL)hidden;
- (void)bypassSSLForHost:(NSString *)host;
- (void)startDownloadURL:(NSURL *)url preferredFilename:(nullable NSString *)preferredFilename;
- (void)openDevTools;
- (void)findText:(NSString *)searchText forward:(BOOL)forward matchCase:(BOOL)matchCase findNext:(BOOL)findNext;
- (void)stopFindingAndClearSelection:(BOOL)clearSelection;
- (void)evaluateJavaScript:(NSString *)script inFrameID:(nullable NSString *)frameID;

- (void)evaluateJavaScript:(NSString *)script
                   inWorld:(nullable NSString *)worldName
                completion:(nullable void (^)(id _Nullable result, NSError * _Nullable error))completion;

- (void)callAsyncJavaScript:(NSString *)functionBody
              argumentsJSON:(nullable NSString *)argumentsJSON
                    inWorld:(nullable NSString *)worldName
                 completion:(void (^)(id _Nullable result, NSError * _Nullable error))completion;

- (void)captureScreenshotWithRect:(CGRect)rect
                         hasClip:(BOOL)hasClip
                           scale:(CGFloat)scale
                      completion:(void (^)(NSImage * _Nullable image, NSError * _Nullable error))completion;

- (void)setOffscreenViewportSize:(CGSize)size;
- (void)clearOffscreenViewport;

- (void)teardown;

@end

NS_ASSUME_NONNULL_END
