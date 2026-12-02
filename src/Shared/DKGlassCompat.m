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

// 清透档的装饰强度。
// 清透档底下现在是「中性模糊 + 极淡暗底」，不再是白色雾化，所以不必再大幅减光；
// 只压掉一点，避免高光和描边叠起来发白。
static CGFloat DKGlassAlphaScale(BOOL clear) {
    return clear ? 0.72 : 1.0;
}

CGFloat DKGlassRadiusForCorner(UIView *view, UIRectCorner corner) {
    if (!view) return 0.0;
    if (DKGlassNativeAvailable()) {
        SEL selector = NSSelectorFromString(@"effectiveRadiusForCorner:");
        if ([view respondsToSelector:selector]) {
            CGFloat (*send)(id, SEL, UIRectCorner) = (void *)objc_msgSend;
            return send(view, selector, corner);
        }
    }
    return view.layer.cornerRadius;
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
    CAGradientLayer *_rimGradient;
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

    // 外描边不是一个纯色环：参考图那种玻璃的边是「上亮下暗、左右更弱」的渐变环，
    // 用一层渐变再拿描边路径当遮罩，才能做出折射感。纯色环看起来始终像贴纸。
    _outerRim = [CAShapeLayer layer];
    _outerRim.fillColor = UIColor.clearColor.CGColor;
    _outerRim.strokeColor = UIColor.whiteColor.CGColor;
    _outerRim.lineWidth = 1.2;

    _rimGradient = [CAGradientLayer layer];
    _rimGradient.startPoint = CGPointMake(0.12, 0.0);
    _rimGradient.endPoint = CGPointMake(0.88, 1.0);
    _rimGradient.mask = _outerRim;
    [self.layer addSublayer:_rimGradient];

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

    // 清透档只留极淡一层底：参考图那种玻璃几乎是全透的，底色一重就变灰片。
    // 可读性靠描边 + 顶部高光撑，不靠填充。
    self.backgroundColor = clear ? DKGlassBlack(0.05) : UIColor.clearColor;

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

    // 外圈亮边是折射的主信号。清透档没有底色托底，边界完全靠它，所以不跟着 scale 减；
    // 走渐变（上亮 → 中段收暗 → 下缘回亮），比纯色环更像玻璃的折射边缘。
    if (clear) {
        _rimGradient.colors = @[
            (id)DKGlassWhite(0.72).CGColor,
            (id)DKGlassWhite(0.34).CGColor,
            (id)DKGlassWhite(0.62).CGColor
        ];
        _outerRim.lineWidth = 1.4;
    } else {
        _rimGradient.colors = @[
            (id)DKGlassWhite((dark ? 0.34 : 0.52) * scale).CGColor,
            (id)DKGlassWhite((dark ? 0.14 : 0.24) * scale).CGColor,
            (id)DKGlassWhite((dark ? 0.26 : 0.40) * scale).CGColor
        ];
        _outerRim.lineWidth = 1.0;
    }
    _innerRim.strokeColor = DKGlassWhite(clear ? 0.10 : (dark ? 0.10 : 0.16) * scale).CGColor;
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

    CGFloat rimInset = _outerRim.lineWidth / 2.0;
    UIBezierPath *outer = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(bounds, rimInset, rimInset)
                                                    cornerRadius:MAX(radius - rimInset, 0.0)];
    _rimGradient.frame = bounds;
    _outerRim.frame = bounds;
    _outerRim.path = outer.CGPath;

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

// 可调模糊：UIBlurEffect 的公有档位全都带 material 固有色（磨砂灰 / 乳白雾），
// 选哪一档都拿不到玻璃感 —— 深色背景上尤其明显，SystemMaterial 直接是一块灰板。
// UICustomBlurEffect 是 UIBlurEffect 的私有子类，模糊半径和染色可以分开调：
//   清透档 = 半径小 + 无染色 → 背景清晰透出来；
//   磨砂档 = 半径大 + 一点黑染 → 烟熏玻璃，白字压得住又不像塑料板。
// 类不存在或 KVC 不认某些键时返回 nil，调用方退化成「完全透明，只留描边与高光」。
static UIBlurEffect *DKGlassTunedBlur(CGFloat radius, UIColor *tint, CGFloat tintAlpha) {
    Class custom = NSClassFromString(@"UICustomBlurEffect");
    if (!custom) return nil;

    @try {
        id effect = [[custom alloc] init];
        [effect setValue:@(radius) forKey:@"blurRadius"];
        if (tint) [effect setValue:tint forKey:@"colorTint"];
        [effect setValue:@(tintAlpha) forKey:@"colorTintAlpha"];
        // 略微提饱和：纯模糊会把视频糊成灰调，提一点才像真的玻璃在透光。
        [effect setValue:@(1.5) forKey:@"saturationDeltaFactor"];
        return effect;
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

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

    // 两档都走可调模糊，区别只在半径与染色：
    //  · 清透 = 几乎没有底色，只把背景糊开一点点，靠渐变描边和高光定义边界（参考图那种）。
    //  · 磨砂 = 更强扩散 + 一层很淡的黑，深色页面上是烟熏玻璃，白字可读。
    if (clear) return DKGlassTunedBlur(9.0, nil, 0.0);
    BOOL dark = (style != UIUserInterfaceStyleLight);
    return DKGlassTunedBlur(22.0, dark ? UIColor.blackColor : UIColor.whiteColor, dark ? 0.26 : 0.12);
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
        } else if (view.effect) {
            // 清透档拿不到中性模糊时是「零材质」，必须把旧 effect 清掉，
            // 否则会留着上一次的磨砂底，越切档越灰。
            view.effect = nil;
        }
        objc_setAssociatedObject(view, &kDKGlassMaterialStateKey,
                                 @[ @(clear), @(interactive) ],
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    DKGlassApplyCorner(view, radius, capsule);
    DKGlassDecorAttach(view, clear, style, radius, capsule);
}

#pragma mark - 布局期重算圆角

// 胶囊半径 = 高度 / 2，但玻璃视图创建时 bounds 还是零，那一刻算出来是 0。
// 只在赋值时算一次的话，模糊层会以直角矩形露出来 —— 顶栏频道胶囊就是这么变成灰色方块的。
// 这里在每次布局后按当前 bounds 重算一次，只在半径真的变了时才写 layer。
static void DKGlassRefreshCornerGeometry(UIView *view) {
    NSArray *state = objc_getAssociatedObject(view, &kDKGlassCornerStateKey);
    if (state.count != 2) return;

    CGFloat radius = [state[0] doubleValue];
    if ([state[1] boolValue]) {
        CGFloat half = CGRectGetHeight(view.bounds) / 2.0;
        if (half > 0.5) radius = half;
    }
    if (fabs(view.layer.cornerRadius - radius) < 0.01) return;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    view.layer.cornerRadius = radius;
    view.layer.cornerCurve = kCACornerCurveContinuous;
    view.layer.masksToBounds = (radius > 0.0);
    [CATransaction commit];
}

static void (*gDKGlassOriginLayoutSubviews)(id, SEL);

static void DKGlassLayoutSubviewsHook(UIView *view, SEL command) {
    if (gDKGlassOriginLayoutSubviews) gDKGlassOriginLayoutSubviews(view, command);
    DKGlassRefreshCornerGeometry(view);
}

__attribute__((constructor))
static void DKGlassCompatCtor(void) {
    Method method = class_getInstanceMethod(UIVisualEffectView.class, @selector(layoutSubviews));
    if (!method) return;
    gDKGlassOriginLayoutSubviews = (void (*)(id, SEL))method_getImplementation(method);
    method_setImplementation(method, (IMP)DKGlassLayoutSubviewsHook);
}
