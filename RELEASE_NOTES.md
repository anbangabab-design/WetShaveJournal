## English

- **In-place atomic auto-update & automatic relaunch (with Ed25519 verification & rollback).** Verified releases signed with the publisher Ed25519 key now silently stage from the DMG, perform an atomic APFS `RENAME_SWAP` via a bundled helper bound to the current process, and automatically relaunch the new version—automatically rolling back to the previous app if startup health confirmation fails, and gracefully falling back to opening the DMG on unsupported or read-only volumes.
- **Unified Today's Setup (Randomizer + AI Advisor in one page).** Merged Random Draw and AI Setup Advisor into a single workbench sharing selected categories (including Core Four), bidirectional razor↔blade locking with conflict detection, candidate-ID matching, and single-slot manual adjustments.
- **Overhauled 4-row Data Statistics.** Replaced the activity heatmap with a full-width stock-style trend line chart (`3M / 6M / 9M / 1Y / All` across Shave Count, Painless Rate, and BBS Rate), added per-card dropdown selectors for both donut charts and the bar chart (including habit comfort breakdowns with explicit unknown buckets), expanded both TOP 10 leaderboards (all 7 categories + combined brands, most-used gear, dust-gathering active gear, and attributable comfort leaders), and enhanced Razor + Blade Combos (razor filter + one-click Send to Today's Setup) and Blade Longevity (complete-cycle separation, sort options, and painless rate).
- **Redesigned 7-category SOTD silhouettes, improved contrast & larger typography.** Redrew all 7 silhouettes (including the App Logo straight razor and classic flared shaving brush) with cleaner watermark contrast, bumped typography across the entire app, thickened left-pane diary cards with larger brand logos, and added adaptive single-column list↔detail navigation for narrow (`560pt`) windows.

## 简体中文

- **原地原子自动更新与自动重启（含 Ed25519 发布者验签与启动失败自动回滚）。** 通过发布者 Ed25519 签名与 SHA-256 双重校验的新版将静默解包体检，由随包独立更新助手在绑定旧进程退出后通过 APFS `RENAME_SWAP` 一次原子交换并自动拉起新版；若新版启动未通过健康回执确认将自动原子换回旧版并保留已校验安装包，无写权限或不支持交换的卷则自动降级为打开 `.dmg` 窗口。
- **「今日配装」一页融合（随机抽签 + AI 推荐合二为一）。** 取消割裂的双模式切换，共享「参与品类（含核心四件）」与同一组装备槽位；支持剃须刀↔刀片双向锁定与冲突提示、候选 ID 精准匹配、防晚到 AI 覆盖手动修改，以及单抽微调联动。
- **「数据统计」四行全面重构。** 移除晦涩的热力图，第一行升级为股票大盘风全宽纯折线趋势图（支持近 3/6/9 月、近 1 年、全部及频次/无痛率/BBS 率切换）；第二行双环状图与柱状图均配右上角下拉菜单自由切换全部真实维度（含不同习惯下的无痛率对比与显式未知桶）；第三行双 TOP 10 榜扩展全 7 品类+综合品牌榜、使用/持有双口径、最常用单品、吃灰最久与单品舒适度榜；第四行新增搭配按剃须刀筛选 + 一键带入「今日配装」，刀片寿命区分完整轮次并附带无痛率与排序切换。
- **SOTD 7 大品类剪影全面重绘 + 适中对比度 + 全局放大字号。** 重绘 7 套高辨识度经典剪影（剃须刀 1:1 复刻 App Logo 直剃、传统扇形剃须刷、开盖圆皂罐、复古收腰须后水瓶等）并调优深浅色对比度；加厚左侧日记卡片、放大图标与全局字号，同时为 `560pt` 极窄窗补齐单栏列表↔详情自适应导航。
