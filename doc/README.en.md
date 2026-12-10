# Pica Comic

[![CI & Build](https://github.com/ikura23/PicaComic/actions/workflows/ci-and-release.yml/badge.svg)](https://github.com/ikura23/PicaComic/actions/workflows/ci-and-release.yml)
[![License](https://img.shields.io/github/license/ikura23/PicaComic)](https://github.com/ikura23/PicaComic/blob/master/LICENSE)
[![Release](https://img.shields.io/github/v/release/ikura23/PicaComic)](https://github.com/ikura23/PicaComic/releases)

<p align="right">
  <a href="../README.md">简体中文</a> | <strong>English</strong>
</p>

A multi-source cross-platform comic reader built with Flutter, forked from `ccbkv/PicaComic` (originally by `wgh136` and `Pacalini`) and actively maintained by **ikura23** with a focus on lossless data migration, stability, and transparent CI builds.

## Highlights

- **Side-by-side install & lossless migration**: Uses independent Android application ID `com.ikura.picacomic` so you can install alongside existing `ccbkv`/`Pacalini` builds, preview backup contents before importing, roll back automatically on failure, restore directly from WebDAV on the welcome screen, and reuse external download folders with zero-copy mounting.
- **100% transparent GitHub Actions builds**: Android APK and Windows x64 packages are built from public source with `SHA256SUMS.txt`.
- **Sister project**: [ikura23/EhViewer](https://github.com/ikura23/EhViewer) for E-Hentai / ExHentai on Android.

## Documentation

- User Guide: [guide.en.md](guide.en.md) / [guide.zh.md](guide.zh.md)
- Install & Obtainium Guide (Chinese): [../INSTALL.md](../INSTALL.md)
- Comic Sources Guide: [comic_source.md](comic_source.md)
