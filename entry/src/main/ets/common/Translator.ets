/**
 * 轻量翻译 —— 零三方依赖：走公共 MyMemory 接口（免密钥、匿名单次约 500 字节上限）
 * 自动判定原文语言（中 / 英 / 日），按 120 字分块串行翻译后拼接
 */
import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0x0000;
const CHUNK_LEN = 120;

interface MyMemoryResp {
  responseData?: MyMemoryData;
  responseStatus?: number;
}

interface MyMemoryData {
  translatedText?: string;
}

/** 简易语言判定：含假名→日语；含汉字→中文；否则英语 */
export function detectLang(text: string): string {
  if (/[\u3040-\u30FF]/.test(text)) {
    return 'ja';
  }
  if (/[\u4E00-\u9FFF]/.test(text)) {
    return 'zh-CN';
  }
  return 'en';
}

/** 按句读优先的分块（不超过 CHUNK_LEN 字），保证串行请求不超限 */
function chunkText(text: string): string[] {
  const clean = text.replace(/\s+/g, ' ').trim();
  const chunks: string[] = [];
  let rest = clean;
  while (rest.length > 0) {
    if (rest.length <= CHUNK_LEN) {
      chunks.push(rest);
      break;
    }
    // 在限额内找最后一个句读切分，找不到就硬切
    let cut = -1;
    for (let i = CHUNK_LEN; i >= 20; i--) {
      const c = rest.charAt(i);
      if (c === '。' || c === '！' || c === '？' || c === '；' || c === '.' ||
        c === '!' || c === '?' || c === ';' || c === '\n') {
        cut = i + 1;
        break;
      }
    }
    if (cut < 0) {
      cut = CHUNK_LEN;
    }
    chunks.push(rest.substring(0, cut));
    rest = rest.substring(cut);
  }
  return chunks;
}

async function myMemoryOnce(chunk: string, source: string, target: string): Promise<string> {
  const url = `https://api.mymemory.translated.net/get?q=${encodeURIComponent(chunk)}` +
    `&langpair=${encodeURIComponent(source)}|${encodeURIComponent(target)}`;
  const req = http.createHttp();
  try {
    const resp = await req.request(url, {
      method: http.RequestMethod.GET,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 8000,
      readTimeout: 12000,
      usingCache: false
    });
    if (resp.responseCode !== 200) {
      throw new Error(`HTTP ${resp.responseCode}`);
    }
    const obj = JSON.parse(resp.result as string) as MyMemoryResp;
    const t = obj.responseData ? (obj.responseData.translatedText ?? '') : '';
    if (!t) {
      throw new Error('返回内容为空');
    }
    return t;
  } finally {
    req.destroy();
  }
}

/**
 * 翻译文本；源语言自动判定。
 * 返回：译文；若源语言与目标一致返回空串（调用方提示"无需翻译"）。
 * 失败抛 Error（网络/接口异常）。
 */
export async function translateText(text: string, target: string): Promise<string> {
  const src = detectLang(text);
  if (src === target) {
    return '';
  }
  const chunks = chunkText(text);
  if (chunks.length === 0) {
    return '';
  }
  hilog.info(DOMAIN, 'HarmonyReader', 'translate %{public}s->%{public}s chunks=%{public}d',
    src, target, chunks.length);
  let out = '';
  for (const c of chunks) {
    const t = await myMemoryOnce(c, src, target);
    out += (out ? ' ' : '') + t;
  }
  return out;
}

/** 目标语言中文名（管理界面展示） */
export function langLabel(lang: string): string {
  if (lang === 'zh-CN') {
    return '中文';
  }
  if (lang === 'en') {
    return 'English';
  }
  if (lang === 'ja') {
    return '日本語';
  }
  return lang;
}
