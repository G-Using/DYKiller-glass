// DKGlassGuard.m — 守卫表与系统可用性判定。
//
// 伪液态兼容层上线后，底栏 / 评论 / 顶栏三组键不再受「必须 iOS 26」约束：
// 它们已能从自绘路径出效果，所以从守卫表移除，低系统不再被清空设置。

#import "DKGlassGuard.h"
#import "DKKeys.h"

// 已接入伪液态、低系统可用的：底栏、顶栏、评论、长按菜单、提示条、聊天页、图文详情、听视频
// （后四个都经 DKChatGlassStore 出材质，所以改造一处就一起通了）。
// 仍受守卫的只剩三类：依赖原生 platter 几何的底栏收缩/音频可视化、分享面板、通知、媒体保存。
//
// 注意两点：
//  1) 入口页自己的 identifier 绝不能进这张表，否则低系统连页面都点不开（灰显 + 点击拦截）。
//  2) 受守卫的键一律灰显并带 (iOS26+) 后缀 —— 不要为了「看起来能点」把它们放出来，
//     放出来只会变成「能开但界面没变化」，比灰显更难排查。
static NSSet<NSString *> *DKGlassGatedKeySet(void) {
    static NSSet<NSString *> *set;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        set = [NSSet setWithObjects:
               // 依赖原生 platter 元素层级的两项：伪液态底栏是自己画的，没有可收缩的对象，
               // 音频可视化也没有可贴的宿主，放开只会变成「能开但不生效」的假开关。
               DKKeyGlassTabBarCollapse,
               DKKeyGlassTabBarCollapseHideDot,
               DKKeyGlassTabBarPadPosition,
               DKKeyAudioVizPosition,
               DKKeyAudioVizStyle,
               // 尚未接入伪液态：分享面板、通知、媒体保存。
               DKKeySharePanelGlass,
               DKKeySharePanelGlassClear,
               DKKeyInnerNotiGlass,
               DKKeyInnerNotiGlassClear,
               DKKeyInnerNotiCorner,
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
