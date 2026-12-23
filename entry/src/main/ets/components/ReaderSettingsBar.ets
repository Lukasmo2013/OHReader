/**
 * 阅读器底部玻璃设置面板：翻页模式 / 字号 / 行距 / 段距 / 字距 / 背景色 / 夜间 / 段首缩进
 */
import { Settings, ReadSettings } from '../common/Settings';
import { Theme, UiPalette } from '../common/Theme';

const TURN_MODES: string[][] = [['none', '无特效'], ['cover', '覆盖'], ['fade', '淡入']];
// 段距芯片：[空行数, 展示名]
const PARA_GAPS: string[][] = [['0', '紧凑'], ['1', '标准'], ['2', '宽松']];
// 字距芯片：[fp 值, 展示名]
const LETTER_GAPS: string[][] = [['0', '标准'], ['0.5', '适中'], ['1', '宽松']];

@Component
export struct ReaderSettingsBar {
  @Link settings: ReadSettings;
  nightMode: boolean = false;
  onSettingsChanged: () => void = (): void => {
  };

  private p(): UiPalette {
    return Theme.palette(this.nightMode);
  }

  private chipBg(active: boolean): string {
    return active ? this.p().accent : this.p().glassFill;
  }

  private chipFg(active: boolean): string {
    return active ? '#FFFFFF' : this.p().title;
  }

  private changeFontSize(delta: number): void {
    const s = Settings.getInstance();
    const v = this.settings.fontSize + delta;
    if (v >= 14 && v <= 36) {
      s.setFontSize(v);
      this.settings = s.get();
      this.onSettingsChanged();
    }
  }

  private changeLineHeight(v: number): void {
    const s = Settings.getInstance();
    s.setLineHeight(v);
    this.settings = s.get();
    this.onSettingsChanged();
  }

  private changeParagraphGap(v: number): void {
    const s = Settings.getInstance();
    s.setParagraphGap(v);
    this.settings = s.get();
    this.onSettingsChanged();
  }

  private changeLetterSpacing(v: number): void {
    const s = Settings.getInstance();
    s.setLetterSpacing(v);
    this.settings = s.get();
    this.onSettingsChanged();
  }

  private changeTurnMode(mode: string): void {
    const s = Settings.getInstance();
    s.setPageTurnMode(mode);
    this.settings = s.get();
    this.onSettingsChanged();
  }

  private pickBg(bg: string, text: string): void {
    const s = Settings.getInstance();
    s.setBgColor(bg, text);
    this.settings = s.get();
    this.onSettingsChanged();
  }

  private toggleNight(on: boolean): void {
    const s = Settings.getInstance();
    s.setNightMode(on);
    this.settings = s.get();
    this.onSettingsChanged();
  }

  private toggleIndent(on: boolean): void {
    const s = Settings.getInstance();
    s.setParagraphIndent(on);
    this.settings = s.get();
    this.onSettingsChanged();
  }

  @Builder
  sectionLabel(t: string) {
    Text(t).fontSize(13).fontColor(this.p().sub).width(56)
  }

  build() {
    // 面板行数增多，加滚动保护：超高时内部滑动，不致于溢出屏幕
    Scroll() {
    Column() {
      // 翻页特效模式
      Row() {
        this.sectionLabel('翻页')
        ForEach(TURN_MODES, (m: string[]) => {
          Text(m[1])
            .fontSize(13)
            .fontColor(this.chipFg(this.settings.pageTurnMode === m[0]))
            .padding({ left: 14, right: 14, top: 7, bottom: 7 })
            .backgroundColor(this.chipBg(this.settings.pageTurnMode === m[0]))
            .borderRadius(Theme.R_CHIP)
            .border({ width: 1, color: this.p().glassStroke })
            .margin({ right: 8 })
            .onClick(() => {
              this.changeTurnMode(m[0]);
            })
        })
      }.width('100%').margin({ bottom: 14 })

      // 字号
      Row() {
        this.sectionLabel('字号')
        Text('A-')
          .fontSize(14).fontColor(this.p().title)
          .padding({ left: 14, right: 14, top: 7, bottom: 7 })
          .backgroundColor(this.p().glassFill)
          .borderRadius(Theme.R_CHIP)
          .border({ width: 1, color: this.p().glassStroke })
          .onClick(() => {
            this.changeFontSize(-1);
          })
        Text(`${this.settings.fontSize}`)
          .fontSize(14).fontColor(this.p().title).margin({ left: 12, right: 12 })
        Text('A+')
          .fontSize(14).fontColor(this.p().title)
          .padding({ left: 14, right: 14, top: 7, bottom: 7 })
          .backgroundColor(this.p().glassFill)
          .borderRadius(Theme.R_CHIP)
          .border({ width: 1, color: this.p().glassStroke })
          .onClick(() => {
            this.changeFontSize(1);
          })
      }.width('100%').margin({ bottom: 14 })

      // 行距
      Row() {
        this.sectionLabel('行距')
        ForEach([1.4, 1.6, 1.8, 2.0], (v: number) => {
          Text(`${v}`)
            .fontSize(13)
            .fontColor(this.chipFg(this.settings.lineHeight === v))
            .padding({ left: 14, right: 14, top: 6, bottom: 6 })
            .backgroundColor(this.chipBg(this.settings.lineHeight === v))
            .borderRadius(Theme.R_CHIP)
            .border({ width: 1, color: this.p().glassStroke })
            .margin({ right: 8 })
            .onClick(() => {
              this.changeLineHeight(v);
            })
        })
      }.width('100%').margin({ bottom: 14 })

      // 段距（段间空行数：0紧凑 / 1标准 / 2宽松）
      Row() {
        this.sectionLabel('段距')
        ForEach(PARA_GAPS, (g: string[]) => {
          Text(g[1])
            .fontSize(13)
            .fontColor(this.chipFg(this.settings.paragraphGap === Number(g[0])))
            .padding({ left: 14, right: 14, top: 6, bottom: 6 })
            .backgroundColor(this.chipBg(this.settings.paragraphGap === Number(g[0])))
            .borderRadius(Theme.R_CHIP)
            .border({ width: 1, color: this.p().glassStroke })
            .margin({ right: 8 })
            .onClick(() => {
              this.changeParagraphGap(Number(g[0]));
            })
        })
      }.width('100%').margin({ bottom: 14 })

      // 字距（fp：0标准 / 0.5适中 / 1宽松）
      Row() {
        this.sectionLabel('字距')
        ForEach(LETTER_GAPS, (g: string[]) => {
          Text(g[1])
            .fontSize(13)
            .fontColor(this.chipFg(this.settings.letterSpacing === Number(g[0])))
            .padding({ left: 14, right: 14, top: 6, bottom: 6 })
            .backgroundColor(this.chipBg(this.settings.letterSpacing === Number(g[0])))
            .borderRadius(Theme.R_CHIP)
            .border({ width: 1, color: this.p().glassStroke })
            .margin({ right: 8 })
            .onClick(() => {
              this.changeLetterSpacing(Number(g[0]));
            })
        })
      }.width('100%').margin({ bottom: 14 })

      // 背景色
      Row() {
        this.sectionLabel('背景')
        ForEach([
          ['#F7F4EF', '#3B3B3B'],
          ['#FFFFFF', '#222222'],
          ['#E8E2CE', '#4A4433'],
          ['#E2EFE2', '#33433A'],
          ['#000000', '#B5B9C0']
        ], (pair: string[]) => {
          Circle()
            .width(28).height(28)
            .fill(pair[0])
            .stroke(this.settings.bgColor === pair[0] ? this.p().accent : this.p().glassStroke)
            .strokeWidth(this.settings.bgColor === pair[0] ? 3 : 1)
            .margin({ right: 12 })
            .onClick(() => {
              this.pickBg(pair[0], pair[1]);
            })
        })
      }.width('100%').margin({ bottom: 14 })

      // 夜间 & 缩进
      Row() {
        Text('夜间模式').fontSize(14).fontColor(this.p().title)
        Blank()
        Toggle({ type: ToggleType.Switch, isOn: this.settings.nightMode })
          .selectedColor(this.p().accent)
          .onChange((on: boolean) => {
            this.toggleNight(on);
          })
      }.width('100%').margin({ bottom: 8 })

      Row() {
        Text('段首缩进').fontSize(14).fontColor(this.p().title)
        Blank()
        Toggle({ type: ToggleType.Switch, isOn: this.settings.paragraphIndent })
          .onChange((on: boolean) => {
            this.toggleIndent(on);
          })
      }.width('100%').margin({ bottom: 8 })

      // 自适应排版：合并硬换行截断的段落、过滤无关字符后规范分段
      Row() {
        Text('自适应排版').fontSize(14).fontColor(this.p().title)
        Text('自动过滤 <br> 等杂质并重排段落')
          .fontSize(11).fontColor(this.p().sub).margin({ left: 8 })
          .layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.settings.adaptiveLayout })
          .selectedColor(this.p().accent)
          .onChange((on: boolean) => {
            const s = Settings.getInstance();
            s.setAdaptiveLayout(on);
            this.settings = s.get();
            this.onSettingsChanged();
          })
      }.width('100%').margin({ bottom: 8 })

      // 状态栏/底部导航条显隐（全屏沉浸开关）
      Row() {
        Text('状态栏/导航条').fontSize(14).fontColor(this.p().title)
        Blank()
        Toggle({ type: ToggleType.Switch, isOn: this.settings.systemBarVisible })
          .selectedColor(this.p().accent)
          .onChange((on: boolean) => {
            const s = Settings.getInstance();
            s.setSystemBarVisible(on);
            this.settings = s.get();
            this.onSettingsChanged();
          })
      }.width('100%')
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 16, bottom: 16 })
    }
    .scrollBar(BarState.Auto)
    .width('100%')
    .constraintSize({ maxHeight: 400 })
    .backgroundColor(this.p().glassFillStrong)
    .backdropBlur(Theme.BLUR_BAR)
    .borderRadius({ topLeft: Theme.R_DOCK, topRight: Theme.R_DOCK })
    .border({ width: 1, color: this.p().glassStroke })
  }
}
