/**
 * 书源管理与网络抓取 —— 对应 Legado AnalyzeUrl + BookSearch / BookInfo / Content 模块
 */
import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { util } from '@kit.ArkTS';
import { BookSource, BookInfoBean, parseBookSourceList } from '../model/BookSource';
import { BookChapter } from '../model/Book';
import { parseHtml, evalRuleOnNode, evalListRule, extractContent, applyReplaceRegex,
  applySourceRegex, stripJsTail } from '../analyze/RuleEngine';
import { findFirstAttr, nodeText, HtmlNode } from '../analyze/HtmlNode';
import { tryParseJson, jsonPathValues, jsonPathText, stringifyValue, interpolate } from '../analyze/JsonRule';
import { DbHelper } from '../common/DbHelper';
import { sanitizeForReading } from '../reader/ContentCleaner';

const DOMAIN = 0x0000;
const CONNECT_TIMEOUT = 15000;
const READ_TIMEOUT = 15000;

export class UrlParts {
  url: string = '';
  method: string = 'GET';
  body: string = '';
  charset: string = '';
}

/**
 * 解析 searchUrl/exploreUrl：
 *  - {{key}} 关键词占位（URL 编码）；{{page}} 页码
 *  - 支持 Legado 尾部选项语法 url,{'method':'post','body':'...','charset':'gbk'}
 *  - 相对地址自动补全站点根
 */
export function buildSearchUrlEx(src: BookSource, keyword: string, page: number = 1): UrlParts {
  const parts = new UrlParts();
  let raw = src.searchUrl;
  if (!raw) {
    return parts;
  }
  // 逗号选项段：取第一个逗号后以 { 开始的 JSON 选项
  let optJson = '';
  const ci = raw.indexOf(',{');
  if (ci > 0) {
    optJson = raw.substring(ci + 1);
    raw = raw.substring(0, ci);
  }
  if (optJson) {
    try {
      const opt = JSON.parse(optJson) as Record<string, Object>;
      const m = opt['method'];
      if (typeof m === 'string' && m.toUpperCase() === 'POST') {
        parts.method = 'POST';
      }
      const b = opt['body'];
      if (typeof b === 'string') {
        parts.body = b;
      }
      const cs = opt['charset'];
      if (typeof cs === 'string') {
        parts.charset = cs;
      }
    } catch (e) {
      // 非法选项 JSON，忽略
    }
  }
  const enc = encodeURIComponent(keyword);
  raw = raw.replace(/\{\{key\}\}/g, enc);
  raw = raw.replace(/\{\{page\}\}/g, `${page}`);
  parts.url = joinUrl(src.bookSourceUrl, raw);
  if (parts.body) {
    parts.body = parts.body.replace(/\{\{key\}\}/g, keyword).replace(/\{\{page\}\}/g, `${page}`);
  }
  return parts;
}

export function buildSearchUrl(src: BookSource, keyword: string): string {
  return buildSearchUrlEx(src, keyword, 1).url;
}

/** 相对 URL 补全 */
export function joinUrl(baseUrl: string, path: string): string {
  if (!path) {
    return baseUrl;
  }
  if (path.startsWith('http://') || path.startsWith('https://')) {
    return path;
  }
  if (path.startsWith('//')) {
    return 'https:' + path;
  }
  const m = /^(https?:\/\/[^/]+)/.exec(baseUrl);
  const origin = m ? m[1] : baseUrl;
  if (path.startsWith('/')) {
    return origin + path;
  }
  const dir = baseUrl.substring(0, baseUrl.lastIndexOf('/') + 1);
  // 处理 ../
  let full = dir + path;
  while (full.includes('../')) {
    const idx = full.indexOf('../');
    const before = full.substring(0, idx - 1);
    const cut = before.lastIndexOf('/');
    if (cut < 0) {
      break;
    }
    full = before.substring(0, cut) + full.substring(idx + 3);
  }
  return full;
}

const DEFAULT_UA = 'Mozilla/5.0 (Linux; Android 12; Pixel 6) AppleWebKit/537.36 (KHTML, like Gecko) ' +
  'Chrome/114.0.0.0 Mobile Safari/537.36';

/** 按指定编码解码字节流 */
function decodeBytes(buf: ArrayBuffer, enc: string): string {
  const norm = enc.toLowerCase().replace(/[^a-z0-9]/g, '');
  let name = 'utf-8';
  if (norm === 'gbk' || norm === 'gb2312' || norm === 'gb18030') {
    name = 'gbk';
  } else if (norm === 'big5') {
    name = 'big5';
  }
  try {
    const decoder = new util.TextDecoder(name);
    return decoder.decodeToString(new Uint8Array(buf));
  } catch (e) {
    const fallback = new util.TextDecoder('utf-8');
    return fallback.decodeToString(new Uint8Array(buf));
  }
}

/** 从 HTML 头部 meta 标签嗅探编码 */
function sniffMetaCharset(text: string): string {
  const m = /<meta[^>]+charset\s*=\s*["']?\s*([\w-]+)/i.exec(text.substring(0, 2048));
  return m ? m[1] : '';
}

/** HTTP GET/POST，返回文本（自动注入 UA/Referer，按响应头与 meta 自动识别 gbk 等编码） */
export async function httpFetch(url: string, header: string = '', method: string = 'GET',
  body: string = '', referer: string = '', charsetHint: string = ''): Promise<string> {
  const httpRequest = http.createHttp();
  try {
    const options: http.HttpRequestOptions = {
      method: method === 'POST' ? http.RequestMethod.POST : http.RequestMethod.GET,
      expectDataType: http.HttpDataType.ARRAY_BUFFER,
      connectTimeout: CONNECT_TIMEOUT,
      readTimeout: READ_TIMEOUT,
      usingCache: false
    };
    const headers: Record<string, Object> = {};
    if (header) {
      try {
        const hrec = JSON.parse(header) as Record<string, string>;
        for (const k of Object.keys(hrec)) {
          headers[k] = hrec[k];
        }
      } catch (e) {
        // header 不是 JSON，忽略
      }
    }
    // 大多数小说站点屏蔽无 UA 请求：缺省注入浏览器 UA
    let hasUA = false;
    for (const k of Object.keys(headers)) {
      if (k.toLowerCase() === 'user-agent') {
        hasUA = true;
        break;
      }
    }
    if (!hasUA) {
      headers['User-Agent'] = DEFAULT_UA;
    }
    if (referer && !headers['Referer']) {
      headers['Referer'] = referer;
    }
    if (method === 'POST' && body) {
      if (!headers['Content-Type']) {
        headers['Content-Type'] = 'application/x-www-form-urlencoded';
      }
      options.extraData = body;
    }
    options.header = headers;
    let resp: http.HttpResponse;
    try {
      resp = await httpRequest.request(url, options);
    } catch (e) {
      // ARRAY_BUFFER 模式异常时退回 STRING 模式再试一次（兼容个别机型/站点）
      options.expectDataType = http.HttpDataType.STRING;
      resp = await httpRequest.request(url, options);
    }
    if (resp.responseCode >= 200 && resp.responseCode < 400) {
      let buf: ArrayBuffer | undefined = undefined;
      if (resp.result instanceof ArrayBuffer) {
        buf = resp.result as ArrayBuffer;
      } else if (resp.result instanceof Uint8Array) {
        buf = (resp.result as Uint8Array).buffer as ArrayBuffer;
      } else if (typeof resp.result === 'string') {
        return resp.result as string;
      }
      if (!buf) {
        throw new Error(`HTTP ${resp.responseCode} 无响应体`);
      }
      // 编码优先级：书源 charset > Content-Type 头 > meta 嗅探 > UTF-8
      let enc = charsetHint;
      if (!enc) {
        const hrec = resp.header as Record<string, Object>;
        let ctype = '';
        for (const k of Object.keys(hrec)) {
          if (k.toLowerCase() === 'content-type') {
            ctype = `${hrec[k]}`;
            break;
          }
        }
        const m = /charset\s*=\s*([\w-]+)/i.exec(ctype);
        if (m) {
          enc = m[1];
        }
      }
      let text = decodeBytes(buf, enc || 'utf-8');
      if (!enc) {
        const meta = sniffMetaCharset(text);
        if (meta && meta.toLowerCase() !== 'utf-8') {
          text = decodeBytes(buf, meta);
        }
      }
      return text;
    }
    throw new Error(`HTTP ${resp.responseCode}`);
  } finally {
    httpRequest.destroy();
  }
}

/** HTTP GET，返回文本 */
export async function httpGet(url: string, header: string = '', referer: string = '',
  charsetHint: string = ''): Promise<string> {
  return httpFetch(url, header, 'GET', '', referer, charsetHint);
}

function jsonRule(r: string | undefined): boolean {
  return !!r && r.trim().startsWith('$');
}

/** 搜索结果解析（JSON 通道：响应体为 JSON 且 bookList 为 JSONPath） */
export function parseSearchResultJson(src: BookSource, json: Object, keyword: string): BookInfoBean[] {
  const rule = src.ruleSearch;
  if (!rule || !rule.bookList) {
    return [];
  }
  const items = jsonPathValues(json, rule.bookList);
  const list: BookInfoBean[] = [];
  for (const item of items) {
    const rec = item as Record<string, Object>;
    const bean = new BookInfoBean();
    if (rule.name) {
      bean.name = rule.name.trim().startsWith('$') ? jsonPathText(item, rule.name) :
        interpolate(rec, rule.name);
    }
    if (!bean.name) {
      bean.name = stringifyValue(item).substring(0, 50);
    }
    if (!bean.name) {
      continue;
    }
    if (rule.author) {
      bean.author = rule.author.trim().startsWith('$') ? jsonPathText(item, rule.author) :
        interpolate(rec, rule.author);
    }
    if (rule.intro) {
      bean.intro = applyReplaceRegex(interpolate(rec, rule.intro), undefined);
    }
    if (rule.kind) {
      bean.kind = interpolate(rec, rule.kind);
    }
    if (rule.lastChapter) {
      bean.lastChapter = interpolate(rec, rule.lastChapter);
    }
    if (rule.wordCount) {
      bean.wordCount = interpolate(rec, rule.wordCount);
    }
    if (rule.coverUrl) {
      bean.coverUrl = joinUrl(src.bookSourceUrl, interpolate(rec, rule.coverUrl));
    }
    let bookUrl = rule.bookUrl ? interpolate(rec, rule.bookUrl) : '';
    if (!bookUrl) {
      continue;
    }
    bean.bookUrl = joinUrl(src.bookSourceUrl, bookUrl);
    bean.origin = src.bookSourceUrl;
    bean.originName = src.bookSourceName;
    list.push(bean);
  }
  return list;
}

/** 详情解析（JSON 通道） */
export function parseBookInfoJson(src: BookSource, json: Object, bookUrl: string): BookInfoBean {
  const bean = new BookInfoBean();
  bean.bookUrl = bookUrl;
  bean.origin = src.bookSourceUrl;
  bean.originName = src.bookSourceName;
  const rule = src.ruleBookInfo;
  if (!rule) {
    return bean;
  }
  // init: "$.data" 先把根下钻一层
  let ctx: Object = json;
  if (rule.init && rule.init.trim().startsWith('$')) {
    const v = jsonPathValues(json, rule.init);
    if (v.length > 0) {
      ctx = v[0];
    }
  }
  const fields: (string | undefined)[][] = [
    ['name', rule.name], ['author', rule.author], ['intro', rule.intro], ['kind', rule.kind],
    ['lastChapter', rule.lastChapter], ['coverUrl', rule.coverUrl], ['wordCount', rule.wordCount],
  ];
  for (const f of fields) {
    const r = f[1];
    if (!r) {
      continue;
    }
    const val = r.trim().startsWith('$') ? jsonPathText(ctx, r) : interpolate(ctx as Record<string, Object>, r);
    const v = f[0] === 'coverUrl' ? joinUrl(bookUrl, val) : val;
    if (f[0] === 'name') {
      bean.name = v;
    } else if (f[0] === 'author') {
      bean.author = v;
    } else if (f[0] === 'intro') {
      bean.intro = v;
    } else if (f[0] === 'kind') {
      bean.kind = v;
    } else if (f[0] === 'lastChapter') {
      bean.lastChapter = v;
    } else if (f[0] === 'coverUrl') {
      bean.coverUrl = v;
    } else if (f[0] === 'wordCount') {
      bean.wordCount = v;
    }
  }
  if (rule.tocUrl) {
    const t = rule.tocUrl.trim().startsWith('$') ? jsonPathText(ctx, rule.tocUrl) :
      interpolate(ctx as Record<string, Object>, rule.tocUrl);
    bean.tocUrl = joinUrl(bookUrl, t);
  }
  if (!bean.tocUrl) {
    bean.tocUrl = bookUrl;
  }
  return bean;
}

/** 目录解析（JSON 通道） */
export function parseTocJson(src: BookSource, json: Object, tocUrl: string, bookUrl: string): BookChapter[] {
  const rule = src.ruleToc;
  if (!rule || !rule.chapterList) {
    return [];
  }
  const items = jsonPathValues(json, rule.chapterList);
  const chapters: BookChapter[] = [];
  for (const item of items) {
    const rec = item as Record<string, Object>;
    const c = new BookChapter();
    c.bookUrl = bookUrl;
    if (rule.chapterName) {
      c.title = applyReplaceRegex(
        rule.chapterName.trim().startsWith('$') ? jsonPathText(item, stripJsTail(rule.chapterName)) :
          interpolate(rec, stripJsTail(rule.chapterName)), undefined);
    }
    if (!c.title) {
      c.title = stringifyValue(item).substring(0, 80);
    }
    if (!c.title) {
      continue;
    }
    let url = rule.chapterUrl ? interpolate(rec, rule.chapterUrl) : '';
    if (url && url.trim().startsWith('$')) {
      url = jsonPathText(item, url);
    }
    c.url = url ? joinUrl(tocUrl, url) : tocUrl;
    c.baseUrl = tocUrl;
    chapters.push(c);
  }
  const uniq: BookChapter[] = [];
  const seen = new Set<string>();
  for (const c of chapters) {
    const key = c.title + '|' + c.url;
    if (!seen.has(key)) {
      seen.add(key);
      c.index = uniq.length;
      uniq.push(c);
    }
  }
  return uniq;
}

/** 正文解析（JSON 通道） */
export function parseContentJson(src: BookSource, json: Object): string {
  const rule = src.ruleContent;
  if (!rule || !rule.content) {
    return '';
  }
  const r = stripJsTail(rule.content).trim();
  let text = '';
  if (r.startsWith('$')) {
    const vals = jsonPathValues(json, r);
    text = vals.map((v: Object): string => stringifyValue(v)).join('\n');
  }
  if (rule.replaceRegex) {
    text = applyReplaceRegex(text, rule.replaceRegex);
  }
  return text.replace(/<br\s*\/?>/gi, '\n').trim();
}

/** 搜索结果解析 */
export function parseSearchResult(src: BookSource, html: string, keyword: string): BookInfoBean[] {
  const rule = src.ruleSearch;
  if (!rule || !rule.bookList) {
    return [];
  }
  // JSON API 书源：响应为 JSON 且规则为 JSONPath
  if (jsonRule(rule.bookList)) {
    const parsed = tryParseJson(html);
    if (parsed !== undefined) {
      return parseSearchResultJson(src, parsed, keyword);
    }
  }
  const root = parseHtml(html);
  const items = evalListRule(root, rule.bookList);
  const list: BookInfoBean[] = [];
  for (const item of items) {
    const bean = new BookInfoBean();
    if (rule.name) {
      bean.name = evalRuleOnNode(item, rule.name);
    }
    if (!bean.name) {
      bean.name = nodeText(item).trim().substring(0, 50);
    }
    if (!bean.name) {
      continue;
    }
    if (rule.author) {
      bean.author = evalRuleOnNode(item, rule.author);
    }
    if (rule.intro) {
      bean.intro = evalRuleOnNode(item, rule.intro);
    }
    if (rule.kind) {
      bean.kind = evalRuleOnNode(item, rule.kind);
    }
    if (rule.lastChapter) {
      bean.lastChapter = evalRuleOnNode(item, rule.lastChapter);
    }
    if (rule.coverUrl) {
      bean.coverUrl = evalRuleOnNode(item, rule.coverUrl);
    } else {
      bean.coverUrl = findFirstAttr(item, 'img', 'src') || findFirstAttr(item, 'img', 'data-src');
    }
    if (bean.coverUrl) {
      bean.coverUrl = joinUrl(src.bookSourceUrl, bean.coverUrl);
    }
    let bookUrl = '';
    if (rule.bookUrl) {
      bookUrl = evalRuleOnNode(item, rule.bookUrl);
    }
    if (!bookUrl) {
      bookUrl = findFirstAttr(item, 'a', 'href');
    }
    if (!bookUrl) {
      continue;
    }
    bean.bookUrl = joinUrl(src.bookSourceUrl, bookUrl);
    bean.origin = src.bookSourceUrl;
    bean.originName = src.bookSourceName;
    list.push(bean);
  }
  return list;
}

/** 多源并发搜索 */
export async function searchBooks(sources: BookSource[], keyword: string,
  onResult: (src: BookSource, books: BookInfoBean[], err: string) => void,
  timeoutMs: number = 0): Promise<void> {
  const start = Date.now();
  const tasks: Promise<void>[] = [];
  for (const src of sources) {
    if (!src.enabled || !src.searchUrl) {
      continue;
    }
    const task = (async (): Promise<void> => {
      try {
        const parts = buildSearchUrlEx(src, keyword, 1);
        if (!parts.url) {
          return;
        }
        const body = await httpFetch(parts.url, src.header, parts.method, parts.body, src.bookSourceUrl, parts.charset);
        const books = parseSearchResult(src, body, keyword);
        onResult(src, books, '');
      } catch (e) {
        hilog.warn(DOMAIN, 'HarmonyReader', 'search %{public}s failed: %{public}s',
          src.bookSourceName, `${e}`);
        onResult(src, [], `${e}`);
      }
    })();
    tasks.push(task);
  }
  await Promise.all(tasks);
}

/** 详情页：补全书籍信息并拿 tocUrl */
export function parseBookInfo(src: BookSource, html: string, bookUrl: string): BookInfoBean {
  const rule = src.ruleBookInfo;
  // JSON 通道
  if (rule && (jsonRule(rule.name) || jsonRule(rule.tocUrl) || jsonRule(rule.init))) {
    const parsed = tryParseJson(html);
    if (parsed !== undefined) {
      return parseBookInfoJson(src, parsed, bookUrl);
    }
  }
  const bean = new BookInfoBean();
  bean.bookUrl = bookUrl;
  bean.origin = src.bookSourceUrl;
  bean.originName = src.bookSourceName;
  const root = parseHtml(applySourceRegex(html, src.ruleContent ? src.ruleContent.sourceRegex : undefined));
  if (rule) {
    if (rule.name) {
      bean.name = evalRuleOnNode(root, rule.name);
    }
    if (rule.author) {
      bean.author = evalRuleOnNode(root, rule.author);
    }
    if (rule.intro) {
      bean.intro = evalRuleOnNode(root, rule.intro);
    }
    if (rule.kind) {
      bean.kind = evalRuleOnNode(root, rule.kind);
    }
    if (rule.lastChapter) {
      bean.lastChapter = evalRuleOnNode(root, rule.lastChapter);
    }
    if (rule.coverUrl) {
      bean.coverUrl = joinUrl(bookUrl, evalRuleOnNode(root, rule.coverUrl));
    }
    if (rule.tocUrl) {
      bean.tocUrl = joinUrl(bookUrl, evalRuleOnNode(root, rule.tocUrl));
    }
    if (rule.wordCount) {
      bean.wordCount = evalRuleOnNode(root, rule.wordCount);
    }
  }
  if (!bean.name) {
    const t = nodeText(root);
    const m = /<title[^>]*>([^<]+)<\/title>/i.exec(html);
    bean.name = m ? m[1].trim() : t.substring(0, 30);
  }
  if (!bean.tocUrl) {
    bean.tocUrl = bookUrl;
  }
  return bean;
}

/** 目录解析 */
export function parseToc(src: BookSource, html: string, tocUrl: string, bookUrl: string): BookChapter[] {
  const rule = src.ruleToc;
  if (!rule || !rule.chapterList) {
    return [];
  }
  // JSON 通道
  if (jsonRule(rule.chapterList)) {
    const parsed = tryParseJson(html);
    if (parsed !== undefined) {
      return parseTocJson(src, parsed, tocUrl, bookUrl);
    }
  }
  let listRule = rule.chapterList;
  let reverse = false;
  if (listRule.startsWith('-')) {
    reverse = true;
    listRule = listRule.substring(1);
  }
  const root = parseHtml(html);
  const items = evalListRule(root, listRule);
  const chapters: BookChapter[] = [];
  for (const item of items) {
    const c = new BookChapter();
    c.bookUrl = bookUrl;
    if (rule.chapterName) {
      c.title = evalRuleOnNode(item, rule.chapterName);
    }
    if (!c.title) {
      c.title = nodeText(item).trim();
    }
    if (!c.title) {
      continue;
    }
    let url = '';
    if (rule.chapterUrl) {
      url = evalRuleOnNode(item, rule.chapterUrl);
    }
    if (!url) {
      url = findFirstAttr(item, 'a', 'href');
    }
    c.url = url ? joinUrl(tocUrl, url) : tocUrl;
    c.baseUrl = tocUrl;
    c.isVolume = rule.isVolume ? evalRuleOnNode(item, rule.isVolume).length > 0 : false;
    chapters.push(c);
  }
  if (reverse) {
    chapters.reverse();
  }
  // 去重（同名同 URL）
  const uniq: BookChapter[] = [];
  const seen = new Set<string>();
  for (const c of chapters) {
    const key = c.title + '|' + c.url;
    if (!seen.has(key)) {
      seen.add(key);
      c.index = uniq.length;
      uniq.push(c);
    }
  }
  // 规则完全失配时：自动识别章节链接组（多数小说站目录同构）
  if (uniq.length === 0) {
    return guessTocLinks(root, tocUrl, bookUrl);
  }
  return uniq;
}

interface TocAnchor {
  node: HtmlNode;
  href: string;
  title: string;
}

/** 通用目录兜底：找出页面中「链接最密集的一组」作为章节列表 */
function guessTocLinks(root: HtmlNode, tocUrl: string, bookUrl: string): BookChapter[] {
  const anchors: TocAnchor[] = [];
  const collect = (n: HtmlNode): void => {
    for (const ch of n.children) {
      if (ch.isText) {
        continue;
      }
      if (ch.tag === 'a') {
        const href = ch.attr('href');
        const title = nodeText(ch).trim();
        if (href && title && !href.startsWith('javascript') && !href.startsWith('#') &&
          !href.startsWith('mailto')) {
          anchors.push({ node: ch, href: href, title: title });
        }
      }
      collect(ch);
    }
  };
  collect(root);
  if (anchors.length < 5) {
    return [];
  }
  // 容器分组：a 的父级若本身含多个 a 则取父级；若 a 在 li/dd 内则取祖父级
  const groups = new Map<HtmlNode, TocAnchor[]>();
  for (const a of anchors) {
    let container: HtmlNode | undefined = a.node.parent;
    if (container && container.tag === 'li' || container && container.tag === 'dd') {
      container = container.parent;
    }
    if (!container) {
      container = a.node.parent;
    }
    if (!container) {
      continue;
    }
    const arr = groups.get(container);
    if (arr) {
      arr.push(a);
    } else {
      groups.set(container, [a]);
    }
  }
  let best: TocAnchor[] = [];
  groups.forEach((arr: TocAnchor[]): void => {
    if (arr.length > best.length) {
      best = arr;
    }
  });
  if (best.length < 5) {
    return [];
  }
  const chapters: BookChapter[] = [];
  const seen = new Set<string>();
  for (const a of best) {
    const key = a.title + '|' + a.href;
    if (seen.has(key)) {
      continue;
    }
    seen.add(key);
    const c = new BookChapter();
    c.bookUrl = bookUrl;
    c.title = a.title;
    c.url = joinUrl(tocUrl, a.href);
    c.baseUrl = tocUrl;
    c.index = chapters.length;
    chapters.push(c);
  }
  return chapters;
}

/** 最近一次正文抓取失败原因（供阅读页提示卡显示具体错误） */
let lastContentError = '';

export function getLastContentError(): string {
  return lastContentError;
}

/** 正文抓取（含缓存） */
export async function getChapterContent(src: BookSource, bookUrl: string, chapter: BookChapter): Promise<string> {
  const db = DbHelper.getInstance();
  const cached = await db.getChapterContent(bookUrl, chapter.index);
  if (cached) {
    // 旧缓存可能含 <br> 等残留，统一净化后返回
    return sanitizeForReading(cached);
  }
  const startUrl = chapter.url || chapter.baseUrl;
  let content = '';
  let lastErr = '';
  // 首选章节 url 抓取；失败或空时回退目录页 url 再试一轮
  const starts: string[] = [startUrl];
  if (chapter.baseUrl && chapter.baseUrl !== startUrl) {
    starts.push(chapter.baseUrl);
  }
  for (const start of starts) {
    let url = start;
    let referer = chapter.baseUrl || bookUrl;
    try {
      for (let hop = 0; hop < 5; hop++) {
        const html = await httpGet(url, src.header, referer);
        referer = url;
        const rule = src.ruleContent;
        // JSON API 书源正文
        if (rule && rule.content && jsonRule(rule.content)) {
          const parsedJson = tryParseJson(html);
          if (parsedJson !== undefined) {
            const jc = parseContentJson(src, parsedJson);
            if (jc) {
              content += (content ? '\n' : '') + jc;
            }
            break;
          }
        }
        const parsed = parseHtml(applySourceRegex(html, rule ? rule.sourceRegex : undefined));
        const part = rule && rule.content
          ? extractContent(parsed, rule.content)
          : extractContent(parsed, 'tag@body');
        content += (content ? '\n' : '') + part;
        // 正文分页
        const next = rule && rule.nextContentUrl ? evalRuleOnNode(parsed, rule.nextContentUrl) : '';
        if (!next) {
          break;
        }
        url = joinUrl(url, next);
      }
    } catch (e) {
      lastErr = `${e}`;
      hilog.warn(DOMAIN, 'HarmonyReader', 'getChapterContent %{public}s failed: %{public}s', url, lastErr);
      continue;
    }
    if (content.trim()) {
      break;
    }
  }
  content = applyReplaceRegex(content, src.ruleContent ? src.ruleContent.replaceRegex : undefined);
  // 入库前统一净化：<br> 残留、HTML 实体、脚本碎片、广告行不落缓存
  content = sanitizeForReading(content);
  if (content) {
    await db.saveChapterContent(bookUrl, chapter.index, content);
    lastContentError = '';
  } else {
    lastContentError = lastErr || '规则未匹配到正文（站点结构可能已变化）';
  }
  return content;
}

/** 抓取章节正文：为空或失败时自动重试（最多 3 次），成功即缓存 */
export async function ensureChapterContent(src: BookSource, bookUrl: string, chapter: BookChapter): Promise<string> {
  for (let attempt = 0; attempt < 3; attempt++) {
    try {
      const content = await getChapterContent(src, bookUrl, chapter);
      if (content && content.trim()) {
        return content;
      }
    } catch (e) {
      hilog.warn(DOMAIN, 'HarmonyReader', 'ensureChapterContent retry %{public}d: %{public}s',
        attempt, `${e}`);
    }
  }
  return '';
}

/** 批量下载全书正文（并发 3），onProgress 回报进度，isCancelled 为真时中断（后台下载退出即停），返回成功章节数 */
export async function downloadBookChapters(src: BookSource, bookUrl: string, chapters: BookChapter[],
  onProgress: (done: number, total: number) => void, isCancelled?: () => boolean): Promise<number> {
  const db = DbHelper.getInstance();
  const total = chapters.length;
  let done = 0;
  let ok = 0;
  let next = 0;
  const workerCount = Math.min(3, total);
  const workers: Promise<void>[] = [];
  for (let w = 0; w < workerCount; w++) {
    workers.push((async (): Promise<void> => {
      while (true) {
        if (isCancelled && isCancelled()) {
          break;
        }
        const i = next;
        next++;
        if (i >= total) {
          break;
        }
        const c = chapters[i];
        if (c.isVolume) {
          done++;
          onProgress(done, total);
          continue;
        }
        try {
          const cached = await db.getChapterContent(bookUrl, c.index);
          if (cached && cached.trim()) {
            ok++;
          } else {
            const content = await getChapterContent(src, bookUrl, c);
            if (content && content.trim()) {
              ok++;
            }
          }
        } catch (e) {
          // 单章失败跳过，继续其余章节
        }
        done++;
        onProgress(done, total);
      }
    })());
  }
  await Promise.all(workers);
  return ok;
}

/** 书源导入（URL 或 JSON 文本） */
export async function importBookSources(input: string): Promise<number> {
  const trimmed = input.trim();
  let text = trimmed;
  if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
    text = await httpGet(trimmed);
  }
  // Legado 书源分享常用 base64 编码
  const looksJson = text.trim().startsWith('[') || text.trim().startsWith('{');
  if (!looksJson) {
    try {
      text = base64DecodeUtf8(text.trim());
    } catch (e) {
      // 保持原文
    }
  }
  const list = parseBookSourceList(text);
  const db = DbHelper.getInstance();
  let count = 0;
  for (const src of list) {
    if (src.bookSourceType !== 0) {
      continue; // 仅文本源
    }
    await db.upsertBookSource(src);
    count++;
  }
  return count;
}

/** base64 -> UTF-8 字符串（@kit.ArkTS util） */
function base64DecodeUtf8(s: string): string {
  const helper = new util.Base64Helper();
  const bytes = helper.decodeSync(s);
  const decoder = new util.TextDecoder();
  return decoder.decodeToString(bytes);
}
