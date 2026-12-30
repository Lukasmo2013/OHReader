/**
 * 在线图书馆服务 —— 搜索 / 下载 / 导入书架三层，参考 Books 的 ZLibrarySource 结构，
 * 面向合法公开书源与用户自配有授权的书源；本项目不含任何书源与内容。
 *
 * 搜索：内置古腾堡 Gutendex（公共领域，EPUB/TXT 直链可下载）与 Open Library（公开书目）；
 *       另支持用户自定义 JSON / OPDS 书源（带账号鉴权头）。
 * 下载：http ARRAY_BUFFER 取二进制 → 写沙箱 → 复用本项目 importEpubFromUri / importLocalTxt 入库。
 */
import { http } from '@kit.NetworkKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { LibraryAccount, LibraryBook, LibraryFormat, LibrarySource,
  BUILTIN_SOURCES, LIB_SRC_GUTENDEX, LIB_SRC_OPENLIBRARY, LIB_SRC_CUSTOM } from './LibraryModel';
import { importEpubFromUri } from '../book/EpubImport';
import { importLocalTxt } from '../book/BookManager';
import { BOOK_TYPE_LOCAL_TXT } from '../model/Book';

const DOMAIN = 0x0000;
const CONNECT_TIMEOUT = 15000;
const READ_TIMEOUT = 45000;
const DEFAULT_UA = 'Mozilla/5.0 (Linux; HarmonyOS) AppleWebKit/537.36 OHReader/2.4.0';

/** 取文本响应（GET，支持自定义 header） */
async function fetchText(url: string, header: string = ''): Promise<string> {
  const req = http.createHttp();
  try {
    const headers: Record<string, Object> = { 'User-Agent': DEFAULT_UA };
    if (header) {
      try {
        const hrec = JSON.parse(header) as Record<string, string>;
        for (const k of Object.keys(hrec)) {
          headers[k] = hrec[k];
        }
      } catch (e) {
        // 忽略非法 header
      }
    }
    const resp = await req.request(url, {
      method: http.RequestMethod.GET,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: CONNECT_TIMEOUT,
      readTimeout: READ_TIMEOUT,
      usingCache: false,
      header: headers
    });
    if (resp.responseCode >= 200 && resp.responseCode < 400) {
      return `${resp.result}`;
    }
    throw new Error(`HTTP ${resp.responseCode}`);
  } finally {
    req.destroy();
  }
}

/** 取二进制响应（下载 EPUB/TXT/PDF） */
async function fetchBuffer(url: string, header: string = ''): Promise<ArrayBuffer> {
  const req = http.createHttp();
  try {
    const headers: Record<string, Object> = { 'User-Agent': DEFAULT_UA };
    if (header) {
      try {
        const hrec = JSON.parse(header) as Record<string, string>;
        for (const k of Object.keys(hrec)) {
          headers[k] = hrec[k];
        }
      } catch (e) {
        // 忽略非法 header
      }
    }
    const resp = await req.request(url, {
      method: http.RequestMethod.GET,
      expectDataType: http.HttpDataType.ARRAY_BUFFER,
      connectTimeout: CONNECT_TIMEOUT,
      readTimeout: READ_TIMEOUT,
      usingCache: false,
      header: headers
    });
    if (resp.responseCode >= 200 && resp.responseCode < 400) {
      if (resp.result instanceof ArrayBuffer) {
        return resp.result as ArrayBuffer;
      }
      if (resp.result instanceof Uint8Array) {
        return (resp.result as Uint8Array).buffer as ArrayBuffer;
      }
      throw new Error('响应不是二进制数据');
    }
    throw new Error(`HTTP ${resp.responseCode}`);
  } finally {
    req.destroy();
  }
}

function strOf(rec: Record<string, Object>, key: string): string {
  const v = rec[key];
  if (v === undefined || v === null) {
    return '';
  }
  return `${v}`;
}

function numOf(rec: Record<string, Object>, key: string): number {
  const v = rec[key];
  if (typeof v === 'number') {
    return v;
  }
  const s = strOf(rec, key);
  const n = Number(s);
  return isNaN(n) ? 0 : n;
}

/** 组装带账号鉴权的请求头：把当前启用账号的 token 合并进书源 header */
function mergeAuthHeader(src: LibrarySource, accounts: LibraryAccount[], activeId: string): string {
  const base: Record<string, string> = {};
  if (src.header) {
    try {
      const hrec = JSON.parse(src.header) as Record<string, string>;
      for (const k of Object.keys(hrec)) {
        base[k] = hrec[k];
      }
    } catch (e) {
      // 忽略
    }
  }
  const acc = accounts.find((a: LibraryAccount): boolean => a.id === activeId);
  if (acc && !base['Authorization']) {
    if (acc.token) {
      base['Authorization'] = acc.token.startsWith('Bearer ') || acc.token.startsWith('Basic ') ?
        acc.token : `Bearer ${acc.token}`;
    } else if (acc.email && acc.password) {
      // 账号 + 密码：HTTP Basic 鉴权
      const enc = new util.Base64Helper().encodeToStringSync(new util.TextEncoder().encodeInto(acc.email + ':' + acc.password));
      base['Authorization'] = `Basic ${enc}`;
    }
  }
  return Object.keys(base).length > 0 ? JSON.stringify(base) : '';
}

/** 替换书源 URL 中的 {kw} / {page} 占位符 */
function buildUrl(tpl: string, keyword: string, page: number): string {
  return tpl.replace(/\{kw\}/g, encodeURIComponent(keyword)).replace(/\{page\}/g, `${page}`);
}

/** 解析古腾堡 Gutendex 响应（公共领域，含 EPUB/TXT 直链） */
function parseGutendex(json: Object, sourceName: string): LibraryBook[] {
  const root = json as Record<string, Object>;
  const results = root['results'];
  if (!(results instanceof Array)) {
    return [];
  }
  const list: Object[] = results as Object[];
  const out: LibraryBook[] = [];
  for (const item of list) {
    const rec = item as Record<string, Object>;
    const title = strOf(rec, 'title');
    if (!title) {
      continue;
    }
    const authors = rec['authors'];
    let author = '';
    if (authors instanceof Array && authors.length > 0) {
      const a0 = authors[0] as Record<string, Object>;
      author = strOf(a0, 'name');
    }
    const formats = rec['formats'];
    const fList: LibraryFormat[] = [];
    let coverUrl = '';
    if (formats instanceof Object) {
      const fmap = formats as Record<string, Object>;
      const keys = Object.keys(fmap);
      for (const mime of keys) {
        const url = strOf(fmap, mime);
        if (!url) {
          continue;
        }
        if (mime.indexOf('image/jpeg') >= 0 || mime.indexOf('image/png') >= 0) {
          if (!coverUrl) {
            coverUrl = url;
          }
          continue;
        }
        let label = '';
        if (mime.indexOf('epub') >= 0) {
          label = 'EPUB';
        } else if (mime.indexOf('plain') >= 0 && mime.indexOf('html') < 0 && url.indexOf('readme') < 0) {
          label = 'TXT';
        } else if (mime.indexOf('pdf') >= 0) {
          label = 'PDF';
        }
        if (label && !fList.some((f: LibraryFormat): boolean => f.label === label)) {
          fList.push({ label, url, mime });
        }
      }
    }
    // 跳过仅含 readme 的有声书条目（无 EPUB/TXT 正文）
    if (fList.length === 0) {
      continue;
    }
    // 优先 EPUB > TXT > PDF
    const order: Record<string, number> = { 'EPUB': 0, 'TXT': 1, 'PDF': 2 };
    fList.sort((a: LibraryFormat, b: LibraryFormat): number => (order[a.label] ?? 9) - (order[b.label] ?? 9));
    const summaries = rec['summaries'];
    const intro = summaries instanceof Array && summaries.length > 0 ? `${summaries[0]}` : '';
    const langs = rec['languages'];
    const lang = langs instanceof Array && langs.length > 0 ? `${langs[0]}` : '';
    const b = new LibraryBook();
    b.id = strOf(rec, 'id');
    b.title = title;
    b.author = author;
    b.intro = intro;
    b.language = lang;
    b.formats = fList;
    b.sourceName = sourceName;
    b.sourceType = LIB_SRC_GUTENDEX;
    b.downloadCount = numOf(rec, 'download_count');
    out.push(b);
  }
  return out;
}

/** 解析 Open Library 响应（公开书目元数据；ia 字段给出 Internet Archive 可下载书） */
function parseOpenLibrary(json: Object, sourceName: string): LibraryBook[] {
  const root = json as Record<string, Object>;
  const docs = root['docs'];
  if (!(docs instanceof Array)) {
    return [];
  }
  const list: Object[] = docs as Object[];
  const out: LibraryBook[] = [];
  for (const item of list) {
    const rec = item as Record<string, Object>;
    const title = strOf(rec, 'title');
    if (!title) {
      continue;
    }
    const authors = rec['author_name'];
    const author = authors instanceof Array && authors.length > 0 ? `${authors[0]}` : '';
    const ia = rec['ia'];
    const iaId = ia instanceof Array && ia.length > 0 ? `${ia[0]}` : '';
    const fList: LibraryFormat[] = [];
    // 仅对公共领域（无版权限制标记且具 ia 标识）给出直链，避免指向受版权保护内容
    const access = strOf(rec, 'ebook_access');
    if (iaId && access !== 'restricted') {
      fList.push({
        label: 'TXT',
        url: `https://archive.org/download/${iaId}/${iaId}_djvu.txt`,
        mime: 'text/plain'
      });
    }
    const coverI = numOf(rec, 'cover_i');
    const b = new LibraryBook();
    b.id = strOf(rec, 'key');
    b.title = title;
    b.author = author;
    b.coverUrl = coverI > 0 ? `https://covers.openlibrary.org/b/id/${coverI}-M.jpg` : '';
    b.language = (rec['language'] instanceof Array && rec['language'].length > 0) ? `${(rec['language'] as Object[])[0]}` : '';
    b.formats = fList;
    b.sourceName = sourceName;
    b.sourceType = LIB_SRC_OPENLIBRARY;
    b.downloadCount = 0;
    out.push(b);
  }
  return out;
}

/** 解析自定义 JSON 书源（约定 results:[{title,author,cover,intro,formats:[{label,url}]}]） */
function parseCustomJson(json: Object, source: LibrarySource): LibraryBook[] {
  const root = json as Record<string, Object>;
  const items = root['results'] instanceof Array ? (root['results'] as Object[]) :
    (root['books'] instanceof Array ? (root['books'] as Object[]) : []);
  const base = source.url.split('/')[0] + '//' + (source.url.split('/')[2] || '');
  const out: LibraryBook[] = [];
  for (const item of items) {
    const rec = item as Record<string, Object>;
    const title = strOf(rec, 'title') || strOf(rec, 'name');
    if (!title) {
      continue;
    }
    const fList: LibraryFormat[] = [];
    const fmts = rec['formats'];
    if (fmts instanceof Array) {
      const flist: Object[] = fmts as Object[];
      for (const fi of flist) {
        const fr = fi as Record<string, Object>;
        let url = strOf(fr, 'url');
        if (url && url.startsWith('/')) {
          url = base + url;
        }
        if (url) {
          fList.push({ label: strOf(fr, 'label') || 'EPUB', url, mime: strOf(fr, 'mime') });
        }
      }
    }
    const b = new LibraryBook();
    b.id = strOf(rec, 'id') || title;
    b.title = title;
    b.author = strOf(rec, 'author');
    b.intro = strOf(rec, 'intro') || strOf(rec, 'description');
    let cover = strOf(rec, 'cover') || strOf(rec, 'coverUrl');
    if (cover.startsWith('/')) {
      cover = base + cover;
    }
    b.coverUrl = cover;
    b.formats = fList;
    b.sourceName = source.name;
    b.sourceType = LIB_SRC_CUSTOM;
    out.push(b);
  }
  return out;
}

/** 解析自定义 OPDS 1.2 XML（Atom entry / link rel=http://opds-spec.org/acquisition） */
function parseOpds(xml: string, source: LibrarySource): LibraryBook[] {
  const base = source.url.split('/')[0] + '//' + (source.url.split('/')[2] || '');
  const out: LibraryBook[] = [];
  const entries = xml.split(/<entry[\s>]/i).slice(1);
  for (const raw of entries) {
    const seg = raw.split(/<\/entry>/i)[0];
    const tm = /<title[^>]*>([\s\S]*?)<\/title>/i.exec(seg);
    const title = tm ? decodeXml(tm[1]).trim() : '';
    if (!title) {
      continue;
    }
    const am = /<author>[\s\S]*?<name[^>]*>([\s\S]*?)<\/name>/i.exec(seg);
    const author = am ? decodeXml(am[1]).trim() : '';
    const sm = /<summary[^>]*>([\s\S]*?)<\/summary>/i.exec(seg);
    const intro = sm ? decodeXml(sm[1]).trim() : '';
    const fList: LibraryFormat[] = [];
    const linkRe = /<link[^>]*href="([^"]+)"[^>]*>/gi;
    let lm: RegExpExecArray | null = null;
    while ((lm = linkRe.exec(seg)) !== null) {
      const tag = lm[0];
      const href = lm[1];
      if (tag.indexOf('opds-spec.org/acquisition') < 0 && tag.indexOf('rel="http://opds-spec.org/acquisition') < 0) {
        continue;
      }
      const typeM = /type="([^"]+)"/i.exec(tag);
      const mime = typeM ? typeM[1] : '';
      let label = 'EPUB';
      if (mime.indexOf('epub') >= 0) {
        label = 'EPUB';
      } else if (mime.indexOf('pdf') >= 0) {
        label = 'PDF';
      } else if (mime.indexOf('plain') >= 0) {
        label = 'TXT';
      }
      let url = href;
      if (url.startsWith('/')) {
        url = base + url;
      }
      if (url.startsWith('http')) {
        fList.push({ label, url, mime });
      }
    }
    const b = new LibraryBook();
    b.id = title;
    b.title = title;
    b.author = author;
    b.intro = intro;
    b.formats = fList;
    b.sourceName = source.name;
    b.sourceType = LIB_SRC_CUSTOM;
    out.push(b);
  }
  return out;
}

function decodeXml(s: string): string {
  return s.replace(/&amp;/g, '&').replace(/&lt;/g, '<').replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"').replace(/&apos;/g, "'").replace(/<[^>]+>/g, '').trim();
}

/** 聚合搜索：内置公开书源 + 用户自定义书源，逐源容错 */
export async function searchLibrary(keyword: string, page: number,
  customSources: LibrarySource[], accounts: LibraryAccount[], activeId: string): Promise<LibraryBook[]> {
  const kw = keyword.trim();
  if (!kw) {
    return [];
  }
  const sources: LibrarySource[] = [...BUILTIN_SOURCES, ...customSources.filter((s: LibrarySource): boolean => s.enabled)];
  const out: LibraryBook[] = [];
  for (const src of sources) {
    try {
      const url = buildUrl(src.url, kw, page);
      const header = mergeAuthHeader(src, accounts, activeId);
      const body = await fetchText(url, header);
      let books: LibraryBook[] = [];
      if (src.format === 'gutendex') {
        books = parseGutendex(JSON.parse(body) as Object, src.name);
      } else if (src.format === 'openlibrary') {
        books = parseOpenLibrary(JSON.parse(body) as Object, src.name);
      } else if (src.format === 'opds') {
        books = parseOpds(body, src);
      } else {
        books = parseCustomJson(JSON.parse(body) as Object, src);
      }
      out.push(...books);
    } catch (e) {
      hilog.warn(DOMAIN, 'HarmonyReader', 'library search failed (%{public}s): %{public}s',
        src.name, `${e}`);
    }
  }
  return out;
}

/** 下载阶段使用的鉴权头：按书名匹配自定义书源并合并当前账号 token（JSON 字符串） */
export function downloadHeaderFor(sourceName: string, customSources: LibrarySource[],
  accounts: LibraryAccount[], activeId: string): string {
  const src = customSources.find((s: LibrarySource): boolean => s.name === sourceName);
  if (!src) {
    return '';
  }
  return mergeAuthHeader(src, accounts, activeId);
}

/** 下载并导入书架：支持 EPUB / TXT，PDF 落到沙箱供后续打开 */
export async function downloadAndImport(book: LibraryBook, fmt: LibraryFormat,
  context: common.UIAbilityContext, header: string = ''): Promise<string> {
  const buf = await fetchBuffer(fmt.url, header);
  const dir = context.filesDir + '/library_downloads';
  try {
    if (!fs.accessSync(dir)) {
      fs.mkdirSync(dir, true);
    }
  } catch (e) {
    fs.mkdirSync(dir, true);
  }
  const safe = (book.title || '未命名').replace(/[\\/:*?"<>|]/g, '_').substring(0, 60);
  const ext = fmt.label.toLowerCase() === 'epub' ? 'epub' :
    (fmt.label.toLowerCase() === 'pdf' ? 'pdf' : 'txt');
  const filePath = `${dir}/${Date.now()}_${safe}.${ext}`;
  const fd = fs.openSync(filePath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
  try {
    fs.writeSync(fd.fd, buf);
  } finally {
    fs.closeSync(fd);
  }
  if (ext === 'epub') {
    await importEpubFromUri(filePath, `${safe}.epub`, context);
    return `${safe}.epub`;
  }
  if (ext === 'txt') {
    const decoder = new util.TextDecoder('utf-8', { ignoreBOM: true });
    const text = decoder.decodeToString(new Uint8Array(buf));
    await importLocalTxt(`${safe}.txt`, text, filePath, BOOK_TYPE_LOCAL_TXT, book.sourceName || '在线图书馆');
    return `${safe}.txt`;
  }
  // PDF 等暂仅保存文件，返回路径信息
  return `已保存 ${safe}.${ext}（${filePath}）`;
}
