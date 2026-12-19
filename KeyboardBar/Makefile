TARGET := iphone:clang:16.5:16.0
ARCHS := arm64e arm64
INSTALL_TARGET_PROCESSES := SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME := KeyboardBar

KeyboardBar_FILES := KeyboardBar.m
KeyboardBar_CFLAGS := -fobjc-arc -O2
KeyboardBar_FRAMEWORKS := Foundation UIKit
KeyboardBar_LIBRARIES := substrate

include $(THEOS_MAKE_PATH)/tweak.mk
