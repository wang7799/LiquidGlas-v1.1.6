//
//  LGGlassMaterial.h
//  LiquidGlas — route A glass material (public-API glassmorphism).
//
//  Applies a tinted body + specular highlight + rounded corners + thin border
//  to a target view. Idempotent: re-applying replaces the previous overlay.
//  All overlay state is identified by a private subclass so it can be found
//  and removed without touching unrelated layers or content.
//
//  Values are read from the preference domain com.wang7799.liquidglas
//  (keys defined in tweak.json: enableLiquidGlass, glassOpacity, glassBlur,
//  glossLevel, cornerRadius, colorTint).
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface LGGlassMaterial : NSObject

+ (instancetype)sharedMaterial;

/// Re-read all values from com.wang7799.liquidglas. Call after prefs change.
- (void)reloadFromPreferences;

/// Apply the glass overlay to `view`. No-op (and clears any old overlay) when
/// the effect is disabled. The overlay sits behind the view's content and does
/// not intercept touches.
- (void)applyToView:(UIView *)view;

/// Remove any previously applied glass overlay from `view`.
- (void)removeFromView:(UIView *)view;

/// Current enabled state (for callers that want to skip work entirely).
@property (nonatomic, readonly) BOOL enabled;

@end

NS_ASSUME_NONNULL_END