// DKGlassCompat.h — 液态玻璃兼容层：iOS 26+ 走系统 UIGlassEffect，iOS 14~25 走自绘伪液态。
//
// 伪液态不是简单的一层 UIBlurEffect：
//   1) 模糊基底（UltraThin / Material 两档对应原项目的 清透 / 磨砂）
//   2) 顶部镜面高光（竖直渐变，模拟光从上方打到玻璃上表面）
//   3) 斜向光斑（45° 线性渐变，液态玻璃标志性的那块流动亮区）
//   4) 内外双描边（外圈亮、内圈弱，模拟边缘折射的玻璃厚度）
//   5) 底部反射（极淡的回光，避免整块玻璃发灰）
//   6) 可选缓慢流光（surface 上的高光沿着长边漂移，8s 一轮）

#ifndef DKGlassCompat_h
#define DKGlassCompat_h

#import <UIKit/UIKit.h>

#ifdef __cplusplus
extern "C" {
#endif

/// 系统是否真的提供液态玻璃：iOS 26+ 且 UIGlassEffect 类在运行时存在。
/// 只认类存在，不认系统版本号——某些越狱环境会裁掉这个私有框架。
BOOL DKGlassNativeAvailable(void);

/// 当前走哪条渲染路径。YES 表示自绘伪液态。
BOOL DKGlassLiquidFallback(void);

/// 构造可直接赋给 UIVisualEffectView.effect 的材质。
/// 原生：返回 UIGlassEffect（clear 决定 Clear/Regular 档，interactive 决定 flex 反馈）。
/// 伪液态：清透档返回中性模糊（无染色），磨砂档返回 SystemMaterial，装饰由 DKGlassDecorAttach 补。
id DKGlassMakeMaterial(BOOL clear, UIUserInterfaceStyle style, BOOL interactive, UIColor *tint);

/// 圆角。capsule=YES 时按当前高度取半高，高度未就位（0）时退回 radius。
/// 原生写 cornerConfiguration（带折射与高光），伪液态写 layer 并同步装饰层的描边路径。
void DKGlassApplyCorner(UIView *view, CGFloat radius, BOOL capsule);

/// 某一角的实际半径。原生走 effectiveRadiusForCorner:，低系统读落到的 layer。
/// 聊天/图文/听视频那条链会拿它裁 mask，低系统没有这个方法，不兜会直接 unrecognized selector。
CGFloat DKGlassRadiusForCorner(UIView *view, UIRectCorner corner);

/// 挂伪液态装饰。原生可用时为空操作。
/// host 可以是 UIVisualEffectView（装饰进 contentView 最底层）或普通 UIView（直接垫底）。
void DKGlassDecorAttach(UIView *host, BOOL clear, UIUserInterfaceStyle style,
                        CGFloat radius, BOOL capsule);

/// 材质 + 圆角 + 装饰一次到位，调用方不必自己判断走哪条路。
void DKGlassApply(UIVisualEffectView *view, BOOL clear, UIUserInterfaceStyle style,
                  BOOL interactive, UIColor *tint, CGFloat radius, BOOL capsule);

/// 液态高光是否缓慢漂移（默认关：静态高光已足够，滚动时更省电）。
void DKGlassSetFlowEnabled(BOOL enabled);
BOOL DKGlassFlowEnabled(void);

#ifdef __cplusplus
}
#endif

#endif /* DKGlassCompat_h */
