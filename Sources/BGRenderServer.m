//
//  BGRenderServer.m
//  LiquidGlas — glass application service (route A).
//
//  v1.x history: this file used to %hook every UIViewController's
//  viewDidLoad and slam a CAGradientLayer onto every view. That broke
//  styles across the whole system (every app's view controllers got an
//  overlay) and produced no real glass — just a flat gradient on top of
//  content. That blanket hook is gone.
//
//  Now: glass is applied only to specific, known surfaces, through
//  LGGlassMaterial (tint + highlight + corners, preference-driven). The
//  Control Center panel is wired in LiquidGlas.m via the
//  UIControlCenterWillPresentNotification. This file exposes the applier
//  so other surfaces can opt in without a global hook.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "LGGlassMaterial.h"

@interface BGRenderServer : NSObject
@end

@implementation BGRenderServer

/// Apply the LiquidGlas glass material to a view. Safe to call repeatedly;
/// the material is idempotent and removes any previous overlay first.
/// Does nothing when the effect is disabled in preferences.
+ (void)applyGlassToView:(UIView *)view {
    if (!view) return;
    [[LGGlassMaterial sharedMaterial] applyToView:view];
}

/// Clear any glass overlay from a view.
+ (void)removeGlassFromView:(UIView *)view {
    if (!view) return;
    [[LGGlassMaterial sharedMaterial] removeFromView:view];
}

/// Reload preferences (call when the user changes settings in the panel).
+ (void)reloadPreferences {
    [[LGGlassMaterial sharedMaterial] reloadFromPreferences];
}

@end