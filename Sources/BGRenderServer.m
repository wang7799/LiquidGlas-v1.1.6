//
//  BGRenderServer.m
//  LiquidGlas — glass application service.
//
//  v1.x history: this file used to %hook every UIViewController's
//  viewDidLoad and slam a CAGradientLayer onto every view. That broke
//  styles across the whole system and produced no real glass. Gone.
//
//  v1.1.x: glass is applied only to specific, known surfaces. Two routes:
//    - Route B (preferred): LGGlassMetalMaterial — real Metal backdrop
//      refraction (the LiquidGlass27 algorithm: SDF rounded-rect + normal
//      displacement + blur + edge highlight/darkRing + tint).
//    - Route A (fallback):  LGGlassMaterial — public-API glassmorphism
//      (tint + highlight + corners) used when Metal or the shader library
//      is unavailable.
//
//  applyGlassToView: tries route B first and transparently falls back to
//  route A, so callers never need to know which one rendered. The Control
//  Center panel is wired in LiquidGlas.m via UIControlCenterWillPresent.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "LGGlassMaterial.h"
#import "LGGlassMetalMaterial.h"

@interface BGRenderServer : NSObject
@end

@implementation BGRenderServer

/// Apply glass to a view. Tries real Metal refraction first, falls back to
/// glassmorphism. Idempotent; no-op when the effect is disabled in prefs.
+ (void)applyGlassToView:(UIView *)view {
    if (!view) return;

    LGGlassMetalMaterial *metal = [LGGlassMetalMaterial sharedMaterial];
    [metal reloadFromPreferences];
    if ([metal applyToView:view]) {
        return;   // route B rendered
    }

    // Route B unavailable (no Metal device / shader failed) or disabled.
    // Route A also no-ops when disabled, so this is safe either way.
    [[LGGlassMaterial sharedMaterial] applyToView:view];
}

/// Clear any glass overlay (both routes) from a view.
+ (void)removeGlassFromView:(UIView *)view {
    if (!view) return;
    [[LGGlassMetalMaterial sharedMaterial] removeFromView:view];
    [[LGGlassMaterial sharedMaterial] removeFromView:view];
}

/// Reload preferences for both routes (call when settings change).
+ (void)reloadPreferences {
    [[LGGlassMetalMaterial sharedMaterial] reloadFromPreferences];
    [[LGGlassMaterial sharedMaterial] reloadFromPreferences];
}

/// Diagnostic: YES when real Metal refraction is available on this device.
+ (BOOL)isMetalAvailable {
    return [[LGGlassMetalMaterial sharedMaterial] metalAvailable];
}

@end