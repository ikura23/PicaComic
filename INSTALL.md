# 安装与自动追更指南（四平台 + Obtainium）

## 一、各平台安装包怎么选

前往 [GitHub Releases](https://github.com/ikura23/PicaComic/releases) 下载最新正式版（每次发版均附 `SHA256SUMS.txt` 校验文件）：

| 平台 | 推荐文件 | 说明 |
|---|---|---|
| **Android（主流 64 位手机）** | `PicaComic-*-arm64-v8a.apk` | 绝大多数近 6 年安卓手机适用，体积最小 |
| **Android（通用 / 模拟器）** | `PicaComic-*.apk` / `PicaComic-*-x86_64.apk` | 不确定架构时直接装 `PicaComic-*.apk` |
| **Windows 电脑** | `PicaComic-*-windows-x64.zip` | 解压到任意文件夹后运行 `pica_comic.exe` |
| **Linux 电脑** | `PicaComic-*-linux-x64.tar.gz` | 解压后运行 `./pica_comic`（需 GTK3 / SQLite3 运行库） |
| **iOS 设备** | `PicaComic-*-ios-unsigned.ipa` | 未签名 IPA，使用 TrollStore / AltStore / SideStore 或自签工具安装 |

---

## 二、Android 用户推荐：Obtainium 自动追更

推荐使用开源工具 [Obtainium](https://github.com/ImranR98/Obtainium) 直接追踪本仓库的 GitHub Releases，新版本发布时自动提醒并一键更新：

1. 打开 Obtainium，点击底部 **「添加应用（Add App）」**。
2. 在 **「应用源 URL」** 一栏填入：
   ```text
   https://github.com/ikura23/PicaComic
   ```
3. 如希望提前体验测试版，可勾选 **「包含预发布版本（Include prereleases）」**。
4. 点击右上角 **「添加（Add）」** 即可完成配置（Obtainium 会自动匹配对应你手机架构的 `arm64-v8a` APK）。

---

## 三、与旧版并存及数据迁移说明

- 本分支使用独立 Android 包名 `com.ikura.picacomic` 与独立正式签名，可以与手机上原有的 `PicaComic`（`ccbkv` / `Pacalini` / 原版）**同时安装并存**，互不覆盖。
- 首次打开欢迎页即可直接通过本地 `.picadata` 备份或 WebDAV（坚果云 / NAS 等）一键导入原有收藏、阅读历史、漫画源与账号登录态。
- 建议确认所有数据迁移无误后再卸载旧版应用。
