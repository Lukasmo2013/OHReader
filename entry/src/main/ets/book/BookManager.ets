/**
 * 书籍获取编排 —— 对应 Legado BookInfo / BookChapter / local TXT
 * 统一网络书籍与本地 TXT 两种来源
 */
import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Book, BookChapter, BOOK_TYPE_WEB, BOOK_TYPE_LOCAL_TXT, BOOK_TYPE_EPUB,
  BOOK_TYPE_PDF_IMG, IMG_PAGE_PREFIX } from '../model/Book';
import { BookSource, BookInfoBean } from '../model/BookSource';
import { DbHelper } from '../common/DbHelper';
import { parseBookInfo, parseToc, ensureChapterContent, httpGet, getLastContentError } from '../source/SourceManager';
import { splitTxtChapters, cleanContent } from '../reader/TxtChapterSplit';
import { sanitizeForReading } from '../reader/ContentCleaner';

/** 最近一次正文加载失败原因（供阅读页提示卡显示） */
let lastLoadError = '';

export function getLastLoadError(): string {
  return lastLoadError;
}

/** 详情+目录完整入库（网络书籍）：抓详情页 → 抓目录页 → 落库 */
export async function addWebBook(src: BookSource, bean: BookInfoBean): Promise<Book> {
  const db = DbHelper.getInstance();
  const detailHtml = await httpGet(bean.bookUrl, src.header);
  const info = parseBookInfo(src, detailHtml, bean.bookUrl);
  const tocUrl = info.tocUrl || bean.tocUrl || bean.bookUrl;
  const tocHtml = await httpGet(tocUrl, src.header);
  const chapters = parseToc(src, tocHtml, tocUrl, bean.bookUrl);
  return saveWebBook(src, bean.bookUrl, tocUrl, info, chapters);
}

/** 基于已解析的详情与目录入库（详情页已抓过数据时复用） */
export async function saveWebBook(src: BookSource, bookUrl: string, tocUrl: string,
  info: BookInfoBean, chapters: BookChapter[]): Promise<Book> {
  const db = DbHelper.getInstance();
  const book = new Book();
  book.bookUrl = bookUrl;
  book.name = info.name;
  book.author = info.author;
  book.intro = info.intro;
  book.kind = info.kind;
  book.coverUrl = info.coverUrl;
  book.tocUrl = tocUrl;
  book.origin = src.bookSourceUrl;
  book.originName = src.bookSourceName;
  book.type = BOOK_TYPE_WEB;
  book.totalChapterNum = chapters.length;
  book.addTime = Date.now();
  book.latestChapterTime = Date.now();
  if (chapters.length > 0) {
    book.latestChapterTitle = chapters[chapters.length - 1].title;
  }
  await db.upsertBook(book);
  await db.saveChapters(bookUrl, chapters);
  return book;
}

/** 从文本首行猜测书名/作者（很多 TXT 首两行是 "书名：xx 作者：yy" 或书名本身） */
export function guessNameAuthor(rawText: string, fileName: string): string[] {
  let name = fileName.replace(/\.[^.]+$/, '').trim();
  let author = '本地';
  const lines = rawText.split('\n');
  const head: string[] = [];
  for (const l of lines) {
    const t = l.trim();
    if (t) {
      head.push(t);
    }
    if (head.length >= 4) {
      break;
    }
  }
  const merged = head.join('\n');
  const m1 = /书名[:：]\s*(\S{1,40})/.exec(merged);
  if (m1) {
    name = m1[1];
  }
  const m2 = /作者[:：]\s*(\S{1,30})/.exec(merged);
  if (m2) {
    author = m2[1];
  }
  // 文件名无效时，用正文首个较短的非空行做书名
  if (!name || name.length < 1 || /^[\d_\-\.]+$/.test(name)) {
    for (const t of head) {
      if (t.length >= 2 && t.length <= 30 && !/[:：]/.test(t)) {
        name = t;
        break;
      }
    }
  }
  if (!name) {
    name = '未命名书籍';
  }
  return [name, author];
}

/** 从沙箱/持久路径读取 TXT 文本（gbk/utf-8 自动嗅探） */
export function readTxtFromPath(path: string): string {
  const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
  try {
    const stat = fs.statSync(file.fd);
    const buffer = new ArrayBuffer(stat.size);
    fs.readSync(file.fd, buffer);
    let text = '';
    try {
      text = new util.TextDecoder('gbk').decodeToString(new Uint8Array(buffer));
    } catch (e) {
      text = '';
    }
    // gbk 解码出现替换符说明大概率是 UTF-8，改按 UTF-8 解
    if (!text || text.includes('\uFFFD')) {
      text = new util.TextDecoder('utf-8', { ignoreBOM: true }).decodeToString(new Uint8Array(buffer));
    }
    return text;
  } finally {
    fs.closeSync(file);
  }
}

/** 把 picker URI 文件复制到应用沙箱持久目录，返回沙箱路径（失败返回空串） */
export function persistImportFile(context: common.UIAbilityContext, uri: string,
  fileName: string): string {
  try {
    const dir = context.filesDir + '/imports';
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
    } catch (e) {
      fs.mkdirSync(dir, true);
    }
    const safeName = fileName.replace(/[\\/:*?"<>|]/g, '_');
    const dest = `${dir}/${Date.now()}_${safeName}`;
    const src = fs.openSync(uri, fs.OpenMode.READ_ONLY);
    try {
      const dst = fs.openSync(dest, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
      try {
        fs.copyFileSync(src.fd, dst.fd);
      } finally {
        fs.closeSync(dst);
      }
    } finally {
      fs.closeSync(src);
    }
    return dest;
  } catch (e) {
    hilog.warn(0x0000, 'HarmonyReader', 'persistImportFile failed: %{public}s', `${e}`);
    return '';
  }
}

/**
 * 本地 TXT 正文兜底：DB 缺失时从持久沙箱文件重读重切并回写。
 * 返回该章正文；无法恢复返回空串。
 */
async function recoverLocalChapterContent(book: Book, chapterIndex: number): Promise<string> {
  if (!book.textPath) {
    return '';
  }
  let rawText = '';
  try {
    rawText = readTxtFromPath(book.textPath);
  } catch (e) {
    // 旧版本存的是 picker URI，应用重启后不可再读
    hilog.warn(0x0000, 'HarmonyReader', 'recover read failed: %{public}s', `${e}`);
    return '';
  }
  if (!rawText) {
    return '';
  }
  const parts = splitTxtChapters(rawText);
  let content = '';
  if (parts.length === 0) {
    content = cleanContent(rawText);
  } else if (chapterIndex < parts.length) {
    content = parts[chapterIndex].url;
  }
  if (content) {
    const db = DbHelper.getInstance();
    await db.saveChapterContent(book.bookUrl, chapterIndex, content);
  }
  return content;
}

/**
 * 本地文本导入：按正则切分章节，正文按章落库。
 * 注意：BookChapter.url 复用存放该章正文，单章兜底也必须把正文写进 url，
 * 否则统一落库循环会用空串覆盖正文（历史 bug：阅读页空白）。
 */
export async function importLocalTxt(fileName: string, rawText: string, textPath: string,
  bookType: number = BOOK_TYPE_LOCAL_TXT, originName: string = '本地书籍'): Promise<Book> {
  const db = DbHelper.getInstance();
  const guessed = guessNameAuthor(rawText, fileName);
  const name = guessed[0];
  const book = new Book();
  book.bookUrl = 'loc:' + fileName + ':' + Date.now();
  book.name = name;
  book.author = guessed[1];
  book.type = bookType;
  book.origin = 'loc';
  book.originName = originName;
  book.textPath = textPath;
  book.addTime = Date.now();
  book.latestChapterTime = Date.now();
  book.canUpdate = false;

  const parts = splitTxtChapters(rawText);
  const chapters: BookChapter[] = [];
  if (parts.length === 0) {
    // 单章兜底：正文放进 url 字段，保证统一落库时不丢失
    const single = new BookChapter();
    single.title = name;
    single.index = 0;
    single.bookUrl = book.bookUrl;
    single.url = cleanContent(rawText);
    chapters.push(single);
  } else {
    for (let i = 0; i < parts.length; i++) {
      const c = parts[i];
      c.index = i;
      c.bookUrl = book.bookUrl;
      chapters.push(c);
    }
  }
  book.totalChapterNum = chapters.length;
  if (chapters.length > 0) {
    book.latestChapterTitle = chapters[chapters.length - 1].title;
  }
  await db.upsertBook(book);
  await db.saveChapters(book.bookUrl, chapters);
  for (let i = 0; i < chapters.length; i++) {
    await db.saveChapterContent(book.bookUrl, i, chapters[i].url);
  }
  // 回读校验：确保正文确实落库（历史 bug：导入后章节无正文）
  try {
    const first = await db.getChapterContent(book.bookUrl, 0);
    const lastIdx = chapters.length - 1;
    const last = await db.getChapterContent(book.bookUrl, lastIdx);
    if (!first || !first.trim() || !last || !last.trim()) {
      hilog.warn(0x0000, 'HarmonyReader', 'import verify: chapter content missing (chapters=%{public}d)',
        chapters.length);
    }
  } catch (e) {
    hilog.warn(0x0000, 'HarmonyReader', 'import verify failed: %{public}s', `${e}`);
  }
  return book;
}

/** 获取某章正文（统一网络/本地 TXT/EPUB），统一净化（<br> 等残留、广告行过滤） */
export async function loadChapterContent(book: Book, chapter: BookChapter): Promise<string> {
  const db = DbHelper.getInstance();
  lastLoadError = '';
  if (book.type === BOOK_TYPE_LOCAL_TXT || book.type === BOOK_TYPE_EPUB || book.type === BOOK_TYPE_PDF_IMG) {
    const c = await db.getChapterContent(book.bookUrl, chapter.index);
    if (c && c.trim()) {
      // 图片页占位（img://）原样返回：净化/重排会破坏占位路径
      if (c.startsWith(IMG_PAGE_PREFIX)) {
        return c;
      }
      return sanitizeForReading(c);
    }
    if (book.type === BOOK_TYPE_PDF_IMG) {
      lastLoadError = 'PDF 页面图片缺失，请重新导入该文件';
      return '';
    }
    // 正文缺失（导入时未落库/被清理）：从持久沙箱文件重读重切兜底
    if (book.type === BOOK_TYPE_LOCAL_TXT) {
      const rec = await recoverLocalChapterContent(book, chapter.index);
      if (rec) {
        return sanitizeForReading(rec);
      }
    }
    // 仍为空时退回章节表 url 字段（导入时正文曾复用存放于此）
    if (chapter.url && chapter.url.length > 20) {
      await db.saveChapterContent(book.bookUrl, chapter.index, chapter.url);
      return sanitizeForReading(chapter.url);
    }
    if (book.type === BOOK_TYPE_EPUB) {
      lastLoadError = 'EPUB 正文缺失，请重新导入该文件';
    } else if (!book.textPath) {
      lastLoadError = '本地正文缺失（旧版本导入），请重新导入该文件';
    } else {
      lastLoadError = '本地正文缺失且沙箱文件不可读，请重新导入';
    }
    return '';
  }
  const src = await db.getBookSource(book.origin);
  if (!src) {
    const c = await db.getChapterContent(book.bookUrl, chapter.index);
    if (!c) {
      lastLoadError = '书源已丢失，无法联网获取正文';
    }
    return sanitizeForReading(c ?? '');
  }
  // 自动在线抓取（为空/失败自动重试），仍失败再回落本地缓存
  const content = await ensureChapterContent(src, book.bookUrl, chapter);
  if (content) {
    return content;
  }
  const c = await db.getChapterContent(book.bookUrl, chapter.index);
  if (!c) {
    const netErr = getLastContentError();
    lastLoadError = netErr ? `抓取失败：${netErr}` : '抓取失败：网络不可达或站点无响应';
  }
  return sanitizeForReading(c ?? '');
}

/** 刷新网络书籍目录（追更） */
export async function refreshToc(book: Book, tocHtml: string): Promise<number> {
  const db = DbHelper.getInstance();
  const src = await db.getBookSource(book.origin);
  if (!src) {
    return 0;
  }
  const chapters = parseToc(src, tocHtml, book.tocUrl, book.bookUrl);
  await db.saveChapters(book.bookUrl, chapters);
  const existing = await db.getBook(book.bookUrl);
  if (existing) {
    existing.totalChapterNum = chapters.length;
    if (chapters.length > 0) {
      existing.latestChapterTitle = chapters[chapters.length - 1].title;
    }
    existing.latestChapterTime = Date.now();
    await db.upsertBook(existing);
  }
  return chapters.length;
}
