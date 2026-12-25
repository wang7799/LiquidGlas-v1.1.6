DEBUG ?= 0
FINALPACKAGE ?= 1

# arm64 only: matches the proven rootless deb from v1.0.1 (runs on all
# iOS 15+ devices). Add arm64e here if roothide builds are enabled later.
ARCHS = arm64

# Rootless and Roothide require iOS 15 or newer.
# SDK pinned to 16.5 to match the CI workflow; deployment min stays 15.0.
ifneq ($(filter rootless roothide,$(THEOS_PACKAGE_SCHEME)),)
TARGET = iphone:clang:16.5:15.0
else
TARGET = iphone:clang:16.5:14.0
endif