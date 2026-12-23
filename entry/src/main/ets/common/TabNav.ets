/**
 * Dock 三页（书架 / 搜索 / 我的）导航 —— 以左右滑动切换为核心
 * 顺序：Index(书架,0) → SearchPage(1) → MyPage(2)
 * 所有切换统一 replaceUrl：路由栈恒为一层 tab（+ 其上详情页），
 * 左右滑动与点击 dock 得到完全一致、可预期的切换体验。
 * navDirection 记录最近一次切换方向（'next' | 'prev' | 'none'），
 * 供各页 pageTransition() 决定页面从哪侧滑入/滑出。
 */
import { router } from '@kit.ArkUI';

const TAB_URLS: string[] = [
  'pages/Index',
  'pages/SearchPage',
  'pages/MyPage'
];

// 最近一次 tab 切换方向；新页 onPageShow 时复位为 'none'
let navDirection: string = 'none';

export function getNavDirection(): string {
  return navDirection;
}

export function resetNavDirection(): void {
  navDirection = 'none';
}

// 转场水平位移（vp）：pageTransition() 体内只允许转场组件语法，
// 方向计算收敛到这两个函数，供各页 translate 参数调用。
const SLIDE_DX: number = 300;

/** 新页滑入起点 x 偏移：'next' 从右侧进入，'prev' 从左侧进入，中性为 0（原地淡入） */
export function tabEnterDx(): number {
  if (navDirection === 'next') {
    return SLIDE_DX;
  }
  if (navDirection === 'prev') {
    return -SLIDE_DX;
  }
  return 0;
}

/** 旧页滑出终点 x 偏移：与进入方向同侧跟随，形成“推屏”观感 */
export function tabExitDx(): number {
  if (navDirection === 'next') {
    return -SLIDE_DX;
  }
  if (navDirection === 'prev') {
    return SLIDE_DX;
  }
  return 0;
}

/** 当前页在 Dock 序列中的下标，不在序列返回 -1 */
export function tabIndexOf(url: string): number {
  const clean = url.split('?')[0];
  const path = clean.startsWith('pages/') ? clean : 'pages/' + clean.replace(/^\//, '');
  return TAB_URLS.indexOf(path);
}

/** 页面向左滑 → 切换到下一个 Dock 页（循环：最右端「我的」再滑回到「书架」） */
export function swipeToNextTab(curUrl: string): void {
  const i = tabIndexOf(curUrl);
  if (i < 0) {
    return;
  }
  navDirection = 'next';
  router.replaceUrl({ url: TAB_URLS[(i + 1) % TAB_URLS.length] });
}

/** 页面向右滑 → 切换到上一个 Dock 页（循环：最左端「书架」再滑到「我的」） */
export function swipeToPrevTab(curUrl: string): void {
  const i = tabIndexOf(curUrl);
  if (i < 0) {
    return;
  }
  navDirection = 'prev';
  router.replaceUrl({ url: TAB_URLS[(i + TAB_URLS.length - 1) % TAB_URLS.length] });
}

// Dock 栏三个按钮（书架 / 搜索 / 我的），与 TAB_URLS 一一对应
export const DOCK_TARGETS: string[] = ['pages/Index', 'pages/SearchPage', 'pages/MyPage'];

/** Dock 当前高亮下标：书架→0，搜索→1，我的→2；其它→-1 */
export function dockActiveIndex(curUrl: string): number {
  return tabIndexOf(curUrl);
}

/** 点击 Dock 按钮切页：按目标相对当前页的方向记向，统一 replaceUrl */
export function goToTab(curUrl: string, targetUrl: string): void {
  const t = tabIndexOf(targetUrl);
  if (t < 0) {
    return;
  }
  const c = tabIndexOf(curUrl);
  if (c === t) {
    return; // 已在当前页
  }
  // 点击跨越较远时按目标相对当前页方向记向；循环跳回（距离 > 半数）取反方向更贴近直觉
  const dist = t - c;
  navDirection = dist > 0 ? (dist > TAB_URLS.length / 2 ? 'prev' : 'next') :
    (-dist > TAB_URLS.length / 2 ? 'next' : 'prev');
  router.replaceUrl({ url: targetUrl });
}
