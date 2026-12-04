#import "TerminalRenderer.h"

// Use the Objective-C WebKit entry point available since iOS 14. The Swift
// Result-based overload can introduce a required Swift overlay absent at launch.
void WSRenderChunk(WKWebView *view, NSString *base64, void (^failed)(void)) {
    [view callAsyncJavaScript:@"window.receive(chunk)"
                    arguments:@{@"chunk": base64}
                      inFrame:nil
               inContentWorld:WKContentWorld.pageWorld
            completionHandler:^(id result, NSError *error) {
                if (error) failed();
            }];
}

void WSApplyTerminalPalette(WKWebView *view, NSDictionary<NSString *, NSString *> *colors) {
    [view callAsyncJavaScript:@"window.applyTerminalPalette(colors)"
                    arguments:@{@"colors": colors}
                      inFrame:nil
               inContentWorld:WKContentWorld.pageWorld
            completionHandler:nil];
}
