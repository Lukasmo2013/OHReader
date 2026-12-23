/**
 * 数据库封装 —— @kit.ArkData relationalStore（对应 Legado 的 Room）
 * 表：book_sources / books / chapters / chapter_content
 */
import { relationalStore } from '@kit.ArkData';
import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Book, BookChapter } from '../model/Book';
import { BookSource, BookListRule, BookInfoRule, TocRule, ContentRule } from '../model/BookSource';

const DOMAIN = 0x0000;
const DB_NAME = 'harmony_reader.db';
const STORE_VERSION = 1;

/** 失效书源统计行 */
export interface InvalidSourceRow {
  url: string;
  name: string;
  failCount: number;
  lastFailTime: number;
  checkedOk: number;   // -1 未检测 / 1 可用 / 0 不可用
}

export class DbHelper {
  private static instance: DbHelper | undefined = undefined;
  private store: relationalStore.RdbStore | undefined = undefined;
  private readyPromise: Promise<void>;
  private resolveReady: () => void = () => {
  };

  static getInstance(): DbHelper {
    if (!DbHelper.instance) {
      DbHelper.instance = new DbHelper();
    }
    return DbHelper.instance;
  }

  private constructor() {
    this.readyPromise = new Promise<void>((resolve) => {
      this.resolveReady = resolve;
    });
  }

  whenReady(): Promise<void> {
    return this.readyPromise;
  }

  async init(context: common.UIAbilityContext): Promise<void> {
    try {
      const config: relationalStore.StoreConfig = {
        name: DB_NAME,
        securityLevel: relationalStore.SecurityLevel.S1
      };
      const store = await relationalStore.getRdbStore(context, config);
      await this.createTables(store);
      this.store = store;
      this.resolveReady();
      hilog.info(DOMAIN, 'HarmonyReader', 'database ready');
    } catch (e) {
      hilog.error(DOMAIN, 'HarmonyReader', 'db init failed: %{public}s', JSON.stringify(e));
      // 失败也要放行，避免页面永久等待
      this.resolveReady();
    }
  }

  close(): void {
    if (this.store) {
      this.store.close();
      this.store = undefined;
    }
  }

  private async createTables(store: relationalStore.RdbStore): Promise<void> {
    await store.executeSql(
      'CREATE TABLE IF NOT EXISTS book_sources (' +
        'book_source_url TEXT PRIMARY KEY,' +
        'book_source_name TEXT,' +
        'book_source_group TEXT,' +
        'book_source_type INTEGER,' +
        'book_url_pattern TEXT,' +
        'custom_order INTEGER,' +
        'enabled INTEGER,' +
        'enabled_explore INTEGER,' +
        'header TEXT,' +
        'comment TEXT,' +
        'last_update_time INTEGER,' +
        'respond_time INTEGER,' +
        'weight INTEGER,' +
        'explore_url TEXT,' +
        'rule_explore TEXT,' +
        'search_url TEXT,' +
        'rule_search TEXT,' +
        'rule_book_info TEXT,' +
        'rule_toc TEXT,' +
        'rule_content TEXT,' +
        'fail_count INTEGER DEFAULT 0,' +
        'last_fail_time INTEGER DEFAULT 0,' +
        'checked_ok INTEGER DEFAULT -1)'
    );
    await store.executeSql(
      'CREATE TABLE IF NOT EXISTS books (' +
        'book_url TEXT PRIMARY KEY,' +
        'name TEXT,' +
        'author TEXT,' +
        'kind TEXT,' +
        'intro TEXT,' +
        'cover_url TEXT,' +
        'toc_url TEXT,' +
        'origin TEXT,' +
        'origin_name TEXT,' +
        'type INTEGER,' +
        'dur_chapter_index INTEGER,' +
        'dur_chapter_pos INTEGER,' +
        'dur_chapter_title TEXT,' +
        'dur_chapter_time INTEGER,' +
        'latest_chapter_title TEXT,' +
        'latest_chapter_time INTEGER,' +
        'total_chapter_num INTEGER,' +
        'can_update INTEGER,' +
        'book_order INTEGER,' +
        'add_time INTEGER,' +
        'text_path TEXT,' +
        'img_dir TEXT)'
    );
    await store.executeSql(
      'CREATE TABLE IF NOT EXISTS chapters (' +
        'book_url TEXT,' +
        'idx INTEGER,' +
        'title TEXT,' +
        'url TEXT,' +
        'base_url TEXT,' +
        'is_volume INTEGER,' +
        'is_vip INTEGER,' +
        'PRIMARY KEY (book_url, idx))'
    );
    await store.executeSql(
      'CREATE TABLE IF NOT EXISTS chapter_content (' +
        'book_url TEXT,' +
        'idx INTEGER,' +
        'content TEXT,' +
        'PRIMARY KEY (book_url, idx))'
    );
    // 旧库升级：补失效统计列（已存在则报错忽略）
    const migrations: string[] = [
      'ALTER TABLE book_sources ADD COLUMN fail_count INTEGER DEFAULT 0',
      'ALTER TABLE book_sources ADD COLUMN last_fail_time INTEGER DEFAULT 0',
      'ALTER TABLE book_sources ADD COLUMN checked_ok INTEGER DEFAULT -1',
      'ALTER TABLE books ADD COLUMN img_dir TEXT DEFAULT ""'
    ];
    for (const sql of migrations) {
      try {
        await store.executeSql(sql);
      } catch (e) {
        // 列已存在
      }
    }
  }

  // ---------------- 书源 ----------------

  async upsertBookSource(src: BookSource): Promise<void> {
    await this.whenReady();
    if (!this.store) {
      return;
    }
    const bucket: relationalStore.ValuesBucket = {
      'book_source_url': src.bookSourceUrl,
      'book_source_name': src.bookSourceName,
      'book_source_group': src.bookSourceGroup,
      'book_source_type': src.bookSourceType,
      'book_url_pattern': src.bookUrlPattern,
      'custom_order': src.customOrder,
      'enabled': src.enabled ? 1 : 0,
      'enabled_explore': src.enabledExplore ? 1 : 0,
      'header': src.header,
      'comment': src.bookSourceComment,
      'last_update_time': src.lastUpdateTime,
      'respond_time': src.respondTime,
      'weight': src.weight,
      'explore_url': src.exploreUrl,
      'rule_explore': src.ruleExplore ? JSON.stringify(src.ruleExplore) : '',
      'search_url': src.searchUrl,
      'rule_search': src.ruleSearch ? JSON.stringify(src.ruleSearch) : '',
      'rule_book_info': src.ruleBookInfo ? JSON.stringify(src.ruleBookInfo) : '',
      'rule_toc': src.ruleToc ? JSON.stringify(src.ruleToc) : '',
      'rule_content': src.ruleContent ? JSON.stringify(src.ruleContent) : ''
    };
    await this.store.insert('book_sources', bucket, relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
  }

  private rowToBookSource(resultSet: relationalStore.ResultSet): BookSource {
    const src = new BookSource();
    src.bookSourceUrl = (resultSet.getString(resultSet.getColumnIndex('book_source_url')) ?? '');
    src.bookSourceName = (resultSet.getString(resultSet.getColumnIndex('book_source_name')) ?? '');
    src.bookSourceGroup = (resultSet.getString(resultSet.getColumnIndex('book_source_group')) ?? '');
    src.bookSourceType = resultSet.getLong(resultSet.getColumnIndex('book_source_type'));
    src.bookUrlPattern = (resultSet.getString(resultSet.getColumnIndex('book_url_pattern')) ?? '');
    src.customOrder = resultSet.getLong(resultSet.getColumnIndex('custom_order'));
    src.enabled = resultSet.getLong(resultSet.getColumnIndex('enabled')) === 1;
    src.enabledExplore = resultSet.getLong(resultSet.getColumnIndex('enabled_explore')) === 1;
    src.header = (resultSet.getString(resultSet.getColumnIndex('header')) ?? '');
    src.bookSourceComment = (resultSet.getString(resultSet.getColumnIndex('comment')) ?? '');
    src.lastUpdateTime = resultSet.getLong(resultSet.getColumnIndex('last_update_time'));
    src.respondTime = resultSet.getLong(resultSet.getColumnIndex('respond_time'));
    src.weight = resultSet.getLong(resultSet.getColumnIndex('weight'));
    src.exploreUrl = (resultSet.getString(resultSet.getColumnIndex('explore_url')) ?? '');
    const je = resultSet.getString(resultSet.getColumnIndex('rule_explore'));
    if (je) {
      src.ruleExplore = JSON.parse(je) as BookListRule;
    }
    src.searchUrl = (resultSet.getString(resultSet.getColumnIndex('search_url')) ?? '');
    const rs = resultSet.getString(resultSet.getColumnIndex('rule_search'));
    if (rs) {
      src.ruleSearch = JSON.parse(rs) as BookListRule;
    }
    const rb = resultSet.getString(resultSet.getColumnIndex('rule_book_info'));
    if (rb) {
      src.ruleBookInfo = JSON.parse(rb) as BookInfoRule;
    }
    const rt = resultSet.getString(resultSet.getColumnIndex('rule_toc'));
    if (rt) {
      src.ruleToc = JSON.parse(rt) as TocRule;
    }
    const rc = resultSet.getString(resultSet.getColumnIndex('rule_content'));
    if (rc) {
      src.ruleContent = JSON.parse(rc) as ContentRule;
    }
    return src;
  }

  /** 仅更新启用开关（不覆盖失效统计列） */
  async setSourceEnabled(url: string, on: boolean): Promise<void> {
    await this.whenReady();
    if (!this.store) {
      return;
    }
    await this.store.executeSql(
      'UPDATE book_sources SET enabled = ? WHERE book_source_url = ?', [on ? 1 : 0, url]);
  }

  async getBookSources(): Promise<BookSource[]> {
    await this.whenReady();
    const list: BookSource[] = [];
    if (!this.store) {
      return list;
    }
    const predicates = new relationalStore.RdbPredicates('book_sources');
    predicates.orderByAsc('custom_order');
    const rs = await this.store.query(predicates);
    while (rs.goToNextRow()) {
      list.push(this.rowToBookSource(rs));
    }
    rs.close();
    return list;
  }

  async getBookSource(url: string): Promise<BookSource | undefined> {
    await this.whenReady();
    if (!this.store) {
      return undefined;
    }
    const predicates = new relationalStore.RdbPredicates('book_sources');
    predicates.equalTo('book_source_url', url);
    const rs = await this.store.query(predicates);
    let result: BookSource | undefined = undefined;
    if (rs.goToNextRow()) {
      result = this.rowToBookSource(rs);
    }
    rs.close();
    return result;
  }

  async deleteBookSource(url: string): Promise<void> {
    await this.whenReady();
    if (!this.store) {
      return;
    }
    const predicates = new relationalStore.RdbPredicates('book_sources');
    predicates.equalTo('book_source_url', url);
    await this.store.delete(predicates);
  }

  async clearBookSources(): Promise<void> {
    await this.whenReady();
    if (!this.store) {
      return;
    }
    await this.store.executeSql('DELETE FROM book_sources');
  }

  // ---------------- 书源失效统计 ----------------

  /** 搜索失败一次：失效次数 +1、记录失败时间、标记不可用 */
  async recordSourceFailure(url: string): Promise<void> {
    await this.whenReady();
    if (!this.store) {
      return;
    }
    await this.store.executeSql(
      'UPDATE book_sources SET fail_count = fail_count + 1, last_fail_time = ?, checked_ok = 0 ' +
      'WHERE book_source_url = ?', [Date.now(), url]);
  }

  /** 搜索成功：清零失效计数、标记可用 */
  async recordSourceSuccess(url: string): Promise<void> {
    await this.whenReady();
    if (!this.store) {
      return;
    }
    await this.store.executeSql(
      'UPDATE book_sources SET fail_count = 0, checked_ok = 1 WHERE book_source_url = ?', [url]);
  }

  /** 可用性检测结果落库（不改动 fail_count） */
  async markSourceChecked(url: string, ok: boolean): Promise<void> {
    await this.whenReady();
    if (!this.store) {
      return;
    }
    await this.store.executeSql(
      'UPDATE book_sources SET checked_ok = ? WHERE book_source_url = ?', [ok ? 1 : 0, url]);
  }

  /** 失效书源列表（fail_count>0 或检测不可用），按失效次数降序 */
  async getInvalidSources(): Promise<InvalidSourceRow[]> {
    await this.whenReady();
    const list: InvalidSourceRow[] = [];
    if (!this.store) {
      return list;
    }
    const rs = await this.store.querySql(
      'SELECT book_source_url, book_source_name, fail_count, last_fail_time, checked_ok ' +
      'FROM book_sources WHERE fail_count > 0 OR checked_ok = 0 ORDER BY fail_count DESC, last_fail_time DESC');
    while (rs.goToNextRow()) {
      const row: InvalidSourceRow = {
        url: rs.getString(rs.getColumnIndex('book_source_url')) ?? '',
        name: rs.getString(rs.getColumnIndex('book_source_name')) ?? '',
        failCount: rs.getLong(rs.getColumnIndex('fail_count')),
        lastFailTime: rs.getLong(rs.getColumnIndex('last_fail_time')),
        checkedOk: rs.getLong(rs.getColumnIndex('checked_ok'))
      };
      list.push(row);
    }
    rs.close();
    return list;
  }

  /** 失效记录重置（删除该书源或恢复可用时） */
  async clearSourceStats(url: string): Promise<void> {
    await this.whenReady();
    if (!this.store) {
      return;
    }
    await this.store.executeSql(
      'UPDATE book_sources SET fail_count = 0, last_fail_time = 0, checked_ok = -1 ' +
      'WHERE book_source_url = ?', [url]);
  }

  // ---------------- 书籍 ----------------

  async upsertBook(book: Book): Promise<void> {
    await this.whenReady();
    if (!this.store) {
      return;
    }
    const bucket: relationalStore.ValuesBucket = {
      'book_url': book.bookUrl,
      'name': book.name,
      'author': book.author,
      'kind': book.kind,
      'intro': book.intro,
      'cover_url': book.coverUrl,
      'toc_url': book.tocUrl,
      'origin': book.origin,
      'origin_name': book.originName,
      'type': book.type,
      'dur_chapter_index': book.durChapterIndex,
      'dur_chapter_pos': book.durChapterPos,
      'dur_chapter_title': book.durChapterTitle,
      'dur_chapter_time': book.durChapterTime,
      'latest_chapter_title': book.latestChapterTitle,
      'latest_chapter_time': book.latestChapterTime,
      'total_chapter_num': book.totalChapterNum,
      'can_update': book.canUpdate ? 1 : 0,
      'book_order': book.order,
      'add_time': book.addTime,
      'text_path': book.textPath,
      'img_dir': book.imgDir
    };
    await this.store.insert('books', bucket, relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
  }

  private rowToBook(row: relationalStore.ResultSet): Book {
    const b = new Book();
    b.bookUrl = (row.getString(row.getColumnIndex('book_url')) ?? '');
    b.name = (row.getString(row.getColumnIndex('name')) ?? '');
    b.author = (row.getString(row.getColumnIndex('author')) ?? '');
    b.kind = (row.getString(row.getColumnIndex('kind')) ?? '');
    b.intro = (row.getString(row.getColumnIndex('intro')) ?? '');
    b.coverUrl = (row.getString(row.getColumnIndex('cover_url')) ?? '');
    b.tocUrl = (row.getString(row.getColumnIndex('toc_url')) ?? '');
    b.origin = (row.getString(row.getColumnIndex('origin')) ?? '');
    b.originName = (row.getString(row.getColumnIndex('origin_name')) ?? '');
    b.type = row.getLong(row.getColumnIndex('type'));
    b.durChapterIndex = row.getLong(row.getColumnIndex('dur_chapter_index'));
    b.durChapterPos = row.getLong(row.getColumnIndex('dur_chapter_pos'));
    b.durChapterTitle = (row.getString(row.getColumnIndex('dur_chapter_title')) ?? '');
    b.durChapterTime = row.getLong(row.getColumnIndex('dur_chapter_time'));
    b.latestChapterTitle = (row.getString(row.getColumnIndex('latest_chapter_title')) ?? '');
    b.latestChapterTime = row.getLong(row.getColumnIndex('latest_chapter_time'));
    b.totalChapterNum = row.getLong(row.getColumnIndex('total_chapter_num'));
    b.canUpdate = row.getLong(row.getColumnIndex('can_update')) === 1;
    b.order = row.getLong(row.getColumnIndex('book_order'));
    b.addTime = row.getLong(row.getColumnIndex('add_time'));
    b.textPath = (row.getString(row.getColumnIndex('text_path')) ?? '');
    b.imgDir = (row.getString(row.getColumnIndex('img_dir')) ?? '');
    return b;
  }

  async getBooks(orderByAddTime: boolean = true): Promise<Book[]> {
    await this.whenReady();
    const list: Book[] = [];
    if (!this.store) {
      return list;
    }
    const predicates = new relationalStore.RdbPredicates('books');
    if (orderByAddTime) {
      predicates.orderByDesc('add_time');
    } else {
      predicates.orderByDesc('dur_chapter_time');
    }
    const rs = await this.store.query(predicates);
    while (rs.goToNextRow()) {
      list.push(this.rowToBook(rs));
    }
    rs.close();
    return list;
  }

  async getBook(bookUrl: string): Promise<Book | undefined> {
    await this.whenReady();
    if (!this.store) {
      return undefined;
    }
    const predicates = new relationalStore.RdbPredicates('books');
    predicates.equalTo('book_url', bookUrl);
    const rs = await this.store.query(predicates);
    let result: Book | undefined = undefined;
    if (rs.goToNextRow()) {
      result = this.rowToBook(rs);
    }
    rs.close();
    return result;
  }

  /** 递归删除目录树（沙箱清理用） */
  private removeTree(path: string): void {
    for (const e of fs.listFileSync(path)) {
      const child = path + '/' + e;
      if (fs.statSync(child).isDirectory()) {
        this.removeTree(child);
      } else {
        fs.unlinkSync(child);
      }
    }
    fs.rmdirSync(path);
  }

  async deleteBook(bookUrl: string): Promise<void> {
    await this.whenReady();
    if (!this.store) {
      return;
    }
    // 先清理 PDF 图片模式的页面图片目录（v2.1.11），再删库表
    const book = await this.getBook(bookUrl);
    if (book && book.imgDir) {
      try {
        this.removeTree(book.imgDir);
      } catch (e) {
        hilog.warn(DOMAIN, 'HarmonyReader', 'img dir cleanup: %{public}s', `${e}`);
      }
    }
    const p1 = new relationalStore.RdbPredicates('books');
    p1.equalTo('book_url', bookUrl);
    await this.store.delete(p1);
    const p2 = new relationalStore.RdbPredicates('chapters');
    p2.equalTo('book_url', bookUrl);
    await this.store.delete(p2);
    const p3 = new relationalStore.RdbPredicates('chapter_content');
    p3.equalTo('book_url', bookUrl);
    await this.store.delete(p3);
  }

  // ---------------- 章节 ----------------

  async saveChapters(bookUrl: string, chapters: BookChapter[]): Promise<void> {
    await this.whenReady();
    if (!this.store) {
      return;
    }
    const p = new relationalStore.RdbPredicates('chapters');
    p.equalTo('book_url', bookUrl);
    await this.store.delete(p);
    const rows: relationalStore.ValuesBucket[] = [];
    for (const c of chapters) {
      const bucket: relationalStore.ValuesBucket = {
        'book_url': bookUrl,
        'idx': c.index,
        'title': c.title,
        'url': c.url,
        'base_url': c.baseUrl,
        'is_volume': c.isVolume ? 1 : 0,
        'is_vip': c.isVip ? 1 : 0
      };
      rows.push(bucket);
    }
    if (rows.length > 0) {
      await this.store.batchInsert('chapters', rows);
    }
  }

  async getChapters(bookUrl: string): Promise<BookChapter[]> {
    await this.whenReady();
    const list: BookChapter[] = [];
    if (!this.store) {
      return list;
    }
    const predicates = new relationalStore.RdbPredicates('chapters');
    predicates.equalTo('book_url', bookUrl);
    predicates.orderByAsc('idx');
    const rs = await this.store.query(predicates);
    while (rs.goToNextRow()) {
      const c = new BookChapter();
      c.bookUrl = bookUrl;
      c.index = rs.getLong(rs.getColumnIndex('idx'));
      c.title = (rs.getString(rs.getColumnIndex('title')) ?? '');
      c.url = (rs.getString(rs.getColumnIndex('url')) ?? '');
      c.baseUrl = (rs.getString(rs.getColumnIndex('base_url')) ?? '');
      c.isVolume = rs.getLong(rs.getColumnIndex('is_volume')) === 1;
      c.isVip = rs.getLong(rs.getColumnIndex('is_vip')) === 1;
      list.push(c);
    }
    rs.close();
    return list;
  }

  async chapterCount(bookUrl: string): Promise<number> {
    await this.whenReady();
    if (!this.store) {
      return 0;
    }
    const rs = await this.store.querySql(
      'SELECT COUNT(*) AS c FROM chapters WHERE book_url = ?', [bookUrl]);
    let count = 0;
    if (rs.goToNextRow()) {
      count = rs.getLong(rs.getColumnIndex('c'));
    }
    rs.close();
    return count;
  }

  // ---------------- 正文缓存 ----------------

  async saveChapterContent(bookUrl: string, index: number, content: string): Promise<void> {
    await this.whenReady();
    if (!this.store) {
      return;
    }
    const bucket: relationalStore.ValuesBucket = {
      'book_url': bookUrl,
      'idx': index,
      'content': content
    };
    await this.store.insert('chapter_content', bucket, relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
  }

  async getChapterContent(bookUrl: string, index: number): Promise<string | undefined> {
    await this.whenReady();
    if (!this.store) {
      return undefined;
    }
    const rs = await this.store.querySql(
      'SELECT content FROM chapter_content WHERE book_url = ? AND idx = ?', [bookUrl, index]);
    let content: string | undefined = undefined;
    if (rs.goToNextRow()) {
      content = rs.getString(rs.getColumnIndex('content')) ?? undefined;
    }
    rs.close();
    return content;
  }
}
