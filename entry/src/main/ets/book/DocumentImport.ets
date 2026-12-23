/**
 * PDF / Word(docx) 文档导入 —— 提取纯文本后走 TXT 章节切分入库
 * PDF : PDFKit pdfService.PdfDocument 逐页取 TextObject，按版面坐标重排
 * DOCX: zlib 解压 → 解析 word/document.xml 段落文本
 * textPath 传空串：正文已按章落库，避免兜底逻辑把二进制文件误当文本重读
 */
import { fileIo as fs } from '@kit.CoreFileKit';
import { zlib } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import image from '@ohos.multimedia.image';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { pdfService } from '@kit.PDFKit';
import { Book, BookChapter, BOOK_TYPE_PDF_IMG, BOOK_TYPE_DOCX, BOOK_TYPE_XLSX, BOOK_TYPE_PPTX,
  IMG_PAGE_PREFIX, HTML_PAGE_PREFIX } from '../model/Book';
import { DbHelper } from '../common/DbHelper';
import { parseHtml, nodeText, findAllByTag, HtmlNode } from '../analyze/HtmlNode';
import { importLocalTxt, persistImportFile } from './BookManager';
import { cleanContent } from '../reader/TxtChapterSplit';

const DOMAIN = 0x0000;

function readAllText(path: string): string {
  const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
  try {
    const stat = fs.statSync(file.fd);
    const buffer = new ArrayBuffer(stat.size);
    fs.readSync(file.fd, buffer);
    const decoder = new util.TextDecoder('utf-8', { ignoreBOM: true });
    return decoder.decodeToString(new Uint8Array(buffer));
  } finally {
    fs.closeSync(file);
  }
}

/** 递归删除目录树 */
export function removeTree(path: string): void {
  const entries = fs.listFileSync(path);
  for (const e of entries) {
    const childPath = path + '/' + e;
    const st = fs.statSync(childPath);
    if (st.isDirectory()) {
      removeTree(childPath);
    } else {
      fs.unlinkSync(childPath);
    }
  }
  fs.rmdirSync(path);
}

/** v2.2.3：Office(zip) 解压统一入口。zlib.decompressFile 文档要求输入文件扩展名
 * 必须为 .zip（部分设备对 .docx/.xlsx/.pptx 报 900001 拒绝——这是 Office 文档
 * 打开空白的根因之一：解压目录为空但检查环节若被绕过则入库空章节）。
 * 先复制成 .zip 命名再解压。tmpDir 由调用方负责清理。 */
async function decompressOfficeZip(savedPath: string, tmpDir: string): Promise<string> {
  const extractDir = tmpDir + '/x';
  fs.mkdirSync(extractDir, true);
  const zipPath = tmpDir + '/src.zip';
  try {
    fs.copyFileSync(savedPath, zipPath);
    await zlib.decompressFile(zipPath, extractDir);
  } finally {
    try {
      fs.unlinkSync(zipPath);
    } catch (e) {
      // 已删或不存在
    }
  }
  return extractDir;
}

interface PdfLine {
  y: number;
  parts: pdfService.TextObject[];
}

/** 渲染产物质量抽样结果 */
class RenderSample {
  checked: number = 0;
  blank: number = 0;
}

/**
 * 解码抽样检测渲染产物是否为「空白/页面缩小在一角」缺陷图：
 * 缩小解码 64x64，统计非白像素包围盒；内容包围盒不足画面 30% 视为空白缺陷。
 * （扫描页正常内容应覆盖大部分版面；空白或页面缩小在角上则包围盒极小）
 */
async function samplePageImage(path: string): Promise<boolean> {
  // 返回 true = 疑似空白缺陷
  let src: image.ImageSource | undefined = undefined;
  let pm: image.PixelMap | undefined = undefined;
  try {
    src = image.createImageSource(path);
    pm = await src.createPixelMap({ desiredSize: { width: 64, height: 64 } });
    const info = pm.getImageInfoSync();
    const w = info.size.width;
    const h = info.size.height;
    const buf = new ArrayBuffer(w * h * 4);
    pm.readPixelsToBufferSync(buf);
    const px = new Uint8Array(buf);
    let minX = w;
    let maxX = -1;
    let minY = h;
    let maxY = -1;
    let nonWhite = 0;
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < w; x++) {
        const o = (y * w + x) * 4;
        // 非白（任一通道 < 235）判定为内容像素
        if (px[o] < 235 || px[o + 1] < 235 || px[o + 2] < 235) {
          nonWhite++;
          if (x < minX) {
            minX = x;
          }
          if (x > maxX) {
            maxX = x;
          }
          if (y < minY) {
            minY = y;
          }
          if (y > maxY) {
            maxY = y;
          }
        }
      }
    }
    if (nonWhite === 0) {
      return true;
    }
    const bboxArea = (maxX - minX + 1) * (maxY - minY + 1);
    const fullArea = w * h;
    // 内容占比过低，或包围盒远小于整页 → 空白缺陷（页面缩小在角上）
    if (nonWhite / fullArea < 0.005 || bboxArea / fullArea < 0.3) {
      return true;
    }
    return false;
  } catch (e) {
    hilog.warn(DOMAIN, 'HarmonyReader', 'samplePageImage failed: %{public}s', `${e}`);
    return true;
  } finally {
    try {
      if (pm) {
        pm.release();
      }
    } catch (e) {
      // 忽略释放失败
    }
    try {
      if (src) {
        src.release();
      }
    } catch (e) {
      // 忽略释放失败
    }
  }
}

/** 抽样校验已渲染 page_*.jpg（首页+均匀抽样，最多 8 张）：空白缺陷页过半则判定失败 */
async function validateRenderedPages(imgDir: string, count: number): Promise<RenderSample> {
  const idxs: number[] = [0];
  const step = Math.max(1, Math.floor(count / 7));
  for (let i = step; i < count && idxs.length < 8; i += step) {
    idxs.push(i);
  }
  if (count > 1 && idxs[idxs.length - 1] !== count - 1) {
    idxs.push(count - 1);
  }
  const r = new RenderSample();
  r.checked = 0;
  r.blank = 0;
  for (const i of idxs) {
    const p = `${imgDir}/page_${i}.jpg`;
    try {
      if (!fs.accessSync(p)) {
        continue;
      }
      r.checked++;
      if (await samplePageImage(p)) {
        r.blank++;
      }
    } catch (e) {
      // 单页校验失败不阻断
    }
  }
  return r;
}

/**
 * 就地后处理整页渲染图（修复「显示很小、不自适应屏幕」）：
 * 1) 64x64 缩略图找非白内容包围盒 → 按内容 bbox（外扩 2%）裁剪掉扫描页大片白边；
 *    白边页经 ImageFit.Contain 显示时内容缩得很小，裁掉后可铺满阅读区；
 * 2) 裁剪后短边仍 < 1000px 则等比放大到短边 1000（最多 2x），避免模糊放大。
 * 任何一步失败都保持原图，不抛出。
 */
function postProcessPagePixelMap(pm: image.PixelMap): void {
  // —— 第一步：读原像素按网格抽样定位内容包围盒（≤64 采样/轴）——
  let minX = -1;
  let maxX = -1;
  let minY = -1;
  let maxY = -1;
  try {
    const info = pm.getImageInfoSync();
    const w = info.size.width;
    const h = info.size.height;
    if (w <= 0 || h <= 0 || w > 8000 || h > 8000) {
      return;
    }
    const buf = new ArrayBuffer(w * h * 4);
    pm.readPixelsToBufferSync(buf);
    const px = new Uint8Array(buf);
    const stepX = Math.max(1, Math.floor(w / 64));
    const stepY = Math.max(1, Math.floor(h / 64));
    minX = w;
    minY = h;
    maxX = -1;
    maxY = -1;
    for (let y = 0; y < h; y += stepY) {
      for (let x = 0; x < w; x += stepX) {
        const o = (y * w + x) * 4;
        if (px[o] < 235 || px[o + 1] < 235 || px[o + 2] < 235) {
          if (x < minX) {
            minX = x;
          }
          if (x > maxX) {
            maxX = x;
          }
          if (y < minY) {
            minY = y;
          }
          if (y > maxY) {
            maxY = y;
          }
        }
      }
    }
    // 无内容或包围盒覆盖 ≥95%（正常页无需裁剪）→ 跳过
    const bw = maxX - minX + 1;
    const bh = maxY - minY + 1;
    if (maxX < 0 || bw <= 0 || bh <= 0 || bw * bh >= w * h * 0.95) {
      return;
    }
    // 外扩 2% 安全边距，防裁掉页边内容
    const padX = Math.round(bw * 0.02);
    const padY = Math.round(bh * 0.02);
    const cx = Math.max(0, minX - padX);
    const cy = Math.max(0, minY - padY);
    const cw = Math.min(w - cx, bw + padX * 2);
    const ch = Math.min(h - cy, bh + padY * 2);
    if (cw >= w && ch >= h) {
      return;
    }
    pm.cropSync({ x: cx, y: cy, size: { width: cw, height: ch } });
    // —— 第二步：低分辨率放大（短边 < 1000 时等比放大，上限 2x）——
    const shortSide = Math.min(cw, ch);
    if (shortSide < 1000) {
      const up = Math.min(2, 1000 / shortSide);
      pm.scaleSync(up, up);
    }
  } catch (e) {
    hilog.warn(DOMAIN, 'HarmonyReader', 'postProcessPagePixelMap failed: %{public}s', `${e}`);
  }
}

/** 清除 imgDir 下已渲染的 page_*.jpg（换链重渲染前清理） */
function clearRenderedPages(imgDir: string): void {
  try {
    for (const n of fs.listFileSync(imgDir)) {
      if (/^page_\d+\.jpg$/i.test(n)) {
        fs.unlinkSync(`${imgDir}/${n}`);
      }
    }
  } catch (e) {
    // 目录不存在则无需清理
  }
}

/** PDF 文本对象按版面重排为纯文本：y 降序分行（PDF 坐标原点在左下），行内 x 升序 */
function layoutPdfObjects(objs: pdfService.TextObject[]): string {
  if (objs.length === 0) {
    return '';
  }
  const sorted = objs.slice();
  sorted.sort((a: pdfService.TextObject, b: pdfService.TextObject): number => b.y - a.y);
  const lines: PdfLine[] = [];
  let curLine: PdfLine = { y: sorted[0].y, parts: [] };
  for (const o of sorted) {
    // 同带判定：y 差小于行高容差（取对象字号，缺省 12pt）视为同一行
    const size = o.textSize > 0 ? o.textSize : 12;
    const tol = Math.max(size * 0.6, 4);
    if (Math.abs(curLine.y - o.y) <= tol) {
      curLine.parts.push(o);
    } else {
      lines.push(curLine);
      curLine = { y: o.y, parts: [o] };
    }
  }
  lines.push(curLine);
  lines.sort((a: PdfLine, b: PdfLine): number => b.y - a.y);
  const out: string[] = [];
  for (const ln of lines) {
    ln.parts.sort((a: pdfService.TextObject, b: pdfService.TextObject): number => a.x - b.x);
    let s = '';
    for (const o of ln.parts) {
      const t = o.text;
      if (!t) {
        continue;
      }
      // 相邻对象间距较大时补空格，避免词语粘连
      if (s && o.x > 0 && t.length > 0) {
        s += ' ';
      }
      s += t;
    }
    if (s.trim()) {
      out.push(s.trim());
    }
  }
  return out.join('\n');
}

/** 从 picker URI 导入 PDF：复制沙箱 → pdfService 提取文本 → 章节切分入库 */
export async function importPdfFromUri(uri: string, fileName: string,
  context: common.UIAbilityContext): Promise<Book> {
  const savedPath = persistImportFile(context, uri, fileName);
  if (!savedPath) {
    throw new Error('无法复制 PDF 到应用目录');
  }
  const doc = new pdfService.PdfDocument();
  let allText = '';
  try {
    const ret = doc.loadDocument(savedPath);
    if (ret !== pdfService.ParseResult.PARSE_SUCCESS) {
      throw new Error(ret === pdfService.ParseResult.PARSE_ERROR_PASSWORD ?
        'PDF 已加密，暂不支持导入' : 'PDF 解析失败（文件可能损坏）');
    }
    const count = doc.getPageCount();
    const pageTexts: string[] = [];
    for (let i = 0; i < count; i++) {
      let pageText = '';
      try {
        const page = doc.getPage(i);
        const objs = page.getGraphicsObjects();
        const textObjs: pdfService.TextObject[] = [];
        for (const o of objs) {
          if (o.type === pdfService.GraphicsObjectType.OBJECT_TEXT) {
            textObjs.push(o as pdfService.TextObject);
          }
        }
        pageText = layoutPdfObjects(textObjs);
        page.release();
      } catch (e) {
        hilog.warn(DOMAIN, 'HarmonyReader', 'pdf page %{public}d extract failed: %{public}s', i, `${e}`);
      }
      pageTexts.push(pageText);
    }
    allText = pageTexts.join('\n\n');
  } finally {
    try {
      doc.releaseDocument();
    } catch (e) {
      // 未成功加载时无需释放
    }
  }
  const text = cleanContent(allText);
  if (text) {
    return importLocalTxt(fileName, text, '');
  }
  // 兜底（v2.1.11）：扫描/图片版 PDF 提不到文字 → 逐页渲染成图片直接展示阅读
  hilog.info(DOMAIN, 'HarmonyReader', 'pdf no text, fallback to image mode: %{public}s', fileName);
  return importPdfAsImages(savedPath, fileName, context);
}

/** 兜底链 A：官方整本转图 convertToImage（PDFKit 内部渲染，兼容性最好），
 * 产物按页码命名于目录中；列出排序后统一重命名为 page_N.jpg，返回成功页数 */
function convertPagesViaDoc(doc: pdfService.PdfDocument, imgDir: string, count: number): number {
  const tmpDir = imgDir + '/cvt';
  try {
    fs.mkdirSync(tmpDir, true);
    const ok = doc.convertToImage(tmpDir, pdfService.ImageFormat.JPEG);
    if (!ok) {
      return 0;
    }
    const names = fs.listFileSync(tmpDir).filter((n: string): boolean => /\.(jpg|jpeg|png)$/i.test(n));
    // 按文件名中的数字排序（多数实现命名为 0..N-1 或 1..N）
    names.sort((a: string, b: string): number => {
      const na = parseInt(a.replace(/\D/g, ''), 10);
      const nb = parseInt(b.replace(/\D/g, ''), 10);
      return (Number.isNaN(na) ? 0 : na) - (Number.isNaN(nb) ? 0 : nb);
    });
    let saved = 0;
    for (let i = 0; i < names.length && i < count; i++) {
      try {
        fs.moveFileSync(`${tmpDir}/${names[i]}`, `${imgDir}/page_${i}.jpg`, 0);
        saved++;
      } catch (e) {
        hilog.warn(DOMAIN, 'HarmonyReader', 'pdf convertToImage move %{public}s failed: %{public}s', names[i], `${e}`);
      }
    }
    return saved;
  } catch (e) {
    hilog.warn(DOMAIN, 'HarmonyReader', 'pdf convertToImage failed: %{public}s', `${e}`);
    return 0;
  } finally {
    try {
      if (fs.accessSync(tmpDir)) {
        removeTree(tmpDir);
      }
    } catch (e) {
      // 目录不存在则无需清理
    }
  }
}

/** 兜底链 B（viaArea=false）：逐页 getPagePixelMap 无参整页渲染；
 * 兜底链 C（viaArea=true）：getAreaPixelMap —— 官方 d.ts 明确 PdfMatrix.width/height
 * 是「相对原始页面的放大比率」而非绝对点尺寸（v2.1.12/13 误传页面点尺寸 595+，
 * 渲染区域被放大数百倍、页面内容缩成图中一点，即用户所见「很小的第一页+大片空白」）。
 * 正确用法：matrix.width=matrix.height=scale（比率），bitmap=页面点尺寸×scale */
async function convertPagesViaPixelMap(doc: pdfService.PdfDocument, imgDir: string,
  count: number, viaArea: boolean): Promise<number> {
  const packer = image.createImagePacker();
  let saved = 0;
  try {
    for (let i = 0; i < count; i++) {
      const page = doc.getPage(i);
      let pixelMap: image.PixelMap | undefined = undefined;
      try {
        if (viaArea) {
          const pw = page.getWidth();
          const ph = page.getHeight();
          // 短边放大到 ~1440px 保证清晰度，上限 3x 防内存膨胀
          const scale = Math.max(1, Math.min(3, 1440 / Math.max(1, Math.min(pw, ph))));
          const matrix = new pdfService.PdfMatrix();
          matrix.x = 0;
          matrix.y = 0;
          matrix.width = scale;   // 比率语义：1 = 整页原始尺寸
          matrix.height = scale;
          matrix.rotate = 0;
          pixelMap = page.getAreaPixelMap(matrix, Math.round(pw * scale),
            Math.round(ph * scale), false, false);
        } else {
          pixelMap = page.getPagePixelMap();
        }
        // v2.1.15：裁剪扫描页四周大片白边 + 放大低分辨率页，
        // 保证扫描页在阅读界面铺满屏幕（白边页经 Contain 显示即「内容很小」）
        try {
          postProcessPagePixelMap(pixelMap);
        } catch (e) {
          // 后处理失败不影响保存原图
        }
        const buf = await packer.packToData(pixelMap, { format: 'image/jpeg', quality: 85 });
        const f = fs.openSync(`${imgDir}/page_${i}.jpg`, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
        try {
          fs.writeSync(f.fd, buf);
        } finally {
          fs.closeSync(f);
        }
        saved++;
      } catch (e) {
        hilog.warn(DOMAIN, 'HarmonyReader', 'pdf image page %{public}d failed: %{public}s', i, `${e}`);
      } finally {
        if (pixelMap) {
          try {
            pixelMap.release();
          } catch (e) {
            // 忽略释放失败
          }
        }
        page.release();
      }
    }
  } finally {
    try {
      packer.release();
    } catch (e) {
      // 忽略释放失败
    }
  }
  return saved;
}

/** 渲染链质量判定：有产物且抽样空白缺陷页不超半数 */
function renderAcceptable(s: RenderSample): boolean {
  return s.checked > 0 && s.blank * 2 <= s.checked;
}

/** 已打开的 PdfDocument 逐页渲染 JPEG 入库（type=12，每页一章） */
async function importPdfAsImages(savedPath: string, fileName: string,
  context: common.UIAbilityContext): Promise<Book> {
  const doc = new pdfService.PdfDocument();
  const ret = doc.loadDocument(savedPath);
  if (ret !== pdfService.ParseResult.PARSE_SUCCESS) {
    try {
      fs.unlinkSync(savedPath);
    } catch (e) {
      // 忽略清理失败
    }
    throw new Error('PDF 无法解析（文件可能损坏）');
  }
  const imgDir = context.filesDir + '/img/pdf_' + Date.now();
  fs.mkdirSync(imgDir, true);
  const name = fileName.replace(/\.[^.]+$/, '').trim() || '未命名文档';
  const book = new Book();
  book.bookUrl = 'loc:' + fileName + ':' + Date.now();
  book.name = name;
  book.author = '本地';
  book.type = BOOK_TYPE_PDF_IMG;
  book.origin = 'loc';
  book.originName = 'PDF 图片';
  book.textPath = '';
  book.imgDir = imgDir;
  book.addTime = Date.now();
  book.latestChapterTime = Date.now();
  book.canUpdate = false;

  const db = DbHelper.getInstance();
  const count = doc.getPageCount();
  let saved = 0;
  try {
    // 渲染链顺序（v2.1.14 重排 + 空白缺陷抽样校验）：
    // B getPagePixelMap（无参整页，最稳）→ 缺陷/失败 → A convertToImage（官方整本转图）
    // → 缺陷/失败 → C getAreaPixelMap（matrix=比率，bitmap=页面尺寸×比率）
    // 每链产物抽样检测「空白/内容缩一角」缺陷，缺陷则清图换链重渲染
    const chains: Array<() => Promise<number>> = [
      (): Promise<number> => convertPagesViaPixelMap(doc, imgDir, count, false),
      async (): Promise<number> => convertPagesViaDoc(doc, imgDir, count),
      (): Promise<number> => convertPagesViaPixelMap(doc, imgDir, count, true)
    ];
    for (const chain of chains) {
      let n = 0;
      try {
        n = await chain();
      } catch (e) {
        hilog.warn(DOMAIN, 'HarmonyReader', 'pdf render chain failed: %{public}s', `${e}`);
      }
      if (n > 0) {
        const sample = await validateRenderedPages(imgDir, count);
        hilog.info(DOMAIN, 'HarmonyReader', 'pdf render chain ok=%{public}d sampled=%{public}d blank=%{public}d',
          n, sample.checked, sample.blank);
        if (renderAcceptable(sample)) {
          saved = n;
          break;
        }
        // 产物存在但空白/缩角缺陷 → 清掉换下一条链重渲染
        clearRenderedPages(imgDir);
      }
    }
  } finally {
    doc.releaseDocument();
  }
  if (saved === 0) {
    try {
      removeTree(imgDir);
      fs.unlinkSync(savedPath);
    } catch (e) {
      // 忽略清理失败
    }
    throw new Error('PDF 渲染失败（无法提取文字也无法转图片）');
  }
  // 每页一章：章节正文即图片占位路径（统一重命名为 page_N.jpg）
  const chapters: BookChapter[] = [];
  for (let i = 0; i < count; i++) {
    if (!fs.accessSync(`${imgDir}/page_${i}.jpg`)) {
      continue;
    }
    const c = new BookChapter();
    c.index = chapters.length;
    c.title = `第 ${i + 1} 页`;
    c.bookUrl = book.bookUrl;
    c.url = IMG_PAGE_PREFIX + imgDir + '/page_' + i + '.jpg';
    chapters.push(c);
  }
  book.totalChapterNum = chapters.length;
  book.latestChapterTitle = chapters[chapters.length - 1].title;
  await db.upsertBook(book);
  await db.saveChapters(book.bookUrl, chapters);
  for (const c of chapters) {
    await db.saveChapterContent(book.bookUrl, c.index, c.url);
  }
  hilog.info(DOMAIN, 'HarmonyReader', 'pdf image import done: %{public}d/%{public}d pages', saved, count);
  return book;
}

/** 收集段落文本：跳过含子段落的节点（表格单元格段落单独收集，避免重复） */
function collectParagraphs(node: HtmlNode, tag: string, out: HtmlNode[]): void {
  for (const child of node.children) {
    if (child.isText) {
      continue;
    }
    if (child.tag === tag) {
      let hasInner = false;
      for (const gc of child.children) {
        if (!gc.isText && gc.tag === tag) {
          hasInner = true;
          break;
        }
      }
      if (!hasInner) {
        out.push(child);
      } else {
        collectParagraphs(child, tag, out);
      }
      continue;
    }
    collectParagraphs(child, tag, out);
  }
}

// ————————————————————————————————————————————————
// v2.2.0 Word(docx) 富文本导入：保留标题层级、表格、内嵌图片，
// 按标题切章生成自包含 HTML（图片 file:// 绝对路径），html:// 占位入库，
// 由 DocViewerPage（Web 组件）完整渲染展示。
// ————————————————————————————————————————————————

/** HTML 文本转义 */
function escHtml(s: string): string {
  return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
}

/** 标签名比较：parseHtml 已将标签统一小写（w:pPr→w:ppr），OOXML 字面量含大写，
 * 故一律按小写比较（v2.2.1 修复 docx 标题/章节识别失效——大写标签名不匹配） */
function tagIs(node: HtmlNode, name: string): boolean {
  return !node.isText && node.tag === name.toLowerCase();
}

/** 文件字节 → base64 data URI（v2.2.1：Office 图片全部内嵌进 HTML——
 * 鸿蒙 Web 对 file:// 页面的 fileAccess 限制多变（v2.2.0 docx 空白根因之一），
 * 自包含 data URI 页面不依赖任何文件访问权限，加载必定成功 */
function fileToDataUri(abs: string): string {
  const f = fs.openSync(abs, fs.OpenMode.READ_ONLY);
  try {
    const size = fs.statSync(f.fd).size;
    if (size <= 0 || size > 12 * 1024 * 1024) {
      return '';   // 超大单图跳过（base64 膨胀约 33%）
    }
    const buf = new ArrayBuffer(size);
    const n = fs.readSync(f.fd, buf);
    const lower = abs.toLowerCase();
    const dot = lower.lastIndexOf('.');
    const ext = dot > 0 ? lower.substring(dot) : '';
    const mime = ext === '.png' ? 'image/png' : ext === '.gif' ? 'image/gif' :
      ext === '.bmp' ? 'image/bmp' : ext === '.webp' ? 'image/webp' : 'image/jpeg';
    const b64 = new util.Base64Helper().encodeToStringSync(new Uint8Array(buf, 0, n));
    return 'data:' + mime + ';base64,' + b64;
  } finally {
    fs.closeSync(f);
  }
}

/** OOXML .rels → rId→base64 data URI 映射（docx/pptx 共用；仅常见位图，emf/wmf 跳过）。
 * relBase：Target 的相对基准目录（docx='word'，pptx slide='ppt/slides'） */
function parseOfficeRels(relsPath: string, extractDir: string, relBase: string): Map<string, string> {
  const map = new Map<string, string>();
  if (!fs.accessSync(relsPath)) {
    return map;
  }
  const root = parseHtml(readAllText(relsPath));
  const rels: HtmlNode[] = [];
  findAllByTag(root, 'relationship', rels);
  for (const r of rels) {
    const id = r.attr('id');
    let target = r.attr('target');
    if (!id || !target) {
      continue;
    }
    // Target 相对 relBase：media/image1.png 或 ../media/image1.png
    target = target.replace(/\\/g, '/');
    let clean = relBase;
    for (const seg of target.split('/')) {
      if (seg === '..') {
        const idx = clean.lastIndexOf('/');
        clean = idx > 0 ? clean.substring(0, idx) : '';
      } else if (seg !== '.' && seg.length > 0) {
        clean = clean.length > 0 ? clean + '/' + seg : seg;
      }
    }
    const abs = extractDir + '/' + clean;
    const lower = clean.toLowerCase();
    if (!lower.endsWith('.png') && !lower.endsWith('.jpg') && !lower.endsWith('.jpeg') &&
      !lower.endsWith('.gif') && !lower.endsWith('.bmp') && !lower.endsWith('.webp')) {
      continue;
    }
    if (!fs.accessSync(abs)) {
      continue;
    }
    const uri = fileToDataUri(abs);
    if (uri) {
      map.set(id, uri);
    }
  }
  return map;
}

/** 段落内联渲染：文本 run + 换行/制表 + 内嵌图片（a:blip@r:embed → rels） */
function renderDocxRunsHtml(p: HtmlNode, rels: Map<string, string>): string {
  let out = '';
  const walk = (n: HtmlNode): void => {
    for (const ch of n.children) {
      if (ch.isText) {
        continue;
      }
      if (tagIs(ch, 'w:t')) {
        out += escHtml(nodeText(ch));
      } else if (tagIs(ch, 'w:br') || tagIs(ch, 'w:cr')) {
        out += '<br/>';
      } else if (tagIs(ch, 'w:tab')) {
        out += '&nbsp;&nbsp;&nbsp;&nbsp;';
      } else if (tagIs(ch, 'w:object') || tagIs(ch, 'mc:alternatecontent')) {
        // 跳过 OLE 对象备选内容
      } else {
        walk(ch);
      }
    }
  };
  // 图片：blip 引用（r:embed / r:link）；v2.2.2 补 v:imagedata 备选图片
  // （mc:AlternateContent 的 Fallback、旧版 w:pict 形状、图表预览图均走 r:id/r-image）
  const blips: HtmlNode[] = [];
  findAllByTag(p, 'a:blip', blips);
  const imgdatas: HtmlNode[] = [];
  findAllByTag(p, 'v:imagedata', imgdatas);
  const drawn = new Set<string>();
  walk(p);
  for (const b of blips) {
    const rid = b.attr('r:embed') || b.attr('r:link');
    if (!rid || drawn.has(rid)) {
      continue;
    }
    const uri = rels.get(rid);
    if (uri) {
      drawn.add(rid);
      out += `<img src="${uri}"/>`;   // v2.2.1：rels 值为 base64 data URI，自包含无 file:// 依赖
    }
  }
  for (const b of imgdatas) {
    const rid = b.attr('r:id') || b.attr('r-image') || b.attr('r-link');
    if (!rid || drawn.has(rid)) {
      continue;
    }
    const uri = rels.get(rid);
    if (uri) {
      drawn.add(rid);
      out += `<img src="${uri}"/>`;
    }
  }
  return out;
}

/** 表格 → HTML table（行/单元格段落合并；空文本单元格保留占位） */
function renderDocxTableHtml(tbl: HtmlNode, rels: Map<string, string>): string {
  const rows: HtmlNode[] = [];
  findAllByTag(tbl, 'w:tr', rows);
  // 嵌套表格场景：仅取本层行（子表在 tc 内部，findAllByTag 会取到——过滤含 w:tbl 的行）
  const topRows: HtmlNode[] = [];
  for (const tr of rows) {
    let inNested = false;
    let anc = tr.parent;
    while (anc) {
      if (tagIs(anc, 'w:tbl') && anc !== tbl) {
        inNested = true;
        break;
      }
      anc = anc.parent;
    }
    if (!inNested) {
      topRows.push(tr);
    }
  }
  let out = '<table>';
  for (const tr of topRows) {
    out += '<tr>';
    for (const tc of tr.children) {
      if (!tagIs(tc, 'w:tc')) {
        continue;
      }
      let cell = '';
      for (const pc of tc.children) {
        if (tagIs(pc, 'w:p')) {
          const inner = renderDocxRunsHtml(pc, rels);
          if (inner.trim()) {
            cell += `<p>${inner}</p>`;
          }
        }
      }
      out += `<td>${cell}</td>`;
    }
    out += '</tr>';
  }
  out += '</table>';
  return out;
}

/** 段落标题级别：pStyle val（Heading1..6/标题）或 outlineLvl；0 = 正文 */
function docxHeadingLevel(p: HtmlNode): number {
  for (const ch of p.children) {
    if (ch.isText) {
      continue;
    }
    if (tagIs(ch, 'w:pPr')) {
      for (const pr of ch.children) {
        if (pr.isText) {
          continue;
        }
        if (tagIs(pr, 'w:pStyle')) {
          const v = pr.attr('w:val') || pr.attr('val');
          const m = /^heading\s*([1-6])$/i.exec(v) || /^h([1-6])$/i.exec(v);
          if (m) {
            return Number.parseInt(m[1], 10);
          }
          if (/^标题\s*([1-6])$/.test(v)) {
            return Number.parseInt(/标题\s*([1-6])/.exec(v)![1], 10);
          }
        }
        if (tagIs(pr, 'w:outlineLvl')) {
          const v = Number.parseInt(pr.attr('w:val') || pr.attr('val') || '-1', 10);
          if (v >= 0 && v <= 5) {
            return v + 1;
          }
        }
      }
    }
  }
  return 0;
}

/** body 直接子节点按文档顺序 → HTML 块 + 标题记录（level, 块索引） */
interface DocxBlock {
  html: string;
  heading: number;      // >0 = 该块为标题
}

function buildDocxBlocks(body: HtmlNode, rels: Map<string, string>): DocxBlock[] {
  const blocks: DocxBlock[] = [];
  // 递归下钻：Word 段落/表格常被 w:sdt / w:sdtContent / w:customXml 等容器包裹，
  // 只取 body 直接子节点会整段丢失（v2.2.2 修复「Word 空白」根因之一）
  const emitPara = (p: HtmlNode): void => {
    const level = docxHeadingLevel(p);
    const inner = renderDocxRunsHtml(p, rels);
    if (!inner.trim()) {
      return;
    }
    // v2.2.8：跳过「不可见段落」——只含空白/&nbsp;/制表符的段落不产出，
    // 消除 Word 模板大量空段造成的连续大空白（图片段落不受影响）
    const visible = inner.replace(/<[^>]+>/g, '').replace(/&nbsp;/g, ' ')
      .replace(/\s/g, '');
    if (!visible && inner.indexOf('<img') < 0) {
      return;
    }
    if (level > 0) {
      blocks.push({ html: `<h${level}>${inner}</h${level}>`, heading: level });
    } else {
      blocks.push({ html: `<p>${inner}</p>`, heading: 0 });
    }
  };
  const walk = (node: HtmlNode, depth: number): void => {
    for (const ch of node.children) {
      if (ch.isText) {
        continue;
      }
      if (tagIs(ch, 'w:p')) {
        emitPara(ch);
      } else if (tagIs(ch, 'w:tbl')) {
        blocks.push({ html: renderDocxTableHtml(ch, rels), heading: 0 });
      } else if (tagIs(ch, 'w:sectPr') || tagIs(ch, 'w:bookmarkStart') ||
        tagIs(ch, 'w:bookmarkEnd') || tagIs(ch, 'w:proofErr')) {
        continue;
      } else if (depth < 6) {
        // 未知容器（sdt/sdtContent/customXml/body 变体等）：继续下钻找段落/表格
        walk(ch, depth + 1);
      }
    }
  };
  walk(body, 0);
  return blocks;
}

/** Office 文档章节缓冲：标题 + 完整自包含 HTML（含内联样式、data URI 图片） */
export interface OfficeChapter {
  title: string;
  html: string;
}

/**
 * 统一落盘 Office HTML 书（docx/xlsx/pptx 共用）：
 *  - 每章写 chap_i.html 到持久 docDir（Web 端经 DocViewerPage 用 loadData 读取，不依赖 file://）
 *  - 章节 url = html://<路径> 占位；book.imgDir = docDir（deleteBook 按 img_dir removeTree 自动清理）
 */
export async function saveOfficeHtmlBook(name: string, fileName: string, stamp: number,
  type: number, originName: string, docDir: string, chaps: OfficeChapter[]): Promise<Book> {
  const book = new Book();
  book.bookUrl = 'loc:' + fileName + ':' + stamp;
  book.name = name;
  book.author = '本地';
  book.type = type;
  book.origin = 'loc';
  book.originName = originName;
  book.textPath = '';
  book.imgDir = docDir;
  book.addTime = stamp;
  book.latestChapterTime = stamp;
  book.canUpdate = false;
  const chapters: BookChapter[] = [];
  for (let i = 0; i < chaps.length; i++) {
    const c = new BookChapter();
    c.index = i;
    c.title = chaps[i].title;
    c.bookUrl = book.bookUrl;
    c.url = HTML_PAGE_PREFIX + docDir + '/chap_' + i + '.html';
    chapters.push(c);
  }
  book.totalChapterNum = chapters.length;
  if (chapters.length > 0) {
    book.latestChapterTitle = chapters[chapters.length - 1].title;
  }
  for (let i = 0; i < chaps.length; i++) {
    const chapPath = docDir + '/chap_' + i + '.html';
    const f = fs.openSync(chapPath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
    try {
      fs.writeSync(f.fd, chaps[i].html);
    } finally {
      fs.closeSync(f);
    }
    // v2.2.4：落盘完整性校验——写入为空/截断即阻断入库，
    // 避免生成「章节文件存在但内容为空」的空白书（打开空白的另一来源）
    try {
      const st = fs.statSync(chapPath);
      const expect = chaps[i].html.length;
      if (st.size <= 0 || st.size < expect - 64) {
        throw new Error(`章节「${chaps[i].title}」写入不完整（${st.size}/${expect}）`);
      }
    } catch (e) {
      hilog.error(DOMAIN, 'HarmonyReader', 'office chap write verify failed: %{public}s', `${e}`);
      throw new Error('文档章节保存失败，请重新导入');
    }
  }
  const db = DbHelper.getInstance();
  await db.upsertBook(book);
  await db.saveChapters(book.bookUrl, chapters);
  for (const c of chapters) {
    await db.saveChapterContent(book.bookUrl, c.index, c.url);
  }
  return book;
}

/** 组装完整 HTML 文档外壳（内联样式 + body） */
function wrapHtml(css: string, bodyHtml: string): string {
  return '<!DOCTYPE html><html><head><meta charset="utf-8">' +
    '<meta name="viewport" content="width=device-width,initial-scale=1.0">' +
    '<style>' + css + '</style></head><body>' + bodyHtml + '</body></html>';
}

/** docx 阅读器共用样式（浅色纸张 + 表格边框 + 图片自适应） */
export function docxViewerCss(): string {
  // v2.2.8：收紧段距/标题距（Word 模板自带大量空段，渲染端再压缩留白）
  return 'body{margin:0;padding:14px 18px 36px;font-family:system-ui,sans-serif;' +
    'font-size:17px;line-height:1.62;color:#1a1a1a;word-break:break-word;}' +
    'h1,h2,h3,h4,h5,h6{line-height:1.35;margin:.8em 0 .4em;font-weight:700;}' +
    'h1{font-size:1.5em}h2{font-size:1.3em}h3{font-size:1.17em}h4{font-size:1.08em}' +
    'p{margin:.34em 0}' +
    'img{max-width:100%;height:auto;display:block;margin:.8em auto;border-radius:4px}' +
    'table{border-collapse:collapse;width:100%;margin:.9em 0;font-size:.92em}' +
    'td,th{border:1px solid #9aa3ad;padding:7px 9px;vertical-align:top;text-align:left}' +
    'tr:nth-child(even) td{background:rgba(120,130,145,.10)}';
}

/** 从 picker URI 导入 DOCX：解压 → document.xml 富文本块 → 按标题切章 → html:// 入库 */
export async function importDocxFromUri(uri: string, fileName: string,
  context: common.UIAbilityContext): Promise<Book> {
  const savedPath = persistImportFile(context, uri, fileName);
  if (!savedPath) {
    throw new Error('无法复制文档到应用目录');
  }
  const stamp = Date.now();
  // 解压到临时目录；图片保留在持久 doc 目录（Web file:// 直接引用）
  const tmpDir = context.filesDir + '/docx_tmp_' + stamp;
  const docDir = context.filesDir + '/docx/doc_' + stamp;
  fs.mkdirSync(tmpDir, true);
  fs.mkdirSync(docDir, true);
  const name = fileName.replace(/\.[^.]+$/, '').trim() || '未命名文档';
  try {
    const extractDir = await decompressOfficeZip(savedPath, tmpDir);
    const docPath = extractDir + '/word/document.xml';
    if (!fs.accessSync(docPath)) {
      throw new Error('缺少 word/document.xml（文件可能损坏或非 docx）');
    }
    const rels = parseOfficeRels(extractDir + '/word/_rels/document.xml.rels', extractDir, 'word');
    const root = parseHtml(readAllText(docPath));
    const bodies: HtmlNode[] = [];
    findAllByTag(root, 'w:body', bodies);
    let blocks: DocxBlock[] = [];
    if (bodies.length > 0) {
      blocks = buildDocxBlocks(bodies[0], rels);
    } else {
      // 无 w: 命名空间（罕见宽松文档）：退回 p/table 通用标签
      const fb = new HtmlNode();
      fb.tag = 'w:body';
      fb.children = root.children;
      blocks = buildDocxBlocks(fb, rels);
    }
    if (blocks.length === 0) {
      throw new Error('未从文档中提取到内容');
    }
    // 切章：按最小标题级别切；无标题则全书一章
    let splitLevel = 0;
    for (const b of blocks) {
      if (b.heading > 0 && (splitLevel === 0 || b.heading < splitLevel)) {
        splitLevel = b.heading;
      }
    }
    interface ChapBuf {
      title: string;
      htmlParts: string[];
      hasBody: boolean;   // v2.2.5：是否已含正文块（非标题）
    }
    const chapList: ChapBuf[] = [];
    let cur: ChapBuf = { title: name, htmlParts: [], hasBody: false };
    for (const b of blocks) {
      // v2.2.5：仅当当前章已有正文块才切章——文档开头的封面标题/
      // 文档主标题（同样是 Heading1）不再单独成「只有标题的一章」
      if (b.heading === splitLevel && cur.hasBody) {
        chapList.push(cur);
        const t = b.html.replace(/<[^>]+>/g, '').trim();
        cur = { title: t || name, htmlParts: [b.html], hasBody: false };
      } else {
        cur.htmlParts.push(b.html);
        if (b.heading === 0) {
          cur.hasBody = true;
        }
      }
    }
    chapList.push(cur);
    // 统一落盘（v2.2.1：走共用 Office HTML 落盘，章节为自包含 HTML）
    const chaps: OfficeChapter[] = [];
    for (const c of chapList) {
      chaps.push({ title: c.title, html: wrapHtml(docxViewerCss(), c.htmlParts.join('\n')) });
    }
    const book = await saveOfficeHtmlBook(name, fileName, stamp, BOOK_TYPE_DOCX,
      '办公文档', docDir, chaps);
    hilog.info(DOMAIN, 'HarmonyReader', 'docx rich import done: %{public}d blocks %{public}d chapters',
      blocks.length, chaps.length);
    return book;
  } finally {
    try {
      removeTree(tmpDir);
    } catch (e) {
      hilog.warn(DOMAIN, 'HarmonyReader', 'docx tmp cleanup: %{public}s', `${e}`);
    }
  }
}

// ————————————————————————————————————————————————
// v2.2.0 .doc 旧格式导入：文件头嗅探路由
//   PK\x03\x04(zip) → 按 docx 富文本导入；{\rtf → RTF 控制字剥离；
//   D0CF11E0(OLE2) → WordDocument 流启发式文本提取（纯文本章节切分入库）
// ————————————————————————————————————————————————

function readFileHead(path: string, n: number): Uint8Array {
  const f = fs.openSync(path, fs.OpenMode.READ_ONLY);
  try {
    const buf = new ArrayBuffer(n);
    const len = fs.readSync(f.fd, buf);
    return new Uint8Array(buf, 0, len);
  } finally {
    fs.closeSync(f);
  }
}

/** RTF → 纯文本：状态机剥离控制字，\par 换行，\'xx 十六进制字节合并解码 */
function rtfToText(data: Uint8Array): string {
  // 宽松策略：先转 latin1 字符串，正则剥离
  let s = '';
  const CHUNK = 8192;
  for (let i = 0; i < data.length; i += CHUNK) {
    s += String.fromCharCode(...Array.from(data.slice(i, Math.min(i + CHUNK, data.length))));
  }
  // 跳过组（字体表等简单正则无法完美处理，容忍少量泄漏）
  s = s.replace(/\{\\\*[^{}]|\{\\\*[^{}]*\{[^{}]*\}[^{}]*\}/g, '');
  s = s.replace(/\\par[d]?/g, '\n');
  s = s.replace(/\\line/g, '\n');
  s = s.replace(/\\tab/g, ' ');
  s = s.replace(/\\u(-?\d+)\??/g, (m: string, p1: string): string => {
    const code = Number.parseInt(p1, 10);
    return code >= 0 ? String.fromCharCode(code) : '';
  });
  s = s.replace(/\\'[0-9a-fA-F]{2}/g, '') // 多字节尾随：直接去除（GBK 场景有限）
    .replace(/\\[a-zA-Z]+-?\d*\s?/g, '')
    .replace(/[{}]/g, '');
  return s;
}

/** OLE2(.doc) 文本提取（启发式）：定位 WordDocument 目录项 → 按 sector 链读取，
 * 再在流内提取可打印 UTF-16LE/CP1252 文本段。精度有限，够旧 .doc 阅读兜底。 */
/** OLE2：读取指定名称流（WordDocument / Workbook / PowerPoint Document）原始字节 */
function ole2ReadNamedStream(path: string, wantName: string): Uint8Array | undefined {
  const f = fs.openSync(path, fs.OpenMode.READ_ONLY);
  try {
    const size = fs.statSync(f.fd).size;
    const buf = new ArrayBuffer(size);
    fs.readSync(f.fd, buf);
    const d = new Uint8Array(buf);
    const u16 = (o: number): number => d[o] | (d[o + 1] << 8);
    const u32 = (o: number): number =>
      (d[o] | (d[o + 1] << 8) | (d[o + 2] << 16) | (d[o + 3] << 24)) >>> 0;
    const sectorSize = 1 << u16(30);   // 通常 512
    const miniCutoff = u32(56);
    const firstDirSector = u32(48);
    const difat = new Uint32Array(109);
    for (let i = 0; i < 109; i++) {
      difat[i] = u32(76 + i * 4);
    }
    const sectorOff = (sid: number): number => (sid + 1) * sectorSize;
    // FAT（DIFAT 链拼接，够 44MB；更大文档罕见）
    let difatSid = u32(68);
    let guard = 0;
    const fatSecs: number[] = [];
    for (let i = 0; i < 109; i++) {
      if (difat[i] < 0xFFFFFFFE) {
        fatSecs.push(difat[i]);
      }
    }
    while (difatSid < 0xFFFFFFFE && guard++ < 1000) {
      const off = sectorOff(difatSid);
      if (off + sectorSize > size) {
        break;
      }
      const cnt = (sectorSize >> 2) - 1;
      for (let i = 0; i < cnt; i++) {
        const v = u32(off + i * 4);
        if (v < 0xFFFFFFFE) {
          fatSecs.push(v);
        }
      }
      difatSid = u32(off + cnt * 4);
    }
    const fatOf = (sid: number): number => {
      const fatSectorIdx = Math.floor((sid * 4) / sectorSize);
      const fatSectorId = fatSecs[fatSectorIdx];
      if (fatSectorId === undefined || fatSectorId >= 0xFFFFFFFE) {
        return 0xFFFFFFFE;
      }
      return u32(sectorOff(fatSectorId) + (sid * 4) % sectorSize);
    };
    // 目录链
    const dirSecs: number[] = [];
    let s2 = firstDirSector;
    let g2 = 0;
    while (s2 < 0xFFFFFFFE && g2++ < 100000) {
      dirSecs.push(s2);
      s2 = fatOf(s2);
    }
    // miniFAT 起点（header 44/0x2c）与数量（header 40/0x28）：mini 流必须沿 miniFAT 链，
    // 而非 FAT——v2.2.1 修复 .doc（WordDocument 常 < 4096 走 mini 流）正文截断/识别失败根因
    const miniFatStart = u32(44);
    const miniFatCount = u32(40);
    const miniFatSecs: number[] = [];
    {
      let ms = miniFatStart;
      let mg = 0;
      while (ms < 0xFFFFFFFE && mg++ < (miniFatCount > 0 ? miniFatCount + 4 : 100000)) {
        miniFatSecs.push(ms);
        ms = fatOf(ms);
      }
    }
    const miniFatOf = (msid: number): number => {
      const idx = Math.floor((msid * 4) / sectorSize);
      const sec = miniFatSecs[idx];
      if (sec === undefined || sec >= 0xFFFFFFFE) {
        return 0xFFFFFFFE;
      }
      return u32(sectorOff(sec) + (msid * 4) % sectorSize);
    };
    const readChain = (start: number, isMini: boolean, miniStart: number,
      streamSize: number): Uint8Array => {
      const out = new Uint8Array(streamSize);
      if (isMini) {
        const miniSectorSize = 64;
        let sid = start;
        let pos = 0;
        let off0 = sectorOff(miniStart);
        let g3 = 0;
        while (sid < 0xFFFFFFFE && pos < streamSize && g3++ < 200000) {
          const moff = off0 + sid * miniSectorSize;
          const n = Math.min(miniSectorSize, streamSize - pos);
          if (moff + n <= size) {
            out.set(d.subarray(moff, moff + n), pos);
          }
          pos += n;
          sid = miniFatOf(sid);   // 修正：沿 miniFAT 链，此前误用 FAT
        }
        return out;
      }
      let sid2 = start;
      let pos2 = 0;
      let g4 = 0;
      while (sid2 < 0xFFFFFFFE && pos2 < streamSize && g4++ < 200000) {
        const so = sectorOff(sid2);
        const n = Math.min(sectorSize, streamSize - pos2);
        if (so + n <= size) {
          out.set(d.subarray(so, so + n), pos2);
        }
        pos2 += n;
        sid2 = fatOf(sid2);
      }
      return out;
    };
    // 扫描目录项找 WordDocument 与 Root
    let wdEntryOff = -1;
    let rootStart = 0;
    let rootSize = 0;
    for (const ds of dirSecs) {
      const base = sectorOff(ds);
      for (let e = 0; e < sectorSize / 128; e++) {
        const eoff = base + e * 128;
        if (eoff + 128 > size) {
          break;
        }
        const nameLen = u16(eoff + 64);
        if (nameLen < 4 || nameLen > 64) {
          continue;
        }
        let name = '';
        for (let c = 0; c + 1 < nameLen; c += 2) {
          name += String.fromCharCode(u16(eoff + c));
        }
        const type = d[eoff + 66];
        const startSec = u32(eoff + 116);
        const szLow = u32(eoff + 120);
        if (name === 'Root Entry') {
          rootStart = startSec;
          rootSize = szLow;
        } else if (name === wantName && type === 2) {
          wdEntryOff = eoff;
        }
      }
    }
    if (wdEntryOff < 0) {
      return undefined;
    }
    const wdStart = u32(wdEntryOff + 116);
    const wdSize = u32(wdEntryOff + 120);
    if (wdSize <= 0 || wdSize > 64 * 1024 * 1024) {
      return undefined;
    }
    const isMini = wdSize < miniCutoff;
    return readChain(wdStart, isMini, rootStart, wdSize);
  } finally {
    fs.closeSync(f);
  }
}

/** .doc 正文：收集全部可打印文本段（v2.2.5：旧版只取最长一段，
 * 被二进制结构打断的正文全部丢失——表现为「只看到标题」）。
 * UTF-16LE 与 GBK 两通道分别收集，取总字数多者。 */
function ole2WordText(path: string): string {
  const wd = ole2ReadNamedStream(path, 'WordDocument');
  if (!wd || wd.length === 0) {
    return '';
  }
  const u16segs = scanTextRun(wd, true);
  // 8 位压缩文本（Word 97 ANSI 单字节，中文多为 GBK）：整段 gbk 解码再收集全部可打印段
  let ansi = '';
  try {
    ansi = new util.TextDecoder('gbk', { ignoreBOM: true, fatal: false }).decodeToString(wd);
  } catch (e) {
    ansi = '';
  }
  const ansiSegs = scanTextRunFromStr(ansi);
  let total = 0;
  for (const s of ansiSegs) {
    total += s.length;
  }
  let total16 = 0;
  for (const s of u16segs) {
    total16 += s.length;
  }
  const picked = total > total16 ? ansiSegs : u16segs;
  return picked.join('\n');
}

/** 字节流按 UTF-16LE 收集全部可打印段（≥2 字符，过滤二进制噪声） */
function scanTextRun(wd: Uint8Array, asUtf16: boolean): string[] {
  const segs: string[] = [];
  if (!asUtf16) {
    return segs;
  }
  let run = '';
  const push = (): void => {
    const t = run.trim();
    if (t.length >= 2) {
      segs.push(t);
    }
    run = '';
  };
  for (let i = 0; i + 1 < wd.length; i += 2) {
    const code = wd[i] | (wd[i + 1] << 8);
    const ok = (code >= 0x20 && code <= 0x7E) || code === 0x0A || code === 0x0D ||
      (code >= 0x4E00 && code <= 0x9FFF) || (code >= 0x3000 && code <= 0x303F) ||
      (code >= 0xFF00 && code <= 0xFFEF) || code === 0x2018 || code === 0x2019 ||
      code === 0x201C || code === 0x201D || code === 0x2013 || code === 0x2014 ||
      (code >= 0x00C0 && code <= 0x024F);
    if (ok) {
      run += String.fromCharCode(code === 0x0D ? 0x0A : code);
    } else {
      push();
    }
  }
  push();
  return segs;
}

/** 已解码字符串收集全部可打印段（含 CJK），用于 GBK 文本段 */
function scanTextRunFromStr(s: string): string[] {
  const segs: string[] = [];
  let run = '';
  const push = (): void => {
    const t = run.trim();
    if (t.length >= 2) {
      segs.push(t);
    }
    run = '';
  };
  for (let i = 0; i < s.length; i++) {
    const code = s.charCodeAt(i);
    const ok = (code >= 0x20 && code <= 0x7E) || code === 0x0A ||
      (code >= 0x4E00 && code <= 0x9FFF) || (code >= 0x3000 && code <= 0x303F) ||
      (code >= 0xFF00 && code <= 0xFFEF) || (code >= 0x00C0 && code <= 0x024F);
    if (ok) {
      run += s.charAt(i);
    } else {
      push();
    }
  }
  push();
  return segs;
}

/** 从 picker URI 导入 .doc（旧格式）：嗅探 zip/RTF/OLE2 分发 */
export async function importDocFromUri(uri: string, fileName: string,
  context: common.UIAbilityContext): Promise<Book> {
  const savedPath = persistImportFile(context, uri, fileName);
  if (!savedPath) {
    throw new Error('无法复制文档到应用目录');
  }
  const head = readFileHead(savedPath, 8);
  // zip（实为 docx）→ 富文本链（importDocxFromUri 会再 persist 一份，直接内部处理）
  if (head.length >= 2 && head[0] === 0x50 && head[1] === 0x4B) {
    fs.unlinkSync(savedPath);
    return importDocxFromUri(uri, fileName, context);
  }
  let text = '';
  if (head.length >= 4 && head[0] === 0x7B && head[1] === 0x5C && head[2] === 0x72 &&
    head[3] === 0x74) {
    // {\rtf
    const f = fs.openSync(savedPath, fs.OpenMode.READ_ONLY);
    try {
      const size = fs.statSync(f.fd).size;
      const buf = new ArrayBuffer(size);
      fs.readSync(f.fd, buf);
      text = rtfToText(new Uint8Array(buf));
    } finally {
      fs.closeSync(f);
    }
  } else if (head.length >= 4 && head[0] === 0xD0 && head[1] === 0xCF) {
    // OLE2
    try {
      text = ole2WordText(savedPath);
    } catch (e) {
      hilog.warn(DOMAIN, 'HarmonyReader', 'ole2 extract failed: %{public}s', `${e}`);
    }
  }
  text = cleanContent(text).replace(/\u0007/g, '\n').replace(/\uFFFD/g, '').trim();
  if (!text) {
    try {
      fs.unlinkSync(savedPath);
    } catch (e) {
      // 忽略
    }
    throw new Error('旧版 .doc 无法解析（建议另存为 .docx 后导入）');
  }
  return importLocalTxt(fileName, text, savedPath);
}

// ————————————————————————————————————————————————
// v2.2.1 Excel(xlsx) OOXML 导入：sharedStrings + worksheets → HTML 表格
//   每 sheet 一章；图片走 xlsx 内嵌暂不强解（表格为主），数字/日期/共享字符串还原
// ————————————————————————————————————————————————

/** 列字母 → 0 基列号（A→0, Z→25, AA→26） */
function colLetterToIndex(ref: string): number {
  let n = 0;
  for (let i = 0; i < ref.length; i++) {
    const c = ref.charCodeAt(i);
    if (c >= 65 && c <= 90) {
      n = n * 26 + (c - 64);
    } else if (c >= 97 && c <= 122) {
      n = n * 26 + (c - 96);
    } else {
      break;
    }
  }
  return Math.max(0, n - 1);
}

/** xlsx sharedStrings.xml → 索引→文本 */
function readXlsxSharedStrings(path: string): string[] {
  const out: string[] = [];
  if (!fs.accessSync(path)) {
    return out;
  }
  const root = parseHtml(readAllText(path));
  const sis: HtmlNode[] = [];
  findAllByTag(root, 'si', sis);
  for (const si of sis) {
    // 富文本 si 内含多个 r/t；纯文本直接 t。取全部 t 文本拼接
    const ts: HtmlNode[] = [];
    findAllByTag(si, 't', ts);
    let s = '';
    for (const t of ts) {
      s += nodeText(t);
    }
    out.push(s);
  }
  return out;
}

/** 单个 worksheet.xml → 二维网格（稀疏填充；c@r 定位，t=s 查共享串，inlineStr 取内联） */
function readXlsxSheetGrid(path: string, shared: string[]): string[][] {
  const root = parseHtml(readAllText(path));
  const rows: HtmlNode[] = [];
  findAllByTag(root, 'row', rows);
  const grid: string[][] = [];
  for (const row of rows) {
    const cells: HtmlNode[] = [];
    findAllByTag(row, 'c', cells);
    // 本行按 ref 列展开；无 ref 顺序递增
    let seqCol = 0;
    const rowArr: string[] = [];
    let maxCol = -1;
    const colVal = new Map<number, string>();
    for (const c of cells) {
      const ref = c.attr('r') || '';
      const col = ref ? colLetterToIndex(ref) : seqCol;
      seqCol = col + 1;
      const t = (c.attr('t') || 'n').toLowerCase();
      let val = '';
      if (t === 'inlinestr') {
        const ts: HtmlNode[] = [];
        findAllByTag(c, 't', ts);
        for (const tn of ts) {
          val += nodeText(tn);
        }
      } else {
        const vNodes: HtmlNode[] = [];
        findAllByTag(c, 'v', vNodes);
        const raw = vNodes.length > 0 ? nodeText(vNodes[0]) : '';
        if (t === 's') {
          const idx = Number.parseInt(raw, 10);
          val = (!Number.isNaN(idx) && idx >= 0 && idx < shared.length) ? shared[idx] : raw;
        } else if (t === 'str') {
          val = raw;   // 公式缓存字符串
        } else {
          val = raw;   // 数字/日期序列号原样
        }
      }
      colVal.set(col, val);
      if (col > maxCol) {
        maxCol = col;
      }
    }
    if (maxCol < 0) {
      continue;
    }
    for (let i = 0; i <= maxCol; i++) {
      rowArr.push(colVal.get(i) || '');
    }
    grid.push(rowArr);
  }
  return grid;
}

/** 网格 → HTML table（首行做表头） */
function gridToHtmlTable(grid: string[][]): string {
  if (grid.length === 0) {
    return '';
  }
  let cols = 0;
  for (const r of grid) {
    if (r.length > cols) {
      cols = r.length;
    }
  }
  let out = '<table>';
  grid.forEach((r: string[], ri: number): void => {
    out += '<tr>';
    for (let i = 0; i < cols; i++) {
      const v = escHtml(r[i] || '');
      out += ri === 0 ? `<th>${v}</th>` : `<td>${v}</td>`;
    }
    out += '</tr>';
  });
  out += '</table>';
  return out;
}

/** xlsx 阅读器样式（表格密集：紧凑字号 + 横向滚动） */
export function xlsxViewerCss(): string {
  return 'body{margin:0;padding:14px 14px 40px;font-family:system-ui,sans-serif;' +
    'font-size:15px;line-height:1.5;color:#1a1a1a;}' +
    'h2{font-size:1.15em;margin:.4em 0 .6em;color:#1F6FEB}' +
    'table{border-collapse:collapse;width:100%;margin:.5em 0;font-size:.9em}' +
    'th,td{border:1px solid #9aa3ad;padding:6px 8px;vertical-align:top;text-align:left;' +
    'max-width:280px;word-break:break-word}' +
    'th{background:rgba(31,111,235,.12);font-weight:600;position:sticky;top:0}' +
    'tr:nth-child(even) td{background:rgba(120,130,145,.08)}';
}

/** 从 picker URI 导入 XLSX：解压 → workbook.xml sheet 列表 → 每 sheet 网格表格 → html:// 入库 */
export async function importXlsxFromUri(uri: string, fileName: string,
  context: common.UIAbilityContext): Promise<Book> {
  const savedPath = persistImportFile(context, uri, fileName);
  if (!savedPath) {
    throw new Error('无法复制文档到应用目录');
  }
  const stamp = Date.now();
  const tmpDir = context.filesDir + '/xlsx_tmp_' + stamp;
  const docDir = context.filesDir + '/xlsx/doc_' + stamp;
  fs.mkdirSync(tmpDir, true);
  fs.mkdirSync(docDir, true);
  const name = fileName.replace(/\.[^.]+$/, '').trim() || '未命名表格';
  try {
    const extractDir = await decompressOfficeZip(savedPath, tmpDir);
    const wbPath = extractDir + '/xl/workbook.xml';
    if (!fs.accessSync(wbPath)) {
      throw new Error('缺少 xl/workbook.xml（文件可能损坏或非 xlsx）');
    }
    const shared = readXlsxSharedStrings(extractDir + '/xl/sharedStrings.xml');
    // workbook rels：rId → worksheets/sheetN.xml
    const sheetTarget = new Map<string, string>();
    const wbRelsPath = extractDir + '/xl/_rels/workbook.xml.rels';
    if (fs.accessSync(wbRelsPath)) {
      const rroot = parseHtml(readAllText(wbRelsPath));
      const rels: HtmlNode[] = [];
      findAllByTag(rroot, 'relationship', rels);
      for (const r of rels) {
        const id = r.attr('id');
        const target = r.attr('target');
        if (id && target) {
          // v2.2.3：保留绝对包路径前导 /（WPS/Google Sheets 导出常见 Target="/xl/..."），
          // 解析时按包根处理；相对路径去 ./ 后按 xl/ 基准解析
          sheetTarget.set(id, target.replace(/^\.\//, ''));
        }
      }
    }
    // sheet 名 + r:id（默认 xl:/relationships，兼容多命名空间前缀，用后缀匹配 id 属性）
    const wbRoot = parseHtml(readAllText(wbPath));
    const sheets: HtmlNode[] = [];
    findAllByTag(wbRoot, 'sheet', sheets);
    const chaps: OfficeChapter[] = [];
    let idx = 0;
    for (const sh of sheets) {
      const sname = sh.attr('name') || `工作表${idx + 1}`;
      const rid = sh.attr('r:id') || sh.attr('id');
      let target = rid ? sheetTarget.get(rid) : undefined;
      let sheetPath: string;
      if (target && target.startsWith('/')) {
        sheetPath = extractDir + target;                     // 绝对包路径 /xl/...
      } else {
        sheetPath = extractDir + '/xl/' + (target ||
          ('worksheets/sheet' + (idx + 1) + '.xml'));        // 相对/约定回退
      }
      if (!fs.accessSync(sheetPath)) {
        // 再试约定位置（rels 指错时兜底）
        const fallback = extractDir + '/xl/worksheets/sheet' + (idx + 1) + '.xml';
        if (fs.accessSync(fallback)) {
          sheetPath = fallback;
        } else {
          idx++;
          continue;
        }
      }
      const grid = readXlsxSheetGrid(sheetPath, shared);
      if (grid.length === 0) {
        idx++;
        continue;
      }
      const body = `<h2>${escHtml(sname)}</h2>` + gridToHtmlTable(grid);
      chaps.push({ title: sname, html: wrapHtml(xlsxViewerCss(), body) });
      idx++;
    }
    if (chaps.length === 0) {
      throw new Error('未从表格中提取到内容');
    }
    const book = await saveOfficeHtmlBook(name, fileName, stamp, BOOK_TYPE_XLSX,
      'Excel 表格', docDir, chaps);
    hilog.info(DOMAIN, 'HarmonyReader', 'xlsx import done: %{public}d sheets', chaps.length);
    return book;
  } finally {
    try {
      removeTree(tmpDir);
    } catch (e) {
      hilog.warn(DOMAIN, 'HarmonyReader', 'xlsx tmp cleanup: %{public}s', `${e}`);
    }
  }
}

// ————————————————————————————————————————————————
// v2.2.8 PPT(pptx) OOXML 导入：还原模板外观 —— 主题（配色/字体）、页面背景
//   （纯色/渐变/背景图，slide→layout→master 逐级继承）、占位符角色（标题/正文）、
//   run 级字号/颜色/加粗/斜体、项目符号与缩进、独立图片、幻灯片宽高比卡片。
// ————————————————————————————————————————————————

/** pptx 阅读器样式（幻灯片按原始宽高比成卡片，卡片背景=页面背景） */
export function pptxViewerCss(): string {
  return 'body{margin:0;padding:16px 12px 40px;font-family:system-ui,sans-serif;' +
    'background:#EDEBE6}' +
    '.slide{max-width:1000px;margin:0 auto;padding:5.5% 6.5%;box-sizing:border-box;' +
    'border-radius:10px;box-shadow:0 3px 16px rgba(0,0,0,.13);' +
    'font-size:16px;line-height:1.55;color:#1a1a1a;word-break:break-word}' +
    '.slide .ph-title{margin:.1em 0 .5em;font-weight:700;line-height:1.3}' +
    '.slide p{margin:.45em 0}' +
    '.slide img{max-width:100%;height:auto;display:block;margin:.7em auto;border-radius:4px}' +
    '.slide table{border-collapse:collapse;width:100%;margin:.8em 0;font-size:.92em}' +
    '.slide td,.slide th{border:1px solid rgba(120,130,145,.55);padding:6px 8px;' +
    'vertical-align:top;text-align:left}' +
    '.slide ul{margin:.4em 0;padding-left:1.35em}.slide li{margin:.32em 0}';
}

/** 主题解析结果：配色槽位 + 标题/正文字体 */
interface PptxTheme {
  colors: Map<string, string>;   // dk1/lt1/dk2/lt2/accent1..6/hlink（#rrggbb）
  majorFont: string;             // 标题字体
  minorFont: string;             // 正文字体
}

function newPptxTheme(): PptxTheme {
  return { colors: new Map<string, string>(), majorFont: '', minorFont: '' };
}

/** OOXML 颜色元素（a:srgbClr / a:sysClr 子节点）→ #rrggbb */
function pptxCOLORFromEl(el: HtmlNode | undefined): string {
  if (!el) {
    return '';
  }
  const srgb: HtmlNode[] = [];
  findAllByTag(el, 'a:srgbclr', srgb);
  if (srgb.length > 0) {
    const v = srgb[0].attr('val');
    if (/^[0-9a-fA-F]{6}$/.test(v)) {
      return '#' + v.toLowerCase();
    }
  }
  const sys: HtmlNode[] = [];
  findAllByTag(el, 'a:sysclr', sys);
  if (sys.length > 0) {
    const last = sys[sys.length - 1];
    // PowerPoint 主题实际写 lastClr；部分生成器写 lastValue（属性名已小写化）
    const v = last.attr('lastclr') || last.attr('lastvalue');
    if (v && /^[0-9a-fA-F]{6}$/.test(v)) {
      return '#' + v.toLowerCase();
    }
    const name = last.attr('val');
    if (name === 'window') {
      return '#ffffff';
    }
    if (name === 'windowtext') {
      return '#000000';
    }
  }
  return '';
}

/** 解析 ppt/theme/theme1.xml → 主题配色与字体 */
function parsePptxTheme(extractDir: string): PptxTheme {
  const th = newPptxTheme();
  const themePath = extractDir + '/ppt/theme/theme1.xml';
  if (!fs.accessSync(themePath)) {
    return th;
  }
  let root: HtmlNode;
  try {
    root = parseHtml(readAllText(themePath));
  } catch (e) {
    return th;
  }
  const slots = ['dk1', 'lt1', 'dk2', 'lt2', 'accent1', 'accent2', 'accent3', 'accent4',
    'accent5', 'accent6', 'hlink', 'folhlink'];
  for (const slot of slots) {
    const found: HtmlNode[] = [];
    findAllByTag(root, 'a:' + slot, found);
    if (found.length > 0) {
      const c = pptxCOLORFromEl(found[0]);
      if (c) {
        th.colors.set(slot, c);
      }
    }
  }
  const fontSlots: string[] = ['majorfont', 'minorfont'];
  for (const slot of fontSlots) {
    const found: HtmlNode[] = [];
    findAllByTag(root, 'a:' + slot, found);
    if (found.length > 0) {
      const latin: HtmlNode[] = [];
      findAllByTag(found[0], 'a:latin', latin);
      const ea: HtmlNode[] = [];
      findAllByTag(found[0], 'a:ea', ea);
      const parts: string[] = [];
      // 单引号：这些字符串会嵌入 HTML 双引号 style 属性内，双引号会截断属性
      if (ea.length > 0 && ea[0].attr('typeface')) {
        parts.push('\'' + ea[0].attr('typeface').replace(/'/g, '') + '\'');
      }
      if (latin.length > 0 && latin[0].attr('typeface')) {
        parts.push('\'' + latin[0].attr('typeface').replace(/'/g, '') + '\'');
      }
      const css = parts.join(',');
      if (slot === 'majorfont') {
        th.majorFont = css;
      } else {
        th.minorFont = css;
      }
    }
  }
  return th;
}

/** schemeClr 语义名 → 主题槽位（tx1/bg1/tx2/bg2 别名） */
function pptxThemeColor(th: PptxTheme, schemeVal: string): string {
  let key = schemeVal.toLowerCase();
  if (key === 'tx1') {
    key = 'dk1';
  } else if (key === 'bg1') {
    key = 'lt1';
  } else if (key === 'tx2') {
    key = 'dk2';
  } else if (key === 'bg2') {
    key = 'lt2';
  }
  const v = th.colors.get(key);
  return v ? v : '';
}

/** 从含 fill 的节点（a:solidFill / a:bgPr…）解析纯色，失败返回 '' */
function pptxSolidColor(node: HtmlNode, th: PptxTheme): string {
  const solids: HtmlNode[] = [];
  findAllByTag(node, 'a:solidfill', solids);
  for (const sf of solids) {
    const scheme: HtmlNode[] = [];
    findAllByTag(sf, 'a:schemeclr', scheme);
    if (scheme.length > 0) {
      const c = pptxThemeColor(th, scheme[0].attr('val'));
      if (c) {
        return c;
      }
    }
    const c2 = pptxCOLORFromEl(sf);
    if (c2) {
      return c2;
    }
  }
  return '';
}

/** 背景容器（p:bg）→ CSS background 声明；无法解析返回 '' */
function pptxBackgroundCss(bg: HtmlNode, th: PptxTheme, rels: Map<string, string>): string {
  // a) bgPr：solidFill / gradFill / blipFill / noFill
  const bgPrs: HtmlNode[] = [];
  findAllByTag(bg, 'p:bgpr', bgPrs);
  if (bgPrs.length > 0) {
    const pr = bgPrs[0];
    const noFill: HtmlNode[] = [];
    findAllByTag(pr, 'a:nofill', noFill);
    if (noFill.length > 0) {
      return '';
    }
    const solid = pptxSolidColor(pr, th);
    if (solid) {
      return solid;
    }
    const grads: HtmlNode[] = [];
    findAllByTag(pr, 'a:gradfill', grads);
    if (grads.length > 0) {
      const lin: HtmlNode[] = [];
      findAllByTag(grads[0], 'a:lin', lin);
      const angDeg = lin.length > 0 ? Number.parseInt(lin[0].attr('ang') || '5400000', 10) / 60000 : 90;
      const stops: HtmlNode[] = [];
      findAllByTag(grads[0], 'a:gs', stops);
      const css: string[] = [];
      for (const gs of stops) {
        const pos = Number.parseInt(gs.attr('pos') || '0', 10) / 1000;
        let c = pptxThemeColor(th, (() => {
          const sc: HtmlNode[] = [];
          findAllByTag(gs, 'a:schemeclr', sc);
          return sc.length > 0 ? sc[0].attr('val') : '';
        })());
        if (!c) {
          c = pptxCOLORFromEl(gs);
        }
        if (c) {
          css.push(c + ' ' + pos.toFixed(1) + '%');
        }
      }
      if (css.length >= 2) {
        return 'linear-gradient(' + Math.round(angDeg) + 'deg,' + css.join(',') + ')';
      }
    }
    const blips: HtmlNode[] = [];
    findAllByTag(pr, 'a:blip', blips);
    if (blips.length > 0) {
      const rid = blips[0].attr('r:embed') || blips[0].attr('r:link');
      const uri = rid ? rels.get(rid) : undefined;
      if (uri) {
        return 'url(' + uri + ') center/cover no-repeat';
      }
    }
  }
  // b) bgRef（主题方案背景引用）：按 schemeClr 取色
  const bgRefs: HtmlNode[] = [];
  findAllByTag(bg, 'p:bgref', bgRefs);
  if (bgRefs.length > 0) {
    const ref = bgRefs[0];
    const scheme: HtmlNode[] = [];
    findAllByTag(ref, 'a:schemeclr', scheme);
    if (scheme.length > 0) {
      const c = pptxThemeColor(th, scheme[0].attr('val'));
      if (c) {
        return c;
      }
    }
    const idx = Number.parseInt(ref.attr('idx') || '0', 10);
    if (idx >= 2001 && idx <= 2505) {
      const acc = th.colors.get('accent' + (1 + Math.floor((idx - 2001) / 100) % 6));
      if (acc) {
        return acc;
      }
    }
    const lt = th.colors.get('lt1');
    return lt ? lt : '';
  }
  return '';
}

/** OOXML rels → 首个指定类型的 target 路径（相对 extractDir，已解析 ../） */
function pptxRelTarget(relsPath: string, typeSuffix: string): string {
  if (!fs.accessSync(relsPath)) {
    return '';
  }
  const root = parseHtml(readAllText(relsPath));
  const rels: HtmlNode[] = [];
  findAllByTag(root, 'relationship', rels);
  for (const r of rels) {
    const type = r.attr('type');
    const target = r.attr('target');
    if (!target || type.indexOf(typeSuffix) < 0) {
      continue;
    }
    // 以 slide 目录为基准解析相对路径
    const relBase = 'ppt/slides';
    let clean = relBase;
    for (const seg of target.replace(/\\/g, '/').split('/')) {
      if (seg === '..') {
        const i = clean.lastIndexOf('/');
        clean = i > 0 ? clean.substring(0, i) : '';
      } else if (seg !== '.' && seg.length > 0) {
        clean = clean.length > 0 ? clean + '/' + seg : seg;
      }
    }
    return clean;
  }
  return '';
}

/** 字体名中的 +mj/+mn 主题占位替换（返回值已带单引号，可直接入 style） */
function pptxFontOf(th: PptxTheme, tf: string): string {
  if (!tf) {
    return '';
  }
  if (tf.indexOf('+mj') >= 0) {
    return th.majorFont || '';
  }
  if (tf.indexOf('+mn') >= 0) {
    return th.minorFont || '';
  }
  return '\'' + tf.replace(/'/g, '') + '\'';
}

/** a:rPr / a:defRPr → CSS 片段（字号/颜色/加粗/斜体/下划线/字体） */
function pptxRunCss(pr: HtmlNode | undefined, th: PptxTheme): string {
  if (!pr) {
    return '';
  }
  let css = '';
  const sz = Number.parseInt(pr.attr('sz') || '0', 10);
  if (sz > 0) {
    css += 'font-size:' + (sz / 100).toFixed(1) + 'pt;';
  }
  const b = pr.attr('b');
  if (b === '1') {
    css += 'font-weight:700;';
  }
  const i = pr.attr('i');
  if (i === '1') {
    css += 'font-style:italic;';
  }
  const u = pr.attr('u');
  if (u && u !== 'none') {
    css += 'text-decoration:underline;';
  }
  const latin: HtmlNode[] = [];
  findAllByTag(pr, 'a:latin', latin);
  if (latin.length > 0) {
    const f = pptxFontOf(th, latin[0].attr('typeface'));
    if (f) {
      css += 'font-family:' + f + ';';
    }
  }
  const c = pptxSolidColor(pr, th);
  if (c) {
    css += 'color:' + c + ';';
  }
  return css;
}

/** 段落 a:pPr → CSS 片段（缩进/对齐/行距） */
function pptxParaCss(ppr: HtmlNode | undefined): string {
  if (!ppr) {
    return '';
  }
  let css = '';
  const marL = Number.parseInt(ppr.attr('marl') || '0', 10);
  if (marL > 0) {
    css += 'margin-left:' + Math.min(140, Math.round(marL / 9144)).toFixed(0) + 'px;';
  }
  const algn = ppr.attr('algn');
  if (algn === 'ctr') {
    css += 'text-align:center;';
  } else if (algn === 'r') {
    css += 'text-align:right;';
  } else if (algn === 'just') {
    css += 'text-align:justify;';
  }
  return css;
}

/** 段落项目符号：返回 {marker,type}；buNone → marker '' */
function pptxBulletOf(ppr: HtmlNode | undefined): PptxBullet {
  const r: PptxBullet = { marker: '', autoNum: '' };
  if (!ppr) {
    return r;
  }
  const none: HtmlNode[] = [];
  findAllByTag(ppr, 'a:bunone', none);
  if (none.length > 0) {
    return r;
  }
  const chars: HtmlNode[] = [];
  findAllByTag(ppr, 'a:buchar', chars);
  if (chars.length > 0) {
    r.marker = chars[0].attr('char') || '•';
    return r;
  }
  const auto: HtmlNode[] = [];
  findAllByTag(ppr, 'a:buautonum', auto);
  if (auto.length > 0) {
    const t = auto[0].attr('type') || 'arabicPeriod';
    r.autoNum = t.indexOf('arabic') >= 0 ? 'num' : 'dot';
    if (r.autoNum !== 'num') {
      r.marker = '•';
    }
  }
  return r;
}

interface PptxBullet {
  marker: string;
  autoNum: string;   // 'num' | 'dot' | ''
}

/** 文本容器：形状用 <p:txBody>（PresentationML），表格单元格用 <a:txBody>（DrawingML） */
function findAllTxBody(node: HtmlNode, out: HtmlNode[]): void {
  findAllByTag(node, 'p:txbody', out);
  findAllByTag(node, 'a:txbody', out);
}

/** 单个文本容器（p:txBody / a:txBody）→ HTML；标题占位符用 phTitle 样式类 */
function renderPptxTxBody(tx: HtmlNode, th: PptxTheme, rels: Map<string, string>,
  phClass: string, inherit: string): string {
  const paras: HtmlNode[] = [];
  findAllByTag(tx, 'a:p', paras);
  // 段落级默认样式（a:pPr/a:defRPr）
  let out = '';
  let num = 0;
  for (const p of paras) {
    const pprs: HtmlNode[] = [];
    findAllByTag(p, 'a:ppr', pprs);
    const ppr = pprs.length > 0 ? pprs[0] : undefined;
    const defRprs: HtmlNode[] = [];
    if (ppr) {
      findAllByTag(ppr, 'a:defrpr', defRprs);
    }
    const inheritCss = inherit + pptxParaCss(ppr);
    const bullet = pptxBulletOf(ppr);
    // runs
    let inner = '';
    for (const ch of p.children) {
      if (ch.isText) {
        continue;
      }
      if (tagIs(ch, 'a:r')) {
        const rprs: HtmlNode[] = [];
        findAllByTag(ch, 'a:rpr', rprs);
        const ts: HtmlNode[] = [];
        findAllByTag(ch, 'a:t', ts);
        let t = '';
        for (const t2 of ts) {
          t += nodeText(t2);
        }
        if (!t) {
          continue;
        }
        const css = inheritCss + pptxRunCss(rprs.length > 0 ? rprs[0] : undefined, th);
        inner += css ? '<span style="' + css + '">' + escHtml(t) + '</span>' : escHtml(t);
      } else if (tagIs(ch, 'a:fld')) {
        const ts: HtmlNode[] = [];
        findAllByTag(ch, 'a:t', ts);
        for (const t2 of ts) {
          inner += escHtml(nodeText(t2));
        }
      } else if (tagIs(ch, 'a:br')) {
        inner += '<br/>';
      }
    }
    // 段内图片（少见）
    const blips: HtmlNode[] = [];
    findAllByTag(p, 'a:blip', blips);
    for (const b of blips) {
      const rid = b.attr('r:embed') || b.attr('r:link');
      const uri = rid ? rels.get(rid) : undefined;
      if (uri) {
        inner += '<img src="' + uri + '"/>';
      }
    }
    if (!inner.trim()) {
      continue;
    }
    if (phClass === 'ph-title') {
      out += '<div class="ph-title" style="' + inheritCss + '">' + inner + '</div>';
    } else if (bullet.marker) {
      num = 0;
      out += '<p style="' + inheritCss + '"><span style="margin-right:.45em">' +
        escHtml(bullet.marker) + '</span>' + inner + '</p>';
    } else if (bullet.autoNum === 'num') {
      num++;
      out += '<p style="' + inheritCss + '"><span style="margin-right:.45em">' + num +
        '.</span>' + inner + '</p>';
    } else {
      out += '<p style="' + inheritCss + '">' + inner + '</p>';
    }
  }
  return out;
}

/** 幻灯片表格（a:tbl）→ HTML table（单元格样式取自 a:tcPr 填充色） */
function renderPptxTable(tbl: HtmlNode, th: PptxTheme): string {
  const rows: HtmlNode[] = [];
  findAllByTag(tbl, 'a:tr', rows);
  let out = '<table>';
  let ri = 0;
  for (const tr of rows) {
    out += '<tr>';
    const tcs: HtmlNode[] = [];
    findAllByTag(tr, 'a:tc', tcs);
    for (const tc of tcs) {
      let cell = '';
      const txb: HtmlNode[] = [];
      findAllTxBody(tc, txb);
      if (txb.length > 0) {
        cell = renderPptxTxBody(txb[0], th, new Map<string, string>(), '', '');
      }
      if (!cell) {
        const ts: HtmlNode[] = [];
        findAllByTag(tc, 'a:t', ts);
        for (const t2 of ts) {
          cell += escHtml(nodeText(t2));
        }
      }
      // 单元格填充色（tcPr→solidFill）
      let tdStyle = '';
      const tcprs: HtmlNode[] = [];
      findAllByTag(tc, 'a:tcpr', tcprs);
      if (tcprs.length > 0) {
        const fill = pptxSolidColor(tcprs[0], th);
        if (fill) {
          tdStyle = ' style="background:' + fill + '"';
        }
      }
      const tag0 = ri === 0 && tdStyle === '' ? 'th' : 'td';
      out += '<' + tag0 + tdStyle + '>' + cell + '</' + tag0 + '>';
    }
    out += '</tr>';
    ri++;
  }
  out += '</table>';
  return out;
}

/** 单页 slideN.xml → 卡片内 HTML：按 spTree 文档顺序渲染形状（文本/表格/图片） */
function renderPptxSlideHtml(slideRoot: HtmlNode, rels: Map<string, string>,
  th: PptxTheme, bodyStyle: string): string {
  let inner = '';
  const handled = new Set<HtmlNode>();
  const spTrees: HtmlNode[] = [];
  findAllByTag(slideRoot, 'p:sptree', spTrees);
  const scope = spTrees.length > 0 ? spTrees[0] : slideRoot;
  const walkShapes = (n: HtmlNode, depth: number): void => {
    for (const ch of n.children) {
      if (ch.isText) {
        continue;
      }
      if (tagIs(ch, 'p:sp')) {
        // 占位符类型（title/ctrTitle → 标题样式）
        let phClass = '';
        const phs: HtmlNode[] = [];
        findAllByTag(ch, 'p:ph', phs);
        if (phs.length > 0) {
          const t = (phs[0].attr('type') || '').toLowerCase();
          if (t === 'title' || t === 'ctrtitle') {
            phClass = 'ph-title';
          }
        }
        const txb: HtmlNode[] = [];
        findAllTxBody(ch, txb);
        if (txb.length > 0) {
          inner += renderPptxTxBody(txb[0], th, rels, phClass, bodyStyle);
        }
      } else if (tagIs(ch, 'p:graphicframe') || tagIs(ch, 'p:graphicdata') || tagIs(ch, 'a:tbl')) {
        const tbls: HtmlNode[] = [];
        findAllByTag(ch, 'a:tbl', tbls);
        for (const tbl of tbls) {
          if (!handled.has(tbl)) {
            handled.add(tbl);
            inner += renderPptxTable(tbl, th);
          }
        }
      } else if (tagIs(ch, 'p:pic')) {
        const blips: HtmlNode[] = [];
        findAllByTag(ch, 'a:blip', blips);
        for (const b of blips) {
          const rid = b.attr('r:embed') || b.attr('r:link');
          const uri = rid ? rels.get(rid) : undefined;
          if (uri) {
            inner += '<img src="' + uri + '"/>';
          }
        }
      } else if (depth < 8) {
        walkShapes(ch, depth + 1);
      }
    }
  };
  walkShapes(scope, 0);
  return inner;
}

/** presentation.xml → 幻灯片宽高比（cy/cx），默认 4:3 */
function pptxSlideSize(extractDir: string): number {
  const pPath = extractDir + '/ppt/presentation.xml';
  if (!fs.accessSync(pPath)) {
    return 0.75;
  }
  try {
    const root = parseHtml(readAllText(pPath));
    const sds: HtmlNode[] = [];
    findAllByTag(root, 'p:sldsz', sds);
    if (sds.length > 0) {
      const cx = Number.parseInt(sds[0].attr('cx') || '0', 10);
      const cy = Number.parseInt(sds[0].attr('cy') || '0', 10);
      if (cx > 0 && cy > 0) {
        return Math.max(0.4, Math.min(2.5, cy / cx));
      }
    }
  } catch (e) {
    // 默认 4:3
  }
  return 0.75;
}

/** 从 picker URI 导入 PPTX：解压 → 主题+背景 → slideN.xml 逐页卡片 → html:// 入库 */
export async function importPptxFromUri(uri: string, fileName: string,
  context: common.UIAbilityContext): Promise<Book> {
  const savedPath = persistImportFile(context, uri, fileName);
  if (!savedPath) {
    throw new Error('无法复制文档到应用目录');
  }
  const stamp = Date.now();
  const tmpDir = context.filesDir + '/pptx_tmp_' + stamp;
  const docDir = context.filesDir + '/pptx/doc_' + stamp;
  fs.mkdirSync(tmpDir, true);
  fs.mkdirSync(docDir, true);
  const name = fileName.replace(/\.[^.]+$/, '').trim() || '未命名演示';
  try {
    const extractDir = await decompressOfficeZip(savedPath, tmpDir);
    const slidesDir = extractDir + '/ppt/slides';
    if (!fs.accessSync(slidesDir)) {
      throw new Error('缺少 ppt/slides（文件可能损坏或非 pptx）');
    }
    const th = parsePptxTheme(extractDir);
    const ratio = pptxSlideSize(extractDir);
    const lt1 = th.colors.get('lt1');
    const defaultBg = lt1 ? lt1 : '#ffffff';
    const minorCss = th.minorFont ? 'font-family:' + th.minorFont + ';' : '';
    // 列出 slideN.xml，按数字排序
    const names = fs.listFileSync(slidesDir).filter((n: string): boolean =>
      /^slide\d+\.xml$/i.test(n));
    names.sort((a: string, b: string): number =>
      Number.parseInt(a.replace(/\D/g, ''), 10) - Number.parseInt(b.replace(/\D/g, ''), 10));
    const chaps: OfficeChapter[] = [];
    for (const n of names) {
      const rels = parseOfficeRels(`${slidesDir}/_rels/${n}.rels`, extractDir, 'ppt/slides');
      const root = parseHtml(readAllText(`${slidesDir}/${n}`));
      // 页面背景：slide bg → layout bg → master bg → 主题 lt1
      let bgCss = '';
      const bgs: HtmlNode[] = [];
      findAllByTag(root, 'p:bg', bgs);
      if (bgs.length > 0) {
        bgCss = pptxBackgroundCss(bgs[0], th, rels);
      }
      if (!bgCss) {
        const layoutRel = pptxRelTarget(`${slidesDir}/_rels/${n}.rels`, '/slideLayout');
        if (layoutRel) {
          const layoutPath = extractDir + '/' + layoutRel;
          if (fs.accessSync(layoutPath)) {
            const layoutRelsPath = layoutPath.replace(/([^/]+)$/, '_rels/$1.rels');
            const layoutRels = parseOfficeRels(layoutRelsPath, extractDir, 'ppt/slideLayouts');
            const lroot = parseHtml(readAllText(layoutPath));
            const lbgs: HtmlNode[] = [];
            findAllByTag(lroot, 'p:bg', lbgs);
            if (lbgs.length > 0) {
              bgCss = pptxBackgroundCss(lbgs[0], th, layoutRels);
            }
            if (!bgCss) {
              const masterRel = pptxRelTarget(layoutRelsPath, '/slideMaster');
              if (masterRel) {
                const masterPath = extractDir + '/' + masterRel;
                if (fs.accessSync(masterPath)) {
                  const mroot = parseHtml(readAllText(masterPath));
                  const mbgs: HtmlNode[] = [];
                  findAllByTag(mroot, 'p:bg', mbgs);
                  const masterRels = parseOfficeRels(
                    masterPath.replace(/([^/]+)$/, '_rels/$1.rels'), extractDir, 'ppt/slideMasters');
                  if (mbgs.length > 0) {
                    bgCss = pptxBackgroundCss(mbgs[0], th, masterRels);
                  }
                }
              }
            }
          }
        }
      }
      if (!bgCss) {
        bgCss = defaultBg;
      }
      const body = renderPptxSlideHtml(root, rels, th, minorCss);
      if (!body.trim()) {
        continue;
      }
      // 卡片：还原幻灯片宽高比 + 页面背景
      const cardStyle = 'background:' + bgCss + ';min-height:62vh;display:flex;' +
        'flex-direction:column;justify-content:center;aspect-ratio:1/' + ratio.toFixed(4);
      const slideHtml = '<div class="slide" style="' + cardStyle + '">' + body + '</div>';
      chaps.push({ title: `第 ${chaps.length + 1} 页`, html: wrapHtml(pptxViewerCss(), slideHtml) });
    }
    if (chaps.length === 0) {
      throw new Error('未从演示文稿中提取到内容');
    }
    const book = await saveOfficeHtmlBook(name, fileName, stamp, BOOK_TYPE_PPTX,
      'PPT 演示', docDir, chaps);
    hilog.info(DOMAIN, 'HarmonyReader', 'pptx import done: %{public}d slides', chaps.length);
    return book;
  } finally {
    try {
      removeTree(tmpDir);
    } catch (e) {
      hilog.warn(DOMAIN, 'HarmonyReader', 'pptx tmp cleanup: %{public}s', `${e}`);
    }
  }
}

// ————————————————————————————————————————————————
// v2.2.1 旧版 xls(XLS BIFF8) / ppt(PowerPoint 97) OLE2 二进制文本提取
//   走通用 ole2ReadNamedStream；BIFF 记录流还原单元格网格 → html:// 入库
//   ppt 记录流取 TextHeader/TextBytes 原子文本 → 纯文本章节兜底
// ————————————————————————————————————————————————

/** BIFF8 Unicode 字符串解析（16 字节：cch(2)+flags(1)+...）→ 文本；highWord=UTF-16，否则 CP1252/GBK 近似 */
function biffUnicodeStr(d: Uint8Array, off: number, remain: number): string {
  if (off + 3 > d.length || remain < 3) {
    return '';
  }
  const cch = d[off] | (d[off + 1] << 8);
  const flags = d[off + 2];
  const high = (flags & 0x01) !== 0;
  let pos = off + 3;
  const cchRun = cch;
  if (high) {
    // UTF-16LE 直接 cch 个 code unit
    const out: string[] = [];
    for (let i = 0; i < cchRun; i++) {
      if (pos + 1 >= d.length || pos + 1 >= off + remain) {
        break;
      }
      out.push(String.fromCharCode(d[pos] | (d[pos + 1] << 8)));
      pos += 2;
    }
    return out.join('');
  }
  // 8 位（含可能的高字节段切换：rgsyRun 复杂，这里对中文近似按 GBK 解码整段）
  const seg: number[] = [];
  for (let i = 0; i < cchRun && pos < d.length && pos < off + remain; i++) {
    seg.push(d[pos]);
    pos += 1;
  }
  try {
    return new util.TextDecoder('gbk', { ignoreBOM: true, fatal: false })
      .decodeToString(new Uint8Array(seg));
  } catch (e) {
    return String.fromCharCode(...seg);
  }
}

/** 解析 Workbook 流 BIFF8 记录：SST 共享串 + LABEL/LABELSST/RK/NUMBER/MULRK 单元格 → 网格 */
function biffCellsToGrid(wb: Uint8Array): string[][] {
  const d = wb;
  const u16 = (o: number): number => d[o] | (d[o + 1] << 8);
  const u32 = (o: number): number => (d[o] | (d[o + 1] << 8) | (d[o + 2] << 16) | (d[o + 3] << 24)) >>> 0;
  const f64 = (o: number): number => {
    const dvb = new DataView(d.buffer, d.byteOffset, d.byteLength);
    return dvb.getFloat64(o, true);
  };
  // SST 共享字符串表
  const sst: string[] = [];
  // 单元格：key=row*COLMAX+col → value
  const COLMAX = 1 << 14;
  const cells = new Map<number, string>();
  let pos = 0;
  const n = d.length;
  while (pos + 4 <= n) {
    const recType = u16(pos);
    const len = u16(pos + 2);
    const body = pos + 4;
    if (body + len > n) {
      break;
    }
    switch (recType) {
      case 0x00FC: {   // SST：cstTotal(4)+cstUnique(4)+rgb...
        // 首次：跳过 8 字节头
        let p = body + 8;
        const end = body + len;
        const uniqueCount = u32(body + 4);
        let count = 0;
        while (p < end && count < uniqueCount) {
          const remain = end - p;
          const s = biffUnicodeStr(d, p, remain);
          sst.push(s);
          // 计算该串占用：需重新按 flags 解析推进；简化：按 high 位推长度
          const cch = d[p] | (d[p + 1] << 8);
          const fl = d[p + 2];
          const high = (fl & 0x01) !== 0;
          const rich = (fl & 0x08) !== 0;
          const ext = (fl & 0x04) !== 0;
          p += 3;
          p += high ? cch * 2 : cch;
          if (rich && p + 2 <= end) {
            p += 2 + (d[p - 2] | (d[p - 1] << 8)) * 4;
          }
          if (ext && p + 4 <= end) {
            p += 4;
          }
          count++;
        }
        break;
      }
      case 0x00FD: {   // LABELSST：row(2) col(2) xf(2) isst(4)
        const row = u16(body);
        const col = u16(body + 2);
        const isst = u32(body + 6);
        cells.set(row * COLMAX + col, isst < sst.length ? sst[isst] : '');
        break;
      }
      case 0x0204: {   // LABEL：row col xf + unicode string
        const row = u16(body);
        const col = u16(body + 2);
        const s = biffUnicodeStr(d, body + 6, len - 6);
        cells.set(row * COLMAX + col, s);
        break;
      }
      case 0x027E:   // RK：row col xf + IEEE RK
      case 0x00BD: {   // MULRKN（少见）：近似按 RK 处理首个
        const row = u16(body);
        const col = u16(body + 2);
        const rk = u32(body + 6);
        // BIFF RK：bit0=intl（1=高30位有符号整数）；bit1=int100（值÷100）；
        // intl=0 时高30位为 IEEE double 的高 30 位（低 34 位清零）
        let val: number;
        if (rk & 0x01) {
          val = rk >> 2;   // 算术右移 → 有符号
        } else {
          const buf = new ArrayBuffer(8);
          const bv = new Uint32Array(buf);
          bv[1] = rk & 0xFFFFFFFC;   // 小端：bv[1] 即高 32 位
          val = new DataView(buf).getFloat64(0, true);
        }
        if (rk & 0x02) {
          val = val / 100;
        }
        cells.set(row * COLMAX + col, fmtNum(val));
        break;
      }
      case 0x0203: {   // NUMBER：row col xf(6) + double
        const row = u16(body);
        const col = u16(body + 2);
        cells.set(row * COLMAX + col, fmtNum(f64(body + 6)));
        break;
      }
      default:
        break;
    }
    pos = body + len;
  }
  // Map → 二维网格
  let minR = Number.MAX_SAFE_INTEGER;
  let maxR = -1;
  let maxC = -1;
  for (const k of cells.keys()) {
    const r = Math.floor(k / COLMAX);
    const c = k % COLMAX;
    if (r < minR) {
      minR = r;
    }
    if (r > maxR) {
      maxR = r;
    }
    if (c > maxC) {
      maxC = c;
    }
  }
  if (maxR < 0) {
    return [];
  }
  // 限制网格规模防内存爆（xls 稀疏可能 row 很大）
  const spanR = maxR - minR + 1;
  if (spanR > 5000 || maxC > 200) {
    const limited: string[][] = [];
    let count = 0;
    let stopped = false;
    cells.forEach((v: string, k: number) => {
      if (stopped) {
        return;
      }
      const r = Math.floor(k / COLMAX);
      const c = k % COLMAX;
      while (limited.length <= r - minR) {
        limited.push([]);
      }
      while (limited[r - minR].length <= c) {
        limited[r - minR].push('');
      }
      limited[r - minR][c] = v;
      if (++count > 50000) {
        stopped = true;
      }
    });
    return limited;
  }
  const grid: string[][] = [];
  for (let r = 0; r < spanR; r++) {
    const arr: string[] = [];
    for (let c = 0; c <= maxC; c++) {
      arr.push(cells.get((r + minR) * COLMAX + c) || '');
    }
    grid.push(arr);
  }
  return grid;
}

/** 数字格式化：整数不带小数，浮点去尾零 */
function fmtNum(v: number): string {
  if (!Number.isFinite(v)) {
    return '';
  }
  if (Number.isInteger(v)) {
    return `${v}`;
  }
  return `${Number(v.toPrecision(12))}`;
}

/** 从 picker URI 导入 XLS（旧 BIFF8）：Workbook 流 → 单元格网格 → html:// 入库 */
export async function importXlsFromUri(uri: string, fileName: string,
  context: common.UIAbilityContext): Promise<Book> {
  const savedPath = persistImportFile(context, uri, fileName);
  if (!savedPath) {
    throw new Error('无法复制文档到应用目录');
  }
  const head = readFileHead(savedPath, 4);
  // zip（实为 xlsx）→ 转走富表格链
  if (head.length >= 2 && head[0] === 0x50 && head[1] === 0x4B) {
    fs.unlinkSync(savedPath);
    return importXlsxFromUri(uri, fileName, context);
  }
  let grid: string[][] = [];
  try {
    const wb = ole2ReadNamedStream(savedPath, 'Workbook');
    if (wb) {
      grid = biffCellsToGrid(wb);
    }
    if (grid.length === 0) {
      const wb2 = ole2ReadNamedStream(savedPath, 'Book');
      if (wb2) {
        grid = biffCellsToGrid(wb2);
      }
    }
  } catch (e) {
    hilog.warn(DOMAIN, 'HarmonyReader', 'xls biff parse failed: %{public}s', `${e}`);
  }
  if (grid.length === 0) {
    try {
      fs.unlinkSync(savedPath);
    } catch (e) {
      // 忽略
    }
    throw new Error('旧版 .xls 无法解析（建议另存为 .xlsx 后导入）');
  }
  const stamp = Date.now();
  const docDir = context.filesDir + '/xlsx/doc_' + stamp;
  fs.mkdirSync(docDir, true);
  const name = fileName.replace(/\.[^.]+$/, '').trim() || '未命名表格';
  const body = gridToHtmlTable(grid);
  const chaps: OfficeChapter[] = [{ title: name, html: wrapHtml(xlsxViewerCss(), body) }];
  const book = await saveOfficeHtmlBook(name, fileName, stamp, BOOK_TYPE_XLSX,
    'Excel 表格', docDir, chaps);
  hilog.info(DOMAIN, 'HarmonyReader', 'xls legacy import done: rows=%{public}d', grid.length);
  return book;
}

// ————————————————————————————————————————————————
// v2.2.1 旧版 ppt（PowerPoint 97 OLE2）文本提取：PowerPoint Document 流内
//   TextHeaderAtom(0x0F12)+TextCharsAtom(0x0FA0)/TextBytesAtom(0x0FA1) 原子文本
//   启发式扫描，够旧 .ppt 阅读兜底（纯文本章节切分入库）
// ————————————————————————————————————————————————

/** 从 PowerPoint Document 流扫描文本原子（UTF-16/8bit）拼接为纯文本 */
function pptTextFromStream(pp: Uint8Array): string {
  const u16 = (o: number): number => pp[o] | (pp[o + 1] << 8);
  const u32 = (o: number): number =>
    (pp[o] | (pp[o + 1] << 8) | (pp[o + 2] << 16) | (pp[o + 3] << 24)) >>> 0;
  const out: string[] = [];
  let pos = 0;
  const n = pp.length;
  let guard = 0;
  while (pos + 8 <= n && guard++ < 200000) {
    const recVerInst = u16(pos);
    const recType = u16(pos + 2);
    const recLen = u32(pos + 4);
    const body = pos + 8;
    if (recLen > n || body + recLen > n) {
      pos += 2;
      continue;
    }
    // 容器记录（recVerInst 低 4 位 == 0xF）进入子记录；原子记录处理或跳过
    const isContainer = (recVerInst & 0x000F) === 0x000F;
    if (recType === 0x0FA0) {
      // TextCharsAtom：UTF-16LE
      let s = '';
      for (let i = 0; i + 1 < recLen; i += 2) {
        const code = pp[body + i] | (pp[body + i + 1] << 8);
        if (code === 0x000D) {
          s += '\n';
        } else if (code >= 0x20) {
          s += String.fromCharCode(code);
        }
      }
      if (s.trim()) {
        out.push(s);
      }
      pos = body + recLen;
    } else if (recType === 0x0FA1) {
      // TextBytesAtom：8bit（中文多为 GBK）
      const seg = pp.subarray(body, body + recLen);
      let dec = '';
      try {
        dec = new util.TextDecoder('gbk', { ignoreBOM: true, fatal: false }).decodeToString(seg);
      } catch (e) {
        dec = '';
      }
      let s = '';
      for (let i = 0; i < dec.length; i++) {
        const cc = dec.charCodeAt(i);
        if (cc === 0x000D) {
          s += '\n';
        } else if (cc === 0x000B) {
          s += '\n';
        } else if (cc >= 0x20) {
          s += dec.charAt(i);
        }
      }
      if (s.trim()) {
        out.push(s);
      }
      pos = body + recLen;
    } else if (!isContainer) {
      pos = body + recLen;   // 非文本原子跳过整记录
    } else {
      pos = body;            // 容器：进入子记录
    }
  }
  return out.join('\n\n');
}

/** 从 picker URI 导入 PPT（旧 OLE2）：zip→pptx；OLE2→PowerPoint Document 文本 → TXT 入库 */
export async function importPptFromUri(uri: string, fileName: string,
  context: common.UIAbilityContext): Promise<Book> {
  const savedPath = persistImportFile(context, uri, fileName);
  if (!savedPath) {
    throw new Error('无法复制文档到应用目录');
  }
  const head = readFileHead(savedPath, 4);
  if (head.length >= 2 && head[0] === 0x50 && head[1] === 0x4B) {
    fs.unlinkSync(savedPath);
    return importPptxFromUri(uri, fileName, context);
  }
  let text = '';
  if (head.length >= 4 && head[0] === 0xD0 && head[1] === 0xCF) {
    try {
      const pp = ole2ReadNamedStream(savedPath, 'PowerPoint Document');
      if (pp) {
        text = pptTextFromStream(pp);
      }
    } catch (e) {
      hilog.warn(DOMAIN, 'HarmonyReader', 'ppt ole2 extract failed: %{public}s', `${e}`);
    }
  }
  text = cleanContent(text).replace(/\uFFFD/g, '').trim();
  if (!text) {
    try {
      fs.unlinkSync(savedPath);
    } catch (e) {
      // 忽略
    }
    throw new Error('旧版 .ppt 无法解析（建议另存为 .pptx 后导入）');
  }
  return importLocalTxt(fileName, text, savedPath);
}
