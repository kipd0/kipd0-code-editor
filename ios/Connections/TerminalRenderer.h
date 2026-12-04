#import <WebKit/WebKit.h>

void WSRenderChunk(WKWebView * _Nonnull view, NSString * _Nonnull base64,
                   void (^ _Nonnull failed)(void));

void WSApplyTerminalPalette(WKWebView * _Nonnull view,
                            NSDictionary<NSString *, NSString *> * _Nonnull colors);
