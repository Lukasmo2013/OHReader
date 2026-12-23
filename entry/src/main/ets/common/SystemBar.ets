/**
 * 系统栏（状态栏 / 底部导航条）主题同步
 * 夜间模式 → 纯黑底 + 浅色图标；日间 → 透明底 + 深色图标。
 * 各 tab 页 onPageShow 与夜间开关切换时调用，保证「屏幕最下面底栏」随主题变色。
 * （阅读页自身有沉浸式管理，进出时由其自行覆盖/还原。）
 */
import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { common } from '@kit.AbilityKit';

const DOMAIN = 0x0000;

export async function applyThemeSystemBar(ctx: common.BaseContext | undefined,
  nightMode: boolean): Promise<void> {
  if (!ctx) {
    return;
  }
  try {
    const w = await window.getLastWindow(ctx);
    const props: window.SystemBarProperties = {
      statusBarColor: nightMode ? '#FF000000' : '#00000000',
      navigationBarColor: nightMode ? '#FF000000' : '#00000000',
      statusBarContentColor: nightMode ? '#E6FFFFFF' : '#DE000000',
      navigationBarContentColor: nightMode ? '#E6FFFFFF' : '#DE000000'
    };
    await w.setWindowSystemBarProperties(props);
    // v2.3.3 窗口背景色随主题：全面屏手势导航下底部安全区带的是窗口背景，
    // 不设置则夜间仍露出默认浅色带
    try {
      await w.setWindowBackgroundColor(nightMode ? '#FF12151B' : '#FFEEF4F0');
    } catch (e2) {
      hilog.warn(DOMAIN, 'HarmonyReader', 'setWindowBackgroundColor failed: %{public}s', `${e2}`);
    }
  } catch (e) {
    hilog.warn(DOMAIN, 'HarmonyReader', 'applyThemeSystemBar failed: %{public}s', `${e}`);
  }
}
