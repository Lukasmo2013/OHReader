/**
 * 书籍详情页 —— 液体玻璃统一设计：玻璃顶栏 + 信息玻璃卡 + 底部玻璃 Dock 操作栏
 */
import { router, promptAction } from '@kit.ArkUI';
import { BookSource, BookInfoBean } from '../model/BookSource';
import { BookChapter } from '../model/Book';
import { DbHelper } from '../common/DbHelper';
import { Settings } from '../common/Settings';
import { Theme, UiPalette } from '../common/Theme';
import { PageParams } from '../common/RouterParams';
import { httpGet, parseBookInfo, parseToc, downloadBookChapters } from '../source/SourceManager';
import { saveWebBook } from '../book/BookManager';

interface DetailParams {
  origin: string;
  bookUrl: string;
  name: string;
  author: string;
  intro: string;
  coverUrl: string;
  kind: string;
  lastChapter: string;
}

@Entry
@Component
struct BookDetailPage {
  @State name: string = '';
  @State author: string = '';
  @State intro: string = '';
  @State coverUrl: string = '';
  @State kind: string = '';
  @State lastChapter: string = '';
  @State chapters: BookChapter[] = [];
  @State loading: boolean = true;
  @State inShelf: boolean = false;
  @State nightMode: boolean = Settings.getInstance().get().nightMode;
  @State downloading: boolean = false;
  @State dlDone: number = 0;
  @State dlTotal: number = 0;
  @State dlOk: number = -1;
  private src: BookSource | undefined = undefined;
  private bookUrl: string = '';
  private tocUrl: string = '';
  private info: BookInfoBean | undefined = undefined;

  // 统一转场（v2.1.11）：push/pop 页淡入微缩放，与页签方向转场同一时长节奏
  pageTransition(): void {
    PageTransitionEnter({ duration: Theme.MS_PAGE, curve: Curve.EaseOut })
      .opacity(0)
      .scale({ x: 0.97, y: 0.97 });
    PageTransitionExit({ duration: Theme.MS_PAGE_OUT, curve: Curve.EaseIn })
      .opacity(0)
      .scale({ x: 0.98, y: 0.98 });
  }

  private p(): UiPalette {
    return Theme.palette(this.nightMode);
  }

  async aboutToAppear(): Promise<void> {
    const p = router.getParams() as DetailParams;
    if (!p || !p.origin || !p.bookUrl) {
      router.back();
      return;
    }
    this.name = p.name;
    this.author = p.author;
    this.intro = p.intro;
    this.coverUrl = p.coverUrl;
    this.kind = p.kind;
    this.lastChapter = p.lastChapter;
    this.bookUrl = p.bookUrl;

    const db = DbHelper.getInstance();
    await db.whenReady();
    this.src = await db.getBookSource(p.origin);
    if (!this.src) {
      promptAction.showToast({ message: '书源丢失' });
      router.back();
      return;
    }
    // 检查是否已在书架
    const existing = await db.getBook(p.bookUrl);
    if (existing) {
      this.inShelf = true;
      this.tocUrl = existing.tocUrl;
      this.chapters = await db.getChapters(p.bookUrl);
      this.loading = false;
      if (this.chapters.length > 0) {
        this.lastChapter = this.chapters[this.chapters.length - 1].title;
      }
    } else {
      await this.fetchDetail();
    }
  }

  private async fetchDetail(): Promise<void> {
    if (!this.src) {
      return;
    }
    this.loading = true;
    try {
      const detailHtml = await httpGet(this.bookUrl, this.src.header);
      const info = parseBookInfo(this.src, detailHtml, this.bookUrl);
      this.info = info;
      if (info.name) {
        this.name = info.name;
      }
      if (info.author) {
        this.author = info.author;
      }
      if (info.intro) {
        this.intro = info.intro;
      }
      if (info.coverUrl) {
        this.coverUrl = info.coverUrl;
      }
      if (info.kind) {
        this.kind = info.kind;
      }
      const tocUrl = info.tocUrl || this.bookUrl;
      this.tocUrl = tocUrl;
      const tocHtml = await httpGet(tocUrl, this.src.header);
      this.chapters = parseToc(this.src, tocHtml, tocUrl, this.bookUrl);
      if (this.chapters.length > 0) {
        this.lastChapter = this.chapters[this.chapters.length - 1].title;
      }
    } catch (e) {
      promptAction.showToast({ message: `获取失败: ${e}` });
    } finally {
      this.loading = false;
    }
  }

  /** 详情规则解析失败时，用搜索结果字段兜底补全 */
  private ensureInfo(): BookInfoBean {
    let info = this.info;
    if (!info) {
      info = new BookInfoBean();
    }
    if (!info.name) {
      info.name = this.name;
    }
    if (!info.author) {
      info.author = this.author;
    }
    if (!info.intro) {
      info.intro = this.intro;
    }
    if (!info.coverUrl) {
      info.coverUrl = this.coverUrl;
    }
    if (!info.kind) {
      info.kind = this.kind;
    }
    if (!info.tocUrl) {
      info.tocUrl = this.tocUrl || this.bookUrl;
    }
    return info;
  }

  /** 目录为空时现场重抓一次（部分源偶发失败） */
  private async ensureChapters(): Promise<void> {
    if (this.chapters.length > 0 || !this.src) {
      return;
    }
    try {
      const tocUrl = this.tocUrl || this.bookUrl;
      const tocHtml = await httpGet(tocUrl, this.src.header);
      this.chapters = parseToc(this.src, tocHtml, tocUrl, this.bookUrl);
      if (this.chapters.length > 0) {
        this.lastChapter = this.chapters[this.chapters.length - 1].title;
      }
    } catch (e) {
      // 重抓失败，交由阅读页提示
    }
  }

  private async addToShelf(): Promise<void> {
    if (!this.src) {
      return;
    }
    try {
      const info = this.ensureInfo();
      await this.ensureChapters();
      const book = await saveWebBook(this.src, this.bookUrl, this.tocUrl || this.bookUrl, info, this.chapters);
      this.inShelf = true;
      promptAction.showToast({ message: `已加入：${book.name}` });
    } catch (e) {
      promptAction.showToast({ message: `加入书架失败: ${e}` });
    }
  }

  /** 详情页直接缓存全书正文（并发 3），离线阅读不卡页 */
  private async startDownload(): Promise<void> {
    if (!this.src || this.downloading || this.chapters.length === 0) {
      return;
    }
    this.downloading = true;
    this.dlDone = 0;
    this.dlTotal = this.chapters.length;
    const ok = await downloadBookChapters(this.src, this.bookUrl, this.chapters,
      (done: number, total: number): void => {
        this.dlDone = done;
        this.dlTotal = total;
      });
    this.dlOk = ok;
    this.downloading = false;
    promptAction.showToast({
      message: ok > 0 ? `下载完成 ${ok}/${this.chapters.length} 章，已可离线阅读` : '下载失败，请检查网络或书源'
    });
  }

  private async startReading(): Promise<void> {
    if (!this.inShelf) {
      await this.addToShelf();
    }
    const p = new PageParams();
    p.bookUrl = this.bookUrl;
    router.pushUrl({ url: 'pages/ReaderPage', params: p });
  }

  @Builder
  glassBackground() {
    Stack() {
      Column()
        .width('100%').height('100%')
        .linearGradient({
          angle: 150,
          colors: [[this.p().pageBgStart, 0], [this.p().pageBgMid, 0.5], [this.p().pageBgEnd, 1]]
        })
      Circle().width(280).height(280).fill(this.p().blobB).blur(60)
        .position({ x: '58%', y: '4%' })
      Circle().width(240).height(240).fill(this.p().blobA).blur(60)
        .position({ x: '-10%', y: '58%' })
    }
    .width('100%').height('100%')
    // v2.3.2 背景延伸至状态栏/导航条安全区，夜间不再露出浅色底栏
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      this.glassBackground()

      Column() {
        // 玻璃顶栏
        Row() {
          Text('←')
            .fontSize(20).fontColor(this.p().title)
            .padding({ left: 6, right: 12, top: 6, bottom: 6 })
            .onClick(() => {
              router.back();
            })
          Blank()
        }
        .width('94%')
        .padding({ left: 14, right: 18, top: 10, bottom: 10 })
        .margin({ top: 10 })
        .backgroundColor(this.p().glassFillStrong)
        .backdropBlur(Theme.BLUR_DOCK)
        .borderRadius(Theme.R_DOCK)
        .border({ width: 1, color: this.p().glassStroke })
        .shadow(Theme.glassShadowOf(this.p()))

        // 书籍信息玻璃卡
        Column() {
          Row() {
            if (this.coverUrl) {
              Image(this.coverUrl).width(100).height(140).objectFit(ImageFit.Cover).borderRadius(12)
            } else {
              Column() {
                Text(this.name.substring(0, 1)).fontSize(36).fontColor('#FFFFFF')
              }
              .width(100).height(140)
              .linearGradient({ angle: 135, colors: [['#1F6FEB', 0], ['#6FA8FF', 1]] })
              .borderRadius(12)
              .justifyContent(FlexAlign.Center)
            }
            Column() {
              Text(this.name).fontSize(18).fontWeight(FontWeight.Bold).fontColor(this.p().title)
              Text(this.author || '佚名').fontSize(13).fontColor(this.p().sub).margin({ top: 4 })
              if (this.kind) {
                Text(this.kind).fontSize(12).fontColor(this.p().sub).margin({ top: 4 })
              }
              if (this.lastChapter) {
                Text(`最新：${this.lastChapter}`).fontSize(12).fontColor(this.p().ok)
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).margin({ top: 6 })
              }
              Text(`${this.chapters.length} 章`).fontSize(12).fontColor(this.p().sub).margin({ top: 4 })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
            .margin({ left: 12 })
          }.width('100%')

          if (this.intro) {
            Column() {
              Text('简介').fontSize(14).fontColor(this.p().title).fontWeight(FontWeight.Medium).margin({ bottom: 4 })
              Text(this.intro).fontSize(13).fontColor(this.p().sub).maxLines(6).textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .width('100%').alignItems(HorizontalAlign.Start).margin({ top: 14 })
          }
        }
        .width('94%')
        .padding(16)
        .margin({ top: 12 })
        .backgroundColor(this.p().cardFill)
        .backdropBlur(Theme.BLUR_FLOAT)
        .borderRadius(Theme.R_CARD)
        .border({ width: 1, color: this.p().glassStroke })
        .shadow(Theme.glassShadowOf(this.p()))

        if (this.loading) {
          Column() {
            LoadingProgress().width(36).height(36)
          }.layoutWeight(1)
        } else {
          List() {
            ForEach(this.chapters, (c: BookChapter) => {
              ListItem() {
                Text(c.title)
                  .fontSize(14).fontColor(this.p().title)
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
                  .padding({ left: 14, right: 14, top: 11, bottom: 11 })
                  .backgroundColor(this.p().cardFill)
                  .borderRadius(12)
                  .border({ width: 1, color: this.p().glassStroke })
              }
              .margin({ bottom: 6 })
              .onClick(async () => {
                if (!this.inShelf) {
                  await this.addToShelf();
                }
                const p = new PageParams();
                p.bookUrl = this.bookUrl;
                p.startIndex = `${c.index}`;
                router.pushUrl({ url: 'pages/ReaderPage', params: p });
              })
            }, (c: BookChapter): string => `${c.index}-${c.title}`)
          }
          .layoutWeight(1).width('100%').padding({ left: 16, right: 16, top: 12, bottom: 90 })
        }
      }.width('100%').height('100%')

      // 底部玻璃 Dock 操作栏
      Row() {
        Text(this.inShelf ? '已在书架' : '加入书架')
          .fontSize(15)
          .fontColor(this.inShelf ? this.p().sub : '#FFFFFF')
          .padding({ top: 12, bottom: 12 })
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .backgroundColor(this.inShelf ? 'rgba(0,0,0,0.001)' : this.p().accent)
          .borderRadius(Theme.R_CHIP)
          .clickEffect({ level: ClickEffectLevel.LIGHT })
          .border({ width: 1, color: this.inShelf ? this.p().glassStroke : this.p().accent })
          .onClick(() => {
            if (!this.inShelf) {
              this.addToShelf();
            }
          })
        Text(this.downloading ? `下载 ${this.dlDone}/${this.dlTotal}`
          : (this.dlOk > 0 ? `已下载 ${this.dlOk} 章` : '下载全章'))
          .fontSize(15)
          .fontColor(this.downloading ? this.p().sub : '#FFFFFF')
          .padding({ top: 12, bottom: 12 })
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .backgroundColor(this.downloading ? 'rgba(0,0,0,0.001)' : this.p().accentSoft)
          .borderRadius(Theme.R_CHIP)
          .clickEffect({ level: ClickEffectLevel.LIGHT })
          .border({ width: 1, color: this.p().glassStroke })
          .margin({ left: 12 })
          .onClick(() => {
            if (!this.loading && !this.downloading) {
              if (this.chapters.length === 0) {
                promptAction.showToast({ message: '目录为空，请先刷新详情' });
                return;
              }
              this.startDownload();
            }
          })
        Text('开始阅读')
          .fontSize(15).fontColor('#FFFFFF')
          .padding({ top: 12, bottom: 12 })
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .backgroundColor(this.p().ok)
          .borderRadius(Theme.R_CHIP)
          .clickEffect({ level: ClickEffectLevel.LIGHT })
          .margin({ left: 12 })
          .onClick(() => {
            if (!this.loading) {
              this.startReading();
            }
          })
      }
      .width('88%')
      .padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .margin({ bottom: 16 })
      .backgroundColor(this.p().glassFillStrong)
      .backdropBlur(Theme.BLUR_PANEL)
      .borderRadius(Theme.R_DOCK)
      .border({ width: 1, color: this.p().glassStroke })
      .shadow(Theme.glassShadowOf(this.p()))
    }
    .width('100%').height('100%')
  }
}
