/**
 * 我的 —— 汇聚：外观（夜间模式/阅读底色/全局背景） / 翻译 / 失效书源 / 关于
 * 液体玻璃统一设计
 */
import { router, promptAction } from '@kit.ArkUI';
import { bundleManager, common } from '@kit.AbilityKit';
import { picker, fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Book } from '../model/Book';
import { DbHelper, InvalidSourceRow } from '../common/DbHelper';
import { Settings } from '../common/Settings';
import { langLabel } from '../common/Translator';
import { Theme, UiPalette } from '../common/Theme';
import { swipeToNextTab, swipeToPrevTab, resetNavDirection, tabEnterDx, tabExitDx } from '../common/TabNav';
import { TabDockBar } from '../components/TabDockBar';
import { applyThemeSystemBar } from '../common/SystemBar';

const DOMAIN = 0x0000;

// 底色预设对应正文色
const BG_TEXT: string[] = ['#3B3B3B', '#3B3B3B', '#4A463A', '#37503C', '#B5B9C0'];
const BG_NAMES: string[] = ['纸质米', '纯白', '米黄', '豆绿', '纯黑'];

/** 把 picker 图片 URI 复制到应用沙箱，返回沙箱路径（失败空串） */
function persistImageUri(context: common.UIAbilityContext, uri: string): string {
  try {
    const dir = context.filesDir + '/backgrounds';
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
    } catch (e) {
      fs.mkdirSync(dir, true);
    }
    const dest = `${dir}/bg_${Date.now()}.jpg`;
    const src = fs.openSync(uri, fs.OpenMode.READ_ONLY);
    try {
      const dst = fs.openSync(dest, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
      try {
        fs.copyFileSync(src.fd, dst.fd);
      } finally {
        fs.closeSync(dst);
      }
    } finally {
      fs.closeSync(src);
    }
    return dest;
  } catch (e) {
    hilog.warn(DOMAIN, 'HarmonyReader', 'persistImageUri failed: %{public}s', `${e}`);
    return '';
  }
}

@Entry
@Component
struct MyPage {
  @State nightMode: boolean = Settings.getInstance().get().nightMode;
  @State bgColor: string = Settings.getInstance().get().bgColor;
  @State books: Book[] = [];
  @State version: string = '2.3.4';
  @State globalBgMode: string = Settings.getInstance().get().globalBgMode;
  @State globalBgImage: string = Settings.getInstance().get().globalBgImage;
  // 翻译管理：开关 + 目标语言
  @State translateEnabled: boolean = Settings.getInstance().get().translateEnabled;
  @State translateTargetLang: string = Settings.getInstance().get().translateTargetLang;
  // 失效书源统计（搜索/检测自动记录）
  @State invalidCount: number = 0;
  @State invalidSheetVisible: boolean = false;
  @State invalidSources: InvalidSourceRow[] = [];
  // 「关于」弹窗（半模态）
  @State aboutSheetVisible: boolean = false;
  // 「使用说明」弹窗（半模态）
  @State helpSheetVisible: boolean = false;

  async aboutToAppear(): Promise<void> {
    const db = DbHelper.getInstance();
    await db.whenReady();
    this.books = await db.getBooks(false);
    try {
      const info = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      if (info.versionName) {
        this.version = info.versionName;
      }
    } catch (e) {
      // 保持默认
    }
    this.invalidSources = await db.getInvalidSources();
    this.invalidCount = this.invalidSources.length;
  }

  onPageShow(): void {
    this.nightMode = Settings.getInstance().get().nightMode;
    this.bgColor = Settings.getInstance().get().bgColor;
    this.globalBgMode = Settings.getInstance().get().globalBgMode;
    this.globalBgImage = Settings.getInstance().get().globalBgImage;
    this.translateEnabled = Settings.getInstance().get().translateEnabled;
    this.translateTargetLang = Settings.getInstance().get().translateTargetLang;
    DbHelper.getInstance().getInvalidSources().then((rows: InvalidSourceRow[]): void => {
      this.invalidSources = rows;
      this.invalidCount = rows.length;
    });
    applyThemeSystemBar(this.getUIContext().getHostContext(), this.nightMode);
    resetNavDirection(); // 转场求值后复位，后续非 tab 切换走中性淡入
  }

  // tab 间为 replaceUrl，系统返回键也滑回左侧上一页而非退出应用
  onBackPress(): boolean {
    swipeToPrevTab('pages/MyPage');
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

  /** 选择相册/图片作为全局背景：复制到沙箱持久化 */
  private async pickBgImage(): Promise<void> {
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const photoPicker = new picker.PhotoViewPicker(context);
      const options = new picker.PhotoSelectOptions();
      options.MIMEType = picker.PhotoViewMIMETypes.IMAGE_TYPE;
      options.maxSelectNumber = 1;
      const result = await photoPicker.select(options);
      if (!result || !result.photoUris || result.photoUris.length === 0) {
        return;
      }
      const saved = persistImageUri(context, result.photoUris[0]);
      if (!saved) {
        promptAction.showToast({ message: '图片保存失败' });
        return;
      }
      await Settings.getInstance().setGlobalBgImage(saved);
      await Settings.getInstance().setGlobalBgMode('image');
      this.globalBgImage = saved;
      this.globalBgMode = 'image';
      promptAction.showToast({ message: '背景图已启用（返回各页生效）' });
    } catch (e) {
      // 用户取消选择
    }
  }

  private async setGlobalBg(mode: string): Promise<void> {
    await Settings.getInstance().setGlobalBgMode(mode);
    this.globalBgMode = mode;
  }

  private p(): UiPalette {
    return Theme.palette(this.nightMode);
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
          .position({ x: '62%', y: '-8%' })
        Circle().width(240).height(240).fill(this.p().blobC).blur(60)
          .position({ x: '-10%', y: '58%' })
      }
    }
    .width('100%').height('100%')
    // v2.3.2 背景延伸至状态栏/导航条安全区，夜间不再露出浅色底栏
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
  }

  @Builder
  sectionCard(title: string) {
    Text(title)
      .fontSize(13).fontColor(this.p().sub)
      .width('100%')
      .padding({ left: 6, top: 2, bottom: 6 })
  }

  @Builder
  bgModeChip(label: string, mode: string) {
    Text(label)
      .fontSize(13)
      .fontColor(this.globalBgMode === mode ? '#FFFFFF' : this.p().title)
      .padding({ left: 14, right: 14, top: 8, bottom: 8 })
      .backgroundColor(this.globalBgMode === mode ? this.p().accent : 'rgba(0,0,0,0.001)')
      .borderRadius(Theme.R_CHIP)
      .border({ width: 1, color: this.globalBgMode === mode ? 'rgba(0,0,0,0)' : this.p().glassStroke })
      .margin({ right: 10 })
      .onClick(() => {
        this.setGlobalBg(mode);
      })
  }

  /** 「关于」弹窗内的小节标题 */
  @Builder
  aboutSecTitle(t: string) {
    Text(t).fontSize(13).fontWeight(FontWeight.Medium)
      .fontColor(this.p().title).width('100%').margin({ top: 14 })
  }

  /** 「关于」弹窗内的正文行 */
  @Builder
  aboutLine(t: string) {
    Text(t).fontSize(12).fontColor(this.p().sub)
      .width('100%').margin({ top: 6 }).lineHeight(18)
  }

  /** 「关于」半模态弹窗：应用简介 / 版权 / 借鉴致谢 / 声明 */
  @Builder
  aboutSheet() {
    Scroll() {
      Column() {
        Column() {
          Text('📖').fontSize(46)
          Text('自由阅读').fontSize(20).fontWeight(FontWeight.Bold)
            .fontColor(this.p().title).margin({ top: 10 })
          Text(`版本 ${this.version}`).fontSize(12).fontColor(this.p().sub)
            .margin({ top: 6 })
        }
        .width('100%')
        .padding({ top: 18, bottom: 6 })

        this.aboutSecTitle('应用简介')
        this.aboutLine('本地 TXT / EPUB 阅读、书源 JSON 导入与多源搜索；纯本地运行、无广告、不收集个人信息。')

        Divider().color(this.p().glassStroke).margin({ top: 16 })
        this.aboutSecTitle('版权信息')
        this.aboutLine('© 2026 流浪公子 版权所有。')
        this.aboutLine('本应用为个人学习与研究用途的免费软件，未经许可不得用于商业用途。')

        Divider().color(this.p().glassStroke).margin({ top: 16 })
        this.aboutSecTitle('借鉴与致谢')
        this.aboutLine('阅读交互、书源规则格式与目录/正文解析思路，借鉴参考了开源阅读项目 Legado（作者: gedoor，https://github.com/gedoor/legado）。')
        this.aboutLine('书源 JSON 兼容 Legado 格式；本应用为独立的鸿蒙原生实现，未使用其源码，仅参考其规则规范与交互设计。')

        Divider().color(this.p().glassStroke).margin({ top: 16 })
        this.aboutSecTitle('技术栈')
        this.aboutLine('HarmonyOS NEXT · API 26 · ArkTS Stage 模型，零第三方依赖；液体玻璃设计语言。')
      }
      .width('92%')
      .padding({ bottom: 30 })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .backgroundColor(this.p().sheetBg)
    .scrollBar(BarState.Auto)
  }

  /** 「使用说明」半模态弹窗：各功能简要用法（样式与「关于」一致） */
  @Builder
  helpSheet() {
    Scroll() {
      Column() {
        Column() {
          Text('💡').fontSize(46)
          Text('使用说明').fontSize(20).fontWeight(FontWeight.Bold)
            .fontColor(this.p().title).margin({ top: 10 })
          Text('几秒钟上手自由阅读').fontSize(12).fontColor(this.p().sub)
            .margin({ top: 6 })
        }
        .width('100%')
        .padding({ top: 18, bottom: 6 })

        this.aboutSecTitle('阅读页操作')
        this.aboutLine('点屏幕左 1/3 上一页、右 1/3 下一页，也可左右横滑翻页；点屏幕中间呼出/收起顶部与底部玻璃菜单。')
        this.aboutLine('底部菜单：字号增减、行距、翻页方式（无特效/覆盖/淡入）、底色、目录、下载（网文离线缓存全书）。')
        this.aboutLine('长按正文选中文字：可复制、翻译（翻译需在「翻译」中开启并选目标语言）。')
        this.aboutLine('PDF 图片页支持双指捏合放大缩小（1~4 倍），放大后单指拖动平移看图，翻页自动复位。')

        Divider().color(this.p().glassStroke).margin({ top: 16 })
        this.aboutSecTitle('找网文（书源）')
        this.aboutLine('底部「搜索」页 →「书源」标签：粘贴书源分享链接或直接粘贴书源 JSON 导入，兼容开源阅读 Legado 格式。')
        this.aboutLine('书源列表中可开关启用、删除单个；搜索失败的源自动记入本页「失效源记录」，可一键清理。')
        this.aboutLine('「搜索」标签输入书名多源聚合搜索，点结果加入书架，阅读页自动下载并可离线缓存。')

        Divider().color(this.p().glassStroke).margin({ top: 16 })
        this.aboutSecTitle('本地书籍')
        this.aboutLine('「搜索」页 →「本地书籍」标签：选择本机 .txt / .epub / .pdf / .docx / .doc / .xlsx / .xls / .pptx / .ppt 文件导入，自动切分章节。')
        this.aboutLine('扫描图片版 PDF 提不到文字时自动按图片模式逐页渲染导入，封面为赤红色标识，翻页即翻页图片。')
        this.aboutLine('办公文档（Word / Excel / PPT）完整排版阅读：Word 标题层级与表格图片、Excel 工作表网格、PPT 逐页文本表格；双指捏合缩放、底部切章与夜间模式。旧版 .doc / .xls / .ppt 尽力提取。')
        this.aboutLine('若旧版导入的 PDF 显示空白、或旧版办公文档只有纯文本，请长按该书删除后重新导入即可体验新版效果。')

        Divider().color(this.p().glassStroke).margin({ top: 16 })
        this.aboutSecTitle('书架管理')
        this.aboutLine('书架点书封面继续阅读；长按书籍弹出删除/详情；书详情页可看目录、更新（网文）与继续阅读。')

        Divider().color(this.p().glassStroke).margin({ top: 16 })
        this.aboutSecTitle('外观设置')
        this.aboutLine('本页「外观」：夜间模式联动深色界面与阅读底色；阅读背景五款预设；全局背景可自定义图片（书架/搜索/我的页生效）。')
        this.aboutLine('底部 Dock 左右滑动或点击可在书架、搜索、我的之间切换。')
      }
      .width('92%')
      .padding({ bottom: 30 })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .backgroundColor(this.p().sheetBg)
    .scrollBar(BarState.Auto)
  }

  private failTimeText(ts: number): string {
    if (ts <= 0) {
      return '—';
    }
    const d = new Date(ts);
    const pad = (n: number): string => n < 10 ? `0${n}` : `${n}`;
    return `${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}`;
  }

  /** 失效源记录半模态：搜索失败自动统计，可逐个删除 */
  @Builder
  invalidSheet() {
    Column() {
      if (this.invalidSources.length === 0) {
        Column() {
          Text('✓').fontSize(40).fontColor(this.p().ok)
          Text('暂无失效书源记录').fontSize(15).fontColor(this.p().title).margin({ top: 10 })
          Text('搜索失败的書源会自动记录在此，失败越多排越后').fontSize(12)
            .fontColor(this.p().sub).margin({ top: 6 })
        }.width('100%').padding({ top: 40 }).alignItems(HorizontalAlign.Center)
      } else {
        Text(`共 ${this.invalidSources.length} 个失效书源（搜索/检测失败自动记录）`)
          .fontSize(13).fontColor(this.p().sub).width('100%').margin({ top: 4 })
        List() {
          ForEach(this.invalidSources, (r: InvalidSourceRow) => {
            ListItem() {
              Row() {
                Column() {
                  Text(r.name || r.url)
                    .fontSize(14).fontColor(this.p().title)
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(`失效 ${r.failCount} 次 · 最近 ${this.failTimeText(r.lastFailTime)}`)
                    .fontSize(11).fontColor(this.p().sub).margin({ top: 2 })
                }
                .layoutWeight(1).alignItems(HorizontalAlign.Start)
                .constraintSize({ maxWidth: '72%' })

                Text('删除')
                  .fontSize(13).fontColor(this.p().danger)
                  .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                  .borderRadius(Theme.R_CHIP)
                  .border({ width: 1, color: this.p().glassStroke })
                  .onClick(() => {
                    DbHelper.getInstance().deleteBookSource(r.url).then(() => {
                      DbHelper.getInstance().getInvalidSources().then((rows: InvalidSourceRow[]): void => {
                        this.invalidSources = rows;
                        this.invalidCount = rows.length;
                      });
                      promptAction.showToast({ message: '已删除' });
                    });
                  })
              }
              .width('100%')
              .padding({ top: 9, bottom: 9 })
              .border({ width: { bottom: 1 }, color: this.p().glassStroke })
            }
          }, (r: InvalidSourceRow): string => r.url)
        }
        .width('100%').layoutWeight(1).scrollBar(BarState.Auto)

        // v2.2.7：失效源清理按钮——有失效记录时可一键删除（删除对应书源）
        Button('清理全部失效源')
          .fontSize(14)
          .fontColor(this.p().danger)
          .backgroundColor(this.p().dangerSoft)
          .borderRadius(Theme.R_CHIP)
          .height(40)
          .width('100%')
          .margin({ top: 12 })
          .clickEffect({ level: ClickEffectLevel.LIGHT })
          .onClick(() => {
            const n = this.invalidSources.length;
            AlertDialog.show({
              message: `确定删除 ${n} 个失效书源？将同时从书源列表中移除`,
              secondaryButton: {
                value: '删除',
                fontColor: this.p().danger,
                action: () => {
                  const db = DbHelper.getInstance();
                  let chain: Promise<void> = Promise.resolve();
                  for (const r of this.invalidSources) {
                    chain = chain.then(() => db.deleteBookSource(r.url));
                  }
                  chain.then(() => {
                    db.getInvalidSources().then((rows: InvalidSourceRow[]): void => {
                      this.invalidSources = rows;
                      this.invalidCount = rows.length;
                    });
                    promptAction.showToast({ message: `已清理 ${n} 个失效书源` });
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
      }
    }
    .width('100%').height('100%')
    .padding({ left: 20, right: 20, top: 8, bottom: 20 })
    .backgroundColor(this.p().sheetBg)
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      this.glassBackground()

      Column() {
        // 玻璃顶栏
        Row() {
          Text('我的')
            .fontSize(20).fontWeight(FontWeight.Bold).fontColor(this.p().title)
          Blank()
        }
        .width('94%')
        .padding({ left: 10, right: 18, top: 10, bottom: 10 })
        .backgroundColor(this.p().glassFill)
        .backdropBlur(Theme.BLUR_BAR)
        .borderRadius(Theme.R_DOCK)
        .border({ width: 1, color: this.p().glassStroke })
        .shadow(Theme.glassShadowOf(this.p()))
        .margin({ top: 10, bottom: 12 })

        Scroll() {
          Column() {
            // 夜间模式
            this.sectionCard('外观')
            Column() {
              Row() {
                Column() {
                  Text('夜间模式').fontSize(15).fontColor(this.p().title)
                  Text('深色界面与阅读底色联动').fontSize(12).fontColor(this.p().sub)
                    .margin({ top: 3 })
                }.alignItems(HorizontalAlign.Start).layoutWeight(1)

                Toggle({ type: ToggleType.Switch, isOn: this.nightMode })
                  .selectedColor(this.p().accent)
                  .onChange(async (on: boolean) => {
                    this.nightMode = on;
                    await Settings.getInstance().setNightMode(on);
                    this.bgColor = Settings.getInstance().get().bgColor;
                    // 状态栏/底部导航条随主题即时变黑/变透
                    applyThemeSystemBar(this.getUIContext().getHostContext(), on);
                  })
              }.width('100%')

              // 软件背景（阅读底色）
              Text('阅读背景').fontSize(15).fontColor(this.p().title)
                .width('100%').margin({ top: 16, bottom: 10 })
              Row() {
                ForEach(Settings.bgPresets(), (c: string, i: number) => {
                  Column() {
                    Stack() {
                      Column().width(40).height(40).backgroundColor(c)
                        .borderRadius(10)
                        .border({ width: 1, color: this.p().glassStroke })
                      if (this.bgColor === c) {
                        Text('✓').fontSize(16).fontColor(this.p().accent)
                      }
                    }
                    Text(BG_NAMES[i]).fontSize(10).fontColor(this.p().sub).margin({ top: 4 })
                  }
                  .layoutWeight(1)
                  .onClick(async () => {
                    const night = c === '#000000';
                    await Settings.getInstance().setBgColor(c, BG_TEXT[i]);
                    if (night !== this.nightMode) {
                      await Settings.getInstance().setNightMode(night);
                      this.nightMode = night;
                      applyThemeSystemBar(this.getUIContext().getHostContext(), night);
                    }
                    this.bgColor = c;
                  })
                }, (c: string): string => c)
              }.width('100%')

              // 全局背景（书架/搜索/我的页面底图）
              Text('全局背景').fontSize(15).fontColor(this.p().title)
                .width('100%').margin({ top: 16, bottom: 4 })
              Text('应用于书架、搜索、我的页面；不影响阅读页底色').fontSize(11)
                .fontColor(this.p().sub).width('100%').margin({ bottom: 10 })
              Row() {
                this.bgModeChip('默认', 'default')
                this.bgModeChip('阅读底色', 'read')
                this.bgModeChip('图片', 'image')
              }.width('100%')

              Row() {
                Text(this.globalBgMode === 'image' && this.globalBgImage ? '更换图片' : '上传图片作为背景')
                  .fontSize(13).fontColor(this.p().accent)
                  .padding({ left: 14, right: 14, top: 8, bottom: 8 })
                  .borderRadius(Theme.R_CHIP)
                  .border({ width: 1, color: this.p().glassStroke })
                  .backgroundColor(this.p().glassFill)
                  .onClick(() => {
                    this.pickBgImage();
                  })
                if (this.globalBgMode === 'image' && this.globalBgImage) {
                  Text('移除图片')
                    .fontSize(13).fontColor(this.p().danger)
                    .padding({ left: 14, right: 14, top: 8, bottom: 8 })
                    .borderRadius(Theme.R_CHIP)
                    .border({ width: 1, color: this.p().glassStroke })
                    .margin({ left: 10 })
                    .onClick(async () => {
                      await Settings.getInstance().setGlobalBgImage('');
                      await Settings.getInstance().setGlobalBgMode('default');
                      this.globalBgImage = '';
                      this.globalBgMode = 'default';
                    })
                }
              }.width('100%').margin({ top: 10 })
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 14, bottom: 14 })
            .backgroundColor(this.p().cardFill)
            .backdropBlur(Theme.BLUR_CARD)
            .borderRadius(Theme.R_CARD)
            .border({ width: 1, color: this.p().glassStroke })
            .shadow(Theme.glassShadowOf(this.p()))
            .margin({ bottom: 12 })

            // 翻译管理（阅读页长按选文翻译）
            this.sectionCard('翻译')
            Column() {
              Row() {
                Column() {
                  Text('长按选文翻译').fontSize(15).fontColor(this.p().title)
                  Text('阅读页长按选中文字，可复制、翻译').fontSize(12).fontColor(this.p().sub)
                    .margin({ top: 3 })
                }.alignItems(HorizontalAlign.Start).layoutWeight(1)

                Toggle({ type: ToggleType.Switch, isOn: this.translateEnabled })
                  .selectedColor(this.p().accent)
                  .onChange(async (on: boolean) => {
                    this.translateEnabled = on;
                    await Settings.getInstance().setTranslateEnabled(on);
                  })
              }.width('100%')

              Text('目标语言').fontSize(15).fontColor(this.p().title)
                .width('100%').margin({ top: 16, bottom: 10 })
              Row() {
                ForEach(['zh-CN', 'en', 'ja'], (lang: string) => {
                  Text(langLabel(lang))
                    .fontSize(13)
                    .fontColor(this.translateTargetLang === lang ? '#FFFFFF' : this.p().title)
                    .padding({ left: 16, right: 16, top: 8, bottom: 8 })
                    .backgroundColor(this.translateTargetLang === lang ? this.p().accent : 'rgba(0,0,0,0.001)')
                    .borderRadius(Theme.R_CHIP)
                    .border({ width: 1, color: this.translateTargetLang === lang ?
                    'rgba(0,0,0,0)' : this.p().glassStroke })
                    .margin({ right: 10 })
                    .onClick(async () => {
                      this.translateTargetLang = lang;
                      await Settings.getInstance().setTranslateTargetLang(lang);
                    })
                }, (lang: string): string => lang)
              }.width('100%')

              Text('译文由公共翻译接口提供，长文自动分段翻译；首次使用需联网。')
                .fontSize(11).fontColor(this.p().sub).width('100%').margin({ top: 12 }).lineHeight(16)
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 14, bottom: 14 })
            .backgroundColor(this.p().cardFill)
            .backdropBlur(Theme.BLUR_CARD)
            .borderRadius(Theme.R_CARD)
            .border({ width: 1, color: this.p().glassStroke })
            .shadow(Theme.glassShadowOf(this.p()))
            .margin({ bottom: 12 })

            // 失效书源统计入口
            this.sectionCard('书源')
            Row() {
              Column() {
                Text('失效源记录').fontSize(15).fontColor(this.p().title)
                Text(this.invalidCount > 0 ?
                  `已记录 ${this.invalidCount} 个失效书源，点击查看` :
                  '暂无失效书源记录').fontSize(12)
                  .fontColor(this.invalidCount > 0 ? this.p().danger : this.p().sub)
                  .margin({ top: 3 })
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)

              Text(`${this.invalidCount} 个 ›`)
                .fontSize(13)
                .fontColor(this.invalidCount > 0 ? this.p().danger : this.p().accent)
                .onClick(() => {
                  this.invalidSheetVisible = true;
                })
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 14, bottom: 14 })
            .backgroundColor(this.p().cardFill)
            .backdropBlur(Theme.BLUR_CARD)
            .borderRadius(Theme.R_CARD)
            .border({ width: 1, color: this.p().glassStroke })
            .shadow(Theme.glassShadowOf(this.p()))
            .margin({ bottom: 12 })
            .onClick(() => {
              this.invalidSheetVisible = true;
            })

            // 使用说明：各功能简要用法弹窗（与「关于」同款半模态）
            this.sectionCard('帮助')
            Row() {
              Text('💡')
                .fontSize(30)
                .margin({ right: 14 })
              Column() {
                Text('使用说明').fontSize(16).fontWeight(FontWeight.Medium)
                  .fontColor(this.p().title)
                Text('阅读操作 · 书源管理 · 本地书籍 · 外观设置').fontSize(12)
                  .fontColor(this.p().sub).margin({ top: 4 })
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)

              Text('查看 ›').fontSize(13).fontColor(this.p().accent)
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 14, bottom: 14 })
            .backgroundColor(this.p().cardFill)
            .backdropBlur(Theme.BLUR_CARD)
            .borderRadius(Theme.R_CARD)
            .border({ width: 1, color: this.p().glassStroke })
            .shadow(Theme.glassShadowOf(this.p()))
            .margin({ bottom: 12 })
            .onClick(() => {
              this.helpSheetVisible = true;
            })

            // 关于：收起为一行入口，点击弹出详情弹窗（书籍管理已移除，书架页长按即可删除）
            this.sectionCard('关于')
            Row() {
              Text('📖')
                .fontSize(30)
                .margin({ right: 14 })
              Column() {
                Text('自由阅读').fontSize(16).fontWeight(FontWeight.Medium)
                  .fontColor(this.p().title)
                Text(`版本 ${this.version} · 共 ${this.books.length} 本书`).fontSize(12)
                  .fontColor(this.p().sub).margin({ top: 4 })
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)

              Text('详情 ›').fontSize(13).fontColor(this.p().accent)
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 14, bottom: 14 })
            .backgroundColor(this.p().cardFill)
            .backdropBlur(Theme.BLUR_CARD)
            .borderRadius(Theme.R_CARD)
            .border({ width: 1, color: this.p().glassStroke })
            .shadow(Theme.glassShadowOf(this.p()))
            .margin({ bottom: 24 })
            .onClick(() => {
              this.aboutSheetVisible = true;
            })
          }
          .width('94%')
          .padding({ bottom: 90 })
        }
        .layoutWeight(1)
        .scrollBar(BarState.Auto)
        .align(Alignment.Top)
        // v2.1.10 修复：失效源半模态挂在内层 Scroll 上——同一组件挂两个 bindSheet 时
        // 后者会覆盖前者，导致「关于」弹窗失效
        .bindSheet($$this.invalidSheetVisible, this.invalidSheet(), {
          height: 460,
          preferType: SheetType.BOTTOM,
          backgroundColor: this.p().sheetBg,
          title: { title: '失效源记录' }
        })
      }
      .width('100%').height('100%')
      // 「使用说明」半模态挂中层 Column：三个 bindSheet 需挂三个不同组件
      // （同组件挂多个 bindSheet 后者覆盖前者，见 v2.1.10 关于弹窗失效修复）
      .bindSheet($$this.helpSheetVisible, this.helpSheet(), {
        height: 560,
        preferType: SheetType.BOTTOM,
        backgroundColor: this.p().sheetBg,
        title: { title: '使用说明' }
      })

      // 底部 Dock 常驻，当前页（我的）带示意灯
      TabDockBar({ nightMode: this.nightMode, curUrl: 'pages/MyPage' })
    }
    .width('100%').height('100%')
    .bindSheet($$this.aboutSheetVisible, this.aboutSheet(), {
      height: 520,
      preferType: SheetType.BOTTOM,
      backgroundColor: this.p().sheetBg,
      title: { title: '关于自由阅读' }
    })
    .gesture(
      // 左右滑动切换 Dock 页（循环：左滑从「我的」绕回书架）
      PanGesture({ direction: PanDirection.Horizontal, distance: 16 })
        .onActionEnd((event: GestureEvent) => {
          if (event.offsetX >= 48) {
            swipeToPrevTab('pages/MyPage');
          } else if (event.offsetX <= -48) {
            swipeToNextTab('pages/MyPage');
          }
        })
    )
  }
}
