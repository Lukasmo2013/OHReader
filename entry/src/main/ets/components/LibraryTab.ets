/**
 * 在线图书馆（书城）标签 —— 参考 Books 的账号 / 搜索 / 下载三层交互，
 * 采用本项目统一液态玻璃设计，接入合法公开书源（古腾堡 / Open Library）与自定义有授权书源。
 * 作为搜索页内的「图书馆」分段标签使用，不改变原有书源搜索 / 本地导入功能。
 */
import { promptAction } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { Theme, UiPalette } from '../common/Theme';
import { LibraryAccount, LibraryBook, LibraryFormat, LibrarySource,
  BUILTIN_SOURCES, LibraryDownloadTask, DL_DOWNLOADING, DL_IMPORTING, DL_DONE, DL_ERROR } from '../library/LibraryModel';
import { LibraryStore } from '../library/LibraryStore';
import { searchLibrary, downloadAndImport, downloadHeaderFor } from '../library/LibraryService';

interface FormatOpt {
  book: LibraryBook;
  fmt: LibraryFormat;
}

@Component
export struct LibraryTab {
  @Prop nightMode: boolean = false;

  @State keyword: string = '';
  @State searching: boolean = false;
  @State books: LibraryBook[] = [];
  @State searched: boolean = false;
  @State page: number = 1;
  @State accounts: LibraryAccount[] = [];
  @State activeId: string = '';
  @State sources: LibrarySource[] = [];
  @State showAccountSheet: boolean = false;
  @State showSourceSheet: boolean = false;
  @State showFormatSheet: boolean = false;
  @State formatBook: LibraryBook | undefined = undefined;
  @State downloads: LibraryDownloadTask[] = [];
  @State newAccName: string = '';
  @State newAccEmail: string = '';
  @State newAccPassword: string = '';
  @State newAccToken: string = '';
  @State newSrcName: string = '';
  @State newSrcUrl: string = '';
  @State newSrcFormat: string = 'json';
  @State newSrcHeader: string = '';

  private p(): UiPalette {
    return Theme.palette(this.nightMode);
  }

  private ctx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  aboutToAppear(): void {
    const store = LibraryStore.getInstance();
    store.getAccounts().then((list: LibraryAccount[]): void => {
      this.accounts = list;
    });
    store.getActiveAccountId().then((id: string): void => {
      this.activeId = id;
    });
    store.getSources().then((list: LibrarySource[]): void => {
      this.sources = list;
    });
  }

  private async doSearch(pg: number): Promise<void> {
    const kw = this.keyword.trim();
    if (!kw || this.searching) {
      return;
    }
    this.searching = true;
    this.page = pg;
    try {
      const res = await searchLibrary(kw, pg, this.sources, this.accounts, this.activeId);
      if (pg === 1) {
        this.books = res;
      } else {
        this.books = [...this.books, ...res];
      }
      this.searched = true;
      if (res.length === 0) {
        promptAction.showToast({ message: '未找到结果，可换关键词或检查网络' });
      }
    } catch (e) {
      promptAction.showToast({ message: '搜索失败，请检查网络' });
    } finally {
      this.searching = false;
    }
  }

  private replaceTask(updated: LibraryDownloadTask): void {
    this.downloads = this.downloads.map((t: LibraryDownloadTask): LibraryDownloadTask =>
      t.id === updated.id ? updated : t);
  }

  private async startDownload(book: LibraryBook, fmt: LibraryFormat): Promise<void> {
    const task = new LibraryDownloadTask();
    task.id = `${Date.now()}_${book.id}`;
    task.bookTitle = book.title;
    task.formatLabel = fmt.label;
    task.url = fmt.url;
    task.state = DL_DOWNLOADING;
    task.percent = 30;
    this.downloads = [task, ...this.downloads];
    const header = downloadHeaderFor(book.sourceName, this.sources, this.accounts, this.activeId);
    try {
      const name = await downloadAndImport(book, fmt, this.ctx(), header);
      const done = new LibraryDownloadTask();
      done.id = task.id;
      done.bookTitle = task.bookTitle;
      done.formatLabel = task.formatLabel;
      done.url = task.url;
      done.state = DL_DONE;
      done.percent = 100;
      done.bookName = name;
      this.replaceTask(done);
      promptAction.showToast({ message: name.startsWith('已保存') ? name : `已加入书架：${name}` });
    } catch (e) {
      const failed = new LibraryDownloadTask();
      failed.id = task.id;
      failed.bookTitle = task.bookTitle;
      failed.formatLabel = task.formatLabel;
      failed.url = task.url;
      failed.state = DL_ERROR;
      failed.error = `${e}`;
      this.replaceTask(failed);
      promptAction.showToast({ message: '下载失败：请检查直链或网络' });
    }
  }

  private async addAccount(): Promise<void> {
    if (!this.newAccName.trim()) {
      promptAction.showToast({ message: '请填写账号名称' });
      return;
    }
    if (!this.newAccEmail.trim()) {
      promptAction.showToast({ message: '请填写账号 / 邮箱' });
      return;
    }
    const acc = new LibraryAccount();
    acc.id = `${Date.now()}`;
    acc.name = this.newAccName.trim();
    acc.email = this.newAccEmail.trim();
    acc.password = this.newAccPassword;
    acc.token = this.newAccToken.trim();
    acc.active = this.accounts.length === 0;
    const list = [...this.accounts, acc];
    this.accounts = list;
    await LibraryStore.getInstance().saveAccounts(list);
    if (acc.active) {
      this.activeId = acc.id;
      await LibraryStore.getInstance().setActiveAccountId(acc.id);
    }
    this.newAccName = '';
    this.newAccEmail = '';
    this.newAccPassword = '';
    this.newAccToken = '';
    this.showAccountSheet = false;
    promptAction.showToast({ message: '账号已保存（仅存本机）' });
  }

  private async removeAccount(id: string): Promise<void> {
    const list = this.accounts.filter((a: LibraryAccount): boolean => a.id !== id);
    this.accounts = list;
    await LibraryStore.getInstance().saveAccounts(list);
    if (this.activeId === id) {
      this.activeId = list.length > 0 ? list[0].id : '';
      await LibraryStore.getInstance().setActiveAccountId(this.activeId);
    }
  }

  private async addSource(): Promise<void> {
    if (!this.newSrcName.trim() || !this.newSrcUrl.trim()) {
      promptAction.showToast({ message: '请填写书源名称与接口地址' });
      return;
    }
    const src = new LibrarySource();
    src.id = `${Date.now()}`;
    src.name = this.newSrcName.trim();
    src.url = this.newSrcUrl.trim();
    src.format = this.newSrcFormat;
    src.header = this.newSrcHeader.trim();
    src.enabled = true;
    const list = [...this.sources, src];
    this.sources = list;
    await LibraryStore.getInstance().saveSources(list);
    this.newSrcName = '';
    this.newSrcUrl = '';
    this.newSrcHeader = '';
    promptAction.showToast({ message: '书源已添加（请确保有权访问）' });
  }

  private async removeSource(id: string): Promise<void> {
    const list = this.sources.filter((s: LibrarySource): boolean => s.id !== id);
    this.sources = list;
    await LibraryStore.getInstance().saveSources(list);
  }

  @Builder
  sectionTitle(text: string) {
    Text(text)
      .fontSize(13).fontWeight(FontWeight.Bold).fontColor(this.p().title)
      .width('100%').margin({ top: 12, bottom: 6 })
  }

  @Builder
  primaryBtn(label: string, disabled: boolean, cb: () => void) {
    Text(label)
      .fontSize(14).fontWeight(FontWeight.Medium).fontColor('#FFFFFF')
      .padding({ left: 22, right: 22, top: 9, bottom: 9 })
      .linearGradient({ angle: 135, colors: [[this.p().accent, 0], [this.p().accentSoft, 1]] })
      .borderRadius(18)
      .opacity(disabled ? 0.5 : 1)
      .shadow({ radius: 10, color: 'rgba(47,107,255,0.30)', offsetY: 3 })
      .onClick(() => {
        if (!disabled) {
          cb();
        }
      })
  }

  @Builder
  field(label: string, value: string, onChange: (v: string) => void, password: boolean = false) {
    Column() {
      Text(label).fontSize(12).fontColor(this.p().sub).margin({ bottom: 4 })
      TextInput({ text: value, placeholder: label })
        .type(password ? InputType.Password : InputType.Normal)
        .fontSize(14).fontColor(this.p().title)
        .height(40).width('100%')
        .backgroundColor(this.p().glassFill)
        .border({ width: 1, color: this.p().glassStroke })
        .borderRadius(Theme.R_CHIP)
        .onChange(onChange)
    }
    .width('100%').alignItems(HorizontalAlign.Start).margin({ bottom: 10 })
  }

  @Builder
  accountSheet() {
    Column() {
      this.sectionTitle('登录账号（仅存本机，用于需要鉴权的自定义书源）')
      if (this.accounts.length > 0) {
        ForEach(this.accounts, (acc: LibraryAccount) => {
          Row() {
            Column() {
              Text(acc.name + (acc.id === this.activeId ? ' · 当前' : ''))
                .fontSize(14).fontColor(this.p().title).fontWeight(FontWeight.Medium)
              if (acc.email) {
                Text(acc.email).fontSize(11).fontColor(this.p().sub).margin({ top: 2 })
              }
            }.layoutWeight(1).alignItems(HorizontalAlign.Start)
            if (acc.id !== this.activeId) {
              Text('启用').fontSize(12).fontColor(this.p().accent)
                .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                .onClick(async () => {
                  this.activeId = acc.id;
                  await LibraryStore.getInstance().setActiveAccountId(acc.id);
                })
            }
            Text('删除').fontSize(12).fontColor(this.p().danger)
              .padding({ left: 8, right: 4, top: 4, bottom: 4 })
              .onClick(() => {
                this.removeAccount(acc.id);
              })
          }
          .width('100%').padding({ top: 8, bottom: 8 })
          .border({ width: { bottom: 1 }, color: this.p().glassStroke })
        }, (acc: LibraryAccount): string => acc.id)
      } else {
        Text('暂无账号；公开书源免登录即可搜索下载')
          .fontSize(12).fontColor(this.p().sub).margin({ bottom: 8 })
      }
      this.sectionTitle('账号登录')
      this.field('账号名称', this.newAccName, (v: string): void => { this.newAccName = v; })
      this.field('邮箱 / 用户名', this.newAccEmail, (v: string): void => { this.newAccEmail = v; })
      this.field('密码', this.newAccPassword, (v: string): void => { this.newAccPassword = v; }, true)
      this.field('令牌 / API Key（可选，优先于密码）', this.newAccToken, (v: string): void => { this.newAccToken = v; }, true)
      this.primaryBtn('登录', !this.newAccName.trim() || !this.newAccEmail.trim(), (): void => {
        this.addAccount();
      })
      Blank()
    }
    .width('100%').height('100%')
    .padding({ left: 20, right: 20, top: 8, bottom: 24 })
    .backgroundColor(this.p().sheetBg)
  }

  @Builder
  sourceSheet() {
    Column() {
      this.sectionTitle('内置公开书源（公共领域 / 公开书目，免登录）')
      ForEach(BUILTIN_SOURCES, (s: LibrarySource) => {
        Row() {
          Text(s.name).fontSize(13).fontColor(this.p().title).layoutWeight(1)
          Text('内置').fontSize(11).fontColor(this.p().ok)
        }.width('100%').padding({ top: 7, bottom: 7 })
        .border({ width: { bottom: 1 }, color: this.p().glassStroke })
      }, (s: LibrarySource): string => s.id)

      this.sectionTitle('自定义书源（仅添加你有权访问的来源）')
      ForEach(this.sources, (s: LibrarySource) => {
        Row() {
          Column() {
            Text(s.name).fontSize(13).fontColor(this.p().title)
            Text(s.url).fontSize(10).fontColor(this.p().sub)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).margin({ top: 2 })
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Text('删除').fontSize(12).fontColor(this.p().danger).onClick(() => this.removeSource(s.id))
        }.width('100%').padding({ top: 7, bottom: 7 })
        .border({ width: { bottom: 1 }, color: this.p().glassStroke })
      }, (s: LibrarySource): string => s.id)

      this.sectionTitle('添加自定义书源（{kw}=关键词, {page}=页码）')
      this.field('书源名称', this.newSrcName, (v: string): void => { this.newSrcName = v; })
      this.field('搜索接口 URL', this.newSrcUrl, (v: string): void => { this.newSrcUrl = v; })
      Row({ space: 8 }) {
        Text('json').fontSize(12).fontColor(this.newSrcFormat === 'json' ? '#FFFFFF' : this.p().sub)
          .padding({ left: 12, right: 12, top: 6, bottom: 6 }).borderRadius(12)
          .backgroundColor(this.newSrcFormat === 'json' ? this.p().accent : this.p().glassFill)
          .onClick(() => { this.newSrcFormat = 'json'; })
        Text('opds').fontSize(12).fontColor(this.newSrcFormat === 'opds' ? '#FFFFFF' : this.p().sub)
          .padding({ left: 12, right: 12, top: 6, bottom: 6 }).borderRadius(12)
          .backgroundColor(this.newSrcFormat === 'opds' ? this.p().accent : this.p().glassFill)
          .onClick(() => { this.newSrcFormat = 'opds'; })
      }.margin({ bottom: 10 })
      this.field('请求头 JSON（可选，鉴权用）', this.newSrcHeader, (v: string): void => { this.newSrcHeader = v; })
      this.primaryBtn('添加书源', !this.newSrcName.trim() || !this.newSrcUrl.trim(), (): void => {
        this.addSource();
      })
      Blank()
    }
    .width('100%').height('100%')
    .padding({ left: 20, right: 20, top: 8, bottom: 24 })
    .backgroundColor(this.p().sheetBg)
  }

  @Builder
  formatSheet() {
    Column() {
      if (this.formatBook) {
        this.sectionTitle(`《${this.formatBook.title}》选择下载格式`)
        Text('已在书架的格式不会重复下载；选择要加入书架的版本')
          .fontSize(12).fontColor(this.p().sub).width('100%').margin({ bottom: 10 })
        ForEach(this.formatBook.formats, (f: LibraryFormat) => {
          Row() {
            Text(f.label).fontSize(14).fontColor(this.p().title).fontWeight(FontWeight.Medium).layoutWeight(1)
            Text('下载').fontSize(13).fontColor('#FFFFFF')
              .padding({ left: 16, right: 16, top: 6, bottom: 6 })
              .linearGradient({ angle: 135, colors: [[this.p().accent, 0], [this.p().accentSoft, 1]] })
              .borderRadius(14)
              .onClick(() => {
                const bk = this.formatBook;
                this.showFormatSheet = false;
                if (bk) {
                  this.startDownload(bk, f);
                }
              })
          }
          .width('100%').padding({ top: 10, bottom: 10 })
          .border({ width: { bottom: 1 }, color: this.p().glassStroke })
        }, (f: LibraryFormat): string => f.label + f.url)
        if (this.formatBook.formats.length === 0) {
          Text('该书源未提供可下载直链')
            .fontSize(13).fontColor(this.p().sub).margin({ top: 12 })
        }
      }
      Blank()
    }
    .width('100%').height('100%')
    .padding({ left: 20, right: 20, top: 8, bottom: 24 })
    .backgroundColor(this.p().sheetBg)
  }

  @Builder
  bookCard(book: LibraryBook) {
    Column() {
      Row({ space: 10 }) {
        // 封面或色块占位
        Stack() {
          if (book.coverUrl) {
            Image(book.coverUrl)
              .width(52).height(72).borderRadius(8).objectFit(ImageFit.Cover)
              .alt('📖')
          } else {
            Column() {
              Text(book.title.substring(0, 2))
                .fontSize(18).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
            }
            .width(52).height(72).borderRadius(8)
            .linearGradient({ angle: 135, colors: [['#3E8BFF', 0], ['#2F6BFF', 1]] })
            .alignItems(HorizontalAlign.Center).justifyContent(FlexAlign.Center)
          }
        }
        Column() {
          Text(book.title).fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.p().title)
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(book.author || '佚名').fontSize(12).fontColor(this.p().sub).margin({ top: 3 })
          Row({ space: 6 }) {
            Text(book.sourceName).fontSize(10).fontColor(this.p().accent)
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .backgroundColor(this.p().dockActive).borderRadius(8)
            ForEach(book.formats.slice(0, 3), (f: LibraryFormat) => {
              Text(f.label).fontSize(10).fontColor(this.p().sub)
                .padding({ left: 5, right: 5, top: 2, bottom: 2 })
                .border({ width: 1, color: this.p().glassStroke }).borderRadius(8)
            }, (f: LibraryFormat): string => f.label)
          }.margin({ top: 6 })
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      Row() {
        Text(book.intro ? book.intro.replace(/<[^>]+>/g, '').trim().substring(0, 80) : '')
          .fontSize(11).fontColor(this.p().sub).maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
      }.width('100%').margin({ top: 6 })
      if (book.formats.length > 0) {
        Row() {
          Text('下载 / 加入书架 →').fontSize(12).fontColor(this.p().accent).fontWeight(FontWeight.Medium)
        }
        .width('100%').margin({ top: 6 })
        .onClick(() => {
          this.formatBook = book;
          this.showFormatSheet = true;
        })
      }
    }
    .width('100%').padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .backgroundColor(this.p().cardFill)
    .borderRadius(Theme.R_CARD)
    .border({ width: 1, color: this.p().glassStroke })
    .margin({ bottom: 10 })
  }

  build() {
    Column() {
      // 顶部搜索框
      Row({ space: 8 }) {
        Search({ value: this.keyword, placeholder: '搜索公共领域 / 在线书城' })
          .layoutWeight(1).height(40)
          .backgroundColor('rgba(0,0,0,0.001)')
          .onChange((v: string): void => { this.keyword = v; })
          .onSubmit((): void => { this.doSearch(1); })
        this.primaryBtn(this.searching ? '搜索中' : '搜索', this.searching || !this.keyword.trim(), (): void => {
          this.doSearch(1);
        })
      }
      .width('94%').padding({ left: 10, right: 10, top: 6, bottom: 6 })
      .margin({ top: 8 })
      .backgroundColor(this.p().glassFillStrong)
      .backdropBlur(Theme.BLUR_DOCK)
      .borderRadius(Theme.R_DOCK)
      .border({ width: 1, color: this.p().glassStroke })
      .shadow(Theme.glassShadowOf(this.p()))
      // 同一组件只能挂一个 bindSheet，否则后者覆盖前者：书源面板挂搜索行
      .bindSheet($$this.showSourceSheet, this.sourceSheet(), {
        height: 560, preferType: SheetType.BOTTOM,
        backgroundColor: this.p().sheetBg, title: { title: '书城书源' }
      })

      // 功能入口：账号 / 书源 / 下载队列
      Row({ space: 8 }) {
        Text(`👤 账号 ${this.accounts.length}`).fontSize(12).fontColor(this.p().title)
          .layoutWeight(1).textAlign(TextAlign.Center)
          .padding({ top: 8, bottom: 8 }).backgroundColor(this.p().glassFill)
          .borderRadius(Theme.R_CHIP).border({ width: 1, color: this.p().glassStroke })
          .onClick(() => { this.showAccountSheet = true; })
        Text(`📚 书源 ${BUILTIN_SOURCES.length + this.sources.length}`).fontSize(12).fontColor(this.p().title)
          .layoutWeight(1).textAlign(TextAlign.Center)
          .padding({ top: 8, bottom: 8 }).backgroundColor(this.p().glassFill)
          .borderRadius(Theme.R_CHIP).border({ width: 1, color: this.p().glassStroke })
          .onClick(() => { this.showSourceSheet = true; })
        Text(`⬇ 下载 ${this.downloads.length}`).fontSize(12).fontColor(this.p().title)
          .layoutWeight(1).textAlign(TextAlign.Center)
          .padding({ top: 8, bottom: 8 }).backgroundColor(this.p().glassFill)
          .borderRadius(Theme.R_CHIP).border({ width: 1, color: this.p().glassStroke })
          .onClick(() => { /* 下载状态在下方实时展示 */ })
      }.width('94%').margin({ top: 10 })
      // 账号登录面板挂功能入口行
      .bindSheet($$this.showAccountSheet, this.accountSheet(), {
        height: 560, preferType: SheetType.BOTTOM,
        backgroundColor: this.p().sheetBg, title: { title: '登录账号' }
      })

      // 下载任务列表（有任务时显示）
      if (this.downloads.length > 0) {
        Column() {
          this.sectionTitle('下载 / 导入进度')
          ForEach(this.downloads.slice(0, 5), (t: LibraryDownloadTask) => {
            Row() {
              Column() {
                Text(t.bookTitle).fontSize(12).fontColor(this.p().title).maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(t.state === DL_DONE ? `已加入书架：${t.bookName}` :
                  (t.state === DL_ERROR ? `失败：${t.error}` : `${t.formatLabel} · 处理中 ${t.percent}%`))
                  .fontSize(10).fontColor(t.state === DL_ERROR ? this.p().danger : this.p().sub)
                  .margin({ top: 2 })
              }.layoutWeight(1).alignItems(HorizontalAlign.Start)
            }.width('100%').padding({ top: 5, bottom: 5 })
            .border({ width: { bottom: 1 }, color: this.p().glassStroke })
          }, (t: LibraryDownloadTask): string => t.id)
        }
        .width('94%').padding({ left: 12, right: 12, top: 6, bottom: 8 })
        .backgroundColor(this.p().glassFill).borderRadius(Theme.R_CARD)
        .margin({ top: 10 })
      }

      // 搜索结果 / 引导
      if (this.searching && this.books.length === 0) {
        Row({ space: 8 }) {
          LoadingProgress().width(20).height(20)
          Text('正在检索在线书城…').fontSize(13).fontColor(this.p().sub)
        }.margin({ top: 24 })
      } else if (this.books.length > 0) {
        List() {
          ForEach(this.books, (book: LibraryBook) => {
            ListItem() { this.bookCard(book) }
          }, (book: LibraryBook): string => book.sourceType + book.id)
          ListItem() {
            Row() {
              Text(this.searching ? '加载中…' : '加载更多')
                .fontSize(13).fontColor(this.p().accent).width('100%').textAlign(TextAlign.Center)
                .padding({ top: 10, bottom: 10 })
                .onClick(() => { this.doSearch(this.page + 1); })
            }
          }
        }
        .width('94%').layoutWeight(1).margin({ top: 8 })
        .scrollBar(BarState.Auto)
      } else {
        Column() {
          Text('🌐').fontSize(38)
          Text('在线图书馆').fontSize(17).fontWeight(FontWeight.Bold)
            .fontColor(this.p().title).margin({ top: 10 })
          Text('内置古腾堡计划（公共领域）与 Open Library 公开书目，可直接搜索并下载 EPUB / TXT 加入书架；也可在「书源」中添加你有合法授权的 OPDS / JSON 书源。')
            .fontSize(12).fontColor(this.p().sub).textAlign(TextAlign.Center)
            .lineHeight(20).margin({ top: 8 })
          Text('本项目不含任何书源与内容，请仅访问你有权阅读的资源。')
            .fontSize(11).fontColor(this.p().sub).textAlign(TextAlign.Center)
            .margin({ top: 14 })
        }
        .width('94%').padding({ top: 32, left: 20, right: 20 })
      }
    }
    .width('100%').height('100%')
    .padding({ bottom: 96 })
    // 格式选择面板挂根容器
    .bindSheet($$this.showFormatSheet, this.formatSheet(), {
      height: 320, preferType: SheetType.BOTTOM,
      backgroundColor: this.p().sheetBg, title: { title: '选择格式' }
    })
  }
}
