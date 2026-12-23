/**
 * 用户偏好 —— @kit.ArkData preferences，存字号/行距/夜间模式/页边距等阅读配置
 */
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0x0000;
const STORE_NAME = 'reader_settings';

export class ReadSettings {
  fontSize: number = 20;        // fp
  lineHeight: number = 1.6;     // 倍数
  paragraphGap: number = 1;     // 段距：段间空行数 0紧凑/1标准/2宽松
  letterSpacing: number = 0;    // 字距 fp：0标准/0.5适中/1宽松/1.5疏朗
  nightMode: boolean = false;
  bgColor: string = '#F7F4EF';  // 默认纸质底色
  textColor: string = '#3B3B3B';
  paragraphIndent: boolean = true;
  // 翻页特效：'none' 无特效（瞬切） / 'cover' 覆盖推移 / 'fade' 淡入淡出
  pageTurnMode: string = 'none';
  // 阅读页状态栏/底部导航条是否显示（dock 设置内开关）
  systemBarVisible: boolean = true;
  // 自适应排版：合并被网站硬换行截断的段落、段间统一空行（默认开）
  adaptiveLayout: boolean = true;
  // 全局背景：'default' 默认液体玻璃渐变 / 'read' 复用阅读底色 / 'image' 自定义图片
  globalBgMode: string = 'default';
  globalBgImage: string = '';   // 图片模式的沙箱路径
  // 书架：无封面书自动生成渐变封面（默认开）；展示模式 'grid' 网格 / 'list' 按行
  autoCover: boolean = true;
  shelfLayout: string = 'grid';
  // 阅读页长按选文翻译（默认开）；目标语言 'zh-CN' 中文 / 'en' English / 'ja' 日本語
  translateEnabled: boolean = true;
  translateTargetLang: string = 'zh-CN';
}

const BG_PRESETS: string[] = ['#F7F4EF', '#FFFFFF', '#E8E2CE', '#E2EFE2', '#000000'];

export class Settings {
  private static instance: Settings | undefined = undefined;
  private prefs: preferences.Preferences | undefined = undefined;
  private cache: ReadSettings = new ReadSettings();

  static getInstance(): Settings {
    if (!Settings.instance) {
      Settings.instance = new Settings();
    }
    return Settings.instance;
  }

  async init(context: common.UIAbilityContext): Promise<void> {
    try {
      this.prefs = await preferences.getPreferences(context, STORE_NAME);
      this.cache.fontSize = await this.prefs.get('fontSize', 20) as number;
      this.cache.lineHeight = await this.prefs.get('lineHeight', 1.6) as number;
      this.cache.paragraphGap = await this.prefs.get('paragraphGap', 1) as number;
      this.cache.letterSpacing = await this.prefs.get('letterSpacing', 0) as number;
      this.cache.nightMode = await this.prefs.get('nightMode', false) as boolean;
      this.cache.bgColor = await this.prefs.get('bgColor', '#F7F4EF') as string;
      this.cache.textColor = await this.prefs.get('textColor', '#3B3B3B') as string;
      this.cache.paragraphIndent = await this.prefs.get('paragraphIndent', true) as boolean;
      this.cache.pageTurnMode = await this.prefs.get('pageTurnMode', 'none') as string;
      this.cache.systemBarVisible = await this.prefs.get('systemBarVisible', true) as boolean;
      this.cache.adaptiveLayout = await this.prefs.get('adaptiveLayout', true) as boolean;
      this.cache.globalBgMode = await this.prefs.get('globalBgMode', 'default') as string;
      this.cache.globalBgImage = await this.prefs.get('globalBgImage', '') as string;
      this.cache.autoCover = await this.prefs.get('autoCover', true) as boolean;
      this.cache.shelfLayout = await this.prefs.get('shelfLayout', 'grid') as string;
      this.cache.translateEnabled = await this.prefs.get('translateEnabled', true) as boolean;
      this.cache.translateTargetLang = await this.prefs.get('translateTargetLang', 'zh-CN') as string;
    } catch (e) {
      hilog.error(DOMAIN, 'HarmonyReader', 'settings init failed: %{public}s', JSON.stringify(e));
    }
  }

  get(): ReadSettings {
    return this.cache;
  }

  static bgPresets(): string[] {
    return BG_PRESETS;
  }

  async setFontSize(v: number): Promise<void> {
    this.cache.fontSize = v;
    await this.persist();
  }

  async setLineHeight(v: number): Promise<void> {
    this.cache.lineHeight = v;
    await this.persist();
  }

  async setParagraphGap(v: number): Promise<void> {
    this.cache.paragraphGap = v;
    await this.persist();
  }

  async setLetterSpacing(v: number): Promise<void> {
    this.cache.letterSpacing = v;
    await this.persist();
  }

  async setNightMode(on: boolean): Promise<void> {
    this.cache.nightMode = on;
    if (on && this.cache.bgColor !== '#000000') {
      this.cache.bgColor = '#000000';
      this.cache.textColor = '#B5B9C0';
    } else if (!on && this.cache.bgColor === '#000000') {
      this.cache.bgColor = '#F7F4EF';
      this.cache.textColor = '#3B3B3B';
    }
    await this.persist();
  }

  async setBgColor(bg: string, text: string): Promise<void> {
    this.cache.bgColor = bg;
    this.cache.textColor = text;
    await this.persist();
  }

  async setParagraphIndent(on: boolean): Promise<void> {
    this.cache.paragraphIndent = on;
    await this.persist();
  }

  async setPageTurnMode(mode: string): Promise<void> {
    this.cache.pageTurnMode = mode;
    await this.persist();
  }

  async setSystemBarVisible(on: boolean): Promise<void> {
    this.cache.systemBarVisible = on;
    await this.persist();
  }

  async setAdaptiveLayout(on: boolean): Promise<void> {
    this.cache.adaptiveLayout = on;
    await this.persist();
  }

  async setGlobalBgMode(mode: string): Promise<void> {
    this.cache.globalBgMode = mode;
    await this.persist();
  }

  async setGlobalBgImage(path: string): Promise<void> {
    this.cache.globalBgImage = path;
    await this.persist();
  }

  async setAutoCover(on: boolean): Promise<void> {
    this.cache.autoCover = on;
    await this.persist();
  }

  async setShelfLayout(mode: string): Promise<void> {
    this.cache.shelfLayout = mode;
    await this.persist();
  }

  async setTranslateEnabled(on: boolean): Promise<void> {
    this.cache.translateEnabled = on;
    await this.persist();
  }

  async setTranslateTargetLang(lang: string): Promise<void> {
    this.cache.translateTargetLang = lang;
    await this.persist();
  }

  private async persist(): Promise<void> {
    if (!this.prefs) {
      return;
    }
    await this.prefs.put('fontSize', this.cache.fontSize);
    await this.prefs.put('lineHeight', this.cache.lineHeight);
    await this.prefs.put('paragraphGap', this.cache.paragraphGap);
    await this.prefs.put('letterSpacing', this.cache.letterSpacing);
    await this.prefs.put('nightMode', this.cache.nightMode);
    await this.prefs.put('bgColor', this.cache.bgColor);
    await this.prefs.put('textColor', this.cache.textColor);
    await this.prefs.put('paragraphIndent', this.cache.paragraphIndent);
    await this.prefs.put('pageTurnMode', this.cache.pageTurnMode);
    await this.prefs.put('systemBarVisible', this.cache.systemBarVisible);
    await this.prefs.put('adaptiveLayout', this.cache.adaptiveLayout);
    await this.prefs.put('globalBgMode', this.cache.globalBgMode);
    await this.prefs.put('globalBgImage', this.cache.globalBgImage);
    await this.prefs.put('autoCover', this.cache.autoCover);
    await this.prefs.put('shelfLayout', this.cache.shelfLayout);
    await this.prefs.put('translateEnabled', this.cache.translateEnabled);
    await this.prefs.put('translateTargetLang', this.cache.translateTargetLang);
    await this.prefs.flush();
  }
}
