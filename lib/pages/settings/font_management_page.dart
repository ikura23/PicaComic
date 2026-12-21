import 'dart:io';
import 'package:flutter/material.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/main.dart';
import 'package:pica_comic/utils/font_manager.dart';
import 'package:pica_comic/utils/translations.dart';

class FontManagementPage extends StatefulWidget {
  const FontManagementPage({super.key});

  @override
  State<FontManagementPage> createState() => _FontManagementPageState();
}

class _FontManagementPageState extends State<FontManagementPage> {
  List<File> fonts = [];
  bool loading = true;

  @override
  void initState() {
    super.initState();
    loadFonts();
  }

  Future<void> loadFonts() async {
    if (!mounted) return;
    setState(() {
      loading = true;
    });
    var path = await FontManager().getFontsDir();
    if (!mounted) return;
    if (path != null) {
      var dir = Directory(path);
      if (await dir.exists()) {
        var files = await dir.list().toList();
        fonts = files.whereType<File>().toList();
        // Sort by name
        fonts.sort((a, b) =>
          a.uri.pathSegments.last.compareTo(b.uri.pathSegments.last));
      }
    }
    if (!mounted) return;
    setState(() {
      loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text("字体管理".tl),
      ),
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : fonts.isEmpty
              ? Center(child: Text("无字体文件".tl))
              : ListView.builder(
                  itemCount: fonts.length,
                  itemBuilder: (context, index) {
                    var file = fonts[index];
                    if (!file.existsSync()) {
                      return const SizedBox();
                    }
                    var name = file.uri.pathSegments.last;
                    return ListTile(
                      leading: const Icon(Icons.font_download),
                      title: Text(name),
                      subtitle: Text(
                          "${(file.lengthSync() / 1024 / 1024).toStringAsFixed(2)} MB"),
                      trailing: IconButton(
                        icon: const Icon(Icons.delete),
                        onPressed: () => showDialog(
                          context: context,
                          builder: (context) => ContentDialog(
                            title: "确认删除".tl,
                            content: Text("要删除字体 $name 吗?".tl).paddingHorizontal(16).paddingVertical(8),
                            actions: [
                              Button.filled(
                                onPressed: () async {
                                  App.globalBack();
                                  var fontName = name.split('.').first;
                                  if (GlobalSettingAccessors.fontFamily
                                          .read(appdata.settings) ==
                                      fontName) {
                                    GlobalSettingAccessors.fontFamily
                                        .write(appdata.settings, "");
                                    appdata.updateSettings();
                                    MyApp.updater?.call();
                                  }
                                  await file.delete();
                                  await FontManager().scanFonts();
                                  loadFonts();
                                },
                                child: Text("删除".tl),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
    );
  }
}
