## English

- **Fixed update quit while the update sheet is open.** Both the **Quit to Install** button and automatic quit now dismiss the update dialog first before requesting app termination, preventing macOS from blocking exit while the sheet is attached.
- **Safer cloud sync handoff before exit.** Pending debounced cloud syncs are now waited on before quitting for an update.
- **Gear Library polish.** Brand usage history popovers expand to fit multi-line entries cleanly, and collapsed brand sections stay remembered when switching tabs.

## 简体中文

- **修复更新弹窗开启时无法退出的问题。** 无论是手动点击「退出旧版以安装」还是下载完成后自动退出，现在都会先关闭更新弹窗再请求退出，避免被系统模态窗口拦截。
- **退出前等待防抖云盘同步完成。** 刚保存日记或器材改动后触发的 2 秒防抖云盘同步也会在退出安装前等待完成。
- **器材库体验细节优化。** 品牌使用历史弹层会根据多行器材名称自适应高度不再显得局促；按品牌收起状态在切换标签页后也会继续保留。
