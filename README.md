# Pica Comic

[![CI & Build](https://github.com/ikura23/PicaComic/actions/workflows/ci-and-release.yml/badge.svg)](https://github.com/ikura23/PicaComic/actions/workflows/ci-and-release.yml)
[![License](https://img.shields.io/github/license/ikura23/PicaComic)](https://github.com/ikura23/PicaComic/blob/master/LICENSE)
[![Release](https://img.shields.io/github/v/release/ikura23/PicaComic)](https://github.com/ikura23/PicaComic/releases)
[![Issues](https://img.shields.io/github/issues/ikura23/PicaComic)](https://github.com/ikura23/PicaComic/issues)

<p align="right">
  <strong>简体中文</strong> | <a href="doc/README.en.md">English</a>
</p>

基于 Flutter 构建的多平台多漫画源阅读器，源自 `wgh136/PicaComic` → `Pacalini/PicaComic` → `ccbkv/PicaComic`，由 **ikura23** 持续维护、精修阅读体验、性能稳定性与迁移安全。欢迎提 [Issues](https://github.com/ikura23/PicaComic/issues) 反馈问题或建议。

---

## 本分支核心亮点（v5.2.0）

1. **老用户 30 秒无痛迁移（独立包名，可与原版双开共存）**
   - 采用独立 Android 包名 `com.ikura.picacomic`（桌面名仍为 `Pica Comic`），可与手机上原有的 `ccbkv` / `Pacalini` / 原版**同时安装并存**，先迁数据验货，确认无误再决定是否卸载旧版。
   - **三通道零损迁移**：
     - **本地 `.picadata` 备份迁移**：导入前弹出「备份体检报告」（收藏夹、阅读历史、历史搜索、漫画源、登录态与下载体积一目了然），导入前自动创建回滚快照，异常自动还原不丢数据；支持从旧版 `searchHistory.txt` 补导历史搜索。
     - **欢迎页直通 WebDAV 一键恢复**：旧版用过坚果云 / NAS WebDAV 的用户，首次打开欢迎页即可直接云端恢复；双端同步采用增量合并 + 墓碑机制，避免覆盖丢记录。
     - **旧版外部下载目录零拷贝挂载**：原位复用已有下载目录，免去几十 GB 重复搬运。
2. **原生多线程动图引擎 + 倍速秒生效**
   - Android 端接入原生 `libwebp v1.6.0` 多线程 NEON 3 槽预解码 + `SurfaceProducer` 纹理输出 + 视口并发控制，动图播放流畅不闪退；支持 `0.25x ~ 3x` 实时变速立即生效。
3. **阅读器防爆内存 + 全机型通用高刷 + 全软件纯封面**
   - 超宽跨页与超长条漫自动限宽/分段解码，低内存主动收缩缓存；支持精确滚动位置恢复、画面对齐方式、丝滑点按翻页动效与单本独立设置不串改全局。
   - 弃用老旧刷新率插件，改用 Android 系统标准高刷 API（适配 60/90/120/144Hz 与 LTPO 变频屏）+ 触控重采样，设置中可一键切「自动高刷 / 锁 60Hz 省电」。
   - 全应用坚持**纯封面设计**（封面图上不叠加角标、黑条、遮罩文字或悬浮按钮）与**全软件零震动**。
4. **清爽 9 分组设置 + 智能剪贴板与防和谐粘贴**
   - 设置页精简重组为 9 个直观分类，常用项置顶、低频实验项折叠，内置 147 条中文同义词检索与首页快捷直达标签。
   - 支持前台自动识别剪贴板 6/7 位 JM 车牌号（可随时开关，防误认手机号/网址）；搜索栏放大镜左侧新增「一键粘贴」按钮，自动清理国内分享时穿插在日文原名或车牌号中的 emoji、零宽字符与防和谐占位符（并提供一键还原原文）。
5. **漫画源排障容错 + 统一书库与外部原件 100% 防误删**
   - 漫画源支持 4 维分项状态、按需深度业务体检、JS 脚本校验失败防污染与 `.bak` 一键回退；聚合搜索展示友好错误原因并支持单源局部重试；内置「网络诊断」弹窗与 JM 线路直连优先/图床自动轮换。
   - 下载页支持 `全部 / 已下载 / 本地` 统一混排筛选；本地 CBZ/ZIP 缓存自动 LRU 清理，展示层自动去除画廊前导数字而不改磁盘原文件；移除外部本地目录严禁删原件；下载单页防截断坏图，外置目录丢失时保留配置并引导恢复。
6. **100% GitHub Actions 公开透明多平台构建**
   - 每次提交自动运行 130+ 离线单元测试与静态检查；正式版本通过 `v*` 标签由 GitHub Actions 自动构建 **Android（正式签名分架构 APK + 通用 APK）、Windows x64、Linux x64、iOS（未签名 `.ipa`）** 并附带 `SHA256SUMS.txt` 校验文件。

---

## 下载与自动追更

- **GitHub Releases（四平台）**：前往 [Releases 页面](https://github.com/ikura23/PicaComic/releases) 下载对应平台安装包：
  - **Android 手机**：大多数现代手机推荐下载 `PicaComic-*-arm64-v8a.apk`（体积更小）；不确定架构可下载通用包 `PicaComic-*.apk`。
  - **Windows 电脑**：下载 `PicaComic-*-windows-x64.zip` 解压即用。
  - **Linux 电脑**：下载 `PicaComic-*-linux-x64.tar.gz` 解压运行。
  - **iOS 设备**：下载 `PicaComic-*-ios-unsigned.ipa`，使用 TrollStore / AltStore / SideStore 或自签工具安装。
- **Obtainium 自动追更（推荐 Android 用户）**：查看简体中文配置教程 → [INSTALL.md](INSTALL.md)。

---

## 从旧版无缝迁移指南

1. **方式一：通过本地备份文件（推荐）**
   - 在旧版 `PicaComic`（`ccbkv` / `Pacalini` / 原版）中进入 `设置 → 导出用户数据`（如已下载漫画存在外部公共目录，选「导出不含下载的数据」速度极快）。
   - 安装本分支 APK（独立包名，不会覆盖旧版），打开后的欢迎页点击 **「选择本地备份 (.picadata)」**。
   - 核对「备份体检报告」中的收藏/历史/源数量（若检测到外部下载目录可直接勾选零拷贝复用），点 **「确认无损导入」** 即可。
   - 注：旧版备份包本身不含历史搜索记录，如需补导可在迁移弹窗点击「从文件补导历史搜索」选择旧版 `searchHistory.txt`。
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
   flutter build apk --release --split-per-abi
   ```

---

## 姐妹项目推荐

- **[ikura23/EhViewer](https://github.com/ikura23/EhViewer)**：同作者维护的 E-Hentai / ExHentai 安卓精品客户端，界面清爽克制、高频迭代、全透明 GitHub Actions 构建。

## 鸣谢与许可

- 感谢原作者 [wgh136](https://github.com/wgh136)、上游维护者 [Pacalini](https://github.com/Pacalini) 与 [ccbkv](https://github.com/ccbkv) 及所有社区贡献者的长期付出。
- 本项目基于 [MIT](LICENSE) 协议开源，仅供学习与技术交流使用。
