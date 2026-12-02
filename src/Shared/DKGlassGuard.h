// DKGlassGuard.h — 液态玻璃的系统可用性守卫。
//
// 两条判定要分开用：
//   DKGlassOSAvailable()       系统自带 UIGlassEffect（iOS 26+）。只有未改造的模块才需要它。
//   DKGlassEnhancedAvailable() 本插件能出玻璃效果（原生或自绘伪液态）。三件套（底栏 / 评论 / 顶栏）用这条。

#ifndef DKGlassGuard_h
#define DKGlassGuard_h

#import <Foundation/Foundation.h>
#import "DKGlassCompat.h"

#ifdef __cplusplus
extern "C" {
#endif

/// 原生液态玻璃是否可用（iOS 26.0+ 且 UIGlassEffect 类存在）。未改造模块的门禁。
BOOL DKGlassOSAvailable(void);

/// 本插件能否在该系统上渲染玻璃：原生可用，或走自绘伪液态（iOS 14+，即部署目标起全部成立）。
BOOL DKGlassEnhancedAvailable(void);

/// 该键是否属于「只在原生液态玻璃下成立」的守卫表。
BOOL DKGlassIsGatedKey(NSString *key);

#ifdef __cplusplus
}
#endif

#endif /* DKGlassGuard_h */
