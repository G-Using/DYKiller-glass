// DKGlassTabBarLegacy.h — iOS 14~25 上的自绘悬浮玻璃底栏。
//
// iOS 26 的悬浮底栏靠系统 UITabBar 新架构（_UITabBarPlatterView / glassEffect）实现；
// 低系统根本没有这层结构，所以这里从零画一条：伪液态胶囊 + 镜像图标文字角标 + 独立拍摄圆键。
// 点击仍走抖音自己的回调，不改 selectedIndex。

#ifndef DKGlassTabBarLegacy_h
#define DKGlassTabBarLegacy_h

#import <UIKit/UIKit.h>

#ifdef __cplusplus
extern "C" {
#endif

/// 当前是否走自绘路径（系统无原生液态玻璃且功能开关打开）。
BOOL DKGlassTabBarLegacyActive(void);

/// 每帧由 AWENormalModeTabBar 的 layoutSubviews 驱动；内部幂等，内容不变时只做几何。
void DKGlassTabBarLegacyUpdate(UIView *douyinBar);

/// 撤掉自绘底栏并还原抖音原生内容。
void DKGlassTabBarLegacyTeardown(void);

/// 设置变化后立刻重排（不必等抖音下一次布局）。
void DKGlassTabBarLegacyRefresh(void);

/// 动态收缩：YES 时胶囊蜷成一颗圆键，只显示当前项图标；点击圆键由 dkLegacyTap 展开。
void DKGlassTabBarLegacySetCollapsed(BOOL collapsed);
BOOL DKGlassTabBarLegacyCollapsed(void);

/// 自绘胶囊视图，供音频可视化取轮廓；未建立时为 nil。
UIView *DKGlassTabBarLegacyCapsule(void);

/// 自绘拍摄圆键；未建立时为 nil。
UIView *DKGlassTabBarLegacyPlusKey(void);

/// 几何与内容状态，一段多行文字，供探针输出。
NSString *DKGlassTabBarLegacyStatus(void);

#ifdef __cplusplus
}
#endif

#endif /* DKGlassTabBarLegacy_h */
