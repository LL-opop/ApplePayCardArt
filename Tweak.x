// 引入 UIKit 框架：提供 UIView、UIImageView、UIAlertController、手势识别器等界面基础类
#import <UIKit/UIKit.h>
// 引入 Foundation 框架：提供 NSString、NSFileManager、NSNotificationCenter、NSCache 等基础类
#import <Foundation/Foundation.h>
// 引入 PhotosUI 框架：提供系统级现代相册选择器 PHPickerViewController（无需申请相册隐私权限也不会闪退）
#import <PhotosUI/PhotosUI.h>
// 引入 QuartzCore 框架：提供 CALayer 和苹果平滑连续圆角常量 kCACornerCurveContinuous
#import <QuartzCore/QuartzCore.h>
// 引入 Objective-C Runtime 头文件：提供 objc_getAssociatedObject / objc_setAssociatedObject 关联对象机制
#import <objc/runtime.h>

// =============================================================================
// 第一部分：苹果 PassKit 私有类声明与常量定义
// =============================================================================

// 声明苹果卡片数据模型类 PKPass 的部分属性（仅告诉编译器类型，不静态链接私有框架）
@interface PKPass : NSObject
// 每张卡在系统中的唯一标识符（用来区分不同银行卡/交通卡，实现“一卡一皮肤”）
@property (nonatomic, copy, readonly) NSString *uniqueID;
// 卡片的本地化描述名称（例如“招商银行储蓄卡”、“北京一卡通”）
@property (nonatomic, copy, readonly) NSString *localizedDescription;
// 发卡机构或品牌名称（如果描述为空时作为备选名称显示在菜单标题里）
@property (nonatomic, copy, readonly) NSString *organizationName;
// 银行卡号后四位尾号（例如 "1234"，Apple Pay 支付卡专有属性）
@property (nonatomic, copy, readonly) NSString *primaryAccountNumberSuffix;
// 设备卡号后四位尾号（部分虚拟卡或 Apple Cash 使用这个属性）
@property (nonatomic, copy, readonly) NSString *deviceAccountNumberSuffix;
// 卡片类型枚举（支付卡、交通卡、票券等）
@property (nonatomic, assign, readonly) NSInteger passType;
@end

// 声明 PassKit 卡片视图基类 PKPassFaceView（继承自 UIView）
@interface PKPassFaceView : UIView
// 当前视图正在渲染的卡片数据对象
@property (nonatomic, readonly) PKPass *pass;
// 卡片原本的背景图层视图（“仅换背景模式”时会把自定义图片插在它上方、文字下方）
@property (nonatomic, readonly) UIView *backgroundView;
// 卡片真正的内容容器视图（不包含外围投影阴影留白）
@property (nonatomic, readonly) UIView *contentView;
// 卡片真实内容区域的矩形边界（可用于对齐内部尺寸）
@property (nonatomic, readonly) CGRect contentBounds;
// 卡片外围投影留白的内边距（PKPassFrontFaceView.bounds 比可见卡面多出来的阴影区域）
@property (nonatomic, readonly) UIEdgeInsets shadowInsets;
@end

// 声明卡片正面视图类 PKPassFrontFaceView（继承自 PKPassFaceView）
@interface PKPassFrontFaceView : PKPassFaceView
// 提前声明一会儿我们要用 %new 新增的双指轻点手势回调方法，消除编译器警告
- (void)apca_handleTwoFingerTap:(UITapGestureRecognizer *)gr;
// 提前声明一会儿我们要用 %new 新增的刷新卡面方法（收到通知时立即重绘）
- (void)apca_refreshArt;
@end

// 根据系统首选语言自动切换中文/英文界面文案（方便国际公共源审核与全球用户使用）
static BOOL apca_isChineseLocale(void) {
    NSString *lang = [NSLocale preferredLanguages].firstObject;
    return ([lang isKindOfClass:[NSString class]] && [lang hasPrefix:@"zh"]);
}

static inline NSString *apca_L(NSString *zh, NSString *en) {
    return apca_isChineseLocale() ? zh : en;
}

// 定义一个唯一的 View Tag（952701），方便以后精准找到我们贴上去的自定义卡面 UIImageView
static const NSInteger kAPCAOverlayTag = 952701;
// 定义唯一的 Label Tag（952702），用于在“仅换背景模式”下补充显示原生卡号后四位（•••• 1234）
static const NSInteger kAPCASuffixLabelTag = 952702;
// 定义内部广播通知名：当用户换图、切换模式或恢复默认时发送通知，所有卡片视图立刻刷新
static NSString *const kAPCACardArtDidChangeNotification = @"APCACardArtDidChangeNotification";
// 定义关联对象的 Key 地址：用来标记当前卡片是否已经绑定过双指手势和通知监听，防止重复绑定
static const void *kAPCAHookedKey = &kAPCAHookedKey;

// =============================================================================
// 第二部分：存储路径、文件名清洗与图片/模式读写工具函数
// =============================================================================

// 返回优先使用的跨进程共享目录（让“钱包”App 和双击侧边键弹出的 Apple Pay 界面共享同一批图片）
static NSString *apca_sharedDir(void) {
    // 判断是否为 Rootless 无根越狱环境（/var/jb 目录存在）
    BOOL isRootless = [[NSFileManager defaultManager] fileExistsAtPath:@"/var/jb"];
    // 无根越狱放在 /var/jb/var/mobile/ApplePayCardArt，有根越狱放在 /var/mobile/ApplePayCardArt
    return isRootless ? @"/var/jb/var/mobile/ApplePayCardArt" : @"/var/mobile/ApplePayCardArt";
}

// 返回沙盒内的备用目录（万一极端系统权限下写不了共享目录，自动兜底写到当前 App 的 Documents 里）
static NSString *apca_fallbackDir(void) {
    // 拼接当前进程沙盒主目录下的 Documents/ApplePayCardArt
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/ApplePayCardArt"];
}

// 把卡片的 uniqueID 清洗成安全的文件名（只保留字母、数字、下划线和短横线，过滤掉 / 或 : 等非法路径字符）
static NSString *apca_safeFileName(NSString *rawID) {
    // 如果拿不到 uniqueID，统一回退为 "default"
    if (rawID.length == 0) {
        return @"default";
    }
    // 构造允许的合法字符集
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"];
    // 取反得到需要替换掉的非法字符集
    NSCharacterSet *disallowed = [allowed invertedSet];
    // 按非法字符拆分再用下划线拼接，得到绝对安全的文件名
    NSString *cleaned = [[rawID componentsSeparatedByCharactersInSet:disallowed] componentsJoinedByString:@"_"];
    // 防止清洗后变成空字符串
    return cleaned.length > 0 ? cleaned : @"default";
}

// 获取进程内的内存缓存，避免列表滑动或动画频繁触发 layoutSubviews 时反复读硬盘
static NSCache<NSString *, id> *apca_imageCache(void) {
    // 使用 dispatch_once 保证全局只初始化一次 NSCache
    static NSCache<NSString *, id> *cache = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        // 创建线程安全的 NSCache（内存紧张时系统会自动清理）
        cache = [[NSCache alloc] init];
        // 最多缓存 32 张卡面图片
        cache.countLimit = 32;
    });
    return cache;
}

// 清空指定卡片（或全部）缓存，在用户更换图片、切换模式或恢复默认时调用
static void apca_clearCache(void) {
    // 直接清空整个内存缓存，确保下一次刷新一定从磁盘读取最新图
    [apca_imageCache() removeAllObjects];
}

// 按卡片 safeID 查找对应的自定义图片（支持 .jpg 和 .png，以及全局 default.jpg / default.png）
static UIImage *apca_loadImageForCardID(NSString *safeID) {
    // 构造缓存键名
    NSString *cacheKey = safeID ?: @"default";
    // 先从内存缓存中查找
    id cached = [apca_imageCache() objectForKey:cacheKey];
    // 如果缓存里存的是 NSNull 占位符，说明之前查过磁盘确实没有配图，直接返回 nil
    if (cached == [NSNull null]) {
        return nil;
    }
    // 如果命中了 UIImage 缓存，直接返回（零磁盘 I/O，保证 120Hz 滑动丝滑）
    if ([cached isKindOfClass:[UIImage class]]) {
        return (UIImage *)cached;
    }

    // 拿到文件管理器和两个目录路径
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *shared = apca_sharedDir();
    NSString *fallback = apca_fallbackDir();

    // 按优先级依次构造要检查的候选文件路径列表
    NSArray<NSString *> *candidates = @[
        // 1. 共享目录下该卡片专属的 jpg
        [shared stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.jpg", cacheKey]],
        // 2. 共享目录下该卡片专属的 png
        [shared stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.png", cacheKey]],
        // 3. 备用沙盒目录下该卡片专属的 jpg
        [fallback stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.jpg", cacheKey]],
        // 4. 备用沙盒目录下该卡片专属的 png
        [fallback stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.png", cacheKey]],
        // 5. 共享目录下的全局默认图 default.jpg（方便用 scp 一键传一张图给所有卡生效）
        [shared stringByAppendingPathComponent:@"default.jpg"],
        // 6. 共享目录下的全局默认图 default.png
        [shared stringByAppendingPathComponent:@"default.png"]
    ];

    // 逐个路径检查文件是否存在
    UIImage *foundImage = nil;
    for (NSString *path in candidates) {
        if ([fm fileExistsAtPath:path]) {
            // 读出二进制再通过 imageWithData: 生成图片（比 imageWithContentsOfFile: 更容易被缓存释放控制）
            NSData *data = [NSData dataWithContentsOfFile:path];
            if (data.length > 0) {
                foundImage = [UIImage imageWithData:data];
                if (foundImage) {
                    break;
                }
            }
        }
    }

    // 把结果存入缓存（没找到就存 NSNull 防止反复扫描硬盘）
    [apca_imageCache() setObject:(foundImage ?: [NSNull null]) forKey:cacheKey];
    // 返回找到的图片（找不到则为 nil）
    return foundImage;
}

// 如果用户选的照片分辨率过大（例如 4000 万像素），等比缩放到长边不超过 1200px，省内存防卡顿
static UIImage *apca_downscaleImageIfNeeded(UIImage *image, CGFloat maxDimension) {
    // 获取原图逻辑宽高和缩放比，计算实际像素尺寸
    CGSize size = image.size;
    CGFloat maxSide = MAX(size.width, size.height);
    // 如果原图已经足够小，直接返回原图（同时如果方向不是正向上，重绘一次可顺带修正 EXIF 旋转方向）
    if (maxSide <= maxDimension && image.imageOrientation == UIImageOrientationUp) {
        return image;
    }
    // 计算缩放比例
    CGFloat ratio = (maxSide > maxDimension) ? (maxDimension / maxSide) : 1.0;
    CGSize targetSize = CGSizeMake(round(size.width * ratio), round(size.height * ratio));
    // 使用 scale=1.0 的渲染器输出精确像素尺寸
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 1.0;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:targetSize format:format];
    // 将图片绘制到新画布上并返回（自动纠正手机竖拍照片自带的旋转方向问题）
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [image drawInRect:CGRectMake(0, 0, targetSize.width, targetSize.height)];
    }];
}

// 保存用户选中的卡面图片到磁盘（优先写共享目录，失败时自动兜底写备用目录）
static BOOL apca_saveImageForCardID(UIImage *image, NSString *safeID, BOOL *outSavedToShared) {
    // 参数校验
    if (!image || safeID.length == 0) {
        return NO;
    }
    // 适当缩小超大相册原图（长边上限 1200px，对卡面而言极其清晰且占用极小）
    UIImage *normalized = apca_downscaleImageIfNeeded(image, 1200.0);
    // 编码为 85% 质量的 JPEG 数据
    NSData *jpegData = UIImageJPEGRepresentation(normalized, 0.85);
    if (jpegData.length == 0) {
        return NO;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *sharedDir = apca_sharedDir();
    // 确保共享目录存在
    [fm createDirectoryAtPath:sharedDir withIntermediateDirectories:YES attributes:nil error:nil];

    // 清理可能残留的同名 .png 文件，避免旧 png 优先级干扰
    NSString *sharedPNG = [sharedDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.png", safeID]];
    [fm removeItemAtPath:sharedPNG error:nil];

    // 尝试写入共享目录
    NSString *sharedJPG = [sharedDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.jpg", safeID]];
    NSError *err = nil;
    if ([jpegData writeToFile:sharedJPG options:NSDataWritingAtomic error:&err]) {
        // 如果成功写入共享目录，顺便记录状态并清空内存缓存
        if (outSavedToShared) *outSavedToShared = YES;
        apca_clearCache();
        return YES;
    }

    // 如果因为沙盒限制写入共享目录失败，改写到当前 App 的 Documents 备用目录
    NSString *fallbackDir = apca_fallbackDir();
    [fm createDirectoryAtPath:fallbackDir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *fallbackJPG = [fallbackDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.jpg", safeID]];
    BOOL ok = [jpegData writeToFile:fallbackJPG options:NSDataWritingAtomic error:nil];
    if (ok) {
        if (outSavedToShared) *outSavedToShared = NO;
        apca_clearCache();
    }
    return ok;
}

// 删除指定卡片的自定义图片（恢复为银行默认卡面）
static void apca_removeImageForCardID(NSString *safeID) {
    if (safeID.length == 0) return;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *dirs = @[apca_sharedDir(), apca_fallbackDir()];
    // 遍历两个目录，把该卡的 .jpg 和 .png 都删掉
    for (NSString *dir in dirs) {
        [fm removeItemAtPath:[dir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.jpg", safeID]] error:nil];
        [fm removeItemAtPath:[dir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.png", safeID]] error:nil];
    }
    // 清理缓存
    apca_clearCache();
}

// 读取某张卡的显示模式（NO = 全覆盖模式，遮住原银行Logo和卡号；YES = 仅换背景模式，保留原文字）
static BOOL apca_isBackgroundOnlyMode(NSString *safeID) {
    if (safeID.length == 0) return NO;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *dirs = @[apca_sharedDir(), apca_fallbackDir()];
    // 检查对应的 .mode 文本文件
    for (NSString *dir in dirs) {
        NSString *modePath = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.mode", safeID]];
        if ([fm fileExistsAtPath:modePath]) {
            NSString *val = [NSString stringWithContentsOfFile:modePath encoding:NSUTF8StringEncoding error:nil];
            // 内容为 "1" 表示仅换背景模式
            return [[val stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] isEqualToString:@"1"];
        }
    }
    // 默认使用“全覆盖模式”，视觉效果最干净
    return NO;
}

// 保存某张卡的显示模式到本地文件
static void apca_setBackgroundOnlyMode(NSString *safeID, BOOL bgOnly) {
    if (safeID.length == 0) return;
    NSString *text = bgOnly ? @"1" : @"0";
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *sharedDir = apca_sharedDir();
    [fm createDirectoryAtPath:sharedDir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *sharedMode = [sharedDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.mode", safeID]];
    // 优先写共享目录，写失败则兜底写备用目录
    if (![text writeToFile:sharedMode atomically:YES encoding:NSUTF8StringEncoding error:nil]) {
        NSString *fallbackDir = apca_fallbackDir();
        [fm createDirectoryAtPath:fallbackDir withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *fallbackMode = [fallbackDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.mode", safeID]];
        [text writeToFile:fallbackMode atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
}

// =============================================================================
// 第三部分：安全读取 PKPass 信息 & 把自定义图片贴到卡面视图上
// =============================================================================

// 安全获取卡片唯一 ID（用 KVC valueForKey: + @try/@catch，防止 iOS 版本变动导致崩溃）
static NSString *apca_safeCardIDFromFaceView(PKPassFrontFaceView *faceView, NSString **outCardTitle) {
    PKPass *pass = nil;
    @try {
        // 从 PKPassFaceView 读取 pass 对象
        pass = [faceView valueForKey:@"pass"];
    } @catch (NSException *exception) {
        pass = nil;
    }

    // 如果传了标题指针，顺便提取卡片名称用于菜单展示
    if (outCardTitle) {
        NSString *title = nil;
        @try {
            if ([pass respondsToSelector:@selector(localizedDescription)]) {
                title = pass.localizedDescription;
            }
            if (title.length == 0 && [pass respondsToSelector:@selector(organizationName)]) {
                title = pass.organizationName;
            }
        } @catch (NSException *exception) {
            title = nil;
        }
        *outCardTitle = title.length > 0 ? title : apca_L(@"Apple Pay 卡片", @"Apple Pay Card");
    }

    // 提取并清洗 uniqueID
    NSString *rawID = nil;
    @try {
        if ([pass respondsToSelector:@selector(uniqueID)]) {
            rawID = pass.uniqueID;
        }
    } @catch (NSException *exception) {
        rawID = nil;
    }
    return apca_safeFileName(rawID);
}

// 安全计算可见卡面在 faceView 坐标系中的真实矩形（去掉外围 shadowInsets 阴影留白，与原卡严格等大）
static CGRect apca_visibleCardRect(PKPassFrontFaceView *faceView, UIView *contentView) {
    CGRect fullBounds = faceView.bounds;

    // 1. 优先读取 PassKit 自带的 shadowInsets（最精确的外围阴影边距）
    @try {
        if ([faceView respondsToSelector:@selector(shadowInsets)]) {
            UIEdgeInsets insets = faceView.shadowInsets;
            if (insets.top > 0.5 || insets.left > 0.5 || insets.bottom > 0.5 || insets.right > 0.5) {
                CGRect insetRect = UIEdgeInsetsInsetRect(fullBounds, insets);
                if (insetRect.size.width > 50.0 && insetRect.size.height > 50.0) {
                    return insetRect;
                }
            }
        }
    } @catch (NSException *exception) {
    }

    // 2. 备选：使用 _contentView 转换到 faceView 坐标系后的实际尺寸
    if (contentView && contentView.superview && !CGRectIsEmpty(contentView.frame)) {
        CGRect rectInFace = [contentView.superview convertRect:contentView.frame toView:faceView];
        if (rectInFace.size.width > 50.0 && rectInFace.size.height > 50.0 &&
            rectInFace.size.width < fullBounds.size.width - 1.0) {
            return rectInFace;
        }
    }

    // 3. 备选：读取 PassKit 的 contentBounds 属性并居中对齐
    @try {
        if ([faceView respondsToSelector:@selector(contentBounds)]) {
            CGRect cb = faceView.contentBounds;
            if (cb.size.width > 50.0 && cb.size.height > 50.0 &&
                cb.size.width < fullBounds.size.width - 1.0) {
                if (cb.origin.x == 0.0 && cb.origin.y == 0.0) {
                    cb.origin.x = (fullBounds.size.width - cb.size.width) * 0.5;
                    cb.origin.y = (fullBounds.size.height - cb.size.height) * 0.5;
                }
                return cb;
            }
        }
    } @catch (NSException *exception) {
    }

    // 4. 最后兜底：返回 faceView.bounds
    return fullBounds;
}

// 安全读取当前卡片的尾号（优先 primaryAccountNumberSuffix，备选 deviceAccountNumberSuffix）
static NSString *apca_cardNumberSuffix(PKPassFrontFaceView *faceView) {
    PKPass *pass = nil;
    @try {
        pass = [faceView valueForKey:@"pass"];
    } @catch (NSException *exception) {
        return nil;
    }
    if (!pass) return nil;

    NSString *suffix = nil;
    @try {
        if ([pass respondsToSelector:@selector(primaryAccountNumberSuffix)]) {
            suffix = pass.primaryAccountNumberSuffix;
        }
        if (suffix.length == 0 && [pass respondsToSelector:@selector(deviceAccountNumberSuffix)]) {
            suffix = pass.deviceAccountNumberSuffix;
        }
    } @catch (NSException *exception) {
        suffix = nil;
    }
    return suffix.length > 0 ? suffix : nil;
}

// 递归检查视图树中是否已经有可见的原生 UILabel 显示了卡号尾号（避免重复叠字）
static BOOL apca_hasNativeLabelWithText(UIView *root, UIView *skipSubtree, NSString *needle) {
    if (!root || needle.length == 0 || root == skipSubtree) return NO;
    if (root.tag == kAPCAOverlayTag || root.tag == kAPCASuffixLabelTag) return NO;
    if (root.isHidden || root.alpha <= 0.05) return NO;

    if ([root isKindOfClass:[UILabel class]]) {
        NSString *text = ((UILabel *)root).text;
        if (text.length > 0 && [text containsString:needle]) {
            return YES;
        }
    }
    for (UIView *sub in root.subviews) {
        if (apca_hasNativeLabelWithText(sub, skipSubtree, needle)) {
            return YES;
        }
    }
    return NO;
}

// 在自定义卡面左下角创建/更新或移除“•••• XXXX”卡号尾号标签
static void apca_updateSuffixLabel(UIImageView *overlay, NSString *suffix, BOOL shouldShow) {
    UILabel *label = (UILabel *)[overlay viewWithTag:kAPCASuffixLabelTag];
    if (!shouldShow || suffix.length == 0) {
        if (label) {
            [label removeFromSuperview];
        }
        return;
    }

    if (!label) {
        label = [[UILabel alloc] initWithFrame:CGRectZero];
        label.tag = kAPCASuffixLabelTag;
        // 使用等宽数字系统字体，还原 Apple Pay 原生卡号观感
        label.font = [UIFont monospacedDigitSystemFontOfSize:15.0 weight:UIFontWeightSemibold];
        label.textColor = [UIColor whiteColor];
        // 加一点柔和阴影，保证不管背景图偏亮还是偏暗都能看清尾号
        label.layer.shadowColor = [UIColor blackColor].CGColor;
        label.layer.shadowOpacity = 0.7;
        label.layer.shadowRadius = 2.5;
        label.layer.shadowOffset = CGSizeMake(0.0, 1.0);
        [overlay addSubview:label];
    }

    NSString *formatted = [NSString stringWithFormat:@"•••• %@", suffix];
    if (![label.text isEqualToString:formatted]) {
        label.text = formatted;
    }

    // 对齐卡面左下角（左右各留 18pt 边距，距底边 14pt）
    CGFloat w = MAX(0.0, overlay.bounds.size.width - 36.0);
    CGFloat y = MAX(0.0, overlay.bounds.size.height - 34.0);
    CGRect target = CGRectMake(18.0, y, w, 20.0);
    if (!CGRectEqualToRect(label.frame, target)) {
        label.frame = target;
    }
}

// 核心渲染函数：根据当前卡片的 ID 和模式，创建/更新/移除自定义卡面图层
static void apca_applyCustomArt(PKPassFrontFaceView *faceView) {
    // 取出卡片 ID
    NSString *safeID = apca_safeCardIDFromFaceView(faceView, nil);
    // 尝试加载该卡片（或全局默认）自定义图片
    UIImage *customImage = apca_loadImageForCardID(safeID);
    // 查找是否已经贴过我们的自定义 UIImageView（可能位于 faceView、_contentView 或 _backgroundView 内部）
    UIImageView *overlay = (UIImageView *)[faceView viewWithTag:kAPCAOverlayTag];

    // 如果没有为这张卡设置自定义图片，把之前贴过的图层移除（恢复原样）并结束
    if (!customImage) {
        if (overlay) {
            [overlay removeFromSuperview];
        }
        return;
    }

    // 安全获取 PassKit 原生卡面的 _backgroundView 和 _contentView，用来对齐尺寸、圆角和图层层级
    UIView *bgView = nil;
    UIView *contentView = nil;
    @try {
        bgView = [faceView valueForKey:@"_backgroundView"];
    } @catch (NSException *exception) {
        if ([faceView respondsToSelector:@selector(backgroundView)]) {
            bgView = faceView.backgroundView;
        }
    }
    @try {
        contentView = [faceView valueForKey:@"_contentView"];
    } @catch (NSException *exception) {
        if ([faceView respondsToSelector:@selector(contentView)]) {
            contentView = faceView.contentView;
        }
    }

    // 如果还没创建过 overlay 图层，就新建一个
    if (!overlay) {
        overlay = [[UIImageView alloc] initWithFrame:faceView.bounds];
        // 设置专属 Tag，方便下次查找复用
        overlay.tag = kAPCAOverlayTag;
        // ScaleAspectFill：等比例铺满整个卡面不变形，多余边缘裁掉
        overlay.contentMode = UIViewContentModeScaleAspectFill;
        // 超出圆角边界的部分必须裁剪掉
        overlay.clipsToBounds = YES;
        // 不拦截触摸事件，保证点卡片打开、滑动切换、双指手势都完全正常
        overlay.userInteractionEnabled = NO;
        // 禁止 autoresizing 自动拉伸，完全由 layoutSubviews 精确控制边距和大小
        overlay.autoresizingMask = UIViewAutoresizingNone;
        // 开启苹果平滑连续圆角（和真实银行卡角弧度一致）
        if (@available(iOS 13.0, *)) {
            overlay.layer.cornerCurve = kCACornerCurveContinuous;
        }
        overlay.layer.masksToBounds = YES;
    }

    // 只在图片对象发生变化时赋值，减少重复重绘开销
    if (overlay.image != customImage) {
        overlay.image = customImage;
    }

    // 匹配卡片圆角大小（依次读取 contentView、bgView、faceView 的圆角，读不到时默认 13pt）
    CGFloat radius = 13.0;
    if (contentView && contentView.layer.cornerRadius > 0.1) {
        radius = contentView.layer.cornerRadius;
    } else if (bgView && bgView.layer.cornerRadius > 0.1) {
        radius = bgView.layer.cornerRadius;
    } else if (faceView.layer.cornerRadius > 0.1) {
        radius = faceView.layer.cornerRadius;
    }
    overlay.layer.cornerRadius = radius;

    // 计算去掉阴影留白后的真实卡面大小（在 faceView 坐标系下）
    CGRect cardRectInFaceView = apca_visibleCardRect(faceView, contentView);

    // 判断当前卡片选择的是“仅换背景模式”还是“全覆盖模式”
    BOOL bgOnly = apca_isBackgroundOnlyMode(safeID);
    UIView *coveredSubtree = nil;

    if (bgOnly) {
        // 检查 _backgroundView 内部是否包含会盖住 index:0 的动态图层（如 PKDynamicLayerView 或全幅图片子视图）
        BOOL bgHasCoveringSubview = NO;
        for (UIView *sub in bgView.subviews) {
            NSString *clsName = NSStringFromClass([sub class]);
            if ([sub isKindOfClass:[UIImageView class]] || [clsName containsString:@"DynamicLayer"]) {
                if (sub.bounds.size.width > bgView.bounds.size.width * 0.5) {
                    bgHasCoveringSubview = YES;
                    break;
                }
            }
        }

        if (bgView && !bgHasCoveringSubview) {
            // 优先直接插到 _backgroundView 的最底层（index:0），位于原生背景图之上、所有文字/图标子视图之下
            [bgView insertSubview:overlay atIndex:0];
            CGRect frameInBG = [faceView convertRect:cardRectInFaceView toView:bgView];
            if (!CGRectEqualToRect(overlay.frame, frameInBG)) {
                overlay.frame = frameInBG;
            }
        } else if (bgView && bgView.superview) {
            // 若 _backgroundView 内有动态贴图子视图，则插到它父容器里紧挨着它的上方，并把 bgView 记为被覆盖子树
            UIView *container = bgView.superview;
            [container insertSubview:overlay aboveSubview:bgView];
            CGRect frameInContainer = [faceView convertRect:cardRectInFaceView toView:container];
            if (!CGRectEqualToRect(overlay.frame, frameInContainer)) {
                overlay.frame = frameInContainer;
            }
            coveredSubtree = bgView;
        } else if (contentView) {
            [contentView insertSubview:overlay atIndex:0];
            CGRect frameInContent = [faceView convertRect:cardRectInFaceView toView:contentView];
            if (!CGRectEqualToRect(overlay.frame, frameInContent)) {
                overlay.frame = frameInContent;
            }
        } else {
            [faceView insertSubview:overlay atIndex:0];
            if (!CGRectEqualToRect(overlay.frame, cardRectInFaceView)) {
                overlay.frame = cardRectInFaceView;
            }
        }

        // 在“仅换背景”模式下：如果原生视图树（未被遮挡部分）没有现成的卡号标签，就自动把真实尾号画在左下角
        NSString *suffix = apca_cardNumberSuffix(faceView);
        BOOL hasVisibleNativeSuffix = (suffix.length > 0) && apca_hasNativeLabelWithText(faceView, coveredSubtree, suffix);
        apca_updateSuffixLabel(overlay, suffix, (suffix.length > 0 && !hasVisibleNativeSuffix));
    } else {
        // 全覆盖模式：不显示尾号标签，只展示纯自定义图片，放到 faceView 最顶层且严格对齐真实卡面尺寸
        apca_updateSuffixLabel(overlay, nil, NO);
        if (overlay.superview != faceView) {
            [faceView addSubview:overlay];
        } else {
            [faceView bringSubviewToFront:overlay];
        }
        if (!CGRectEqualToRect(overlay.frame, cardRectInFaceView)) {
            overlay.frame = cardRectInFaceView;
        }
    }
}

// 沿着视图响应者链向上查找最近的 UIViewController（用来弹出菜单和系统相册）
static UIViewController *apca_nearestViewController(UIView *view) {
    UIResponder *responder = view;
    while (responder) {
        if ([responder isKindOfClass:[UIViewController class]]) {
            return (UIViewController *)responder;
        }
        responder = responder.nextResponder;
    }
    // 如果从响应者链没找到，尝试从当前活跃窗口获取根控制器兜底
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        for (UIWindow *win in ws.windows) {
            if (win.isKeyWindow && win.rootViewController) {
                UIViewController *top = win.rootViewController;
                while (top.presentedViewController) {
                    top = top.presentedViewController;
                }
                return top;
            }
        }
    }
    return nil;
}

// =============================================================================
// 第四部分：相册选择控制器代理类（弹出操作菜单 + 调起系统 PHPickerViewController）
// =============================================================================

// 声明一个内部辅助类，遵循 PHPickerViewControllerDelegate 协议接收用户选中的照片
@interface APCAPickerHelper : NSObject <PHPickerViewControllerDelegate>
// 记录当前正在操作哪一张卡片的 safeID
@property (nonatomic, copy) NSString *activeCardID;
// 记录当前从哪个控制器弹出的，方便把相册选择器呈现在它上面
@property (nonatomic, weak) UIViewController *presenterVC;
// 获取全局单例
+ (instancetype)shared;
// 为指定卡片弹出控制菜单
- (void)presentMenuForFaceView:(PKPassFrontFaceView *)faceView fromViewController:(UIViewController *)vc;
@end

@implementation APCAPickerHelper

// 单例实现
+ (instancetype)shared {
    static APCAPickerHelper *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[APCAPickerHelper alloc] init];
    });
    return instance;
}

// 弹出底部操作菜单（选图 / 切换模式 / 恢复默认）
- (void)presentMenuForFaceView:(PKPassFrontFaceView *)faceView fromViewController:(UIViewController *)vc {
    if (!vc) return;

    // 读出当前卡片名称和唯一 ID
    NSString *cardTitle = nil;
    NSString *safeID = apca_safeCardIDFromFaceView(faceView, &cardTitle);
    self.activeCardID = safeID;
    self.presenterVC = vc;

    // 读取当前是否开启了“仅换背景”模式
    BOOL bgOnly = apca_isBackgroundOnlyMode(safeID);
    NSString *modeDesc = bgOnly
        ? apca_L(@"当前：仅换背景（保留原文字）", @"Mode: Background Only (keeps card info)")
        : apca_L(@"当前：全覆盖（纯自定义图片）", @"Mode: Full Overlay (clean custom art)");

    // 创建底部 ActionSheet 弹窗
    NSString *sheetTitle = [NSString stringWithFormat:apca_L(@"自定义卡面：%@", @"Customize Card Art: %@"), cardTitle];
    UIAlertController *sheet = [UIAlertController
        alertControllerWithTitle:sheetTitle
                         message:modeDesc
                  preferredStyle:UIAlertControllerStyleActionSheet];

    // 选项 1：从系统相册选择新卡面
    [sheet addAction:[UIAlertAction actionWithTitle:apca_L(@"📷 从相册选择新卡面", @"Choose Photo from Library")
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        [self openPhotoPicker];
    }]];

    // 选项 2：在“全覆盖”和“仅换背景”两种显示模式间切换
    NSString *toggleTitle = bgOnly
        ? apca_L(@"🖼 切换为：全覆盖卡面（隐藏原银行Logo）", @"Switch to Full Overlay Mode")
        : apca_L(@"🎨 切换为：仅换背景（保留卡号/余额）", @"Switch to Background-Only Mode");
    [sheet addAction:[UIAlertAction actionWithTitle:toggleTitle
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        // 保存新的模式并发送广播，卡片视图立刻刷新生效
        apca_setBackgroundOnlyMode(safeID, !bgOnly);
        [[NSNotificationCenter defaultCenter] postNotificationName:kAPCACardArtDidChangeNotification object:nil];
    }]];

    // 选项 3：删除当前卡的自定义图片，恢复系统默认卡面
    [sheet addAction:[UIAlertAction actionWithTitle:apca_L(@"🔄 恢复默认卡面", @"Reset to Default Artwork")
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *action) {
        apca_removeImageForCardID(safeID);
        [[NSNotificationCenter defaultCenter] postNotificationName:kAPCACardArtDidChangeNotification object:nil];
    }]];

    // 选项 4：取消
    [sheet addAction:[UIAlertAction actionWithTitle:apca_L(@"取消", @"Cancel")
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];

    // 兼容 iPad 弹窗锚点，避免在宽屏设备上崩溃
    if (sheet.popoverPresentationController) {
        sheet.popoverPresentationController.sourceView = faceView;
        sheet.popoverPresentationController.sourceRect = CGRectMake(faceView.bounds.size.width / 2.0,
                                                                    faceView.bounds.size.height / 2.0,
                                                                    1.0, 1.0);
    }

    // 弹出菜单
    [vc presentViewController:sheet animated:YES completion:nil];
}

// 调起 iOS 原生 PHPickerViewController 相册选择器（在独立隐私进程中选图，不需要钱包拥有相册权限）
- (void)openPhotoPicker {
    if (!self.presenterVC) return;
    // 配置只允许选 1 张静态图片
    PHPickerConfiguration *config = [[PHPickerConfiguration alloc] init];
    config.filter = [PHPickerFilter imagesFilter];
    config.selectionLimit = 1;

    // 初始化选择器并设置自己为代理
    PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:config];
    picker.delegate = self;
    [self.presenterVC presentViewController:picker animated:YES completion:nil];
}

// PHPickerViewController 代理回调：用户选完图片或点取消时触发
- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    // 先关闭相册选择器界面
    [picker dismissViewControllerAnimated:YES completion:nil];

    // 取出第一张结果；如果用户点了取消，results 为空，直接返回
    PHPickerResult *result = results.firstObject;
    if (!result) return;

    NSString *targetCardID = self.activeCardID;
    // 检查提供者是否支持读取为 UIImage
    if ([result.itemProvider canLoadObjectOfClass:[UIImage class]]) {
        // 异步读取选中的图片
        [result.itemProvider loadObjectOfClass:[UIImage class]
                             completionHandler:^(__kindof id<NSItemProviderReading> _Nullable object, NSError * _Nullable error) {
            // 校验读取结果确实是 UIImage
            if (![object isKindOfClass:[UIImage class]]) return;
            UIImage *pickedImage = (UIImage *)object;

            // 保存到本地（内部会自动缩放到合适分辨率并清除旧缓存）
            BOOL savedToShared = NO;
            BOOL ok = apca_saveImageForCardID(pickedImage, targetCardID, &savedToShared);

            // 回到主线程发送刷新广播，卡面会在 0.1 秒内直接变成新图片！
            dispatch_async(dispatch_get_main_queue(), ^{
                if (ok) {
                    [[NSNotificationCenter defaultCenter] postNotificationName:kAPCACardArtDidChangeNotification object:nil];
                } else if (self.presenterVC) {
                    // 如果极少见情况下读写失败，给用户一个明确提示
                    UIAlertController *errAlert = [UIAlertController
                        alertControllerWithTitle:apca_L(@"保存失败", @"Save Failed")
                                         message:apca_L(@"无法写入卡面图片目录，请检查越狱文件权限。", @"Unable to write card artwork directory. Please check file permissions.")
                                  preferredStyle:UIAlertControllerStyleAlert];
                    [errAlert addAction:[UIAlertAction actionWithTitle:apca_L(@"好", @"OK") style:UIAlertActionStyleDefault handler:nil]];
                    [self.presenterVC presentViewController:errAlert animated:YES completion:nil];
                }
            });
        }];
    }
}

@end

// =============================================================================
// 第五部分：Logos Hook 入口 —— 拦截 PassKitUI 的卡面正面视图 PKPassFrontFaceView
// =============================================================================

// 拦截卡片正面视图类 PKPassFrontFaceView（无论在“钱包”App 还是双击电源键 Apple Pay 弹窗中都用这个类）
%hook PKPassFrontFaceView

// 当卡片视图被添加到窗口上准备显示时调用
- (void)didMoveToWindow {
    // 先调用系统原方法
    %orig;

    // 如果当前视图还没被移出窗口，且还没绑过手势与通知（用关联对象检查避免反复添加）
    if (self.window && !objc_getAssociatedObject(self, kAPCAHookedKey)) {
        // 打上已初始化标记
        objc_setAssociatedObject(self, kAPCAHookedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

        // 仅在系统「钱包」App（com.apple.Passbook）内启用双指点按换卡面菜单（避免双击侧边键付款弹窗误触）
        NSString *bundleID = [NSBundle mainBundle].bundleIdentifier;
        if ([bundleID isEqualToString:@"com.apple.Passbook"]) {
            // 创建双指轻点手势识别器
            UITapGestureRecognizer *twoFingerTap = [[UITapGestureRecognizer alloc]
                initWithTarget:self
                        action:@selector(apca_handleTwoFingerTap:)];
            // 设置必须两根手指同时轻点才触发，完全不影响单指点开卡片或滑动
            twoFingerTap.numberOfTouchesRequired = 2;
            [self addGestureRecognizer:twoFingerTap];
        }

        // 监听换图广播通知：一旦用户换了图或改了模式，立刻触发 apca_refreshArt 刷新自己
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(apca_refreshArt)
                                                     name:kAPCACardArtDidChangeNotification
                                                   object:nil];
    }

    // 如果是在双击电源键弹出的 Apple Pay 进程里显示，清空一次内存缓存以同步你在“钱包”里刚换的新卡面
    if (self.window && ![[NSBundle mainBundle].bundleIdentifier isEqualToString:@"com.apple.Passbook"]) {
        apca_clearCache();
    }

    // 视图上屏时立刻应用自定义卡面
    apca_applyCustomArt(self);
}

// 每次卡片尺寸或子视图发生排版变化时都会触发（例如卡片从叠放状态点开放大成全屏卡片时）
- (void)layoutSubviews {
    // 先让苹果系统完成原本的卡片内部排版
    %orig;
    // 紧接着同步调整我们贴上去的卡面图层尺寸和前后层级
    apca_applyCustomArt(self);
}

// %new：给 PKPassFrontFaceView 动态注入双指轻点回调方法
%new
- (void)apca_handleTwoFingerTap:(UITapGestureRecognizer *)gr {
    // 只在手势确认识别成功时弹出菜单
    if (gr.state != UIGestureRecognizerStateEnded) return;
    // 找到当前所在的页面控制器
    UIViewController *vc = apca_nearestViewController(self);
    // 呼出“选图 / 切换模式 / 恢复默认”菜单
    [[APCAPickerHelper shared] presentMenuForFaceView:self fromViewController:vc];
}

// %new：给 PKPassFrontFaceView 动态注入即时刷新方法
%new
- (void)apca_refreshArt {
    // 重新读取图片和模式并刷新图层
    apca_applyCustomArt(self);
}

// 结束对 PKPassFrontFaceView 的 Hook
%end
