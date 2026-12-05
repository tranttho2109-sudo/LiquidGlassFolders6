ARCHS = armv7
TARGET = iphone:clang:10.3:6.0
THEOS_PACKAGE_COMPRESS = gzip
_THEOS_PLATFORM_DPKG_DEB_COMPRESSION = gzip

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = LiquidGlassFolders6
LiquidGlassFolders6_FILES = Tweak.xm
LiquidGlassFolders6_CFLAGS = -fobjc-arc -Wno-deprecated-declarations
LiquidGlassFolders6_FRAMEWORKS = UIKit Foundation CoreGraphics QuartzCore Accelerate

include $(THEOS_MAKE_PATH)/tweak.mk
