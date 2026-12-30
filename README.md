# OHReader「自由阅读」

> 当前版本 **v2.4.0** · HarmonyOS 7 / API 26 · ArkTS Stage 模型 · 零第三方依赖 · © 2026 流浪公子

一个基于 **HarmonyOS ArkTS (Stage 模型)** 的免费开源阅读 App，核心思路与数据结构移植自 Android 知名开源项目
[gedoor/legado（阅读3.0）](https://github.com/gedoor/legado)：书源 JSON 机制、书源规则引擎、章节缓存、
页级阅读进度、TXT 本地导入切章等，全部按鸿蒙 API 重新实现。

> ⚖️ 注意：原 Legado 仓库因版权问题已删除代码。本项目**不含任何书源与内容**，仅提供阅读引擎，
> 请仅将书源用于获取你有权阅读的内容，遵守相关法律法规。

## 功能一览

| 模块 | 说明 | 对应 Legado |
|---|---|---|
| 书源管理 | URL / JSON / Base64 分享码导入，启用开关，清空 | `BookSourceActivity` + `ImportBookSourceDialog` |
| 规则引擎 | 搜索/详情/目录/正文四组规则：`class.x@tag.a@href`、`id.x@text`、反序 `-`、`{{key}}`、`sourceRegex`、`replaceRegex` | `AnalyzeRule` / `AnalyzeUrl`（规则语法子集） |
| 多源并发搜索 | 所有启用书源同时搜索，结果按源分组流式返回 | `BookSearch` |
| 书籍详情 | 抓详情+目录，加入书架 | `BookInfo` / `BookChapter` |
| 阅读器 | 分页引擎（逐行装箱）、点按/滑动翻页、**翻页特效模式（无特效 / 覆盖推移 / 淡入）**、字号/行距/5 种背景/夜间模式/段首缩进、目录抽屉、页级进度恢复 | `BookContentView` + `PageEngine` |
| 正文缓存 | 章节正文 SQLite 落库，离线可读 | `chapter_content` 表 |
| 本地 TXT | 文档选择器导入，正则自动切章（第X章/回/节…），UTF-8 | `TxtTocRule` |
| 书架 | 3 列网格、阅读进度显示、长按移除 | `BookshelfFragment` |
| 办公文档 | docx / xlsx / pptx / 旧版 .doc .ppt / PDF / EPUB 入库阅读，Web 三阶渲染 + 原生结构化兜底，目录抽屉、背景色/行距/翻页特效 | — |
| 在线图书馆 | 搜索页新增「图书馆」标签：账号 / 书源 / 搜索 / 下载四模块，内置古腾堡计划（公共领域）与 Open Library 公开书目，EPUB/TXT 直链下载自动导入书架；支持自定义 OPDS / JSON 书源与账号令牌鉴权 | `ZLibrarySource`（结构参考） |
| 液态玻璃 UI | 全部页面统一玻璃材质设计语言，明暗两套调色板，夜间模式全链路（含安全区/系统栏/窗口背景）一致 | — |

## 工程结构

```
HarmonyReader/
├── AppScope/                        # 应用级配置与资源
├── build-profile.json5              # SDK：target 7.0.0(26)，兼容最低 5.0.0(12)
├── entry/src/main/ets/
│   ├── entryability/EntryAbility.ets
│   ├── model/                       # BookSource / Book / BookChapter（对齐 Legado 实体）
│   ├── common/                      # DbHelper(relationalStore) / Settings(preferences)
│   ├── analyze/                     # HtmlNode(HTML解析器) / RuleEngine(书源规则)
│   ├── source/SourceManager.ets     # HTTP抓取 + 书源导入（http模块）
│   ├── book/BookManager.ets         # 入库编排：网络书 / 本地TXT
│   ├── reader/                      # Paginator(分页) / TxtChapterSplit(切章)
│   ├── library/                     # 在线图书馆：LibraryModel / LibraryStore / LibraryService
│   ├── components/                  # Dock栏 / 阅读器设置面板 / 目录面板 / 图书馆标签
│   └── pages/                       # 书架 / 书源 / 搜索 / 详情 / 阅读 / TXT导入
```

## 鸿蒙 7 (API 26) 适配要点

工程默认配置：`targetSdkVersion: "7.0.0(26)"`，`compatibleSdkVersion: "5.0.0(12)"`——可在 HarmonyOS
NEXT(5.0+) 到鸿蒙 7 设备上运行，在鸿蒙 7 上以最新行为编译。用 DevEco Studio 26.0.x（HarmonyOS SDK 7.0）打开即可。

Android → HarmonyOS 的关键替换对照：

| Android/Legado | 鸿蒙实现 |
|---|---|
| Room 数据库 | `@kit.ArkData relationalStore`（RDB） |
| SharedPreferences | `@kit.ArkData preferences` |
| OkHttp + Jsoup | `@kit.NetworkKit http` + 自研容错 HTML 解析器（无三方依赖） |
| RecyclerView/Fragment + Navigation | ArkUI `List/Grid` + `router` 页面路由 |
| TextView 分页测量 (Paint.measureText) | `UIContext.getMeasureUtils().measureText` + `vp2px` 逐行装箱分页 |
| Intent ACTION_VIEW 选文件 | `@kit.CoreFileKit DocumentViewPicker` |
| ViewPager 翻页 | 透明三分区点按 + `PanGesture` 横滑；翻页特效可切换：**无特效（瞬切）/ 覆盖推移 / 淡入**（`animateTo` + 双层页 Text） |
| RecyclerView 目录抽屉 | `Stack` + 半透明遮罩抽屉 |
| 深色模式系统跟随 | 应用内 `Settings.nightMode` + 背景预设 |

## 设计语言：圆角 Dock + 液体玻璃

全部 6 个页面统一使用同一套玻璃材质（`common/Theme.ets` 提供明暗两套调色板）：

- **液体玻璃材质**：半透填充 + `backdropBlur(30~40)` 背景模糊 + 1vp 高光描边 + 大半径柔和投影；页面底层为三色渐变 + 失焦光斑（`Circle().blur(60)`），营造玻璃折射氛围
- **圆角 Dock 栏**：书架底部胶囊 Dock（搜索/书源/导入/夜间）、详情页底部操作 Dock（加书架/开始阅读）、阅读器顶部悬浮 Dock（返回/书名/章节）与底部悬浮 Dock（目录/进度/设置），统一 26vp 胶囊圆角
- **Dock 栏升级（v2.4.0）**：参考 books-public 的悬浮胶囊风格——3 项主导航（书架/搜索/我的），激活项渐变高亮胶囊 + 发光投影 + 缩放，自绘矢量图标，底部液态玻璃底座（`dockBg` 半透明 + 背景模糊 + 高光描边）
- **玻璃卡片**：书架封面卡、搜索分组卡、书源列表行、导入引导卡均为同一玻璃卡片材质，圆角 20vp
- **夜间模式**：全局联动——Dock、卡片、遮罩、正文均切换到深色玻璃调色板（`Theme.dark()`）

### 阅读器翻页特效

设置面板「翻页」分段选择，持久化到 preferences：

| 模式 | 效果 |
|---|---|
| 无特效（默认） | 立即换页，零动画，性能最优 |
| 覆盖 | 新页从侧边推移覆盖旧页，旧页伴随视差淡出 |
| 淡入 | 旧页淡出、新页淡入交叉过渡 |

## 界面展示与安装包

- 界面展示图（书架日间 / 文档阅读菜单 Dock / 我的夜间 / Word 夜览）：见 `screenshots/`（PNG + SVG）
- 最新安装包：`releases/OHReader_v2.4.0_unsigned.hap`（未签名）

## 导入运行

1. DevEco Studio 26.0+ → `File > Open` 选择本目录
2. `File > Sync and Refresh Project`；首次需配置自动签名（`File > Project Structure > Signing Configs`，勾选 Automatically generate signature）
3. 连接手机或模拟器（HarmonyOS 5.0+ / API 12+）→ Run

## 使用

1. 书架底部 Dock「书源」→ 粘贴书源分享链接或 JSON 导入（兼容 Legado 3.0 书源格式的常用子集）
2. 底部 Dock「搜索」输入书名 → 多源并发结果 → 查看详情 → 加入书架 / 开始阅读
3. 底部 Dock「导入」选本地 txt 文件自动切章；「夜间」切换全局深色玻璃
4. 搜索页切换到「图书馆」标签 → 直接搜索公共领域书库并下载 EPUB/TXT 自动加入书架；「账号 / 书源」可添加鉴权令牌与自定义 OPDS / JSON 书源
5. 阅读器：点屏幕左/右 1/3 翻页，点中间呼出玻璃 Dock 设置（翻页特效/字号/行距/背景/夜间/目录）

## 已知限制

- 规则引擎为 Legado 语法子集：不支持 JSONPath、`@js:`、正则段 `:regex`、POST 型 searchUrl、登录/发现页
- 搜索仅 GET；编码按 UTF-8（GBK 站点可能出现乱码，可后续用 `util.TextDecoder('gbk')` 扩展）
- 图片源/音频源未支持（仅文本源，`bookSourceType=0`）

## License

Apache-2.0。参考项目 Legado 同为 Apache-2.0。

© 2026 流浪公子
