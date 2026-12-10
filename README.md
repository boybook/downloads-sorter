<p align="center">
  <img src="docs/icon.png" width="128" alt="下载整理图标">
</p>

<h1 align="center">下载整理 · Downloads Sorter</h1>

<p align="center">
  一个原生 macOS 应用：按你自己定义的规则，把“下载”文件夹里的文件归档到分类目录。<br>
  只移动，不删除；每一次操作都有记录，并且可以撤销。
</p>

<p align="center">
  <img alt="macOS 26+" src="https://img.shields.io/badge/macOS-26%2B-black">
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6-orange">
  <img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-blue">
</p>

---

“下载”文件夹总是越堆越乱，但哪些该删、哪些该留，只有你自己知道。下载整理只负责把文件按类型分好，放进 `~/Documents/下载归档/` 下对应的分类文件夹，比如图片、安装包、票据、文档。之后你再逐个文件夹决定删除或留档。

## 功能

- **可自定义的规则**：每条规则都可以设置名称、图标、颜色、文件后缀和目标目录，并且可以增删、启用或停用、复制、拖动排序。
  - 后缀支持多段写法，比如 `tar.gz`。
  - 可以附加条件：文件名包含或不包含、文件名正则、文件大小、下载来源网址（读取 macOS 记录的“来源”信息）。多个条件可以选择“全部满足”或“任一满足”。
- **按顺序匹配**：规则从上到下匹配，第一条命中的生效。既没有后缀也没有条件的规则会匹配所有文件，适合放在最后兜底。
- **整理前预览**：执行前先列出会移动哪些文件、移到哪里，以及哪些被跳过、为什么跳过。子文件夹、应用程序包和替身也会列出来，但从不移动。
- **一键创建目标目录**：一次建好所有缺失的目标目录。默认整理时不会自动建目录，这样路径写错时不会到处新建文件夹。
- **Finder 文件夹图标**：新建的目标文件夹会自动带上规则的图标和颜色，外观仍然是普通文件夹，可以随时还原。
- **定时整理**：开关在侧栏底部和菜单栏图标里，间隔可选 5 分钟到 1 天。关闭窗口后应用会从 Dock 中隐藏，继续在菜单栏运行；从菜单栏重新打开窗口时 Dock 图标会恢复。也可以设为登录时启动。
- **操作日志**：移动、失败、创建目录、撤销、每次整理的汇总都有记录。
  - 可以筛选和搜索；双击一条记录会在 Finder 中显示对应文件。
  - 可以撤销单条或批量撤销移动，把文件放回原处。
  - 日志存为 JSON Lines 格式，超过 5 MB 时自动归档。

## 安全设计

- **从不删除任何文件**，只做移动。
- 只处理源目录第一层的普通文件；子文件夹、隐藏文件、应用程序包和替身都不会被移动。
- 跳过下载中的临时文件，包括 Chrome、Edge、Firefox、Safari、迅雷、aria2、qBittorrent 等的未完成文件；也跳过最近几分钟内修改过的文件（默认 5 分钟，可调）。
- 目标位置已有同名文件时自动编号，比如 `报告 (1).pdf`，绝不覆盖。
- 撤销时，如果原位置已经有同名文件，同样不会覆盖。

## 默认规则

默认规则的目标目录都在 `~/Documents/下载归档/<规则名>`。

| 顺序 | 规则 | 匹配方式 |
|---|---|---|
| 1 | 截图与录屏 | 文件名以 截屏 / 截图 / 屏幕快照 / 录屏 / Screenshot / Screen Shot / Screen Recording / CleanShot / Snipaste / 微信截图 / QQ截图 开头的图片和视频 |
| 2 | 票据 | 文件名含 发票 / 收据 / 账单 / 对账单 / 报销 / 行程单 / invoice / receipt 的 PDF、OFD、XML 和图片，覆盖电子发票的 OFD 和 XML 格式 |
| 3 | 安装包 | dmg、pkg、xip、iso、exe、msi、apk、ipa、deb、rpm、AppImage 等 |
| 4 | 压缩包 | zip、rar、7z、tar.gz / tar.xz / tar.zst、gz、xz、zst 等 |
| 5 | 图片 | 常见格式，以及 avif、jxl、heic 和各品牌相机的 RAW |
| 6 | 影音 | 视频，字幕（srt / ass / vtt），音频 |
| 7 | 文档 | 文字文档、表格、演示文稿（Office / iWork / WPS），以及电子书 |
| 8 | 设计素材 | 设计稿（psd、sketch、fig、Affinity 等）、3D 模型、字体 |
| 9 | 代码 | 主流编程语言和脚本，json、yaml、xml、html 等 |
| 10 | 其他 | 兜底，匹配所有剩余文件 |

可以在规则页右上角“添加规则”旁的下拉菜单里选择“恢复默认规则”，随时恢复。

## 安装与构建

需要 macOS 26 或更新版本，以及 Xcode 26 或更新版本（构建图标要用到其中的 `actool`）。

```sh
git clone https://github.com/boybook/downloads-sorter.git
cd downloads-sorter

swift test                      # 运行核心逻辑的单元测试
scripts/build-app.sh            # 生成 build/Downloads Sorter.app
scripts/build-app.sh --install  # 同时复制到 ~/Applications
```

应用使用临时签名（ad-hoc），适合在本机自行构建使用。

第一次整理时，系统会请求访问“下载”和“文稿”文件夹的权限。

## 数据位置

| 内容 | 位置 |
|---|---|
| 配置 | `~/Library/Application Support/DownloadsSorter/config.json` |
| 操作日志 | `~/Library/Application Support/DownloadsSorter/logs/operations.jsonl` |
| 默认归档目录 | `~/Documents/下载归档/` |

配置文件损坏时，应用会先把它备份为 `config.broken-<时间戳>.json`，再加载默认配置。

## 开发

```
Sources/
  SorterCore/        模型、规则匹配、整理引擎、日志与配置存储（不依赖 UI，单元测试覆盖）
  DownloadsSorter/   SwiftUI 界面：主窗口（规则 / 日志 / 设置）、菜单栏、Finder 文件夹图标
Resources/
  AppIcon.icon/      Icon Composer 格式的分层图标（Liquid Glass），构建时由 actool 编译
scripts/
  build-app.sh       构建并打包 .app
Tests/
  SorterCoreTests/   单元测试
```

### 调试用的环境变量

调试时建议始终设置 `DOWNLOADS_SORTER_DATA_DIR`，并把配置里的源目录指向一个测试文件夹，这样不会碰到真实的“下载”文件夹和配置。

```sh
scripts/build-app.sh --debug
DOWNLOADS_SORTER_DATA_DIR=/tmp/ds-test/data \
DOWNLOADS_SORTER_OPEN=rules \
  "build/Downloads Sorter (Debug).app/Contents/MacOS/DownloadsSorter"
```

| 变量 | 作用 |
|---|---|
| `DOWNLOADS_SORTER_DATA_DIR` | 用另一个目录存放配置和日志；设置后启动时会自动激活窗口 |
| `DOWNLOADS_SORTER_ARCHIVE_DIR` | “恢复默认规则”时使用的归档目录，默认是 `~/Documents/下载归档` |
| `DOWNLOADS_SORTER_OPEN` | 启动时直接进入某个状态，见下表 |
| `DOWNLOADS_SORTER_SEQUENCE` | 逗号分隔的页面列表，比如 `logs,settings,logs`。启动后每 2 秒切换一次页面，用于复现切换页面时的布局问题 |

`DOWNLOADS_SORTER_OPEN` 的可选值：

| 值 | 启动后 |
|---|---|
| `rules` / `logs` / `settings` | 打开对应页面 |
| `edit` | 选中第一条规则 |
| `edit-delayed` | 2 秒后选中第一条规则 |
| `settings-delayed` | 2 秒后切到设置页 |
| `log` | 打开日志页，并选中最近一条移动记录 |
| `preview` | 打开整理预览 |
| `create-dirs` | 执行一次“创建目录” |
| `close-window` | 2 秒后关闭主窗口，用于检查是否从 Dock 隐藏 |

## 许可证

[MIT](LICENSE) © 2026 boybook
