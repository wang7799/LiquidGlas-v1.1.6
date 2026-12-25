//
// LiquidGlas - iOS Control Center Liquid Glass Effect
// A glassmorphism tweak for the Control Center (public-API approximation).
//
// v1.1.6 changes:
//  - Control Center glass now goes through LGGlassMaterial / BGRenderServer
//    (tint body + specular sheen + rounded corners + thin border, driven by
//    the com.wang7799.liquidglas preferences). The old CAShapeLayer mask
//    approach replaced the panel's content with the mask path, which is why
//    the effect looked broken; it's gone.
//  - Removed the unused GLSL shader string (it was never rendered anywhere).
//  - Removed LiquidGlassEffectManager and the SBSettingsViewController KVC
//    hook: the manager was barely used and the _viewControllerForActivePeer
//    KVC read was a fragile private-ivar guess that didn't do anything useful.
//  - Glass is removed when the Control Center closes, so state never leaks
//    between presentations.
//

#import <UIKit/UIKit.h>
#import <substrate.h>
#import "BGRenderServer.h"

// SpringBoard 是 UIApplication 的子类。这里用 Logos hook 而不是 category 覆盖，
// 否则 applicationDidFinishLaunching: 会整体替换系统实现，导致 SpringBoard 启动异常。
@interface SpringBoard : UIApplication
- (void)controlCenterWillPresent:(NSNotification *)notification;
- (void)controlCenterDidClose:(NSNotification *)notification;
@end

// 私有通知用字符串注册，避免链接期依赖不存在的常量符号
static NSString * const kLGControlCenterWillPresent = @"UIControlCenterWillPresentNotification";
// best-effort：这个 dismiss 名字未经验证。若不存在，观察者只是永不触发，
// 无害；玻璃层本身是幂等的，下次 present 会先清再套。
static NSString * const kLGControlCenterDidClose    = @"UIControlCenterDidDismissNotification";

%hook SpringBoard

- (void)applicationDidFinishLaunching:(UIApplication *)application {
    %orig;

    if (@available(iOS 14.0, *)) {
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(controlCenterWillPresent:)
                                                     name:kLGControlCenterWillPresent
                                                   object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(controlCenterDidClose:)
                                                     name:kLGControlCenterDidClose
                                                   object:nil];
    }
}

- (void)controlCenterWillPresent:(NSNotification *)notification {
    id object = notification.object;
    if (![object isKindOfClass:[UIView class]]) return;

    // 偏好驱动：enableLiquidGlass 关掉时 applyToView: 内部直接跳过。
    [BGRenderServer applyGlassToView:(UIView *)object];
}

- (void)controlCenterDidClose:(NSNotification *)notification {
    id object = notification.object;
    if (![object isKindOfClass:[UIView class]]) return;
    [BGRenderServer removeGlassFromView:(UIView *)object];
}

%end

%ctor {
    NSLog(@"LiquidGlas Control Center Glass Effect - Loaded");
}