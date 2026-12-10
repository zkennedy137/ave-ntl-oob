TARGET = iphone:clang:16.5:16.0
ARCHS = arm64
INSTALL_TARGET_PROCESSES = AVENTL
include $(THEOS)/makefiles/common.mk
APPLICATION_NAME = AVENTL
AVENTL_FILES = main.m
AVENTL_CFLAGS = -I. -fblocks -Wno-error
AVENTL_OBJCFLAGS = -I. -fobjc-arc -fblocks -Wno-error
AVENTL_FRAMEWORKS = UIKit Foundation VideoToolbox CoreVideo CoreMedia
include $(THEOS_MAKE_PATH)/application.mk
AVENTL_LDFLAGS = --ld-path=/tmp/ldbin/ld64.lld -Wl,-platform_version,ios,16.0.0,16.5
