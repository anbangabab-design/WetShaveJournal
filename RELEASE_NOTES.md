## English

- **Multi-dimensional Gear Library sorting with Active-First preference.** Added a native Liquid Glass sort dropdown (`Most Used`, `Recently Used`, `Most Neglected`, `Name A–Z`, and `Type / Spec` by razor type, blade type, or brush hair) plus a default `Active First (Sold / Out of Stock Last)` toggle that applies consistently across both single-item grids (with type section headers) and brand-grouped views.
- **Cascading Brand ▸ Model selector for Razor + Blade Combos.** Upgraded the flat razor dropdown in Statistics to a two-level cascading menu featuring `All Razors`, `Recently Used` (top 5 razors with combo records), a 6-way sort submenu (`Most Used`, `Recently Used`, `Name A–Z`, `Razor Type`, `Painless Rate`, `BBS Rate`), brand grouping (single-razor brands remain direct top-level buttons; multi-razor brands fold into `Brand (N)` submenus with model & count), and sold/inactive razors sunk to the bottom with status labels.
- **Searchable Merge Target Popover with smart recommendations.** Replaced the flat merge target picker in the Gear Editor with an auto-focused fuzzy-search popover (`GearMergeTargetPopover`) featuring 5 sort modes, a top `Recommended Targets` block (up to 5 same-brand or name-similar conflict-free candidates), and brand-grouped remaining items with active-first ordering, status pills, and usage counts.
- **Isolated tap targets on SOTD setup cards & automated CI tests.** Separated the card inspection hit area from the usage-history pill button in `GearMiniTile` so rapid clicks on the usage count pill never accidentally open the Gear Editor while preserving full-card hover highlighting; added `swift test` execution to the GitHub Actions release pipeline prior to `.dmg` packaging.

## 简体中文

- **器材库补齐多维排序与「在用优先」默认倾向。** 在器材库顶部工具栏新增原生液态玻璃风格排序下拉菜单，支持按「使用次数 / 最近使用 / 吃灰最久 / 名称 A–Z / 类型与规格（剃须刀刀型、刀片类型、剃须刷毛材）」排序，并提供「在用优先（已出 / 无库存沉底）」快捷开关，在单品网格视图（含按类型分区）与按品牌分组视图中保持一致生效。
- **统计页「刀 + 刀片搭配」升级为「品牌 ▸ 型号」分级级联菜单。** 顶部提供「全部剃须刀」、「最近用过」（前 5 把有搭配记录的剃须刀）及 6 维排序切换子菜单（使用次数 / 最近使用 / 名称 A–Z / 刀型 / 无痛率 / BBS 率）；主体按品牌分组，单把刀品牌直出为一级按钮，2 把及以上折叠为 `品牌名 (N)` 子菜单并标注型号与次数，已出/停用剃须刀自动沉底并标注状态。
- **器材编辑弹窗「合并目标」升级为搜索式推荐 Popover。** 顶部内置自动聚焦实时模糊搜索框（支持品牌、型号、完整名称与原始写法）及 5 维排序切换；默认「推荐优先」自动置顶最多 5 个同品牌或名称相似度最高的无冲突候选，下方按品牌分组展示其余候选（在用优先、已出沉底），点击即选并关闭弹窗。
- **修复 SOTD 详情页装备卡片嵌套手势误触，并为发布流补齐自动化单测。** 将 `GearMiniTile` 的卡片详情点击热区与右上角次数胶囊按钮彻底隔离，快速连点次数胶囊绝不误触装备编辑弹窗，同时完整保留整卡悬停边框高亮；在 GitHub Actions 发布流水线打包 `.dmg` 前接入全量 `swift test` 单元测试门禁。
