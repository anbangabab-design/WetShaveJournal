# WetShaveJournal v1.6.0 · Build 46

## 简体中文

- 日记卡片放大了器材名称，未注明品牌时显示原有的品类剪影。BBS 改为低调的文字，微痛和刺痛保留颜色提示。
- 搜索框旁可按效果、肤感和间隔组合筛选。点标签可单独取消条件，筛选面板里的「重置」会保留搜索词。
- 没有照片时，剃须流程横向展开。可点击「添加照片」或把照片拖到标题、流程区域。装备卡片保留原版剪影和使用历史，增加已记录的香调、皂基荤素和须后类型等信息。
- 工具栏可翻阅筛选结果、复制、生成分享图和编辑。删除移入「更多」，仍需确认。设置移至侧栏底部，外观切换支持点击和拖动。

## English

- Journal cards show larger gear names and the original category silhouettes for unbranded gear. BBS uses a quieter text label, while discomfort stays color-coded.
- Combine result, comfort and interval filters beside search. Remove individual filters or reset them in the popover without losing your search text.
- Entries without photos give the full width to the shave process. Add photos from the header or drop them on the header or process area. Gear cards keep the original silhouettes and usage history, with recorded details such as scent family, soap formula and aftershave type.
- Browse filtered entries, copy, share and edit from the toolbar. Delete is under More and still requires confirmation. Settings is at the foot of the sidebar. Click or drag to switch appearance.

# WetShaveJournal v1.5.3.4 · Build 45

## 简体中文

- 日记和器材库卡片的标题不再重复列出刷柄、结径和刷型。型号已有 2-Band 或 3-Band 时，卡片省去相应的段数标签。完整型号已包含品牌时，省去重复的品牌行。
- 器材库优先显示能区分同款的规格。缩小到不显示标签时，标题仍保留同款之间的区别。器材原名、日记和使用次数保持不变。

## English

- Journal and library cards keep handle, knot size and shape out of the title when shown separately. Brushes named 2-Band or 3-Band no longer repeat the grade in a badge. Cards omit the brand line when the model already begins with the brand name.
- The library prioritizes specs that distinguish variants. Compact cards retain those details in the title. Saved names, journal entries and usage counts are unchanged.

# WetShaveJournal v1.5.3.3 · Build 44

## 简体中文

- 启动、更新后重启和切换服务时，应用不再自动访问钥匙串。已保存的 API Key 留在本机，日记照常使用。
- 重启后如需使用 AI，可在「外观与设置 → AI 识别接口」点「从钥匙串读取…」。macOS 可能要求授权。也可手动输入，仅用于本次运行。密钥按服务地址隔离，不随日记同步。
- 「测试并保存」只在连接成功且配置未变时保存。退出或更新前会提醒处理尚未保存的输入。放弃输入会保留已保存的密钥，删除密钥需要确认。

## English

- Launching, restarting after an update and switching servers no longer access Keychain automatically. Saved API keys stay on this Mac.
- To use AI after restarting, choose Load from Keychain in Settings under AI Recognition API. macOS may ask for authorization. You can also enter a key for just this session. Keys stay separate for each server and out of journal sync.
- Test & Save only saves after a successful test with unchanged settings. The app checks for unsaved entries before quitting or updating. Discarding an edit keeps the saved key. Deletion requires confirmation.

# WetShaveJournal v1.5.3.2 · Build 42

## 简体中文

- 剃须皂和须后只选一个主香调。理发店、月桂朗姆和古龙移到可选的「湿剃风格」。两项可以组合筛选，菜单按当前筛选条件显示件数。
- 皮革调和烟草调分开，东方调改称琥珀调。「无香」和「未分类」分开显示，已有的具体香调和手动留空均保留。
- 剃须皂按动物油脂区分荤素。羊毛脂、鹅油和动物脂皂化物计入荤皂。仅含蜂蜡、蜂蜜、乳类或蚕丝不会判荤。
- 编辑成分时，尚未设置的荤素选项会随成分预选，仍可手动修改。资料库与 AI 采用相同判断标准。仅凭部分成分推测的素皂需单独核对。

## English

- Soaps and aftershaves have one primary scent and an optional shaving style. Combine both filters to narrow the library, with live counts for each choice.
- Leather and tobacco have separate families. Amber replaces Oriental. Unscented and unclassified are distinct. Existing notes and manual clears are preserved.
- Soap classification now depends on animal fats, including lanolin, goose fat and saponified fats. Beeswax, honey, milk and silk alone do not count.
- Editing ingredients suggests a formula when one has not been set. Manual choices and cleared values are preserved. Catalog and AI lookups use the same rule. Estimates from partial ingredient lists require review.

# WetShaveJournal v1.5.3.1 · Build 41

## 简体中文

- 须后类型和是否含酒精可以分开记录。器材卡片会显示须前质地和须后类型，香型选项也更齐全。
- 「补全缺失属性」能识别更多品牌别名和外文品名。商品页缺少香调时，可参考已关联的同名剃须皂与 ShaveIndex 同品牌香型页。已知皂基的通用配方会单独标记，供核对包装。
- 新增「先查资料库，缺项再用 AI，核对后保存」。纯资料库查询仍然免费。启用 AI 可能消耗额度，保存时会再次检查已填内容和手动留空的字段。
- 改进同名不同版本的核对。遇到须后水和乳、不同皂基或错误的同名皂关联时，限制跨版本补全。

## English

- Record aftershave type separately from alcohol content. Gear cards now show pre-shave texture and aftershave type. More scent families are available.
- Catalog lookup recognizes more brand aliases and localized names. Missing scent details can come from a matching linked soap or a maker-specific ShaveIndex scent page. Shared base references are flagged for review.
- Choose **Search catalogs, then AI for gaps and review** to use AI only for remaining gaps. Catalog-only searches are still free. AI calls may use credits. Saving rechecks existing values and intentionally cleared fields.
- Version checks reduce mismatches across splashes and balms, soap formulas and incorrect soap links.

# WetShaveJournal v1.5.3 · Build 40

## 简体中文

- 在器材库选择剃须皂、须前或须后，打开「补全缺失属性」→「查询资料库，核对后保存」。可以查询单件器材，也可以在后台查询整个分类。
- 新增 [Wet Shaving Database](https://wetshavingdatabase.com/) 和 [ShaveIndex](https://shaveindex.com/) 查询。App 在本机匹配产品目录，再读取对应的公开产品页。查询资料库无需 AI 密钥，也不会消耗 AI 额度。原有的 AI 联网补全仍可单独选择。
- 补全报告会列出来源，将两个资料库一致的建议放在一起。只有勾选并保存的空白项才会写入。已有记录和手动清空的字段都会保留。
- 须前产品的品名明确写出油、霜、凝胶或皂时，即使没有匹配的资料库条目，也能根据品名建议质地。

适用于搭载 Apple 芯片的 Mac，需 macOS 26 或更高版本。

## English

- In the gear library, select Soaps, Pre-Shave or Aftershave, then choose **Fill Missing Attributes → Search catalogs and review**. Look up one item or run a category search in the background.
- The app matches products locally against Wet Shaving Database and ShaveIndex catalogs, then loads the matching public pages. Catalog searches use no AI key or credits. AI web search remains available separately.
- The report links to sources and groups suggestions that both catalogs agree on. Only selected empty fields are saved. Existing values and fields you cleared are preserved.
- If a pre-shave product name explicitly identifies an oil, cream, gel or soap, the app can suggest its texture even without a catalog match.

Requires macOS 26 or later on Apple silicon.
