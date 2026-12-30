/**
 * 在线图书馆（书城）数据模型 —— 参考 Books 的账号 / 搜索 / 下载三层结构，
 * 面向合法公开书源（古腾堡公共领域书库 / Open Library / 自定义 OPDS 或 JSON 书源）。
 * 本项目不含任何书源与内容，仅提供书城框架，用户自行接入有权访问的来源。
 */

/** 书城书源类型 */
export const LIB_SRC_GUTENDEX: string = 'gutendex';      // 古腾堡计划（公共领域，免登录）
export const LIB_SRC_OPENLIBRARY: string = 'openlibrary'; // Open Library（公开元数据，免登录）
export const LIB_SRC_CUSTOM: string = 'custom';           // 用户自定义书源（OPDS / JSON，可带账号鉴权）

/** 在线书城账号（用于需要鉴权的自定义书源；公开书源无需账号） */
export class LibraryAccount {
  id: string = '';           // 唯一标识
  name: string = '';         // 显示名
  email: string = '';        // 账号/邮箱（鉴权用户名）
  password: string = '';     // 密码（Basic 鉴权用，仅本地保存）
  token: string = '';        // 访问令牌 / API Key（优先于密码，仅本地保存）
  sourceUrl: string = '';    // 绑定的书源地址（空=通用）
  active: boolean = false;   // 当前启用
}

/** 自定义在线书源配置（OPDS 或 JSON 搜索接口） */
export class LibrarySource {
  id: string = '';
  name: string = '';
  url: string = '';          // 搜索接口 URL，用 {kw} 与 {page} 作占位符
  format: string = 'json';   // 'json' | 'opds'
  header: string = '';       // 额外请求头 JSON（如 Authorization）
  enabled: boolean = true;
}

/** 书城搜索结果（标准化，与书源格式解耦） */
export class LibraryBook {
  id: string = '';           // 书源内唯一 ID
  title: string = '';
  author: string = '';
  coverUrl: string = '';
  intro: string = '';
  language: string = '';
  formats: LibraryFormat[] = [];  // 可下载格式列表
  sourceName: string = '';
  sourceType: string = '';
  downloadCount: number = 0;
}

/** 单个可下载格式 */
export class LibraryFormat {
  label: string = '';        // 'EPUB' / 'TXT' / 'PDF'
  url: string = '';          // 下载直链（相对地址由服务层补全）
  mime: string = '';
}

/** 下载任务状态 */
export const DL_QUEUED: string = 'queued';
export const DL_DOWNLOADING: string = 'downloading';
export const DL_IMPORTING: string = 'importing';
export const DL_DONE: string = 'done';
export const DL_ERROR: string = 'error';

export class LibraryDownloadTask {
  id: string = '';
  bookTitle: string = '';
  formatLabel: string = '';
  url: string = '';
  state: string = DL_QUEUED;
  percent: number = 0;
  error: string = '';
  bookName: string = '';     // 导入书架后的书名
}

/** 默认内置的合法公开书源说明 */
export const BUILTIN_SOURCES: LibrarySource[] = [
  {
    id: 'builtin_gutendex',
    name: '古腾堡计划（公共领域）',
    url: 'https://gutendex.com/books/?search={kw}&page={page}',
    format: 'gutendex',
    header: '',
    enabled: true
  },
  {
    id: 'builtin_openlibrary',
    name: 'Open Library（公开书目）',
    url: 'https://openlibrary.org/search.json?q={kw}&page={page}',
    format: 'openlibrary',
    header: '',
    enabled: true
  }
];
