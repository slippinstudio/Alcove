# Changelog

All notable changes to Alcove releases are recorded here.

## [Unreleased]

## [0.7.0] - 2026-12-26

### Added

- 支持将面板折叠为 40pt 标题栏并自动进行手风琴联动重排，折叠状态持久化保存并随布局备份导入导出。

### Changed

- 重新设计面板表面材质、低饱和度配色与默认外观，并改用原生 macOS 窗口阴影。
- 内部持久化格式升级至 v13、公开布局备份格式升级至 v3（包含折叠状态，兼容读取 v2 备份）。

### Fixed

- 修复 Quick Look 清理与创建覆盖层失焦取消、FSEvents 回调上下文与损坏符号链接冲突检测、布局恢复时拒绝未挂载外置卷路径、主屏布局边缘间距与溢出槽位搜索、内联重命名后焦点恢复、异步重启与设置刷新，以及发布流程脚本的多项稳定性问题。

## [0.6.0] - 2026-10-23

### Added

- 新增哑光、烟色、柔彩、微渐层、纸感和透明轮廓背景，与原有半透明背景一起在应用设置中选择；全部面板即时同步，并在重启后恢复。
- 背景样式适配系统深浅外观；半透明、烟色和轮廓支持五档透明度，其他样式保留透明度偏好；轮廓样式为文字和控制区提供局部底色。

### Fixed

- 修复从 Finder 或桌面拖入文件和文件夹时必须寻找网格空白区域的问题，默认整批复制，并保留冲突校验和明确的失败提示。
- 修复面板失焦后顶部泛白的问题；背景统一使用静态绘制，切换样式时完整替换底色和装饰，减少透明度下使用不透明可访问表面。

### Changed

- 布局备份升级为 v2，包含背景样式；不再导入 v1 备份。本机面板数据格式及其已有迁移路径保持不变。

## [0.5.0] - 2026-10-08

### Changed

- 左键点击面板任意区域或在菜单栏选择“显示”时，将该面板临时提升到普通应用窗口上方；同一时间只提升一个面板，点击另一面板或切换到其他应用时，原面板回到桌面层。
- 层级切换保持面板的位置和尺寸，设置及快速查看仍可在面板上方正常使用；启动、恢复和导入布局时保持桌面层。

## [0.4.0] - 2026-09-19

### Fixed

- Kept application and panel settings above ordinary windows and reused their visible window without recentering it.

## [0.3.0] - 2026-09-18

### Changed

- Removed Check for Updates from the menu bar; update checks remain available in About settings.
- Removed the Command-comma shortcut from the menu-bar Settings item.
- Established the release manifest as the single version source and added CI drift checks for generated Xcode settings.

## [0.2.0-beta.1] - 2026-09-17

### Added

- Added Sparkle-powered signed update checks, automatic background updates, and update actions in the menu bar and About settings.
- Added release automation for signed appcasts and versioned Homebrew Casks in the shared public tap.

## [0.1.0-beta.2] - 2026-09-17

### Changed

- Shifted the five panel-transparency presets toward greater transparency and made the previous fourth preset the default.
- Reduced panel spacing to four presets and made the second preset the default.
- Normalized retired transparency and spacing values when loading preferences or layout backups.
- Changed the language confirmation action to quit and automatically reopen Alcove with the selected language.

## [0.1.0-beta.1] - 2026-09-16

### Added

- Added movable and resizable desktop-layer folder portals with persistent placement.
- Added support for multiple portals and up to four folder tabs per portal.
- Added a Finder-style icon grid with single, range, marquee, and keyboard selection.
- Added folder navigation, Quick Look, and opening files in their default applications.
- Added inline rename, duplicate, compress, Move to Trash, AirDrop, Show in Finder, Get Info, Copy Path, and Open in Terminal actions.
- Added native file dragging between Alcove, Finder, the desktop, and folders inside a portal, with conflict-safe move and copy behavior.
- Added automatic folder refresh when files are added, removed, renamed, or changed.
- Added portal pinning, sorting, per-portal colors, and global controls for content size, transparency, spacing, corner radius, and window shadow.
- Added automatic portal recovery when the primary display or screen layout changes.
- Added menu-bar controls, launch-at-login support, panel position repair, and layout backup and restore.
- Added English, Simplified Chinese, and Traditional Chinese localization with a Follow System language option in Settings.
- Added local-only persistence with no telemetry, analytics, or network access.
- Added version-gated Apple Development signing, drag-to-install DMG publishing, and release-note validation.
- Added Feishu notifications for repository activity, CI results, and published releases.
- Published Alcove under the Apache License 2.0.

### Changed

- Release artifacts target Apple Silicon (`arm64`) and require macOS 26 or later.
- Folder portals accept paths on internal fixed local storage only; removable, ejectable, external, and network volumes are not supported.
- GitHub Actions checkouts are commit-pinned, do not persist credentials, and keep privileged triggers on trusted code paths.
- Long file and folder names now retain their ending with middle truncation on the second display line without increasing tile height.
- The menu-bar item now uses the `tray.full` system symbol to better represent Alcove as a container of shortcuts.

### Known Limitations

- This beta is signed with an Apple Development certificate and is not notarized.
- Manual validation of the final DMG installation and launch flow remains required before the public release.
