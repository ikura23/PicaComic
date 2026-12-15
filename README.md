# Pica Comic

[![CI & Release](https://github.com/ikura23/PicaComic/actions/workflows/ci-and-release.yml/badge.svg)](https://github.com/ikura23/PicaComic/actions/workflows/ci-and-release.yml)
[![Release](https://img.shields.io/github/v/release/ikura23/PicaComic)](https://github.com/ikura23/PicaComic/releases)
[![License](https://img.shields.io/github/license/ikura23/PicaComic)](https://github.com/ikura23/PicaComic/blob/master/LICENSE)

基于 `wgh136` → `Pacalini` → `ccbkv` 的 Flutter 多源漫画阅读器维护版。

## 主要改动

- **无缝衔接旧版**：如果你的设备上有其他版本的 picacg，可无缝衔接（独立包名 `com.ikura.picacomic`，与原版并存不覆盖）。
- **动图与倍速**：现在你可以在你的设备上流畅播放各种动图！甚至倍速播放。
- **体验与界面**：重构底层，更加流畅；支持系统高刷（可切 60Hz），全应用纯封面不压角标，全软件无震动。
- **搜索与剪贴板**：默认自动识别剪贴板 6/7 位 JM 车牌号（可关）；搜索栏新增一键粘贴，自动清理日文原名和车牌号里的表情和防和谐占位符。
- **漫画源与书库**：漫画源支持分项检查、深度体检和脚本回退；下载页支持与本地漫画混排，移除外部本地目录不删原文件，下载防截断坏图。
- **设置精简**：一级菜单整理为 9 组，重做设置搜索和首页常用直达。

## 下载

前往 [Releases](https://github.com/ikura23/PicaComic/releases) 获取四平台安装包（附 `SHA256SUMS.txt`）：

- **Android**：常规手机下 `arm64-v8a`，不确定架构下通用包；推荐用 [Obtainium](INSTALL.md) 自动追更。
- **Windows**：下 `windows-x64.zip` 解压直接运行。
- **Linux**：下 `linux-x64.tar.gz` 解压运行。
- **iOS**：下 `ios-unsigned.ipa`，使用 TrollStore / AltStore / SideStore 等工具自签安装。

## 从旧版迁移数据

1. **本地备份**：旧版导出 `.picadata` → 安装本版后在欢迎页导入，导入前可预览数据量并自动建回滚快照；外置下载目录可直接原位挂载，不用重拷。
2. **WebDAV**：旧版用过 WebDAV 同步的，欢迎页直接拉取恢复。

> 注：旧版导出的 `.picadata` 本身不包含搜索历史，如需补导可在迁移弹窗里选旧版的 `searchHistory.txt`。

## 其他

- 姐妹项目：[ikura23/EhViewer](https://github.com/ikura23/EhViewer)
- 文档：[使用指南](doc/guide.zh.md) · [漫画源开发](doc/comic_source.md) · [Obtainium 追更](INSTALL.md)
- 协议：[MIT](LICENSE)，感谢 `wgh136`、`Pacalini`、`ccbkv` 及社区贡献者。
