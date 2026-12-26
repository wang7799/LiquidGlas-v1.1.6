//
//  LGGlassMetalMaterial.h
//  LiquidGlas — route B glass material (real Metal refraction).
//
//  Drop-in replacement for LGGlassMaterial with the SAME contract, but instead
//  of a fake tinted overlay it renders actual backdrop refraction via Metal
//  (LGGlassRefraction.msl): SDF rounded-rect + normal-displacement sampling +
//  blur + edge highlight/darkRing + tint — the LiquidGlass27 algorithm.
//
//  How it works:
//    1. Inserts a private CAMetalLayer-backed overlay at subview index 0
//       (behind the target's content, same slot LGGlassMaterial uses).
//    2. Captures the backdrop (the target's window, or an explicit sourceView)
//       into an MTLTexture.
//    3. Renders the refraction shader into the CAMetalLayer and presents it.
//
//  Values are read from com.wang7799.liquidglas (enableLiquidGlass,
//  glassOpacity, glassBlur, glossLevel, cornerRadius, colorTint) — identical
//  keys/scaling to LGGlassMaterial, so one preference pane drives both.
//
//  Fallback: if Metal or the shader library is unavailable, `metalAvailable`
//  is NO and applyToView: is a no-op — the caller (BGRenderServer) should then
//  use LGGlassMaterial instead.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface LGGlassMetalMaterial : NSObject

+ (instancetype)sharedMaterial;

/// Re-read all values from com.wang7799.liquidglas. Call after prefs change.
- (void)reloadFromPreferences;

/// Apply the Metal refraction overlay to `view`. No-op (and clears any old
/// overlay) when disabled or when Metal is unavailable. The overlay sits behind
/// the view's content and does not intercept touches.
/// Returns YES if a Metal overlay was applied, NO if it fell back / skipped.
- (BOOL)applyToView:(UIView *)view;

/// Remove any previously applied Metal glass overlay from `view`.
- (void)removeFromView:(UIView *)view;

/// Current enabled state (for callers that want to skip work entirely).
@property (nonatomic, readonly) BOOL enabled;

/// YES when a Metal device + compiled shader library are available. When NO,
/// applyToView: will not render and the caller should fall back.
@property (nonatomic, readonly) BOOL metalAvailable;

/// Optional explicit backdrop source. When nil (default), the target view's
/// window is captured as the refraction source. Set this to refract a specific
/// view (e.g. a wallpaper/snapshot view) instead of the whole window.
@property (nonatomic, weak, nullable) UIView *sourceView;

@end

NS_ASSUME_NONNULL_END