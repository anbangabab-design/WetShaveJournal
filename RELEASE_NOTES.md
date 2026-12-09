# WetShaveJournal v1.5.1.2（Build 37）

适用于 Apple 芯片 Mac，系统要求 macOS 26 或更新版本。

## 简体中文

- **日记与同步**：按日记持久 ID 合并，保留同一天、同套器材写下的不同日记及其照片；器材移除和精确撤销可随同步传递。遇到损坏或来自未来版本的日记库时停止覆盖。多台设备建议一起升级。
- **备份**：快速备份只包含日记 JSON。完整备份包含日记、器材、库内 JPEG 副本、自定义 Logo 和校验清单，不包含相机原片、API 密钥或设备同步设置。验证后的恢复写入新目录，当前日记库保持不动。
- **AI**：密钥按服务地址隔离，可仅在本次运行使用，或保存到 macOS 钥匙串。旧版未绑定地址的密钥需要重新输入。未开启搜索时，联网补全不发送请求；服务不支持时不转普通聊天。来自网页的补全默认待人工核对，本地关联剃须皂的数据仍可预选。复盘区分未记录和真实的 0%；联网 Logo 下载限体积，预览按需缩小。
- **日记界面**：照片卡保留等宽布局，可铺满或保留完整构图，后者使用柔和的同图底衬；剃须流程与状态标签更易扫描。列表支持上下键和回车；灯箱 1:1 按屏幕实际像素显示。
- **分享图**：复制或保存前等待当前照片及样式准备完成；缺图时可主动选择纯文字。不会误用前一张图。
- **构建**：默认仅打包，不安装或替换已安装的应用。应用内显示 v1.5.1.2；旧版更新器按数字排序，v1.5.2 仍高于 v1.5.1.2。

## English

- **Journal and sync:** Entries merge by persistent ID, so distinct shaves with identical dates and equipment keep their own photos. Gear deletion and precise undo sync. Invalid and newer-format journals are protected from overwrite. Upgrade all devices together.
- **Backup:** Quick backup contains journal JSON only. Full backup includes the journal, gear, library JPEG copies, custom logos and a verification manifest. It excludes camera originals, API keys and sync settings. Restore validates the data and writes to a new folder, leaving the active library intact.
- **AI:** Keys are tied to the service address and can be kept for the current session or saved in macOS Keychain. Re-enter legacy keys that were not bound to an address. Search-only fills skip unconfigured search and no longer fall back to paid plain chat. Online suggestions await review; values from a linked local soap can still be selected automatically. Reviews distinguish missing outcomes from actual 0% results, and online logo downloads and previews have size limits.
- **Journal interface:** Equal-width photo and routine cards, fill and full-composition photo modes, with a soft matching backdrop for the latter. The diary supports Up, Down and Return. The lightbox uses true screen-pixel 1:1.
- **Share cards:** Copy and export wait for the current photo and selected options. If a photo is missing, text-only export is a deliberate choice.
- **Build:** Packaging does not replace an installed app. The in-app version is v1.5.1.2; numeric updater ordering still puts v1.5.2 above v1.5.1.2.
