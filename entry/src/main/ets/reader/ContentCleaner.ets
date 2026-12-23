/**
 * 正文净化 —— 过滤 <br> 等 HTML 残留、双重转义标签、HTML 实体、不可见字符、
 * 站点广告行（请收藏/笔趣阁/上一章…），保证阅读界面只显示小说正文。
 * 幂等：对已干净的文本重复调用无副作用（用于旧缓存内容读取时清洗）。
 */

/** 整行判定的广告/导航垃圾行（行长 ≤ 32 才可能命中，避免误伤正文） */
const AD_LINE_PATTERNS: string[] = [
  '请收藏', '请输入', '天才一秒记住', '最快更新', '无弹窗', '加入书签',
  '笔趣阁', '手机用户更', '点击下一页', '阅读更多', '本章未完', '内容已加载',
  '返回目录', '返回书页', '返回主目录', '上一章', '下一章', '下一頁', '上一頁',
  '本书由', '更多好书', '最新章节地址', '本站', '如果您喜欢', '推荐地址',
  'title>",', 'Content-Typ', 'function(', 'var ', 'document.', 'http-equiv'
];

/** 纯符号行（分隔线/装饰） */
const PUNCT_ONLY_RE = /^[\s\-=_*·—–.。，,、!！?？~～()（）\[\]【】<>《》"“”']+$/;

/** 行尾「(本章完)」类尾巴（行内剥除） */
const TAIL_RE = /[（(【\[]?\s*(本章完|完|全文完|连载中)\s*[）)】\]]?\s*$/;

const NUM_ENTITY_RE = /&#(\d{1,6});|&#x([0-9a-fA-F]{1,5});|&(nbsp|ensp|emsp|thinsp|ldquo|rdquo|lsquo|rsquo|hellip|mdash|ndash|middot|bull|deg|plusmn|lt|gt|quot|apos|copy|reg|trade);/g;

function codePointChar(code: number): string {
  if (code < 32 || code > 0x10FFFF) {
    return '';
  }
  try {
    return String.fromCharCode(code);
  } catch (e) {
    return '';
  }
}

/** HTML 实体解码（常见命名实体 + 数字实体） */
function decodeEntities(s: string): string {
  return s.replace(NUM_ENTITY_RE, (m: string, dec: string, hex: string, named: string): string => {
    if (dec) {
      return codePointChar(Number.parseInt(dec, 10));
    }
    if (hex) {
      return codePointChar(Number.parseInt(hex, 16));
    }
    switch (named) {
      case 'nbsp': return ' ';
      case 'ensp': return '\u2002';
      case 'emsp': return '\u3000';
      case 'thinsp': return ' ';
      case 'ldquo': return '\u201C';
      case 'rdquo': return '\u201D';
      case 'lsquo': return '\u2018';
      case 'rsquo': return '\u2019';
      case 'hellip': return '\u2026';
      case 'mdash': return '\u2014';
      case 'ndash': return '\u2013';
      case 'middot': return '\u00B7';
      case 'bull': return '\u2022';
      case 'deg': return '\u00B0';
      case 'plusmn': return '\u00B1';
      case 'lt': return '<';
      case 'gt': return '>';
      case 'quot': return '"';
      case 'apos': return '\'';
      case 'copy': return '\u00A9';
      case 'reg': return '\u00AE';
      case 'trade': return '\u2122';
      default: return m;
    }
  });
}

function isAdLine(t: string): boolean {
  if (t.length > 32) {
    return false;
  }
  if (PUNCT_ONLY_RE.test(t)) {
    return true;
  }
  for (const p of AD_LINE_PATTERNS) {
    if (t.includes(p)) {
      return true;
    }
  }
  // 「上一页 下一页」类空格分隔导航行
  if (t.length <= 20 && (/上一章|下一章|下一頁|上一頁/.test(t) || t === '上一页' || t === '下一页')) {
    return true;
  }
  return false;
}

/**
 * 净化正文：
 *  1. &lt;br&gt; 双重转义与 <br> → 换行；script/style 整块删除；残留标签剥离
 *  2. HTML 实体解码；零宽/控制字符删除
 *  3. 垃圾行过滤（广告/导航/纯符号）；行尾（本章完）尾巴剥除
 */
export function sanitizeForReading(raw: string): string {
  if (!raw) {
    return '';
  }
  let s = raw.replace(/\r\n?/g, '\n');
  // 双重转义的换行标签优先处理，再清普通标签
  s = s.replace(/&lt;\s*br\s*\/?\s*&gt;/gi, '\n');
  s = s.replace(/<br\s*\/?>/gi, '\n');
  // script/style 整块
  s = s.replace(/<\s*(script|style)[^>]*>[\s\S]*?<\s*\/\s*(script|style)\s*>/gi, '');
  // 残留标签（含自闭合），保留正文中的孤立 < >
  s = s.replace(/<\s*\/?\s*[a-zA-Z][a-zA-Z0-9:_-]*(\s+[^<>]{0,300})?\s*\/?>/g, ' ');
  s = s.replace(/&lt;\s*\/?\s*(p|div|span|br|a|font|h[1-6]|li|td|tr|table|script|style)\b[^&]{0,120}?&gt;/gi, ' ');
  // 实体解码
  s = decodeEntities(s);
  // 不可见与控制字符
  s = s.replace(/[\u200b-\u200d\u2060\ufeff]/g, '');
  s = s.replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/g, '');
  // 行级过滤
  const lines = s.split('\n');
  const out: string[] = [];
  for (let line of lines) {
    line = line.replace(/\s+$/, '');
    const t = line.trim();
    if (t && isAdLine(t)) {
      continue;
    }
    if (t) {
      const stripped = line.replace(TAIL_RE, '').trim();
      // 剥尾后为空说明整行就是「(本章完)」之类
      if (stripped) {
        out.push(stripped);
      } else {
        out.push(line.trim());
      }
    } else {
      out.push('');
    }
  }
  return out.join('\n').trim();
}

/** 段落结束判定：行末为句读/引号/括号收尾 */
const PARA_END_RE = /[。！？…”』）】》》'?!."…]$/;

/** 章节标题行（独立成段，不并入上文） */
const HEADING_RE = /^(第\s*[0-9一二三四五六七八九十百千零〇两壹壹\d]{1,10}\s*[章节回卷篇幕折节]|序章|序言|楔子|尾声|终章|后记|番外|前言|引子|目录|Chapter\s*[\dIVX]+)/i;

function mergePara(buf: string, next: string): string {
  if (!buf) {
    return next;
  }
  // 两侧均为 ASCII 单词时补空格，中文直接连排
  const needSpace = /[A-Za-z0-9,.]$/.test(buf) && /^[A-Za-z0-9]/.test(next);
  return buf + (needSpace ? ' ' : '') + next;
}

/**
 * 自适应排版重排：把被网站硬换行/零散 <br> 截断的段落合并回完整段落，
 * 段间统一空行分隔；章节标题行保持独立。仅在净化（sanitizeForReading）之后调用。
 */
export function reflowParagraphs(s: string): string {
  if (!s) {
    return '';
  }
  const lines = s.split('\n');
  const paras: string[] = [];
  let buf = '';
  const flush = (): void => {
    const t = buf.trim();
    if (t) {
      paras.push(t);
    }
    buf = '';
  };
  for (const raw of lines) {
    const indented = /^[\u3000]+/.test(raw) || /^[ \t]{2,}/.test(raw);
    const t = raw.replace(/^[\s\u3000]+/, '').replace(/\s+$/, '');
    if (!t) {
      flush();
      continue;
    }
    if (HEADING_RE.test(t)) {
      flush();
      paras.push(t);
      continue;
    }
    // 全角空格开头是明显的新段落起点
    if (indented && buf) {
      flush();
    }
    buf = mergePara(buf, t);
    if (PARA_END_RE.test(t)) {
      flush();
    }
  }
  flush();
  return paras.join('\n\n');
}
