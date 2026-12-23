/**
 * 文本分页引擎 —— 对应 Legado 的 txt 分页（基于文本测量逐行装箱）
 * 用 UIContext.getMeasureUtils().measureText 测宽（px），vp2px 换算布局
 */
import { MeasureUtils } from '@kit.ArkUI';

export class PageResult {
  pages: string[] = [];
  charCounts: number[] = [];   // 每页起始字符在全文的偏移（用于进度恢复）
}

export interface PaginateOptions {
  widthVp: number;
  heightVp: number;
  fontSize: number;      // fp
  lineHeightRatio: number;
  paragraphGap: number;  // 段距：段间插入空行数（0/1/2）
  letterSpacing: number; // 字距 fp（0 标准）
  indent: boolean;
  paddingVp: number;     // 左右边距
  topReserveVp: number;  // 顶部状态栏预留
  bottomReserveVp: number;
}

export class Paginator {
  private measure: MeasureUtils;
  private vp2px: (vp: number) => number;

  constructor(measure: MeasureUtils, vp2px: (vp: number) => number) {
    this.measure = measure;
    this.vp2px = vp2px;
  }

  /**
   * 逐行装箱算法：
   *  1. 段落按 \n 拆
   *  2. 段内按可用宽度贪心断行（中文逐字、英文按词粗切）
   *  3. 行累计高度超过可用高度即换页
   */
  paginate(content: string, opt: PaginateOptions): PageResult {
    const usableWidthPx = this.vp2px(opt.widthVp - opt.paddingVp * 2);
    const usableHeightPx = this.vp2px(opt.heightVp - opt.topReserveVp - opt.bottomReserveVp);
    const fontPx = this.vp2px(opt.fontSize);
    // ArkUI Text 的 lineHeight(fontSize×ratio) 已含行间距，每行实际高度即 lineHeightPx，
    // 不能再额外累加 lineGap，否则每行虚占 ~33% 高度，导致页底大片空白。
    const lineHeightPx = fontPx * opt.lineHeightRatio;
    const indentPx = opt.indent ? fontPx * 2 : 0;
    const gapLines = Math.max(0, Math.round(opt.paragraphGap));
    const lsStr = `${opt.letterSpacing}fp`;

    const lines = content.split('\n');
    const layoutLines: string[] = [];   // 断行后的每一行
    const lineOffset: number[] = [];    // 每行对应源文本偏移
    let cursor = 0;
    let paraSeen = 0;                   // 已处理的非空段落数（段距插入需知道段落边界）

    for (const para of lines) {
      const trimmed = para.replace(/^\s+/, '');
      const startOffset = cursor + (para.length - trimmed.length);
      if (trimmed.length === 0) {
        // 源文中的空行不再直接占位：段间距由 paragraphGap 统一控制，
        // 保证设置面板的「段距」芯片对任意排版风格都生效。
        cursor += para.length + 1;
        continue;
      }
      // 段落之间按段距插入空行（首段前不插）
      if (paraSeen > 0 && gapLines > 0) {
        for (let g = 0; g < gapLines; g++) {
          layoutLines.push('');
          lineOffset.push(cursor);
        }
      }
      paraSeen++;
      let avail = usableWidthPx - indentPx;
      let buf = '';
      let bufWidth = 0;
      let bufStart = startOffset;
      let pos = 0;
      let isFirstLine = true;
      const flush = (): void => {
        let outBuf = buf;
        // 段首缩进：首行前置两个全角空格（宽度已从 avail 预留）
        if (isFirstLine && indentPx > 0) {
          outBuf = '\u3000\u3000' + outBuf;
        }
        layoutLines.push(outBuf);
        lineOffset.push(bufStart);
        buf = '';
        bufWidth = 0;
        bufStart = cursor + pos;
        isFirstLine = false;
      };
      for (const ch of trimmed) {
        const w = this.measure.measureText({
          textContent: ch,
          fontSize: `${opt.fontSize}fp`,
          letterSpacing: lsStr
        });
        if (bufWidth + w > avail && buf.length > 0) {
          flush();
          avail = usableWidthPx;
        }
        if (buf.length === 0) {
          bufStart = cursor + pos;
        }
        buf += ch;
        bufWidth += w;
        pos += ch.length;
      }
      if (buf.length > 0) {
        flush();
      }
      cursor += para.length + 1;
    }

    // 装箱成页：每行高度恒为 lineHeightPx（已含行距），与 Text 渲染一致
    const result = new PageResult();
    let pageLines: string[] = [];
    let used = 0;
    let pageStartChar = lineOffset.length > 0 ? lineOffset[0] : 0;
    for (let i = 0; i < layoutLines.length; i++) {
      if (used + lineHeightPx > usableHeightPx && pageLines.length > 0) {
        result.pages.push(pageLines.join('\n'));
        result.charCounts.push(pageStartChar);
        pageLines = [];
        used = 0;
        pageStartChar = lineOffset[i];
      }
      pageLines.push(layoutLines[i]);
      used += lineHeightPx;
    }
    if (pageLines.length > 0) {
      result.pages.push(pageLines.join('\n'));
      result.charCounts.push(pageStartChar);
    }
    if (result.pages.length === 0) {
      result.pages.push('');
      result.charCounts.push(0);
    }
    return result;
  }
}
