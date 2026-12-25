//
//  LGGlassMaterial.m
//  LiquidGlas — route A glass material.
//
//  Design notes:
//  - The overlay is a private UIView subclass (LGGlassOverlayView) inserted at
//    subview index 0 (behind the target view's content). It does not intercept
//    touches, so content and gestures keep working. We never reorder the host's
//    existing subviews — inserting at 0 already puts the glass behind them.
//  - It auto-resizes with its superview (autoresizingMask + layoutSubviews),
//    so it follows bounds changes without re-applying.
//  - Idempotent: applyToView: removes any previous overlay first. Identification
//    is by class, never by layer name, so unrelated layers are never touched.
//  - Public APIs only: UIView, CALayer, CAGradientLayer, NSUserDefaults. No
//    Metal, no private CA::Render::Filter. This is glassmorphism (frosted look),
//    not the iOS 26 refraction pipeline.
//

#import "LGGlassMaterial.h"
#import <QuartzCore/QuartzCore.h>
#include <stdio.h>   // sscanf

static NSString * const kLGPrefsDomain = @"com.wang7799.liquidglas";

// Preference keys (must match tweak.json).
static NSString * const kLGKeyEnable  = @"enableLiquidGlass";
static NSString * const kLGKeyOpacity = @"glassOpacity";   // 0...100
static NSString * const kLGKeyBlur    = @"glassBlur";      // 0...50 (advisory)
static NSString * const kLGKeyGloss   = @"glossLevel";     // 0...100
static NSString * const kLGKeyCorner  = @"cornerRadius";   // 0...100
static NSString * const kLGKeyTint    = @"colorTint";      // "#RRGGBB"

#pragma mark - Overlay view

// Private glass overlay. Renders tint body + specular highlight. Identified by
// class so LGGlassMaterial can find/remove it without touching other layers.
// Plain ivars + a single configure method (no property/setter sync pitfalls).
@interface LGGlassOverlayView : UIView
@end

@implementation LGGlassOverlayView {
    UIColor *_tint;
    CGFloat  _opacity;        // 0...1
    CGFloat  _gloss;          // 0...1
    CGFloat  _cornerRadius;
    CALayer      *_body;      // tinted fill
    CAGradientLayer *_sheen;  // specular highlight (white top -> clear)
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = NO;
        // Follow superview size changes automatically.
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;

        _body = [CALayer layer];
        _body.backgroundColor = [UIColor colorWithWhite:0 alpha:0].CGColor;
        [self.layer addSublayer:_body];

        _sheen = [CAGradientLayer layer];
        _sheen.startPoint = CGPointMake(0.5, 0.0);
        _sheen.endPoint   = CGPointMake(0.5, 1.0);
        _sheen.colors = @[
            (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor,
            (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor,
            (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor,
        ];
        [self.layer addSublayer:_sheen];
    }
    return self;
}

- (void)configureWithTint:(UIColor *)tint
                 opacity:(CGFloat)opacity
                   gloss:(CGFloat)gloss
            cornerRadius:(CGFloat)cornerRadius {
    _tint = tint ?: [UIColor colorWithWhite:0 alpha:0];
    _opacity = opacity;
    _gloss = gloss;
    _cornerRadius = cornerRadius;

    _body.backgroundColor = [_tint colorWithAlphaComponent:_opacity * 0.45].CGColor;
    _body.cornerRadius = _cornerRadius;

    CGFloat top = _gloss * 0.16;          // subtle sheen at the top edge
    _sheen.colors = @[
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:top].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:top * 0.35].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor,
    ];
    _sheen.locations = @[@0.0, @0.18, @1.0];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    _body.frame = self.bounds;
    _sheen.frame = self.bounds;
}

@end

#pragma mark - Material

@interface LGGlassMaterial ()
@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, assign) CGFloat opacity;   // 0...1
@property (nonatomic, assign) CGFloat blur;       // 0...50 (advisory; public API can't do real backdrop blur per-overlay)
@property (nonatomic, assign) CGFloat gloss;      // 0...1
@property (nonatomic, assign) CGFloat cornerRadius;
@property (nonatomic, strong) UIColor *tint;
@end

@implementation LGGlassMaterial

+ (instancetype)sharedMaterial {
    static LGGlassMaterial *m = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ m = [[self alloc] init]; });
    return m;
}

- (instancetype)init {
    self = [super init];
    if (self) { [self reloadFromPreferences]; }
    return self;
}

- (void)reloadFromPreferences {
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:kLGPrefsDomain];
    self.enabled      = [defaults boolForKey:kLGKeyEnable];
    self.opacity      = [defaults doubleForKey:kLGKeyOpacity] / 100.0;
    self.blur         = [defaults doubleForKey:kLGKeyBlur];
    self.gloss        = [defaults doubleForKey:kLGKeyGloss] / 100.0;
    self.cornerRadius = [defaults doubleForKey:kLGKeyCorner];
    self.tint         = [self colorFromHexString:[defaults stringForKey:kLGKeyTint]];
    if (!self.tint) {
        // #2563eb fallback (matches tweak.json default).
        self.tint = [UIColor colorWithRed:0.145 green:0.388 blue:0.922 alpha:1.0];
    }
}

- (UIColor *)colorFromHexString:(NSString *)hex {
    if (hex.length == 0) return nil;
    NSString *h = [hex stringByReplacingOccurrencesOfString:@"#" withString:@""];
    if (h.length != 6 && h.length != 8) return nil;
    unsigned int rgb = 0;
    if (sscanf(h.UTF8String, "%x", &rgb) != 1) return nil;
    CGFloat r = ((rgb >> 16) & 0xFF) / 255.0;
    CGFloat g = ((rgb >>  8) & 0xFF) / 255.0;
    CGFloat b = ( rgb        & 0xFF) / 255.0;
    CGFloat a = (h.length == 8) ? ((rgb >> 24) & 0xFF) / 255.0 : 1.0;
    return [UIColor colorWithRed:r green:g blue:b alpha:a];
}

- (void)applyToView:(UIView *)view {
    if (!view) return;
    if (!self.enabled) { [self removeFromView:view]; return; }

    // Idempotent: drop any previous overlay first.
    [self removeFromView:view];

    LGGlassOverlayView *overlay = [[LGGlassOverlayView alloc] initWithFrame:view.bounds];
    [overlay configureWithTint:self.tint
                       opacity:self.opacity
                         gloss:self.gloss
                  cornerRadius:self.cornerRadius];
    // Behind content so the view's own content renders on top of the glass.
    [view insertSubview:overlay atIndex:0];

    // Rounded corners + thin border on the host view itself.
    view.layer.cornerRadius = self.cornerRadius;
    view.layer.masksToBounds = YES;
    view.layer.borderWidth = 0.5;
    view.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.18].CGColor;
}

- (void)removeFromView:(UIView *)view {
    if (!view) return;
    for (UIView *sub in view.subviews) {
        if ([sub isKindOfClass:[LGGlassOverlayView class]]) {
            [sub removeFromSuperview];
        }
    }
    // We only own the overlay subview. The host's cornerRadius/border were set
    // by applyToView; on removal we leave them as-is (the system's own styling
    // resumes on the next layout pass for most surfaces). Tracking prior values
    // would require storing them per-view, which isn't worth the complexity here.
}

@end