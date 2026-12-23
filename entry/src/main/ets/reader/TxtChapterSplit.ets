/**
 * 本地 TXT 章节切分 —— 对应 Legado TxtTocRule 常用正则
 * 返回的 BookChapter.url 字段复用存放该章正文
 */
import { BookChapter } from '../model/Book';

const TOC_PATTERNS: string[] = [
  '^第\\s*[0-9零〇一二三四五六七八九十百千万两\\s]{1,12}\\s*[章回节篇卷集]',
  '^Chapter\\s*[0-9IVXLCDMivxlcdm]+',
  '^第\\s*[0-9零〇一二三四五六七八九十百千万两\\s]{1,12}\\s*[章节回]',
  '^卷\\s*[0-9零〇一二三四五六七八九十百千万两\\s]{1,12}(\uff1a|:)?',
  '^[0-9]{1,4}\\s{1,}[\\u4e00-\\u9fa5\\p{L}]{1,30}$'
];

export function cleanContent(raw: string): string {
  const lines = raw.split('\n');
  const out: string[] = [];
  let blank = 0;
  for (let line of lines) {
    line = line.replace(/[\t\u00a0\u3000]{2,}/g, '  ');
    const t = line.replace(/\s+$/, '');
    if (!t.trim()) {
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

/**
 * 按标题正则切分 TXT。
 * 要求命中数量 >= 10 才认为切分有效，否则视为单章。
 */
export function splitTxtChapters(text: string): BookChapter[] {
  const lines = text.split('\n');
  let bestPattern: RegExp | undefined = undefined;
  let bestHits: number[] = [];
  for (const p of TOC_PATTERNS) {
    let re: RegExp;
    try {
      re = new RegExp(p, 'u');
    } catch (e) {
      continue;
    }
    const hits: number[] = [];
    for (let i = 0; i < lines.length; i++) {
      const t = lines[i].trim();
      if (t.length >= 2 && t.length <= 50 && re.test(t)) {
        hits.push(i);
      }
    }
    if (hits.length > bestHits.length) {
      bestHits = hits;
      bestPattern = re;
    }
  }
  if (!bestPattern || bestHits.length < 10) {
    return [];
  }
  const chapters: BookChapter[] = [];
  for (let h = 0; h < bestHits.length; h++) {
    const start = bestHits[h];
    const end = h + 1 < bestHits.length ? bestHits[h + 1] : lines.length;
    const title = lines[start].trim();
    const body = cleanContent(lines.slice(start + 1, end).join('\n'));
    const c = new BookChapter();
    c.title = title;
    c.url = body;   // 复用：本地章节正文
    c.isVolume = body.length === 0;
    chapters.push(c);
  }
  // 正文极少（<50 字）的可能是卷名，保留
  return chapters;
}
