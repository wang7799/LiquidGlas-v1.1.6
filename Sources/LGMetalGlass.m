//
//  LGMetalGlass.m
//  LiquidGlas - Metal-based refraction renderer implementation
//

#import "LGMetalGlass.h"
#import <MetalKit/MetalKit.h>
#import <CoreVideo/CoreVideo.h>   // CVMetalTextureCache
#import <simd/simd.h>
#include <stdio.h>   // sscanf
#include <string.h>  // memset

// Vertex layout matching LGGlassRefraction.msl (position float4 @0, texCoord float2 @1).
typedef struct {
    float position[4];
    float texCoord[2];
} LGVertex;

// GPU-facing uniform layout — mirrors LGUniforms in LGGlassRefraction.msl exactly.
// simd types match Metal's float2/float4/float4x4 alignment (column-major matrices).
typedef struct {
    simd_float2 sourceSize;
    simd_float2 targetSize;
    simd_float2 shapeSize;
    float radius;
    float edgeHeight;
    float displacement;
    float blurRadius;
    float highlight;
    float darkRing;
    float opacity;
    float reserved;
    simd_float4 tint;
    simd_float4 optics;      // x=ior, y=dispersion, z=aberration, w=unused
    simd_float4x4 facetoSource;
    simd_float4x4 toLocal;
    simd_float4x4 capture;
} LGGlassUniformsGPU;

// Preference keys (match com.wang7799.liquidglas domain)
static NSString *const kPrefEnableLiquidGlass = @"enableLiquidGlass";
static NSString *const kPrefGlassOpacity      = @"glassOpacity";
static NSString *const kPrefGlassBlur         = @"glassBlur";
static NSString *const kPrefGlossLevel        = @"glossLevel";
static NSString *const kPrefCornerRadius      = @"cornerRadius";
static NSString *const kPrefColorTint         = @"colorTint";

// Default preference values
static const CGFloat kDefaultOpacity     = 0.85;
static const CGFloat kDefaultBlur        = 8.0;
static const CGFloat kDefaultGloss       = 0.6;
static const CGFloat kDefaultCornerRadius = 16.0;

@interface LGMetalGlass () {
    CVMetalTextureCacheRef _textureCache;
}
@property (nonatomic, strong) dispatch_queue_t renderQueue;
@property (nonatomic, assign) BOOL pipelineDirty;
@end

@implementation LGMetalGlass

// ============================================================
// Initialization
// ============================================================

- (instancetype)initWithDevice:(id<MTLDevice>)device {
    self = [super init];
    if (self) {
        _device = device ?: MTLCreateSystemDefaultDevice();
        _commandQueue = [_device newCommandQueue];
        _renderQueue = dispatch_queue_create("com.wang7799.liquidglas.metal", DISPATCH_QUEUE_SERIAL);
        _pipelineDirty = YES;
        if (_device) {
            CVMetalTextureCacheCreate(kCFAllocatorDefault, NULL, _device, NULL, &_textureCache);
        }
        
        // Initialize default params
        _params.displacement = 0.15;
        _params.edgeHeight = 12.0;
        _params.ior = 1.5;
        _params.dispersion = 0.004;  // subtle chromatic aberration (~0.4% of texture)
        _params.tint = [UIColor whiteColor];
        
        [self loadShaderLibrary];
    }
    return self;
}

- (BOOL)loadShaderLibrary {
    // Try to load compiled library from bundle first
    NSBundle *bundle = [NSBundle bundleForClass:[self class]];
    NSString *libPath = [bundle pathForResource:@"LGGlassRefraction" ofType:@"metallib"];
    
    if (libPath && [[NSFileManager defaultManager] fileExistsAtPath:libPath]) {
        NSError *error = nil;
        NSURL *url = [NSURL fileURLWithPath:libPath];
        _library = [_device newLibraryWithURL:url error:&error];
        if (_library) {
            NSLog(@"[LGMetalGlass] Loaded metallib from bundle");
            return YES;
        }
        NSLog(@"[LGMetalGlass] Failed to load metallib: %@", error);
    }
    
    // Fallback: compile from source string
    NSString *shaderSource = [self embeddedShaderSource];
    MTLCompileOptions *options = [[MTLCompileOptions alloc] init];
    options.languageVersion = MTLLanguageVersion2_4;
    options.fastMathEnabled = YES;
    
    NSError *error = nil;
    _library = [_device newLibraryWithSource:shaderSource options:options error:&error];
    if (!_library) {
        NSLog(@"[LGMetalGlass] Shader compilation failed: %@", error);
        return NO;
    }
    
    NSLog(@"[LGMetalGlass] Compiled shader from source");
    return YES;
}

- (NSString *)embeddedShaderSource {
    // Full LGGlassRefraction.msl source, embedded so the tweak can compile
    // the shader at runtime without shipping a prebuilt metallib.
    // Keep in sync with Sources/LGGlassRefraction.msl.
    return
           @"#include <metal_stdlib>\n"
           @"using namespace metal;\n"
           @"\n"
           @"// ============================================================\n"
           @"// LiquidGlass27 Refraction Shader - Reconstructed MSL\n"
           @"// Based on reverse-engineered Glass-v2.metallib (bgVertex/bgFragment)\n"
           @"// Target: iOS 15.0+, Apple GPU (air64_v24)\n"
           @"// ============================================================\n"
           @"\n"
           @"// Uniform buffer layout (matches original BGRenderServer dispatch)\n"
           @"struct LGVertexIn {\n"
           @"    float4 position [[attribute(0)]];\n"
           @"    float2 texCoord [[attribute(1)]];\n"
           @"};\n"
           @"\n"
           @"struct LGVertexOut {\n"
           @"    float4 position [[position]];\n"
           @"    float2 texCoord;\n"
           @"    float2 localPos;  // normalized [0,1] within glass shape\n"
           @"};\n"
           @"\n"
           @"// Fragment uniforms - packed to match original struct\n"
           @"struct LGUniforms {\n"
           @"    // Geometry\n"
           @"    float2 sourceSize;      // texture dimensions\n"
           @"    float2 targetSize;      // render target dimensions\n"
           @"    float2 shapeSize;       // glass shape dimensions in points\n"
           @"    float  radius;          // corner radius\n"
           @"    float  edgeHeight;      // edge bevel height for refraction\n"
           @"    float  displacement;    // refraction strength multiplier\n"
           @"    float  blurRadius;      // gaussian blur sigma\n"
           @"    float  highlight;       // specular highlight intensity [0,1]\n"
           @"    float  darkRing;        // edge darkening intensity [0,1]\n"
           @"    float  opacity;         // overall glass opacity [0,1]\n"
           @"    float  reserved;        // padding for alignment\n"
           @"    \n"
           @"    // Color\n"
           @"    float4 tint;            // RGBA tint color\n"
           @"    float4 optics;          // x=IOR, y=dispersion, z=aberration, w=unused\n"
           @"    \n"
           @"    // Transform matrices (column-major 4x4)\n"
           @"    float4x4 facetoSource;  // local -> source texture coords\n"
           @"    float4x4 toLocal;       // source -> local coords\n"
           @"    float4x4 capture;       // capture transform\n"
           @"};\n"
           @"\n"
           @"// ============================================================\n"
           @"// Vertex Shader — fullscreen quad generated from vertex_id.\n"
           @"// No vertex buffer / attributes needed; draw with TriangleStrip, 4 verts.\n"
           @"// Clip-space quad: (-1,-1) (1,-1) (-1,1) (1,1); UV y-flipped for textures.\n"
           @"// ============================================================\n"
           @"vertex LGVertexOut lgVertex(uint vid [[vertex_id]])\n"
           @"{\n"
           @"    constant float2 clip[4] = {\n"
           @"        float2(-1.0, -1.0),\n"
           @"        float2( 1.0, -1.0),\n"
           @"        float2(-1.0,  1.0),\n"
           @"        float2( 1.0,  1.0)\n"
           @"    };\n"
           @"    constant float2 uv[4] = {\n"
           @"        float2(0.0, 1.0),\n"
           @"        float2(1.0, 1.0),\n"
           @"        float2(0.0, 0.0),\n"
           @"        float2(1.0, 0.0)\n"
           @"    };\n"
           @"    LGVertexOut out;\n"
           @"    out.position = float4(clip[vid], 0.0, 1.0);\n"
           @"    out.texCoord = uv[vid];\n"
           @"    out.localPos = uv[vid];\n"
           @"    return out;\n"
           @"}\n"
           @"\n"
           @"// ============================================================\n"
           @"// Signed Distance Field: Rounded Rectangle\n"
           @"// ============================================================\n"
           @"float sdRoundedBox(float2 p, float2 b, float r)\n"
           @"{\n"
           @"    float2 q = abs(p) - b + float2(r);\n"
           @"    return min(max(q.x, q.y), 0.0) + length(max(q, float2(0.0))) - r;\n"
           @"}\n"
           @"\n"
           @"// ============================================================\n"
           @"// Gradient of SDF (for normal computation)\n"
           @"// Uses central differences with fwidth-aware epsilon\n"
           @"// ============================================================\n"
           @"float2 sdfGradientRoundedBox(float2 p, float2 b, float r, float2 eps)\n"
           @"{\n"
           @"    float dx = sdRoundedBox(p + float2(eps.x, 0.0), b, r) \n"
           @"             - sdRoundedBox(p - float2(eps.x, 0.0), b, r);\n"
           @"    float dy = sdRoundedBox(p + float2(0.0, eps.y), b, r) \n"
           @"             - sdRoundedBox(p - float2(0.0, eps.y), b, r);\n"
           @"    return normalize(float2(dx, dy) + float2(1e-6));\n"
           @"}\n"
           @"\n"
           @"// ============================================================\n"
           @"// Gaussian Blur (single-pass, kernel radius clamped for perf)\n"
           @"// ============================================================\n"
           @"float3 gaussianBlur(texture2d<float, access::sample> tex,\n"
           @"                    float2 uv, float2 texelSize, float sigma)\n"
           @"{\n"
           @"    // Kernel radius grows with sigma but is clamped to bound the tap count\n"
           @"    // (<= 11x11). Gaussian weights use sigma directly. texelSize = 1/sourceSize.\n"
           @"    int r = int(clamp(ceil(sigma * 0.5), 1.0, 5.0));\n"
           @"    float s2 = max(sigma * sigma, 1e-4);\n"
           @"\n"
           @"    float3 color = float3(0.0);\n"
           @"    float wSum = 0.0;\n"
           @"    for (int y = -r; y <= r; ++y) {\n"
           @"        for (int x = -r; x <= r; ++x) {\n"
           @"            float w = exp(-float(x * x + y * y) / (2.0 * s2));\n"
           @"            color += tex.sample(uv + float2(float(x), float(y)) * texelSize).rgb * w;\n"
           @"            wSum += w;\n"
           @"        }\n"
           @"    }\n"
           @"    return (wSum > 0.0) ? color / wSum : color;\n"
           @"}\n"
           @"\n"
           @"// ============================================================\n"
           @"// Chromatic Aberration Sample\n"
           @"// ============================================================\n"
           @"float3 sampleWithAberration(texture2d<float, access::sample> tex,\n"
           @"                            float2 uv, float dispersion)\n"
           @"{\n"
           @"    if (dispersion < 0.001) {\n"
           @"        return tex.sample(uv).rgb;\n"
           @"    }\n"
           @"    \n"
           @"    float2 dir = normalize(uv - float2(0.5) + float2(1e-6));\n"
           @"    float r = tex.sample(uv + dir * dispersion).r;\n"
           @"    float g = tex.sample(uv).g;\n"
           @"    float b = tex.sample(uv - dir * dispersion).b;\n"
           @"    return float3(r, g, b);\n"
           @"}\n"
           @"\n"
           @"// ============================================================\n"
           @"// Edge Highlight & Dark Ring\n"
           @"// ============================================================\n"
           @"float3 applyEdgeEffects(float3 color, float sdf, float2 gradient, \n"
           @"                        float highlight, float darkRing, float edgeHeight)\n"
           @"{\n"
           @"    // Normalize SDF to [0,1] range near edge\n"
           @"    float edgeFactor = smoothstep(-edgeHeight, edgeHeight, sdf);\n"
           @"    float edgeMask = 1.0 - abs(sdf) / edgeHeight;\n"
           @"    edgeMask = clamp(edgeMask, 0.0, 1.0);\n"
           @"    \n"
           @"    // Specular highlight on edge (fresnel-like)\n"
           @"    float highlightMask = pow(edgeMask, 3.0) * highlight;\n"
           @"    color += float3(1.0) * highlightMask;\n"
           @"    \n"
           @"    // Dark ring just inside the edge\n"
           @"    float darkMask = smoothstep(0.0, edgeHeight * 0.5, -sdf) * \n"
           @"                     smoothstep(edgeHeight, edgeHeight * 0.3, -sdf) * darkRing;\n"
           @"    color *= (1.0 - darkMask * 0.3);\n"
           @"    \n"
           @"    return color;\n"
           @"}\n"
           @"\n"
           @"// ============================================================\n"
           @"// Fragment Shader - Main Refraction Pipeline\n"
           @"// ============================================================\n"
           @"fragment float4 lgFragment(LGVertexOut in [[stage_in]],\n"
           @"                           texture2d<float, access::sample> sourceTexture [[texture(0)]],\n"
           @"                           constant LGUniforms& uniforms [[buffer(0)]])\n"
           @"{\n"
           @"    constexpr sampler texSampler(mag_filter::linear, \n"
           @"                                 min_filter::linear,\n"
           @"                                 address::clamp_to_edge);\n"
           @"    \n"
           @"    float2 uv = in.texCoord;\n"
           @"    float2 localPos = in.localPos;\n"
           @"    float2 shapeSize = uniforms.shapeSize;\n"
           @"    float2 halfSize = shapeSize * 0.5;\n"
           @"    \n"
           @"    // Centered coordinates for SDF\n"
           @"    float2 centeredPos = (localPos - float2(0.5)) * shapeSize;\n"
           @"    \n"
           @"    // Compute SDF and gradient\n"
           @"    float2 eps = fwidth(centeredPos) * 0.5 + float2(0.5);\n"
           @"    float sdf = sdRoundedBox(centeredPos, halfSize, uniforms.radius);\n"
           @"    float2 gradient = sdfGradientRoundedBox(centeredPos, halfSize, uniforms.radius, eps);\n"
           @"    \n"
           @"    // Inside/outside mask with anti-aliasing\n"
           @"    float insideMask = 1.0 - smoothstep(-0.5, 0.5, sdf);\n"
           @"    \n"
           @"    // ============================================================\n"
           @"    // Refraction: displace sampling position along gradient.\n"
           @"    // Displacement is expressed in POINTS (displacement * edgeHeight) and\n"
           @"    // converted to a UV fraction by the glass size, so refraction stays\n"
           @"    // subtle and independent of resolution / glass dimensions.\n"
           @"    // (Old build added points directly to uv[0,1] -> 100%+ displacement,\n"
           @"    //  everything clamped to the edge. Fixed here.)\n"
           @"    // ============================================================\n"
           @"    float2 refractedUV = uv\n"
           @"        + (gradient * (uniforms.displacement * uniforms.edgeHeight) / shapeSize)\n"
           @"        * (1.0 - insideMask * 0.7);\n"
           @"    \n"
           @"    // Clamp to valid range\n"
           @"    refractedUV = clamp(refractedUV, float2(0.001), float2(0.999));\n"
           @"    \n"
           @"    // Apply facetoSource transform if needed\n"
           @"    float4 sourcePos = uniforms.facetoSource * float4(refractedUV, 0.0, 1.0);\n"
           @"    if (abs(sourcePos.w) > 0.001) {\n"
           @"        refractedUV = sourcePos.xy / sourcePos.w;\n"
           @"    }\n"
           @"    \n"
           @"    // ============================================================\n"
           @"    // Sample with chromatic aberration\n"
           @"    // ============================================================\n"
           @"    float3 refractedColor = sampleWithAberration(\n"
           @"        sourceTexture, \n"
           @"        refractedUV, \n"
           @"        uniforms.optics.y  // dispersion\n"
           @"    );\n"
           @"    \n"
           @"    // ============================================================\n"
           @"    // Blur (if blurRadius > 0)\n"
           @"    // ============================================================\n"
           @"    float3 finalColor = refractedColor;\n"
           @"    if (uniforms.blurRadius > 0.5) {\n"
           @"        float2 texelSize = 1.0 / uniforms.sourceSize;\n"
           @"        finalColor = gaussianBlur(sourceTexture, refractedUV, texelSize, uniforms.blurRadius);\n"
           @"        // Blend refracted with blurred based on edge proximity\n"
           @"        float blurBlend = smoothstep(0.0, 0.3, abs(sdf) / uniforms.edgeHeight);\n"
           @"        finalColor = mix(refractedColor, finalColor, blurBlend);\n"
           @"    }\n"
           @"    \n"
           @"    // ============================================================\n"
           @"    // Edge effects: highlight + dark ring\n"
           @"    // ============================================================\n"
           @"    finalColor = applyEdgeEffects(\n"
           @"        finalColor, \n"
           @"        sdf, \n"
           @"        gradient,\n"
           @"        uniforms.highlight, \n"
           @"        uniforms.darkRing, \n"
           @"        uniforms.edgeHeight\n"
           @"    );\n"
           @"    \n"
           @"    // ============================================================\n"
           @"    // Apply tint and opacity\n"
           @"    // ============================================================\n"
           @"    finalColor *= uniforms.tint.rgb;\n"
           @"    float alpha = uniforms.opacity * insideMask;\n"
           @"    \n"
           @"    // Edge softening\n"
           @"    float edgeAA = smoothstep(-1.0, 0.0, sdf);\n"
           @"    alpha *= (1.0 - edgeAA * 0.3);\n"
           @"    \n"
           @"    return float4(finalColor, alpha);\n"
           @"}\n"
           @"\n"
           @"// ============================================================\n"
           @"// Group Glass Pipeline (multi-component with pyramid)\n"
           @"// Simplified version for single-pass rendering\n"
           @"// ============================================================\n"
           @"struct LGGroupUniforms {\n"
           @"    float4x4 projectionMatrix;\n"
           @"    float4x4 modelViewMatrix;\n"
           @"    float2 viewportSize;\n"
           @"    float2 sourceSize;\n"
           @"    float  blurRadius;\n"
           @"    float  highlightIntensity;\n"
           @"    float  darkRingIntensity;\n"
           @"    float  overallOpacity;\n"
           @"    float  pyramidLevels;\n"
           @"    uint   componentCount;\n"
           @"    float  reserved[3];\n"
           @"};\n"
           @"\n"
           @"// Compute shader for pyramid downsampling (optional optimization)\n"
           @"kernel void lgGroupPyramidDownsample(\n"
           @"    texture2d<float, access::read>  inputTexture  [[texture(0)]],\n"
           @"    texture2d<float, access::write> outputTexture [[texture(1)]],\n"
           @"    constant LGGroupUniforms& uniforms [[buffer(0)]],\n"
           @"    uint2 gid [[thread_position_in_grid]])\n"
           @"{\n"
           @"    if (any(gid >= uint2(outputTexture.get_width(), outputTexture.get_height()))) {\n"
           @"        return;\n"
           @"    }\n"
           @"    \n"
           @"    // 2x2 box filter downsampling\n"
           @"    float4 sum = float4(0.0);\n"
           @"    uint2 base = gid * 2;\n"
           @"    \n"
           @"    for (uint dy = 0; dy < 2; ++dy) {\n"
           @"        for (uint dx = 0; dx < 2; ++dx) {\n"
           @"            uint2 samplePos = base + uint2(dx, dy);\n"
           @"            if (samplePos.x < inputTexture.get_width() && \n"
           @"                samplePos.y < inputTexture.get_height()) {\n"
           @"                sum += inputTexture.read(samplePos);\n"
           @"            }\n"
           @"        }\n"
           @"    }\n"
           @"    \n"
           @"    outputTexture.write(sum * 0.25, gid);\n"
           @"}\n"
           @"\n"
           @"// Group fragment shader (applies glass effect to composited layer)\n"
           @"fragment float4 lgGroupFragment(LGVertexOut in [[stage_in]],\n"
           @"                                texture2d<float, access::sample> compositedTexture [[texture(0)]],\n"
           @"                                texture2d<float, access::sample> pyramidTexture [[texture(1)]],\n"
           @"                                constant LGGroupUniforms& uniforms [[buffer(0)]])\n"
           @"{\n"
           @"    constexpr sampler groupSampler(mag_filter::linear, min_filter::linear);\n"
           @"    \n"
           @"    float4 baseColor = compositedTexture.sample(groupSampler, in.texCoord);\n"
           @"    \n"
           @"    // Apply blur from pyramid level if needed\n"
           @"    float3 blurred = pyramidTexture.sample(groupSampler, in.texCoord).rgb;\n"
           @"    float blurMix = smoothstep(0.0, 1.0, uniforms.blurRadius / 10.0);\n"
           @"    float3 color = mix(baseColor.rgb, blurred, blurMix);\n"
           @"    \n"
           @"    // Edge detection via luminance gradient\n"
           @"    float2 texel = 1.0 / uniforms.viewportSize;\n"
           @"    float lumCenter = dot(color, float3(0.299, 0.587, 0.114));\n"
           @"    float lumRight = dot(compositedTexture.sample(groupSampler, in.texCoord + float2(texel.x, 0)).rgb, float3(0.299, 0.587, 0.114));\n"
           @"    float lumUp = dot(compositedTexture.sample(groupSampler, in.texCoord + float2(0, texel.y)).rgb, float3(0.299, 0.587, 0.114));\n"
           @"    float edge = length(float2(lumRight - lumCenter, lumUp - lumCenter)) * 4.0;\n"
           @"    \n"
           @"    // Apply highlight on edges\n"
           @"    color += float3(1.0) * edge * uniforms.highlightIntensity * 0.5;\n"
           @"    \n"
           @"    // Dark ring in shadows\n"
           @"    float shadow = 1.0 - smoothstep(0.0, 0.3, lumCenter);\n"
           @"    color *= (1.0 - shadow * uniforms.darkRingIntensity * 0.2);\n"
           @"    \n"
           @"    return float4(color, baseColor.a * uniforms.overallOpacity);\n"
           @"}\n";
}

- (BOOL)buildPipelineState {
    if (!_library) return NO;
    
    id<MTLFunction> vertexFunc = [_library newFunctionWithName:@"lgVertex"];
    id<MTLFunction> fragmentFunc = [_library newFunctionWithName:@"lgFragment"];
    
    if (!vertexFunc || !fragmentFunc) {
        NSLog(@"[LGMetalGlass] Missing shader functions");
        return NO;
    }
    
    MTLRenderPipelineDescriptor *desc = [[MTLRenderPipelineDescriptor alloc] init];
    desc.vertexFunction = vertexFunc;
    desc.fragmentFunction = fragmentFunc;
    desc.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    desc.colorAttachments[0].blendingEnabled = YES;
    desc.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
    desc.colorAttachments[0].sourceAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    desc.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    desc.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOne;
    
    NSError *error = nil;
    _pipelineState = [_device newRenderPipelineStateWithDescriptor:desc error:&error];
    if (!_pipelineState) {
        NSLog(@"[LGMetalGlass] Pipeline creation failed: %@", error);
        return NO;
    }
    
    _pipelineDirty = NO;
    return YES;
}

// ============================================================
// View Capture
// ============================================================

- (id<MTLTexture>)captureView:(UIView *)view scale:(CGFloat)scale {
    if (!view || view.bounds.size.width <= 0 || view.bounds.size.height <= 0) return nil;
    if (scale <= 0) scale = [UIScreen mainScreen].scale ?: 2.0;

    CGSize size = view.bounds.size;
    NSUInteger pxW = (NSUInteger)(size.width * scale);
    NSUInteger pxH = (NSUInteger)(size.height * scale);
    if (pxW == 0 || pxH == 0) return nil;

    // 1) Snapshot the view hierarchy into a bitmap.
    UIGraphicsImageRendererFormat *format = [[UIGraphicsImageRendererFormat alloc] init];
    format.scale = scale;
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    UIImage *snapshot = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [view drawViewHierarchyInRect:view.bounds afterScreenUpdates:NO];
    }];
    CGImageRef cgImage = snapshot.CGImage;
    if (!cgImage) return nil;

    // 2) Draw the CGImage into an IOSurface-backed BGRA CVPixelBuffer.
    CVPixelBufferRef pixelBuffer = NULL;
    NSDictionary *attrs = @{
        (id)kCVPixelBufferIOSurfacePropertiesKey : @{},
        (id)kCVPixelBufferMetalCompatibilityKey : @YES,
    };
    kern_return_t createResult = CVPixelBufferCreate(kCFAllocatorDefault, (NSInteger)pxW, (NSInteger)pxH,
                                                     kCVPixelFormatType_32BGRA,
                                                     (__bridge CFDictionaryRef)attrs, &pixelBuffer);
    if (createResult != kCVReturnSuccess || !pixelBuffer) {
        CGImageRelease(cgImage);
        return nil;
    }

    CVPixelBufferLockBaseAddress(pixelBuffer, 0);
    uint8_t *base = (uint8_t *)CVPixelBufferGetBaseAddress(pixelBuffer);
    size_t rowBytes = CVPixelBufferGetBytesPerRow(pixelBuffer);
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef cgCtx = base ? CGBitmapContextCreate(base, pxW, pxH, 8, rowBytes, cs,
                                                      kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big)
                              : NULL;
    if (cgCtx) {
        CGContextDrawImage(cgCtx, CGRectMake(0, 0, pxW, pxH), cgImage);
        CGContextRelease(cgCtx);
    }
    CGColorSpaceRelease(cs);
    CGImageRelease(cgImage);

    // 3) Pixel buffer -> Metal texture via CVMetalTextureCache (zero-copy).
    id<MTLTexture> texture = nil;
    if (_textureCache) {
        CVMetalTextureCacheFlush(_textureCache, 0);
        CVMetalTextureRef cvTexture = NULL;
        kern_return_t kr = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, _textureCache, pixelBuffer, NULL,
            MTLPixelFormatBGRA8Unorm, (NSInteger)pxW, (NSInteger)pxH, 0, &cvTexture);
        if (kr == KERN_SUCCESS && cvTexture) {
            texture = CVMetalTextureGetTexture(cvTexture);
            CFRelease(cvTexture);
        }
    }
    CVPixelBufferUnlockBaseAddress(pixelBuffer, 0);
    CVPixelBufferRelease(pixelBuffer);
    return texture;
}

- (void)captureViewAsync:(UIView *)view scale:(CGFloat)scale completion:(void(^)(id<MTLTexture>))completion {
    dispatch_async(self.renderQueue, ^{
        id<MTLTexture> texture = [self captureView:view scale:scale];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(texture);
        });
    });
}

// ============================================================
// Rendering
// ============================================================

- (void)renderIntoLayer:(CALayer *)layer params:(LGGlassParams)params texture:(id<MTLTexture>)texture {
    if (!texture || !_pipelineState) return;
    
    self.params = params;
    self.sourceTexture = texture;
    
    if (_pipelineDirty) {
        [self buildPipelineState];
    }
    
    // Create render pass descriptor
    MTLRenderPassDescriptor *passDesc = [MTLRenderPassDescriptor renderPassDescriptor];
    passDesc.colorAttachments[0].texture = [self textureFromLayer:layer];
    passDesc.colorAttachments[0].loadAction = MTLLoadActionClear;
    passDesc.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
    passDesc.colorAttachments[0].storeAction = MTLStoreActionStore;
    
    id<MTLCommandBuffer> commandBuffer = [_commandQueue commandBuffer];
    id<MTLRenderCommandEncoder> encoder = [commandBuffer renderCommandEncoderWithDescriptor:passDesc];
    
    [encoder setRenderPipelineState:_pipelineState];
    [encoder setFragmentTexture:texture atIndex:0];

    // Pack uniforms in the shader's layout (buffer(0)).
    LGGlassUniformsGPU uniforms = [self gpuUniformsFromParams:params];
    [encoder setFragmentBytes:&uniforms length:sizeof(uniforms) atIndex:0];

    // Fullscreen quad from vertex_id (no vertex buffer bound).
    [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    
    [encoder endEncoding];
    [commandBuffer commit];
}

- (void)renderIntoLayer:(CALayer *)layer params:(LGGlassParams)params sourceView:(UIView *)sourceView {
    if (sourceView) {
        [self captureViewAsync:sourceView scale:[UIScreen mainScreen].scale completion:^(id<MTLTexture> texture) {
            if (texture) {
                [self renderIntoLayer:layer params:params texture:texture];
            }
        }];
    } else {
        // Use existing texture or skip
        [self renderIntoLayer:layer params:params texture:self.sourceTexture];
    }
}

/// Pack LGGlassParams into the GPU uniform layout the shader expects.
- (LGGlassUniformsGPU)gpuUniformsFromParams:(LGGlassParams)p {
    LGGlassUniformsGPU u;
    memset(&u, 0, sizeof(u));
    u.sourceSize = simd_make_float2((float)p.sourceSize.width, (float)p.sourceSize.height);
    u.targetSize = simd_make_float2((float)p.targetSize.width, (float)p.targetSize.height);
    u.shapeSize  = simd_make_float2((float)p.shapeSize.width,  (float)p.shapeSize.height);
    u.radius       = (float)p.radius;
    u.edgeHeight   = (float)p.edgeHeight;
    u.displacement = (float)p.displacement;
    u.blurRadius   = (float)p.blurRadius;
    u.highlight    = (float)p.highlight;
    u.darkRing     = (float)p.darkRing;
    u.opacity      = (float)p.opacity;
    u.reserved     = 0.0f;

    CGFloat r = 1, g = 1, b = 1, a = 1;
    if ([p.tint respondsToSelector:@selector(getRed:green:blue:alpha:)]) {
        [p.tint getRed:&r green:&g blue:&b alpha:&a];
    }
    u.tint = simd_make_float4((float)r, (float)g, (float)b, (float)a);
    u.optics = simd_make_float4((float)p.ior, (float)p.dispersion, 0.0f, 0.0f);

    // Coordinate mapping: use the caller-provided transform if set, else identity.
    // (A zero matrix means "unset" — detect via all-zero and fall back to identity.)
    simd_float4x4 f2s = p.facetoSource;
    BOOL f2sSet = (f2s.columns[0][0] != 0.0f || f2s.columns[1][1] != 0.0f ||
                   f2s.columns[3][0] != 0.0f || f2s.columns[3][1] != 0.0f);
    u.facetoSource = f2sSet ? f2s : matrix_identity_float4x4;
    u.toLocal      = matrix_identity_float4x4;
    u.capture      = matrix_identity_float4x4;
    return u;
}

/// Render the refraction into a CAMetalLayer and PRESENT the drawable.
/// This is the correct path for on-screen glass (the older renderIntoLayer:
/// rendered into a drawable texture but never presented it).
- (void)renderIntoMetalLayer:(CAMetalLayer *)metalLayer
                      params:(LGGlassParams)params
                     texture:(id<MTLTexture>)texture {
    if (!metalLayer || !texture) return;
    if (_pipelineDirty) [self buildPipelineState];
    if (!_pipelineState) return;

    id<CAMetalDrawable> drawable = [metalLayer nextDrawable];
    if (!drawable) return;

    self.params = params;
    self.sourceTexture = texture;

    MTLRenderPassDescriptor *passDesc = [MTLRenderPassDescriptor renderPassDescriptor];
    passDesc.colorAttachments[0].texture = drawable.texture;
    passDesc.colorAttachments[0].loadAction = MTLLoadActionClear;
    passDesc.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
    passDesc.colorAttachments[0].storeAction = MTLStoreActionStore;

    id<MTLCommandBuffer> commandBuffer = [_commandQueue commandBuffer];
    id<MTLRenderCommandEncoder> encoder = [commandBuffer renderCommandEncoderWithDescriptor:passDesc];
    [encoder setRenderPipelineState:_pipelineState];
    [encoder setFragmentTexture:texture atIndex:0];

    // Bind uniforms in the shader's exact layout (buffer(0)).
    LGGlassUniformsGPU uniforms = [self gpuUniformsFromParams:params];
    [encoder setFragmentBytes:&uniforms length:sizeof(uniforms) atIndex:0];

    // Fullscreen quad is generated from vertex_id inside the shader (no vertex buffer).
    [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    [encoder endEncoding];

    [commandBuffer presentDrawable:drawable];
    [commandBuffer commit];
}

- (id<MTLTexture>)textureFromLayer:(CALayer *)layer {
    // Offscreen render target sized to the layer bounds.
    MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                    width:(NSUInteger)MAX(layer.bounds.size.width, 1)
                                                                                   height:(NSUInteger)MAX(layer.bounds.size.height, 1)
                                                                                 mipmapped:NO];
    desc.usage = MTLTextureUsageRenderTarget;
    desc.storageMode = MTLStorageModeShared;
    return [_device newTextureWithDescriptor:desc];
}

// ============================================================
// Preference Integration
// ============================================================

- (void)updateParamsFromPreferences {
    // Match LGGlassMaterial's reading exactly: suite domain + 0...100 scaling.
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:@"com.wang7799.liquidglas"];
    BOOL enabled = [defaults boolForKey:kPrefEnableLiquidGlass];
    // Struct properties can't be mutated through member dot-syntax (the getter
    // yields an rvalue), so edit a local copy and write it back at the end.
    LGGlassParams p = self.params;
    if (!enabled) {
        p.opacity = 0.0;
        self.params = p;
        return;
    }

    CGFloat opacity = [defaults doubleForKey:kPrefGlassOpacity] / 100.0;   // 0...100 -> 0...1
    CGFloat blur    = [defaults doubleForKey:kPrefGlassBlur];              // 0...50 advisory
    CGFloat gloss   = [defaults doubleForKey:kPrefGlossLevel] / 100.0;     // 0...100 -> 0...1
    CGFloat corner  = [defaults doubleForKey:kPrefCornerRadius];           // points
    NSString *tintHex = [defaults stringForKey:kPrefColorTint];            // "#RRGGBB"

    p.opacity      = (opacity > 0) ? MIN(opacity, 1.0) : kDefaultOpacity;
    p.blurRadius   = (blur > 0) ? blur : kDefaultBlur;
    p.highlight    = (gloss > 0) ? MIN(gloss, 1.0) : kDefaultGloss;
    p.radius       = (corner > 0) ? corner : kDefaultCornerRadius;
    p.displacement = 0.15;   // refraction strength (fixed)
    p.edgeHeight   = 12.0;   // edge bevel height (fixed)
    p.darkRing     = 0.3;    // subtle edge darkening
    p.ior          = 1.5;
    p.dispersion   = 0.004;  // subtle CA; 0.02 was ~23px RGB split on full-res textures

    // Parse tint (#RRGGBB or #RRGGBBAA), same as LGGlassMaterial.colorFromHexString
    UIColor *tint = nil;
    if (tintHex.length > 0) {
        NSString *h = [tintHex stringByReplacingOccurrencesOfString:@"#" withString:@""];
        if (h.length == 6 || h.length == 8) {
            unsigned int rgb = 0;
            sscanf(h.UTF8String, "%x", &rgb);
            CGFloat r = ((rgb >> 16) & 0xFF) / 255.0;
            CGFloat g = ((rgb >>  8) & 0xFF) / 255.0;
            CGFloat b = ( rgb        & 0xFF) / 255.0;
            CGFloat a = (h.length == 8) ? ((rgb >> 24) & 0xFF) / 255.0 : 1.0;
            tint = [UIColor colorWithRed:r green:g blue:b alpha:a];
        }
    }
    p.tint = tint ?: [UIColor whiteColor];

    self.params = p;
    NSLog(@"[LGMetalGlass] Params updated: opacity=%.2f blur=%.1f gloss=%.2f radius=%.1f",
          p.opacity, p.blurRadius, p.highlight, p.radius);
}

- (void)applyAndUpdate {
    [self updateParamsFromPreferences];
    // Trigger re-render (caller handles this)
}

@end

// ============================================================
// LGGlassView Implementation
// ============================================================

@implementation LGGlassView

- (instancetype)initWithFrame:(CGRect)frame sourceView:(UIView *)sourceView {
    self = [super initWithFrame:frame];
    if (self) {
        _sourceView = sourceView;
        _renderer = [[LGMetalGlass alloc] initWithDevice:nil];
        self.backgroundColor = [UIColor clearColor];
        self.userInteractionEnabled = NO;
        
        // Use CAMetalLayer for on-screen rendering
        CAMetalLayer *metalLayer = [CAMetalLayer layer];
        metalLayer.frame = self.bounds;
        metalLayer.device = _renderer.device;
        metalLayer.pixelFormat = MTLPixelFormatBGRA8Unorm;
        // CAMetalLayer has no scale property; drawableSize is in pixels.
        CGFloat s = [UIScreen mainScreen].scale ?: 2.0;
        metalLayer.drawableSize = CGSizeMake(self.bounds.size.width * s, self.bounds.size.height * s);
        [self.layer addSublayer:metalLayer];
        self.metalLayer = metalLayer;
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (self.metalLayer) {
        self.metalLayer.frame = self.bounds;
        CGFloat s = self.contentScaleFactor ?: [UIScreen mainScreen].scale ?: 2.0;
        self.metalLayer.drawableSize = CGSizeMake(self.bounds.size.width * s, self.bounds.size.height * s);
    }
}

- (void)refresh {
    UIView *src = self.sourceView ?: self.window ?: self;
    if (!src) return;
    CGFloat s = self.contentScaleFactor ?: [UIScreen mainScreen].scale ?: 2.0;
    [self.renderer captureViewAsync:src scale:s
                         completion:^(id<MTLTexture> texture) {
        if (texture && self.metalLayer) {
            LGGlassParams p = self.params;
            p.sourceSize = CGSizeMake(texture.width, texture.height);
            p.targetSize = self.bounds.size;
            p.shapeSize  = self.bounds.size;
            [self.renderer renderIntoMetalLayer:self.metalLayer params:p texture:texture];
        }
    }];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) {
        [self refresh];
    }
}

@end