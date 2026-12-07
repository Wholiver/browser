#pragma once

#import "VellumCEFContext.h"
#include "include/cef_request_context.h"

@interface VellumCEFContext (Internal)
- (CefRefPtr<CefRequestContext>)cefRequestContext;
@end
