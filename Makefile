# LiquidGlas - iOS Control Center liquid glass + percentage display
# Single Theos project: one tweak dylib (no PreferenceLoader panel yet).

# Shared deploy/arch settings (SDK pin, min iOS, ARCHS).
include LiquidGlasBuild.mk

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = LiquidGlas
LiquidGlas_FILES = $(wildcard Hooks/*.xm Sources/*.m)
LiquidGlas_CFLAGS = -fobjc-arc -I./Sources
LiquidGlas_FRAMEWORKS = UIKit Foundation CoreFoundation QuartzCore AVFoundation Metal MetalKit CoreVideo
LiquidGlas_LIBRARIES = substrate

include $(THEOS_MAKE_PATH)/tweak.mk