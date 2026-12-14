# Pica Comic

[![CI & Build](https://github.com/ikura23/PicaComic/actions/workflows/ci-and-release.yml/badge.svg)](https://github.com/ikura23/PicaComic/actions/workflows/ci-and-release.yml)
[![License](https://img.shields.io/github/license/ikura23/PicaComic)](https://github.com/ikura23/PicaComic/blob/master/LICENSE)
[![Release](https://img.shields.io/github/v/release/ikura23/PicaComic)](https://github.com/ikura23/PicaComic/releases)
[![Issues](https://img.shields.io/github/issues/ikura23/PicaComic)](https://github.com/ikura23/PicaComic/issues)

<p align="right">
  <strong>简体中文</strong> | <a href="doc/README.en.md">English</a>
</p>

基于 Flutter 构建的多平台多漫画源阅读器，源自 `wgh136/PicaComic` → `Pacalini/PicaComic` → `ccbkv/PicaComic`，由 **ikura23** 持续维护、精修稳定性与迁移体验。欢迎提 [Issues](https://github.com/ikura23/PicaComic/issues) 反馈问题或建议。

---

## 本分支核心特点

1. **老用户 30 秒无痛迁移（可与原版双开共存）**
   - 采用独立 Android 包名 `com.ikura.picacomic`（桌面名仍为 `Pica Comic`），可与手机上已安装的 `ccbkv` / `Pacalini` / 原版**同时安装并存**，先迁数据验货、确认无误后再决定是否卸载旧版。
   - **三通道零损迁移**：
     - **本地 `.picadata` 备份迁移**：选文件不再受系统后缀灰显限制，导入前先弹出**「备份体检报告」**（展示来源版本、收藏夹/漫画数、历史条数、漫画源、登录态与下载体积），导入前自动创建本机回滚快照，中途异常自动还原不丢数据。
     - **欢迎页直通 WebDAV 一键恢复**：原本在旧版配过坚果云 / NAS WebDAV 的用户，首次打开欢迎页即可直接拉取云端备份，免去回旧版手动导出的麻烦。
     - **旧版外部下载目录零拷贝挂载**：导入时若检测到旧版自定义外部下载目录仍可读，支持一键勾选原位复用，免去几十 GB 已下载漫画重复搬运。
2. **100% GitHub Actions 公开透明构建**
   - 主工作流运行离线测试并构建 Android APK、Windows x64，附带 `SHA256SUMS.txt`。Linux、iOS、macOS 通过独立工作流手动构建。
3. **持续精修与全平台体验打磨**
   - 继承在线漫画源、内置 AI 图片翻译、Shader 图像增强、本地漫画阅读等特性，并重点治理同步覆盖、跨分区导入失败、SQLite WAL 丢数据等高危隐患。

---

## 下载与自动追更

- **GitHub Releases**：前往 [Releases 页面](https://github.com/ikura23/PicaComic/releases) 下载对应平台安装包（或前往 [Actions 页面](https://github.com/ikura23/PicaComic/actions/workflows/ci-and-release.yml) 获取最新开发测试包）。
- **Obtainium 自动追更（推荐 Android 用户）**：查看简体中文配置教程 → [INSTALL.md](INSTALL.md)。

---

## 从旧版无缝迁移指南

1. **方式一：通过本地备份文件（推荐）**
   - 在旧版 `PicaComic`（`ccbkv` / `Pacalini` / 原版）中进入 `设置 → 导出用户数据`（如已下载漫画存在外部公共目录，选「导出不含下载的数据」速度极快）。
   - 安装本分支 APK（独立包名，不会覆盖旧版），打开后的欢迎页点击 **「选择本地备份 (.picadata)」**。
   - 核对「备份体检报告」中的收藏/历史/源数量（若检测到外部下载目录可直接勾选零拷贝复用），点 **「确认无损导入」** 即可。
2. **方式二：通过 WebDAV 云端恢复**
   - 如果旧版已开启坚果云 / NAS WebDAV 同步，在欢迎页直接点 **「从 WebDAV 一键恢复」**，填入相同服务器信息即可预览并恢复全部数据。

---

## 文档与使用帮助

- 功能使用指南：[doc/guide.zh.md](doc/guide.zh.md)（[English](doc/guide.en.md)）
- 自定义漫画源开发说明：[doc/comic_source.md](doc/comic_source.md)
- Hosts 配置说明：[doc/hosts.md](doc/hosts.md)

---

## 本地编译

1. 克隆仓库：
   ```shell
   git clone https://github.com/ikura23/PicaComic.git
   ```
2. 安装 [Flutter SDK](https://docs.flutter.dev/get-started/install)（CI 使用 Flutter 3.44.9）。
3. 获取依赖并运行/构建：
   ```shell
   flutter pub get
   flutter test --exclude-tags live
   # 可选：联网验证网站接口
   flutter test --tags live
   flutter build apk --release --android-skip-build-dependency-validation
   ```

---

## 姐妹项目推荐

- **[ikura23/EhViewer](https://github.com/ikura23/EhViewer)**：同作者维护的 E-Hentai / ExHentai 安卓精品客户端，界面清爽克制、高频迭代、全透明 GitHub Actions 构建。

## 鸣谢与许可

- 感谢原作者 [wgh136](https://github.com/wgh136)、上游维护者 [Pacalini](https://github.com/Pacalini) 与 [ccbkv](https://github.com/ccbkv) 及所有社区贡献者的长期付出。
- 本项目基于 [MIT](LICENSE) 协议开源，仅供学习与技术交流使用。
