## English

- **Photo Library & Cloud Sync**: Attach multiple photos to SOTD entries and gear items with content-addressed 2048px JPEG storage (EXIF/GPS stripped), thumbnail caching, coordinated atomic writes, bidirectional cloud photo sync, and pending-sync retry placeholders.
- **Native Lightbox & Gear Hero Photo Cards**: Inspect SOTD and gear photos in a native Lightbox (Fit / 1:1 Actual Size, zoom, drag-to-pan, keyboard navigation). Gear items with a cover photo now render as 1:1 real-photo hero cards with a restrained corner brand badge, and photo ownership stays intact across rename, merge, split, and undo.
- **PhotoInbox Batch Matching Workbench**: Drop photos or scan local `PhotoInbox/` to batch-assign gear photos with local Apple Vision OCR pre-filtering, 2×3 numbered contact-sheet AI recognition (with strict response validation, server `Retry-After` backoff, timeout batch splitting, pause/resume, and on-demand single-photo re-check), keyboard-driven matching, and hash-verified safe archiving to `PhotoInbox/已处理/`.
- **Soap Base, Scent Notes & Wishlist Status**: Record optional soap bases and scent notes for soaps and aftershaves, track desired gear with the new `Wishlist` status (excluded from stats and draws, with one-click conversion to Active / In Stock), and enjoy on-demand single-photo AI recognition in the SOTD editor.
- **Magazine SOTD Share Card & 4-Format Copy Menu**: Export 2× magazine-style SOTD share cards (`Light Paper` / `Dark Film`, `Auto Fit` / `3:4 Vertical 1080×1440 px` with automatic overflow degradation and privacy note hiding). Copy SOTD text in 4 formats (`SOTD`, `Xiaohongshu`, `DFS BBCode`, `Reddit Markdown`) with proper escaping and personal notes omitted by default.
- **Today's Setup Scent/Brand Matching & AI Audit Fix**: Optionally prioritize matching line/scent or brand aftershaves when rolling setups (respecting locks and excluding wishlist items), plus improved AI Health Check detail reporting and session persistence for skipped/uncertain items.

## 简体中文

- **照片库与云盘双端同步**：支持为 SOTD 日记与器材挂载多张实拍照片，自动生成去 EXIF/GPS 的 2048px 优化副本并按内容哈希存储与缓存；通过统一写入协调器保障并发安全，纳入云盘双向同步并在缺图时提供「照片待同步」提示与重试。
- **原生全屏 Lightbox 灯箱与器材实拍卡片**：日记详情、编辑器与器材详情共用原生灯箱（支持适合窗口 / 原像素 1:1 切换、⌘+/⌘- 缩放、放大拖拽平移与方向键切图）；有主实拍图的器材卡片升级为 1:1 实拍主视觉搭配角落克制品牌标识，器材改名、合并、拆分与撤销后照片归属不乱。
- **PhotoInbox 批量配图工作台（连连看）**：支持扫描本机 `PhotoInbox/` 或直接拖入多图，结合 Apple Vision 本地 OCR 初筛、2×3 编号联系表 AI 识别（含重复格号/越界 ID 严格校验、限流退避、超时拆小、暂停/重启续跑与单图复判）及快捷键人工复核，绑定后仅对收件箱原件做哈希复核、防覆盖同名保留与跨卷安全归档。
- **皂基、香调与心愿单状态**：为剃须皂与须后补充可选「皂基」「香调」字段，新增「心愿单」器材状态（默认排除出统计与抽签，支持一键转为在用/有库存）；SOTD 编辑器支持多图挂图并从任选附件按需手动触发单图 AI 识别。
- **杂志风 SOTD 分享图与 4 格式文案导出**：新增一套自适应杂志风分享图模板（浅色纸感 / 暗色胶片、自动适配 / 小红书 3:4 固定 `1080×1440 px` 2× 导出与顺序防溢出降级、默认隐藏自由备注）；详情页顶栏整合 4 种文案格式（SOTD / 小红书 / DFS BBCode / Reddit Markdown），自动转义并统一默认省略个人备注。
- **今日配装同香匹配与 AI 体检修复**：随机抽签新增「优先匹配同牌/同香须后」开关（同款/明确同香 > 同品牌 > 常规随机，严格排除心愿单并尊重锁定状态）；修复 AI 体检在仅余跳过或待定项时的会话留存与明细展示。
