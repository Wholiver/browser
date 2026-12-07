#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, VellumCEFProxyMode) {
    VellumCEFProxyModeSystem = 0,
    VellumCEFProxyModeDirect = 1,
    VellumCEFProxyModeSocks5 = 2,
    VellumCEFProxyModeFailClosed = 3,
};

typedef NS_ENUM(NSInteger, VellumCEFCookiePolicy) {
    VellumCEFCookiePolicyAllowAll = 0,
    VellumCEFCookiePolicyBlockThirdParty = 1,
    VellumCEFCookiePolicyBlockAll = 2,
};

typedef NS_OPTIONS(NSUInteger, VellumCEFClearDataOptions) {
    VellumCEFClearDataCookies = 1 << 0,
    VellumCEFClearDataCache = 1 << 1,
    VellumCEFClearDataAll = (1 << 0) | (1 << 1) | (1 << 2),
};

@interface VellumCEFContext : NSObject

@property (nonatomic, readonly, copy) NSString *identifier;
@property (nonatomic, readonly) BOOL isPrivate;
@property (nonatomic, readonly, copy, nullable) NSString *cachePath;
@property (nonatomic, readonly) VellumCEFCookiePolicy cookiePolicy;

- (instancetype)initWithIdentifier:(NSString *)identifier isPrivate:(BOOL)isPrivate;

- (void)applyProxyMode:(VellumCEFProxyMode)mode
            socks5Port:(NSInteger)port
            completion:(nullable void (^)(void))completion
    NS_SWIFT_NAME(applyProxyMode(_:socks5Port:completion:));

- (void)applyCookiePolicy:(VellumCEFCookiePolicy)policy
               completion:(nullable void (^)(void))completion
    NS_SWIFT_NAME(applyCookiePolicy(_:completion:));

- (void)applyAcceptLanguages:(nullable NSString *)acceptLanguages;

- (void)clearDataTypes:(VellumCEFClearDataOptions)types
               forHost:(nullable NSString *)host
            completion:(nullable void (^)(void))completion;

@end

NS_ASSUME_NONNULL_END
