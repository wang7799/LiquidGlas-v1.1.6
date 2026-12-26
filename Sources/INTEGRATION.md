# LiquidGlass27 折射算法提取与集成指南

## 📋 项目概述

本文档记录了从 **LiquidGlass27 v1.1.2-10**（iya.banana.liquidglass27）中提取的液体玻璃折射算法，以及如何将其集成到 **com.wang7799.liquidglas** tweak 中。

### 当前部署架构（v1.1.6，Route B 优先）

```
LiquidGlasMain.xm  (%hook SpringBoard)
  └─ UIControlCenterWillPresent / DidDismiss 通知
       └─ BGRenderServer applyGlassToView: / removeGlassFromView:
            ├─ Route B: LGGlassMetalMaterial  (真折射，优先)
            │     └─ LGGlassMetalOverlayView (CAMetalLayer, 插到 target index 0)
            │          └─ LGMetalGlass 渲染器 → LGGlassRefraction.msl
            └─ Route A: LGGlassMaterial       (假玻璃 tint+sheen，fallback)
```

- **Route B（`LGGlassMetalMaterial`）**：在目标视图上盖一层 `CAMetalLayer` overlay，
  用 `UIGraphicsImageRenderer` 快照 backdrop → `CVPixelBuffer(BGRA, IOSurface)` →
  `CVMetalTextureCache` 零拷贝上传为 Metal 纹理，再跑折射着色器。
  `metalAvailable` 为假（无设备/管线编译失败）时自动落到 Route A。
- **Route A（`LGGlassMaterial`）**：纯 CALayer 近似（tint body + CAGradientLayer sheen），
  **不采集背景**，仅作 Metal 不可用时的降级。
- **偏好 domain**：`com.wang7799.liquidglas`，keys 见下文「偏好设置集成」。
- **构建依赖**：`Metal`、`MetalKit`、`CoreVideo`（见 Makefile 的 FRAMEWORKS）。

### Backdrop 采集与 CC 独立窗口限制

- 采集前会把 **target 和 overlay 同时 `hidden=YES`**，避免把玻璃面板自己折射进
  backdrop。这是同步、纯离屏的改动（`drawViewHierarchyInRect` 渲染进位图上下文，
  屏幕提交在 runloop 结束时才发生），**不会闪烁**；采集完立即恢复 hidden。
- **限制**：若控制面板（如 Control Center）位于**独立 UIWindow**，而 backdrop（壁纸）
  在另一个 window，则对 source 的快照会是透明的 → 折射退化为「面板自身模糊」
  （可接受的优雅降级）。这是 overlay drop-in 方案相对原版 backboardd hook 的固有局限。
- **Escape hatch**：`LGGlassMetalMaterial.sourceView`（weak）可显式指定 backdrop 源视图；
  不设置时默认取 `target.window`，再退到 `target` 本身。
- **facetoSource 映射**：当 source ≠ target 时，material 会把 overlay 在 source 中的
  frame 换算成子矩形 UV（列主序 4x4 写入 `params.facetoSource`），保证折射内容对齐；
  source == target 或 bounds 为空时用 identity（整张 source 压进玻璃）。

### 核心发现

1. **原版架构**：BGRenderServer.dylib 注入 backboardd，通过 CydiaSubstrate hook CoreAnimation 的高斯模糊管线，将系统模糊替换为液体玻璃折射效果。

2. **着色器技术**：
   - **SDF 圆角矩形**：使用 signed distance field 定义玻璃形状
   - **法线位移采样**：沿 SDF 梯度方向位移采样坐标，实现折射
   - **色散（chromatic aberration）**：RGB 通道分离采样，模拟光学色散
   - **边缘效果**：highlight（高光）+ darkRing（暗环）增强立体感
   - **金字塔降采样**：GroupGlass 使用多分辨率管线优化性能

3. **参数映射**（原版 → 你的 tweak）：
   - `displacement` → 折射强度（固定 0.15）
   - `edgeHeight` → 边缘倒角高度（固定 12pt）
   - `blurRadius` → `glassBlur` 偏好设置
   - `highlight` → `glossLevel` 偏好设置
   - `radius` → `cornerRadius` 偏好设置
   - `opacity` → `glassOpacity` 偏好设置
   - `tint` → `colorTint` 偏好设置（hex 字符串）

---

## 📁 交付文件

### 1. `LGGlassRefraction.msl`
**Metal Shading Language 着色器**，重建自原版 Glass-v2.metallib。

**包含的函数**：
- `lgVertex` / `lgFragment`：单组件折射管线
- `lgGroupFragment`：多组件合成管线（简化版）
- `lgGroupPyramidDownsample`：金字塔降采样 compute shader（可选优化）

**Uniform 结构体**（`LGUniforms`）：
```metal
struct LGUniforms {
    float2 sourceSize;      // 源纹理尺寸
    float2 targetSize;      // 渲染目标尺寸
    float2 shapeSize;       // 玻璃形状尺寸（点）
    float  radius;          // 圆角半径
    float  edgeHeight;      // 边缘倒角高度
    float  displacement;    // 折射强度
    float  blurRadius;      // 高斯模糊 sigma
    float  highlight;       // 高光强度 [0,1]
    float  darkRing;        // 暗环强度 [0,1]
    float  opacity;         // 不透明度 [0,1]
    float4 tint;            // RGBA 色调
    float4 optics;          // x=IOR, y=dispersion, z=aberration
    float4x4 facetoSource;  // 局部→源纹理坐标变换
    float4x4 toLocal;       // 源→局部坐标变换
    float4x4 capture;       // 捕获变换
};
```

**编译方法**：
```bash
# 使用 Xcode 的 metal 编译器
xcrun -sdk iphoneos metal \
    - targeting ios15 \
    -c LGGlassRefraction.msl \
    -o LGGlassRefraction.metallib
```

或将 `.msl` 文件嵌入 tweak bundle，运行时编译（见 `LGMetalGlass.m` 的 `loadShaderLibrary` 方法）。

---

### 2. `LGMetalGlass.h` / `LGMetalGlass.m`
**Metal 渲染器模块**，负责：
- 加载/编译着色器库
- 搭建渲染管线
- 捕获视图内容（`captureView:scale:`）
- 绑定 uniform 并渲染折射

**核心 API**：
```objc
// 初始化
LGMetalGlass *renderer = [[LGMetalGlass alloc] initWithDevice:nil];

// 从偏好设置更新参数
[renderer updateParamsFromPreferences];

// 渲染到 CALayer（自动捕获源视图）
[renderer renderIntoLayer:glassLayer params:renderer.params sourceView:contentView];

// 或手动提供纹理
id<MTLTexture> texture = [renderer captureView:contentView scale:2.0];
[renderer renderIntoLayer:glassLayer params:renderer.params texture:texture];
```

**偏好设置集成**：
- 读取 domain：`/var/mobile/Library/Preferences/com.wang7799.liquidglas.plist`
- 映射 keys：
  - `enableLiquidGlass` (BOOL) → 总开关
  - `glassOpacity` (float) → `params.opacity`
  - `glassBlur` (float) → `params.blurRadius`
  - `glossLevel` (float) → `params.highlight`
  - `cornerRadius` (float) → `params.radius`
  - `colorTint` (NSString, hex) → `params.tint`

---

### 3. `LGGlassView`（便捷封装）
**UIView 子类**，自动管理 Metal 层 + 源视图捕获：

```objc
// 创建玻璃视图，折射 sourceView 的内容
LGGlassView *glass = [[LGGlassView alloc] initWithFrame:CGRectMake(0, 0, 200, 100)
                                             sourceView:contentView];
glass.params.radius = 20.0;
glass.params.opacity = 0.9;
[glass refresh];  // 捕获 + 渲染

// 添加到父视图
[parentView addSubview:glass];
```

---

## 🔧 集成步骤

### Step 1: 添加文件到工程
将以下文件拖入 Xcode 工程（或 Theos Makefile）：
- `Sources/LGGlassRefraction.msl`
- `Sources/LGMetalGlass.h`
- `Sources/LGMetalGlass.m`

### Step 2: 编译 metallib（可选，推荐）
在 Build Phases 添加 Run Script：
```bash
cd "$SRCROOT"
xcrun -sdk iphoneos metal -target ios15 -c Sources/LGGlassRefraction.msl -o Sources/LGGlassRefraction.metallib
```
将 `.metallib` 加入 Copy Bundle Resources。

### Step 3: 链接 Metal 框架
Theos 工程已在 Makefile 中配置：
```makefile
LiquidGlas_FRAMEWORKS = UIKit Foundation CoreFoundation QuartzCore AVFoundation Metal MetalKit CoreVideo
```
- `Metal.framework` — 渲染管线 / 着色器编译
- `MetalKit.framework` — CAMetalLayer / MTLTexture 辅助
- `CoreVideo.framework` — `CVMetalTextureCache`（CVPixelBuffer → MTLTexture 零拷贝）

> 注：早期方案用 `CoreImage` 做 UIImage→MTLTexture，现已弃用（`CIContext render:toMTLTexture:`
> 非可靠公开 API），改为 `CVPixelBuffer + CVMetalTextureCache`，不再依赖 CoreImage。

### Step 4: 在 hook 中使用
示例：在 `LiquidGlasMain.xm` 中 hook 某个视图控制器，注入玻璃效果：

```objc
%hook SomeViewController
- (void)viewDidLoad {
    %orig;
    
    // 创建玻璃覆盖层
    LGGlassView *glass = [[LGGlassView alloc] initWithFrame:self.view.bounds
                                                 sourceView:self.view];
    glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:glass];
    
    // 监听偏好变化
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(prefsChanged:)
                                                 name:@"com.wang7799.liquidglas.changed"
                                               object:nil];
}

- (void)prefsChanged:(NSNotification *)note {
    for (UIView *sub in self.view.subviews) {
        if ([sub isKindOfClass:[LGGlassView class]]) {
            [(LGGlassView *)sub refresh];
        }
    }
}
%end
```

### Step 5: 动态刷新
当偏好设置变化时，调用 `[glassView refresh]` 重新捕获 + 渲染。

---

## 🎨 参数调优建议

| 参数 | 默认值 | 范围 | 说明 |
|------|--------|------|------|
| `displacement` | 0.15 | [0.05, 0.3] | 折射强度。过大导致画面扭曲 |
| `edgeHeight` | 12.0 | [6.0, 20.0] | 边缘倒角高度。影响折射过渡区域 |
| `blurRadius` | 8.0 | [0.0, 20.0] | 模糊半径。0 = 无模糊 |
| `highlight` | 0.6 | [0.0, 1.0] | 高光强度。1.0 = 强烈镜面反射 |
| `darkRing` | 0.3 | [0.0, 1.0] | 暗环强度。增加边缘立体感 |
| `ior` | 1.5 | [1.0, 2.5] | 折射率。1.0 = 无折射（空气），1.5 = 玻璃 |
| `dispersion` | 0.004 | [0.0, 0.02] | 色散强度。模拟棱镜效果。0.02 在全屏纹理上≈23px RGB 分离，过重 |

**推荐组合**：
- **iOS 风格**：`displacement=0.12, edgeHeight=10, blurRadius=6, highlight=0.5, darkRing=0.2`
- **visionOS 风格**：`displacement=0.20, edgeHeight=16, blurRadius=12, highlight=0.8, darkRing=0.4`
- **极简风格**：`displacement=0.08, edgeHeight=8, blurRadius=4, highlight=0.3, darkRing=0.1`

---

## 🔩 重建修正记录（相对初版逆向重建）

初版重建脚本有两处会直接毁掉视觉效果 bug，已在 `LGGlassRefraction.msl` 修正：

1. **折射位移单位错误**（已修）
   - 旧：`refractedUV = uv + gradient * (displacement * edgeHeight) * (...)`，
     其中 `displacement*edgeHeight = 0.15*12 = 1.8` 被直接加到 uv∈[0,1] 上 →
     位移达 180%，全部被 `clamp` 到边缘，折射完全失效（画面糊在边上）。
   - 新：位移以**点**为单位计算后除以 `shapeSize` 转成 uv 分数：
     `uv + (gradient * displacement * edgeHeight / shapeSize) * (...)`。
     默认参数下边缘位移≈0.005 uv（约 5–6 px），细腻且分辨率无关。

2. **高斯模糊角块 bug**（已修）
   - 旧：`radius = ceil(sigma*2)`（sigma=8 → 16），但循环只取前 9 个 tap，
     全部落在 `(x=-16..-8, y=-16)` 的角落——根本不是以采样点为中心的模糊。
     sigma>0.5 即失效。
   - 新：`gaussianBlur()` 以内核对称采样，核半径 `r = clamp(ceil(sigma*0.5), 1, 5)`
     （≤11×11），高斯权重直接用 sigma。一次性渲染，性能无虞。

3. **色散默认值**：`0.02 → 0.004`（见调优表），避免过重的彩虹边。

> 修改 `.msl` 后须重跑 `embed_msl.py` 同步 `LGMetalGlass.m` 里的 `embeddedShaderSource`
> （运行时 `newLibraryWithSource:` 编译用的是嵌入副本，不是 bundle 里的 .msl）。

---

## 🐛 故障排查

### 问题 1：着色器编译失败
**症状**：日志输出 `Shader compilation failed`  
**解决**：
1. 检查 Metal 版本：`#include <metal_stdlib>` 需要 iOS 8+
2. 确认 `languageVersion = MTLLanguageVersion2_4`（iOS 12+）
3. 如果使用 `.metallib`，确保编译目标与设备匹配（`ios15` vs `ios16`）

### 问题 2：捕获视图为空白
**症状**：折射区域显示黑色或透明  
**解决**：
1. 确保源视图已渲染（在 `viewDidAppear` 后调用 `refresh`）
2. 检查 `captureView:scale:` 的返回值是否为 nil
3. 尝试降低 `scale`（如 1.0 而非 2.0/3.0）

### 问题 3：性能卡顿
**症状**：滚动时掉帧  
**解决**：
1. 降低 `blurRadius`（>15 会显著增加采样开销）
2. 禁用色散（`dispersion=0`）
3. 使用金字塔降采样（启用 `lgGroupPyramidDownsample` compute shader）
4. 减少捕获频率（仅在内容变化时 `refresh`）

### 问题 4：边缘锯齿
**症状**：玻璃边缘有锯齿  
**解决**：
1. 增加 `edgeHeight`（如 16.0）
2. 在着色器中启用 MSAA（`MTLSampleCount`）
3. 使用 `fwidth` 抗锯齿（已在 `sdfGradientRoundedBox` 中实现）

---

## 📚 原版架构参考

### BGRenderServer.dylib Hook 点
通过 IDA/Ghidra 反汇编确认的关键 hook：

```cpp
// 模糊渲染替换
MSHookFunction(
    &_ZNK2CA3OGL18GaussianBlurFilter6renderEPKNS_6Render6FilterEPKNS0_5LayerERNS0_7ContextEfPNS0_7SurfaceEfbPKNS_11ColorMatrixEPKNS_5ShapeEPf,
    hook_GaussianBlurFilter_render,
    &_orig_GaussianBlurFilter_render
);

// Metal 上下文管理
MSHookFunction(
    &_ZN2CA3OGL12MetalContext14create_surfaceEiRKNS_6BoundsEj,
    hook_MetalContext_create_surface,
    &_orig_MetalContext_create_surface
);

// vtable 转发（C++ 虚函数）
__ZTVN2CA3OGL12MetalContextE  // MetalContext vtable
__ZTVN2CA3OGL18GaussianBlurFilterE  // GaussianBlurFilter vtable
```

### 数据流
1. **Backboardd 渲染** → CoreAnimation 调用 `GaussianBlurFilter::render`
2. **Hook 拦截** → BGRenderServer 替换为自定义 Metal 渲染
3. **捕获源内容** → 从 CA::Surface 提取纹理
4. **折射计算** → 执行 `bgFragment` 着色器
5. **输出** → 写入目标 surface，替换原模糊结果

### 关键字符串（用于定位）
- `iya.banana.liquidglass27/RenderedComponents`
- `/var/mobile/Library/Accessibility/liquidglass27.guard`
- `pipeline unavailable: %@`
- `unsupported legacy texture contract`

---

## 🚀 高级优化

### 1. 金字塔降采样（大视野优化）
对于全屏玻璃效果，使用多分辨率金字塔：
1. 将源纹理降采样到 1/2、1/4、1/8 分辨率
2. 在低分辨率层应用模糊（节省采样次数）
3. 上采样回全分辨率，混合折射 + 模糊结果

启用方法：在 `LGMetalGlass.m` 中调用 `lgGroupPyramidDownsample` compute shader。

### 2. 异步捕获
避免阻塞主线程：
```objc
[renderer captureViewAsync:contentView scale:2.0 completion:^(id<MTLTexture> texture) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [renderer renderIntoLayer:layer params:params texture:texture];
    });
}];
```

### 3. 缓存源纹理
如果源内容不变（如静态背景），缓存纹理避免重复捕获：
```objc
@property (nonatomic, strong) id<MTLTexture> cachedTexture;
@property (nonatomic, assign) BOOL textureDirty;

- (void)invalidateTexture {
    self.textureDirty = YES;
}

- (id<MTLTexture>)sourceTextureOrCapture {
    if (self.textureDirty || !self.cachedTexture) {
        self.cachedTexture = [self captureView:self.sourceView scale:2.0];
        self.textureDirty = NO;
    }
    return self.cachedTexture;
}
```

---

## 📄 许可证与致谢

- **原版算法**：逆向自 LiquidGlass27 v1.1.2-10（iya.banana.liquidglass27）
- **重建实现**：海鸥3.0 逆向工程 + MSL 重写
- **适用场景**：越狱 tweak 开发，非商业用途

---

## 📞 支持

如遇到问题：
1. 检查 Console.app 日志（filter: `LGMetalGlass`）
2. 确认 Metal 框架版本（iOS 15+ 推荐）
3. 验证偏好设置 plist 路径正确

**祝开发顺利！** 🎉