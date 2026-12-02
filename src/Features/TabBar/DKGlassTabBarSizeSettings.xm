// DKGlassTabBarSizeSettings.xm — 悬浮玻璃底栏尺寸设置项：胶囊高度、宽度与拍摄键大小。

#import "DKGlassTabBar.h"
#import "DKGlassGuard.h"
#import "DKKeys.h"
#import "DKSettings.h"

static AWESettingItemModel *DKGlassTabBarSizeItem(NSString *key, NSString *title, NSString *message, NSString *info) {
    AWESettingItemModel *item = DKMakeAdjustSlider(key, title, message, ^(__unused NSInteger value) {
        DKGlassTabBarRefresh();
    });
    return DKSettingsWithInfo(item, info);
}

%ctor {
    DKSettingsRegister(DKKeyGlassTabBarCapsuleHeight, ^AWESettingItemModel *{
        return DKGlassTabBarSizeItem(DKKeyGlassTabBarCapsuleHeight, @"胶囊高度",
            @"100% 为默认大小，胶囊按比例缩放。",
            @"按比例缩放底栏胶囊，高度、宽度与图标文字一起变化；胶囊底边离屏幕底边的距离不变。"
            @"需开启「悬浮玻璃底栏」。");
    });
    DKSettingsRegister(DKKeyGlassTabBarCapsuleLength, ^AWESettingItemModel *{
        // 原生路径的长度比例作用在系统 platter 上；自绘路径改成了「铺展度」，两套语义不同，文案分开写。
        if (DKGlassOSAvailable()) {
            return DKGlassTabBarSizeItem(DKKeyGlassTabBarCapsuleLength, @"胶囊长度",
                @"100% 为默认长度。",
                @"在「胶囊高度」的基础上单独缩短胶囊，各项按钮仍在胶囊内等距排开；移除部分底栏项目后，"
                @"剩余项目按同样的间距排开。系统胶囊放大到自然宽度后不再变长。需开启「悬浮玻璃底栏」。");
        }
        return DKGlassTabBarSizeItem(DKKeyGlassTabBarCapsuleLength, @"底栏宽度",
            @"50% 贴合内容，100% 铺满底部。",
            @"控制玻璃底栏横向铺开的程度：50% 是最贴合图标与文字的窄胶囊，数值越大越宽，"
            @"100% 时左右贴边、铺满整条底栏。移除拍摄键后 100% 才真正贴满两侧；"
            @"保留拍摄键时胶囊会停在圆键左侧。需开启「悬浮玻璃底栏」。");
    });
    DKSettingsRegister(DKKeyGlassTabBarPlusSize, ^AWESettingItemModel *{
        return DKGlassTabBarSizeItem(DKKeyGlassTabBarPlusSize, @"拍摄键大小",
            @"100% 为默认直径。",
            @"调整右侧拍摄圆键的直径，图标随之缩放；圆键底边离屏幕底边的距离不变。需开启「悬浮玻璃底栏」。");
    });
}
