DEBUG ?= 0
FINALPACKAGE ?= 1

# Universal arm64 + arm64e (Theos/skill default): the arm64e slice runs with
# PAC on A12+ devices, the arm64 slice keeps A9-A11 (iPhone 6s-8/SE1)
# compatible. One fat dylib covers both.
ARCHS = arm64 arm64e

# Rootless and Roothide require iOS 15 or newer.
# SDK pinned to 16.5 to match the CI workflow; deployment min stays 15.0.
ifneq ($(filter rootless roothide,$(THEOS_PACKAGE_SCHEME)),)
TARGET = iphone:clang:16.5:15.0
else
TARGET = iphone:clang:16.5:14.0
endif