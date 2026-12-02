// DKGlassTabBarLegacy.m — 低系统（iOS 14~25）上的自绘悬浮玻璃底栏。
//
// 为什么必须自绘：iOS 26 的悬浮底栏不是「一条带模糊的横条」，而是 UITabBar 内部换成了
// 胶囊 platter + 收缩底板的新渲染管线，材质由 platter.glassEffect 决定。iOS 25 及以下
// 既没有 _UITabBarPlatterView，也没有 glassEffect，镜像不出任何东西，只能自己画。
//
// 复用的部分：图标模板（DKTabBarIcons）、拍摄图标（DKPlusIcon）、样式与移除档位
// （DKTabBarAppearance / DKTabBarRemoval）、伪液态渲染（DKGlassCompat）。
// 不复用的部分：原生的 items 镜像与几何测量——那套全是围绕 platter 写的，这里用不上。

#import "DKGlassTabBarLegacy.h"

#import "DKAdjustRange.h"
#import "DKAudioVisualizer.h"
#import "DKGlassCompat.h"
#import "DKGlassGuard.h"
#import "DKKeys.h"
#import "DKPlusIcon.h"
#import "DKTabBarAppearance.h"
#import "DKTabBarCollapse.h"
#import "DKTabBarIcons.h"
#import "DKTabBarRemoval.h"
#import "DKUtils.h"
#import "DKViewAdjust.h"
#import "DouyinHeaders.h"

#import <math.h>
#import <objc/message.h>
#import <objc/runtime.h>

#pragma mark - 常量

// 拍摄按钮的 type，不参与 selectedIndex（与原生路径同口径）。
static const long long kDKLegacyPlusType = 2;
// 胶囊几何。
static const CGFloat kDKLegacyCapsulePadH = 12.0;   // 胶囊左右内边距
static const CGFloat kDKLegacyItemPadH = 9.0;       // 单项左右内边距
static const CGFloat kDKLegacyCapsuleHeight = 56.0; // 默认胶囊高
static const CGFloat kDKLegacyBottomInset = 6.0;    // 胶囊底边距底栏内容区底部
static const CGFloat kDKLegacyPlusGap = 10.0;       // 胶囊与拍摄圆键的间隙
static const CGFloat kDKLegacyIconSide = 24.0;
static const CGFloat kDKLegacyIconTextSide = 22.0;
static const CGFloat kDKLegacyIconTextGap = 3.0;
static const CGFloat kDKLegacyTitleFontSize = 10.0;
static const CGFloat kDKLegacyBadgeHeight = 14.0;

static NSString *const kDKLegacyBadgeContainerClass = @"AWENormalModeTabBarBadgeContainerView";
static NSString *const kDKLegacyBadgeClass = @"DUXBadge";
static NSString *const kDKLegacyPlusClickSelector = @"plusTabBarButtonDidClick:";
static NSString *const kDKLegacyTabClickSelector =
    @"tabBarButtonDidTouchUpInside:gestureRecognizer:";

#pragma mark - 状态

static UIView *gLegacyBar = nil;                 // 挂在抖音底栏里的整组容器
static UIVisualEffectView *gLegacyCapsule = nil; // 胶囊玻璃
static UIView *gLegacyItemsRow = nil;            // 胶囊里的项目行
static UIVisualEffectView *gLegacyPlusKey = nil; // 拍摄圆键
static UIImageView *gLegacyPlusIcon = nil;
static UIView *gLegacyPlusAccent = nil;
static UIButton *gLegacyPlusHit = nil;

static NSMutableArray<UIView *> *gLegacyItemViews = nil;
static NSArray *gLegacyButtons = nil;            // 本帧镜像的抖音按钮（与 itemViews 同序）
static NSArray<NSNumber *> *gLegacyKinds = nil;  // 对应的 validIndex
static NSArray *gLegacyTitles = nil;
static NSString *gLegacySignature = nil;
static __weak UIView *gLegacyHostBar = nil;      // 抖音底栏实例

static UIUserInterfaceStyle gLegacyStyle = UIUserInterfaceStyleUnspecified;
static BOOL gLegacyInkLight = NO;                // 页底偏亮 → 内容用黑
static BOOL gLegacyCollapsed = NO;               // 动态收缩：胶囊蜷成一颗圆键

// 拍摄圆键的点击入口：UIButton 要一个对象当 target，这里只负责转调。
@interface DKLegacyTapProxy : NSObject
@end

static DKLegacyTapProxy *gLegacyTapProxy = nil;

@interface DKLegacyTapProxy ()
- (void)handlePlus;
@end

#pragma mark - 小工具

static id DKLegacyValue(id object, NSString *key) {
    if (!object || key.length == 0) return nil;
    @try {
        return [object valueForKey:key];
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static BOOL DKLegacyPrefOn(void) {
    return DKGlassEnhancedAvailable() && DKPrefBool(DKKeyGlassTabBar);
}

static BOOL DKLegacyUsesClear(void) {
    return DKGlassEnhancedAvailable() && DKPrefBool(DKKeyGlassTabBarClear);
}

// 拍摄圆键是否该出现。原生路径靠把按钮 hidden 掉实现移除，self-drawn 这层看不到那个 hidden，
// 必须自己读同一份设置，否则用户在「移除底栏项目」里去掉拍摄，圆键还挂在那儿。
static BOOL DKLegacyPlusWanted(void) {
    if (DKPrefBool(DKKeyHidePlusButton)) return NO;
    NSString *key = [DKKeyBottomBarHidePrefix stringByAppendingString:@"homepage_publish"];
    return !DKPrefBool(key);
}

// 缩放下限钳到 1%，避免 0 缩放产生不可逆变换。
static CGFloat DKLegacyScale(NSString *key) {
    return MAX(DKAdjustValue(key), 1) / 100.0;
}

static UILabel *DKLegacyLabel(UIView *button) {
    // innerView.label 在各版本里位置固定，取不到再退到按钮自身的 accessibilityLabel。
    id inner = DKLegacyValue(button, @"innerView");
    UIView *label = DKLegacyValue(inner, @"label");
    if ([label isKindOfClass:UILabel.class]) return (UILabel *)label;

    // 39.x 与 41.x 之间 innerView 换过包装层，扫一层子视图兜底。
    for (UIView *sub in button.subviews) {
        if ([sub isKindOfClass:UILabel.class]) return (UILabel *)sub;
        for (UIView *deep in sub.subviews) {
            if ([deep isKindOfClass:UILabel.class]) return (UILabel *)deep;
        }
    }
    return nil;
}

static NSString *DKLegacyButtonTitle(UIView *button) {
    UILabel *label = DKLegacyLabel(button);
    if (label.text.length > 0) return label.text;
    NSString *text = DKLegacyValue(DKLegacyValue(button, @"innerView"), @"currentTitleText");
    if (text.length > 0) return text;
    return button.accessibilityLabel.length > 0 ? button.accessibilityLabel : nil;
}

static UIColor *DKLegacyButtonTitleColor(UIView *button) {
    return DKLegacyLabel(button).textColor;
}

static UITabBarController *DKLegacyController(UIView *view) {
    for (UIResponder *responder = view.nextResponder; responder; responder = responder.nextResponder) {
        if ([responder isKindOfClass:UITabBarController.class]) return (UITabBarController *)responder;
    }
    return nil;
}

// tabBarButtons 取不到时的兜底：直接扫子树里抖音的底栏按钮，按 x 排序还原视觉顺序。
// 39.7 与 41.3 之间这个 KVC 键曾经改过一次归属，硬依赖它会整条底栏消失。
static void DKLegacyCollectButtons(UIView *root, NSMutableArray<UIView *> *out, NSUInteger depth) {
    if (depth > 6) return;
    Class elementClass = NSClassFromString(@"AWETabBarElementButton");
    for (UIView *sub in root.subviews) {
        if (elementClass && [sub isKindOfClass:elementClass]) {
            [out addObject:sub];
            continue;
        }
        DKLegacyCollectButtons(sub, out, depth + 1);
    }
}

static NSArray<UIView *> *DKLegacyButtonsFor(UIView *douyinBar) {
    NSArray *buttons = DKLegacyValue(douyinBar, @"tabBarButtons");
    if ([buttons isKindOfClass:NSArray.class] && buttons.count > 0) return buttons;

    NSMutableArray<UIView *> *scanned = [NSMutableArray array];
    DKLegacyCollectButtons(douyinBar, scanned, 0);
    if (scanned.count == 0) return @[];
    [scanned sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
        CGRect fa = [a convertRect:a.bounds toView:douyinBar];
        CGRect fb = [b convertRect:b.bounds toView:douyinBar];
        if (fa.origin.x < fb.origin.x) return NSOrderedAscending;
        if (fa.origin.x > fb.origin.x) return NSOrderedDescending;
        return NSOrderedSame;
    }];
    return scanned;
}

static NSString *DKLegacyBadgeText(UIView *button) {
    for (UIView *container in button.subviews) {
        if (![NSStringFromClass(container.class) isEqualToString:kDKLegacyBadgeContainerClass]) continue;
        if (container.isHidden || container.alpha < 0.01) continue;
        for (UIView *candidate in container.subviews) {
            if (![NSStringFromClass(candidate.class) isEqualToString:kDKLegacyBadgeClass]) continue;
            if (candidate.isHidden || candidate.alpha < 0.01 || CGRectIsEmpty(candidate.bounds)) continue;
            NSString *text = DKLegacyValue(candidate, @"badgeText");
            if (text.length > 0) return text;
            unsigned long long count = [DKLegacyValue(candidate, @"badgeNumber") unsignedLongLongValue];
            return count > 0 ? @(count).stringValue : @"";
        }
    }
    return nil;
}

#pragma mark - 单项视图

@interface DKLegacyItemView : UIView
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIView *badgeView;
@property (nonatomic, strong) UILabel *badgeLabel;
@property (nonatomic, strong) UIButton *hit;
@property (nonatomic, assign) BOOL selectedItem;
@property (nonatomic, assign) CGFloat naturalWidth;
- (void)dkLegacyTap:(UIButton *)sender;
@end

@implementation DKLegacyItemView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;

    _iconView = [[UIImageView alloc] init];
    _iconView.contentMode = UIViewContentModeScaleAspectFit;
    _iconView.userInteractionEnabled = NO;
    [self addSubview:_iconView];

    _titleLabel = [[UILabel alloc] init];
    _titleLabel.font = [UIFont systemFontOfSize:kDKLegacyTitleFontSize weight:UIFontWeightSemibold];
    _titleLabel.textAlignment = NSTextAlignmentCenter;
    _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _titleLabel.userInteractionEnabled = NO;
    [self addSubview:_titleLabel];

    _badgeView = [[UIView alloc] init];
    _badgeView.backgroundColor = UIColor.systemRedColor;
    _badgeView.layer.cornerCurve = kCACornerCurveContinuous;
    _badgeView.hidden = YES;
    _badgeView.userInteractionEnabled = NO;
    [self addSubview:_badgeView];

    _badgeLabel = [[UILabel alloc] init];
    _badgeLabel.font = [UIFont systemFontOfSize:9.0 weight:UIFontWeightBold];
    _badgeLabel.textColor = UIColor.whiteColor;
    _badgeLabel.textAlignment = NSTextAlignmentCenter;
    [_badgeView addSubview:_badgeLabel];

    _hit = [UIButton buttonWithType:UIButtonTypeCustom];
    [self addSubview:_hit];

    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];

    CGRect bounds = self.bounds;
    CGFloat width = CGRectGetWidth(bounds);
    CGFloat height = CGRectGetHeight(bounds);

    BOOL hasIcon = self.iconView.image != nil;
    // 收缩态文字被藏起来，必须按「没有文字」排版，否则图标会被顶到上半截。
    BOOL hasText = self.titleLabel.text.length > 0 && !self.titleLabel.hidden;
    // 图标在上、文字在下，与抖音原生底栏一致；只有文字时按单行居中。
    CGFloat iconSide = self.selectedItem ? kDKLegacyIconSide : kDKLegacyIconTextSide;
    CGFloat textHeight = hasText ? ceil(self.titleLabel.font.lineHeight) : 0.0;
    CGFloat contentHeight = iconSide + (hasText ? kDKLegacyIconTextGap + textHeight : 0.0);
    CGFloat top = (height - contentHeight) / 2.0;

    if (hasIcon) {
        self.iconView.frame = CGRectMake((width - iconSide) / 2.0, top, iconSide, iconSide);
        if (hasText) {
            self.titleLabel.frame = CGRectMake(0.0, CGRectGetMaxY(self.iconView.frame) + kDKLegacyIconTextGap,
                                               width, textHeight);
        } else {
            self.titleLabel.frame = CGRectZero;
        }
    } else {
        self.iconView.frame = CGRectZero;
        self.titleLabel.frame = CGRectMake(0.0, (height - textHeight) / 2.0, width, textHeight);
    }

    // 收缩态的红点由「收缩后不显示未读红点」决定；未勾选时仍叠在圆键右上角。
    BOOL hideBadge = self.titleLabel.hidden && DKPrefBool(DKKeyGlassTabBarCollapseHideDot);
    self.badgeView.hidden = (self.badgeLabel.text.length == 0) || hideBadge;
    if (!self.badgeView.hidden) {
        CGFloat textWidth = ceil([self.badgeLabel sizeThatFits:CGSizeMake(width, kDKLegacyBadgeHeight)].width);
        CGFloat badgeWidth = MAX(kDKLegacyBadgeHeight, textWidth + 8.0);
        CGFloat badgeX = CGRectGetMaxX(self.iconView.frame) - 4.0;
        if (!hasIcon) badgeX = width - badgeWidth + 2.0;
        self.badgeView.frame = CGRectMake(badgeX, MAX(top - 4.0, 0.0), badgeWidth, kDKLegacyBadgeHeight);
        self.badgeView.layer.cornerRadius = kDKLegacyBadgeHeight / 2.0;
        self.badgeLabel.frame = self.badgeView.bounds;
    }

    self.hit.frame = bounds;
}

// 点击入口挂在 item 上，通过 tag 找回抖音按钮。target 转发由 DKLegacyTapProxy 处理。
- (void)dkLegacyTap:(UIButton *)sender {
    // 收缩态整颗圆键只做一件事：展开底栏。直接切页会让圆键看起来没反应。
    if (gLegacyCollapsed) {
        DKGlassTabBarLegacySetCollapsed(NO);
        return;
    }
    NSUInteger index = (NSUInteger)sender.tag;
    if (index >= gLegacyButtons.count) return;
    UIView *button = gLegacyButtons[index];
    UITabBarController *controller = gLegacyHostBar ? DKLegacyController(gLegacyHostBar) : nil;
    SEL selector = NSSelectorFromString(kDKLegacyTabClickSelector);
    if (!controller || ![controller respondsToSelector:selector]) return;
    id gesture = DKLegacyValue(button, @"singleTapGes");
    if (!gesture) {
        // 属性读不到时退回按钮自己识别到的手势，避免回调收到 nil 后按空手势处理。
        for (UIGestureRecognizer *candidate in button.gestureRecognizers) {
            if ([candidate isKindOfClass:UITapGestureRecognizer.class]) { gesture = candidate; break; }
        }
    }
    ((void (*)(id, SEL, id, id))objc_msgSend)(controller, selector, button, gesture);
}

@end

#pragma mark - 主题

// 抖音把 window 的 override 恒设为浅色，真实明暗只能取场景 trait。
static UIUserInterfaceStyle DKLegacyResolvedStyle(UIView *host) {
    UIUserInterfaceStyle style = host.window.windowScene.traitCollection.userInterfaceStyle;
    if (style == UIUserInterfaceStyleUnspecified) style = host.traitCollection.userInterfaceStyle;
    return style == UIUserInterfaceStyleUnspecified ? UIUserInterfaceStyleLight : style;
}

// 内容取色：优先读抖音选中按钮的文字色（它跟着视频明暗自适应），拿不到再按场景 trait。
static BOOL DKLegacyInkIsLight(NSArray *buttons, NSInteger selectedIndex, UIUserInterfaceStyle style) {
    for (UIView *button in buttons) {
        if (![button isKindOfClass:UIView.class] || button.isHidden) continue;
        if ([DKLegacyValue(button, @"type") longLongValue] == kDKLegacyPlusType) continue;
        if ([DKLegacyValue(button, @"validIndex") integerValue] != selectedIndex) continue;
        UIColor *color = DKLegacyButtonTitleColor(button);
        if (!color) break;
        UIColor *resolved = [color resolvedColorWithTraitCollection:
            [UITraitCollection traitCollectionWithUserInterfaceStyle:style]];
        if (CGColorGetAlpha(resolved.CGColor) < 0.5) break;
        return DKGlassColorIsInk(resolved);
    }
    return style == UIUserInterfaceStyleLight;
}

static UIColor *DKLegacyInkColor(BOOL selected, BOOL lightBackground) {
    // 清透档现在是「中性模糊 + 极淡暗底」，压在视频上也偏暗，白字才是正确取色。
    // 只有磨砂档才跟随页面明暗翻转。
    if (DKLegacyUsesClear()) lightBackground = NO;
    CGFloat white = lightBackground ? 0.0 : 1.0;
    return [UIColor colorWithWhite:white alpha:(selected ? 1.0 : 0.62)];
}

// 清透档不再强制浅色外观：材质是中性的，装饰配比按页面明暗走才不出错。
static UIUserInterfaceStyle DKLegacyGlassStyle(void) {
    return gLegacyStyle;
}

#pragma mark - 建立

static UIVisualEffectView *DKLegacyMakeGlass(UIView *host) {
    UIVisualEffectView *glass = [[UIVisualEffectView alloc] initWithEffect:nil];
    // 必须可交互：图标、文字与点击层都挂在 contentView 里，关掉后整条胶囊点不动。
    glass.userInteractionEnabled = YES;
    glass.backgroundColor = UIColor.clearColor;
    DKGlassApply(glass, DKLegacyUsesClear(), DKLegacyResolvedStyle(host), NO, nil, 0.0, YES);
    return glass;
}

static void DKLegacyBuild(UIView *host) {
    gLegacyBar = [[UIView alloc] initWithFrame:CGRectZero];
    gLegacyBar.backgroundColor = UIColor.clearColor;
    gLegacyBar.autoresizingMask = UIViewAutoresizingNone;

    gLegacyCapsule = DKLegacyMakeGlass(host);
    [gLegacyBar addSubview:gLegacyCapsule];

    gLegacyItemsRow = [[UIView alloc] initWithFrame:CGRectZero];
    gLegacyItemsRow.userInteractionEnabled = YES;
    [gLegacyCapsule.contentView addSubview:gLegacyItemsRow];

    gLegacyPlusKey = DKLegacyMakeGlass(host);
    [gLegacyBar addSubview:gLegacyPlusKey];

    gLegacyPlusAccent = [[UIView alloc] initWithFrame:CGRectZero];
    gLegacyPlusAccent.userInteractionEnabled = NO;
    gLegacyPlusAccent.hidden = YES;
    [gLegacyPlusKey.contentView addSubview:gLegacyPlusAccent];

    gLegacyPlusIcon = [[UIImageView alloc] initWithFrame:CGRectZero];
    gLegacyPlusIcon.contentMode = UIViewContentModeScaleAspectFit;
    gLegacyPlusIcon.userInteractionEnabled = NO;
    [gLegacyPlusKey.contentView addSubview:gLegacyPlusIcon];

    gLegacyPlusHit = [UIButton buttonWithType:UIButtonTypeCustom];
    if (!gLegacyTapProxy) gLegacyTapProxy = [[DKLegacyTapProxy alloc] init];
    [gLegacyPlusHit addTarget:gLegacyTapProxy action:@selector(handlePlus)
             forControlEvents:UIControlEventTouchUpInside];
    [gLegacyPlusKey.contentView addSubview:gLegacyPlusHit];

    gLegacyItemViews = [NSMutableArray array];
}

#pragma mark - 项目同步

// 取图标：优先内置模板（首页/朋友/商城/消息/我），没有就回落到抖音按钮里的图。
static UIImage *DKLegacyIconFor(UIView *button, NSString *tabID, BOOL selected, CGFloat side) {
    if (tabID && DKTabBarHasIcon(tabID)) return DKTabBarIconTemplate(tabID, selected, side);
    for (UIView *sub in button.subviews) {
        if (![sub isKindOfClass:UIImageView.class]) continue;
        UIImage *image = ((UIImageView *)sub).image;
        if (!image) continue;
        return [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    }
    return nil;
}

static DKLegacyItemView *DKLegacyEnsureItem(NSUInteger index) {
    while (gLegacyItemViews.count <= index) {
        DKLegacyItemView *item = [[DKLegacyItemView alloc] initWithFrame:CGRectZero];
        [gLegacyItemsRow addSubview:item];
        [gLegacyItemViews addObject:item];
    }
    return (DKLegacyItemView *)gLegacyItemViews[index];
}

static void DKLegacyTrimItems(NSUInteger count) {
    while (gLegacyItemViews.count > count) {
        UIView *last = gLegacyItemViews.lastObject;
        [last removeFromSuperview];
        [gLegacyItemViews removeLastObject];
    }
}

// 返回值表示项目是否真的重建过（重建才需要重新出图，出图不便宜）。
static BOOL DKLegacySyncItems(UIView *host, NSArray *buttons, UITabBarController *controller) {
    NSMutableArray *visible = [NSMutableArray array];
    NSMutableArray<NSNumber *> *kinds = [NSMutableArray array];
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    NSMutableString *signature = [NSMutableString stringWithFormat:@"style%ld|", (long)DKTabBarCurrentStyle()];

    for (UIView *button in buttons) {
        if (![button isKindOfClass:UIView.class]) continue;
        // 源按钮的 opacity 会被本功能置零，不能当存在性判据。
        if (button.isHidden || !button.superview) continue;
        if ([DKLegacyValue(button, @"type") longLongValue] == kDKLegacyPlusType) continue;
        NSString *title = DKLegacyButtonTitle(button);
        if (title.length == 0) continue;
        if (DKTabBarRemovalHides(button)) continue;

        NSString *tabID = DKTabBarButtonTabID(button);
        // 用户给这个 tab 起过自定义名字就用它，与原生路径同一口径。
        NSString *custom = tabID ? DKTabBarCustomTitle(tabID) : nil;
        if (custom.length > 0) title = custom;

        [visible addObject:button];
        // validIndex 取不到时退回顺序下标，避免多颗按钮都落到 0 让选中态串台。
        NSNumber *validIndex = DKLegacyValue(button, @"validIndex");
        [kinds addObject:@(validIndex ? validIndex.integerValue : (NSInteger)visible.count - 1)];
        [titles addObject:title];
        [signature appendFormat:@"%@:%@:%ld|", title, tabID ?: @"-", (long)[kinds.lastObject integerValue]];
    }

    if (visible.count == 0) return NO;

    gLegacyButtons = visible;
    gLegacyKinds = kinds;
    gLegacyTitles = titles;

    BOOL rebuilt = ![signature isEqualToString:gLegacySignature];
    gLegacySignature = [signature copy];

    DKLegacyTrimItems(visible.count);

    BOOL lightBg = gLegacyInkLight;
    NSInteger selectedIndex = (NSInteger)controller.selectedIndex;
    for (NSUInteger i = 0; i < visible.count; i++) {
        UIView *button = visible[i];
        NSString *title = titles[i];
        NSString *tabID = DKTabBarButtonTabID(button);
        NSInteger kind = kinds[i].integerValue;
        BOOL selected = (kind == selectedIndex);

        DKLegacyItemView *item = DKLegacyEnsureItem(i);
        // 选中态变化也要换图（实心/线框两套），签名里只放标题与 tabID 看不出来。
        BOOL selectionChanged = (item.selectedItem != selected);
        item.selectedItem = selected;
        item.titleLabel.text = title;
        item.titleLabel.textColor = DKLegacyInkColor(selected, lightBg);

        if (rebuilt || selectionChanged || item.iconView.image == nil) {
            CGFloat side = selected ? kDKLegacyIconSide : kDKLegacyIconTextSide;
            UIImage *icon = DKLegacyIconFor(button, tabID, selected, side);
            item.iconView.image = [icon imageWithTintColor:DKLegacyInkColor(selected, lightBg)
                                            renderingMode:UIImageRenderingModeAlwaysOriginal];
        }

        NSString *badge = DKLegacyBadgeText(button);
        item.badgeLabel.text = badge;
        item.badgeLabel.hidden = (badge.length == 0);

        // 点击转发：复用抖音自己的回调，直接改 selectedIndex 不会切页。
        [item.hit removeTarget:nil action:NULL forControlEvents:UIControlEventAllEvents];
        item.hit.tag = i;
        [item.hit addTarget:item action:@selector(dkLegacyTap:) forControlEvents:UIControlEventTouchUpInside];

        // 自然宽度：图标与文字取大者，两侧留内边距。
        CGSize textSize = [title sizeWithAttributes:@{ NSFontAttributeName: item.titleLabel.font }];
        CGFloat contentWidth = MAX(kDKLegacyIconSide, ceil(textSize.width));
        item.naturalWidth = contentWidth + kDKLegacyItemPadH * 2.0;

        [item setNeedsLayout];
    }

    return rebuilt;
}

// 点击入口挂在 item 上，通过 index 找回抖音按钮。
static void DKLegacyTapPlus(UIView *host) {
    UITabBarController *controller = DKLegacyController(host);
    UIView *plus = nil;
    for (UIView *button in gLegacyButtons ?: @[]) {
        if ([DKLegacyValue(button, @"type") longLongValue] == kDKLegacyPlusType) { plus = button; break; }
    }
    if (!plus && gLegacyHostBar) {
        for (UIView *button in DKLegacyButtonsFor(gLegacyHostBar)) {
            if ([DKLegacyValue(button, @"type") longLongValue] == kDKLegacyPlusType) { plus = button; break; }
        }
    }
    SEL selector = NSSelectorFromString(kDKLegacyPlusClickSelector);
    if (controller && plus && [controller respondsToSelector:selector]) {
        ((void (*)(id, SEL, id))objc_msgSend)(controller, selector, plus);
    }
}

#pragma mark - 拍摄图标

static void DKLegacySyncPlusIcon(void) {
    DKPlusStyle style = DKPlusCurrentStyle();
    if (style == DKPlusStyleCustom) {
        gLegacyPlusAccent.hidden = YES;
        gLegacyPlusIcon.image = DKPlusIconCustom();
        return;
    }
    CGFloat side = CGRectGetWidth(gLegacyPlusKey.bounds) * 0.46;
    if (style == DKPlusStyleCamera) {
        gLegacyPlusAccent.hidden = YES;
        gLegacyPlusIcon.image = [DKTabBarCameraTemplate(side)
            imageWithTintColor:DKLegacyInkColor(YES, gLegacyInkLight)
               renderingMode:UIImageRenderingModeAlwaysOriginal];
        return;
    }
    // 默认样式：沿用抖音拍摄按钮自带的图标，模板化后按当前极性着色。
    UIImage *source = nil;
    if (gLegacyHostBar) {
        for (UIView *button in DKLegacyButtonsFor(gLegacyHostBar)) {
            if ([DKLegacyValue(button, @"type") longLongValue] != kDKLegacyPlusType) continue;
            for (UIView *sub in ((UIView *)button).subviews) {
                if (![sub isKindOfClass:UIImageView.class]) continue;
                if (((UIImageView *)sub).image) { source = ((UIImageView *)sub).image; break; }
            }
            break;
        }
    }
    if (!source) source = DKTabBarCameraTemplate(side);
    gLegacyPlusAccent.hidden = YES;
    gLegacyPlusIcon.image = [source imageWithTintColor:DKLegacyInkColor(YES, gLegacyInkLight)
                                         renderingMode:UIImageRenderingModeAlwaysOriginal];
}

#pragma mark - 布局

static void DKLegacyLayout(UIView *host, NSUInteger count) {
    CGRect hostBounds = host.bounds;
    CGFloat hostWidth = CGRectGetWidth(hostBounds);
    CGFloat hostHeight = CGRectGetHeight(hostBounds);
    if (hostWidth <= 0.0 || hostHeight <= 0.0) return;

    CGFloat heightScale = DKLegacyScale(DKKeyGlassTabBarCapsuleHeight);
    CGFloat lengthScale = DKLegacyScale(DKKeyGlassTabBarCapsuleLength);
    CGFloat plusScale = DKLegacyScale(DKKeyGlassTabBarPlusSize);

    CGFloat capsuleHeight = kDKLegacyCapsuleHeight * heightScale;
    CGFloat plusDiameter = capsuleHeight * plusScale;

    // 项目总宽：等宽（取最大自然宽），保证选中切换时胶囊不跳。
    CGFloat itemWidth = 0.0;
    for (DKLegacyItemView *item in gLegacyItemViews) itemWidth = MAX(itemWidth, item.naturalWidth);
    CGFloat naturalWidth = itemWidth * count + kDKLegacyCapsulePadH * 2.0;

    CGFloat groupHeight = MAX(capsuleHeight, plusDiameter);
    // 拍摄键被移除时整组只剩胶囊：不能再留那段间隙，否则胶囊会被系统性地偏左。
    BOOL showPlus = DKLegacyPlusWanted();
    CGFloat plusSpan = showPlus ? (kDKLegacyPlusGap + plusDiameter) : 0.0;

    // 「底栏宽度」：50% 贴合内容的自然宽，100% 铺满整条底栏。
    // 有拍摄圆键时先给它让出右侧那一份，胶囊铺到圆键左边为止；圆键移除后真正贴满两侧。
    CGFloat fullWidth = MAX(hostWidth - plusSpan, naturalWidth);
    CGFloat progress = MAX(0.0, MIN(1.0, (lengthScale - 0.5) * 2.0));
    CGFloat expandedWidth = naturalWidth + (fullWidth - naturalWidth) * progress;

    // 动态收缩：胶囊蜷成一颗正圆，只留选中项的图标，拍摄圆键一起退场。
    BOOL collapsed = gLegacyCollapsed && count > 0;
    CGFloat capsuleWidth = collapsed ? capsuleHeight : expandedWidth;
    CGFloat groupWidth = capsuleWidth + (collapsed ? 0.0 : plusSpan);

    // 纵向：贴在安全区之上。宿主自身若已吃掉安全区，safeAreaInsets.bottom 为 0。
    CGFloat safeBottom = MAX(host.safeAreaInsets.bottom, 0.0);
    CGFloat groupBottom = hostHeight - safeBottom - kDKLegacyBottomInset;
    if (groupBottom < groupHeight) groupBottom = hostHeight - kDKLegacyBottomInset;

    CGFloat groupX = (hostWidth - groupWidth) / 2.0;
    if (collapsed) {
        // 收缩态贴到档位指定的位置，留一点边距免得圆键压到屏幕边。
        const CGFloat margin = 16.0;
        DKTabBarCollapseSide side = DKTabBarCollapseCurrentSide();
        if (side == DKTabBarCollapseSideLeft) {
            groupX = margin;
        } else if (side == DKTabBarCollapseSideRight) {
            groupX = hostWidth - groupWidth - margin;
        }
    }
    CGFloat groupY = groupBottom - groupHeight;

    // 容器只覆盖这颗胶囊加圆键这么大——铺满整条底栏会吞掉视频的双击与上滑手势。
    if (!CGRectEqualToRect(gLegacyBar.frame, CGRectMake(groupX, groupY, groupWidth, groupHeight))) {
        gLegacyBar.frame = CGRectMake(groupX, groupY, groupWidth, groupHeight);
    }

    CGFloat capsuleY = groupHeight - capsuleHeight;
    gLegacyCapsule.frame = CGRectMake(0.0, capsuleY, capsuleWidth, capsuleHeight);
    DKGlassApply(gLegacyCapsule, DKLegacyUsesClear(), DKLegacyGlassStyle(), NO, nil, capsuleHeight / 2.0, YES);

    // 项目行在胶囊内左右撑满，垂直居中。收缩态没有内边距，单个图标居中占满圆。
    CGRect rowFrame = collapsed ? gLegacyCapsule.bounds
                                : CGRectInset(gLegacyCapsule.bounds, kDKLegacyCapsulePadH, 0.0);
    if (!CGRectEqualToRect(gLegacyItemsRow.frame, rowFrame)) gLegacyItemsRow.frame = rowFrame;

    CGFloat slot = count > 0 ? CGRectGetWidth(rowFrame) / count : 0.0;
    for (NSUInteger i = 0; i < gLegacyItemViews.count; i++) {
        DKLegacyItemView *item = (DKLegacyItemView *)gLegacyItemViews[i];
        // 收缩态只保留选中项那颗图标，文字全部退场。
        BOOL visible = !collapsed || item.selectedItem;
        if (item.hidden == visible) item.hidden = !visible;
        if (item.titleLabel.hidden != collapsed) item.titleLabel.hidden = collapsed;

        CGRect frame = collapsed ? rowFrame : CGRectMake(slot * i, 0.0, slot, CGRectGetHeight(rowFrame));
        if (!CGRectEqualToRect(item.frame, frame)) item.frame = frame;
        [item setNeedsLayout];
    }

    // 拍摄圆键：与胶囊同底、右侧齐平。被移除或收缩时彻底不参与布局，也不吃触摸。
    BOOL showPlusNow = showPlus && !collapsed;
    if (showPlusNow) {
        CGFloat plusX = capsuleWidth + kDKLegacyPlusGap;
        CGFloat plusY = groupHeight - plusDiameter;
        gLegacyPlusKey.frame = CGRectMake(plusX, plusY, plusDiameter, plusDiameter);
        DKGlassApply(gLegacyPlusKey, DKLegacyUsesClear(), DKLegacyGlassStyle(), NO, nil, plusDiameter / 2.0, YES);

        CGFloat inset = plusDiameter * 0.26;
        CGRect iconFrame = CGRectInset(gLegacyPlusKey.bounds, inset, inset);
        gLegacyPlusIcon.frame = iconFrame;
        gLegacyPlusAccent.frame = iconFrame;
        gLegacyPlusHit.frame = gLegacyPlusKey.bounds;
    }
    if (gLegacyPlusKey.hidden == showPlusNow) gLegacyPlusKey.hidden = !showPlusNow;
    gLegacyPlusHit.userInteractionEnabled = showPlusNow;
}

#pragma mark - 动态收缩

BOOL DKGlassTabBarLegacyCollapsed(void) {
    return gLegacyCollapsed;
}

void DKGlassTabBarLegacySetCollapsed(BOOL collapsed) {
    if (gLegacyCollapsed == collapsed) return;
    gLegacyCollapsed = collapsed;
    UIView *host = gLegacyHostBar;
    if (!host || gLegacyItemViews.count == 0) return;
    NSUInteger count = gLegacyItemViews.count;
    // 只在几何上做形变动画：item 的 hidden 是离散值，跟着一起变正好。
    [UIView animateWithDuration:0.28 delay:0.0 usingSpringWithDamping:0.86 initialSpringVelocity:0.0
                        options:UIViewAnimationOptionBeginFromCurrentState
                              | UIViewAnimationOptionAllowUserInteraction
                     animations:^{ DKLegacyLayout(host, count); }
                     completion:nil];
    DKLegacySyncPlusIcon();
}

#pragma mark - 拍摄圆键点击

@implementation DKLegacyTapProxy

- (void)handlePlus {
    DKLegacyTapPlus(gLegacyHostBar);
}

@end

#pragma mark - 隐藏原生内容

// 只动内容，不动底栏自身的 hidden/alpha——那是抖音的显隐状态，自绘底栏靠继承跟随。
// 每帧都跑，写入必须先比较，值没变照写会反复重排。
static void DKLegacySetNativeVisible(UIView *host, NSArray *buttons, BOOL visible) {
    float opacity = visible ? 1.0f : 0.0f;

    NSArray *backdrops = @[ DKLegacyValue(host, @"backgroundView") ?: NSNull.null,
                            DKLegacyValue(host, @"awe_blurView") ?: NSNull.null,
                            DKLegacyValue(host, @"separatorLine") ?: NSNull.null,
                            DKLegacyValue(host, @"skinContainerView") ?: NSNull.null ];
    for (id backdrop in backdrops) {
        if (![backdrop isKindOfClass:UIView.class]) continue;
        CALayer *layer = ((UIView *)backdrop).layer;
        if (layer.opacity != opacity) layer.opacity = opacity;
    }

    for (id button in buttons) {
        if (![button isKindOfClass:UIView.class]) continue;
        UIView *view = button;
        if (view.layer.opacity != opacity) view.layer.opacity = opacity;
        // 抖音切首页键内容时对整颗按钮做 alpha 动画（fillMode both），写 model 值盖不住
        // presentation；全透明 mask 不随动画变化。
        if (DKAdjustFadeFactor(view) != opacity) DKAdjustFade(view, opacity, CGSizeZero);
        if (view.userInteractionEnabled != visible) view.userInteractionEnabled = visible;
    }
}

#pragma mark - 对外

BOOL DKGlassTabBarLegacyActive(void) {
    return DKGlassLiquidFallback() && DKLegacyPrefOn() && gLegacyBar != nil;
}

UIView *DKGlassTabBarLegacyCapsule(void) {
    return gLegacyCapsule;
}

UIView *DKGlassTabBarLegacyPlusKey(void) {
    return gLegacyPlusKey;
}

void DKGlassTabBarLegacyTeardown(void) {
    if (!gLegacyBar) {
        // 即使没建过，也要把可能残留的隐藏态还原。
        if (gLegacyHostBar) {
            DKLegacySetNativeVisible(gLegacyHostBar, DKLegacyButtonsFor(gLegacyHostBar), YES);
        }
        return;
    }
    UIView *host = gLegacyHostBar;
    NSArray *buttons = host ? DKLegacyButtonsFor(host) : @[];
    DKLegacySetNativeVisible(host, buttons, YES);

    [gLegacyBar removeFromSuperview];
    [gLegacyItemViews makeObjectsPerformSelector:@selector(removeFromSuperview)];
    [gLegacyItemViews removeAllObjects];

    gLegacyBar = nil;
    gLegacyCapsule = nil;
    gLegacyItemsRow = nil;
    gLegacyPlusKey = nil;
    gLegacyPlusIcon = nil;
    gLegacyPlusAccent = nil;
    gLegacyPlusHit = nil;
    gLegacyButtons = nil;
    gLegacyKinds = nil;
    gLegacyTitles = nil;
    gLegacySignature = nil;
    gLegacyCollapsed = NO;
}

void DKGlassTabBarLegacyRefresh(void) {
    if (!gLegacyHostBar) return;
    DKGlassTabBarLegacyUpdate(gLegacyHostBar);
}

void DKGlassTabBarLegacyUpdate(UIView *douyinBar) {
    if (!douyinBar || !DKGlassLiquidFallback()) return;

    if (!DKLegacyPrefOn()) {
        if (gLegacyBar) DKGlassTabBarLegacyTeardown();
        return;
    }

    // 抖音换过底栏实例：旧的一条整体作废，新实例重建。
    if (gLegacyHostBar && gLegacyHostBar != douyinBar) DKGlassTabBarLegacyTeardown();
    gLegacyHostBar = douyinBar;

    NSArray *buttons = DKLegacyButtonsFor(douyinBar);
    if (buttons.count == 0) return;

    UITabBarController *controller = DKLegacyController(douyinBar);
    if (!controller) return;

    // 上下滑判定挂在控制器根视图上：自绘底栏没有原生 platter，收缩位置与形变全由自己算。
    if (DKTabBarCollapseCurrentSide() != DKTabBarCollapseSideOff) {
        DKTabBarCollapseAttach(controller.view);
    }

    UIUserInterfaceStyle style = DKLegacyResolvedStyle(douyinBar);
    if (style != gLegacyStyle) {
        gLegacyStyle = style;
        gLegacySignature = nil;   // 换档要重新出图
    }
    BOOL lightBg = DKLegacyInkIsLight(buttons, (NSInteger)controller.selectedIndex, style);
    if (lightBg != gLegacyInkLight) {
        gLegacyInkLight = lightBg;
        gLegacySignature = nil;
    }

    if (!gLegacyBar) {
        DKLegacyBuild(douyinBar);
    }

    // 作为子视图挂进抖音底栏内部：显隐、透明度、位置全部随父视图继承。
    if (gLegacyBar.superview != douyinBar) [douyinBar addSubview:gLegacyBar];
    // 置顶兜底——其他插件会遍历底栏子视图改层级。
    if (douyinBar.subviews.lastObject != gLegacyBar) [douyinBar bringSubviewToFront:gLegacyBar];

    DKLegacySyncItems(douyinBar, buttons, controller);
    if (gLegacyItemViews.count == 0) return;

    DKLegacyLayout(douyinBar, gLegacyItemViews.count);
    DKLegacySyncPlusIcon();
    DKLegacySetNativeVisible(douyinBar, buttons, NO);
    // 放在最后：音频可视化要按刚算完的胶囊与圆键几何环绕。
    DKAudioVisualizerLayout(douyinBar);
}

NSString *DKGlassTabBarLegacyStatus(void) {
    if (!gLegacyBar) return @"未建立（功能关闭或尚未布局）";
    return [NSString stringWithFormat:
            @"自绘路径 · 项目 %lu · 胶囊 %@ · 圆键 %@ · 档位 %@ · 内容 %@",
            (unsigned long)gLegacyItemViews.count,
            NSStringFromCGRect(gLegacyCapsule.frame),
            NSStringFromCGRect(gLegacyPlusKey.frame),
            DKLegacyUsesClear() ? @"清透" : @"磨砂",
            gLegacyInkLight ? @"黑字（浅底）" : @"白字（深底）"];
}
