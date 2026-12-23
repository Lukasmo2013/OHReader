/**
 * 统一设计语言 —— 「圆角 Dock + 液体玻璃」
 * 提供明暗两套调色板：渐变底色、玻璃填充/描边、强调色、文字色。
 * 所有页面共用，保证材质一致。
 */
export class UiPalette {
  // 页面渐变底色（三点线性）
  pageBgStart: string = '#EDF1F8';
  pageBgMid: string = '#F6F3EE';
  pageBgEnd: string = '#EEF4F0';
  // 背景光斑（营造玻璃折射氛围）
  blobA: string = 'rgba(31,111,235,0.16)';
  blobB: string = 'rgba(61,139,110,0.14)';
  blobC: string = 'rgba(224,169,74,0.12)';
  // 液体玻璃材质
  glassFill: string = 'rgba(255,255,255,0.55)';
  glassFillStrong: string = 'rgba(255,255,255,0.72)';
  glassStroke: string = 'rgba(255,255,255,0.65)';
  glassShadow: string = 'rgba(31,45,80,0.14)';
  // 文字与强调
  title: string = '#1C1C1E';
  sub: string = '#6B7280';
  accent: string = '#1F6FEB';
  accentSoft: string = '#6FA8FF';
  danger: string = '#D0443A';
  dangerSoft: string = '#E8836F';
  ok: string = '#3D8B6E';
  // 卡片
  cardFill: string = 'rgba(255,255,255,0.68)';
  // 半模态弹窗（bindSheet）实底——不透明，保证正文文字清晰可读
  sheetBg: string = '#F3F5FA';
  // Dock 选中项
  dockActive: string = 'rgba(31,111,235,0.16)';
  // Dock 液态玻璃材质（胶囊渐变 / 边缘高光 / 选中光胶囊）
  dockGradTop: string = 'rgba(255,255,255,0.78)';
  dockGradBottom: string = 'rgba(255,255,255,0.42)';
  dockEdgeGlow: string = 'rgba(255,255,255,0.85)';
  dockPillStart: string = '#3E8BFF';
  dockPillEnd: string = '#1F6FEB';
  dockPillGlow: string = 'rgba(31,111,235,0.38)';
}

export class Theme {
  static light(): UiPalette {
    return new UiPalette();
  }

  static dark(): UiPalette {
    const p = new UiPalette();
    p.pageBgStart = '#101318';
    p.pageBgMid = '#161A21';
    p.pageBgEnd = '#12151B';
    p.blobA = 'rgba(79,128,255,0.16)';
    p.blobB = 'rgba(64,178,138,0.12)';
    p.blobC = 'rgba(150,110,240,0.12)';
    p.glassFill = 'rgba(28,32,40,0.55)';
    p.glassFillStrong = 'rgba(30,34,42,0.75)';
    p.glassStroke = 'rgba(255,255,255,0.12)';
    p.glassShadow = 'rgba(0,0,0,0.45)';
    p.title = '#EDEDEF';
    p.sub = '#9AA1AC';
    p.accent = '#6FA8FF';
    p.accentSoft = '#4C7FE0';
    p.danger = '#FF6B61';
    p.dangerSoft = '#C7544B';
    p.ok = '#5FC79B';
    p.cardFill = 'rgba(34,38,46,0.66)';
    p.sheetBg = '#1A1E26';
    p.dockActive = 'rgba(111,168,255,0.20)';
    p.dockGradTop = 'rgba(46,52,64,0.72)';
    p.dockGradBottom = 'rgba(24,28,36,0.52)';
    p.dockEdgeGlow = 'rgba(255,255,255,0.30)';
    p.dockPillStart = '#7CA8FF';
    p.dockPillEnd = '#4C7FE0';
    p.dockPillGlow = 'rgba(111,168,255,0.45)';
    return p;
  }

  static palette(night: boolean): UiPalette {
    return night ? Theme.dark() : Theme.light();
  }

  // 统一圆角体系：大卡片 / Dock 胶囊 / 小控件
  static readonly R_CARD: number = 20;
  static readonly R_DOCK: number = 26;
  static readonly R_CHIP: number = 14;

  // 统一玻璃阴影
  static glassShadowOf(p: UiPalette): ShadowOptions {
    return { radius: 24, color: p.glassShadow, offsetY: 6 };
  }

  // ---- 统一液体玻璃模糊档位（v2.1.11：全部模糊引用命名档位，全站一处调）----
  static readonly BLUR_MICRO: number = 8;      // 微条（封面作者条等薄层）
  static readonly BLUR_SCRIM: number = 12;     // 全屏遮罩（抽屉背后压暗）
  static readonly BLUR_CARD: number = 20;      // 卡片/列表面
  static readonly BLUR_FLOAT: number = 24;     // 浮层（加载/提示气泡）
  static readonly BLUR_BAR: number = 30;       // 搜索栏/工具条
  static readonly BLUR_DOCK: number = 36;      // 阅读 Dock/详情页底栏
  static readonly BLUR_PANEL: number = 40;     // 抽屉/大面板
  static readonly BLUR_TABDOCK: number = 56;   // 底部主 Dock（TabDockBar）

  // ---- 统一动效时长（ms）：全站转场/翻页/浮层共用一套节奏 ----
  static readonly MS_PAGE: number = 280;     // 页面转场入场
  static readonly MS_PAGE_OUT: number = 220; // 页面转场出场
  static readonly MS_FLOAT: number = 180;    // 浮层显隐
  static readonly MS_TURN: number = 240;     // 翻页（覆盖）
  static readonly MS_TURN_FADE: number = 260;// 翻页（淡入）
  static readonly MS_SPRING: number = 340;   // Dock/弹性元素
}
