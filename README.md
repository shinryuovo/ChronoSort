# 归序 · ChronoSort（`icloud-photos-sort-fix`）

[English README](README.en.md) · [macOS 客户端下载（Releases）](https://github.com/shinryuovo/ChronoSort/releases) · [更新日志](CHANGELOG.md)

解决换机或批量导入照片后，**iPhone 系统图库「添加日期」以及微信、抖音等第三方 App 默认「最近项目」选图按导入日期混排、旧图扎堆错乱**的问题。

提供两种使用方式（功能完全一致，均零第三方依赖、完全本地运行）：
- **方式一：macOS 原生图形客户端「归序（ChronoSort）」**（推荐）— 纯 SwiftUI 原生界面、5 步流程与左下角独立存档恢复，可在 [Releases](https://github.com/shinryuovo/ChronoSort/releases) 下载 `.dmg` / `.zip`，或进入 [`macos-app/`](macos-app/README.md) 本地编译。
- **方式二：Python 命令行工具（CLI）**— 适合习惯终端排查与脚本审计的进阶用户（见下方命令行说明）。

> **说明**：因为依赖 macOS 原生 Photos 数据库与 PhotoKit 框架，仅支持 **macOS + iPhone（开启 iCloud 照片）**，不支持 Windows。

- **不靠自建相簿**：真正修复系统图库默认 `addedDate`，微信/抖音默认选图页自动生效
- **不删照片、不重导、不清微信**：保留原拍摄时间、EXIF 元数据、相簿归属与原收藏状态
- **不直接改写 iCloud 同步缓存库**：通过 Apple 官方 PhotoKit 触发合规同步任务

---

> [!CAUTION]
> **高风险免责声明（动手前必读）**
>
> 1. 本工具的 Step 1 会直接修改 macOS 图库数据库 `Photos.sqlite` 中的 `ZASSET.ZADDEDDATE`。**这属于非苹果官方支持的操作**，存在数据库一致性风险、同步冲突或被云端覆盖的风险，**风险需由使用者自行承担**。
> 2. **动手前必须做好完整离线备份**（例如通过时间机器或外接硬盘备份整个 `Photos Library.photoslibrary` 及照片原件）。单独备份 `.sqlite` 文件**不是**照片备份，也不能直接覆盖回滚云端。
> 3. 严禁直接修改 `store.cloudphotodb`；严禁在「照片」App 运行时写入 `Photos.sqlite`；严禁跳过单张探针测试直接全量运行。
> 4. 苹果内部表结构与 `CPLAssetChange` 二进制 plist 字段可能随 macOS / iOS 版本变化，任何环境都请先用 **1 张测试照片** 完整走通并确认手机同步成功。

---

## 为什么常规方法不行？核心原理是什么？

1. **为什么会乱序**：iOS 照片同时有 `creationDate`（拍摄日期）与 `addedDate`（添加日期）。系统图库「添加日期」以及微信、抖音默认「最近项目」选图看的是 `addedDate`。批量导入老照片时，大量早年旧图会被赋予导入当天的 `addedDate`。
2. **为什么只改 Mac 数据库不生效**：在 Mac 上把 `Photos.sqlite` 的 `ZASSET.ZADDEDDATE` 对齐成 `ZDATECREATED` 后，Mac 本地立刻变整齐，但**直接写 SQL 不会自动触发 `cloudphotod` 生成 iCloud 上传任务**，iPhone 端不会收到任何更新。
3. **本工具的核心突破**：
   - **Step 1 (`align`)**：退出「照片」App，在 Mac 端用 SQLite 事务将 `ZASSET.ZADDEDDATE` 对齐为 `ZDATECREATED`（不改原拍摄时间），并在 `.state/baseline.json` 中记录修改前基线与原收藏状态。
   - **Step 2 (`sync`)**：打开「照片」App，通过官方 PhotoKit（JXA `PHAssetChangeRequest`）**分小批临时切换一次「收藏（favorite）」状态**。这会让系统合法生成 `CPLAssetChange` 上传记录，顺带把改好的 `addedDate` 一并推上 iCloud；脚本通过**只读**模式观察本地 `store.cloudphotodb` 中 `confirmed=1` 的 `cloudCache` 确认新时间已同步后，立刻逐批还原每张照片原本的收藏状态。

---

## 前置条件

- 一台 **macOS** 电脑，登录与 iPhone 相同的 Apple 账户，且已开启 **iCloud 照片**
- Python 3.9+（macOS 自带 `python3`，**零第三方依赖**）
- 终端权限：
  - **完全磁盘访问权限**（用于读取 `~/Pictures/Photos Library.photoslibrary`）
  - **照片访问权限**（用于 `osascript` 调用 PhotoKit 切换并还原收藏）
- 完整离线备份（时间机器 / 外接硬盘）

---

## 使用步骤（强烈建议严格按顺序执行）

所有写操作默认处于安全只读 / 探针模式，本地状态文件保存在 `.state/`（已加入 `.gitignore`，权限 `0600`，切勿上传）。

### 0. 只读体检（安全，不修改任何数据）

```bash
# 查看 Mac 本地库、本地 iCloud 缓存与 4 个同步队列状态
python3 scripts/icloud_photos_sort.py inspect

# 通过 PhotoKit 检查 Mac 默认图库相邻拍摄时间倒序数量
python3 scripts/icloud_photos_sort.py order
```

### 1. 预览待对齐项（默认 dry-run，不写库）

```bash
python3 scripts/icloud_photos_sort.py align
```

记录一条明显错位的跨年旧图 UUID 作为**单张探针**（例如某张早年拍摄但 `added` 是近期导入日的照片）。

### 2. 先用「1 张探针照片」跑通全流程

1. 彻底退出 Mac 上的「照片」App（`Command + Q`）。
2. 仅对齐这 1 张探针照片：

```bash
python3 scripts/icloud_photos_sort.py align \
  --uuid <你的探针UUID> \
  --apply \
  --backup-confirmed \
  --i-understand-risks
```

3. 重新打开 Mac「照片」App，等几秒钟后，用 PhotoKit 仅触发这 1 张探针同步并自动还原收藏：

```bash
# 先 dry-run 确认命中该探针
python3 scripts/icloud_photos_sort.py sync --uuid <你的探针UUID> --limit 1 --dry-run

# 正式触发 1 张探针同步
python3 scripts/icloud_photos_sort.py sync --uuid <你的探针UUID> --limit 1
```

4. 只读复查状态：

```bash
python3 scripts/icloud_photos_sort.py inspect
```

5. **在 iPhone 上验证这张探针已生效**（见下方「iPhone 端避坑与四端验收」），确认完全正常后再进入批量阶段。

### 3. 小批灰度 → 全量分批

1. 彻底退出 Mac「照片」App，对齐其余全部项目：

```bash
python3 scripts/icloud_photos_sort.py align \
  --all \
  --apply \
  --backup-confirmed \
  --i-understand-risks
```

2. 打开 Mac「照片」App，先跑 **20 张小批** 观察同步速率与稳定性：

```bash
python3 scripts/icloud_photos_sort.py sync --limit 20 --batch-size 20
```

3. 确认正常且 `inspect` 中 `queues` 归零后，分批处理全部剩余项目（`--limit 0` 表示不设上限，仍按每批 20 张逐批切换、等待缓存确认并还原收藏）：

```bash
python3 scripts/icloud_photos_sort.py sync --limit 0 --batch-size 20
```

> 若中途中断（Ctrl+C 或超限），再次运行 `sync` 时脚本会**优先根据 `.state/pending.json` 自动恢复未还原的原收藏状态**，再继续处理剩余批次。

---

## iPhone 端关键避坑与四端验收清单

> [!IMPORTANT]
> **实测最大避坑：iPhone 刚显示「刚刚已同步」时可能还是旧顺序！**
>
> 手机刚开启/恢复 iCloud 同步并显示「刚刚已同步」的前几分钟里，系统「照片」App 界面可能仍停留在旧缓存视图。**请不要重跑 Mac 脚本、不要反复开关 iCloud！**
> 耐心等待几分钟后，将 iPhone 上的**「照片」App 从多任务后台彻底上滑关闭再重新打开**，新顺序就会立刻刷新生效。

请按以下 4 项分别验证，不要仅凭 Mac 缓存更新或总照片数断言成功：

1. **Mac 端**：运行 `inspect`，确认本地对齐数与缓存匹配数一致、原拍摄时间零变动、原收藏数逐项还原、4 个队列（`pushRepository` / `pullQueue` / `recordComputeStatePushQueue` / `quarantinedRecords`）均为 `0`，`Photos.sqlite quick_check` 为 `ok`。
2. **iPhone 系统图库**：在「图库」展开排序菜单，**同屏确认勾选「添加日期 + 所有项目」**（仅看「拍摄日期」不能验证添加时间已更新），翻到原错乱导入日，对照「添加日期」与「拍摄日期」前后邻项是否一致；同时检查探针旧图已回到原拍摄日期。
3. **微信默认选图页**：自行打开默认「最近项目」（不切自建相簿、无需清理微信），核对原错乱区间是否按真实拍摄先后排列。
4. **抖音默认选图页**：自行打开默认「最近项目 → 全部」，核对顺序与系统图库「拍摄日期」、微信「最近项目」一致。

---

## 项目结构

```text
.
├── macos-app/                  # 「归序 · ChronoSort」原生 macOS SwiftUI 应用工程
├── scripts/
│   └── icloud_photos_sort.py   # CLI 启动入口
├── src/
│   ├── cli.py                  # inspect / order / align / sync 子命令与断点恢复
│   ├── photos_db.py            # Photos.sqlite & store.cloudphotodb（严格只读）封装
│   └── jxa/
│       ├── toggle_favorite.js  # 官方 PhotoKit 批量切换收藏脚本
│       └── check_order.js      # 官方 PhotoKit 智能相簿 209 倒序检测脚本
├── tests/
│   └── test_photos_db.py       # 基于临时模拟数据库的单元测试
├── README.md                   # 中文说明
├── README.en.md                # English README
└── LICENSE                     # MIT License
```

## 运行单元测试

单元测试完全使用临时目录中的模拟数据库，**绝对不会访问你的真实照片图库**：

```bash
python3 -m unittest discover -s tests -v
```

## License

[MIT License](LICENSE)
