/**
 * 书架书籍模型 —— 对齐 Legado Book.kt 核心字段
 */
export const BOOK_TYPE_LOCAL_TXT = 10;   // 本地 TXT（Legado: 10）
export const BOOK_TYPE_EPUB = 11;        // 本地 EPUB
export const BOOK_TYPE_PDF_IMG = 12;     // 扫描/图片版 PDF：逐页渲染图片阅读
export const BOOK_TYPE_DOCX = 13;        // Word 文档：富文本 HTML（图片/表格）Web 阅读器
export const BOOK_TYPE_XLSX = 14;        // Excel 表格：xlsx 网格 / xls BIFF 提取 → HTML Web 阅读器
export const BOOK_TYPE_PPTX = 15;        // PPT 演示：pptx 逐页文本表格 / ppt 原子文本 → HTML Web 阅读器
export const BOOK_TYPE_WEB = 0;          // 网络书籍

/** Office 文档（Web 阅读器渲染）类型判定：13 docx / 14 xlsx / 15 pptx */
export function isOfficeHtmlBook(type: number): boolean {
  return type === BOOK_TYPE_DOCX || type === BOOK_TYPE_XLSX || type === BOOK_TYPE_PPTX;
}

/** 图片页占位正文前缀：img://<沙箱绝对路径>，阅读页按此前缀切换为 Image 渲染 */
export const IMG_PAGE_PREFIX = 'img://';

/** HTML 章节占位正文前缀：html://<沙箱绝对路径>，Word 阅读器按此前缀读取自包含 HTML 文件 */
export const HTML_PAGE_PREFIX = 'html://';

export class Book {
  bookUrl: string = '';                  // 主键：书籍详情页 URL（本地书为 fileId/name）
  name: string = '';
  author: string = '';
  kind: string = '';
  intro: string = '';
  coverUrl: string = '';
  tocUrl: string = '';                   // 目录页 URL
  origin: string = '';                   // 书源地址；本地书为 'loc'
  originName: string = '';
  type: number = BOOK_TYPE_WEB;
  durChapterIndex: number = 0;           // 上次阅读章节
  durChapterPos: number = 0;             // 章节内页码（页级进度）
  durChapterTitle: string = '';
  durChapterTime: number = 0;
  latestChapterTitle: string = '';
  latestChapterTime: number = 0;
  totalChapterNum: number = 0;
  canUpdate: boolean = true;
  order: number = 0;                     // 书架手动排序
  addTime: number = 0;
  textPath: string = '';                 // 本地 TXT 文件沙箱路径
  imgDir: string = '';                   // PDF 图片模式：页面图片目录（沙箱绝对路径）
}

/**
 * 章节模型 —— 对齐 Legado BookChapter.kt
 */
export class BookChapter {
  title: string = '';
  url: string = '';                      // 章节页 URL；本地书为 ''
  index: number = 0;
  isVolume: boolean = false;             // 卷名（无正文）
  baseUrl: string = '';                  // 拼接相对 URL 用
  bookUrl: string = '';
  isVip: boolean = false;
}
