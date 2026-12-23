/**
 * 阅读器目录玻璃抽屉：章节列表 + 当前位置高亮 + 跳转
 */
import { BookChapter } from '../model/Book';
import { Theme, UiPalette } from '../common/Theme';

@Component
export struct ReaderTocPanel {
  @Prop chapters: BookChapter[] = [];
  @Prop currentIndex: number = 0;
  nightMode: boolean = false;
  onPick: (index: number) => void = (index: number): void => {
  };

  private p(): UiPalette {
    return Theme.palette(this.nightMode);
  }

  build() {
    Column() {
      Text('目录')
        .fontSize(16).fontWeight(FontWeight.Bold)
        .fontColor(this.p().title)
        .margin({ top: 16, bottom: 8 })
      List() {
        ForEach(this.chapters, (c: BookChapter) => {
          ListItem() {
            Text(c.title)
              .fontSize(14)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .fontColor(c.index === this.currentIndex ? this.p().accent : this.p().title)
              .backgroundColor(c.index === this.currentIndex ? this.p().dockActive : Color.Transparent)
              .borderRadius(10)
              .width('100%')
              .padding({ left: 16, right: 16, top: 10, bottom: 10 })
          }
          .onClick(() => {
            this.onPick(c.index);
          })
        }, (c: BookChapter): string => `${c.index}-${c.title}`)
      }
      .width('100%')
      .layoutWeight(1)
      .padding({ left: 8, right: 8, bottom: 12 })
    }
    .width('72%')
    .height('100%')
    .backgroundColor(this.p().glassFillStrong)
    .backdropBlur(Theme.BLUR_PANEL)
    .border({ width: 1, color: this.p().glassStroke })
    .shadow(Theme.glassShadowOf(this.p()))
    // 统一入场（v2.1.11）：与底部 Dock 浮层同节奏，自左滑入+淡入
    .transition(TransitionEffect.OPACITY
      .combine(TransitionEffect.move(TransitionEdge.START))
      .animation({ duration: Theme.MS_FLOAT, curve: Curve.EaseOut }))
  }
}
