//
//  LGGlassMetalMaterial.m
//  LiquidGlas — route B glass material (real Metal refraction).
//

#import "LGGlassMetalMaterial.h"
#import "LGMetalGlass.h"
#import <MetalKit/MetalKit.h>
#import <simd/simd.h>

// Preference domain + keys (identical to LGGlassMaterial).
static NSString *const kLGPrefsDomain   = @"com.wang7799.liquidglas";
static NSString *const kPrefEnable      = @"enableLiquidGlass";

// ============================================================
// Private overlay view: a UIView whose backing layer is a CAMetalLayer.
// Identified by class so it can be found + removed without touching
// unrelated sublayers/content (same strategy as LGGlassMaterial).
// ============================================================
@interface LGGlassMetalOverlayView : UIView
@property (nonatomic, weak) LGGlassMetalMaterial *material;
@property (nonatomic, weak) UIView *targetView;
@end

// Forward declaration so the overlay view can call back into the material to
// trigger a render (didMoveToWindow). The selector must be visible at the call
// site, which sits above LGGlassMetalMaterial's @implementation; the method is
// implemented there. A named category (no separate @implementation needed) is
// the idiomatic single-file "private cross-class callback" declaration.
@interface LGGlassMetalMaterial (LGGlassOverlayPrivate)
- (void)renderOverlay:(LGGlassMetalOverlayView *)overlay forTarget:(UIView *)target;
@end

@implementation LGGlassMetalOverlayView

+ (Class)layerClass { return [CAMetalLayer class]; }

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = NO;
        self.contentMode = UIViewContentModeTopLeft;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        CAMetalLayer *l = (CAMetalLayer *)self.layer;
        l.frame = self.bounds;
        // CAMetalLayer has no scale property: drawableSize is in pixels, so
        // multiply the point size by the view's content scale factor.
        CGFloat s = [UIScreen mainScreen].scale ?: 2.0;
        l.drawableSize = CGSizeMake(frame.size.width * s,
                                    frame.size.height * s);
    }
    return self;
}

- (void)setFrame:(CGRect)frame {
    [super setFrame:frame];
    CAMetalLayer *l = (CAMetalLayer *)self.layer;
    l.frame = frame;
    CGFloat s = self.contentScaleFactor ?: [UIScreen mainScreen].scale ?: 2.0;
    l.drawableSize = CGSizeMake(frame.size.width * s, frame.size.height * s);
}

// Once the overlay is in a window, render the refraction.
- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) {
        // contentScaleFactor is only trustworthy once the view has a screen;
        // resync drawableSize here so the very first render is pixel-exact.
        CAMetalLayer *l = (CAMetalLayer *)self.layer;
        CGFloat s = self.contentScaleFactor ?: [UIScreen mainScreen].scale ?: 2.0;
        l.drawableSize = CGSizeMake(self.bounds.size.width * s,
                                    self.bounds.size.height * s);
    }
    if (self.window && self.targetView && self.material) {
        [self.material renderOverlay:self forTarget:self.targetView];
    }
}

@end

// ============================================================
// LGGlassMetalMaterial
// ============================================================
@interface LGGlassMetalMaterial () {
    LGMetalGlass *_renderer;
    BOOL _metalAvailable;
    BOOL _metalChecked;
}
@property (nonatomic, assign) BOOL enabled;
@end

@implementation LGGlassMetalMaterial

+ (instancetype)sharedMaterial {
    static LGGlassMetalMaterial *shared = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [[LGGlassMetalMaterial alloc] init]; });
    return shared;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _enabled = NO;
        [self reloadFromPreferences];
    }
    return self;
}

- (LGMetalGlass *)renderer {
    if (!_renderer) {
        _renderer = [[LGMetalGlass alloc] initWithDevice:MTLCreateSystemDefaultDevice()];
    }
    return _renderer;
}

- (BOOL)metalAvailable {
    if (!_metalChecked) {
        LGMetalGlass *r = self.renderer;
        // buildPipelineState compiles lgVertex/lgFragment; success == shader usable.
        _metalAvailable = (r.device != nil) && [r buildPipelineState] && (r.pipelineState != nil);
        _metalChecked = YES;
        NSLog(@"[LGGlassMetalMaterial] metalAvailable = %@", _metalAvailable ? @"YES" : @"NO");
    }
    return _metalAvailable;
}

- (void)reloadFromPreferences {
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:kLGPrefsDomain];
    _enabled = [defaults boolForKey:kPrefEnable];
    [self.renderer updateParamsFromPreferences];
}

// ============================================================
// Apply / remove
// ============================================================
- (BOOL)applyToView:(UIView *)view {
    // Idempotent: clear any previous overlay first.
    [self removeFromView:view];

    if (!_enabled) return NO;
    if (![self metalAvailable]) return NO;
    if (!view) return NO;

    LGGlassMetalOverlayView *overlay =
        [[LGGlassMetalOverlayView alloc] initWithFrame:view.bounds];
    overlay.material = self;
    overlay.targetView = view;

    // Point the Metal layer at our renderer's device.
    CAMetalLayer *l = (CAMetalLayer *)overlay.layer;
    l.device = self.renderer.device;
    l.pixelFormat = MTLPixelFormatBGRA8Unorm;

    [view insertSubview:overlay atIndex:0];

    // If bounds aren't laid out yet, didMoveToWindow will render once ready.
    // Otherwise render immediately.
    if (!CGRectIsEmpty(view.bounds) && view.window) {
        [self renderOverlay:overlay forTarget:view];
    }
    return YES;
}

- (void)removeFromView:(UIView *)view {
    if (!view) return;
    NSMutableArray<UIView *> *toRemove = [NSMutableArray array];
    for (UIView *sv in view.subviews) {
        if ([sv isKindOfClass:[LGGlassMetalOverlayView class]]) {
            [toRemove addObject:sv];
        }
    }
    [toRemove makeObjectsPerformSelector:@selector(removeFromSuperview)];
}

// ============================================================
// Render
// ============================================================
- (void)renderOverlay:(LGGlassMetalOverlayView *)overlay forTarget:(UIView *)target {
    if (!overlay || !target || !overlay.window) return;
    if (CGRectGetWidth(target.bounds) <= 0 || CGRectGetHeight(target.bounds) <= 0) return;
    if (![self metalAvailable]) return;

    LGMetalGlass *r = self.renderer;

    // Backdrop source: explicit sourceView, else the window, else the target.
    UIView *source = self.sourceView ?: target.window ?: target;

    CGFloat scale = overlay.contentScaleFactor ?: [UIScreen mainScreen].scale ?: 2.0;

    // Capture the backdrop WITHOUT the panel (or the glass itself) in it.
    // Hiding is a synchronous, offscreen-only change: drawViewHierarchyInRect
    // renders into a bitmap context, and the on-screen commit happens at the end
    // of the run loop — by which point both views are visible again. So there is
    // no visible flicker. If the backdrop lives in a different window than the
    // panel (e.g. Control Center in its own UIWindow), the capture comes back
    // transparent and the panel's own blur simply shows through — a graceful
    // fallback. See INTEGRATION.md for the sourceView escape hatch.
    BOOL targetWasHidden = target.hidden;
    BOOL overlayWasHidden = overlay.hidden;
    target.hidden = YES;
    overlay.hidden = YES;
    id<MTLTexture> tex = [r captureView:source scale:scale];
    target.hidden = targetWasHidden;
    overlay.hidden = overlayWasHidden;

    if (!tex) {
        NSLog(@"[LGGlassMetalMaterial] backdrop capture failed (source=%@)", source);
        return;
    }

    // Refresh params from prefs, then override geometry for this target.
    [r updateParamsFromPreferences];
    LGGlassParams p = r.params;
    p.sourceSize = CGSizeMake(tex.width, tex.height);   // pixels
    p.targetSize = target.bounds.size;                  // points
    p.shapeSize  = target.bounds.size;                  // points
    // facetoSource: map overlay-local [0,1] -> source texture sub-rect.
    p.facetoSource = [self facetoSourceForOverlay:overlay target:target source:source];

    [r renderIntoMetalLayer:(CAMetalLayer *)overlay.layer params:p texture:tex];
}

/// Build the overlay-UV -> source-texture-UV transform (column-major 4x4).
/// When the source is the window (or any ancestor), the target's frame within
/// the source defines the sub-rect to refract; otherwise (custom sourceView)
/// the whole source is stretched across the glass.
- (simd_float4x4)facetoSourceForOverlay:(UIView *)overlay target:(UIView *)target source:(UIView *)source {
    simd_float4x4 m = matrix_identity_float4x4;
    CGFloat sx = 1, sy = 1, tx = 0, ty = 0;

    if (source && source != target && !CGRectIsEmpty(source.bounds)) {
        CGRect frameInSource = [overlay convertRect:overlay.bounds toView:source];
        CGSize srcSize = source.bounds.size;
        if (srcSize.width > 0 && srcSize.height > 0) {
            sx = frameInSource.size.width  / srcSize.width;
            sy = frameInSource.size.height / srcSize.height;
            tx = frameInSource.origin.x    / srcSize.width;
            ty = frameInSource.origin.y    / srcSize.height;
        }
    }
    m.columns[0][0] = (float)sx;
    m.columns[1][1] = (float)sy;
    m.columns[3][0] = (float)tx;
    m.columns[3][1] = (float)ty;
    return m;
}

@end