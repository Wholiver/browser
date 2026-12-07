#import "VellumApplication.h"
#import "VellumCEFRuntime.h"

#import <objc/runtime.h>

#include "include/cef_application_mac.h"

static BOOL gVellumHandlingSendEvent = NO;

// SwiftUI's @main App instantiates SwiftUI.AppKitApplication (a subclass of NSApplication),
// bypassing Info.plist NSPrincipalClass. Conforming NSApplication directly to CefAppProtocol
// guarantees [NSApp isHandlingSendEvent] / [NSApp setHandlingSendEvent:] and sendEvent: scoping
// work reliably under both SwiftUI and AppKit entry points.
@interface NSApplication (VellumCefAppProtocol) <CefAppProtocol>
@end

@implementation NSApplication (VellumCefAppProtocol)

+ (void)load {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Method original = class_getInstanceMethod(self, @selector(sendEvent:));
        Method swizzled = class_getInstanceMethod(self, @selector(vellum_cef_sendEvent:));
        if (original && swizzled) {
            method_exchangeImplementations(original, swizzled);
        }
    });
}

- (BOOL)isHandlingSendEvent {
    return gVellumHandlingSendEvent;
}

- (void)setHandlingSendEvent:(BOOL)handlingSendEvent {
    gVellumHandlingSendEvent = handlingSendEvent;
}

- (void)vellum_cef_sendEvent:(NSEvent *)event {
    CefScopedSendingEvent sendingEventScoper;
    [self vellum_cef_sendEvent:event];
}

@end

@implementation VellumApplication
@end
