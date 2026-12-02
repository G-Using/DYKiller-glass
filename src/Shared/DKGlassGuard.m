// DKGlassGuard.m — 守卫表与系统可用性判定。
//
// 伪液态兼容层上线后，底栏 / 评论 / 顶栏三组键不再受「必须 iOS 26」约束：
// 它们已能从自绘路径出效果，所以从守卫表移除，低系统不再被清空设置。

#import "DKGlassGuard.h"
#import "DKKeys.h"

// 仍只在原生液态玻璃下成立的模块：分享面板、长按菜单、通知、提示条、聊天输入、笔记详情、
// 听视频、媒体保存。这些尚未接入伪液态，低系统保持隐藏。
//
// 注意两点：
//  1) 入口页自己的 identifier 绝不能进这张表，否则低系统连页面都点不开（灰显 + 点击拦截）。
//  2) 底栏的动态收缩、音频可视化依赖原生 platter 的元素层级，伪液态路径没有对应实现，
//     同样列为受守卫 —— 留在外面会变成「能开但不生效」的假开关。
static NSSet<NSString *> *DKGlassGatedKeySet(void) {
    static NSSet<NSString *> *set;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        set = [NSSet setWithObjects:
               DKKeyGlassTabBarCollapse,
               DKKeyGlassTabBarCollapseHideDot,
               DKKeyGlassTabBarPadPosition,
               DKKeyAudioVizPosition,
               DKKeyAudioVizStyle,
               DKKeySharePanelGlass,
               DKKeySharePanelGlassClear,
               DKKeyFeedMenuGlass,
               DKKeyFeedMenuGlassClear,
               DKKeyInnerNotiGlass,
               DKKeyInnerNotiGlassClear,
               DKKeyInnerNotiCorner,
               DKKeyTipsGlass,
               DKKeyTipsGlassClear,
               DKKeyChatInputGlass,
               DKKeyChatInputGlassClear,
               DKKeyChatTopCustomPage,
               DKKeyChatTopBlur,
               DKKeyChatTopCenter,
               DKKeyChatTopStreakPosition,
               DKKeyChatTopOnlinePosition,
               DKKeyNoteDetailGlass,
               DKKeyNoteDetailGlassClear,
               DKKeyListenFeedGlass,
               DKKeyListenFeedGlassClear,
               DKKeyMediaSaveGlass,
               DKKeyMediaSaveGlassClear,
               nil];
    });
    return set;
}

BOOL DKGlassOSAvailable(void) {
    return DKGlassNativeAvailable();
}

BOOL DKGlassEnhancedAvailable(void) {
    // 部署目标是 iOS 14，伪液态在该区间全平台可用，故恒真；保留函数是为了将来加机型黑名单。
    return YES;
}

BOOL DKGlassIsGatedKey(NSString *key) {
    return key.length && [DKGlassGatedKeySet() containsObject:key];
}

// 低系统清除已持久化的受守卫键值，避免设置项显示为开或在升级后自动激活。
static void DKGlassResetPrefsIfUnsupported(void) {
    if (DKGlassOSAvailable()) return;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    for (NSString *key in DKGlassGatedKeySet()) {
        [defaults removeObjectForKey:key];
    }
    [defaults synchronize];
}

__attribute__((constructor))
static void DKGlassGuardCtor(void) {
    DKGlassResetPrefsIfUnsupported();
}
