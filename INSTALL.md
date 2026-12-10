# 安装与自动追更指南（Obtainium）

如果你使用 Android 设备，推荐使用开源工具 [Obtainium](https://github.com/ImranR98/Obtainium) 直接追踪本仓库的 GitHub Releases，新版本发布时自动提醒并一键更新。

## 一、在 Obtainium 中添加本应用

1. 打开 Obtainium，点击底部 **「添加应用（Add App）」**。
2. 在 **「应用源 URL」** 一栏填入：
   ```text
   https://github.com/ikura23/PicaComic
   ```
3. 如希望提前体验测试版，可勾选 **「包含预发布版本（Include prereleases）」**。
4. 点击右上角 **「添加（Add）」** 即可完成配置。

## 二、与原版并存说明

- 本分支使用独立包名 `com.ikura.picacomic`，可以与你手机上原有的 `PicaComic`（`ccbkv` / `Pacalini` / 原版）**同时安装并存**，互不覆盖。
- 首次打开欢迎页即可直接通过本地 `.picadata` 备份或 WebDAV（坚果云 / NAS 等）一键导入原有收藏、阅读历史、漫画源与账号登录态。
- 建议确认所有数据迁移无误后再卸载旧版应用。
