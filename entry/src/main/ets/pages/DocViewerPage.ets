/**
 * 办公文档阅读器（v2.2.5）—— 三阶渲染链 + 结构化原生兜底
 * v2.2.4：三阶链（file:// → loadData → 原生纯文本），每级 JS 探针校验渲染。
 * v2.2.5 两项升级：
 *   ① 探针防误判：onPageEnd 可能在 DOM 就绪前触发 → 探针为空时 800ms 重探
 *     （最多 3 次）再降级，避免 Web 其实能渲染却被切走；
 *   ② 原生兜底升级为「结构化渲染」：用 HtmlNode 解析章节 HTML，
 *     表格 → 原生网格表格（横向滚动、首行表头）、Word → 标题/段落/表格/图片块。
 * v2.2.6 两项修复：
 *   ③ 菜单呼出手势改 TapGesture + fingerList.localX（onClick 的 windowX 与
 *     viewWidthVp 单位不一致，中间区判定永远失败 → 「点中间菜单不出现」；
 *     ReaderPage 同款实现已验证可用）；
 *   ④ 旧书自愈：v2.2.4 及以前的切章缺陷把「文档主标题」单独成章（打开只见
 *     标题、正文在下一节）——已导入旧书无法重建，打开时检测「纯标题章」
 *     自动并入后续章节正文（写 *_m.html 渲染，不改数据库章节表）。
 */
import { router, window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { Book, BookChapter, HTML_PAGE_PREFIX, BOOK_TYPE_DOCX } from '../model/Book';
import { DbHelper } from '../common/DbHelper';
import { Settings } from '../common/Settings';
import { Theme, UiPalette } from '../common/Theme';
import { webview } from '@kit.ArkWeb';
import { common } from '@kit.AbilityKit';
import { HtmlNode, parseHtml, nodeText, findAllByTag } from '../analyze/HtmlNode';
import { docxViewerCss } from '../book/DocumentImport';
import { ReaderTocPanel } from '../components/ReaderTocPanel';

const DOMAIN = 0x0000;

interface DocRouterParams {
  bookUrl: string;
}

/** 渲染阶段（*_wait = 等待 onPageEnd；*_probe = onPageEnd 后探针校验） */
const STAGE_NONE = 'none';
const STAGE_FILE_WAIT = 'file_wait';
const STAGE_FILE_PROBE = 'file_probe';
const STAGE_DATA_WAIT = 'data_wait';
const STAGE_DATA_PROBE = 'data_probe';
const STAGE_DONE = 'done';
const STAGE_NATIVE = 'native';

/** v2.2.9 空白压缩注入样式：真空段直接隐藏 + 段距/标题距收紧 */
const DOC_COMPACT_CSS =
  'p:empty,div:empty{display:none}' +
  'p{margin:.34em 0!important}' +
  'h1,h2,h3,h4{margin:.75em 0 .35em!important}';

/** v2.2.9 连续文档合并：章节正文少于该字符数视为碎片章，向后合并 */
const MERGE_MIN_CHARS = 800;

/** v2.3.0 阅读个性化（与 ReaderPage 同套设置，Settings 持久化共享） */
const DOC_BG_PRESETS: string[] = ['#F7F4EF', '#FFFFFF', '#E8E2CE', '#E2EFE2', '#000000'];
const DOC_BG_TEXTS: string[] = ['#3B3B3B', '#1C1C1E', '#3A3423', '#26332A', '#C9CDD4'];
const LINE_HEIGHTS: number[] = [1.3, 1.6, 1.9, 2.2];
const LINE_HEIGHT_LABELS: string[] = ['紧凑', '标准', '宽松', '疏朗'];
const TURN_MODES: string[] = ['none', 'cover', 'fade'];
const TURN_MODE_LABELS: string[] = ['无', '覆盖', '淡入'];

/** 读取沙箱 HTML 文件全文（utf-8） */
function readHtmlFile(path: string): string {
  const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
  try {
    const stat = fs.statSync(file.fd);
    const buffer = new ArrayBuffer(stat.size);
    fs.readSync(file.fd, buffer);
    return new util.TextDecoder('utf-8', { ignoreBOM: true }).decodeToString(new Uint8Array(buffer));
  } finally {
    fs.closeSync(file);
  }
}

/** 章节 HTML → 纯文本（原生兜底渲染用）：块级标签转换行，其余剥除 */
function plainTextFromHtml(html: string): string {
  let s = html;
  s = s.replace(/<script[\s\S]*?<\/script>/gi, '');
  s = s.replace(/<style[\s\S]*?<\/style>/gi, '');
  s = s.replace(/<\/(p|div|tr|h[1-6]|li|table|body)>/gi, '\n');
  s = s.replace(/<\/(td|th)>/gi, '  ');
  s = s.replace(/<br\s*\/?>/gi, '\n');
  s = s.replace(/<[^>]+>/g, '');
  s = s.replace(/&nbsp;/g, ' ');
  s = s.replace(/&lt;/g, '<');
  s = s.replace(/&gt;/g, '>');
  s = s.replace(/&quot;/g, '"');
  s = s.replace(/&#39;/g, '\'');
  s = s.replace(/&#x([0-9a-fA-F]+);/g, (m: string, p1: string): string => {
    return String.fromCharCode(parseInt(p1, 16));
  });
  s = s.replace(/&#(\d+);/g, (m: string, p1: string): string => {
    return String.fromCharCode(parseInt(p1, 10));
  });
  s = s.replace(/&amp;/g, '&');
  s = s.replace(/\n{3,}/g, '\n\n');
  return s.trim();
}

// ————————————————— v2.2.5 结构化原生兜底渲染 —————————————————

/** 原生兜底块：heading 标题 / para 段落 / table 表格网格 / image 图片 */
interface NativeBlock {
  kind: string;          // 'heading' | 'para' | 'table' | 'image'
  level: number;         // heading 级别 1-6
  text: string;          // heading/para 文本
  rows: string[][];      // table 行×列网格
  src: string;           // image src（data URI 或 file://）
}

function newBlock(kind: string): NativeBlock {
  const b: NativeBlock = { kind: kind, level: 0, text: '', rows: [], src: '' };
  return b;
}

const HEADING_TAGS = new Set(['h1', 'h2', 'h3', 'h4', 'h5', 'h6']);

/** 收集节点内所有 img 的 src（含嵌套） */
function collectImgSrcs(node: HtmlNode, out: string[]): void {
  const imgs: HtmlNode[] = [];
  findAllByTag(node, 'img', imgs);
  for (const im of imgs) {
    const s = im.attr('src');
    if (s) {
      out.push(s);
    }
  }
}

/** table 节点 → 行×列文本网格（th/td 全收，跳过嵌套表） */
function tableNodeToGrid(tbl: HtmlNode): string[][] {
  const trs: HtmlNode[] = [];
  findAllByTag(tbl, 'tr', trs);
  const rows: string[][] = [];
  for (const tr of trs) {
    // 过滤属于嵌套表格的行：祖先里再有 table 即为子表
    let nested = false;
    let anc = tr.parent;
    while (anc) {
      if (anc.tag === 'table' && anc !== tbl) {
        nested = true;
        break;
      }
      anc = anc.parent;
    }
    if (nested) {
      continue;
    }
    const cells: string[] = [];
    for (const tc of tr.children) {
      if (tc.isText) {
        continue;
      }
      if (tc.tag === 'td' || tc.tag === 'th') {
        cells.push(nodeText(tc).replace(/\s+/g, ' ').trim());
      }
    }
    if (cells.length > 0) {
      rows.push(cells);
    }
  }
  return rows;
}

/** 章节 HTML → 结构化块序列（原生兜底渲染；解析失败返回空数组走纯文本） */
function extractNativeBlocks(html: string): NativeBlock[] {
  let root: HtmlNode;
  try {
    root = parseHtml(html);
  } catch (e) {
    return [];
  }
  const bodies: HtmlNode[] = [];
  findAllByTag(root, 'body', bodies);
  const scope = bodies.length > 0 ? bodies[0] : root;
  const blocks: NativeBlock[] = [];
  const walk = (n: HtmlNode, depth: number): void => {
    for (const ch of n.children) {
      if (ch.isText) {
        // v2.2.8：不可见文本（纯空白/nbsp）不产生段落块——压缩空行留白
        const t = ch.text.replace(/[\s\u00a0]+/g, ' ').trim();
        if (t) {
          const b = newBlock('para');
          b.text = t;
          blocks.push(b);
        }
        continue;
      }
      if (HEADING_TAGS.has(ch.tag)) {
        const t = nodeText(ch).replace(/[\s\u00a0]+/g, ' ').trim();
        if (t) {
          const b = newBlock('heading');
          b.level = Number.parseInt(ch.tag.substring(1), 10);
          b.text = t;
          blocks.push(b);
        }
      } else if (ch.tag === 'table') {
        const grid = tableNodeToGrid(ch);
        if (grid.length > 0) {
          const b = newBlock('table');
          b.rows = grid;
          blocks.push(b);
        }
      } else if (ch.tag === 'img') {
        const s = ch.attr('src');
        if (s) {
          const b = newBlock('image');
          b.src = s;
          blocks.push(b);
        }
      } else if (ch.tag === 'p' || ch.tag === 'li' || ch.tag === 'div' ||
        ch.tag === 'section' || ch.tag === 'blockquote' || ch.tag === 'center' ||
        ch.tag === 'figure') {
        // 段落类：文本合成一个 para，内部 img 拆成 image 块
        const t = nodeText(ch).replace(/\s+/g, ' ').trim();
        const imgs: string[] = [];
        collectImgSrcs(ch, imgs);
        const innerTables: HtmlNode[] = [];
        findAllByTag(ch, 'table', innerTables);
        if (innerTables.length > 0 && depth < 8) {
          walk(ch, depth + 1);
          continue;
        }
        if (t) {
          const b = newBlock('para');
          b.text = t;
          blocks.push(b);
        }
        for (const s of imgs) {
          const b = newBlock('image');
          b.src = s;
          blocks.push(b);
        }
      } else if (depth < 8) {
        // 其他容器（span/br 已并入文本；未知包裹层）继续下钻
        walk(ch, depth + 1);
      }
    }
  };
  walk(scope, 0);
  return blocks;
}

@Entry
@Component
struct DocViewerPage {
  @State book: Book | undefined = undefined;
  @State chapters: BookChapter[] = [];
  @State chapterIndex: number = 0;
  @State nightMode: boolean = Settings.getInstance().get().nightMode;
  @State loading: boolean = true;
  @State errMsg: string = '';
  @State zoomPct: number = 100;
  @State menuVisible: boolean = true;
  // v2.3.0 阅读个性化：底色/行距/翻页特效（与 TXT 阅读器共用 Settings，进入即恢复）
  @State bgColor: string = Settings.getInstance().get().bgColor;
  @State lineHeight: number = Settings.getInstance().get().lineHeight;
  @State turnMode: string = Settings.getInstance().get().pageTurnMode;
  // v2.3.0 目录抽屉（与 TXT 阅读器同款 ReaderTocPanel）
  @State tocVisible: boolean = false;
  // 翻页特效动画状态（章节切换时驱动内容层位移/透明度）
  @State contentX: number = 0;
  @State contentO: number = 1;
  private turnLeaving: boolean = false;
  @State viewWidthVp: number = 0;
  // v2.2.4 原生兜底渲染（Web 两级通道都渲染不出内容时启用）
  @State nativeMode: boolean = false;
  @State nativeText: string = '';
  // v2.2.5 结构化兜底（表格/标题/段落/图片块）；为空时退回 nativeText 纯文本
  @State nativeBlocks: NativeBlock[] = [];
  // 安全区
  @State safeTopVp: number = 0;
  @State safeBottomVp: number = 0;
  private win: window.Window | undefined = undefined;
  private wasFullScreen: boolean = false;
  private barAreaCb: ((opt: window.AvoidAreaOptions) => void) | undefined = undefined;
  private webCtrl: webview.WebviewController = new webview.WebviewController();
  private webReady: boolean = false;
  // controller 挂载前不得调用 loadData/loadUrl（必抛 not-attached），
  // attach 前排队的加载意图记入 pendingLoad
  private webAttached: boolean = false;
  private pendingLoad: boolean = false;
  // 渲染链状态
  private stage: string = STAGE_NONE;
  private chapterHtml: string = '';
  private chapterPath: string = '';
  private watchdogId: number = -1;
  // v2.2.5 探针重试：onPageEnd 可能早于 DOM 就绪，空结果先重探再降级
  private probeTries: number = 0;
  private probeRetryId: number = -1;
  // v2.2.7 原生兜底捏合缩放：手势起点时记录基准 zoomPct，onActionUpdate 按 event.scale 换算
  private pinchBaseZoom: number = 100;
  // v2.2.8 菜单呼出改 onTouch：Web 组件吞掉 TapGesture 导致点中间无响应。
  // 记录按下点，抬起时按位移+时长判定 tap；透明层与原生 Scroll 双通道，去重防抖
  private touchDownX: number = -1;
  private touchDownY: number = -1;
  private touchDownTime: number = 0;
  private lastTapHandledTime: number = 0;

  // 按下：仅单指时记录（多指捏合不应触发菜单）
  private menuTouchDown(event: TouchEvent): void {
    if (event.touches.length === 1 && event.type === TouchType.Down) {
      this.touchDownX = event.touches[0].x;
      this.touchDownY = event.touches[0].y;
      this.touchDownTime = Date.now();
    } else {
      this.touchDownX = -1;
    }
  }

  // 抬起：位移 < 18vp 且 < 500ms 判定 tap；三分区（左/右翻页预留，中=菜单）
  private menuTouchUp(event: TouchEvent): void {
    if (event.type !== TouchType.Up || this.touchDownX < 0 || this.touchDownTime <= 0) {
      return;
    }
    const finger = event.changedTouches.length > 0 ? event.changedTouches[0] : undefined;
    if (!finger) {
      return;
    }
    const dx = finger.x - this.touchDownX;
    const dy = finger.y - this.touchDownY;
    const dt = Date.now() - this.touchDownTime;
    const now = Date.now();
    this.touchDownX = -1;
    this.touchDownTime = 0;
    if (dt > 500 || dx * dx + dy * dy > 18 * 18) {
      return;
    }
    // 双通道（透明层 + 原生 Scroll）同一次点击只处理一次
    if (now - this.lastTapHandledTime < 400) {
      return;
    }
    this.lastTapHandledTime = now;
    const x = finger.x;
    if (x > this.viewWidthVp) {
      this.viewWidthVp = x; // onAreaChange 未就绪时兜底校准屏幕宽
    }
    const w = this.viewWidthVp;
    if (w <= 0) {
      this.menuVisible = !this.menuVisible;
    } else if (x >= w / 3 && x <= w * 2 / 3) {
      this.menuVisible = !this.menuVisible;
    } else if (this.menuVisible) {
      this.menuVisible = false;
    }
  }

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
    await this.setupWindow();
    const params = router.getParams() as DocRouterParams;
    const db = DbHelper.getInstance();
    await db.whenReady();
    if (params && params.bookUrl) {
      this.book = await db.getBook(params.bookUrl);
    }
    if (!this.book) {
      this.errMsg = '书籍不存在';
      return;
    }
    this.chapters = await db.getChapters(this.book.bookUrl);
    if (this.chapters.length === 0) {
      this.errMsg = '章节缺失，请重新导入该文档';
      this.loading = false;
      return;
    }
    this.chapterIndex = Math.min(Math.max(0, this.book.durChapterIndex), this.chapters.length - 1);
    // 排队加载：未 attach 时记 pendingLoad，onControllerAttached 后自动执行
    this.loadChapter();
  }

  onPageHide(): void {
    this.saveProgress();
  }

  aboutToDisappear(): void {
    this.saveProgress();
    this.restoreWindow();
    this.clearWatchdog();
    if (this.probeRetryId >= 0) {
      clearTimeout(this.probeRetryId);
      this.probeRetryId = -1;
    }
  }

  /** 全屏沉浸 + 安全区避让（玻璃栏悬浮在状态栏下方） */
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
      const applyAvoid = (): void => {
        const top = w.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM).topRect;
        const nav = w.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR).bottomRect;
        this.safeTopVp = this.getUIContext().px2vp(top.height);
        this.safeBottomVp = this.getUIContext().px2vp(nav.height);
      };
      applyAvoid();
      this.barAreaCb = (): void => applyAvoid();
      w.on('avoidAreaChange', this.barAreaCb);
      // v2.3.2 系统栏（状态栏/导航条）底色 = 阅读底色，夜间整屏一致
      this.applyDocBarColors();
    } catch (e) {
      hilog.warn(DOMAIN, 'HarmonyReader', 'DocViewer setupWindow: %{public}s', `${e}`);
    }
  }

  /** v2.3.2 系统栏底色跟随阅读底色/夜间模式；#RRGGBB 补 FF alpha（6 位会被拒） */
  private applyDocBarColors(): void {
    const w = this.win;
    if (!w) {
      return;
    }
    try {
      let bg = this.bgColor;
      if (bg.length === 7 && bg.startsWith('#')) {
        bg = '#FF' + bg.substring(1);
      }
      // 图标对比色：底色相对亮度低于阈值 → 浅色图标
      let lum = 0;
      if (bg.length === 9) {
        const r = parseInt(bg.substring(3, 5), 16);
        const g = parseInt(bg.substring(5, 7), 16);
        const b = parseInt(bg.substring(7, 9), 16);
        lum = (r * 299 + g * 587 + b * 114) / 1000;
      }
      const iconColor = lum < 128 ? '#E6FFFFFF' : '#DE000000';
      const props: window.SystemBarProperties = {
        statusBarColor: bg,
        navigationBarColor: bg,
        statusBarContentColor: iconColor,
        navigationBarContentColor: iconColor
      };
      w.setWindowSystemBarProperties(props);
      // v2.3.3 窗口背景色 = 阅读底色，底部安全区带与整屏一致
      w.setWindowBackgroundColor(bg);
    } catch (e) {
      hilog.warn(DOMAIN, 'HarmonyReader', 'DocViewer bar colors: %{public}s', `${e}`);
    }
  }

  private restoreWindow(): void {
    try {
      const w = this.win;
      if (!w) {
        return;
      }
      if (this.barAreaCb) {
        w.off('avoidAreaChange', this.barAreaCb);
        this.barAreaCb = undefined;
      }
      // v2.3.2 交还给上一页的主题（Index/搜索页 onPageShow 会再按夜间重设）
      w.setWindowSystemBarProperties({
        statusBarColor: '#00000000',
        navigationBarColor: '#00000000'
      });
      if (!this.wasFullScreen) {
        w.setWindowLayoutFullScreen(false);
      }
    } catch (e) {
      hilog.warn(DOMAIN, 'HarmonyReader', 'DocViewer restoreWindow: %{public}s', `${e}`);
    }
  }

  private saveProgress(): void {
    if (!this.book) {
      return;
    }
    this.book.durChapterIndex = this.chapterIndex;
    this.book.durChapterPos = 0;
    if (this.chapters[this.chapterIndex]) {
      this.book.durChapterTitle = this.chapters[this.chapterIndex].title;
    }
    this.book.durChapterTime = Date.now();
    DbHelper.getInstance().upsertBook(this.book);
  }

  private chapPath(i: number): string {
    const url = this.chapters[i] ? this.chapters[i].url : '';
    if (url.startsWith(HTML_PAGE_PREFIX)) {
      return url.substring(HTML_PAGE_PREFIX.length);
    }
    return '';
  }

  // ————————————————— 三阶渲染链 —————————————————

  /** 章节 HTML 是否含正文块（段落/表格/图片）——只有标题则返回 false */
  private chapterHasBody(html: string): boolean {
    try {
      const blocks = extractNativeBlocks(html);
      for (const b of blocks) {
        if (b.kind !== 'heading') {
          return true;
        }
      }
      return false;
    } catch (e) {
      // 解析失败时宽松处理：能剥出正文文本即算有正文
      return plainTextFromHtml(html).length > 0;
    }
  }

  /** 提取完整 HTML 文档的 <body>…</body> 内部片段（无标签包裹时返回原文） */
  private bodyOf(html: string): string {
    const m = /<body[^>]*>([\s\S]*?)<\/body>/i.exec(html);
    return m ? m[1] : html;
  }

  /**
   * v2.2.6 旧书自愈 + v2.2.9 连续文档合并（仅 Word/Excel；PPT 一页一卡片不合并）：
   *   ① 纯标题章（旧书切章缺陷）→ 顺序并入后续章节正文；
   *   ② 短章（正文 < MERGE_MIN_CHARS 字符）→ 向后合并相邻章节，直到累计
   *     正文达到 MERGE_MIN_CHARS 或无后续章——碎片化的「连续文档」在
   *     显示层拼成连贯长章。写到 *_m.html 渲染，不改动数据库章节表。
   * 返回并入后的渲染文件路径（无需要并入时返回原 path）。
   */
  private healMergeChapters(path: string, idx: number, html: string): string {
    // 仅 Word：PPT 一章一页卡片不可拼；Excel 一章一工作表，合并反而混乱
    if (!this.book || this.book.type !== BOOK_TYPE_DOCX) {
      return path;
    }
    const selfBody = this.bodyOf(html);
    const needMerge = !this.chapterHasBody(html) ||
      plainTextFromHtml(selfBody).length < MERGE_MIN_CHARS;
    if (!needMerge) {
      return path;
    }
    let mergedBody = selfBody;
    let mergedChars = plainTextFromHtml(selfBody).length;
    let merged = false;
    for (let j = idx + 1; j < this.chapters.length; j++) {
      const p2 = this.chapPath(j);
      if (!p2 || !fs.accessSync(p2)) {
        break;
      }
      let h2 = '';
      try {
        h2 = readHtmlFile(p2);
      } catch (e) {
        break;
      }
      if (!h2.trim()) {
        break;
      }
      const b2 = this.bodyOf(h2);
      mergedBody += '\n' + b2;
      mergedChars += plainTextFromHtml(b2).length;
      merged = true;
      // 累计到基本篇幅即停（后续章节正常独立成节）；并入纯标题章时至少
      // 要带进一个有正文的章
      if (mergedChars >= MERGE_MIN_CHARS && this.chapterHasBody(b2)) {
        break;
      }
      if (mergedBody.length > 1500000) {
        break; // 安全上限：超大文档不无限合并
      }
    }
    if (merged) {
      const mergedPath = path.replace(/\.html$/, '_m.html');
      const fullHtml = '<!DOCTYPE html><html><head><meta charset="utf-8">' +
        '<meta name="viewport" content="width=device-width,initial-scale=1.0">' +
        '<style>' + docxViewerCss() + '</style></head><body>' + mergedBody + '</body></html>';
      try {
        const f = fs.openSync(mergedPath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
        try {
          fs.writeSync(f.fd, fullHtml);
        } finally {
          fs.closeSync(f);
        }
        hilog.info(DOMAIN, 'HarmonyReader', 'doc merge chap %{public}d -> %{public}s (%{public}d chars)',
          idx, mergedPath, mergedChars);
        return mergedPath;
      } catch (e) {
        hilog.warn(DOMAIN, 'HarmonyReader', 'doc merge write: %{public}s', `${e}`);
      }
    }
    return path;
  }

  /** 启动当前章的渲染链：读文件 → ① file:// → ② loadData → ③ 原生纯文本 */
  private loadChapter(): void {
    if (!this.webAttached) {
      this.pendingLoad = true;
      return;
    }
    this.clearWatchdog();
    if (this.probeRetryId >= 0) {
      clearTimeout(this.probeRetryId);
      this.probeRetryId = -1;
    }
    const path = this.chapPath(this.chapterIndex);
    if (!path || !fs.accessSync(path)) {
      this.errMsg = '章节文件缺失，请重新导入该文档';
      this.loading = false;
      this.stage = STAGE_NATIVE;
      return;
    }
    this.errMsg = '';
    this.nativeMode = false;
    this.nativeText = '';
    this.nativeBlocks = [];
    this.probeTries = 0;
    this.chapterPath = path;
    let html = '';
    try {
      html = readHtmlFile(path);
    } catch (e) {
      hilog.error(DOMAIN, 'HarmonyReader', 'doc read html failed: %{public}s', `${e}`);
    }
    if (!html.trim()) {
      this.errMsg = '章节内容为空，请重新导入该文档';
      this.loading = false;
      this.stage = STAGE_NATIVE;
      return;
    }
    // v2.2.6：旧 docx「纯标题章」自愈并入正文
    const effPath = this.healMergeChapters(path, this.chapterIndex, html);
    if (effPath !== path) {
      this.chapterPath = effPath;
      try {
        html = readHtmlFile(effPath);
      } catch (e) {
        // 读并入文件失败：退回原 html
        hilog.warn(DOMAIN, 'HarmonyReader', 'doc heal-merge re-read: %{public}s', `${e}`);
      }
    }
    this.chapterHtml = html;
    this.startFileStage();
  }

  /** ① file:// loadUrl：大文件安全，主通道 */
  private startFileStage(): void {
    this.stage = STAGE_FILE_WAIT;
    try {
      this.webCtrl.loadUrl('file://' + this.chapterPath);
      this.armWatchdog();
    } catch (e) {
      hilog.error(DOMAIN, 'HarmonyReader', 'doc loadUrl failed: %{public}s', `${e}`);
      this.startDataStage();
    }
  }

  /** ② loadData 注入：file:// 被拦截/失败时的备选（>3.5MB 跳过防 IPC 超限） */
  private startDataStage(): void {
    if (this.stage === STAGE_NATIVE || this.stage === STAGE_DONE) {
      return;
    }
    if (this.probeRetryId >= 0) {
      clearTimeout(this.probeRetryId);
      this.probeRetryId = -1;
    }
    if (!this.chapterHtml.trim() || this.chapterHtml.length > 3500000) {
      this.startNativeStage();
      return;
    }
    this.stage = STAGE_DATA_WAIT;
    try {
      this.webCtrl.loadData(this.chapterHtml, 'text/html;charset=UTF-8', 'UTF-8');
      this.armWatchdog();
    } catch (e) {
      hilog.error(DOMAIN, 'HarmonyReader', 'doc loadData failed: %{public}s', `${e}`);
      this.startNativeStage();
    }
  }

  /** ③ 原生渲染：结构化块（表格/标题/段落/图片）优先，解析失败退回纯文本 */
  private startNativeStage(): void {
    if (this.stage === STAGE_DONE || this.stage === STAGE_NATIVE) {
      return;
    }
    this.stage = STAGE_NATIVE;
    this.clearWatchdog();
    let blocks: NativeBlock[] = [];
    try {
      blocks = extractNativeBlocks(this.chapterHtml);
    } catch (e) {
      hilog.warn(DOMAIN, 'HarmonyReader', 'native block extract: %{public}s', `${e}`);
    }
    const text = plainTextFromHtml(this.chapterHtml);
    if (blocks.length > 0) {
      this.nativeBlocks = blocks;
      this.nativeText = text;
      this.nativeMode = true;
      this.errMsg = '';
    } else if (text) {
      this.nativeBlocks = [];
      this.nativeText = text;
      this.nativeMode = true;
      this.errMsg = '';
    } else {
      this.errMsg = '文档渲染失败，请删除后重新导入该文档';
    }
    this.loading = false;
    this.finishTurn();
  }

  /** 4s 看门狗：部分系统版本 loadData/loadUrl 不回调 onPageEnd → 主动探针 */
  private armWatchdog(): void {
    this.clearWatchdog();
    this.watchdogId = setTimeout(() => {
      this.watchdogId = -1;
      if (this.stage === STAGE_FILE_WAIT) {
        this.stage = STAGE_FILE_PROBE;
        this.probeRendered();
      } else if (this.stage === STAGE_DATA_WAIT) {
        this.stage = STAGE_DATA_PROBE;
        this.probeRendered();
      }
    }, 4000);
  }

  private clearWatchdog(): void {
    if (this.watchdogId >= 0) {
      clearTimeout(this.watchdogId);
      this.watchdogId = -1;
    }
  }

  /** 渲染完整性探针：body 文本长度 + 图片/表格数量（纯图片章节不误判） */
  private probeRendered(): void {
    const js = '(function(){try{var b=document.body;' +
      'if(!b)return JSON.stringify({t:0,i:0,tb:0});' +
      'return JSON.stringify({t:(b.innerText||b.textContent||"").replace(/\\s/g,"").length,' +
      'i:document.getElementsByTagName("img").length,' +
      'tb:document.getElementsByTagName("table").length});' +
      '}catch(e){return JSON.stringify({t:-1,i:0,tb:0});}})()';
    try {
      this.webCtrl.runJavaScriptExt(js).then((result) => {
        let t = 0;
        let i = 0;
        let tb = 0;
        try {
          const raw = result.getString();
          // getString() 返回 JS 求值的 JSON 表示（字符串结果带引号），双层解析
          let v = raw;
          if (v.startsWith('"') && v.endsWith('"')) {
            v = JSON.parse(v) as string;
          }
          const o = JSON.parse(v) as Record<string, number>;
          t = o.t;
          i = o.i;
          tb = o.tb;
        } catch (e2) {
          t = -1;
        }
        this.onProbeResult(t, i, tb);
      }).catch((e: Error) => {
        hilog.warn(DOMAIN, 'HarmonyReader', 'doc probe err: %{public}s', `${e}`);
        this.onProbeResult(-1, 0, 0);
      });
    } catch (e) {
      // runJavaScriptExt 同步抛（controller 异常）：按空内容处理
      this.onProbeResult(-1, 0, 0);
    }
  }

  private onProbeResult(t: number, imgCount: number, tableCount: number): void {
    const hasContent = t > 0 || imgCount > 0 || tableCount > 0;
    if (hasContent) {
      this.probeTries = 0;
      if (this.stage === STAGE_FILE_PROBE || this.stage === STAGE_DATA_PROBE) {
        this.finishWeb();
      }
      return;
    }
    // 空结果：可能 onPageEnd 早于 DOM 就绪 → 800ms 重探（最多 3 次）再降级
    if ((this.stage === STAGE_FILE_PROBE || this.stage === STAGE_DATA_PROBE) && this.probeTries < 3) {
      this.probeTries++;
      if (this.probeRetryId >= 0) {
        clearTimeout(this.probeRetryId);
      }
      this.probeRetryId = setTimeout(() => {
        this.probeRetryId = -1;
        this.probeRendered();
      }, 800);
      return;
    }
    // 重探仍空 → 降级
    this.probeTries = 0;
    if (this.stage === STAGE_FILE_PROBE) {
      hilog.warn(DOMAIN, 'HarmonyReader', 'doc file:// blank (t=%{public}d), try loadData', t);
      this.startDataStage();
    } else if (this.stage === STAGE_DATA_PROBE) {
      hilog.warn(DOMAIN, 'HarmonyReader', 'doc loadData blank (t=%{public}d), try native', t);
      // 清掉 Web 空白页，切原生渲染
      try {
        this.webCtrl.loadUrl('about:blank');
      } catch (e) {
        // 忽略
      }
      this.startNativeStage();
    }
  }

  private finishWeb(): void {
    this.clearWatchdog();
    this.stage = STAGE_DONE;
    this.webReady = true;
    this.loading = false;
    this.compactBlankParagraphs();
    this.applyReadStyle();
    this.finishTurn();
    if (this.zoomPct !== 100) {
      try {
        this.webCtrl.zoom(this.zoomPct / 100);
      } catch (e) {
        // 忽略
      }
    }
  }

  /** v2.2.8/v2.2.9 空白压缩（渲染端自愈，旧书即时受益）：注入收紧样式
   *  （p:empty 直接隐藏 + 段距/标题距收紧）+ 迭代删除无可见文本的空段
   *  （含仅含 &nbsp;/空 <span>/<br> 的伪段落）——Word 模板连续大空白消除 */
  private compactBlankParagraphs(): void {
    if (!this.webReady && this.stage !== STAGE_DONE) {
      return;
    }
    const js = '(function(){' +
      'var st=document.createElement("style");' +
      'st.textContent="' + DOC_COMPACT_CSS.replace(/\\/g, '\\\\').replace(/"/g, '\\"') + '";' +
      'document.head.appendChild(st);' +
      'var pass=0,removed=true;' +
      'while(removed&&pass<8){removed=false;pass++;' +
      'var ps=document.querySelectorAll("body p,body div,body h1,body h2,body h3");' +
      'for(var i=0;i<ps.length;i++){' +
      'var el=ps[i];' +
      'var txt=(el.textContent||"").replace(/[\\s\\u00a0\\t\\u3000]+/g,"");' +
      'if(!txt&&!el.querySelector("img,table,svg,canvas,video"))' +
      '{el.parentNode.removeChild(el);removed=true;}}}' +
      '})()';
    try {
      this.webCtrl.runJavaScript(js);
    } catch (e) {
      hilog.warn(DOMAIN, 'HarmonyReader', 'doc compact inject: %{public}s', `${e}`);
    }
  }

  /** v2.3.0 阅读样式注入（替代旧 applyNight）：底色 + 行距 + 夜间反色一体，
   *  dock 的色板/行距调整即时生效；夜间仍走整页反色 + 图片/表格还原 */
  private applyReadStyle(): void {
    if (!this.webReady || this.nativeMode) {
      return;
    }
    const lh = this.lineHeight;
    const night = this.nightMode;
    // 夜间整页反色 invert(0.92)：注入底色需预反相，反色后才呈现用户所选色
    // c_pre = (234.6 - c_target) / 0.84（0.92 反色的逆运算，钳制 0~255）
    let bg = this.bgColor;
    if (night && bg.length === 7 && bg.startsWith('#')) {
      const ch = (i: number): string => {
        const t = parseInt(bg.substring(i, i + 2), 16);
        const v = Math.max(0, Math.min(255, Math.round((234.6 - t) / 0.84)));
        return v < 16 ? '0' + v.toString(16) : v.toString(16);
      };
      bg = '#' + ch(1) + ch(3) + ch(5);
    }
    // 行距：body/表格用继承倍数；Word 段距按行距联动放大，避免行距大段距小挤在一起
    const js = 'var st=document.getElementById("hr-read-style");' +
      'if(!st){st=document.createElement("style");st.id="hr-read-style";document.head.appendChild(st);}' +
      'st.textContent="html{background:' + bg + '!important;}" +' +
      '"body{background:' + bg + '!important;line-height:' + lh + '!important;max-width:100%;}" +' +
      '"p,li,td,th{line-height:' + lh + '!important;}" +' +
      '"p{margin:' + (lh * 0.34).toFixed(2) + 'em 0!important;}" +' +
      '"h1,h2,h3,h4{line-height:' + Math.min(lh, 1.5).toFixed(2) + '!important;}";' +
      (night
        ? 'document.documentElement.style.filter="invert(0.92) hue-rotate(180deg)";' +
          'for(const im of document.querySelectorAll("img")){im.style.filter="invert(1) hue-rotate(180deg)";}' +
          'for(const tb of document.querySelectorAll("table")){tb.style.filter="invert(1) hue-rotate(180deg)";}'
        : 'document.documentElement.style.filter="";' +
          'for(const im of document.querySelectorAll("img")){im.style.filter="";}' +
          'for(const tb of document.querySelectorAll("table")){tb.style.filter="";}');
    try {
      this.webCtrl.runJavaScript(js);
    } catch (e) {
      hilog.warn(DOMAIN, 'HarmonyReader', 'doc style inject: %{public}s', `${e}`);
    }
  }

  private gotoChap(i: number): void {
    if (i < 0 || i >= this.chapters.length || i === this.chapterIndex) {
      return;
    }
    this.saveProgress();
    const mode = this.turnMode;
    if (mode !== 'cover' && mode !== 'fade') {
      this.contentX = 0;
      this.contentO = 1;
      animateTo({ duration: Theme.MS_FLOAT, curve: Curve.EaseOut }, () => {
        this.chapterIndex = i;
      });
      this.loadChapter();
      return;
    }
    if (this.turnLeaving) {
      // 特效进行中又触发翻页：直接归位换章，避免动画叠加
      this.contentX = 0;
      this.contentO = 1;
      this.turnLeaving = false;
      this.chapterIndex = i;
      this.loadChapter();
      return;
    }
    // v2.3.0 翻页特效：先播旧页「退场」（覆盖=横向推移 / 淡入=淡出），
    // 换章加载完成后在 finishWeb/native 收尾处播「入场」归位动画
    const w = this.viewWidthVp > 0 ? this.viewWidthVp : 360;
    const fwd = i > this.chapterIndex;
    this.turnLeaving = true;
    if (mode === 'cover') {
      animateTo({ duration: 160, curve: Curve.EaseIn }, () => {
        this.contentX = fwd ? -w : w;
      });
    } else {
      animateTo({ duration: 160, curve: Curve.EaseIn }, () => {
        this.contentO = 0;
      });
    }
    setTimeout(() => {
      if (!this.turnLeaving) {
        return;
      }
      // 瞬移到入场起点（无动画），随后新章渲染完成由 finishTurn 归位
      this.contentX = fwd ? w : -w;
      this.chapterIndex = i;
      this.loadChapter();
    }, 170);
  }

  /** 翻页特效入场收尾：内容渲染到位后位移/透明度归位 */
  private finishTurn(): void {
    if (!this.turnLeaving) {
      return;
    }
    this.turnLeaving = false;
    animateTo({ duration: 200, curve: Curve.EaseOut }, () => {
      this.contentX = 0;
      this.contentO = 1;
    });
  }

  /** v2.3.0 设置面板分段选项胶囊（行距/翻页特效/目录） */
  @Builder
  segChip(label: string, active: boolean, cb: () => void) {
    Text(label)
      .fontSize(12)
      .fontColor(active ? this.p().accent : this.p().title)
      .fontWeight(active ? FontWeight.Medium : FontWeight.Normal)
      .padding({ left: 12, right: 12, top: 7, bottom: 7 })
      .backgroundColor(active ? this.p().dockActive : this.p().cardFill)
      .borderRadius(Theme.R_CHIP)
      .border({ width: 1, color: active ? this.p().accent : this.p().glassStroke })
      .margin({ right: 8 })
      .clickEffect({ level: ClickEffectLevel.LIGHT })
      .onClick(() => {
        cb();
      })
  }

  @Builder
  glassBtn(label: string, disabled: boolean, cb: () => void) {
    Text(label)
      .fontSize(14)
      .fontColor(disabled ? this.p().sub : this.p().title)
      .padding({ left: 14, right: 14, top: 9, bottom: 9 })
      .backgroundColor(this.p().glassFillStrong)
      .borderRadius(Theme.R_CHIP)
      .border({ width: 1, color: this.p().glassStroke })
      .opacity(disabled ? 0.4 : 1)
      .clickEffect({ level: ClickEffectLevel.LIGHT })
      .onClick(() => {
        if (!disabled) {
          cb();
        }
      })
  }

  /** 表格列宽：按该列最长文本估算（限 60~180vp），保证窄表不留白、宽表可横滚 */
  private colWidth(b: NativeBlock, ci: number): number {
    let maxLen = 4;
    for (const row of b.rows) {
      if (ci < row.length && row[ci].length > maxLen) {
        maxLen = row[ci].length;
      }
    }
    const fs = 13 * this.zoomPct / 100;
    return Math.max(60, Math.min(180, maxLen * fs + 16));
  }

  /** 各表行补齐到最大列数，保证网格对齐 */
  private tableDisplayRows(b: NativeBlock): string[][] {
    let maxCols = 0;
    for (const row of b.rows) {
      if (row.length > maxCols) {
        maxCols = row.length;
      }
    }
    const out: string[][] = [];
    for (const row of b.rows) {
      const r = row.slice();
      while (r.length < maxCols) {
        r.push('');
      }
      out.push(r);
    }
    return out;
  }

  /** 原生兜底：单个结构化块（标题/段落/表格/图片） */
  @Builder
  nativeBlockView(b: NativeBlock, idx: number) {
    if (b.kind === 'heading') {
      Text(b.text)
        .fontSize(Math.round((b.level <= 1 ? 22 : b.level === 2 ? 19 : 17) * this.zoomPct / 100))
        .fontColor(this.p().title)
        .fontWeight(FontWeight.Bold)
        .lineHeight(Math.round(30 * this.zoomPct / 100))
        .width('100%')
        .margin({ top: idx === 0 ? 4 : 16, bottom: 4 })
    } else if (b.kind === 'para') {
      Text(b.text)
        .fontSize(Math.round(16 * this.zoomPct / 100))
        .fontColor(this.p().title)
        .lineHeight(Math.round(16 * this.zoomPct / 100 * this.lineHeight))
        .width('100%')
        .margin({ top: 6, bottom: 6 })
        .textAlign(TextAlign.Start)
    } else if (b.kind === 'image') {
      Image(b.src)
        .objectFit(ImageFit.Contain)
        .constraintSize({ maxWidth: '100%', maxHeight: 420 })
        .borderRadius(6)
        .margin({ top: 10, bottom: 10 })
        .alt('图片')
    } else if (b.kind === 'table') {
      // 原生表格（SDK 已移除 Table 组件）：Row/Column 拼表 + 横向滚动，首行表头着色
      Scroll() {
        Column() {
          ForEach(this.tableDisplayRows(b), (row: string[], ri: number) => {
            Row() {
              ForEach(row, (cell: string, ci: number) => {
                Text(cell)
                  .fontSize(Math.round(13 * this.zoomPct / 100))
                  .fontColor(this.p().title)
                  .fontWeight(ri === 0 ? FontWeight.Bold : FontWeight.Normal)
                  .maxLines(6)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .textAlign(TextAlign.Start)
                  .width(this.colWidth(b, ci))
                  .padding({ left: 8, right: 8, top: 6, bottom: 6 })
                  .backgroundColor(ri === 0 ? this.p().glassFillStrong : (ri % 2 === 0 ? this.p().cardFill : Color.Transparent))
                  .border({ width: { right: 1, bottom: 1 }, color: this.p().glassStroke })
              }, (cell: string, ci: number) => `${ri}_${ci}_${cell.substring(0, 16)}`)
            }
            .border({ width: { top: ri === 0 ? 1 : 0 }, color: this.p().glassStroke })
          }, (row: string[], ri: number) => `r_${ri}_${row.length}`)
        }
        .border({ width: { left: 1 }, color: this.p().glassStroke })
      }
      .width('100%')
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Auto)
      .margin({ top: 10, bottom: 10 })
    }
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      // Web 正文（全屏）；初始 about:blank，章节由三阶渲染链加载（v2.2.4）
      Web({ src: 'about:blank', controller: this.webCtrl })
        .width('100%')
        .height('100%')
        .fileAccess(true)
        .zoomAccess(true)
        .javaScriptAccess(true)
        .domStorageAccess(false)
        .backgroundColor(this.bgColor)
        .onPageEnd(() => {
          // about:blank（初始/清屏）不参与探针；渲染链页面等探针确认有内容再收遮罩
          if (this.stage === STAGE_FILE_WAIT) {
            this.stage = STAGE_FILE_PROBE;
            this.probeRendered();
          } else if (this.stage === STAGE_DATA_WAIT) {
            this.stage = STAGE_DATA_PROBE;
            this.probeRendered();
          } else if (this.stage === STAGE_DONE) {
            this.applyReadStyle();
          }
        })
        .onControllerAttached(() => {
          // attach 后才是 loadUrl/loadData 的最早合法时机
          this.webAttached = true;
          if (this.pendingLoad) {
            this.pendingLoad = false;
            this.loadChapter();
          }
        })
        .onErrorReceive((event) => {
          hilog.warn(DOMAIN, 'HarmonyReader', 'doc web error: %{public}s',
            event ? `${event.error ? event.error.getErrorCode() : ''}` : '');
          // file:// 主通道加载出错 → 直接切 loadData 备选通道
          if (this.stage === STAGE_FILE_WAIT || this.stage === STAGE_FILE_PROBE) {
            this.startDataStage();
          }
        })
        .onScaleChange((event: OnScaleChangeEvent) => {
          // 双指捏合缩放（zoomAccess 原生手势）时同步底部百分比显示
          const pct = Math.round(event.newScale * 100);
          if (pct >= 30 && pct <= 400) {
            this.zoomPct = pct;
          }
        })
        // v2.2.10 菜单手势直挂 Web：Web 是真实触摸目标，其 onTouch 必然触发
        // （透明覆盖层在部分机型上命中不可靠，导致 xlsx/xls/ppt/pptx/doc 点中间无菜单）
        .onTouch((event: TouchEvent) => {
          if (event.type === TouchType.Down) {
            this.menuTouchDown(event);
          } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
            this.menuTouchUp(event);
          }
        })
        // v2.3.0 翻页特效：章节切换时内容层横向推移（cover）/淡入（fade）
        .translate({ x: this.contentX })
        .opacity(this.contentO)

      // ③ 原生兜底：结构化块渲染（表格/标题/段落/图片），无块时退回纯文本
      if (this.nativeMode) {
        Scroll() {
          Column() {
            Text(this.chapterTitleOf())
              .fontSize(19).fontColor(this.p().title).fontWeight(FontWeight.Bold)
              .width('100%')
            if (this.nativeBlocks.length > 0) {
              ForEach(this.nativeBlocks, (b: NativeBlock, idx: number) => {
                this.nativeBlockView(b, idx)
              }, (b: NativeBlock, idx: number) => `${idx}_${b.kind}_${b.text.substring(0, 24)}_${b.rows.length}`)
            } else {
              Text(this.nativeText)
                .fontSize(Math.round(16 * this.zoomPct / 100)).fontColor(this.p().title)
                .lineHeight(Math.round(16 * this.zoomPct / 100 * this.lineHeight))
                .width('100%')
                .margin({ top: 12 })
                .textAlign(TextAlign.Start)
            }
          }
          .width('100%')
          .padding({ left: 22, right: 22, top: this.safeTopVp + 76, bottom: this.safeBottomVp + 96 })
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%').height('100%')
        .scrollBar(BarState.Auto)
        // v2.2.7 原生兜底捏合缩放：Web 的 zoomAccess 对原生渲染无效，
        // 这里用 PinchGesture 按基准比例换算 zoomPct（60%~200%），驱动块重渲
        .gesture(
          PinchGesture({ fingers: 2, distance: 8 })
            .onActionStart(() => {
              this.pinchBaseZoom = this.zoomPct;
            })
            .onActionUpdate((event: GestureEvent) => {
              const next = Math.round(this.pinchBaseZoom * event.scale);
              this.zoomPct = Math.max(60, Math.min(200, next));
            })
        )
        // v2.2.10 原生兜底通道同样直挂触摸：Scroll 是真实触摸目标，必然触发
        .onTouch((event: TouchEvent) => {
          if (event.type === TouchType.Down) {
            this.menuTouchDown(event);
          } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
            this.menuTouchUp(event);
          }
        })
        // v2.3.0 翻页特效同样作用于原生通道
        .translate({ x: this.contentX })
        .opacity(this.contentO)
      }

      // 透明手势层：点屏幕中间呼出/收起菜单（三分区交互）
      // v2.2.8：改 onTouch 原始触摸 —— Web 组件自带手势识别器会在仲裁中吞掉
      // 上层的 TapGesture（v2.2.6 实测点中间无响应）；onTouch 不参与仲裁。
      // v2.2.9 关键修正：无背景的 Column 不参与命中测试（onTouch 从不触发）——
      // 必须挂近乎透明的背景色使其可命中；Transparent 仍让触摸下传 Web 滚动/捏合
      Column()
        .width('100%').height('100%')
        .backgroundColor('rgba(0,0,0,0.001)')
        .hitTestBehavior(HitTestMode.Transparent)
        .onTouch((event: TouchEvent) => {
          if (event.type === TouchType.Down) {
            this.menuTouchDown(event);
          } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
            this.menuTouchUp(event);
          }
        })

      // 顶部玻璃栏（菜单收起时隐藏）
      if (this.menuVisible) {
      Row() {
        this.glassBtn('← 返回', false, () => {
          this.saveProgress();
          router.back();
        })
        Blank()
        Column() {
          Text(this.book ? this.book.name : '')
            .fontSize(15).fontColor(this.p().title).fontWeight(FontWeight.Medium)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.chapters[this.chapterIndex] ? this.chapters[this.chapterIndex].title : '')
            .fontSize(11).fontColor(this.p().sub)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: 2 })
        }
        .constraintSize({ maxWidth: '52%' })
        .alignItems(HorizontalAlign.Center)
        Blank()
        this.glassBtn(this.nightMode ? '日间' : '夜间', false, () => {
          // 与 ReaderPage 同步：夜间联动底色（黑底），经 Settings 全局持久化
          const st = Settings.getInstance();
          st.setNightMode(!this.nightMode);
          this.nightMode = st.get().nightMode;
          this.bgColor = st.get().bgColor;
          this.applyReadStyle();
          this.applyDocBarColors();
        })
      }
      .width('94%')
      .height(54)
      .padding({ left: 8, right: 8 })
      .position({ x: '3%', y: this.safeTopVp + 8 })
      .backgroundColor(this.p().glassFillStrong)
      .backdropBlur(Theme.BLUR_DOCK)
      .borderRadius(Theme.R_DOCK)
      .border({ width: 1, color: this.p().glassStroke })
      .shadow(Theme.glassShadowOf(this.p()))
      .transition(TransitionEffect.OPACITY.combine(TransitionEffect.move(TransitionEdge.TOP))
        .animation({ duration: Theme.MS_FLOAT, curve: Curve.EaseOut }))
      }

      // 加载/错误浮层
      if (this.loading && !this.errMsg) {
        Column() {
          LoadingProgress().width(44).height(44)
          Text('加载文档…').fontSize(13).fontColor(this.p().sub)
        }
        .position({ x: '34%', y: '42%' })
        .padding(14)
        .backgroundColor(this.p().glassFillStrong)
        .backdropBlur(Theme.BLUR_FLOAT)
        .borderRadius(Theme.R_CARD)
        .border({ width: 1, color: this.p().glassStroke })
        .shadow(Theme.glassShadowOf(this.p()))
        .transition(TransitionEffect.OPACITY.combine(TransitionEffect.scale({ x: 0.9, y: 0.9 }))
          .animation({ duration: Theme.MS_FLOAT, curve: Curve.EaseOut }))
      }
      if (this.errMsg) {
        Column() {
          Text(this.errMsg).fontSize(15).fontColor(this.p().title)
          Text('可在「本地书籍」重新导入').fontSize(12).fontColor(this.p().sub).margin({ top: 6 })
        }
        .position({ x: '25%', y: '40%' })
        .padding(18)
        .backgroundColor(this.p().glassFillStrong)
        .backdropBlur(Theme.BLUR_FLOAT)
        .borderRadius(Theme.R_CARD)
        .border({ width: 1, color: this.p().glassStroke })
        .shadow(Theme.glassShadowOf(this.p()))
        .transition(TransitionEffect.OPACITY.combine(TransitionEffect.scale({ x: 0.92, y: 0.92 }))
          .animation({ duration: Theme.MS_FLOAT, curve: Curve.EaseOut }))
      }

      // 底部玻璃导航条 + 阅读设置卡片（背景色/行距/翻页特效）——菜单弹出即直出，无需二级开关
      if (this.menuVisible) {
      Column({ space: 10 }) {
      // v2.3.1 修复：v2.3.0 面板缺入口（settingsOpen 从未置真）导致设置永远不可见；
      // 现随 dock 一同弹出，背景色色板 / 行距分段 / 翻页特效分段（全局持久化，与 TXT 阅读器同步）
        Column() {
          // 背景色
          Row() {
            Text('背景').fontSize(13).fontColor(this.p().title).width(44)
            ForEach(DOC_BG_PRESETS, (c: string, i: number) => {
              Column()
                .width(30).height(30)
                .backgroundColor(c)
                .borderRadius(15)
                .border({
                  width: this.bgColor === c ? 2.5 : 1,
                  color: this.bgColor === c ? this.p().accent : this.p().glassStroke
                })
                .margin({ right: 10 })
                .shadow({ radius: 4, color: 'rgba(0,0,0,0.12)', offsetY: 1 })
                .clickEffect({ level: ClickEffectLevel.LIGHT })
                .onClick(() => {
                  if (this.nightMode) {
                    // 夜间中选择底色 = 退出夜间并采用该底色
                    const st = Settings.getInstance();
                    st.setNightMode(false);
                    st.setBgColor(c, DOC_BG_TEXTS[i]);
                    this.nightMode = false;
                  } else {
                    Settings.getInstance().setBgColor(c, DOC_BG_TEXTS[i]);
                  }
                  this.bgColor = Settings.getInstance().get().bgColor;
                  this.applyReadStyle();
                  this.applyDocBarColors();
                })
            }, (c: string) => c)
          }
          .width('100%')
          .margin({ bottom: 12 })

          // 行距
          Row() {
            Text('行距').fontSize(13).fontColor(this.p().title).width(44)
            ForEach(LINE_HEIGHTS, (v: number, i: number) => {
              this.segChip(LINE_HEIGHT_LABELS[i], this.lineHeight === v, () => {
                this.lineHeight = v;
                Settings.getInstance().setLineHeight(v);
                this.applyReadStyle();
              })
            }, (v: number) => `${v}_${this.lineHeight === v}`)
          }
          .width('100%')
          .margin({ bottom: 12 })

          // 翻页特效
          Row() {
            Text('翻页').fontSize(13).fontColor(this.p().title).width(44)
            ForEach(TURN_MODES, (m: string, i: number) => {
              this.segChip(TURN_MODE_LABELS[i], this.turnMode === m, () => {
                this.turnMode = m;
                Settings.getInstance().setPageTurnMode(m);
                this.contentX = 0;
                this.contentO = 1;
              })
            }, (m: string) => `${m}_${this.turnMode === m}`)
          }
          .width('100%')
          .margin({ bottom: 12 })

          // 目录快捷入口
          Row() {
            Text('目录').fontSize(13).fontColor(this.p().title).width(44)
            this.segChip(`共 ${this.chapters.length} 节 · 查看`, false, () => {
              this.tocVisible = true;
            })
          }
          .width('100%')
        }
        .width('92%')
        .padding({ left: 16, right: 16, top: 14, bottom: 14 })
        .backgroundColor(this.p().glassFillStrong)
        .backdropBlur(Theme.BLUR_PANEL)
        .borderRadius(Theme.R_CARD)
        .border({ width: 1, color: this.p().glassStroke })
        .shadow(Theme.glassShadowOf(this.p()))
        .transition(TransitionEffect.OPACITY.combine(TransitionEffect.move(TransitionEdge.BOTTOM))
          .animation({ duration: Theme.MS_FLOAT, curve: Curve.EaseOut }))

      Row() {
        this.glassBtn('上一章', this.chapterIndex <= 0, () => {
          this.gotoChap(this.chapterIndex - 1);
        })
        Blank()
        Column() {
          Text(`${this.chapterIndex + 1}/${this.chapters.length} 节`)
            .fontSize(13).fontColor(this.p().title)
          Row() {
            this.glassBtn('A-', this.zoomPct <= 60, () => {
              this.zoomPct = Math.max(60, this.zoomPct - 10);
              if (!this.nativeMode) {
                try {
                  this.webCtrl.zoom(this.zoomPct / 100);
                } catch (e) {
                  // 忽略
                }
              }
            })
            Text(`${this.zoomPct}%`)
              .fontSize(11).fontColor(this.p().sub)
              .margin({ left: 6, right: 6 })
            this.glassBtn('A+', this.zoomPct >= 200, () => {
              this.zoomPct = Math.min(200, this.zoomPct + 10);
              if (!this.nativeMode) {
                try {
                  this.webCtrl.zoom(this.zoomPct / 100);
                } catch (e) {
                  // 忽略
                }
              }
            })
          }
          .margin({ top: 4 })
        }
        .alignItems(HorizontalAlign.Center)
        Blank()
        this.glassBtn('下一章', this.chapterIndex >= this.chapters.length - 1, () => {
          this.gotoChap(this.chapterIndex + 1);
        })
      }
      .width('92%')
      .padding({ left: 10, right: 10, top: 10, bottom: 10 })
      .backgroundColor(this.p().glassFillStrong)
      .backdropBlur(Theme.BLUR_DOCK)
      .borderRadius(Theme.R_DOCK)
      .border({ width: 1, color: this.p().glassStroke })
      .shadow(Theme.glassShadowOf(this.p()))
      .gesture(
        PanGesture({ direction: PanDirection.Horizontal, distance: 40 })
          .onActionEnd((event: GestureEvent) => {
            if (event.offsetX < 0) {
              this.gotoChap(this.chapterIndex + 1);
            } else {
              this.gotoChap(this.chapterIndex - 1);
            }
          })
      )
      }
      .margin({ bottom: this.safeBottomVp + 12 })
      .transition(TransitionEffect.OPACITY.combine(TransitionEffect.move(TransitionEdge.BOTTOM))
        .animation({ duration: Theme.MS_FLOAT, curve: Curve.EaseOut }))
      }

      // v2.3.0 目录玻璃抽屉（复用 TXT 阅读器 ReaderTocPanel）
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
            nightMode: this.nightMode,
            onPick: (index: number): void => {
              this.tocVisible = false;
              this.gotoChap(index);
            }
          })
        }
        .width('100%').height('100%')
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.bgColor)
    // v2.3.2 阅读底色铺到状态栏/导航条安全区，上下不再露浅色带
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    .onAreaChange((oldValue: Area, newValue: Area) => {
      this.viewWidthVp = Number(newValue.width);
    })
  }

  private chapterTitleOf(): string {
    return this.chapters[this.chapterIndex] ? this.chapters[this.chapterIndex].title : '';
  }
}
