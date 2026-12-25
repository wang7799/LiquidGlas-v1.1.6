//
//  BGRenderServer.h
//  LiquidGlas — glass application service facade.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface BGRenderServer : NSObject

/// Apply the LiquidGlas glass material to a view (no-op when disabled).
+ (void)applyGlassToView:(UIView *)view;

/// Remove any glass overlay previously applied to a view.
+ (void)removeGlassFromView:(UIView *)view;

/// Reload glass preferences from com.wang7799.liquidglas.
+ (void)reloadPreferences;

@end

NS_ASSUME_NONNULL_END