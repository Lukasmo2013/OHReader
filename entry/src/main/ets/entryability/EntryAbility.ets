import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { DbHelper } from '../common/DbHelper';
import { Settings } from '../common/Settings';
import { LibraryStore } from '../library/LibraryStore';

const DOMAIN = 0x0000;

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, 'HarmonyReader', '%{public}s', 'Ability onCreate');
    // 初始化数据库与设置（异步，页面通过 whenReady() 等待）
    DbHelper.getInstance().init(this.context);
    Settings.getInstance().init(this.context);
    LibraryStore.getInstance().init(this.context);
  }

  onDestroy(): void {
    hilog.info(DOMAIN, 'HarmonyReader', '%{public}s', 'Ability onDestroy');
    DbHelper.getInstance().close();
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    hilog.info(DOMAIN, 'HarmonyReader', '%{public}s', 'Ability onWindowStageCreate');

    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, 'HarmonyReader', 'Failed to load the content. Cause: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, 'HarmonyReader', '%{public}s', 'Succeeded in loading the content.');
    });
  }

  onWindowStageDestroy(): void {
    hilog.info(DOMAIN, 'HarmonyReader', '%{public}s', 'Ability onWindowStageDestroy');
  }

  onForeground(): void {
  }

  onBackground(): void {
  }
}
