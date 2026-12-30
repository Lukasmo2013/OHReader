/**
 * 搜索（书源 + 本地书籍一体）—— 顶部玻璃搜索框 + 自适应分段标签「搜索结果 / 书源 / 本地书籍」
 * 顶部搜索框在所有标签下均可用：任意标签发起搜索自动切回结果标签
 * 书源标签：粘贴导入 + 上传 .json + 启用开关 + 删除 + 清空
 * 本地书籍标签：本机 .txt / .epub / .pdf / .docx / .doc / .xlsx / .xls / .pptx / .ppt 文件选择导入（不再处理书源 JSON）
 */
import { router, promptAction } from '@kit.ArkUI';
import { picker, fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BookSource, BookInfoBean } from '../model/BookSource';
import { DbHelper, InvalidSourceRow } from '../common/DbHelper';
import { Settings } from '../common/Settings';
import { Theme, UiPalette } from '../common/Theme';
import { PageParams } from '../common/RouterParams';
import { searchBooks, importBookSources, httpFetch, buildSearchUrlEx, parseSearchResult } from '../source/SourceManager';
import { importLocalTxt, persistImportFile, readTxtFromPath } from '../book/BookManager';
import { importEpubFromUri } from '../book/EpubImport';
import { importPdfFromUri, importDocxFromUri, importDocFromUri, importXlsxFromUri,
  importXlsFromUri, importPptxFromUri, importPptFromUri } from '../book/DocumentImport';
import { BOOK_TYPE_PDF_IMG } from '../model/Book';
import { swipeToNextTab, swipeToPrevTab, resetNavDirection, tabEnterDx, tabExitDx } from '../common/TabNav';
import { TabDockBar } from '../components/TabDockBar';
import { LibraryTab } from '../components/LibraryTab';
import { applyThemeSystemBar } from '../common/SystemBar';

const DOMAIN = 0x0000;

class SearchResultGroup {
  sourceName: string = '';
  sourceUrl: string = '';
  books: BookInfoBean[] = [];
  status: string = '';   // '' 搜索中 / 'ok' / 错误信息
  arrivalSeq: number = 0; // 匹配到达序号：先出结果排前
  failMark: boolean = false;
}

/** 从 picker URI 提取并解码文件名 */
function decodeFileName(uri: string): string {
  let name = uri.substring(uri.lastIndexOf('/') + 1);
  if (!name) {
    name = '未命名';
  }
  try {
    name = decodeURIComponent(name);
  } catch (e) {
    // 保留原始名
  }
  return name;
}

/** 读取 URI 文本（10MB 上限） */
function readTextFromUri(uri: string): string {
  const file = fs.openSync(uri, fs.OpenMode.READ_ONLY);
  try {
    const stat = fs.statSync(file.fd);
    if (stat.size > 10 * 1024 * 1024) {
      throw new Error('文件超过 10MB');
    }
    const buffer = new ArrayBuffer(stat.size);
    fs.readSync(file.fd, buffer);
    const decoder = new util.TextDecoder('utf-8', { ignoreBOM: true });
    return decoder.decodeToString(new Uint8Array(buffer));
  } finally {
    fs.closeSync(file);
  }
}

@Entry
@Component
struct SearchPage {
  @State keyword: string = '';
  @State searching: boolean = false;
  @State groups: SearchResultGroup[] = [];
  @State tab: number = 0;              // 0 搜索结果 / 1 书源 / 2 本地书籍 / 3 图书馆
  @State sources: BookSource[] = [];
  @State sourceCount: number = 0;
  // 书源管理半模态面板：可用性检测进度与结果
  @State srcSheetVisible: boolean = false;
  @State srcChecking: boolean = false;
  @State srcCheckDone: boolean = false;
  @State srcCheckOk: number = 0;
  @State srcCheckFail: number = 0;
  @State srcInvalidUrls: string[] = [];
  @State importText: string = '';
  @State importing: boolean = false;
  @State importStatus: string = '';
  @State nightMode: boolean = Settings.getInstance().get().nightMode;
  @State globalBgMode: string = Settings.getInstance().get().globalBgMode;
  @State globalBgImage: string = Settings.getInstance().get().globalBgImage;
  // 失效源统计（搜索失败自动记录，源管理面板展示）
  @State invalidSources: InvalidSourceRow[] = [];
  private arrivalCounter: number = 0;

  async aboutToAppear(): Promise<void> {
    await this.reloadSources();
    this.reloadInvalidStats();
  }

  onPageShow(): void {
    this.nightMode = Settings.getInstance().get().nightMode;
    this.globalBgMode = Settings.getInstance().get().globalBgMode;
    this.globalBgImage = Settings.getInstance().get().globalBgImage;
    applyThemeSystemBar(this.getUIContext().getHostContext(), this.nightMode);
    resetNavDirection(); // 转场求值后复位，后续非 tab 切换走中性淡入
  }

  // tab 间为 replaceUrl，系统返回键也滑回左侧书架页而非退出应用
  onBackPress(): boolean {
    swipeToPrevTab('pages/SearchPage');
    return true;
  }

  // 方向转场：左右滑动切 tab 时页面随滑动方向滑入滑出；中性时 dx=0 原地淡入淡出
  pageTransition(): void {
    PageTransitionEnter({ duration: Theme.MS_PAGE, curve: Curve.EaseOut })
      .translate({ x: tabEnterDx() })
      .opacity(0);
    PageTransitionExit({ duration: Theme.MS_PAGE_OUT, curve: Curve.EaseIn })
      .translate({ x: tabExitDx() })
      .opacity(0);
  }

  private async reloadSources(): Promise<void> {
    const db = DbHelper.getInstance();
    await db.whenReady();
    this.sources = await db.getBookSources();
    this.sourceCount = this.sources.filter((s: BookSource): boolean => s.enabled && s.searchUrl.length > 0).length;
  }

  private async reloadInvalidStats(): Promise<void> {
    this.invalidSources = await DbHelper.getInstance().getInvalidSources();
  }

  private p(): UiPalette {
    return Theme.palette(this.nightMode);
  }

  private async startSearch(): Promise<void> {
    if (this.searching) {
      return;
    }
    const kw = this.keyword.trim();
    if (!kw) {
      promptAction.showToast({ message: '请输入书名或作者' });
      return;
    }
    if (this.sourceCount === 0) {
      promptAction.showToast({ message: '没有已启用的书源，请在「书源」标签启用' });
      this.tab = 1;
      return;
    }
    const sources = this.sources
      .filter((s: BookSource): boolean => s.enabled && s.searchUrl.length > 0);
    this.tab = 0;
    this.groups = [];
    const groupMap: Map<string, SearchResultGroup> = new Map();
    for (const s of sources) {
      const g = new SearchResultGroup();
      g.sourceName = s.bookSourceName || s.bookSourceUrl;
      g.sourceUrl = s.bookSourceUrl;
      this.groups.push(g);
      groupMap.set(s.bookSourceUrl, g);
    }
    this.searching = true;
    await searchBooks(sources, kw,
      (src: BookSource, books: BookInfoBean[], err: string): void => {
        const g = groupMap.get(src.bookSourceUrl);
        if (!g) {
          return;
        }
        g.books = books;
        g.status = err ? err : `ok`;
        if (err) {
          // 失败源：记入失效统计（源管理可见），本次搜索沉底
          g.failMark = true;
          DbHelper.getInstance().recordSourceFailure(src.bookSourceUrl);
        } else if (books.length > 0) {
          g.arrivalSeq = this.arrivalCounter++;
          DbHelper.getInstance().recordSourceSuccess(src.bookSourceUrl);
        }
        this.resortGroups();
      });
    this.searching = false;
    this.reloadInvalidStats();
  }

  /** 重排结果：搜索中在前 → 有匹配按到达先后（先出结果先排前） → 无结果 → 失败沉底 */
  private resortGroups(): void {
    const searching = this.groups.filter((g: SearchResultGroup): boolean => g.status === '');
    const matched = this.groups
      .filter((g: SearchResultGroup): boolean => g.status === 'ok' && g.books.length > 0)
      .sort((a: SearchResultGroup, b: SearchResultGroup): number => a.arrivalSeq - b.arrivalSeq);
    const empty = this.groups.filter((g: SearchResultGroup): boolean => g.status === 'ok' && g.books.length === 0);
    const failed = this.groups.filter((g: SearchResultGroup): boolean => g.status !== '' && g.status !== 'ok');
    this.groups = searching.concat(matched).concat(empty).concat(failed);
  }

  /** 粘贴导入（URL 或 JSON 文本） */
  private async doImportText(): Promise<void> {
    const input = this.importText.trim();
    if (!input) {
      promptAction.showToast({ message: '请输入书源 URL 或 JSON' });
      return;
    }
    this.importing = true;
    try {
      const count = await importBookSources(input);
      promptAction.showToast({ message: `成功导入 ${count} 个书源` });
      this.importText = '';
      await this.reloadSources();
    } catch (e) {
      promptAction.showToast({ message: `导入失败: ${e}` });
    } finally {
      this.importing = false;
    }
  }

  /** 上传导入：选择本机 .json 书源文件 */
  private async doUploadJson(): Promise<void> {
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const documentPicker = new picker.DocumentViewPicker(context);
      const options = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 3;
      options.fileSuffixFilters = ['.json'];
      const uris = await documentPicker.select(options);
      if (!uris || uris.length === 0) {
        return;
      }
      this.importing = true;
      let total = 0;
      for (const uri of uris) {
        try {
          const text = readTextFromUri(uri);
          total += await importBookSources(text);
        } catch (e) {
          promptAction.showToast({ message: `${decodeFileName(uri)} 导入失败` });
        }
      }
      promptAction.showToast({ message: total > 0 ? `上传成功 ${total} 个书源` : 'JSON 中未发现有效书源' });
      await this.reloadSources();
    } catch (e) {
      // 用户取消选择
    } finally {
      this.importing = false;
    }
  }

  /** 本地书籍导入：选择 .txt / .epub / .pdf / .docx 分发入库 */
  private async doImportLocalFiles(): Promise<void> {
    if (this.importing) {
      return;
    }
    this.importing = true;
    this.importStatus = '';
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const documentPicker = new picker.DocumentViewPicker(context);
      const options = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 5;
      options.fileSuffixFilters = ['.txt', '.epub', '.pdf', '.docx', '.doc',
        '.xlsx', '.xls', '.pptx', '.ppt'];
      const uris = await documentPicker.select(options);
      if (!uris || uris.length === 0) {
        this.importing = false;
        return;
      }
      let ok = 0;
      for (const uri of uris) {
        try {
          const fileName = decodeFileName(uri);
          const lower = fileName.toLowerCase();
          if (lower.endsWith('.epub')) {
            await importEpubFromUri(uri, fileName, context);
            ok++;
            continue;
          }
          if (lower.endsWith('.pdf')) {
            const bk = await importPdfFromUri(uri, fileName, context);
            // v2.1.11：扫描/图片版 PDF 走图片兜底，提示用户阅读方式
            if (bk.type === BOOK_TYPE_PDF_IMG) {
              promptAction.showToast({ message: `${fileName} 无可提取文字，已按图片模式导入` });
            }
            ok++;
            continue;
          }
          if (lower.endsWith('.docx')) {
            await importDocxFromUri(uri, fileName, context);
            ok++;
            continue;
          }
          if (lower.endsWith('.doc')) {
            // v2.2.0 旧版 .doc：嗅探 zip/RTF/OLE2 分发（zip 转走富文本链）
            await importDocFromUri(uri, fileName, context);
            promptAction.showToast({ message: `${fileName} 已导入（旧格式尽力解析）` });
            ok++;
            continue;
          }
          if (lower.endsWith('.xlsx')) {
            await importXlsxFromUri(uri, fileName, context);
            ok++;
            continue;
          }
          if (lower.endsWith('.xls')) {
            // v2.2.1 旧版 .xls：BIFF8 单元格提取（zip 实为 xlsx 自动转链）
            await importXlsFromUri(uri, fileName, context);
            promptAction.showToast({ message: `${fileName} 已导入（旧格式尽力解析）` });
            ok++;
            continue;
          }
          if (lower.endsWith('.pptx')) {
            await importPptxFromUri(uri, fileName, context);
            ok++;
            continue;
          }
          if (lower.endsWith('.ppt')) {
            // v2.2.1 旧版 .ppt：OLE2 文本原子提取（zip 实为 pptx 自动转链）
            await importPptFromUri(uri, fileName, context);
            promptAction.showToast({ message: `${fileName} 已导入（旧格式尽力解析）` });
            ok++;
            continue;
          }
          // 复制进沙箱持久目录：textPath 存沙箱路径，正文缺失时可重读兜底
          const savedPath = persistImportFile(context, uri, fileName);
          let text = '';
          if (savedPath) {
            try {
              text = readTxtFromPath(savedPath);
            } catch (e) {
              text = '';
            }
          }
          if (!text) {
            text = readTextFromUri(uri);
            if (text.includes('\uFFFD')) {
              promptAction.showToast({ message: '文件可能非 UTF-8，导入结果或有乱码' });
            }
          }
          if (!text.trim()) {
            promptAction.showToast({ message: `${fileName} 内容为空，未导入` });
            continue;
          }
          await importLocalTxt(fileName, text, savedPath || uri);
          ok++;
        } catch (e) {
          hilog.error(DOMAIN, 'HarmonyReader', 'import failed: %{public}s', `${e}`);
          promptAction.showToast({ message: `${decodeFileName(uri)} 导入失败` });
        }
      }
      this.importStatus = ok > 0 ? `成功导入 ${ok} 个文件` : '未导入任何文件';
      promptAction.showToast({ message: this.importStatus });
    } catch (e) {
      this.importStatus = `导入失败: ${e}`;
    } finally {
      this.importing = false;
    }
  }

  @Builder
  glassBackground() {
    Stack() {
      if (this.globalBgMode === 'image' && this.globalBgImage) {
        Image('file://' + this.globalBgImage)
          .width('100%').height('100%')
          .objectFit(ImageFit.Cover)
        Column()
          .width('100%').height('100%')
          .backgroundColor(this.nightMode ? 'rgba(16,19,24,0.55)' : 'rgba(247,244,239,0.45)')
      } else if (this.globalBgMode === 'read') {
        Column()
          .width('100%').height('100%')
          .backgroundColor(Settings.getInstance().get().bgColor)
      } else {
        Column()
          .width('100%').height('100%')
          .linearGradient({
            angle: 150,
            colors: [[this.p().pageBgStart, 0], [this.p().pageBgMid, 0.5], [this.p().pageBgEnd, 1]]
          })
        // 柔光光斑仅点缀默认渐变背景；图片/阅读底色模式不叠加，避免色块遮挡
        Circle().width(280).height(280).fill(this.p().blobA).blur(60)
          .position({ x: '60%', y: '-6%' })
        Circle().width(240).height(240).fill(this.p().blobB).blur(60)
          .position({ x: '-10%', y: '60%' })
      }
    }
    .width('100%').height('100%')
    // v2.3.2 背景延伸至状态栏/导航条安全区，夜间不再露出浅色底栏
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
  }

  /** 主按钮：渐变胶囊，宽度随文字自适应 */
  @Builder
  accentButton(label: string, disabled: boolean, cb: () => void) {
    Text(label)
      .fontSize(14).fontWeight(FontWeight.Medium).fontColor('#FFFFFF')
      .padding({ left: 22, right: 22, top: 10, bottom: 10 })
      .linearGradient({
        angle: 135,
        colors: disabled ?
          [[this.p().accent, 0], [this.p().accent, 1]] :
          [[this.p().accent, 0], [this.p().accentSoft, 1]]
      })
      .borderRadius(20)
      .opacity(disabled ? 0.55 : 1)
      .shadow({ radius: 12, color: 'rgba(31,111,235,0.35)', offsetY: 4 })
      .onClick(() => {
        if (!disabled) {
          cb();
        }
      })
  }

  /** 主按钮（紧凑版）：与「导入」同款渐变胶囊，用于书源标签操作区 */
  @Builder
  accentButtonSm(label: string, gradFrom: string, gradTo: string, glow: string,
    disabled: boolean, cb: () => void) {
    Text(label)
      .fontSize(13).fontWeight(FontWeight.Medium).fontColor('#FFFFFF')
      .padding({ left: 16, right: 16, top: 9, bottom: 9 })
      .linearGradient({
        angle: 135,
        colors: disabled ? [[gradFrom, 0], [gradFrom, 1]] : [[gradFrom, 0], [gradTo, 1]]
      })
      .borderRadius(18)
      .opacity(disabled ? 0.55 : 1)
      .shadow({ radius: 10, color: glow, offsetY: 3 })
      .onClick(() => {
        if (!disabled) {
          cb();
        }
      })
  }

  /** 次级按钮：玻璃描边胶囊 */
  @Builder
  ghostButton(label: string, color: string, cb: () => void) {
    Text(label)
      .fontSize(13).fontColor(color)
      .padding({ left: 16, right: 16, top: 8, bottom: 8 })
      .borderRadius(18)
      .backgroundColor(this.p().glassFill)
      .border({ width: 1, color: this.p().glassStroke })
      .onClick(() => {
        cb();
      })
  }

  /** 分段标签：整段玻璃容器，选中段渐变填充，宽度自适应均分 */
  @Builder
  segmentTabs() {
    Row() {
      this.segmentItem('搜索结果', 0)
      this.segmentItem('书源', 1)
      this.segmentItem('本地书籍', 2)
      this.segmentItem('图书馆', 3)
    }
    .width('94%')
    .padding(4)
    .margin({ top: 12 })
    .backgroundColor(this.p().glassFill)
    .backdropBlur(Theme.BLUR_BAR)
    .borderRadius(Theme.R_CHIP)
    .border({ width: 1, color: this.p().glassStroke })
  }

  @Builder
  segmentItem(label: string, idx: number) {
    Text(label)
      .fontSize(13)
      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      .fontWeight(this.tab === idx ? FontWeight.Bold : FontWeight.Normal)
      .fontColor(this.tab === idx ? '#FFFFFF' : this.p().sub)
      .textAlign(TextAlign.Center)
      .width('100%')
      .padding({ top: 9, bottom: 9 })
      .backgroundColor(this.tab === idx ?
        this.p().accent : 'rgba(0,0,0,0.001)')
      .borderRadius(Theme.R_CHIP - 4)
      .onClick(() => {
        this.tab = idx;
      })
      .layoutWeight(1)
  }

  @Builder
  resultTab() {
    if (this.sourceCount === 0) {
      Column() {
        Text('尚未导入书源').fontSize(16).fontColor(this.p().title)
        Text('切换到「书源」标签导入或上传 JSON')
          .fontSize(13).fontColor(this.p().sub).margin({ top: 8 })
        Row() {
          this.accentButton('管理书源', false, () => {
            this.tab = 1;
          })
        }.margin({ top: 16 })
      }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
    } else if (this.groups.length === 0) {
      Column() {
        Text('输入书名，多源并发搜索')
          .fontSize(15).fontColor(this.p().sub)
        Text(`${this.sourceCount} 个书源待命`)
          .fontSize(12).fontColor(this.p().sub).margin({ top: 8 })
      }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
    } else {
      List() {
        ForEach(this.groups, (g: SearchResultGroup) => {
          ListItem() {
            Column() {
              Row() {
                Text(g.sourceName)
                  .fontSize(14).fontWeight(FontWeight.Medium).fontColor(this.p().title)
                Blank()
                if (g.status === '') {
                  LoadingProgress().width(18).height(18)
                } else if (g.status === 'ok') {
                  Text(g.books.length > 0 ? `${g.books.length} 本` : '无结果')
                    .fontSize(12).fontColor(g.books.length > 0 ? this.p().ok : this.p().sub)
                } else {
                  Text('失败').fontSize(12).fontColor(this.p().danger)
                }
              }.width('100%').margin({ bottom: 6 })

              ForEach(g.books.slice(0, 30), (b: BookInfoBean) => {
                Row() {
                  Column() {
                    Text(b.name).fontSize(14).fontColor(this.p().accent)
                      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                    Row() {
                      if (b.author) {
                        Text(b.author).fontSize(12).fontColor(this.p().sub)
                          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                          .constraintSize({ maxWidth: '40%' })
                      }
                      if (b.lastChapter) {
                        Text(`  ${b.lastChapter}`).fontSize(12).fontColor(this.p().sub)
                          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                          .layoutWeight(1)
                      }
                    }.width('100%')
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)

                  this.ghostButton('查看', this.p().accent, () => {
                    DbHelper.getInstance().getBookSource(g.sourceUrl).then((full) => {
                      if (!full) {
                        promptAction.showToast({ message: '书源丢失' });
                        return;
                      }
                      const p = new PageParams();
                      p.origin = g.sourceUrl;
                      p.bookUrl = b.bookUrl;
                      p.name = b.name;
                      p.author = b.author;
                      p.intro = b.intro;
                      p.coverUrl = b.coverUrl;
                      p.kind = b.kind;
                      p.lastChapter = b.lastChapter;
                      resetNavDirection(); // 进详情页中性转场
                      router.pushUrl({ url: 'pages/BookDetailPage', params: p });
                    });
                  })
                }
                .width('100%')
                .padding({ top: 6, bottom: 6 })
              }, (b: BookInfoBean): string => b.bookUrl)
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 12, bottom: 12 })
            .backgroundColor(this.p().cardFill)
            .backdropBlur(Theme.BLUR_CARD)
            .borderRadius(Theme.R_CARD)
            .border({ width: 1, color: this.p().glassStroke })
            .shadow(Theme.glassShadowOf(this.p()))
          }
          .margin({ bottom: 10 })
        }, (g: SearchResultGroup): string => g.sourceUrl)
      }
      .layoutWeight(1)
      .width('100%')
      .padding({ left: 14, right: 14, top: 12, bottom: 100 })
    }
  }

  @Builder
  sourceTab() {
    // 导入玻璃卡片
    Column() {
      Text('导入书源（粘贴书源分享链接，或直接粘贴书源 JSON）')
        .fontSize(13).fontColor(this.p().sub).width('100%')
      TextArea({ text: this.importText, placeholder: 'https://...  或  [ {...} ]' })
        .height(80)
        .fontSize(13)
        .backgroundColor(this.p().glassFill)
        .borderRadius(Theme.R_CHIP)
        .onChange((v: string) => {
          this.importText = v;
        })
      Row() {
        this.accentButton(this.importing ? '导入中…' : '导入', this.importing, () => {
          this.doImportText();
        })
        this.accentButtonSm('上传 JSON', this.p().accent, this.p().accentSoft,
          'rgba(31,111,235,0.3)', this.importing, () => {
            this.doUploadJson();
          })
        if (this.importing) {
          LoadingProgress().width(22).height(22).margin({ left: 12 })
        }
        Blank()
        this.accentButtonSm('管理书源', this.p().ok, '#6FBF9E',
          'rgba(61,139,110,0.3)', false, () => {
            this.srcSheetVisible = true;
          })
      }.width('100%').margin({ top: 12 })
    }
    .width('94%')
    .padding(16)
    .margin({ top: 12 })
    .backgroundColor(this.p().cardFill)
    .backdropBlur(Theme.BLUR_CARD)
    .borderRadius(Theme.R_CARD)
    .border({ width: 1, color: this.p().glassStroke })
    .shadow(Theme.glassShadowOf(this.p()))

    // 书源列表（开关=选择启用）
    List() {
      ForEach(this.sources, (src: BookSource) => {
        ListItem() {
          Row() {
            Column() {
              Text(src.bookSourceName || src.bookSourceUrl)
                .fontSize(15).fontColor(this.p().title)
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(src.bookSourceUrl)
                .fontSize(11).fontColor(this.p().sub)
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                .margin({ top: 2 })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)

            Toggle({ type: ToggleType.Switch, isOn: src.enabled })
              .onChange(async (on: boolean) => {
                src.enabled = on;
                // 只更新开关列，不覆盖失效统计
                await DbHelper.getInstance().setSourceEnabled(src.bookSourceUrl, on);
                this.reloadSources();
              })
            Text('删除')
              .fontSize(13).fontColor(this.p().danger)
              .padding({ left: 10, right: 10, top: 6, bottom: 6 })
              .borderRadius(Theme.R_CHIP)
              .margin({ left: 4 })
              .onClick(() => {
                DbHelper.getInstance().deleteBookSource(src.bookSourceUrl).then(() => {
                  this.reloadSources();
                });
              })
          }
          .width('100%')
          .padding({ left: 14, right: 12, top: 12, bottom: 12 })
          .backgroundColor(this.p().cardFill)
          .backdropBlur(Theme.BLUR_CARD)
          .borderRadius(Theme.R_CARD)
          .border({ width: 1, color: this.p().glassStroke })
        }
        .margin({ bottom: 8 })
      }, (src: BookSource): string => src.bookSourceUrl)
    }
    .layoutWeight(1)
    .width('100%')
    .padding({ left: 14, right: 14, top: 12, bottom: 100 })
  }

  @Builder
  formatChip(icon: string, title: string, desc: string) {
    Column() {
      Text(icon).fontSize(24)
      Text(title).fontSize(14).fontWeight(FontWeight.Medium).fontColor(this.p().title).margin({ top: 6 })
      Text(desc).fontSize(11).fontColor(this.p().sub).margin({ top: 4 })
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .padding({ top: 16, bottom: 16, left: 8, right: 8 })
    .backgroundColor(this.p().glassFill)
    .backdropBlur(Theme.BLUR_CARD)
    .borderRadius(Theme.R_CARD)
    .border({ width: 1, color: this.p().glassStroke })
    .alignItems(HorizontalAlign.Center)
  }

  @Builder
  importTab() {
    Column() {
      // 主行动区
      Column() {
        Text('📥')
          .fontSize(44)
        Text('导入本地书籍')
          .fontSize(17).fontWeight(FontWeight.Bold).fontColor(this.p().title)
          .margin({ top: 10 })
        Text('选择手机中的文档，自动提取文字入库阅读')
          .fontSize(13).fontColor(this.p().sub)
          .margin({ top: 6 })
        Row() {
          this.accentButton(this.importing ? '导入中…' : '选择文件导入', this.importing, () => {
            this.doImportLocalFiles();
          })
        }.margin({ top: 20 })
        if (this.importStatus) {
          Text(this.importStatus).fontSize(13).fontColor(this.p().ok).margin({ top: 12 })
        }
      }
      .width('100%')
      .padding({ top: 30, bottom: 26, left: 20, right: 20 })
      .backgroundColor(this.p().cardFill)
      .backdropBlur(Theme.BLUR_CARD)
      .borderRadius(Theme.R_CARD)
      .border({ width: 1, color: this.p().glassStroke })
      .shadow(Theme.glassShadowOf(this.p()))
      .alignItems(HorizontalAlign.Center)

      // 格式说明六卡（两行均分）
      Row({ space: 8 }) {
        Column() {
          this.formatChip('📄', 'TXT', '按第X章/回\n自动切分')
        }.layoutWeight(1)
        Column() {
          this.formatChip('📚', 'EPUB', '解析目录\n与图文正文')
        }.layoutWeight(1)
        Column() {
          this.formatChip('📕', 'PDF', '提取文字\n按页重排')
        }.layoutWeight(1)
      }
      .width('100%')
      .margin({ top: 14 })
      Row({ space: 8 }) {
        Column() {
          this.formatChip('📘', 'Word', 'docx 图文表格\n完整排版')
        }.layoutWeight(1)
        Column() {
          this.formatChip('📗', 'Excel', 'xlsx 工作表\n网格还原')
        }.layoutWeight(1)
        Column() {
          this.formatChip('📙', 'PPT', 'pptx 逐页\n文本表格')
        }.layoutWeight(1)
      }
      .width('100%')
      .margin({ top: 8 })

      Text('提示：扫描图片版 PDF 提不到文字时自动按图片模式导入；旧版 .doc/.xls/.ppt 尽力解析；书源 JSON 请在「书源」标签导入')
        .fontSize(12).fontColor(this.p().sub)
        .margin({ top: 14 })
    }
    .width('100%')
    .layoutWeight(1)
    .padding({ left: 14, right: 14, top: 12, bottom: 100 })
  }

  /** 逐个检测书源可用性：搜索规则能否搜到结果；失败的记入无效列表 */
  private async checkSources(): Promise<void> {
    if (this.srcChecking) {
      return;
    }
    this.srcChecking = true;
    this.srcCheckDone = false;
    this.srcInvalidUrls = [];
    let ok = 0;
    let fail = 0;
    for (const src of this.sources) {
      if (!src.searchUrl) {
        fail++;
        this.srcInvalidUrls.push(src.bookSourceUrl);
        continue;
      }
      try {
        const kw = src.ruleSearch && src.ruleSearch.checkKeyWord ? src.ruleSearch.checkKeyWord : '我的';
        const parts = buildSearchUrlEx(src, kw, 1);
        if (!parts.url) {
          fail++;
          this.srcInvalidUrls.push(src.bookSourceUrl);
          continue;
        }
        const body = await httpFetch(parts.url, src.header, parts.method, parts.body,
          src.bookSourceUrl, parts.charset);
        const books = parseSearchResult(src, body, kw);
        if (books.length > 0) {
          ok++;
          await DbHelper.getInstance().markSourceChecked(src.bookSourceUrl, true);
        } else {
          fail++;
          this.srcInvalidUrls.push(src.bookSourceUrl);
          await DbHelper.getInstance().markSourceChecked(src.bookSourceUrl, false);
        }
      } catch (e) {
        fail++;
        this.srcInvalidUrls.push(src.bookSourceUrl);
        await DbHelper.getInstance().markSourceChecked(src.bookSourceUrl, false);
      }
    }
    this.srcCheckOk = ok;
    this.srcCheckFail = fail;
    this.srcCheckDone = true;
    this.srcChecking = false;
    this.reloadInvalidStats();
  }

  /** 失效源合并清单：本次检测失败 + 失效记录（搜索失败自动计入），去重 */
  private collectInvalidUrls(): string[] {
    const set = new Set<string>();
    for (const u of this.srcInvalidUrls) {
      if (u) {
        set.add(u);
      }
    }
    for (const r of this.invalidSources) {
      if (r.url) {
        set.add(r.url);
      }
    }
    const list: string[] = [];
    set.forEach((u: string): void => {
      list.push(u);
    });
    return list;
  }

  /** 清除失效书源：按失效源统计（检测失败 + 搜索失败记录）删除 */
  private clearInvalidSources(): void {
    const urls = this.collectInvalidUrls();
    if (urls.length === 0) {
      promptAction.showToast({ message: '当前没有失效书源' });
      return;
    }
    AlertDialog.show({
      message: `确定删除 ${urls.length} 个失效书源？（含失效源记录与本次检测失败）`,
      secondaryButton: {
        value: '删除',
        fontColor: this.p().danger,
        action: () => {
          const db = DbHelper.getInstance();
          let chain: Promise<void> = Promise.resolve();
          for (const u of urls) {
            chain = chain.then(() => db.deleteBookSource(u));
          }
          chain.then(() => {
            this.srcInvalidUrls = [];
            this.srcCheckDone = false;
            this.reloadSources();
            this.reloadInvalidStats();
            promptAction.showToast({ message: `已删除 ${urls.length} 个失效书源` });
          });
        }
      },
      primaryButton: {
        value: '取消',
        action: () => {
        }
      }
    });
  }

  @Builder
  sheetStatCell(num: string, label: string, color: string) {
    Column() {
      Text(num).fontSize(22).fontWeight(FontWeight.Bold).fontColor(color)
      Text(label).fontSize(11).fontColor(this.p().sub).margin({ top: 4 })
    }
    .layoutWeight(1)
    .padding({ top: 12, bottom: 12 })
    .backgroundColor(this.p().glassFill)
    .borderRadius(Theme.R_CHIP)
    .border({ width: 1, color: this.p().glassStroke })
  }

  /** 失效时间人性化显示 */
  private failTimeText(ts: number): string {
    if (ts <= 0) {
      return '—';
    }
    const d = new Date(ts);
    const pad = (n: number): string => n < 10 ? `0${n}` : `${n}`;
    return `${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}`;
  }

  /** 书源管理半模态面板：统计 + 可用性检测 + 清除失效 + 清空全部 + 失效源记录 */
  @Builder
  sourceManageSheet() {
    Column() {
      Row({ space: 10 }) {
        this.sheetStatCell(`${this.sources.length}`, '书源总数', this.p().title)
        this.sheetStatCell(`${this.sourceCount}`, '已启用', this.p().ok)
        this.sheetStatCell(`${this.invalidSources.length}`, '失效源',
          this.invalidSources.length > 0 ? this.p().danger : this.p().sub)
        this.sheetStatCell(this.srcChecking ? '…' : (this.srcCheckDone ? `${this.srcCheckFail}` : '—'),
          '本次检测失效', this.srcCheckDone && this.srcCheckFail > 0 ? this.p().danger : this.p().sub)
      }
      .width('100%')

      // 失效源记录列表（搜索失败自动累计，按失效次数降序）
      if (this.invalidSources.length > 0) {
        Column() {
          Text(`失效源记录（${this.invalidSources.length}）—— 搜索失败自动计入，失败越多排越后`)
            .fontSize(12).fontColor(this.p().sub).width('100%').margin({ bottom: 6 })
          List() {
            ForEach(this.invalidSources.slice(0, 20), (r: InvalidSourceRow) => {
              ListItem() {
                Row() {
                  Column() {
                    Text(r.name || r.url)
                      .fontSize(13).fontColor(this.p().title)
                      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(`失效 ${r.failCount} 次 · 最近 ${this.failTimeText(r.lastFailTime)}`)
                      .fontSize(11).fontColor(this.p().sub).margin({ top: 2 })
                  }
                  .layoutWeight(1).alignItems(HorizontalAlign.Start)
                  .constraintSize({ maxWidth: '70%' })

                  Text('删除')
                    .fontSize(12).fontColor(this.p().danger)
                    .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                    .borderRadius(Theme.R_CHIP)
                    .border({ width: 1, color: this.p().glassStroke })
                    .onClick(() => {
                      DbHelper.getInstance().deleteBookSource(r.url).then(() => {
                        this.reloadSources();
                        this.reloadInvalidStats();
                      });
                    })
                }
                .width('100%')
                .padding({ top: 6, bottom: 6 })
                .border({ width: { bottom: 1 }, color: this.p().glassStroke })
              }
            }, (r: InvalidSourceRow): string => r.url)
          }
          .width('100%')
          .height(130)
          .scrollBar(BarState.Auto)
        }
        .width('100%')
        .margin({ top: 12 })
      }

      Text(this.srcChecking ? '正在逐个请求书源搜索接口，请稍候…'
        : (this.invalidSources.length > 0 || this.srcInvalidUrls.length > 0 ?
          `已统计 ${this.collectInvalidUrls().length} 个失效书源（搜索失败自动计入 + 本次检测），可一键清除`
          : '暂无失效书源；也可运行可用性检测批量排查，或清空全部重新导入。'))
        .fontSize(12).fontColor(this.p().sub)
        .width('100%').margin({ top: 14 }).lineHeight(18)

      if (this.srcChecking) {
        Row() {
          LoadingProgress().width(22).height(22)
          Text('逐个书源检测中…')
            .fontSize(12).fontColor(this.p().sub).margin({ left: 10 })
        }.margin({ top: 10 })
      }

      Column({ space: 10 }) {
        this.accentButton(this.srcChecking ? '检测中…' : '检测书源可用性', this.srcChecking, () => {
          this.checkSources();
        })
        Row({ space: 10 }) {
          this.accentButtonSm(this.collectInvalidUrls().length > 0 ?
            `清理失效书源(${this.collectInvalidUrls().length})` : '清理失效书源', this.p().danger, this.p().dangerSoft,
            'rgba(217,72,60,0.28)', this.collectInvalidUrls().length === 0, () => {
              this.clearInvalidSources();
            })
          this.accentButtonSm('清空全部', this.p().danger, this.p().dangerSoft,
            'rgba(217,72,60,0.28)', false, () => {
              AlertDialog.show({
                message: '确定清空所有书源？',
                secondaryButton: {
                  value: '清空',
                  fontColor: this.p().danger,
                  action: () => {
                    DbHelper.getInstance().clearBookSources().then(() => {
                      this.srcCheckDone = false;
                      this.srcInvalidUrls = [];
                      this.reloadSources();
                      this.reloadInvalidStats();
                    });
                  }
                },
                primaryButton: {
                  value: '取消',
                  action: () => {
                  }
                }
              });
            })
        }.width('100%').justifyContent(FlexAlign.Start)
      }
      .width('100%')
      .margin({ top: 16 })
      .alignItems(HorizontalAlign.Start)

      Blank()
    }
    .width('100%')
    .height('100%')
    .padding({ left: 20, right: 20, top: 8, bottom: 24 })
    .backgroundColor(this.p().sheetBg)
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      this.glassBackground()

      Column() {
        // 顶部玻璃搜索 Dock（状态栏下方；图书馆标签自带搜索框，故隐藏）
        if (this.tab !== 3) {
        Row() {
          Search({ value: this.keyword, placeholder: '书名 / 作者' })
            .layoutWeight(1)
            .height(40)
            .backgroundColor('rgba(0,0,0,0.001)')
            .onChange((v: string) => {
              this.keyword = v;
            })
            .onSubmit(() => {
              this.startSearch();
            })
          this.accentButton(this.searching ? '搜索中' : '搜索', this.searching, () => {
            this.startSearch();
          })
        }
        .width('94%')
        .padding({ left: 10, right: 10, top: 6, bottom: 6 })
        .margin({ top: 10 })
        .backgroundColor(this.p().glassFillStrong)
        .backdropBlur(Theme.BLUR_DOCK)
        .borderRadius(Theme.R_DOCK)
        .border({ width: 1, color: this.p().glassStroke })
        .shadow(Theme.glassShadowOf(this.p()))
        }

        // 分段标签（自适应均分）
        this.segmentTabs()

        if (this.sourceCount > 0 && this.tab === 0) {
          Text(`已启用 ${this.sourceCount} 个书源`)
            .fontSize(11).fontColor(this.p().sub)
            .width('94%').margin({ top: 8 })
        }

        if (this.tab === 0) {
          this.resultTab()
        } else if (this.tab === 1) {
          this.sourceTab()
        } else if (this.tab === 2) {
          this.importTab()
        } else {
          LibraryTab({ nightMode: this.nightMode })
        }
      }
      .width('100%').height('100%')

      // 底部 Dock 常驻，当前页（搜索）带示意灯
      TabDockBar({ nightMode: this.nightMode, curUrl: 'pages/SearchPage' })
    }
    .width('100%').height('100%')
    .bindSheet($$this.srcSheetVisible, this.sourceManageSheet(), {
      height: 560,
      preferType: SheetType.BOTTOM,
      backgroundColor: this.p().sheetBg,
      title: { title: '管理书源' }
    })
    .gesture(
      // 左右滑动切换 Dock 页（核心交互；仅捕获横向手势，纵向滚动不受影响）
      PanGesture({ direction: PanDirection.Horizontal, distance: 16 })
        .onActionEnd((event: GestureEvent) => {
          const dx = event.offsetX;
          if (dx <= -48) {
            swipeToNextTab('pages/SearchPage');
          } else if (dx >= 48) {
            swipeToPrevTab('pages/SearchPage');
          }
        })
    )
  }
}
