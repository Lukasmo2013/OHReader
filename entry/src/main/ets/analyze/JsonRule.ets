/**
 * JSON 书源规则支持 —— Legado JSONPath 子集
 *   $            根
 *   $.a.b        字段
 *   $.a[*]       数组全部
 *   $.a[0] / [-1] 索引
 *   $..key       递归找 key
 *   {{$.x.y}}    记录字段插值
 * 数据源为 JSON.parse 后的 Object 树。
 */

export function isJsonRule(rule: string): boolean {
  const t = rule.trim();
  return t.startsWith('$') || t.startsWith('@js:') === false && /^\$\S*/.test(t);
}

/** 宽松 JSON 解析（对象/数组） */
export function tryParseJson(text: string): Object | undefined {
  const t = text.trim();
  if (!t) {
    return undefined;
  }
  if (t.startsWith('{') || t.startsWith('[')) {
    try {
      return JSON.parse(t) as Object;
    } catch (e) {
      // 尝试从文本中截取第一段 JSON
      const start = t.indexOf(t.charAt(0) === '{' ? '{' : '[');
      const endChar = t.charAt(start) === '{' ? '}' : ']';
      const end = t.lastIndexOf(endChar);
      if (end > start) {
        try {
          return JSON.parse(t.substring(start, end + 1)) as Object;
        } catch (e2) {
          return undefined;
        }
      }
      return undefined;
    }
  }
  return undefined;
}

function asRec(v: Object | undefined | null): Record<string, Object> | undefined {
  if (v === undefined || v === null) {
    return undefined;
  }
  if (typeof v === 'object') {
    return v as Record<string, Object>;
  }
  return undefined;
}

interface PathSeg {
  key: string;         // 字段名；空表示 [*]
  index: number;       // -2 无索引；-1 支持尾部
  hasIndex: boolean;
  recursive: boolean;  // ..
}

function parseJsonPath(rule: string): PathSeg[] {
  const segs: PathSeg[] = [];
  let i = 0;
  const s = rule.trim();
  if (s.charAt(0) === '$') {
    i = 1;
  }
  while (i < s.length) {
    let recursive = false;
    if (s.charAt(i) === '.') {
      if (s.charAt(i + 1) === '.') {
        recursive = true;
        i += 2;
      } else {
        i += 1;
      }
    }
    if (s.charAt(i) === '[') {
      const close = s.indexOf(']', i);
      if (close < 0) {
        break;
      }
      const inner = s.substring(i + 1, close).trim();
      i = close + 1;
      if (inner === '*') {
        segs.push({ key: '', index: -2, hasIndex: false, recursive: recursive });
      } else {
        const n = Number.parseInt(inner, 10);
        if (!Number.isNaN(n)) {
          segs.push({ key: '', index: n, hasIndex: true, recursive: recursive });
        } else {
          // ['name'] 形式
          const q = inner.replace(/^['"]|['"]$/g, '');
          segs.push({ key: q, index: -2, hasIndex: false, recursive: recursive });
        }
      }
      continue;
    }
    // 字段名
    let j = i;
    while (j < s.length && s.charAt(j) !== '.' && s.charAt(j) !== '[') {
      j++;
    }
    const key = s.substring(i, j);
    if (key) {
      segs.push({ key: key, index: -2, hasIndex: false, recursive: recursive });
    }
    i = j;
  }
  return segs;
}

function collectRecursive(obj: Object, key: string, out: Object[]): void {
  const rec = asRec(obj);
  if (rec) {
    const v = rec[key];
    if (v !== undefined && v !== null) {
      out.push(v);
    }
    for (const k of Object.keys(rec)) {
      collectRecursive(rec[k], key, out);
    }
  } else if (Array.isArray(obj)) {
    for (const item of obj as Object[]) {
      collectRecursive(item, key, out);
    }
  }
}

/** 按 JSONPath 取值集合 */
export function jsonPathValues(root: Object, rule: string): Object[] {
  const segs = parseJsonPath(rule);
  let current: Object[] = [root];
  for (const seg of segs) {
    const next: Object[] = [];
    for (const node of current) {
      if (seg.recursive) {
        if (seg.key) {
          collectRecursive(node, seg.key, next);
        } else {
          next.push(node);
        }
        continue;
      }
      if (!seg.key) {
        // [*] 或 [n]
        if (Array.isArray(node)) {
          const arr = node as Object[];
          if (seg.hasIndex) {
            const idx = seg.index < 0 ? arr.length + seg.index : seg.index;
            if (idx >= 0 && idx < arr.length) {
              next.push(arr[idx]);
            }
          } else {
            for (const item of arr) {
              next.push(item);
            }
          }
        } else {
          next.push(node);
        }
        continue;
      }
      const rec = asRec(node);
      if (rec) {
        const v = rec[seg.key];
        if (v !== undefined && v !== null) {
          next.push(v);
        }
      } else if (Array.isArray(node)) {
        // $.field 作用于数组：对每个元素取 field（Legado 兼容行为）
        for (const item of node as Object[]) {
          const ir = asRec(item);
          if (ir) {
            const v = ir[seg.key];
            if (v !== undefined && v !== null) {
              next.push(v);
            }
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

/** JSONPath 取首个标量文本 */
export function jsonPathText(root: Object, rule: string): string {
  const vals = jsonPathValues(root, rule);
  if (vals.length === 0) {
    return '';
  }
  return stringifyValue(vals[0]);
}

export function stringifyValue(v: Object): string {
  if (typeof v === 'string') {
    return v;
  }
  if (typeof v === 'number' || typeof v === 'boolean') {
    return `${v}`;
  }
  try {
    return JSON.stringify(v);
  } catch (e) {
    return '';
  }
}

/** {{$.path}} 或 {{path}} 插值：对记录上下文替换；无匹配返回空标记 */
export function interpolate(record: Record<string, Object> | undefined, text: string): string {
  return text.replace(/\{\{([^{}]+)\}\}/g, (m: string, expr: string): string => {
    if (!record) {
      return '';
    }
    const trimmed = expr.trim();
    // {{$.a.b}} 或 {{book.name}} 之类：先当 JSONPath
    if (trimmed.startsWith('$')) {
      const vals = jsonPathValues(record as Object, trimmed);
      return vals.length > 0 ? stringifyValue(vals[0]) : '';
    }
    const vals = jsonPathValues(record as Object, '$.' + trimmed);
    return vals.length > 0 ? stringifyValue(vals[0]) : '';
  });
}
