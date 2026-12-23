/**
 * 书源数据模型 —— 字段对齐开源阅读(Legado) BookSource.kt / rule/*.kt
 * 一个书源 = 站点地址 + 搜索/详情/目录/正文四组规则
 */

/** ruleSearch / ruleExplore 共用的书籍列表规则 (BookListRule) */
export interface BookListRule {
  bookList?: string;
  name?: string;
  author?: string;
  intro?: string;
  kind?: string;
  lastChapter?: string;
  updateTime?: string;
  bookUrl?: string;
  coverUrl?: string;
  wordCount?: string;
  checkKeyWord?: string;
}

/** ruleBookInfo 详情页规则 */
export interface BookInfoRule {
  init?: string;
  name?: string;
  author?: string;
  intro?: string;
  kind?: string;
  lastChapter?: string;
  updateTime?: string;
  coverUrl?: string;
  tocUrl?: string;
  wordCount?: string;
}

/** ruleToc 目录规则 */
export interface TocRule {
  chapterList?: string;
  chapterName?: string;
  chapterUrl?: string;
  isVolume?: string;
  isVip?: string;
  nextTocUrl?: string;
}

/** ruleContent 正文规则 */
export interface ContentRule {
  content?: string;
  nextContentUrl?: string;
  sourceRegex?: string;
  replaceRegex?: string;
}

/** 书源类型，对齐 Legado BookType: 0 文本 1 音频 2 图片 */
export const SOURCE_TYPE_TEXT = 0;

export class BookSource {
  bookSourceUrl: string = '';           // 主键：站点根地址
  bookSourceName: string = '';
  bookSourceGroup: string = '';
  bookSourceType: number = SOURCE_TYPE_TEXT;
  bookUrlPattern: string = '';
  customOrder: number = 0;
  enabled: boolean = true;
  enabledExplore: boolean = true;
  header: string = '';
  bookSourceComment: string = '';
  lastUpdateTime: number = 0;
  respondTime: number = 180000;
  weight: number = 0;
  exploreUrl: string = '';
  ruleExplore: BookListRule | undefined = undefined;
  searchUrl: string = '';               // 例: /search?key={{key}}
  ruleSearch: BookListRule | undefined = undefined;
  ruleBookInfo: BookInfoRule | undefined = undefined;
  ruleToc: TocRule | undefined = undefined;
  ruleContent: ContentRule | undefined = undefined;
}

/** 搜索结果条目 */
export class BookInfoBean {
  name: string = '';
  author: string = '';
  intro: string = '';
  kind: string = '';
  lastChapter: string = '';
  coverUrl: string = '';
  bookUrl: string = '';                 // 详情页 URL
  tocUrl: string = '';
  origin: string = '';                  // 书源 bookSourceUrl
  originName: string = '';
  wordCount: string = '';
  updateTime: string = '';
}

/** 从任意 JSON 记录里安全取字符串 */
export function jsonStr(rec: Record<string, Object>, key: string): string {
  const v = rec[key];
  if (v === undefined || v === null) {
    return '';
  }
  if (typeof v === 'string') {
    return v;
  }
  if (typeof v === 'number' || typeof v === 'boolean') {
    return `${v}`;
  }
  return '';
}

function jsonBool(rec: Record<string, Object>, key: string, def: boolean): boolean {
  const v = rec[key];
  if (typeof v === 'boolean') {
    return v;
  }
  if (typeof v === 'number') {
    return v !== 0;
  }
  return def;
}

function jsonNum(rec: Record<string, Object>, key: string, def: number): number {
  const v = rec[key];
  if (typeof v === 'number') {
    return v;
  }
  if (typeof v === 'string') {
    const n = Number.parseFloat(v);
    return Number.isNaN(n) ? def : n;
  }
  return def;
}

function asRec(v: Object | undefined): Record<string, Object> | undefined {
  if (v === undefined || v === null) {
    return undefined;
  }
  if (typeof v === 'object') {
    return v as Record<string, Object>;
  }
  return undefined;
}

function parseBookListRule(rec: Record<string, Object> | undefined): BookListRule | undefined {
  if (!rec) {
    return undefined;
  }
  const rule: BookListRule = {
    bookList: jsonStr(rec, 'bookList') || undefined,
    name: jsonStr(rec, 'name') || undefined,
    author: jsonStr(rec, 'author') || undefined,
    intro: jsonStr(rec, 'intro') || undefined,
    kind: jsonStr(rec, 'kind') || undefined,
    lastChapter: jsonStr(rec, 'lastChapter') || undefined,
    updateTime: jsonStr(rec, 'updateTime') || undefined,
    bookUrl: jsonStr(rec, 'bookUrl') || undefined,
    coverUrl: jsonStr(rec, 'coverUrl') || undefined,
    wordCount: jsonStr(rec, 'wordCount') || undefined,
    checkKeyWord: jsonStr(rec, 'checkKeyWord') || undefined
  };
  return rule;
}

/** 解析 Legado 格式书源 JSON 对象 */
export function parseBookSourceJson(rec: Record<string, Object>): BookSource {
  const src = new BookSource();
  src.bookSourceUrl = jsonStr(rec, 'bookSourceUrl').trim();
  src.bookSourceName = jsonStr(rec, 'bookSourceName').trim();
  src.bookSourceGroup = jsonStr(rec, 'bookSourceGroup');
  src.bookSourceType = jsonNum(rec, 'bookSourceType', 0);
  src.bookUrlPattern = jsonStr(rec, 'bookUrlPattern');
  src.customOrder = jsonNum(rec, 'customOrder', 0);
  src.enabled = jsonBool(rec, 'enabled', true);
  src.enabledExplore = jsonBool(rec, 'enabledExplore', true);
  src.header = jsonStr(rec, 'header');
  src.bookSourceComment = jsonStr(rec, 'bookSourceComment');
  src.lastUpdateTime = jsonNum(rec, 'lastUpdateTime', Date.now());
  src.respondTime = jsonNum(rec, 'respondTime', 180000);
  src.weight = jsonNum(rec, 'weight', 0);
  src.exploreUrl = jsonStr(rec, 'exploreUrl');
  src.ruleExplore = parseBookListRule(asRec(rec['ruleExplore']));
  src.searchUrl = jsonStr(rec, 'searchUrl');
  src.ruleSearch = parseBookListRule(asRec(rec['ruleSearch']));
  src.ruleBookInfo = ((): BookInfoRule | undefined => {
    const r = asRec(rec['ruleBookInfo']);
    if (!r) {
      return undefined;
    }
    const rule: BookInfoRule = {
      init: jsonStr(r, 'init') || undefined,
      name: jsonStr(r, 'name') || undefined,
      author: jsonStr(r, 'author') || undefined,
      intro: jsonStr(r, 'intro') || undefined,
      kind: jsonStr(r, 'kind') || undefined,
      lastChapter: jsonStr(r, 'lastChapter') || undefined,
      updateTime: jsonStr(r, 'updateTime') || undefined,
      coverUrl: jsonStr(r, 'coverUrl') || undefined,
      tocUrl: jsonStr(r, 'tocUrl') || undefined,
      wordCount: jsonStr(r, 'wordCount') || undefined
    };
    return rule;
  })();
  src.ruleToc = ((): TocRule | undefined => {
    const r = asRec(rec['ruleToc']);
    if (!r) {
      return undefined;
    }
    const rule: TocRule = {
      chapterList: jsonStr(r, 'chapterList') || undefined,
      chapterName: jsonStr(r, 'chapterName') || undefined,
      chapterUrl: jsonStr(r, 'chapterUrl') || undefined,
      isVolume: jsonStr(r, 'isVolume') || undefined,
      isVip: jsonStr(r, 'isVip') || undefined,
      nextTocUrl: jsonStr(r, 'nextTocUrl') || undefined
    };
    return rule;
  })();
  src.ruleContent = ((): ContentRule | undefined => {
    const r = asRec(rec['ruleContent']);
    if (!r) {
      return undefined;
    }
    const rule: ContentRule = {
      content: jsonStr(r, 'content') || undefined,
      nextContentUrl: jsonStr(r, 'nextContentUrl') || undefined,
      sourceRegex: jsonStr(r, 'sourceRegex') || undefined,
      replaceRegex: jsonStr(r, 'replaceRegex') || undefined
    };
    return rule;
  })();
  return src;
}

/** 解析书源 JSON 文本（数组或单对象） */
export function parseBookSourceList(text: string): BookSource[] {
  const trimmed = text.trim();
  const list: BookSource[] = [];
  if (trimmed.startsWith('[')) {
    const arr = JSON.parse(trimmed) as Object[];
    for (const item of arr) {
      const rec = item as Record<string, Object>;
      const src = parseBookSourceJson(rec);
      if (src.bookSourceUrl) {
        list.push(src);
      }
    }
  } else if (trimmed.startsWith('{')) {
    const rec = JSON.parse(trimmed) as Record<string, Object>;
    const src = parseBookSourceJson(rec);
    if (src.bookSourceUrl) {
      list.push(src);
    }
  }
  return list;
}
