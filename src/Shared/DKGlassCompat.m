// DKGlassCompat.m — 伪液态玻璃的渲染实现。
//
// 设计取舍：
//  · 不追求逐像素还原 iOS 26 的实时折射（那需要私有 Metal 通道，低系统拿不到），
//    而是抓住「液态玻璃」被眼识别出来的四个特征：模糊底、上表面高光、斜向流动光斑、边缘厚度。
//  · 装饰全部用 CALayer 子层，不加子视图、不参与 hit-test，滚动时不触发离屏渲染。
//  · 高光 wholly 静态，只有显式开启 flow 才挂一条 8s 循环动画，避免越狱机上多一层持续刷新的合成。
//  · 编译仍用 iOS 26 SDK（原工程 CI 即如此），只在运行时按类存在与否分派。

#import "DKGlassCompat.h"
#import "DKUtils.h"

#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>

#pragma mark - 颜色

static UIColor *DKGlassWhite(CGFloat alpha) {
    return [UIColor colorWithWhite:1.0 alpha:alpha];
}

static UIColor *DKGlassBlack(CGFloat alpha) {
    return [UIColor colorWithWhite:0.0 alpha:alpha];
}

// 清透档整体减光，否则压不住背后的视频细节。
// 又改小了一档：清透档底下是 ExtraLight 的白色雾化，装饰再按磨砂的强度叠上去会糊成一片白，
// 层次反而比磨砂档更差。高光收掉一半，边界交给描边。
static CGFloat DKGlassAlphaScale(BOOL clear) {
    return clear ? 0.45 : 1.0;
}

#pragma mark - 装饰视图

@interface DKGlassDecorView : UIView {
    CAGradientLayer *_topSheen;
    CAGradientLayer *_specular;
    CAGradientLayer *_bottomGlow;
    CAGradientLayer *_bottomShade;
    CAGradientLayer *_flow;
    CAShapeLayer *_outerRim;
    CAShapeLayer *_innerRim;
}
@property (nonatomic, assign) BOOL clearTier;
@property (nonatomic, assign) UIUserInterfaceStyle glassStyle;
@property (nonatomic, assign) CGFloat glassRadius;
@property (nonatomic, assign) BOOL capsuleShape;
@end

static BOOL gDKGlassFlowEnabled = NO;

@implementation DKGlassDecorView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;

    self.userInteractionEnabled = NO;
    self.backgroundColor = UIColor.clearColor;
    self.opaque = NO;
    self.clipsToBounds = YES;
    self.layer.allowsGroupOpacity = NO;

    _topSheen = [CAGradientLayer layer];
    _topSheen.startPoint = CGPointMake(0.5, 0.0);
    _topSheen.endPoint = CGPointMake(0.5, 1.0);
    [self.layer addSublayer:_topSheen];

    _specular = [CAGradientLayer layer];
    // 45° 光斑：左上打到右下，液态玻璃最标志性的那块亮区。
    _specular.startPoint = CGPointMake(0.0, 0.0);
    _specular.endPoint = CGPointMake(1.0, 1.0);
    [self.layer addSublayer:_specular];

    _flow = [CAGradientLayer layer];
    _flow.startPoint = CGPointMake(0.0, 0.0);
    _flow.endPoint = CGPointMake(1.0, 0.0);
    _flow.hidden = YES;
    [self.layer addSublayer:_flow];

    _bottomGlow = [CAGradientLayer layer];
    _bottomGlow.startPoint = CGPointMake(0.5, 0.0);
    _bottomGlow.endPoint = CGPointMake(0.5, 1.0);
    [self.layer addSublayer:_bottomGlow];

    _bottomShade = [CAGradientLayer layer];
    _bottomShade.startPoint = CGPointMake(0.5, 0.0);
    _bottomShade.endPoint = CGPointMake(0.5, 1.0);
    [self.layer addSublayer:_bottomShade];

    _outerRim = [CAShapeLayer layer];
    _outerRim.fillColor = UIColor.clearColor.CGColor;
    [self.layer addSublayer:_outerRim];

    _innerRim = [CAShapeLayer layer];
    _innerRim.fillColor = UIColor.clearColor.CGColor;
    [self.layer addSublayer:_innerRim];

    [self applyPalette];
    return self;
}

// 深浅色与档位决定每一层的透明度；每层单独设，避免整块 alpha 叠乘。
- (void)applyPalette {
    BOOL dark = (self.glassStyle == UIUserInterfaceStyleDark);
    BOOL clear = self.clearTier;
    CGFloat scale = DKGlassAlphaScale(self.clearTier);

    // 顶部高光：从上表面往下衰减，深色档弱一些，否则像贴了一条白胶带。
    _topSheen.colors = @[
        (id)DKGlassWhite((dark ? 0.20 : 0.34) * scale).CGColor,
        (id)DKGlassWhite((dark ? 0.06 : 0.12) * scale).CGColor,
        (id)UIColor.clearColor.CGColor
    ];
    _topSheen.locations = @[ @0.0, @0.38, @1.0 ];

    // 斜向光斑：一条窄亮带 + 整体极淡的斜向提亮。
    _specular.colors = @[
        (id)UIColor.clearColor.CGColor,
        (id)DKGlassWhite((dark ? 0.05 : 0.08) * scale).CGColor,
        (id)DKGlassWhite((dark ? 0.12 : 0.17) * scale).CGColor,
        (id)DKGlassWhite((dark ? 0.04 : 0.07) * scale).CGColor,
        (id)UIColor.clearColor.CGColor
    ];
    _specular.locations = @[ @0.0, @0.34, @0.46, @0.60, @1.0 ];

    _flow.colors = @[
        (id)UIColor.clearColor.CGColor,
        (id)DKGlassWhite((dark ? 0.06 : 0.10) * scale).CGColor,
        (id)UIColor.clearColor.CGColor
    ];

    // 底部反射：玻璃下表面接住的光，极淡，缺了这块整片会显「塑料」。
    _bottomGlow.colors = @[
        (id)UIColor.clearColor.CGColor,
        (id)DKGlassWhite((dark ? 0.05 : 0.09) * scale).CGColor
    ];
    _bottomGlow.locations = @[ @0.0, @1.0 ];

    // 底边暗线：给玻璃一个厚度，上亮下暗才不是一张贴纸。
    _bottomShade.colors = @[
        (id)UIColor.clearColor.CGColor,
        (id)DKGlassBlack((dark ? 0.16 : 0.08) * scale).CGColor
    ];
    _bottomShade.locations = @[ @0.0, @1.0 ];

    // 外圈亮边是折射的主信号；内圈弱边把「厚度」内化成两层。
    // 清透档没有 material 底色托底，整块玻璃只剩描边能定义边界，所以描边不跟着 scale 一起减。
    _outerRim.strokeColor = DKGlassWhite(clear ? 0.42 : (dark ? 0.26 : 0.46) * scale).CGColor;
    _innerRim.strokeColor = DKGlassWhite(clear ? 0.17 : (dark ? 0.10 : 0.16) * scale).CGColor;
    _outerRim.lineWidth = 1.0;
    _innerRim.lineWidth = 1.0;

    _flow.hidden = !gDKGlassFlowEnabled;
}

- (void)setClearTier:(BOOL)clearTier {
    if (_clearTier == clearTier) return;
    _clearTier = clearTier;
    [self applyPalette];
}

- (void)setGlassStyle:(UIUserInterfaceStyle)glassStyle {
    if (_glassStyle == glassStyle) return;
    _glassStyle = glassStyle;
    [self applyPalette];
}

- (CGFloat)resolvedRadius {
    if (self.capsuleShape) {
        CGFloat half = CGRectGetHeight(self.bounds) / 2.0;
        if (half > 0.5) return half;
    }
    return self.glassRadius;
}

- (void)layoutSubviews {
    [super layoutSubviews];

    CGRect bounds = self.bounds;
    if (CGRectIsEmpty(bounds)) return;

    CGFloat radius = [self resolvedRadius];

    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    self.layer.cornerRadius = radius;
    self.layer.cornerCurve = kCACornerCurveContinuous;

    CGFloat height = CGRectGetHeight(bounds);
    CGFloat width = CGRectGetWidth(bounds);

    _topSheen.frame = CGRectMake(0.0, 0.0, width, height * 0.62);
    _specular.frame = bounds;
    _flow.frame = bounds;
    _bottomGlow.frame = CGRectMake(0.0, height * 0.72, width, height * 0.28);
    _bottomShade.frame = CGRectMake(0.0, height * 0.80, width, height * 0.20);

    UIBezierPath *outer = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(bounds, 0.5, 0.5)
                                                    cornerRadius:MAX(radius - 0.5, 0.0)];
    _outerRim.path = outer.CGPath;
    _outerRim.frame = bounds;

    UIBezierPath *inner = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(bounds, 2.0, 2.0)
                                                    cornerRadius:MAX(radius - 2.0, 0.0)];
    _innerRim.path = inner.CGPath;
    _innerRim.frame = bounds;

    [self layoutFlowIfNeeded];

    [CATransaction commit];
}

// 流光沿长边漂移：只改 locations，不动 frame，动画期间不需要重排。
- (void)layoutFlowIfNeeded {
    if (_flow.hidden) {
        [_flow removeAnimationForKey:@"dk.flow"];
        return;
    }
    if ([_flow animationForKey:@"dk.flow"]) return;

    CABasicAnimation *slide = [CABasicAnimation animationWithKeyPath:@"locations"];
    slide.fromValue = @[ @(-0.45), @(-0.05), @0.45 ];
    slide.toValue = @[ @0.55, @0.95, @1.45 ];
    slide.duration = 8.0;
    slide.repeatCount = HUGE_VALF;
    slide.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [_flow addAnimation:slide forKey:@"dk.flow"];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    // 离开屏幕就停动画，越狱机上后台 App 不该继续烧 GPU。
    if (!self.window) [_flow removeAnimationForKey:@"dk.flow"];
    else [self layoutFlowIfNeeded];
}

@end

#pragma mark - 探针状态

void DKGlassSetFlowEnabled(BOOL enabled) {
    if (gDKGlassFlowEnabled == enabled) return;
    gDKGlassFlowEnabled = enabled;
}

BOOL DKGlassFlowEnabled(void) {
    return gDKGlassFlowEnabled;
}

#pragma mark - 可用性

BOOL DKGlassNativeAvailable(void) {
    static BOOL available;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (@available(iOS 26.0, *)) {
            available = NSClassFromString(@"UIGlassEffect") != nil;
        } else {
            available = NO;
        }
    });
    return available;
}

BOOL DKGlassLiquidFallback(void) {
    return !DKGlassNativeAvailable();
}

#pragma mark - 材质

// 安装状态：记录当前材质是按哪组参数建的，避免每次布局都重建 UIVisualEffectView 的材质
// （重建会打断正在跑的 blur 过渡，表现为闪一下）。
static char kDKGlassMaterialStateKey;

id DKGlassMakeMaterial(BOOL clear, UIUserInterfaceStyle style, BOOL interactive, UIColor *tint) {
    if (DKGlassNativeAvailable()) {
        // 零硬引用：低系统上 dyld 解析不到这个类时也不会拖垮整个 dylib。
        Class effectClass = NSClassFromString(@"UIGlassEffect");
        SEL factory = NSSelectorFromString(@"effectWithStyle:");
        if (effectClass && [effectClass respondsToSelector:factory]) {
            id (*send)(id, SEL, NSInteger) = (void *)objc_msgSend;
            // UIGlassEffectStyleRegular = 0，UIGlassEffectStyleClear = 1。
            id effect = send(effectClass, factory, clear ? 1 : 0);
            if (!effect) return nil;
            @try {
                [effect setValue:@(interactive) forKey:@"interactive"];
                if (clear) [effect setValue:tint forKey:@"tintColor"];
            } @catch (__unused NSException *exception) {}
            return effect;
        }
        return nil;
    }

    // 伪液态分两档，这里踩过坑：
    //  · 磨砂档 SystemMaterial —— 跟随外观、带 material 底色，文字可读性优先，正确。
    //  · 清透档原本也用 SystemUltraThinMaterial，但它带 material 固有色，深色外观下是一块
    //    「脏灰」而不是玻璃 —— 用户选清透看到的是灰片。改成 ExtraLight：只有极淡白色雾化，
    //    没有 material 底色，背后视频的颜色能直接透出来，这才是 Clear 该有的样子。
    (void)style;
    return [UIBlurEffect effectWithStyle:(clear ? UIBlurEffectStyleExtraLight
                                               : UIBlurEffectStyleSystemMaterial)];
}

#pragma mark - 圆角

static char kDKGlassDecorKey;
static char kDKGlassCornerStateKey;

void DKGlassApplyCorner(UIView *view, CGFloat radius, BOOL capsule) {
    if (!view) return;

    if (DKGlassNativeAvailable()) {
        Class configClass = NSClassFromString(@"UICornerConfiguration");
        Class radiusClass = NSClassFromString(@"UICornerRadius");
        id config = nil;

        if (capsule && configClass) {
            SEL sel = NSSelectorFromString(@"capsuleConfiguration");
            if ([configClass respondsToSelector:sel]) {
                id (*send)(id, SEL) = (void *)objc_msgSend;
                config = send(configClass, sel);
            }
        } else if (configClass && radiusClass) {
            SEL fixed = NSSelectorFromString(@"fixedRadius:");
            SEL uniform = NSSelectorFromString(@"configurationWithUniformRadius:");
            if ([radiusClass respondsToSelector:fixed] && [configClass respondsToSelector:uniform]) {
                id (*makeRadius)(id, SEL, CGFloat) = (void *)objc_msgSend;
                id cornerRadius = makeRadius(radiusClass, fixed, radius);
                if (cornerRadius) {
                    id (*makeConfig)(id, SEL, id) = (void *)objc_msgSend;
                    config = makeConfig(configClass, uniform, cornerRadius);
                }
            }
        }

        if (config) {
            @try {
                [view setValue:config forKey:@"cornerConfiguration"];
                return;
            } @catch (__unused NSException *exception) {
                // 某些版本这个键不叫这名，落到下面的 layer 方案。
            }
        }
    }

    // 降级：自然圆角 + 连续曲线，观感上最接近 capsule。
    CGFloat resolved = radius;
    if (capsule) {
        CGFloat half = CGRectGetHeight(view.bounds) / 2.0;
        if (half > 0.5) resolved = half;
    }

    BOOL radiusChanged = fabs(view.layer.cornerRadius - resolved) > 0.01;
    if (radiusChanged) {
        // 只在真的变了时写，避免逐帧布局触发不必要的层重绘。
        view.layer.cornerRadius = resolved;
        view.layer.cornerCurve = kCACornerCurveContinuous;
        view.layer.masksToBounds = (resolved > 0.0);
    } else if (view.layer.cornerCurve != kCACornerCurveContinuous) {
        view.layer.cornerCurve = kCACornerCurveContinuous;
    }

    // 记录给装饰层用：圆角变了要重画描边路径。逐帧调用时只在值变化时写。
    NSArray *state = objc_getAssociatedObject(view, &kDKGlassCornerStateKey);
    if (state.count != 2
        || fabs([state[0] doubleValue] - resolved) > 0.01
        || [state[1] boolValue] != capsule) {
        objc_setAssociatedObject(view, &kDKGlassCornerStateKey,
                                 @[ @(resolved), @(capsule) ],
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

#pragma mark - 装饰

// 装饰的宿主：UIVisualEffectView 走 contentView，普通视图直接贴自己。
static UIView *DKGlassDecorContainer(UIView *host) {
    if ([host isKindOfClass:UIVisualEffectView.class]) {
        return ((UIVisualEffectView *)host).contentView;
    }
    return host;
}

void DKGlassDecorAttach(UIView *host, BOOL clear, UIUserInterfaceStyle style,
                        CGFloat radius, BOOL capsule) {
    if (!host || !DKGlassLiquidFallback()) return;

    UIView *container = DKGlassDecorContainer(host);
    DKGlassDecorView *decor = objc_getAssociatedObject(host, &kDKGlassDecorKey);
    BOOL fresh = (!decor || decor.superview != container);
    if (fresh) {
        [decor removeFromSuperview];
        decor = [[DKGlassDecorView alloc] initWithFrame:container.bounds];
        decor.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        objc_setAssociatedObject(host, &kDKGlassDecorKey, decor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        // 垫在最底：图标、文字、按钮都要压在装饰之上。
        [container insertSubview:decor atIndex:0];
    }

    // 圆角以实际状态为准：DKGlassApplyCorner 可能已经被调用过。
    CGFloat resolvedRadius = radius;
    BOOL resolvedCapsule = capsule;
    NSArray *state = objc_getAssociatedObject(host, &kDKGlassCornerStateKey);
    if (state.count == 2) {
        resolvedRadius = [state[0] doubleValue];
        resolvedCapsule = [state[1] boolValue];
    }

    UIUserInterfaceStyle resolvedStyle =
        (style == UIUserInterfaceStyleUnspecified) ? UIUserInterfaceStyleLight : style;

    // 状态没变就只补 frame：逐帧调用时不该触发重新布局。
    BOOL changed = fresh
        || decor.clearTier != clear
        || decor.glassStyle != resolvedStyle
        || decor.capsuleShape != resolvedCapsule
        || fabs(decor.glassRadius - resolvedRadius) > 0.01;

    decor.clearTier = clear;
    decor.glassStyle = resolvedStyle;
    decor.glassRadius = resolvedRadius;
    decor.capsuleShape = resolvedCapsule;

    if (!CGRectEqualToRect(decor.frame, container.bounds)) decor.frame = container.bounds;
    if (changed) [decor setNeedsLayout];
}

void DKGlassApply(UIVisualEffectView *view, BOOL clear, UIUserInterfaceStyle style,
                  BOOL interactive, UIColor *tint, CGFloat radius, BOOL capsule) {
    if (!view) return;

    // 材质去重：参数没变就只更新装饰与圆角，不碰 effect。
    NSArray *installed = objc_getAssociatedObject(view, &kDKGlassMaterialStateKey);
    BOOL sameMaterial = installed.count == 2
        && [installed[0] boolValue] == clear
        && [installed[1] boolValue] == interactive
        && view.effect != nil;

    if (!sameMaterial) {
        id material = DKGlassMakeMaterial(clear, style, interactive, tint);
        if (material) {
            view.effect = material;
            objc_setAssociatedObject(view, &kDKGlassMaterialStateKey,
                                     @[ @(clear), @(interactive) ],
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }

    DKGlassApplyCorner(view, radius, capsule);
    DKGlassDecorAttach(view, clear, style, radius, capsule);
}
