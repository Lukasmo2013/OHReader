/**
 * CSS 选择器子集 —— 覆盖 Legado @css: 常见用法
 *   tag / #id / .class / tag.cls / [attr] / [attr='v'] / :nth-child(n)
 *   组合: 空格(后代) > (子代) + (紧邻兄弟，近似为后代)
 *   逗号分隔多选择器取并集
 */
import { HtmlNode } from './HtmlNode';

interface AttrCond {
  name: string;
  value: string;      // '' 表示仅存在判断
}

interface Compound {
  tag: string;             // '' 表示任意
  id: string;
  classes: string[];
  attrs: AttrCond[];
  nthChild: number;        // -1 无
  notSel: string;          // :not(.x) 简单 class/tag/id
}

function parseCompound(s: string): Compound {
  const c: Compound = { tag: '', id: '', classes: [], attrs: [], nthChild: -1, notSel: '' };
  let t = s.trim();
  // 提取伪类 :nth-child(n) / :not(...)
  const nth = /:nth-child\((\d+)\)/.exec(t);
  if (nth) {
    c.nthChild = Number.parseInt(nth[1], 10);
    t = t.replace(nth[0], '');
  }
  const notm = /:not\(([^)]*)\)/.exec(t);
  if (notm) {
    c.notSel = notm[1].trim();
    t = t.replace(notm[0], '');
  }
  // 属性条件 [attr='v'] / [attr=value] / [attr]
  for (;;) {
    const am = /\[([^\]=]+)(?:=['"]?([^'"\]]*)['"]?)?\]/.exec(t);
    if (!am) {
      break;
    }
    c.attrs.push({ name: am[1].trim(), value: am[2] !== undefined ? am[2].trim() : '' });
    t = t.replace(am[0], '');
  }
  // 剩余: tag、#id、.class 以 . # 分段
  let i = 0;
  let tagEnd = t.length;
  for (; i < t.length; i++) {
    const ch = t.charAt(i);
    if (ch === '.' || ch === '#') {
      tagEnd = i;
      break;
    }
  }
  c.tag = t.substring(0, tagEnd).trim().toLowerCase();
  let rest = t.substring(tagEnd);
  for (;;) {
    const m = /([.#])([A-Za-z0-9_\-]+)/.exec(rest);
    if (!m) {
      break;
    }
    if (m[1] === '.') {
      c.classes.push(m[2]);
    } else {
      c.id = m[2];
    }
    rest = rest.substring(m.index + m[0].length);
  }
  return c;
}

function hasClass(node: HtmlNode, cls: string): boolean {
  const cv = node.attr('class');
  if (!cv) {
    return false;
  }
  const lower = cv.toLowerCase();
  const target = cls.toLowerCase();
  for (const seg of lower.split(/\s+/)) {
    if (seg === target) {
      return true;
    }
  }
  return lower.includes(target);
}

function matchNot(node: HtmlNode, sel: string): boolean {
  if (!sel) {
    return false;
  }
  if (sel.startsWith('.')) {
    return hasClass(node, sel.substring(1));
  }
  if (sel.startsWith('#')) {
    return node.attr('id') === sel.substring(1);
  }
  return node.tag === sel.toLowerCase();
}

function matchCompound(node: HtmlNode, c: Compound): boolean {
  if (node.isText) {
    return false;
  }
  if (c.tag && node.tag !== c.tag) {
    return false;
  }
  if (c.id && node.attr('id').toLowerCase() !== c.id.toLowerCase()) {
    return false;
  }
  for (const cls of c.classes) {
    if (!hasClass(node, cls)) {
      return false;
    }
  }
  for (const a of c.attrs) {
    const v = node.attr(a.name);
    if (a.value) {
      if (v !== a.value) {
        return false;
      }
    } else if (!v) {
      return false;
    }
  }
  if (c.notSel && matchNot(node, c.notSel)) {
    return false;
  }
  return true;
}

function elementChildren(node: HtmlNode): HtmlNode[] {
  const out: HtmlNode[] = [];
  for (const ch of node.children) {
    if (!ch.isText) {
      out.push(ch);
    }
  }
  return out;
}

/** 单选择器（无逗号）：steps 已按组合符拆分 */
interface SelStep {
  compound: Compound;
  childOnly: boolean;      // true: > 直接子代；false: 后代
}

/** 按 > + 空白拆成 token 序列（保留 > + 作为独立 token） */
function tokenizeSelector(sel: string): string[] {
  const out: string[] = [];
  let cur = '';
  let inBracket = false;
  for (let i = 0; i < sel.length; i++) {
    const ch = sel.charAt(i);
    if (ch === '[') {
      inBracket = true;
    } else if (ch === ']') {
      inBracket = false;
    }
    if (!inBracket && (ch === '>' || ch === '+')) {
      if (cur) {
        out.push(cur);
        cur = '';
      }
      out.push(ch);
    } else if (!inBracket && (ch === ' ' || ch === '\t')) {
      if (cur) {
        out.push(cur);
        cur = '';
      }
    } else {
      cur += ch;
    }
  }
  if (cur) {
    out.push(cur);
  }
  return out;
}

function parseSelector(sel: string): SelStep[] {
  const steps: SelStep[] = [];
  let pendingChild = false;
  for (const seg of tokenizeSelector(sel)) {
    if (seg === '>') {
      pendingChild = true;
      continue;
    }
    if (seg === '+') {
      pendingChild = true;   // 近似：紧邻兄弟按子代处理
      continue;
    }
    steps.push({ compound: parseCompound(seg), childOnly: pendingChild });
    pendingChild = false;
  }
  return steps;
}

function collectDesc(node: HtmlNode, c: Compound, nthIndex: number, out: HtmlNode[]): void {
  const kids = elementChildren(node);
  for (let i = 0; i < kids.length; i++) {
    const child = kids[i];
    if (matchCompound(child, c) && (c.nthChild < 0 || i + 1 === c.nthChild)) {
      out.push(child);
    } else {
      collectDesc(child, c, -1, out);
    }
  }
}

/** CSS 选择器入口：返回匹配节点列表（文档序去重） */
export function cssSelect(root: HtmlNode, selector: string): HtmlNode[] {
  let result: HtmlNode[] = [];
  for (const one of selector.split(',')) {
    const sel = one.trim();
    if (!sel) {
      continue;
    }
    let current: HtmlNode[] = [root];
    const steps = parseSelector(sel);
    for (const step of steps) {
      const next: HtmlNode[] = [];
      for (const node of current) {
        if (step.childOnly) {
          const kids = elementChildren(node);
          for (let i = 0; i < kids.length; i++) {
            const child = kids[i];
            if (matchCompound(child, step.compound) &&
              (step.compound.nthChild < 0 || i + 1 === step.compound.nthChild)) {
              next.push(child);
            }
          }
        } else {
          collectDesc(node, step.compound, -1, next);
        }
      }
      current = next;
      if (current.length === 0) {
        break;
      }
    }
    for (const n of current) {
      if (result.indexOf(n) < 0) {
        result.push(n);
      }
    }
  }
  return result;
}
