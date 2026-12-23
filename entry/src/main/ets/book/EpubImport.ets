/**
 * EPUB 导入 —— 复制进沙箱 → zlib 解压 → 解析 container.xml / OPF → 章节 XHTML 转文本入库
 */
import { fileIo as fs } from '@kit.CoreFileKit';
import { zlib } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Book, BookChapter, BOOK_TYPE_EPUB } from '../model/Book';
import { DbHelper } from '../common/DbHelper';
import { parseHtml, nodeText, HtmlNode } from '../analyze/HtmlNode';
import { guessNameAuthor } from './BookManager';
import { cleanContent } from '../reader/TxtChapterSplit';

const DOMAIN = 0x0000;

interface SpineItem {
  idref: string;
  href: string;
}

interface ManifestItem {
  id: string;
  href: string;
  mediaType: string;
}

interface OpfParsed {
  spine: SpineItem[];   // href 为相对 OPF 目录的路径
  title: string;
  author: string;
  ncxHref: string;      // toc.ncx（相对 OPF 目录），无则空
  navHref: string;      // EPUB3 nav.xhtml（相对 OPF 目录），无则空
}

function readAllText(path: string): string {
  const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
  try {
    const stat = fs.statSync(file.fd);
    const buffer = new ArrayBuffer(stat.size);
    fs.readSync(file.fd, buffer);
    const decoder = new util.TextDecoder('utf-8', { ignoreBOM: true });
    return decoder.decodeToString(new Uint8Array(buffer));
  } finally {
    fs.closeSync(file);
  }
}

/** 相对路径拼接（处理 ../），结果无开头斜杠 */
function resolveRel(baseDir: string, rel: string): string {
  let full = baseDir ? (baseDir + '/' + rel) : rel;
  while (full.includes('../')) {
    const idx = full.indexOf('../');
    const before = full.substring(0, idx - 1);
    const cut = before.lastIndexOf('/');
    if (cut < 0) {
      full = full.substring(idx + 3);
      break;
    }
    full = before.substring(0, cut) + full.substring(idx + 3);
  }
  return full;
}

/** 递归查找 .opf（listFileSync 非递归，手动下钻） */
function findOpfRecursive(dir: string, rel: string): string {
  const entries = fs.listFileSync(dir);
  for (const e of entries) {
    const childRel = rel ? rel + '/' + e : e;
    const childPath = dir + '/' + e;
    if (e.toLowerCase().endsWith('.opf')) {
      return childRel;
    }
    try {
      const st = fs.statSync(childPath);
      if (st.isDirectory()) {
        const found = findOpfRecursive(childPath, childRel);
        if (found) {
          return found;
        }
      }
    } catch (err) {
      // 忽略无法 stat 的条目
    }
  }
  return '';
}

/** 递归删除目录树 */
function removeTree(path: string): void {
  const entries = fs.listFileSync(path);
  for (const e of entries) {
    const childPath = path + '/' + e;
    const st = fs.statSync(childPath);
    if (st.isDirectory()) {
      removeTree(childPath);
    } else {
      fs.unlinkSync(childPath);
    }
  }
  fs.rmdirSync(path);
}

function findAllByTagLocal(root: HtmlNode, tags: string[], out: HtmlNode[]): void {
  for (const child of root.children) {
    if (child.isText) {
      continue;
    }
    const bare = child.tag.includes(':') ? child.tag.substring(child.tag.indexOf(':') + 1) : child.tag;
    if (tags.includes(child.tag) || tags.includes(bare)) {
      out.push(child);
    }
    findAllByTagLocal(child, tags, out);
  }
}

/** 解析 OPF：metadata + manifest + spine（spine.href 相对 OPF 所在目录） */
function parseOpf(opfText: string): OpfParsed {
  const root = parseHtml(opfText);
  let title = '';
  let author = '';
  const titles: HtmlNode[] = [];
  findAllByTagLocal(root, ['dc:title', 'title'], titles);
  if (titles.length > 0) {
    title = nodeText(titles[0]).trim();
  }
  const creators: HtmlNode[] = [];
  findAllByTagLocal(root, ['dc:creator', 'creator'], creators);
  if (creators.length > 0) {
    author = nodeText(creators[0]).trim();
  }

  const manifestMap: Map<string, ManifestItem> = new Map();
  const mNodes: HtmlNode[] = [];
  findAllByTagLocal(root, ['item'], mNodes);
  let ncxHref = '';
  let navHref = '';
  for (const n of mNodes) {
    const id = n.attr('id');
    const href = n.attr('href');
    const mt = n.attr('media-type');
    if (id && href) {
      manifestMap.set(id, { id: id, href: href, mediaType: mt });
      const mtL = mt.toLowerCase();
      const hrefL = href.toLowerCase();
      if (!ncxHref && (mtL.includes('ncx') || hrefL.endsWith('.ncx'))) {
        ncxHref = href;
      }
      // EPUB3：properties 含 nav 的 XHTML 即排版目录
      if (!navHref && n.attr('properties').toLowerCase().includes('nav')) {
        navHref = href;
      }
    }
  }

  const spine: SpineItem[] = [];
  const sNodes: HtmlNode[] = [];
  findAllByTagLocal(root, ['itemref'], sNodes);
  for (const n of sNodes) {
    const idref = n.attr('idref');
    if (!idref) {
      continue;
    }
    const mi = manifestMap.get(idref);
    if (!mi) {
      continue;
    }
    const mt = mi.mediaType.toLowerCase();
    if (mt && mt.indexOf('xml') < 0 && mt.indexOf('html') < 0) {
      continue; // 图片/样式跳过
    }
    spine.push({ idref: idref, href: mi.href.split('#')[0] });
  }
  const parsed: OpfParsed = { spine: spine, title: title, author: author, ncxHref: ncxHref, navHref: navHref };
  return parsed;
}

/** 归一化 EPUB 内部路径：去查询/锚点、逐段消解 ../、URL 解码、小写 */
function normalizePath(rel: string): string {
  let p = rel.split('#')[0].split('?')[0];
  const segs: string[] = [];
  for (const seg of p.split('/')) {
    if (!seg || seg === '.') {
      continue;
    }
    if (seg === '..') {
      segs.pop();
    } else {
      segs.push(seg);
    }
  }
  let out = segs.join('/');
  try {
    out = decodeURIComponent(out);
  } catch (e) {
    // 非法百分号编码，保留原样
  }
  return out.toLowerCase();
}

/** 解析 toc.ncx：navMap/navPoint 的 navLabel 文本 + content src → 归一化路径映射（key 相对解压根） */
function parseNcx(ncxText: string, ncxDir: string): Map<string, string> {
  const map: Map<string, string> = new Map();
  const root = parseHtml(ncxText);
  const pts: HtmlNode[] = [];
  findAllByTagLocal(root, ['navPoint', 'navpoint'], pts);
  for (const p of pts) {
    const labels: HtmlNode[] = [];
    findAllByTagLocal(p, ['navLabel', 'navlabel'], labels);
    const contents: HtmlNode[] = [];
    findAllByTagLocal(p, ['content'], contents);
    if (labels.length === 0 || contents.length === 0) {
      continue;
    }
    const title = nodeText(labels[0]).replace(/\s+/g, ' ').trim();
    const src = contents[0].attr('src');
    if (!title || !src) {
      continue;
    }
    const key = normalizePath(resolveRel(ncxDir, src));
    if (!map.has(key)) {
      map.set(key, title);
    }
  }
  return map;
}

/** 解析 EPUB3 nav.xhtml：nav[properties~=toc] 内 ol>li>a（或首个 ol）；key 相对解压根 */
function parseEpub3Nav(navText: string, navDir: string): Map<string, string> {
  const map: Map<string, string> = new Map();
  const root = parseHtml(navText);
  const navs: HtmlNode[] = [];
  findAllByTagLocal(root, ['nav'], navs);
  let target: HtmlNode | undefined = undefined;
  for (const n of navs) {
    if (n.attr('properties').toLowerCase().includes('toc')) {
      target = n;
      break;
    }
  }
  if (!target && navs.length > 0) {
    target = navs[0];
  }
  if (!target) {
    return map;
  }
  const anchors: HtmlNode[] = [];
  findAllByTagLocal(target, ['a'], anchors);
  for (const a of anchors) {
    const href = a.attr('href');
    const title = nodeText(a).replace(/\s+/g, ' ').trim();
    if (!href || !title || href.startsWith('#') || href.startsWith('javascript')) {
      continue;
    }
    const key = normalizePath(resolveRel(navDir, href));
    if (!map.has(key)) {
      map.set(key, title);
    }
  }
  return map;
}

/** XHTML → 纯文本（块级元素间补换行） */
function xhtmlToText(xhtml: string): string {
  const root = parseHtml(xhtml);
  const text = blockText(root);
  return cleanContent(text);
}

const BLOCK_TAGS: string[] = ['p', 'div', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'li', 'br',
  'blockquote', 'section', 'article', 'tr', 'td', 'figure', 'figcaption'];

function blockText(node: HtmlNode): string {
  if (node.isText) {
    return node.text;
  }
  let out = '';
  for (const child of node.children) {
    out += blockText(child);
    if (!child.isText && BLOCK_TAGS.includes(child.tag)) {
      out += '\n';
    }
  }
  return out;
}

/** 从 picker URI 导入 EPUB（正文解析入库，临时文件清理） */
export async function importEpubFromUri(uri: string, fileName: string,
  context: common.UIAbilityContext): Promise<Book> {
  const filesDir = context.filesDir;
  const workDir = filesDir + '/epub_' + Date.now();
  fs.mkdirSync(workDir, true);
  const zipPath = workDir + '/book.zip';
  // 1. 复制到沙箱
  const src = fs.openSync(uri, fs.OpenMode.READ_ONLY);
  try {
    const stat = fs.statSync(src.fd);
    if (stat.size > 50 * 1024 * 1024) {
      throw new Error('EPUB 超过 50MB');
    }
    const dst = fs.openSync(zipPath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
    try {
      fs.copyFileSync(src.fd, dst.fd);
    } finally {
      fs.closeSync(dst);
    }
  } finally {
    fs.closeSync(src);
  }
  // 2. 解压
  const extractDir = workDir + '/x';
  fs.mkdirSync(extractDir, true);
  await zlib.decompressFile(zipPath, extractDir);

  // 3. container.xml → OPF 路径
  let opfRel = '';
  const containerPath = extractDir + '/META-INF/container.xml';
  if (fs.accessSync(containerPath)) {
    const cText = readAllText(containerPath);
    const m = /full-path="([^"]+)"/.exec(cText);
    if (m) {
      opfRel = m[1];
    }
  }
  if (!opfRel) {
    opfRel = findOpfRecursive(extractDir, '');
  }
  if (!opfRel) {
    throw new Error('EPUB 缺少 OPF 清单');
  }
  const opfPath = extractDir + '/' + opfRel;
  const opfDir = opfRel.lastIndexOf('/') >= 0 ? opfRel.substring(0, opfRel.lastIndexOf('/')) : '';

  // 4. OPF → spine
  const parsed = parseOpf(readAllText(opfPath));
  if (parsed.spine.length === 0) {
    throw new Error('EPUB 无可读章节');
  }

  // 4.5 排版目录：toc.ncx（EPUB2）或 nav.xhtml（EPUB3）→ 真实章节标题映射
  let tocMap: Map<string, string> = new Map();
  if (parsed.ncxHref) {
    try {
      const ncxRel = resolveRel(opfDir, parsed.ncxHref);
      const ncxDir = ncxRel.lastIndexOf('/') >= 0 ? ncxRel.substring(0, ncxRel.lastIndexOf('/')) : '';
      tocMap = parseNcx(readAllText(extractDir + '/' + ncxRel), ncxDir);
    } catch (e) {
      hilog.warn(DOMAIN, 'HarmonyReader', 'ncx parse failed: %{public}s', `${e}`);
    }
  }
  if (tocMap.size === 0 && parsed.navHref) {
    try {
      const navRel = resolveRel(opfDir, parsed.navHref);
      const navDir = navRel.lastIndexOf('/') >= 0 ? navRel.substring(0, navRel.lastIndexOf('/')) : '';
      tocMap = parseEpub3Nav(readAllText(extractDir + '/' + navRel), navDir);
    } catch (e) {
      hilog.warn(DOMAIN, 'HarmonyReader', 'epub3 nav parse failed: %{public}s', `${e}`);
    }
  }
  const hasToc = tocMap.size >= 3;

  const db = DbHelper.getInstance();
  const guessed = guessNameAuthor('', fileName);
  const name = parsed.title ? parsed.title : guessed[0];
  const author = parsed.author ? parsed.author : guessed[1];

  const book = new Book();
  book.bookUrl = 'loc:' + fileName + ':' + Date.now();
  book.name = name;
  book.author = author;
  book.type = BOOK_TYPE_EPUB;
  book.origin = 'loc';
  book.originName = '本地书籍';
  book.textPath = uri;
  book.addTime = Date.now();
  book.latestChapterTime = Date.now();
  book.canUpdate = false;

  const chapters: BookChapter[] = [];
  const contents: string[] = [];
  const seenPath = new Set<string>();
  for (const item of parsed.spine) {
    const rel = resolveRel(opfDir, item.href);
    const path = extractDir + '/' + rel;
    if (!fs.accessSync(path)) {
      continue;
    }
    // 同一文档被 spine 引用多次（分卷续页）：只取一次，避免重复章节
    const key = normalizePath(rel);
    if (seenPath.has(key)) {
      continue;
    }
    seenPath.add(key);
    let text = '';
    try {
      text = xhtmlToText(readAllText(path));
    } catch (e) {
      hilog.warn(DOMAIN, 'HarmonyReader', 'epub chapter parse failed: %{public}s', `${e}`);
    }
    if (!text) {
      continue;
    }
    const tocTitle = tocMap.get(key);
    // 有排版目录时：不在目录里的短页（封面/版权/扉页等）不进章节列表
    if (hasToc && !tocTitle && text.length < 260) {
      continue;
    }
    const c = new BookChapter();
    c.title = tocTitle ? tocTitle : chapterTitleOf(item.href, chapters.length);
    c.index = chapters.length;
    c.bookUrl = book.bookUrl;
    chapters.push(c);
    contents.push(text);
  }
  if (chapters.length === 0) {
    throw new Error('EPUB 无可读章节');
  }
  book.totalChapterNum = chapters.length;
  book.latestChapterTitle = chapters[chapters.length - 1].title;

  await db.upsertBook(book);
  await db.saveChapters(book.bookUrl, chapters);
  for (let i = 0; i < contents.length; i++) {
    await db.saveChapterContent(book.bookUrl, i, contents[i]);
  }

  // 5. 清理临时解压目录（正文已入库）
  try {
    removeTree(workDir);
  } catch (e) {
    hilog.warn(DOMAIN, 'HarmonyReader', 'epub cleanup: %{public}s', `${e}`);
  }
  return book;
}

function chapterTitleOf(href: string, fallbackIndex: number): string {
  const base = href.substring(href.lastIndexOf('/') + 1);
  const dot = base.lastIndexOf('.');
  const stem = dot > 0 ? base.substring(0, dot) : base;
  const cleaned = decodeURIComponent(stem).replace(/[_]+/g, ' ').trim();
  if (cleaned.length >= 1 && cleaned.length <= 60) {
    return cleaned;
  }
  return `第 ${fallbackIndex + 1} 节`;
}
