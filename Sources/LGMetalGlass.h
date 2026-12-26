//
//  LGMetalGlass.h
//  LiquidGlas - Metal-based refraction renderer
//  Reconstructed from LiquidGlass27 BGRenderServer architecture
//
//  Integrates with com.wang7799.liquidglas tweak preferences
//  Maps settings: enableLiquidGlass/glassOpacity/glassBlur/glossLevel/cornerRadius/colorTint
//

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <UIKit/UIKit.h>
#import <simd/simd.h>

NS_ASSUME_NONNULL_BEGIN

// ============================================================
// Glass Parameter Structure
// Maps to original LGUniforms in shader
// ============================================================
typedef struct {
    // Geometry
    CGSize  sourceSize;       // texture dimensions
    CGSize  targetSize;       // render target dimensions  
    CGSize  shapeSize;        // glass shape size in points
    CGFloat radius;           // corner radius (points)
    CGFloat edgeHeight;       // edge bevel height
    CGFloat displacement;     // refraction strength [0.0, 1.0]
    CGFloat blurRadius;       // gaussian blur sigma [0.0, 20.0]
    CGFloat highlight;        // specular highlight [0.0, 1.0]
    CGFloat darkRing;         // edge darkening [0.0, 1.0]
    CGFloat opacity;          // overall opacity [0.0, 1.0]
    
    // Color
    UIColor *tint;            // RGBA tint color
    CGFloat ior;              // index of refraction [1.0, 2.5]
    CGFloat dispersion;       // chromatic aberration [0.0, 0.1]

    // Coordinate mapping
    // Maps overlay-local [0,1] UV -> source-texture sub-rect UV (column-major).
    // Defaults to identity (whole source stretched across the glass). Set by
    // LGGlassMetalMaterial when refracting a window backdrop at an offset.
    simd_float4x4 facetoSource;
} LGGlassParams;

// ============================================================
// Glass Renderer Class
// ============================================================
@interface LGMetalGlass : NSObject

@property (nonatomic, strong) id<MTLDevice> device;
@property (nonatomic, strong) id<MTLLibrary> library;
@property (nonatomic, strong) id<MTLRenderPipelineState> pipelineState;
@property (nonatomic, strong) id<MTLCommandQueue> commandQueue;

// Current parameters
@property (nonatomic, assign) LGGlassParams params;

// Source texture (captured view content)
@property (nonatomic, strong, nullable) id<MTLTexture> sourceTexture;

// ============================================================
// Initialization
// ============================================================
- (instancetype)initWithDevice:(nullable id<MTLDevice>)device;
- (BOOL)loadShaderLibrary;
- (BOOL)buildPipelineState;

// ============================================================
// Rendering
// ============================================================
/// Render glass refraction effect into a CALayer
/// @param layer Target layer to render into
/// @param params Glass parameters
/// @param sourceView View to capture content from (for refraction source)
- (void)renderIntoLayer:(CALayer *)layer
                 params:(LGGlassParams)params
             sourceView:(nullable UIView *)sourceView;

/// Render with explicit source texture
/// @param layer Target layer
/// @param params Glass parameters
/// @param texture Source texture (must be set or will use last captured)
- (void)renderIntoLayer:(CALayer *)layer
                 params:(LGGlassParams)params
                texture:(id<MTLTexture>)texture;

/// Render the refraction into a CAMetalLayer and present the drawable.
/// This is the correct on-screen path (renderIntoLayer: renders offscreen only).
/// @param metalLayer CAMetalLayer configured with device + pixelFormat + drawableSize
/// @param params Glass parameters (sourceSize/targetSize/shapeSize must be set)
/// @param texture Source texture to refract (e.g. from captureView:scale:)
- (void)renderIntoMetalLayer:(CAMetalLayer *)metalLayer
                      params:(LGGlassParams)params
                     texture:(id<MTLTexture>)texture;

// ============================================================
// View Capture
// ============================================================
/// Capture a view's rendered content into an MTLTexture
/// @param view View to capture
/// @param scale Scale factor (typically UIScreen.mainScreen.scale)
/// @return Captured texture, or nil on failure
- (nullable id<MTLTexture>)captureView:(UIView *)view scale:(CGFloat)scale;

/// Capture with async rendering (non-blocking)
/// @param view View to capture
/// @param scale Scale factor
/// @param completion Called with captured texture on main queue
- (void)captureViewAsync:(UIView *)view
                   scale:(CGFloat)scale
              completion:(void(^)(id<MTLTexture> _Nullable texture))completion;

// ============================================================
// Preference Integration
// ============================================================
/// Update params from tweak preferences (com.wang7799.liquidglas domain)
/// Reads: enableLiquidGlass, glassOpacity, glassBlur, glossLevel, cornerRadius, colorTint
- (void)updateParamsFromPreferences;

/// Apply current params and re-render
- (void)applyAndUpdate;

@end

// ============================================================
// Glass View (convenience wrapper)
// ============================================================
@interface LGGlassView : UIView

@property (nonatomic, strong) LGMetalGlass *renderer;
@property (nonatomic, assign) LGGlassParams params;
@property (nonatomic, strong, nullable) CAMetalLayer *metalLayer;
@property (nonatomic, weak, nullable) UIView *sourceView;  // view to refract

/// Initialize with frame and optional source view
- (instancetype)initWithFrame:(CGRect)frame sourceView:(nullable UIView *)sourceView;

/// Refresh the source capture and re-render
- (void)refresh;

@end

NS_ASSUME_NONNULL_END