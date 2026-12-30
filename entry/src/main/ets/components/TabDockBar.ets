/**
 * Dock 底部导航栏（常驻）—— 书架 / 搜索 / 我的 三按钮
 * v2.4.0：参考 Books（wuqiangroy/books-public）底部 Dock 设计语言适配：
 *   - 主题色系采用 Books 的 #2F6BFF（日）/ #6392FF（夜），实底玻璃 dockBg #F9FAFCF2 / #1C1E23F2
 *   - 图标由 emoji 改为统一自绘矢量（书架三册 / 放大镜 / 人像），蓝色选中胶囊 + 白色图标，与 Books 一致
 *   - 保留本项目原有「悬浮圆角胶囊 + 顶部折射高光 + 弹簧曲线 + 三页左右滑动」交互，导航逻辑未动
 * 由书架(Index) / 搜索 / 我的 三页共用，是左右滑动循环切换核心交互的可视锚点。
 */
import { curves } from '@kit.ArkUI';
import { Theme, UiPalette } from '../common/Theme';
import { DOCK_TARGETS, dockActiveIndex, goToTab } from '../common/TabNav';

interface DockItem {
  label: string;
}

const DOCK_ITEMS: DockItem[] = [
  { label: '书架' },
  { label: '搜索' },
  { label: '我的' },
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

  /** Books 风格强调色：日间 #2F6BFF → #5B8DEF，夜间 #6392FF → #4C7FE0 */
  private accent(): string {
    return this.nightMode ? '#6392FF' : '#2F6BFF';
  }

  private accentSoft(): string {
    return this.nightMode ? '#4C7FE0' : '#5B8DEF';
  }

  /** 实底玻璃 dockBg（Books：#F9FAFCF2 / #1C1E23F2）与描边 */
  private dockBg(): string {
    return this.nightMode ? '#1C1E23F2' : '#F9FAFCF2';
  }

  private dockBorder(): string {
    return this.nightMode ? '#283A52' : '#E7E9EE';
  }

  private subText(): string {
    return this.nightMode ? '#8B919C' : '#8A909B';
  }

  private iconColor(active: boolean): string {
    return active ? '#FFFFFF' : this.subText();
  }

  /** 自绘矢量图标：与 Books 的 IconArtwork 风格一致，避免 emoji 跨平台观感不一 */
  @Builder
  dockIcon(idx: number, active: boolean) {
    Stack({ alignContent: Alignment.Center }) {
      if (idx === 0) {
        // 书架：三册竖书，中间略高
        Row({ space: 2 }) {
          Column().width(4).height(14).borderRadius(1.5).backgroundColor(this.iconColor(active))
          Column().width(4).height(18).borderRadius(1.5).backgroundColor(this.iconColor(active))
          Column().width(4).height(12).borderRadius(1.5).backgroundColor(this.iconColor(active))
        }
      } else if (idx === 1) {
        // 搜索：放大镜（圆环 + 45° 手柄）
        Stack({ alignContent: Alignment.Center }) {
          Circle()
            .width(13).height(13)
            .border({ width: 2, color: this.iconColor(active) })
            .backgroundColor('rgba(0,0,0,0)')
            .translate({ x: -2, y: -2 })
          Rect()
            .width(2).height(8).borderRadius(1)
            .fill(this.iconColor(active))
            .rotate({ angle: 45 })
            .translate({ x: 6, y: 6 })
        }
        .width(22).height(22)
      } else {
        // 我的：人像（头圆 + 圆肩）
        Stack({ alignContent: Alignment.Top }) {
          Circle().width(8).height(8).fill(this.iconColor(active))
          Rect()
            .width(18).height(9)
            .borderRadius({ topLeft: 9, topRight: 9, bottomLeft: 0, bottomRight: 0 })
            .fill(this.iconColor(active))
            .margin({ top: 10 })
        }
        .width(20).height(20)
      }
    }
    .width(22).height(22)
    .opacity(active ? 1 : 0.9)
    .scale(active ? { x: 1.06, y: 1.06 } : { x: 1, y: 1 })
    .animation({ duration: Theme.MS_SPRING, curve: curves.springMotion(0.4, 0.9) })
  }

  private isActive(idx: number): boolean {
    return idx === this.act();
  }

  @Builder
  dockButton(item: DockItem, idx: number) {
    Column() {
      this.dockIcon(idx, this.isActive(idx))
      Text(item.label)
        .fontSize(11)
        .fontColor(this.isActive(idx) ? '#FFFFFF' : this.subText())
        .fontWeight(this.isActive(idx) ? FontWeight.Bold : FontWeight.Medium)
        .letterSpacing(this.isActive(idx) ? 0.5 : 0.2)
        .margin({ top: 3 })
    }
    .alignItems(HorizontalAlign.Center)
    .padding({ left: 20, right: 20, top: 7, bottom: 7 })
    .borderRadius(18)
    .linearGradient(this.isActive(idx) ?
      { angle: 135, colors: [[this.accent(), 0], [this.accentSoft(), 1]] } :
      { angle: 180, colors: [['rgba(0,0,0,0)', 0], ['rgba(0,0,0,0)', 1]] })
    .border({ width: 1, color: this.isActive(idx) ? 'rgba(255,255,255,0.28)' : 'rgba(0,0,0,0)' })
    .shadow(this.isActive(idx) ?
      { radius: 12, color: this.nightMode ? 'rgba(99,146,255,0.42)' : 'rgba(47,107,255,0.36)', offsetY: 2 } :
      { radius: 0, color: 'rgba(0,0,0,0)' })
    .scale(this.isActive(idx) ? { x: 1.04, y: 1.04 } : { x: 1, y: 1 })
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
          colors: [['rgba(255,255,255,0)', 0],
            [this.nightMode ? 'rgba(255,255,255,0.30)' : 'rgba(255,255,255,0.90)', 0.5],
            ['rgba(255,255,255,0)', 1]]
        })
        .position({ x: '21%', y: 1 })
    }
    .width('56%')
    .borderRadius(24)
    .backgroundColor(this.dockBg())
    .backdropBlur(Theme.BLUR_TABDOCK)
    .border({ width: 1, color: this.dockBorder() })
    .shadow({ radius: 18, color: this.p().glassShadow, offsetY: 6 })
    .margin({ bottom: 14 })
  }
}
