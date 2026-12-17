# 指定打包格式为 rootless（无根越狱，适配 Dopamine / palera1n 等现代越狱）
THEOS_PACKAGE_SCHEME = rootless

# 指定编译的目标 CPU 架构：arm64（A7~A11）和 arm64e（A12 及以上设备）
ARCHS = arm64 arm64e
# 指定使用 clang 编译器、iOS 16.5 SDK、最低兼容 iOS 15.0
TARGET := iphone:clang:16.5:15.0
# 安装完成后自动重启「钱包」和 Apple Pay 弹窗进程，无需重启桌面（不用黑屏注销）
INSTALL_TARGET_PROCESSES = Passbook PassbookUIService PassbookUISceneService

# 引入 Theos 的通用编译规则文件
include $(THEOS)/makefiles/common.mk

# 定义插件的名称（必须与 .plist 文件名及下方变量前缀一致）
TWEAK_NAME = ApplePayCardArt

# 指定需要编译的源文件
ApplePayCardArt_FILES = Tweak.x
# 开启 Objective-C 自动引用计数（ARC），自动管理对象内存
ApplePayCardArt_CFLAGS = -fobjc-arc
# 链接用到的系统框架：UIKit（界面）、Foundation（基础库）、PhotosUI（现代相册选择器）、QuartzCore（圆角图层）
ApplePayCardArt_FRAMEWORKS = UIKit Foundation PhotosUI QuartzCore

# 引入 Theos 的 Tweak 专用编译打包规则
include $(THEOS_MAKE_PATH)/tweak.mk
