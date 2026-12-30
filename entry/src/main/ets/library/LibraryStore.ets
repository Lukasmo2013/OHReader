/**
 * 在线图书馆持久化 —— 账号与自定义书源保存在 @kit.ArkData preferences。
 * 账号令牌仅存本机，不上传；遵循「本项目不含任何书源与内容」的合规约定。
 */
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { LibraryAccount, LibrarySource } from './LibraryModel';

const DOMAIN = 0x0000;
const STORE_NAME = 'library_store';
const KEY_ACCOUNTS = 'accounts';
const KEY_SOURCES = 'sources';
const KEY_ACTIVE_ID = 'active_account_id';

export class LibraryStore {
  private static instance: LibraryStore | undefined = undefined;
  private prefs: preferences.Preferences | undefined = undefined;

  static getInstance(): LibraryStore {
    if (!LibraryStore.instance) {
      LibraryStore.instance = new LibraryStore();
    }
    return LibraryStore.instance;
  }

  async init(context: common.UIAbilityContext): Promise<void> {
    try {
      this.prefs = await preferences.getPreferences(context, STORE_NAME);
    } catch (e) {
      hilog.error(DOMAIN, 'HarmonyReader', 'library store init failed: %{public}s', JSON.stringify(e));
    }
  }

  private async getJson(key: string): Promise<string> {
    if (!this.prefs) {
      return '';
    }
    try {
      return await this.prefs.get(key, '') as string;
    } catch (e) {
      return '';
    }
  }

  private async putJson(key: string, val: string): Promise<void> {
    if (!this.prefs) {
      return;
    }
    try {
      await this.prefs.put(key, val);
      await this.prefs.flush();
    } catch (e) {
      hilog.warn(DOMAIN, 'HarmonyReader', 'library store save failed: %{public}s', JSON.stringify(e));
    }
  }

  async getAccounts(): Promise<LibraryAccount[]> {
    const raw = await this.getJson(KEY_ACCOUNTS);
    if (!raw) {
      return [];
    }
    try {
      const arr = JSON.parse(raw) as LibraryAccount[];
      return Array.isArray(arr) ? arr : [];
    } catch (e) {
      return [];
    }
  }

  async saveAccounts(accounts: LibraryAccount[]): Promise<void> {
    await this.putJson(KEY_ACCOUNTS, JSON.stringify(accounts));
  }

  async getActiveAccountId(): Promise<string> {
    return await this.getJson(KEY_ACTIVE_ID);
  }

  async setActiveAccountId(id: string): Promise<void> {
    await this.putJson(KEY_ACTIVE_ID, id);
  }

  async getSources(): Promise<LibrarySource[]> {
    const raw = await this.getJson(KEY_SOURCES);
    if (!raw) {
      return [];
    }
    try {
      const arr = JSON.parse(raw) as LibrarySource[];
      return Array.isArray(arr) ? arr : [];
    } catch (e) {
      return [];
    }
  }

  async saveSources(sources: LibrarySource[]): Promise<void> {
    await this.putJson(KEY_SOURCES, JSON.stringify(sources));
  }
}
