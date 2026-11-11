#import <WebKit/WebKit.h>
#import <objc/message.h>

/// Document-start script limited to URL patterns. WebKit skips parsing it on every other frame.
/// The initializer is private; if it is missing, the script is installed for every frame.
WKUserScript *ParallaxUserScript(NSString *source, NSInteger time, BOOL mainOnly, NSArray<NSString *> *include, WKContentWorld *world) {
    WKUserScriptInjectionTime injection = (WKUserScriptInjectionTime)time;
    SEL selector = sel_registerName("_initWithSource:injectionTime:forMainFrameOnly:includeMatchPatternStrings:excludeMatchPatternStrings:associatedURL:contentWorld:");
    if (![WKUserScript instancesRespondToSelector:selector]) {
        return [[WKUserScript alloc] initWithSource:source injectionTime:injection forMainFrameOnly:mainOnly inContentWorld:world];
    }
    id script = [WKUserScript alloc];
    script = ((id (*)(id, SEL, NSString *, NSInteger, BOOL, NSArray *, NSArray *, NSURL *, WKContentWorld *))objc_msgSend)(
        script, selector, source, time, mainOnly, include ?: @[], @[], nil, world);
    if (!script) {
        return [[WKUserScript alloc] initWithSource:source injectionTime:injection forMainFrameOnly:mainOnly inContentWorld:world];
    }
    return script;
}
