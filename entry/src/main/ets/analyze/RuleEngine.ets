/**
 * 书源规则引擎 —— Legado AnalyzeByJSoup 精简移植 v2
 * 支持：
 *   选择器   class.x / id.x / #x / tag.x / 裸词按 class
 *   索引     class.x.0  tag.li[-1]      （末尾数字/方括号索引）
 *   排除     tag.li!0   （剔除第 0 个）
 *   级联     class.item@tag.a@href
 *   备选     rule1&&rule2   第一个非空结果生效
 *   替换     rule##正则::替换文本   （多个 ## 叠加；无 :: 即删除）
 *   CSS      @css:选择器
 *   XPath    //meta[@property='og:image']/@content
 *   后缀     @text @html @href @src @data-x
 */
import { HtmlNode, parseHtml, nodeText, nodeHtml } from './HtmlNode';
import { cssSelect } from './CssRule';

export interface RuleStep {
  kind: string;          // class | id | tag
  value: string;
  hasIndex: boolean;
  index: number;         // 支持 -1 末位
  hasExclude: boolean;
  exclude: number;
}

function step(kind: string, value: string): RuleStep {
  return { kind: kind, value: value, hasIndex: false, index: 0, hasExclude: false, exclude: 0 };
}

const NO_INDEX = -99999;

// 常见 HTML 标签名：规则中的裸词若是标签名则按 tag 匹配（class.x@tag.a 里的 a 已带前缀，
// 而 ".catalog_ls li a" 类 CSS 规则会走 cssSelect，这里兜底裸 tag 选择）
const COMMON_TAGS = new Set(['a', 'div', 'p', 'span', 'ul', 'ol', 'li', 'dl', 'dt', 'dd',
  'table', 'tr', 'td', 'th', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'em', 'strong', 'b', 'i',
  'font', 'section', 'article', 'body', 'html', 'head', 'title', 'script', 'style', 'img',
  'br', 'hr', 'form', 'input', 'button', 'select', 'option', 'textarea', 'label', 'nav',
  'header', 'footer', 'main', 'aside', 'figure', 'figcaption', 'iframe', 'center', 'small',
  'u', 's', 'sub', 'sup', 'pre', 'code', 'blockquote', 'video', 'audio', 'source', 'link',
  'meta', 'td', 'tbody', 'thead', 'tfoot', 'caption', 'col', 'colgroup', 'abbr', 'cite']);

/** 拆分并清理一个选择器段，附带索引/排除修饰 */
function pushSegSteps(steps: RuleStep[], seg: string): void {
  let s = seg.trim();
  if (!s) {
    return;
  }
  // 末尾方括号索引 tag.li[-1] / tag.li[0] / 区间 li[-1:0]（区间按原序忽略）
  let index = NO_INDEX;
  let exclude = NO_INDEX;
  const bm = /\[(-?\d+)(?::-?\d+\])?\]$/.exec(s);
  if (bm) {
    if (bm[0].indexOf(':') < 0) {
      index = Number.parseInt(bm[1], 10);
    }
    s = s.substring(0, s.length - bm[0].length);
  }
  // 末尾 !n 排除 tag.li!0
  const em = /!(\d+)$/.exec(s);
  if (em) {
    exclude = Number.parseInt(em[1], 10);
    s = s.substring(0, s.length - em[0].length);
  }
  const parts = s.split('.');
  let i = 0;
  while (i < parts.length) {
    const part = parts[i];
    if (!part) {
      i++;
      continue;
    }
    // 纯数字段 → 上一步索引 class.x.0
    if (/^-?\d+$/.test(part) && steps.length > 0) {
      steps[steps.length - 1].hasIndex = true;
      steps[steps.length - 1].index = Number.parseInt(part, 10);
      i++;
      continue;
    }
    // 段内 !n 排除 li!0
    let val = part;
    let ex = NO_INDEX;
    const em2 = /^(.+)!(\d+)$/.exec(part);
    if (em2) {
      val = em2[1];
      ex = Number.parseInt(em2[2], 10);
    }
    if (val.startsWith('tag') && val.length > 3 && (val.charAt(3) === '@' || val.charAt(3) === '.')) {
      steps.push(step('tag', val.substring(4).toLowerCase()));
      i++;
    } else if (val === 'children') {
      // @children：全部直接子元素（可带索引 children[0]）
      steps.push(step('any', '*'));
      i++;
    } else if (COMMON_TAGS.has(val)) {
      // 裸标签名（a / li / dd ...）按 tag 处理，而非 class
      steps.push(step('tag', val));
      i++;
    } else if (val.startsWith('#')) {
      steps.push(step('id', val.substring(1)));
      i++;
    } else if (val.startsWith('class') && val.length > 5 && (val.charAt(5) === '@' || val.charAt(5) === '.')) {
      steps.push(step('class', val.substring(6)));
      i++;
    } else if (val.startsWith('id') && val.length > 2 && (val.charAt(2) === '@' || val.charAt(2) === '.')) {
      steps.push(step('id', val.substring(3)));
      i++;
    } else if (val === 'id' && i + 1 < parts.length) {
      steps.push(step('id', parts[i + 1]));
      i += 2;
    } else if (val === 'tag' && i + 1 < parts.length) {
      steps.push(step('tag', parts[i + 1].toLowerCase()));
      i += 2;
    } else if (val === 'class' && i + 1 < parts.length) {
      steps.push(step('class', parts[i + 1]));
      i += 2;
    } else {
      steps.push(step('class', val));
      i++;
    }
    if (ex !== NO_INDEX && steps.length > 0) {
      steps[steps.length - 1].hasExclude = true;
      steps[steps.length - 1].exclude = ex;
    }
  }
  if (index !== NO_INDEX && steps.length > 0) {
    steps[steps.length - 1].hasIndex = true;
    steps[steps.length - 1].index = index;
  }
  if (exclude !== NO_INDEX && steps.length > 0) {
    steps[steps.length - 1].hasExclude = true;
    steps[steps.length - 1].exclude = exclude;
  }
}

function matchClass(node: HtmlNode, cls: string): boolean {
  const c = node.attr('class');
  if (!c) {
    return false;
  }
  const lower = c.toLowerCase();
  const target = cls.toLowerCase();
  for (const seg of lower.split(/\s+/)) {
    if (seg === target) {
      return true;
    }
  }
  return lower.includes(target);
}

function collect(stepV: RuleStep, node: HtmlNode, out: HtmlNode[]): void {
  for (const child of node.children) {
    if (child.isText) {
      continue;
    }
    let hit = false;
    if (stepV.kind === 'any') {
      hit = true;   // 直接子元素全收
    } else if (stepV.kind === 'class') {
      hit = matchClass(child, stepV.value);
    } else if (stepV.kind === 'id') {
      hit = child.attr('id').toLowerCase() === stepV.value.toLowerCase();
    } else if (stepV.kind === 'tag') {
      hit = child.tag === stepV.value;
    }
    if (hit) {
      out.push(child);
    } else {
      collect(stepV, child, out);
    }
  }
}

function applyIndexExclude(nodes: HtmlNode[], st: RuleStep): HtmlNode[] {
  let arr = nodes;
  if (st.hasExclude) {
    const ex = st.exclude < 0 ? arr.length + st.exclude : st.exclude;
    if (ex >= 0 && ex < arr.length) {
      arr = arr.filter((_: HtmlNode, idx: number): boolean => idx !== ex);
    }
  }
  if (st.hasIndex) {
    const idx = st.index < 0 ? arr.length + st.index : st.index;
    arr = (idx >= 0 && idx < arr.length) ? [arr[idx]] : [];
  }
  return arr;
}

export function selectNodes(root: HtmlNode, steps: RuleStep[]): HtmlNode[] {
  let current: HtmlNode[] = [root];
  for (const st of steps) {
    const next: HtmlNode[] = [];
    for (const node of current) {
      collect(st, node, next);
    }
    const uniq: HtmlNode[] = [];
    for (const n of next) {
      if (uniq.indexOf(n) < 0) {
        uniq.push(n);
      }
    }
    current = applyIndexExclude(uniq, st);
    if (current.length === 0) {
      break;
    }
  }
  return current;
}
/** meta/简单 XPath：//meta[@property='x'] / //tag[@id='y']/@href */
function evalMetaXPath(node: HtmlNode, sel: string): string {
  let s = sel.trim().replace(/"/g, '\'');
  let wantAttr = '';
  const attrM = /\/@([\w-]+)$/.exec(s);
  if (attrM) {
    wantAttr = attrM[1];
    s = s.substring(0, s.length - attrM[0].length);
  }
  const m = /^\/\/([*\w]+)((?:\[@[\w-]+='[^']*'\])*)$/.exec(s);
  if (!m) {
    return '';
  }
  const tag = m[1].toLowerCase();
  const conds: string[][] = [];
  const cm = /\[@([\w-]+)='([^']*)'\]/g;
  let c: RegExpExecArray | null = cm.exec(m[2]);
  while (c !== null) {
    conds.push([c[1], c[2]]);
    c = cm.exec(m[2]);
  }
  const found: HtmlNode[] = [];
  if (conds.length === 0) {
    return '';
  }
  const walk = (n: HtmlNode): void => {
    for (const ch of n.children) {
      if (ch.isText) {
        continue;
      }
      if (tag === '*' || ch.tag === tag) {
        let ok = true;
        for (const kv of conds) {
          if (ch.attr(kv[0]) !== kv[1]) {
            ok = false;
            break;
          }
        }
        if (ok) {
          found.push(ch);
          return;
        }
      }
      walk(ch);
    }
  };
  walk(node);
  if (found.length === 0) {
    return '';
  }
  return wantAttr ? found[0].attr(wantAttr) : nodeText(found[0]).trim();
}

interface SubResult {
  steps: RuleStep[];
  suffix: string;
}

function parseSelectorPart(sel: string): SubResult {
  const segs = sel.split('@');
  const res: SubResult = { steps: [], suffix: 'text' };
  if (segs.length > 0) {
    const first = segs[0].trim();
    if (first !== 'text' && first !== 'txt' && first !== 'html') {
      pushSegSteps(res.steps, first);
    }
  }
  for (let i = 1; i < segs.length; i++) {
    const s = segs[i].trim().toLowerCase();
    if (!s) {
      continue;
    }
    if (s.startsWith('tag.') || s.startsWith('class.') || s.startsWith('id.') || s.startsWith('#')) {
      pushSegSteps(res.steps, s);
    } else if (/^children(\[\d+\])?$/.test(s) || /^all$/.test(s)) {
      // @children[0] / @all：直接子元素（带索引修饰时取索引）
      const im = /\[(\d+)\]/.exec(s);
      const st = step('any', '*');
      if (im) {
        st.hasIndex = true;
        st.index = Number.parseInt(im[1], 10);
      }
      res.steps.push(st);
    } else if (s === 'text' || s === 'txt' || s === 'content' || s === 'textnodes') {
      res.suffix = 'text';
    } else if (s === 'html') {
      res.suffix = 'html';
    } else {
      res.suffix = s;   // href / src / data-x / alt ...
    }
  }
  return res;
}

/** 拆分 ## 替换段：返回 [选择器, 替换列表] */
function extractReplaces(sub: string): [string, string[]] {
  const idx = sub.indexOf('##');
  if (idx < 0) {
    return [sub, []];
  }
  const head = sub.substring(0, idx);
  const rest = sub.substring(idx + 2);
  return [head, rest.split('##')];
}

function applyStringReplaces(text: string, replaces: string[]): string {
  let out = text;
  for (const seg of replaces) {
    if (!seg) {
      continue;
    }
    const p = seg.split('::');
    try {
      if (p.length >= 2) {
        out = out.replace(new RegExp(p[0], 'g'), p[1]);
      } else {
        out = out.replace(new RegExp(p[0], 'g'), '');
      }
    } catch (e) {
      // 非法正则跳过
    }
  }
  return out;
}

/** 单条规则（不含 &&）作用于节点：返回文本/属性 */
function evalOne(node: HtmlNode, sub: string): string {
  const pair = extractReplaces(sub);
  const sel = pair[0].trim();
  const replaces = pair[1];
  let text = '';
  if (sel.startsWith('@css:')) {
    const found = cssSelect(node, sel.substring(5));
    text = found.length > 0 ? nodeText(found[0]).trim() : '';
    return applyStringReplaces(text, replaces);
  }
  if (sel.startsWith('//')) {
    text = evalMetaXPath(node, sel);
    return applyStringReplaces(text, replaces);
  }
  const parsed = parseSelectorPart(sel);
  let target: HtmlNode = node;
  if (parsed.steps.length > 0) {
    const found = selectNodes(node, parsed.steps);
    if (found.length === 0) {
      return '';
    }
    target = found[0];
  }
  if (parsed.suffix === 'text') {
    text = nodeText(target).trim();
  } else if (parsed.suffix === 'html') {
    text = nodeHtml(target);
  } else {
    text = target.attr(parsed.suffix);
  }
  return applyStringReplaces(text, replaces);
}

/** 字符串规则：a&&b 取第一个非空；@js: 段降级剥离 */
export function evalRuleOnNode(node: HtmlNode, rule: string): string {
  for (const sub of rule.split('&&')) {
    const s = stripJsTail(sub).trim();
    if (!s) {
      continue;
    }
    const v = evalOne(node, s);
    if (v) {
      return v;
    }
  }
  return '';
}

/** 集合规则：bookList / chapterList。支持 && 与 || 备选、XPath 列表、CSS 风格选择器 */
export function evalListRule(root: HtmlNode, rule: string): HtmlNode[] {
  const subs = rule.split('&&');
  for (let sub of subs) {
    for (const alt of sub.split('||')) {
      const s = stripJsTail(alt).trim();
      if (!s) {
        continue;
      }
      let nodes: HtmlNode[] = [];
      if (s.startsWith('@css:')) {
        nodes = cssSelect(root, s.substring(5));
      } else if (s.startsWith('//')) {
        nodes = evalXPathList(root, s);
      } else if (looksLikeCssSelector(extractReplaces(s)[0])) {
        nodes = cssSelect(root, extractReplaces(s)[0]);
      } else {
        const parsed = parseSelectorPart(extractReplaces(s)[0]);
        if (parsed.steps.length === 0) {
          continue;
        }
        nodes = selectNodes(root, parsed.steps);
      }
      if (nodes.length > 0) {
        return nodes;
      }
    }
  }
  return [];
}

/** 判断是否 CSS 风格选择器：.cls / #id / 空格复合（非 class.x / id.x / tag.x 语法） */
function looksLikeCssSelector(s: string): boolean {
  if (s.startsWith('.') || s.startsWith('#')) {
    return true;
  }
  if (s.includes(' ') && !s.includes('@') && !/^[a-z]+\./.test(s) && !/^[a-z-]+$/.test(s)) {
    return true;
  }
  return false;
}

interface XPathStep {
  axis: string;        // child | following-sibling
  tag: string;         // * 任意
  last: boolean;       // [last()]
  index: number;       // [-1] / [2]（1-based），NO_INDEX 无
}

/** XPath 列表子集：//tag[@attr='v'] 锚点 + /tag / tag[last()] / tag[2] / following-sibling::tag */
function evalXPathList(root: HtmlNode, path: string): HtmlNode[] {
  const p = path.trim().replace(/"/g, '\'');
  const anchor = /^\/\/([*\w]+)((?:\[@[\w-]+='[^']*'\])*)/.exec(p);
  if (!anchor) {
    return [];
  }
  const anchorTag = anchor[1].toLowerCase();
  const conds: string[][] = [];
  const cm = /\[@([\w-]+)='([^']*)'\]/g;
  let c: RegExpExecArray | null = cm.exec(anchor[2]);
  while (c !== null) {
    conds.push([c[1], c[2]]);
    c = cm.exec(anchor[2]);
  }
  let current: HtmlNode[] = [];
  const walk = (n: HtmlNode): void => {
    for (const ch of n.children) {
      if (ch.isText) {
        continue;
      }
      if (anchorTag === '*' || ch.tag === anchorTag) {
        let ok = true;
        for (const kv of conds) {
          if (ch.attr(kv[0]) !== kv[1]) {
            ok = false;
            break;
          }
        }
        if (ok) {
          current.push(ch);
        }
      }
      walk(ch);
    }
  };
  walk(root);
  if (current.length === 0) {
    return [];
  }
  // 剩余路径步骤
  const rest = p.substring(anchor[0].length);
  const tokens: string[] = [];
  {
    let cur = '';
    let i = 0;
    while (i < rest.length) {
      if (rest.startsWith('following-sibling::', i)) {
        if (cur) {
          tokens.push(cur);
          cur = '';
        }
        let j = i + 'following-sibling::'.length;
        let tok = 'fs:';
        while (j < rest.length && rest.charAt(j) !== '/') {
          tok += rest.charAt(j);
          j++;
        }
        tokens.push(tok);
        i = j;
      } else {
        const ch2 = rest.charAt(i);
        if (ch2 === '/') {
          if (cur) {
            tokens.push(cur);
            cur = '';
          }
        } else {
          cur += ch2;
        }
        i++;
      }
    }
    if (cur) {
      tokens.push(cur);
    }
  }
  for (const tok of tokens) {
    let axis = 'child';
    let s = tok;
    if (s.startsWith('fs:')) {
      axis = 'following-sibling';
      s = s.substring(3);
    }
    let last = false;
    let index = NO_INDEX;
    const pm = /\[([^\]]+)\]$/.exec(s);
    if (pm) {
      s = s.substring(0, s.length - pm[0].length);
      if (pm[1] === 'last()') {
        last = true;
      } else if (/^-?\d+$/.test(pm[1])) {
        index = Number.parseInt(pm[1], 10);
      }
    }
    const tag = s.toLowerCase();
    const next: HtmlNode[] = [];
    for (const node of current) {
      if (axis === 'following-sibling') {
        const parent = node.parent;
        if (!parent) {
          continue;
        }
        const kids: HtmlNode[] = [];
        for (const ch2 of parent.children) {
          if (!ch2.isText) {
            kids.push(ch2);
          }
        }
        const pos = kids.indexOf(node);
        for (let k = pos + 1; k < kids.length; k++) {
          if (tag === '*' || kids[k].tag === tag) {
            next.push(kids[k]);
          }
        }
      } else {
        const kids: HtmlNode[] = [];
        for (const ch2 of node.children) {
          if (!ch2.isText && (tag === '*' || ch2.tag === tag)) {
            kids.push(ch2);
          }
        }
        if (last && kids.length > 0) {
          next.push(kids[kids.length - 1]);
        } else if (index !== NO_INDEX) {
          // XPath 索引 1-based，支持 -1
          const idx = index < 0 ? kids.length + index : index - 1;
          if (idx >= 0 && idx < kids.length) {
            next.push(kids[idx]);
          }
        } else {
          for (const k of kids) {
            next.push(k);
          }
        }
      }
    }
    current = next;
    if (current.length === 0) {
      break;
    }
  }
  return current;
}

/** 正文规则 */
export function extractContent(root: HtmlNode, rule: string): string {
  for (const sub of rule.split('&&')) {
    const s = stripJsTail(sub).trim();
    if (!s) {
      continue;
    }
    let text = '';
    if (s.startsWith('@css:')) {
      const found = cssSelect(root, s.substring(5));
      text = found.map((n: HtmlNode): string => nodeText(n)).join('\n');
    } else {
      const parsed = parseSelectorPart(extractReplaces(s)[0]);
      if (parsed.steps.length === 0) {
        continue;
      }
      const nodes = selectNodes(root, parsed.steps);
      if (nodes.length === 0) {
        continue;
      }
      if (parsed.suffix === 'html') {
        text = nodes.map((n: HtmlNode): string => nodeHtml(n)).join('\n');
      } else {
        text = nodes.map((n: HtmlNode): string => nodeText(n)).join('\n');
      }
    }
    text = applyStringReplaces(text, extractReplaces(s)[1]);
    if (text.trim()) {
      return cleanContent(text);
    }
  }
  return cleanContent(nodeText(root));
}

/** 正文清理：压缩空行 */
export function cleanContent(raw: string): string {
  const lines = raw.split('\n');
  const out: string[] = [];
  let blank = 0;
  for (let line of lines) {
    line = line.replace(/[\t\u00a0]+/g, ' ');
    const t = line.trim();
    if (!t) {
      blank++;
      if (blank <= 1 && out.length > 0) {
        out.push('');
      }
      continue;
    }
    blank = 0;
    out.push(t);
  }
  return out.join('\n').trim();
}

/** replaceRegex："正则::替换" */
export function applyReplaceRegex(content: string, replaceRegex: string | undefined): string {
  if (!replaceRegex) {
    return content;
  }
  let result = content;
  for (const seg of replaceRegex.split('\n')) {
    if (!seg.trim()) {
      continue;
    }
    const parts = seg.split('::');
    try {
      if (parts.length >= 2) {
        result = result.replace(new RegExp(parts[0].trim(), 'g'), parts[1].trim());
      } else {
        result = result.replace(new RegExp(parts[0].trim(), 'g'), '');
      }
    } catch (e) {
      // 非法正则跳过
    }
  }
  return result;
}

/** sourceRegex 提取 */
export function applySourceRegex(html: string, sourceRegex: string | undefined): string {
  if (!sourceRegex) {
    return html;
  }
  try {
    const m = new RegExp(sourceRegex).exec(html);
    if (m) {
      return m[1] !== undefined ? m[1] : m[0];
    }
  } catch (e) {
    // 非法正则忽略
  }
  return html;
}

/** 剥离 @js: 之后的 JS 段（引擎不支持执行，保留前半部分规则） */
export function stripJsTail(rule: string): string {
  const i = rule.indexOf('@js:');
  if (i > 0) {
    return rule.substring(0, i);
  }
  // 剥离 <js>...</js> 前缀段，保留其后的兜底选择规则
  const trimmed = rule.trim();
  if (trimmed.startsWith('<js>')) {
    const end = trimmed.indexOf('</js>');
    if (end >= 0) {
      return trimmed.substring(end + 5);
    }
  }
  return rule;
}

export { parseHtml };

