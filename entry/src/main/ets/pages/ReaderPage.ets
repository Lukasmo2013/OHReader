/**
 * 阅读器 —— 液体玻璃悬浮 Dock + 翻页特效模式（无特效 / 覆盖 / 淡入）
 * 交互：点左 1/3 上一页、点右 1/3 下一页、点中间呼出玻璃菜单；横向滑动翻页
 */
import { router, promptAction, window, curves } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { translateText, langLabel } from '../common/Translator';
import { Book, BOOK_TYPE_WEB, BOOK_TYPE_PDF_IMG, isOfficeHtmlBook, IMG_PAGE_PREFIX } from '../model/Book';
import { BookChapter } from '../model/Book';
import { DbHelper } from '../common/DbHelper';
import { Settings, ReadSettings } from '../common/Settings';
import { Theme, UiPalette } from '../common/Theme';
import { Paginator, PageResult } from '../reader/Paginator';
import { loadChapterContent, getLastLoadError } from '../book/BookManager';
import { sanitizeForReading, reflowParagraphs } from '../reader/ContentCleaner';
import { downloadBookChapters } from '../source/SourceManager';
import { ReaderSettingsBar } from '../components/ReaderSettingsBar';
import { ReaderTocPanel } from '../components/ReaderTocPanel';

const DOMAIN = 0x0000;
const PAGE_PADDING_VP = 20;

interface ReaderRouterParams {
  bookUrl: string;
  startIndex?: string;
}


@Entry
@Component
struct ReaderPage {
  @State book: Book | undefined = undefined;
  @State chapters: BookChapter[] = [];
  @State chapterIndex: number = 0;
  @State pageIndex: number = 0;
  @State totalPages: number = 1;
  // 当前页与过渡中的新页（覆盖/淡入模式用双层）
  @State curText: string = '';
  @State nextText: string = '';
  @State curX: number = 0;
  @State nextX: number = 0;
  @State curO: number = 1;
  @State nextO: number = 1;
  @State loading: boolean = true;
  @State loadErr: string = '';
  @State menuVisible: boolean = false;
  @State tocVisible: boolean = false;
  @State settings: ReadSettings = Settings.getInstance().get();
  @State areaWidth: number = 360;
  @State areaHeight: number = 720;
  // v2.2.0 图片页（PDF）双指捏合缩放：1~4 倍，放大后单指平移；翻页/换章自动复位
  @State imgScale: number = 1;
  @State imgTx: number = 0;
  @State imgTy: number = 0;
  private pinchBaseScale: number = 1;
  private pinchBaseTx: number = 0;
  private pinchBaseTy: number = 0;
  private panBaseTx: number = 0;
  private panBaseTy: number = 0;
  @State downloading: boolean = false;
  @State dlDone: number = 0;
  @State dlTotal: number = 0;
  @State dlOk: number = 0;          // 成功缓存的章节数
  private dlCancelled: boolean = false;  // 退出阅读页时中断后台下载
  // 安全区（状态栏/导航条高度，vp）：全屏布局下正文避让用，随系统栏显隐动态变化
  @State safeTopVp: number = 0;
  @State safeBottomVp: number = 0;
  private win: window.Window | undefined = undefined;
  private wasFullScreen: boolean = true;
  private barAreaCb: ((opt: window.AvoidAreaOptions) => void) | undefined = undefined;
  private paginator: Paginator | undefined = undefined;
  private pages: PageResult | undefined = undefined;
  private pendingRestorePos: number = 0;
  private turning: boolean = false;
  // 长按选文：选择/复制/翻译
  private textController: TextController = new TextController();
  @State selStart: number = -1;
  @State selEnd: number = -1;
  // 选区激活中标记：为 true 时拒绝自定义点击/横滑，让给选区光标拖动与点空白取消选区
  @State selActive: boolean = false;
  @State transSheetVisible: boolean = false;
  @State transBusy: boolean = false;
  @State transSource: string = '';
  @State transResult: string = '';

  // 统一转场（v2.1.11）：push/pop 页淡入微缩放，与全站转场同一节奏
  pageTransition(): void {
    PageTransitionEnter({ duration: Theme.MS_PAGE, curve: Curve.EaseOut })
      .opacity(0)
      .scale({ x: 0.97, y: 0.97 });
    PageTransitionExit({ duration: Theme.MS_PAGE_OUT, curve: Curve.EaseIn })
      .opacity(0)
      .scale({ x: 0.98, y: 0.98 });
  }

  private p(): UiPalette {
    return Theme.palette(this.settings.nightMode);
  }

  /** 图片页判定：PDF 图片模式（type 12）且页内容为 img:// 占位 */
  private isImgPage(text: string): boolean {
    return this.book !== undefined && this.book.type === BOOK_TYPE_PDF_IMG &&
      text.length > 0 && text.startsWith(IMG_PAGE_PREFIX);
  }

  private imgSrcOf(text: string): string {
    return 'file://' + text.substring(IMG_PAGE_PREFIX.length);
  }

  async aboutToAppear(): Promise<void> {
    await this.setupWindow();
    const params = router.getParams() as ReaderRouterParams;
    const db = DbHelper.getInstance();
    await db.whenReady();
    if (params && params.bookUrl) {
      this.book = await db.getBook(params.bookUrl);
    }
    if (!this.book) {
      promptAction.showToast({ message: '书籍不存在' });
      router.back();
      return;
    }
    // v2.2.1 办公文档（docx/xlsx/pptx）：转发到 Web 渲染的 DocViewerPage（完整表格/图片排版）
    if (isOfficeHtmlBook(this.book.type)) {
      router.replaceUrl({ url: 'pages/DocViewerPage',
        params: { bookUrl: this.book.bookUrl } as ReaderRouterParams });
      return;
    }
    this.chapters = await db.getChapters(this.book.bookUrl);
    if (this.chapters.length === 0) {
      promptAction.showToast({ message: '暂无目录，请回到详情页刷新' });
      this.loading = false;
      return;
    }
    this.chapterIndex = Math.min(this.book.durChapterIndex, this.chapters.length - 1);
    this.pendingRestorePos = this.book.durChapterPos;
    // 从目录/详情页指定章节进入时覆盖进度
    if (params && params.startIndex) {
      const si = Number.parseInt(params.startIndex, 10);
      if (!Number.isNaN(si) && si >= 0 && si < this.chapters.length) {
        this.chapterIndex = si;
        this.pendingRestorePos = 0;
      }
    }
    this.paginator = new Paginator(
      this.getUIContext().getMeasureUtils(),
      (vp: number): number => this.getUIContext().vp2px(vp));
    await this.loadChapter(this.chapterIndex, this.pendingRestorePos);
    // 进入阅读即启动后台预下载（不等待、不阻塞当前章展示）
    this.startBackgroundDownload();
  }

  onPageHide(): void {
    this.saveProgress();
  }

  aboutToDisappear(): void {
    this.dlCancelled = true;   // 退出阅读页：中断后台下载（已下载章节保留缓存）
    this.restoreWindow();
  }

  /** 阅读页全屏沉浸：内容铺满全屏（含状态栏/导航条区域），系统栏底色与阅读底色一致 */
  private async setupWindow(): Promise<void> {
    try {
      const ctx = this.getUIContext().getHostContext();
      if (!ctx) {
        return;
      }
      const w = await window.getLastWindow(ctx);
      this.win = w;
      this.wasFullScreen = w.getWindowProperties().isLayoutFullScreen;
      if (!this.wasFullScreen) {
        await w.setWindowLayoutFullScreen(true);
      }
      this.updateSafeArea(w);
      this.barAreaCb = (opt: window.AvoidAreaOptions): void => {
        if (opt.type === window.AvoidAreaType.TYPE_SYSTEM) {
          this.safeTopVp = this.getUIContext().px2vp(opt.area.topRect.height);
          this.safeBottomVp = this.getUIContext().px2vp(opt.area.bottomRect.height);
          this.repaginate();
        }
      };
      w.on('avoidAreaChange', this.barAreaCb);
      await this.applyBarColors();
      await this.applyBarVisibility();
    } catch (e) {
      hilog.warn(DOMAIN, 'HarmonyReader', 'setupWindow failed: %{public}s', `${e}`);
    }
  }

  /** 退出阅读：恢复系统栏显隐与默认配色 */
  private restoreWindow(): void {
    const w = this.win;
    if (!w) {
      return;
    }
    this.win = undefined;
    try {
      if (this.barAreaCb) {
        w.off('avoidAreaChange', this.barAreaCb);
        this.barAreaCb = undefined;
      }
      w.setWindowSystemBarEnable(['status', 'navigation']);
      const props: window.SystemBarProperties = {
        statusBarColor: '#00000000',
        navigationBarColor: '#00000000'
      };
      w.setWindowSystemBarProperties(props);
      if (!this.wasFullScreen) {
        w.setWindowLayoutFullScreen(false);
      }
    } catch (e) {
      hilog.warn(DOMAIN, 'HarmonyReader', 'restoreWindow failed: %{public}s', `${e}`);
    }
  }

  private updateSafeArea(w: window.Window): void {
    try {
      const area = w.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      this.safeTopVp = this.getUIContext().px2vp(area.topRect.height);
      this.safeBottomVp = this.getUIContext().px2vp(area.bottomRect.height);
    } catch (e) {
      // 保持 0，正文占满全屏
    }
  }

  /** 状态栏/导航条背景色 = 阅读底色（夜间纯黑时整屏一致） */
  private async applyBarColors(): Promise<void> {
    const w = this.win;
    if (!w) {
      return;
    }
    try {
      // v2.3.2 系统栏色需 8 位 #AARRGGBB：7 位 #RRGGBB 会被拒→系统栏不变色
      let bg = this.settings.bgColor;
      if (bg.length === 7 && bg.startsWith('#')) {
        bg = '#FF' + bg.substring(1);
      }
      const props: window.SystemBarProperties = {
        statusBarColor: bg,
        navigationBarColor: bg,
        statusBarContentColor: this.settings.nightMode ? '#E6FFFFFF' : '#DE000000',
        navigationBarContentColor: this.settings.nightMode ? '#E6FFFFFF' : '#DE000000'
      };
      await w.setWindowSystemBarProperties(props);
      // v2.3.3 窗口背景色 = 阅读底色，底部安全区带与整屏一致
      await w.setWindowBackgroundColor(bg);
    } catch (e) {
      hilog.warn(DOMAIN, 'HarmonyReader', 'applyBarColors failed: %{public}s', `${e}`);
    }
  }

  /** dock 设置中的开关：状态栏/底部导航条是否显示 */
  private async applyBarVisibility(): Promise<void> {
    const w = this.win;
    if (!w) {
      return;
    }
    try {
      await w.setWindowSystemBarEnable(this.settings.systemBarVisible ? ['status', 'navigation'] : []);
      this.updateSafeArea(w);
    } catch (e) {
      hilog.warn(DOMAIN, 'HarmonyReader', 'applyBarVisibility failed: %{public}s', `${e}`);
    }
  }

  /** 长按选区菜单：复制选中文字到剪贴板 */
  private doCopySelection(): void {
    const t = this.curText.substring(Math.max(this.selStart, 0), Math.max(this.selEnd, 0));
    if (!t) {
      promptAction.showToast({ message: '未选中文字' });
      return;
    }
    try {
      const data = pasteboard.createPlainTextData(t);
      pasteboard.getSystemPasteboard().setData(data).then(() => {
        promptAction.showToast({ message: '已复制' });
      });
    } catch (e) {
      hilog.warn(DOMAIN, 'HarmonyReader', 'copy failed: %{public}s', `${e}`);
    }
    this.textController.closeSelectionMenu();
    this.selActive = false;
  }

  /** 长按选区菜单：翻译选中文字（开关与目标语言在「我的-翻译」配置） */
  private doTranslateSelection(): void {
    const t = this.curText.substring(Math.max(this.selStart, 0), Math.max(this.selEnd, 0));
    if (!t) {
      promptAction.showToast({ message: '未选中文字' });
      return;
    }
    if (!this.settings.translateEnabled) {
      promptAction.showToast({ message: '翻译已关闭，可在「我的-翻译」开启' });
      this.textController.closeSelectionMenu();
      return;
    }
    this.textController.closeSelectionMenu();
    this.selActive = false;
    const target = this.settings.translateTargetLang;
    this.transSource = t;
    this.transResult = '';
    this.transBusy = true;
    this.transSheetVisible = true;
    translateText(t, target).then((r: string): void => {
      this.transBusy = false;
      if (!r) {
        this.transResult = `选中内容与目标语言（${langLabel(target)}）相同，无需翻译`;
      } else {
        this.transResult = r;
      }
    }).catch((e: Error): void => {
      this.transBusy = false;
      this.transResult = `翻译失败：${e}`;
    });
  }

  /** 复制译文 */
  private doCopyTranslation(): void {
    if (!this.transResult) {
      return;
    }
    try {
      pasteboard.getSystemPasteboard().setData(pasteboard.createPlainTextData(this.transResult)).then(() => {
        promptAction.showToast({ message: '译文已复制' });
      });
    } catch (e) {
      hilog.warn(DOMAIN, 'HarmonyReader', 'copy translation failed: %{public}s', `${e}`);
    }
  }

  @Builder
  selMenuButton(label: string, color: string, cb: () => void) {
    Text(label)
      .fontSize(14).fontWeight(FontWeight.Medium).fontColor(color)
      .padding({ left: 16, right: 16, top: 10, bottom: 10 })
      .onClick(() => {
        cb();
      })
  }

  /** 长按选文后的玻璃菜单：复制 / 翻译 */
  @Builder
  selectionMenu() {
    Row() {
      this.selMenuButton('复制', this.p().accent, (): void => {
        this.doCopySelection();
      })
      Divider().vertical(true).height(18).color(this.p().glassStroke)
      this.selMenuButton('翻译', this.p().ok, (): void => {
        this.doTranslateSelection();
      })
    }
    .padding({ left: 6, right: 6 })
    .backgroundColor(this.p().glassFillStrong)
    .backdropBlur(Theme.BLUR_BAR)
    .borderRadius(14)
    .border({ width: 1, color: this.p().glassStroke })
    .shadow(Theme.glassShadowOf(this.p()))
  }

  /** 翻译结果半模态：原文 + 译文 */
  @Builder
  translateSheet() {
    Column() {
      if (this.transBusy) {
        Row() {
          LoadingProgress().width(22).height(22)
          Text('翻译中…').fontSize(14).fontColor(this.p().sub).margin({ left: 10 })
        }.margin({ top: 20 })
      } else {
        Column() {
          Text('原文').fontSize(12).fontColor(this.p().sub).width('100%')
          Text(this.transSource).fontSize(14).fontColor(this.p().title)
            .width('100%').margin({ top: 4 }).lineHeight(21)
            .maxLines(4).textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
        .padding({ left: 18, right: 18, top: 14, bottom: 14 })
        .backgroundColor(this.p().glassFill)
        .borderRadius(Theme.R_CARD)
        .border({ width: 1, color: this.p().glassStroke })

        Column() {
          Row() {
            Text(`译文（${langLabel(this.settings.translateTargetLang)}）`)
              .fontSize(12).fontColor(this.p().sub)
            Blank()
            Text('复制译文').fontSize(12).fontColor(this.p().accent)
              .onClick(() => {
                this.doCopyTranslation();
              })
          }.width('100%')
          Text(this.transResult).fontSize(15).fontColor(this.p().title)
            .width('100%').margin({ top: 6 }).lineHeight(23)
        }
        .width('100%')
        .padding({ left: 18, right: 18, top: 14, bottom: 14 })
        .margin({ top: 12 })
        .backgroundColor(this.p().cardFill)
        .borderRadius(Theme.R_CARD)
        .border({ width: 1, color: this.p().glassStroke })
      }
      Blank()
    }
    .width('100%').height('100%')
    .padding({ top: 8, bottom: 20 })
    .backgroundColor(this.p().sheetBg)
  }

  onBackPress(): boolean {
    if (this.transSheetVisible) {
      this.transSheetVisible = false;
      return true;
    }
    if (this.tocVisible) {
      this.tocVisible = false;
      return true;
    }
    if (this.menuVisible) {
      this.menuVisible = false;
      return true;
    }
    this.saveProgress();
    return false;
  }

  private saveProgress(): void {
    if (!this.book) {
      return;
    }
    this.book.durChapterIndex = this.chapterIndex;
    this.book.durChapterPos = this.pageIndex;
    if (this.chapters[this.chapterIndex]) {
      this.book.durChapterTitle = this.chapters[this.chapterIndex].title;
    }
    this.book.durChapterTime = Date.now();
    DbHelper.getInstance().upsertBook(this.book);
    hilog.info(DOMAIN, 'HarmonyReader', 'progress saved ch=%{public}d page=%{public}d',
      this.chapterIndex, this.pageIndex);
  }

  private paginate(content: string): PageResult {
    const paginator = this.paginator!;
    const s = this.settings;
    const result = paginator.paginate(content, {
      widthVp: this.areaWidth,
      heightVp: this.areaHeight,
      fontSize: s.fontSize,
      lineHeightRatio: s.lineHeight,
      paragraphGap: s.paragraphGap,
      letterSpacing: s.letterSpacing,
      indent: s.paragraphIndent,
      paddingVp: PAGE_PADDING_VP,
      topReserveVp: this.safeTopVp + 8,
      bottomReserveVp: this.safeBottomVp + 6
    });
    return result;
  }

  /** 图片页不分页：占位正文单独成页（每页图片即一章） */
  private imagePages(content: string): PageResult {
    const r = new PageResult();
    r.pages.push(content);
    r.charCounts.push(0);
    return r;
  }

  /** 章节加载一律瞬切（切章不做翻页动画） */
  private resetTurnState(text: string): void {
    this.turning = false;
    this.curText = text;
    this.nextText = '';
    this.curX = 0;
    this.nextX = 0;
    this.curO = 1;
    this.nextO = 1;
  }

  private async loadChapter(index: number, restorePos: number): Promise<void> {
    if (!this.book || index < 0 || index >= this.chapters.length) {
      return;
    }
    this.loading = true;
    const chapter = this.chapters[index];
    let content = '';
    if (chapter.isVolume) {
      content = chapter.title;
    } else {
      content = await loadChapterContent(this.book, chapter);
    }
    // 自适应排版：合并被硬换行截断的段落，段间统一空行（图片页占位跳过）
    const imgMode = content.startsWith(IMG_PAGE_PREFIX);
    if (content && this.settings.adaptiveLayout && !chapter.isVolume && !imgMode) {
      content = reflowParagraphs(content);
    }
    this.loadErr = content ? '' : getLastLoadError();
    this.pages = imgMode ? this.imagePages(content) : this.paginate(content);
    this.chapterIndex = index;
    this.totalPages = this.pages.pages.length;
    this.pageIndex = Math.min(Math.max(restorePos, 0), this.totalPages - 1);
    this.resetTurnState(this.pages.pages[this.pageIndex]);
    this.loading = false;
    if (this.book) {
      this.saveProgress();
    }
  }

  /** 设置变更后重新分页并尽量保持页位置 */
  private async repaginate(): Promise<void> {
    if (!this.book) {
      return;
    }
    const chapter = this.chapters[this.chapterIndex];
    if (!chapter) {
      return;
    }
    const cached = await DbHelper.getInstance().getChapterContent(this.book.bookUrl, chapter.index);
    if (cached && cached.startsWith(IMG_PAGE_PREFIX)) {
      // 图片页不受字号/排版设置影响，仅刷新当前页引用
      this.curText = cached;
      return;
    }
    let content = sanitizeForReading(cached ?? '');
    if (chapter.isVolume) {
      content = chapter.title;
    } else if (this.settings.adaptiveLayout) {
      content = reflowParagraphs(content);
    }
    if (!content) {
      await this.loadChapter(this.chapterIndex, this.pageIndex);
      return;
    }
    this.pages = this.paginate(content);
    this.totalPages = this.pages.pages.length;
    this.pageIndex = Math.min(this.pageIndex, this.totalPages - 1);
    this.curText = this.pages.pages[this.pageIndex];
  }

  /** v2.2.0：复位图片页缩放（翻页、换章、退出时调用），带轻微回弹动画 */
  private resetImgZoom(): void {
    if (this.imgScale === 1 && this.imgTx === 0 && this.imgTy === 0) {
      return;
    }
    this.getUIContext().animateTo({ duration: Theme.MS_SPRING, curve: Curve.EaseOut }, () => {
      this.imgScale = 1;
      this.imgTx = 0;
      this.imgTy = 0;
    });
  }

  /** 平移钳制：放大后图片边缘不得内缩到视口内（视口按 padding 内区域近似） */
  private clampImgTranslate(): void {
    const maxTx = Math.max(0, (this.areaWidth * (this.imgScale - 1)) / 2);
    const maxTy = Math.max(0, (this.areaHeight * (this.imgScale - 1)) / 2);
    if (this.imgTx > maxTx) {
      this.imgTx = maxTx;
    } else if (this.imgTx < -maxTx) {
      this.imgTx = -maxTx;
    }
    if (this.imgTy > maxTy) {
      this.imgTy = maxTy;
    } else if (this.imgTy < -maxTy) {
      this.imgTy = -maxTy;
    }
  }

  /**
   * 翻页核心：按 settings.pageTurnMode 分支
   *  - none  无特效：直接换页，零动画
   *  - cover 覆盖：旧页静止、新页从侧边推移覆盖
   *  - fade  淡入：旧页淡出、新页淡入
   */
  private turnTo(newIndex: number, forward: boolean): void {
    if (!this.pages) {
      return;
    }
    const newText = this.pages.pages[newIndex];
    const mode = this.settings.pageTurnMode;
    this.pageIndex = newIndex;
    if (mode === 'none' || this.turning) {
      this.curText = newText;
      return;
    }
    this.turning = true;
    if (mode === 'cover') {
      const dist = this.areaWidth;
      this.nextText = newText;
      this.nextX = forward ? dist : -dist;
      this.nextO = 1;
      this.getUIContext().animateTo({ duration: Theme.MS_TURN, curve: Curve.EaseOut, onFinish: () => {
        this.curText = newText;
        this.nextText = '';
        this.curX = 0;
        this.nextX = 0;
        this.curO = 1;
        this.nextO = 1;
        this.turning = false;
      } }, () => {
        this.curX = forward ? -dist * 0.32 : dist * 0.32;
        this.curO = 0.35;
        this.nextX = 0;
      });
    } else {
      // fade
      this.nextText = newText;
      this.nextX = 0;
      this.nextO = 0;
      this.getUIContext().animateTo({ duration: Theme.MS_TURN_FADE, curve: Curve.EaseInOut, onFinish: () => {
        this.curText = newText;
        this.nextText = '';
        this.curX = 0;
        this.nextX = 0;
        this.curO = 1;
        this.nextO = 1;
        this.turning = false;
      } }, () => {
        this.curO = 0;
        this.nextO = 1;
      });
    }
  }

  private nextPage(): void {
    this.resetImgZoom();
    if (this.pageIndex + 1 < this.totalPages) {
      this.turnTo(this.pageIndex + 1, true);
    } else if (this.chapterIndex + 1 < this.chapters.length) {
      this.loadChapter(this.chapterIndex + 1, 0);
    } else {
      promptAction.showToast({ message: '已经是最后一章' });
    }
  }

  private prevPage(): void {
    this.resetImgZoom();
    if (this.pageIndex > 0) {
      this.turnTo(this.pageIndex - 1, false);
    } else if (this.chapterIndex > 0) {
      // 回到上一章末页
      this.loadChapter(this.chapterIndex - 1, Number.MAX_SAFE_INTEGER);
    } else {
      promptAction.showToast({ message: '已经是第一页' });
    }
  }

  private jumpToChapter(index: number): void {
    this.tocVisible = false;
    this.resetImgZoom();
    this.loadChapter(index, 0);
  }

  /**
   * 后台自动下载全书正文（缓存到本地，离线可读）：进入阅读页即启动，
   * 不阻塞阅读（当前章由 loadChapter 单独获取）；退出阅读页自动中断。
   * 已在下载中则忽略重复调用（翻页时无需重启）。
   */
  private startBackgroundDownload(): void {
    if (!this.book || this.downloading) {
      return;
    }
    if (this.book.type !== BOOK_TYPE_WEB) {
      return;
    }
    const bookUrl = this.book.bookUrl;
    const origin = this.book.origin;
    const chapters = this.chapters;
    this.dlCancelled = false;
    this.downloading = true;
    this.dlDone = 0;
    this.dlTotal = chapters.length;
    DbHelper.getInstance().getBookSource(origin).then((src): void => {
      if (!src) {
        this.downloading = false;
        return;
      }
      downloadBookChapters(src, bookUrl, chapters,
        (done: number, total: number): void => {
          this.dlDone = done;
          this.dlTotal = total;
        }, (): boolean => this.dlCancelled).then((ok: number): void => {
        this.downloading = false;
        this.dlOk = ok;
        if (!this.dlCancelled) {
          if (ok > 0) {
            promptAction.showToast({ message: `全书下载完成 ${ok}/${chapters.length} 章，已可离线阅读` });
          }
          // 当前章此前为空（获取失败）时，展示刚下载到的内容
          if (!this.curText) {
            this.loadChapter(this.chapterIndex, this.pageIndex);
          }
        }
      });
    });
  }

  /** dock 下载按钮点击：下载中提示进度，否则立即启动后台下载 */
  private onDownloadButton(): void {
    if (!this.book) {
      return;
    }
    if (this.book.type !== BOOK_TYPE_WEB) {
      promptAction.showToast({ message: '本地书籍已缓存在本机，无需下载' });
      return;
    }
    if (this.downloading) {
      const pct = this.dlTotal > 0 ? Math.floor(this.dlDone * 100 / this.dlTotal) : 0;
      promptAction.showToast({ message: `正在后台下载 ${this.dlDone}/${this.dlTotal}（${pct}%），不影响阅读` });
      return;
    }
    this.startBackgroundDownload();
  }

  /** 下载按钮文案：进行中显示进度百分比+章数；完成显示已缓存；未开始显示「下载」 */
  private dlButtonLabel(): string {
    if (this.downloading) {
      const pct = this.dlTotal > 0 ? Math.floor(this.dlDone * 100 / this.dlTotal) : 0;
      return `下载 ${pct}% ${this.dlDone}/${this.dlTotal}`;
    }
    if (this.dlOk > 0) {
      return `已缓存 ${this.dlOk}/${this.dlTotal}`;
    }
    return '下载';
  }

  /** 图片页视图（PDF 图片模式）：整页图片居中展示，点击分区/横滑翻页同文本页
   * interactive=false 用于翻页过渡层：不吃手势、不参与命中测试
   * v2.1.15 修复：src 必须在本 Builder 体内直接引用 this.curText/this.nextText——
   * @Builder 值参数不随状态刷新（v2.1.11 同款坑），此前把 src 作参数传入，
   * 翻页后图片仍指向旧页、过渡层动画结束画面回退，表现为「不能翻页」 */
  @Builder
  imgPageView(interactive: boolean) {
    Image(this.imgSrcOf(interactive ? this.curText : this.nextText))
      .objectFit(ImageFit.Contain)
      .width('100%')
      .height('100%')
      .padding({ left: PAGE_PADDING_VP, right: PAGE_PADDING_VP,
        top: this.safeTopVp + 8, bottom: this.safeBottomVp + 6 })
      .draggable(false)
      .enableAnalyzer(false)
      .hitTestBehavior(interactive ? HitTestMode.Default : HitTestMode.None)
      // 同步阅读区尺寸（图片页无正文 Text 的 onAreaChange，点击分区边界依赖 areaWidth）
      .onAreaChange((oldValue: Area, newValue: Area) => {
        const w = Number(newValue.width);
        const h = Number(newValue.height);
        if (!Number.isNaN(w) && !Number.isNaN(h) && (w !== this.areaWidth || h !== this.areaHeight)) {
          this.areaWidth = w;
          this.areaHeight = h;
        }
      })
      // 翻页动画位移 + v2.2.0 捏合缩放平移叠加（@Builder 内直引 @State 可响应更新）
      .translate({ x: (interactive ? this.curX : this.nextX) + (interactive ? this.imgTx : 0),
        y: interactive ? this.imgTy : 0 })
      .scale(interactive ? { x: this.imgScale, y: this.imgScale } : { x: 1, y: 1 })
      .opacity(interactive ? this.curO : this.nextO)
      .gesture(
        GestureGroup(GestureMode.Exclusive,
          // v2.2.0 双指捏合缩放（1~4 倍）：松手不足 1.05 自动回弹归位
          PinchGesture({ fingers: 2 })
            .onActionStart(() => {
              this.pinchBaseScale = this.imgScale;
              this.pinchBaseTx = this.imgTx;
              this.pinchBaseTy = this.imgTy;
            })
            .onActionUpdate((event: GestureEvent) => {
              let s = this.pinchBaseScale * event.scale;
              if (s < 1) {
                s = 1;
              } else if (s > 4) {
                s = 4;
              }
              // 缩放同步收敛平移量，避免放大后图片飞出手外
              const ratio = this.pinchBaseScale > 0 ? s / this.pinchBaseScale : 1;
              this.imgScale = s;
              this.imgTx = this.pinchBaseTx * ratio;
              this.imgTy = this.pinchBaseTy * ratio;
              this.clampImgTranslate();
            })
            .onActionEnd(() => {
              if (this.imgScale < 1.05) {
                this.getUIContext().animateTo({ duration: Theme.MS_SPRING, curve: Curve.EaseOut }, () => {
                  this.imgScale = 1;
                  this.imgTx = 0;
                  this.imgTy = 0;
                });
              }
            }),
          TapGesture({ count: 1 })
            .onAction((event: GestureEvent) => {
              const finger = event.fingerList.length > 0 ? event.fingerList[0] : undefined;
              const px = finger ? finger.localX : this.areaWidth / 2;
              if (px >= this.areaWidth / 3 && px <= this.areaWidth * 2 / 3) {
                this.menuVisible = !this.menuVisible;
              } else if (this.menuVisible) {
                this.menuVisible = false;
              } else if (px < this.areaWidth / 3) {
                this.prevPage();
              } else {
                this.nextPage();
              }
            }),
          // 单指滑动：未放大时横滑翻页；放大后改为平移图片（钳制边界）
          PanGesture({ direction: PanDirection.All, distance: 12 })
            .onActionStart(() => {
              this.panBaseTx = this.imgTx;
              this.panBaseTy = this.imgTy;
            })
            .onActionUpdate((event: GestureEvent) => {
              if (this.imgScale > 1) {
                this.imgTx = this.panBaseTx + event.offsetX;
                this.imgTy = this.panBaseTy + event.offsetY;
                this.clampImgTranslate();
              }
            })
            .onActionEnd((event: GestureEvent) => {
              if (this.imgScale <= 1 && Math.abs(event.offsetX) >= 30) {
                if (event.offsetX < 0) {
                  this.nextPage();
                } else {
                  this.prevPage();
                }
              }
            })
        )
      )
  }

  @Builder
  glassDockButton(label: string, active: boolean, cb: () => void) {
    Text(label)
      .fontSize(14)
      .fontColor(active ? '#FFFFFF' : this.p().title)
      .padding({ left: 16, right: 16, top: 9, bottom: 9 })
      .backgroundColor(active ? this.p().accent : 'rgba(0,0,0,0.001)')
      .borderRadius(Theme.R_CHIP)
      .clickEffect({ level: ClickEffectLevel.LIGHT })
      .onClick(() => {
        cb();
      })
  }

  @Builder
  headerBar() {
    Row() {
      this.glassDockButton('← 返回', false, () => {
        this.saveProgress();
        router.back();
      })
      Blank()
      Text(this.book ? this.book.name : '')
        .fontSize(15).fontColor(this.p().title).fontWeight(FontWeight.Medium)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .constraintSize({ maxWidth: '44%' })
      Blank()
      Text(this.chapters[this.chapterIndex] ? this.chapters[this.chapterIndex].title : '')
        .fontSize(12).fontColor(this.p().sub).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .constraintSize({ maxWidth: '26%' })
    }
    .width('94%')
    .height(52)
    .padding({ left: 10, right: 14 })
    .backgroundColor(this.p().glassFillStrong)
    .backdropBlur(Theme.BLUR_DOCK)
    .borderRadius(Theme.R_DOCK)
    .border({ width: 1, color: this.p().glassStroke })
    .shadow(Theme.glassShadowOf(this.p()))
  }

  @Builder
  bottomBar() {
    Column() {
      Row() {
        this.glassDockButton('目录', false, () => {
          this.tocVisible = true;
        })
        this.glassDockButton(this.dlButtonLabel(), this.downloading, () => {
          this.onDownloadButton();
        })
        Blank()
        Text(`${this.chapterIndex + 1}/${this.chapters.length} 章 · ${this.pageIndex + 1}/${this.totalPages} 页`)
          .fontSize(12).fontColor(this.p().sub)
        Blank()
        this.glassDockButton(this.menuVisible ? '收起' : '设置', this.menuVisible, () => {
          this.menuVisible = !this.menuVisible;
        })
      }
      .width('92%')
      .height(50)
      .padding({ left: 8, right: 12 })
      .backgroundColor(this.p().glassFillStrong)
      .backdropBlur(Theme.BLUR_DOCK)
      .borderRadius(Theme.R_DOCK)
      .border({ width: 1, color: this.p().glassStroke })
      .shadow(Theme.glassShadowOf(this.p()))

      if (this.menuVisible) {
        Column() {
          ReaderSettingsBar({
            settings: $settings,
            nightMode: this.settings.nightMode,
            onSettingsChanged: (): void => {
              this.repaginate();
              this.applyBarColors();
              this.applyBarVisibility();
            }
          })
        }
        .width('92%')
        .margin({ top: 10 })
        .clip(true)
        .borderRadius(Theme.R_DOCK)
        .shadow(Theme.glassShadowOf(this.p()))
      }
    }
    .width('100%')
    .padding({ bottom: this.safeBottomVp + 14 })
    .alignItems(HorizontalAlign.Center)
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      // 正文区
      Column() {
        Stack() {
          // 当前页（覆盖/淡入时可位移、淡出）：长按选词→拖动光标自由选区→复制/翻译
          // （v2.1.10 修复：手势直接挂在正文 Text 上——此前独立手势层与选区手势竞争，
          // 要么抢走长按（在上层）要么被选区内置手势抢走 tap（在下层），
          // 自定义 Tap/Pan 与内置长按选词属不同手势族，互不冲突）
          if (this.isImgPage(this.curText)) {
            // v2.1.11 PDF 图片模式：扫描/图片版 PDF 逐页渲染的图片直接展示
            this.imgPageView(true)
          } else {
          Text(this.curText, { controller: this.textController })
            .fontSize(this.settings.fontSize)
            .fontColor(this.settings.textColor)
            .lineHeight(this.settings.fontSize * this.settings.lineHeight)
            .letterSpacing(this.settings.letterSpacing)
            .textAlign(TextAlign.Start)
            .width('100%')
            .height('100%')
            // 正文自上而下排列：Text 满高时内容默认垂直居中，显式顶对齐
            .align(Alignment.Top)
            .padding({ left: PAGE_PADDING_VP, right: PAGE_PADDING_VP,
              top: this.safeTopVp + 8, bottom: this.safeBottomVp + 6 })
            .translate({ x: this.curX })
            .opacity(this.curO)
            .copyOption(CopyOptions.InApp)
            .bindSelectionMenu(TextSpanType.TEXT, (): void => {
              this.selectionMenu();
            }, TextResponseType.LONG_PRESS)
            .onTextSelectionChange((start: number, end: number): void => {
              this.selStart = start;
              this.selEnd = end;
              // 有选区：光标可自由拖动扩选，手势层让位；清空选区：恢复翻页手势
              this.selActive = start >= 0 && end > start;
            })
            // （v2.1.12 修复：自定义 Tap/Pan 不再挂在可选词 Text 上——copyOption+选词
            // 内置手势会抢占同组件的自定义 tap，导致中间点击呼不出 dock；
            // 改由上层透明手势层处理点击分区/横滑）
            .onAreaChange((oldValue: Area, newValue: Area) => {
              const w = Number(newValue.width);
              const h = Number(newValue.height);
              if (!Number.isNaN(w) && !Number.isNaN(h) && (w !== this.areaWidth || h !== this.areaHeight)) {
                this.areaWidth = w;
                this.areaHeight = h;
                this.repaginate();
              }
            })

          // 透明手势层（文本页）：HitTestMode.Transparent 只放行命中，
          // 长按选词/光标拖动仍归 Text；点击分区呼 dock、横滑翻页由本层处理
          // v2.2.10 挂近乎透明背景确保参与命中测试（旧 .doc/.ppt 入库为 TXT 走本页，
          // 无背景层在部分场景命中不稳定 → 点中间无 dock）
          Column()
            .width('100%').height('100%')
            .backgroundColor('rgba(0,0,0,0.001)')
            .hitTestBehavior(HitTestMode.Transparent)
            .gesture(
              GestureGroup(GestureMode.Exclusive,
                TapGesture({ count: 1 })
                  .onAction((event: GestureEvent) => {
                    if (this.selActive) {
                      // 选区激活中：点击交给系统取消选区，不做翻页/切 dock
                      return;
                    }
                    const finger = event.fingerList.length > 0 ? event.fingerList[0] : undefined;
                    const x = finger ? finger.localX : this.areaWidth / 2;
                    if (x >= this.areaWidth / 3 && x <= this.areaWidth * 2 / 3) {
                      // 中间区：呼出/收起 dock
                      this.menuVisible = !this.menuVisible;
                    } else if (this.menuVisible) {
                      // 菜单展开时左右点击先收起，避免误翻页
                      this.menuVisible = false;
                    } else if (x < this.areaWidth / 3) {
                      this.prevPage();
                    } else {
                      this.nextPage();
                    }
                  }),
                PanGesture({ direction: PanDirection.Horizontal, distance: 30 })
                  .onActionEnd((event: GestureEvent) => {
                    if (this.selActive) {
                      return;
                    }
                    if (event.offsetX < 0) {
                      this.nextPage();
                    } else {
                      this.prevPage();
                    }
                  })
              )
            )
          }

          // 过渡中的新页
          if (this.nextText) {
            if (this.isImgPage(this.nextText)) {
              this.imgPageView(false)
            } else {
            Text(this.nextText)
              .fontSize(this.settings.fontSize)
              .fontColor(this.settings.textColor)
              .lineHeight(this.settings.fontSize * this.settings.lineHeight)
              .letterSpacing(this.settings.letterSpacing)
              .textAlign(TextAlign.Start)
              .width('100%')
              .height('100%')
              .align(Alignment.Top)
              .padding({ left: PAGE_PADDING_VP, right: PAGE_PADDING_VP,
                top: this.safeTopVp + 8, bottom: this.safeBottomVp + 6 })
              .translate({ x: this.nextX })
              .opacity(this.nextO)
              .hitTestBehavior(HitTestMode.None)
            }
          }

          if (this.loading) {
            Column() {
              LoadingProgress().width(48).height(48)
              Text('加载本章…')
                .fontSize(13).fontColor(this.p().sub)
            }
            .backgroundColor(this.p().glassFillStrong)
            .backdropBlur(Theme.BLUR_FLOAT)
            .constraintSize({ minWidth: 150, minHeight: 110 })
            .padding(14)
            .borderRadius(Theme.R_CARD)
            .border({ width: 1, color: this.p().glassStroke })
            .shadow(Theme.glassShadowOf(this.p()))
          }

          // 正文为空（自动下载失败）：提示 + 手动重试
          if (!this.loading && !this.curText && !this.nextText) {
            Column() {
              Text('本章内容获取失败').fontSize(15).fontColor(this.p().title)
              if (this.loadErr) {
                Text(this.loadErr)
                  .fontSize(11).fontColor(this.p().sub).margin({ top: 6 })
                  .maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis })
                  .constraintSize({ maxWidth: 280 })
              }
              Text('点击「重试」重新获取，或稍后翻页自动再试')
                .fontSize(12).fontColor(this.p().sub).margin({ top: 6 })
              Text('重试')
                .fontSize(14).fontColor('#FFFFFF')
                .padding({ left: 22, right: 22, top: 9, bottom: 9 })
                .backgroundColor(this.p().accent)
                .borderRadius(Theme.R_CHIP)
                .margin({ top: 12 })
                .onClick(() => {
                  this.loadChapter(this.chapterIndex, this.pageIndex);
                })
            }
            .backgroundColor(this.p().glassFillStrong)
            .backdropBlur(Theme.BLUR_FLOAT)
            .padding(20)
            .borderRadius(Theme.R_CARD)
            .border({ width: 1, color: this.p().glassStroke })
            .shadow(Theme.glassShadowOf(this.p()))
          }

        }
        .width('100%')
        .layoutWeight(1)
      }
      .width('100%').height('100%')
      .backgroundColor(this.settings.bgColor)

      // 顶部玻璃 Dock
      if (this.menuVisible) {
        Column() {
          this.headerBar()
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center)
        .padding({ top: this.safeTopVp + 10 })
        .position({ x: 0, y: 0 })
        .transition(TransitionEffect.OPACITY.animation({ duration: Theme.MS_FLOAT }))
      }

      // 底部玻璃 Dock（自动隐藏，点击正文中间呼出；含设置展开）
      if (this.menuVisible) {
        Column() {
          this.bottomBar()
        }
        .width('100%')
        .position({ x: 0, y: '100%' })
        .markAnchor({ x: 0, y: '100%' })
        // v2.2.0：dock 菜单改弹簧曲线，与全站弹性元素同一手感
        .transition(TransitionEffect.OPACITY
          .combine(TransitionEffect.move(TransitionEdge.BOTTOM))
          .animation({ duration: Theme.MS_SPRING, curve: curves.springMotion(0.35, 0.8) }))
      }

      // 目录玻璃抽屉
      if (this.tocVisible) {
        Stack({ alignContent: Alignment.Start }) {
          Column()
            .width('100%').height('100%')
            .backgroundColor('rgba(0,0,0,0.4)')
            .backdropBlur(Theme.BLUR_SCRIM)
            .onClick(() => {
              this.tocVisible = false;
            })
            .transition(TransitionEffect.OPACITY.animation({ duration: Theme.MS_FLOAT }))
          ReaderTocPanel({
            chapters: this.chapters,
            currentIndex: this.chapterIndex,
            nightMode: this.settings.nightMode,
            onPick: (index: number): void => {
              this.jumpToChapter(index);
            }
          })
        }
        .width('100%').height('100%')
      }
    }
    .width('100%')
    .height('100%')
    .bindSheet($$this.transSheetVisible, this.translateSheet(), {
      height: 420,
      preferType: SheetType.BOTTOM,
      backgroundColor: this.p().sheetBg,
      title: { title: '翻译' }
    })
  }
}
