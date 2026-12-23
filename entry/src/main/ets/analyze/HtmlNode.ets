/**
 * 轻量 HTML 解析器（替代 Jsoup）
 * 容错性优先：不构建严格 DOM，只保留标签/属性/文本节点树，
 * 支持自动纠正未闭合标签，足以支撑书源规则提取。
 */

export class HtmlNode {
  tag: string = '';                    // 小写标签名；文本节点为 ''
  isText: boolean = false;
  text: string = '';                   // 文本节点内容
  attrs: Map<string, string> = new Map();
  children: HtmlNode[] = [];
  parent: HtmlNode | undefined = undefined;   // 由 linkParents 事后挂载（XPath 兄弟轴用）

  attr(name: string): string {
    const v = this.attrs.get(name);
    return v === undefined ? '' : v;
  }
}

/** 为整棵树挂载 parent 引用（一次 O(n)） */
export function linkParents(root: HtmlNode): void {
  const walk = (n: HtmlNode): void => {
    for (const ch of n.children) {
      ch.parent = n;
      walk(ch);
    }
  };
  walk(root);
}

const VOID_TAGS = new Set(['br', 'img', 'input', 'meta', 'link', 'hr', 'source', 'area', 'base',
  'col', 'embed', 'track', 'wbr']);

const SKIP_TAGS = new Set(['script', 'style', 'noscript']);

function decodeEntities(s: string): string {
  let out = s;
  out = out.replace(/&nbsp;/g, ' ');
  out = out.replace(/&amp;/g, '&');
  out = out.replace(/&lt;/g, '<');
  out = out.replace(/&gt;/g, '>');
  out = out.replace(/&quot;/g, '"');
  out = out.replace(/&#39;/g, '\'');
  out = out.replace(/&#(\d+);/g, (m: string, p1: string): string => {
    return String.fromCharCode(parseInt(p1, 10));
  });
  out = out.replace(/&#x([0-9a-fA-F]+);/g, (m: string, p1: string): string => {
    return String.fromCharCode(parseInt(p1, 16));
  });
  return out;
}

interface TagToken {
  isClose: boolean;
  isSelfClose: boolean;
  tag: string;
  attrs: Map<string, string>;
}

function tokenizeTag(html: string, start: number): TagToken | undefined {
  // html[start] === '<'
  let i = start + 1;
  const isClose = html.charAt(i) === '/';
  if (isClose) {
    i++;
  }
  let j = html.indexOf('>', i);
  if (j < 0) {
    return undefined;
  }
  let raw = html.substring(i, j);
  const isSelfClose = raw.endsWith('/');
  if (isSelfClose) {
    raw = raw.substring(0, raw.length - 1);
  }
  const token: TagToken = { isClose: isClose, isSelfClose: isSelfClose, tag: '', attrs: new Map() };
  // tag name
  let k = 0;
  while (k < raw.length && !/\s/.test(raw.charAt(k))) {
    k++;
  }
  token.tag = raw.substring(0, k).toLowerCase();
  if (!token.tag) {
    return undefined;
  }
  // attributes
  while (k < raw.length) {
    while (k < raw.length && /\s/.test(raw.charAt(k))) {
      k++;
    }
    let nameStart = k;
    while (k < raw.length && raw.charAt(k) !== '=' && !/\s/.test(raw.charAt(k))) {
      k++;
    }
    if (k === nameStart) {
      break;
    }
    const name = raw.substring(nameStart, k).toLowerCase();
    let value = '';
    if (k < raw.length && raw.charAt(k) === '=') {
      k++;
      while (k < raw.length && /\s/.test(raw.charAt(k))) {
        k++;
      }
      const q = raw.charAt(k);
      if (q === '"' || q === '\'') {
        k++;
        const vs = k;
        while (k < raw.length && raw.charAt(k) !== q) {
          k++;
        }
        value = raw.substring(vs, k);
        k++;
      } else {
        const vs = k;
        while (k < raw.length && !/\s/.test(raw.charAt(k))) {
          k++;
        }
        value = raw.substring(vs, k);
      }
    }
    token.attrs.set(name, decodeEntities(value));
  }
  return token;
}

export function parseHtml(html: string): HtmlNode {
  const root = new HtmlNode();
  root.tag = 'root';
  const stack: HtmlNode[] = [root];
  let i = 0;
  let textBuf = '';
  const flushText = (): void => {
    if (textBuf.trim().length > 0) {
      const t = new HtmlNode();
      t.isText = true;
      t.text = decodeEntities(textBuf);
      stack[stack.length - 1].children.push(t);
    }
    textBuf = '';
  };

  while (i < html.length) {
    const ch = html.charAt(i);
    if (ch === '<') {
      // comment / doctype / cdata
      if (html.startsWith('<!--', i)) {
        flushText();
        const end = html.indexOf('-->', i + 4);
        i = end < 0 ? html.length : end + 3;
        continue;
      }
      if (html.startsWith('<!', i) || html.startsWith('<?', i)) {
        flushText();
        const end = html.indexOf('>', i);
        i = end < 0 ? html.length : end + 1;
        continue;
      }
      const token = tokenizeTag(html, i);
      if (!token || !token.tag) {
        textBuf += ch;
        i++;
        continue;
      }
      flushText();
      const top = stack[stack.length - 1];
      if (token.isClose) {
        // 回退到最近的同名标签
        for (let s = stack.length - 1; s > 0; s--) {
          if (stack[s].tag === token.tag) {
            stack.length = s;
            break;
          }
        }
      } else {
        const node = new HtmlNode();
        node.tag = token.tag;
        node.attrs = token.attrs;
        top.children.push(node);
        if (!token.isSelfClose && !VOID_TAGS.has(token.tag)) {
          stack.push(node);
          if (SKIP_TAGS.has(token.tag)) {
            // 跳过 script/style 内容直到闭合标签
            const closeIdx = html.toLowerCase().indexOf('</' + token.tag, i + token.tag.length + 1);
            const popIdx = closeIdx < 0 ? html.length : closeIdx;
            stack.pop();
            i = closeIdx < 0 ? html.length : html.indexOf('>', closeIdx) + 1;
            continue;
          }
        } else if (token.tag === 'br') {
          const t = new HtmlNode();
          t.isText = true;
          t.text = '\n';
          top.children.push(t);
        }
      }
      i = html.indexOf('>', i) + 1;
      if (i === 0) {
        i = html.length;
      }
      continue;
    }
    textBuf += ch;
    i++;
  }
  flushText();
  linkParents(root);
  return root;
}

/** 递归收集节点纯文本 */
export function nodeText(node: HtmlNode): string {
  if (node.isText) {
    return node.text;
  }
  let out = '';
  for (const child of node.children) {
    out += nodeText(child);
  }
  return out;
}

/** 递归重建节点 HTML（近似） */
export function nodeHtml(node: HtmlNode): string {
  if (node.isText) {
    return node.text;
  }
  let inner = '';
  for (const child of node.children) {
    inner += nodeHtml(child);
  }
  return '<' + node.tag + '>' + inner + '</' + node.tag + '>';
}

/** 在节点后代中查找第一个指定标签的属性值（如 a@href、img@src） */
export function findFirstAttr(node: HtmlNode, tag: string, attr: string): string {
  for (const child of node.children) {
    if (child.isText) {
      continue;
    }
    if (child.tag === tag) {
      const v = child.attr(attr);
      if (v) {
        return v;
      }
    }
    const deeper = findFirstAttr(child, tag, attr);
    if (deeper) {
      return deeper;
    }
  }
  return '';
}

export function findAllByTag(node: HtmlNode, tag: string, out: HtmlNode[]): void {
  for (const child of node.children) {
    if (child.isText) {
      continue;
    }
    if (child.tag === tag) {
      out.push(child);
    }
    findAllByTag(child, tag, out);
  }
}
