/**
 * Dock 底部导航栏（常驻）—— 书架 / 搜索 / 我的 三按钮
 * 鸿蒙 7「液态玻璃」质感：悬浮胶囊 + 竖向玻璃渐变 + 顶部折射高光条 + 深度柔影；
 * 条目为「上图 · 下文字」竖排（紧凑尺寸：图标 18fp / 文字 10fp），选中项为液态渐变光胶囊；
 * 选中切换采用鸿蒙 7 弹簧曲线（curves.springMotion）弹性过渡；无入场弹跳动画。
 * 由书架(Index) / 搜索 / 我的 三页共用，是左右滑动循环切换核心交互的可视锚点。
 */
import { curves } from '@kit.ArkUI';
import { Theme, UiPalette } from '../common/Theme';
import { DOCK_TARGETS, dockActiveIndex, goToTab } from '../common/TabNav';

interface DockItem {
  icon: string;
  label: string;
}

const DOCK_ITEMS: DockItem[] = [
  { icon: '📚', label: '书架' },
  { icon: '🔍', label: '搜索' },
  { icon: '👤', label: '我的' },
];

@Component
export struct TabDockBar {
  @Prop nightMode: boolean = false;
  @Prop curUrl: string = '';          // 当前页 url，用于判定高亮

  private p(): UiPalette {
    return Theme.palette(this.nightMode);
  }

  private act(): number {
    return dockActiveIndex(this.curUrl);
  }

  @Builder
  dockButton(item: DockItem, idx: number) {
    Column() {
      Text(item.icon)
        .fontSize(18)
        .opacity(idx === this.act() ? 1 : 0.72)
        .scale(idx === this.act() ? { x: 1.06, y: 1.06 } : { x: 1, y: 1 })
        .animation({ duration: Theme.MS_SPRING, curve: curves.springMotion(0.4, 0.9) })
      Text(item.label)
        .fontSize(10)
        .fontColor(idx === this.act() ? '#FFFFFF' : this.p().sub)
        .fontWeight(idx === this.act() ? FontWeight.Bold : FontWeight.Medium)
        .letterSpacing(idx === this.act() ? 0.5 : 0.2)
        .margin({ top: 2 })
    }
    .alignItems(HorizontalAlign.Center)
    .padding({ left: 20, right: 20, top: 7, bottom: 7 })
    .borderRadius(18)
    .linearGradient(idx === this.act() ?
      { angle: 180, colors: [[this.p().dockPillStart, 0], [this.p().dockPillEnd, 1]] } :
      { angle: 180, colors: [['rgba(0,0,0,0)', 0], ['rgba(0,0,0,0)', 1]] })
    .border({ width: 1, color: idx === this.act() ? 'rgba(255,255,255,0.32)' : 'rgba(0,0,0,0)' })
    .shadow(idx === this.act() ?
      { radius: 12, color: this.p().dockPillGlow, offsetY: 2 } : { radius: 0, color: 'rgba(0,0,0,0)' })
    .scale(idx === this.act() ? { x: 1.04, y: 1.04 } : { x: 1, y: 1 })
    .animation({ duration: Theme.MS_SPRING, curve: curves.springMotion(0.35, 0.8) })
    .onClick(() => {
      goToTab(this.curUrl, DOCK_TARGETS[idx]);
    })
  }

  build() {
    Stack() {
      Row() {
        ForEach(DOCK_ITEMS, (item: DockItem, idx: number) => {
          this.dockButton(item, idx)
        }, (item: DockItem): string => item.label)
      }
      .width('100%')
      .padding({ top: 6, bottom: 6, left: 6, right: 6 })
      .justifyContent(FlexAlign.SpaceEvenly)

      // 顶部折射高光条（液体玻璃的“边缘反光”）
      Column()
        .width('58%').height(1)
        .borderRadius(1)
        .linearGradient({
          angle: 90,
          colors: [['rgba(255,255,255,0)', 0], [this.p().dockEdgeGlow, 0.5], ['rgba(255,255,255,0)', 1]]
        })
        .position({ x: '21%', y: 1 })
    }
    .width('56%')
    .borderRadius(22)
    .linearGradient({ angle: 180, colors: [[this.p().dockGradTop, 0], [this.p().dockGradBottom, 1]] })
    .backdropBlur(Theme.BLUR_TABDOCK)
    .border({ width: 1, color: this.p().glassStroke })
    .shadow({ radius: 18, color: this.p().glassShadow, offsetY: 6 })
    .margin({ bottom: 14 })
    // 无入场弹跳：随页面直接呈现（已移除从下往上弹的 transition）
  }
}
