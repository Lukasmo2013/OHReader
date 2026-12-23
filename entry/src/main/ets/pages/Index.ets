/**
 * 主页 —— 液体玻璃设计语言：渐变底+光斑、玻璃顶栏、底部圆角 Dock（书架/搜索/导入/我的）
 */
import { router, promptAction } from '@kit.ArkUI';
import { Book } from '../model/Book';
import { DbHelper } from '../common/DbHelper';
import { Settings } from '../common/Settings';
import { Theme, UiPalette } from '../common/Theme';
import { PageParams } from '../common/RouterParams';
import { swipeToNextTab, swipeToPrevTab, resetNavDirection, tabEnterDx, tabExitDx } from '../common/TabNav';
import { TabDockBar } from '../components/TabDockBar';
import { applyThemeSystemBar } from '../common/SystemBar';

// 自动封面：按书名哈希选渐变（素雅蓝青金紫系，日夜通用）
interface CoverPalette {
  from: string;
  to: string;
}

const COVER_PALETTES: CoverPalette[] = [
  { from: '#2F5C8F', to: '#5E93E0' },  // 黛蓝
  { from: '#3D7A6B', to: '#6FBFA2' },  // 松绿
  { from: '#6A5A9E', to: '#9E8BD4' },  // 鸢尾紫
  { from: '#8A6D3B', to: '#C9A86A' },  // 流金
  { from: '#41566E', to: '#7289A6' },  // 石墨蓝
  { from: '#8F5B63', to: '#C48B93' },  // 藕荷红
  { from: '#2E6A8F', to: '#63A9CC' },  // 湖青
  { from: '#5A5F78', to: '#8D93B0' },  // 雾灰蓝
];

function coverPaletteOf(name: string): CoverPalette {
  let h = 0;
  for (let i = 0; i < name.length; i++) {
    h = (h * 31 + name.charCodeAt(i)) >>> 0;
  }
  return COVER_PALETTES[h % COVER_PALETTES.length];
}

@Entry
@Component
struct Index {
  @State books: Book[] = [];
  @State loading: boolean = true;
  @State nightMode: boolean = Settings.getInstance().get().nightMode;
  @State manageMode: boolean = false;
  @State selected: Set<string> = new Set();
  @State coverFailed: Set<string> = new Set();  // 封面加载失败的书（回退色块）
  @State globalBgMode: string = Settings.getInstance().get().globalBgMode;
  @State globalBgImage: string = Settings.getInstance().get().globalBgImage;
  @State sortMode: string = 'time'; // time | title（承接旧书架页的排序）
  @State autoCover: boolean = Settings.getInstance().get().autoCover;
  @State shelfLayout: string = Settings.getInstance().get().shelfLayout; // grid | list

  async aboutToAppear(): Promise<void> {
    await this.reload();
  }

  onPageShow(): void {
    this.globalBgMode = Settings.getInstance().get().globalBgMode;
    this.globalBgImage = Settings.getInstance().get().globalBgImage;
    this.autoCover = Settings.getInstance().get().autoCover;
    this.shelfLayout = Settings.getInstance().get().shelfLayout;
    applyThemeSystemBar(this.getUIContext().getHostContext(),
      Settings.getInstance().get().nightMode);
    this.reload();
    // 转场求值完成后复位，后续非 tab 切换（进详情页等）走中性淡入
    resetNavDirection();
  }

  // 方向转场：左右滑动切 tab 时页面随滑动方向滑入滑出（translate 由 TabNav 按方向给出）；
  // 中性（冷启动/详情页进出）时 dx=0，即原地淡入淡出。
  pageTransition(): void {
    PageTransitionEnter({ duration: Theme.MS_PAGE, curve: Curve.EaseOut })
      .translate({ x: tabEnterDx() })
      .opacity(0);
    PageTransitionExit({ duration: Theme.MS_PAGE_OUT, curve: Curve.EaseIn })
      .translate({ x: tabExitDx() })
      .opacity(0);
  }

  private async reload(): Promise<void> {
    const db = DbHelper.getInstance();
    await db.whenReady();
    const list = await db.getBooks(false);
    if (this.sortMode === 'title') {
      list.sort((a: Book, b: Book): number => a.name.localeCompare(b.name, 'zh'));
    } else {
      list.sort((a: Book, b: Book): number => b.durChapterTime - a.durChapterTime);
    }
    this.books = list;
    this.nightMode = Settings.getInstance().get().nightMode;
    this.loading = false;
  }

  private p(): UiPalette {
    return Theme.palette(this.nightMode);
  }

  @Builder
  glassBackground() {
    Stack() {
      if (this.globalBgMode === 'image' && this.globalBgImage) {
        // 自定义背景图：铺满 + 半透明 scrim 保证玻璃卡片可读
        Image('file://' + this.globalBgImage)
          .width('100%').height('100%')
          .objectFit(ImageFit.Cover)
        Column()
          .width('100%').height('100%')
          .backgroundColor(this.nightMode ? 'rgba(16,19,24,0.55)' : 'rgba(247,244,239,0.45)')
      } else if (this.globalBgMode === 'read') {
        // 复用阅读底色
        Column()
          .width('100%').height('100%')
          .backgroundColor(Settings.getInstance().get().bgColor)
      } else {
        Column()
          .width('100%').height('100%')
          .linearGradient({
            angle: 150,
            colors: [[this.p().pageBgStart, 0], [this.p().pageBgMid, 0.5], [this.p().pageBgEnd, 1]]
          })
        // 柔光光斑仅点缀默认渐变背景；图片/阅读底色模式不叠加，避免色块遮挡
        Circle().width(300).height(300).fill(this.p().blobA).blur(60)
          .position({ x: '-8%', y: '6%' })
        Circle().width(260).height(260).fill(this.p().blobB).blur(60)
          .position({ x: '68%', y: '52%' })
        Circle().width(200).height(200).fill(this.p().blobC).blur(60)
          .position({ x: '12%', y: '70%' })
      }
    }
    .width('100%').height('100%')
    // v2.3.2 背景延伸至状态栏/导航条安全区，夜间不再露出浅色底栏
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
  }

  @Builder
  chipButton(label: string, active: boolean, danger: boolean, cb: () => void) {
    Text(label)
      .fontSize(13)
      .fontColor(active ? '#FFFFFF' : (danger ? this.p().danger : this.p().title))
      .padding({ left: 14, right: 14, top: 8, bottom: 8 })
      .backgroundColor(active ? (danger ? this.p().danger : this.p().accent) : 'rgba(0,0,0,0.001)')
      .borderRadius(Theme.R_CHIP)
      .border({ width: 1, color: active ? 'rgba(0,0,0,0)' : this.p().glassStroke })
      .clickEffect({ level: ClickEffectLevel.LIGHT })
      .onClick(() => {
        cb();
      })
  }

  private removeSelected(): void {
    if (this.selected.size === 0) {
      promptAction.showToast({ message: '请先选择书籍' });
      return;
    }
    AlertDialog.show({
      message: `移除选中的 ${this.selected.size} 本书？（不会删除书源上的原书）`,
      primaryButton: { value: '取消', action: () => {
      } },
      secondaryButton: {
        value: '移除', fontColor: this.p().danger,
        action: () => {
          const urls: string[] = [];
          this.selected.forEach((u: string): void => {
            urls.push(u);
          });
          const db = DbHelper.getInstance();
          const tasks: Promise<void>[] = [];
          for (const u of urls) {
            tasks.push(db.deleteBook(u));
          }
          Promise.all(tasks).then((): void => {
            this.selected = new Set();
            this.reload();
            promptAction.showToast({ message: '已移除' });
          });
        }
      }
    });
  }

  /** 按类型取封面渐变（10 绿 TXT / 11 紫 EPUB / 12 赤 PDF / 13 棕 Word /
   * 14 青 Excel / 15 橙 PPT / 其他 蓝） */
  coverGrad(type: number): LinearGradient {
    if (type === 10) {
      return { angle: 135, colors: [['#3D8B6E', 0], ['#5FC79B', 1]] };
    }
    if (type === 11) {
      return { angle: 135, colors: [['#7A5AF8', 0], ['#A98BFF', 1]] };
    }
    if (type === 12) {
      return { angle: 135, colors: [['#C2453D', 0], ['#F08A7A', 1]] };
    }
    if (type === 13) {
      return { angle: 135, colors: [['#8A5A2B', 0], ['#C89B6A', 1]] };
    }
    if (type === 14) {
      return { angle: 135, colors: [['#1F7A6B', 0], ['#4FB8A5', 1]] };
    }
    if (type === 15) {
      return { angle: 135, colors: [['#B4632A', 0], ['#E89A5C', 1]] };
    }
    return { angle: 135, colors: [['#1F6FEB', 0], ['#6FA8FF', 1]] };
  }

  /** 无网络封面/无自动封面的字母封面：按类型渐变 */
  @Builder
  coverFallback(book: Book, w: string | number, h: string | number, fontSize: number,
    r: number | BorderRadiuses) {
    Column() {
      Text(book.name.substring(0, 1))
        .fontSize(fontSize).fontColor('#FFFFFF').fontWeight(FontWeight.Bold)
    }
    .width(w).height(h)
    .justifyContent(FlexAlign.Center)
    .linearGradient(this.coverGrad(book.type))
    .borderRadius(r)
  }

  /** 自动封面：按书名哈希取雅致渐变 + 首字 + 细金线装帧（网格尺寸 h150） */
  @Builder
  autoCoverArt(book: Book, h: number, r: number | BorderRadiuses) {
    Stack() {
      Column() {
        Text(book.name.substring(0, 1))
          .fontSize(h >= 140 ? 42 : 26)
          .fontColor('#FFFFFF').fontWeight(FontWeight.Bold)
          .textShadow({ radius: 6, color: 'rgba(0,0,0,0.28)', offsetY: 2 })
          .margin({ top: h >= 140 ? 10 : 4 })
      }
      .width('100%').height('100%')
      .justifyContent(FlexAlign.Center)
      // 顶部玻璃反光
      Column()
        .width('120%').height('38%')
        .linearGradient({ angle: 180, colors: [['rgba(255,255,255,0.22)', 0], ['rgba(255,255,255,0)', 1]] })
        .position({ x: '-10%', y: 0 })
      // 底部装帧细线
      Column()
        .width('46%').height(1.5)
        .borderRadius(1)
        .backgroundColor('rgba(255,255,255,0.5)')
        .position({ x: '27%', y: '78%' })
    }
    .width('100%').height(h)
    .linearGradient({ angle: 135, colors: [[coverPaletteOf(book.name).from, 0], [coverPaletteOf(book.name).to, 1]] })
    .borderRadius(r)
    .clip(true)
  }

  @Builder
  bookCard(book: Book) {
    Column() {
      Stack({ alignContent: Alignment.Bottom }) {
        // 封面：真实封面优先；无封面/加载失败时若开启自动封面则生成雅致渐变封面
        if (book.coverUrl && !this.coverFailed.has(book.bookUrl)) {
          Image(book.coverUrl)
            .width('100%').height(150)
            .objectFit(ImageFit.Cover)
            .borderRadius({ topLeft: Theme.R_CARD, topRight: Theme.R_CARD })
            .alt('')
            .autoResize(true)
            .onError((): void => {
              if (!this.coverFailed.has(book.bookUrl)) {
                this.coverFailed.add(book.bookUrl);
                this.coverFailed = new Set(this.coverFailed);
              }
            })
        } else if (this.autoCover) {
          this.autoCoverArt(book, 150, { topLeft: Theme.R_CARD, topRight: Theme.R_CARD })
        } else {
          this.coverFallback(book, '100%', 150, 40, { topLeft: Theme.R_CARD, topRight: Theme.R_CARD })
        }
        // 管理模式勾选角标
        if (this.manageMode) {
          Column() {
            Text(this.selected.has(book.bookUrl) ? '✓' : '')
              .fontSize(14).fontColor('#FFFFFF').fontWeight(FontWeight.Bold)
          }
          .width(24).height(24)
          .justifyContent(FlexAlign.Center)
          .backgroundColor(this.selected.has(book.bookUrl) ?
            this.p().accent : 'rgba(255,255,255,0.5)')
          .borderRadius(12)
          .position({ x: '78%', y: 8 })
        }
        Text(book.author || '未知')
          .fontSize(11).fontColor('#FFFFFF')
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .padding(6)
          .backgroundColor('rgba(0,0,0,0.35)')
          .backdropBlur(Theme.BLUR_MICRO)
      }
      Text(book.name)
        .fontSize(14).fontWeight(FontWeight.Medium)
        .fontColor(this.p().title)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 8 })
      Text(book.durChapterTitle ? `读到 ${book.durChapterTitle}` : '未开始')
        .fontSize(11)
        .fontColor(this.p().sub)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 2, bottom: 8 })
    }
    .width('100%')
    .backgroundColor(this.p().cardFill)
    .backdropBlur(Theme.BLUR_CARD)
    .borderRadius(Theme.R_CARD)
    .border({ width: 1, color: this.manageMode && this.selected.has(book.bookUrl) ?
      this.p().accent : this.p().glassStroke })
    .shadow(Theme.glassShadowOf(this.p()))
    .onClick(() => {
      if (this.manageMode) {
        if (this.selected.has(book.bookUrl)) {
          this.selected.delete(book.bookUrl);
        } else {
          this.selected.add(book.bookUrl);
        }
        this.selected = new Set(this.selected);
      } else {
        const p = new PageParams();
        p.bookUrl = book.bookUrl;
        resetNavDirection(); // 进详情页及其返回均为中性转场
        router.pushUrl({ url: 'pages/ReaderPage', params: p });
      }
    })
    .gesture(
      LongPressGesture()
        .onAction(() => {
          if (this.manageMode) {
            return;
          }
          AlertDialog.show({
            title: book.name,
            message: '从书架移除？（不会删除书源上的原书）',
            primaryButton: {
              value: '取消',
              action: () => {
              }
            },
            secondaryButton: {
              value: '移除',
              fontColor: this.p().danger,
              action: () => {
                DbHelper.getInstance().deleteBook(book.bookUrl).then(() => {
                  this.reload();
                });
              }
            }
          });
        })
    )
  }

  /** 按行展示：左小封面 + 书名/作者/进度 + 进度条，同套玻璃卡片语言 */
  @Builder
  bookRow(book: Book) {
    Row({ space: 12 }) {
      Stack({ alignContent: Alignment.Bottom }) {
        if (book.coverUrl && !this.coverFailed.has(book.bookUrl)) {
          Image(book.coverUrl)
            .width(56).height(76)
            .objectFit(ImageFit.Cover)
            .borderRadius(8)
            .alt('')
            .autoResize(true)
            .onError((): void => {
              if (!this.coverFailed.has(book.bookUrl)) {
                this.coverFailed.add(book.bookUrl);
                this.coverFailed = new Set(this.coverFailed);
              }
            })
        } else if (this.autoCover) {
          this.autoCoverArt(book, 76, 8)
        } else {
          Column() {
            Text(book.name.substring(0, 1))
              .fontSize(26).fontColor('#FFFFFF').fontWeight(FontWeight.Bold)
          }
          this.coverFallback(book, 56, 76, 26, 8)
        }
        if (this.manageMode) {
          Column() {
            Text(this.selected.has(book.bookUrl) ? '✓' : '')
              .fontSize(12).fontColor('#FFFFFF').fontWeight(FontWeight.Bold)
          }
          .width(20).height(20)
          .justifyContent(FlexAlign.Center)
          .backgroundColor(this.selected.has(book.bookUrl) ?
            this.p().accent : 'rgba(255,255,255,0.5)')
          .borderRadius(10)
          .position({ x: 34, y: 4 })
        }
      }
      .width(56).height(76)
      .border({ width: 1, color: 'rgba(0,0,0,0.06)' })
      .borderRadius(8)
      .clip(true)

      Column({ space: 4 }) {
        Text(book.name)
          .fontSize(15).fontWeight(FontWeight.Medium)
          .fontColor(this.p().title)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(book.author || '未知')
          .fontSize(12).fontColor(this.p().sub)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text('').fontSize(2)
        // 阅读进度条（有章节进度才显示）
        if (book.totalChapterNum > 0 && book.durChapterTitle) {
          Row({ space: 6 }) {
            Column() {
              Column()
                .width(`${Math.min(100, Math.round((book.durChapterIndex + 1) * 100 / book.totalChapterNum))}%`)
                .height(3).borderRadius(2)
                .backgroundColor(this.p().accent)
            }
            .layoutWeight(1).height(3).borderRadius(2)
            .backgroundColor(this.p().glassStroke)
            .clip(true)
            Text(`${book.durChapterIndex + 1}/${book.totalChapterNum}`)
              .fontSize(10).fontColor(this.p().sub)
          }
          .width('100%')
        } else {
          Text(book.durChapterTitle ? `读到 ${book.durChapterTitle}` : '未开始')
            .fontSize(11)
            .fontColor(this.p().sub)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Text('›')
        .fontSize(18).fontColor(this.p().sub)
        .opacity(0.6)
    }
    .width('100%')
    .padding({ left: 12, right: 14, top: 12, bottom: 12 })
    .backgroundColor(this.p().cardFill)
    .backdropBlur(Theme.BLUR_CARD)
    .borderRadius(Theme.R_CARD)
    .border({ width: 1, color: this.manageMode && this.selected.has(book.bookUrl) ?
      this.p().accent : this.p().glassStroke })
    .shadow(Theme.glassShadowOf(this.p()))
    .onClick(() => {
      if (this.manageMode) {
        if (this.selected.has(book.bookUrl)) {
          this.selected.delete(book.bookUrl);
        } else {
          this.selected.add(book.bookUrl);
        }
        this.selected = new Set(this.selected);
      } else {
        const p = new PageParams();
        p.bookUrl = book.bookUrl;
        resetNavDirection();
        router.pushUrl({ url: 'pages/ReaderPage', params: p });
      }
    })
    .gesture(
      LongPressGesture()
        .onAction(() => {
          if (this.manageMode) {
            return;
          }
          AlertDialog.show({
            title: book.name,
            message: '从书架移除？（不会删除书源上的原书）',
            primaryButton: {
              value: '取消',
              action: () => {
              }
            },
            secondaryButton: {
              value: '移除',
              fontColor: this.p().danger,
              action: () => {
                DbHelper.getInstance().deleteBook(book.bookUrl).then(() => {
                  this.reload();
                });
              }
            }
          });
        })
    )
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      this.glassBackground()

      Column() {
        // 玻璃顶栏
        Row() {
          Text('书架')
            .fontSize(22).fontWeight(FontWeight.Bold)
            .fontColor(this.p().title)
          Text(`${this.books.length} 本`)
            .fontSize(12).fontColor(this.p().sub)
            .margin({ left: 8 })
          Blank()
          this.chipButton(this.shelfLayout === 'grid' ? '按行' : '网格', false, false, () => {
            this.shelfLayout = this.shelfLayout === 'grid' ? 'list' : 'grid';
            Settings.getInstance().setShelfLayout(this.shelfLayout);
          })
          this.chipButton('封面', this.autoCover, false, () => {
            this.autoCover = !this.autoCover;
            Settings.getInstance().setAutoCover(this.autoCover);
            promptAction.showToast({ message: this.autoCover ? '已启用自动封面' : '已关闭自动封面' });
          })
          this.chipButton(this.sortMode === 'time' ? '按阅读' : '按书名', false, false, () => {
            this.sortMode = this.sortMode === 'time' ? 'title' : 'time';
            this.reload();
          })
          this.chipButton(this.manageMode ? '完成' : '管理', this.manageMode, false, () => {
            this.manageMode = !this.manageMode;
            this.selected = new Set();
          })
        }
        .width('94%')
        .padding({ left: 18, right: 14, top: 14, bottom: 14 })
        .backgroundColor(this.p().glassFill)
        .backdropBlur(Theme.BLUR_BAR)
        .borderRadius(Theme.R_DOCK)
        .border({ width: 1, color: this.p().glassStroke })
        .shadow(Theme.glassShadowOf(this.p()))
        .margin({ top: 10 })

        if (this.loading) {
          Column() {
            LoadingProgress().width(40).height(40)
          }.width('100%').layoutWeight(1)
        } else if (this.books.length === 0) {
          Column() {
            Text('书架空空如也')
              .fontSize(16).fontColor(this.p().title)
            Text('点击底部「搜索」找书，或在搜索页「导入」读本地文件')
              .fontSize(13).fontColor(this.p().sub)
              .margin({ top: 8 })
          }
          .width('100%').layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          if (this.shelfLayout === 'grid') {
            Grid() {
              ForEach(this.books, (book: Book, index: number) => {
                GridItem() {
                  this.bookCard(book)
                }
                // v2.2.0 书架卡片错峰入场：淡入+微缩放，按索引递增延迟（封顶 12 张）
                .transition(TransitionEffect.OPACITY
                  .combine(TransitionEffect.scale({ x: 0.92, y: 0.92 }))
                  .animation({ duration: Theme.MS_FLOAT, curve: Curve.EaseOut,
                    delay: Math.min(index, 12) * 45 }))
              }, (book: Book): string => book.bookUrl)
            }
            .columnsTemplate('1fr 1fr 1fr')
            .columnsGap(12)
            .rowsGap(12)
            .padding({ left: 16, right: 16, top: 14, bottom: 92 })
            .layoutWeight(1)
            .scrollBar(BarState.Auto)
          } else {
            List({ space: 10 }) {
              ForEach(this.books, (book: Book, index: number) => {
                ListItem() {
                  this.bookRow(book)
                }
                // v2.2.0 书架列表行错峰入场（与网格视图同一手感）
                .transition(TransitionEffect.OPACITY
                  .combine(TransitionEffect.translate({ y: 16 }))
                  .animation({ duration: Theme.MS_FLOAT, curve: Curve.EaseOut,
                    delay: Math.min(index, 12) * 45 }))
              }, (book: Book): string => book.bookUrl)
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 14, bottom: 92 })
            .layoutWeight(1)
            .scrollBar(BarState.Auto)
          }
        }
      }
      .width('100%').height('100%')

      if (this.manageMode) {
        // 管理模式：批量操作条（替换导航 Dock）
        Row() {
          Text(`已选 ${this.selected.size} 本`)
            .fontSize(13).fontColor(this.p().sub)
          Blank()
          this.chipButton('全选', false, false, () => {
            const s = new Set<string>();
            for (const b of this.books) {
              s.add(b.bookUrl);
            }
            this.selected = s;
          })
          this.chipButton('批量移除', true, true, () => {
            this.removeSelected();
          })
        }
        .width('80%')
        .padding({ left: 16, right: 12, top: 10, bottom: 10 })
        .backgroundColor(this.p().glassFillStrong)
        .backdropBlur(Theme.BLUR_PANEL)
        .borderRadius(Theme.R_DOCK)
        .border({ width: 1, color: this.p().glassStroke })
        .shadow(Theme.glassShadowOf(this.p()))
        .margin({ bottom: 16 })
        .transition(TransitionEffect.OPACITY.animation({ duration: Theme.MS_FLOAT }))
      } else {
        // 底部圆角玻璃 Dock（常驻，当前页带示意灯）
        TabDockBar({ nightMode: this.nightMode, curUrl: 'pages/Index' })
      }
    }
    .width('100%').height('100%')
    .gesture(
      // 左右滑动切换 Dock 页（循环：右滑从书架绕到「我的」，仅捕获横向手势，纵向滚动不受影响）
      PanGesture({ direction: PanDirection.Horizontal, distance: 16 })
        .onActionEnd((event: GestureEvent) => {
          if (event.offsetX <= -48) {
            swipeToNextTab('pages/Index');
          } else if (event.offsetX >= 48) {
            swipeToPrevTab('pages/Index');
          }
        })
    )
  }
}
