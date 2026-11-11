import Foundation
import WebKit

/// Builds a page script WebKit runs only on `include` URL patterns (`*://host/path`).
enum FilteredUserScript {
    static func make(source: String, injectionTime: WKUserScriptInjectionTime, forMainFrameOnly: Bool,
                     in world: WKContentWorld, include: [String]) -> WKUserScript {
        ParallaxUserScript(source as NSString, injectionTime.rawValue, forMainFrameOnly, include as NSArray, world)
    }
}

@_silgen_name("ParallaxUserScript")
private func ParallaxUserScript(_ source: NSString, _ time: Int, _ mainFrameOnly: Bool,
                                _ include: NSArray, _ world: WKContentWorld) -> WKUserScript
