// DKGlassGuard.m — 守卫表与系统可用性判定。
//
// 0.7.5 起守卫表清空：伪液态兼容层已经把底栏、顶棚、评论、分享面板、应用内通知、
// 提示条、聊天页、图文详情、听视频全部接到 DKGlassCompat 上，低系统不再是「能开但不生效」。
//
// 仍然保留这条通道的原因：后续若某个功能确实只能跑在原生 UIGlassEffect 上，
// 把它的键加回 DKGlassGatedKeySet 就能恢复「灰显 + (iOS26+) 后缀 + 不读存值」的三件套，
// 不必在设置页和取值层各改一遍。

#import "DKGlassGuard.h"
#import "DKKeys.h"

// 空表：所有液态玻璃设置项在 iOS 14+ 上都可点、可切换、可持久化。
//
// 注意：入口页自己的 identifier（DKKeySettingsPageGlass）永远不能进这张表，
// 否则低系统连页面都点不开（灰显 + 点击拦截）。
static NSSet<NSString *> *DKGlassGatedKeySet(void) {
    static NSSet<NSString *> *set;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        set = [NSSet set];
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
// 表清空后这里不再删任何东西；保留函数是为了把键加回去时行为自动配套。
static void DKGlassResetPrefsIfUnsupported(void) {
    if (DKGlassOSAvailable() || DKGlassGatedKeySet().count == 0) return;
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
