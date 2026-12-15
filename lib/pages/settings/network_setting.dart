part of pica_settings;

class NetworkSettings extends StatefulWidget {
  const NetworkSettings({super.key});

  @override
  State<NetworkSettings> createState() => _NetworkSettingsState();
}

class _NetworkSettingsState extends State<NetworkSettings> {
  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // 网络诊断入口
        ListTile(
          leading: const Icon(Icons.network_check),
          title: Text("网络诊断".tl),
          subtitle: Text("查看代理、JM 线路与漫画源健康状态".tl),
          trailing: const Icon(Icons.arrow_right),
          onTap: () {
            showDialog(
              context: context,
              builder: (context) => const _NetworkDiagnosticsDialog(),
            );
          },
        ),
        // 新增代理设置选项
        ListTile(
          leading: const Icon(Icons.settings_ethernet),
          title: Text("代理设置".tl),
          trailing: const Icon(Icons.arrow_right),
          onTap: () {
            showDialog(
              context: context,
              builder: (context) => const _ProxySettingView(),
            );
          },
        ),
        // 高级 / 已废弃设置收纳在页面底部，默认折叠
        ExpansionTile(
          leading: const Icon(Icons.extension_outlined),
          title: Text("高级 / 已废弃".tl),
          children: [
            // 新增DNS覆写设置（已废弃，仅保留兼容）
            ListTile(
              title: Row(
                children: [
                  const Text("Hosts"),
                  const SizedBox(
                    width: 2,
                  ),
                  InkWell(
                    borderRadius: const BorderRadius.all(Radius.circular(18)),
                    onTap: () => showDialog(
                      context: context,
                      builder: (context) => ContentDialog(
                        title: "警告".tl,
                        content: Text("${"此功能已不再受支持".tl}\n${"请勿反馈相关问题".tl}").paddingHorizontal(16).paddingVertical(8),
                        actions: [
                          Button.filled(
                            onPressed: () => context.pop(),
                            child: Text("了解".tl),
                          ),
                        ],
                      ),
                    ),
                    child: const Icon(
                      Icons.warning_amber_rounded,
                      color: Colors.red,
                      size: 18,
                    ),
                  )
                ]
              )
            ),
            ListTile(
              leading: const Icon(Icons.dns),
              title: Text("启用".tl),
              trailing: AdaptiveSwitch(
                value: appdata.settings[58] == "1",
                onChanged: (value){
                  setState(() {
                    appdata.settings[58] = value ? "1" : "0";
                    appdata.writeData();
                  });
                  appdata.updateSettings();
                  if(value){
                    HttpProxyServer.reload();
                  }
                },
              ),
            ),
            ListTile(
              leading: const Icon(Icons.rule),
              title: Text("规则".tl),
              trailing: const Icon(Icons.arrow_right),
              onTap: (){
                App.globalTo(() => const EditRuleView());
              },
            ),
            // ListTile(
            //   leading: const Icon(Icons.help),
            //   title: Text("帮助".tl),
            //   trailing: const Icon(Icons.arrow_right),
            //   onTap: (){
            //     launchUrlString(" `https://github.com/user/repo/blob/master/help.md` ");
            //   },
            // ),
          ],
        ),
        // 下载线程设置已移至「存储、下载与同步」页，此处保留类供外部引用
        Padding(padding: EdgeInsets.only(bottom: MediaQuery.of(context).padding.bottom))
      ],
    );
  }
}

/// 将代理信息脱敏为「类型 + host:port + 是否有账密」，绝不输出账号/密码/Cookie。
String _maskedProxyModeLabel() {
  String safeHostPort(String? raw) {
    var text = (raw ?? '').trim();
    if (text.isEmpty) return '';
    final at = text.lastIndexOf('@');
    if (at != -1) text = text.substring(at + 1);
    text = text.replaceFirst(RegExp(r'^https?://', caseSensitive: false), '');
    return text;
  }

  final rawSetting = appdata.settings[8].trim();
  if (rawSetting.isEmpty || rawSetting == 'direct') {
    return '直连（未使用代理）';
  }
  if (rawSetting == '0' || rawSetting == 'system') {
    final overrides = proxyHttpOverrides;
    final hostPort = safeHostPort(
      overrides?.parsed?.hostPort ?? overrides?.proxyStr,
    );
    return hostPort.isEmpty ? '系统代理（未检测到）' : '系统代理 · $hostPort';
  }
  final parsed = parseManualProxyConfig(rawSetting);
  if (parsed == null) {
    return '手动代理（配置无效）';
  }
  final auth = parsed.hasCredentials ? ' · 已设置账号密码（已隐藏）' : ' · 无账号密码';
  return '手动代理 · ${parsed.hostPort}$auth';
}

String _healthStateLabel(SourceHealthState state) {
  switch (state) {
    case SourceHealthState.healthy:
      return '正常';
    case SourceHealthState.autoFixed:
      return '已自动修复';
    case SourceHealthState.unhealthy:
      return '异常';
    case SourceHealthState.unknown:
      return '未确定';
  }
}

Color _healthStateColor(BuildContext context, SourceHealthState state) {
  final cs = Theme.of(context).colorScheme;
  switch (state) {
    case SourceHealthState.healthy:
    case SourceHealthState.autoFixed:
      return Colors.green;
    case SourceHealthState.unhealthy:
      return cs.error;
    case SourceHealthState.unknown:
      return cs.onSurfaceVariant;
  }
}

String _buildNetworkDiagnosticsText(
  Map<String, SourceHealthStatus> statusMap,
) {
  final mgr = SourceHealthManager.instance;
  final jmStatus = statusMap['jm'];
  final buf = StringBuffer();
  buf.writeln('【网络诊断】');
  buf.writeln('代理模式：${_maskedProxyModeLabel()}');
  buf.writeln('JM 通道：${mgr.jmUseDirect ? '直连' : '代理'}');
  buf.writeln('JM API：${mgr.preferredJmApiDomain ?? '未选择'}');
  buf.writeln('JM 图床：${mgr.preferredJmImageHost ?? '未选择'}');
  buf.writeln(
    'JM 延迟：${jmStatus?.latencyMs != null ? '${jmStatus!.latencyMs} ms' : '未知'}',
  );
  buf.writeln('漫画源健康摘要：');
  final sources = ComicSource.sources;
  if (sources.isEmpty) {
    buf.writeln('- 暂无已启用漫画源');
  } else {
    for (final source in sources) {
      final st = statusMap[source.key];
      if (st == null) {
        buf.writeln('- ${source.name}：未检测');
      } else {
        final latency = st.latencyMs != null ? ' · ${st.latencyMs}ms' : '';
        buf.writeln(
          '- ${source.name}：${_healthStateLabel(st.state)}$latency',
        );
      }
    }
  }
  buf.writeln('说明：本诊断信息不包含任何账号、密码或 Cookie。');
  return buf.toString();
}

class _NetworkDiagnosticsDialog extends StatefulWidget {
  const _NetworkDiagnosticsDialog();

  @override
  State<_NetworkDiagnosticsDialog> createState() =>
      _NetworkDiagnosticsDialogState();
}

class _NetworkDiagnosticsDialogState
    extends State<_NetworkDiagnosticsDialog> {
  bool _reoptimizing = false;

  Future<void> _reoptimizeJm() async {
    if (_reoptimizing) return;
    setState(() => _reoptimizing = true);
    try {
      final mgr = SourceHealthManager.instance;
      mgr.invalidateJmCache();
      final st = await mgr.ensureJmReadyOnDemand(force: true);
      final ok = st.state == SourceHealthState.healthy ||
          st.state == SourceHealthState.autoFixed;
      showToast(
        message: ok
            ? (st.message.isNotEmpty ? st.message : '已完成重新选优'.tl)
            : (st.message.isNotEmpty ? st.message : '重新选优失败，请检查网络'.tl),
      );
    } catch (e) {
      showToast(message: e.toString());
    } finally {
      if (mounted) setState(() => _reoptimizing = false);
    }
  }

  Future<void> _copyDiagnostics(Map<String, SourceHealthStatus> statusMap) async {
    await Clipboard.setData(
      ClipboardData(text: _buildNetworkDiagnosticsText(statusMap)),
    );
    if (mounted) {
      showToast(message: '诊断信息已复制（不含账号密码）'.tl);
    }
  }

  Widget _buildRow(
    BuildContext context, {
    required IconData icon,
    required String label,
    required String value,
    Widget? trailing,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: cs.onSurfaceVariant),
          const SizedBox(width: 8),
          SizedBox(
            width: 72,
            child: Text(
              label,
              style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
            ),
          ),
          if (trailing != null) trailing,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final mgr = SourceHealthManager.instance;
    final cs = Theme.of(context).colorScheme;
    return ValueListenableBuilder<Map<String, SourceHealthStatus>>(
      valueListenable: mgr.statuses,
      builder: (context, statusMap, _) {
        final jmStatus = statusMap['jm'];
        final sources = ComicSource.sources;
        return ContentDialog(
          title: '网络诊断'.tl,
          content: SingleChildScrollView(
            child: SizedBox(
              width: 360,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '当前网络'.tl,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 4),
                  _buildRow(
                    context,
                    icon: Icons.vpn_key_outlined,
                    label: '代理模式'.tl,
                    value: _maskedProxyModeLabel(),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'JM 线路'.tl,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 4),
                  _buildRow(
                    context,
                    icon: Icons.alt_route,
                    label: '通道'.tl,
                    value: mgr.jmUseDirect ? '直连'.tl : '代理'.tl,
                  ),
                  _buildRow(
                    context,
                    icon: Icons.dns_outlined,
                    label: 'API',
                    value: mgr.preferredJmApiDomain ?? '未选择'.tl,
                  ),
                  _buildRow(
                    context,
                    icon: Icons.image_outlined,
                    label: '图床'.tl,
                    value: mgr.preferredJmImageHost ?? '未选择'.tl,
                  ),
                  _buildRow(
                    context,
                    icon: Icons.speed,
                    label: '延迟'.tl,
                    value: jmStatus?.latencyMs != null
                        ? '${jmStatus!.latencyMs} ms'
                        : '未知'.tl,
                    trailing: TextButton.icon(
                      onPressed: _reoptimizing ? null : _reoptimizeJm,
                      icon: _reoptimizing
                          ? const SizedBox(
                              width: 12,
                              height: 12,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.bolt_rounded, size: 16),
                      label: Text(_reoptimizing ? '选优中'.tl : '重新选优'.tl),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '漫画源健康'.tl,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 4),
                  if (sources.isEmpty)
                    Text(
                      '暂无已启用漫画源'.tl,
                      style: TextStyle(
                        fontSize: 13,
                        color: cs.onSurfaceVariant,
                      ),
                    )
                  else
                    for (final source in sources)
                      _buildSourceHealthRow(
                        context,
                        source,
                        statusMap[source.key],
                      ),
                ],
              ),
            ),
          ),
          actions: [
            Button.filled(
              onPressed: () => _copyDiagnostics(statusMap),
              child: Text('一键复制诊断信息'.tl),
            ),
            Button.outlined(
              onPressed: () => Navigator.of(context).pop(),
              child: Text('关闭'.tl),
            ),
          ],
        );
      },
    );
  }

  Widget _buildSourceHealthRow(
    BuildContext context,
    ComicSource source,
    SourceHealthStatus? st,
  ) {
    final cs = Theme.of(context).colorScheme;
    final color = st == null
        ? cs.onSurfaceVariant
        : _healthStateColor(context, st.state);
    final stateText = st == null ? '未检测'.tl : _healthStateLabel(st.state).tl;
    final latency = st?.latencyMs != null ? ' · ${st!.latencyMs}ms' : '';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Icon(Icons.circle, size: 9, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              source.name.tl,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13),
            ),
          ),
          Text(
            '$stateText$latency',
            style: TextStyle(
              fontSize: 12,
              color: color,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

class EditRuleView extends StatefulWidget {
  const EditRuleView({super.key});

  @override
  State<EditRuleView> createState() => _EditRuleViewState();
}

class _EditRuleViewState extends State<EditRuleView> {
  final file = File("${App.dataPath}/rule.json");

  late TextEditingController controller;

  @override
  void initState() {
    HttpProxyServer.createConfigFile();
    controller = TextEditingController(text: file.readAsStringSync());
    super.initState();
  }

  @override
  void dispose() {
    super.dispose();
    file.writeAsStringSync(controller.text, mode: FileMode.writeOnly);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text("rule.json"),
      ),
      body: Padding(
        padding: EdgeInsets.fromLTRB(8, 0, 8, MediaQuery.of(context).padding.bottom),
        child: TextField(
          keyboardType: TextInputType.multiline,
          maxLines: null,
          expands: true,
          textAlignVertical: TextAlignVertical.top,
          decoration: const InputDecoration(
              border: InputBorder.none
          ),
          controller: controller,
        ),
      )
    );
  }
}

// 新增代理设置视图
class _ProxySettingView extends StatefulWidget {
  const _ProxySettingView();

  @override
  State<_ProxySettingView> createState() => _ProxySettingViewState();
}

class _ProxySettingViewState extends State<_ProxySettingView> {
  String type = '';
  String host = '';
  String port = '';
  String username = '';
  String password = '';

  late final TextEditingController _hostController;
  late final TextEditingController _portController;
  late final TextEditingController _usernameController;
  late final TextEditingController _passwordController;

  // USERNAME:PASSWORD@HOST:PORT
  String toProxyStr() {
    if (type == 'direct') {
      return 'direct';
    } else if (type == 'system') {
      return 'system';
    }
    var res = '';
    if (username.isNotEmpty) {
      res += username;
      if (password.isNotEmpty) {
        res += ':$password';
      }
      res += '@';
    }
    res += host;
    if (port.isNotEmpty) {
      res += ':$port';
    }
    return res;
  }

  void parseProxyString(String proxy) {
    if (proxy == 'direct') {
      type = 'direct';
      return;
    } else if (proxy == 'system') {
      type = 'system';
      return;
    }
    type = 'manual';
    var parts = proxy.split('@');
    if (parts.length == 2) {
      var auth = parts[0].split(':');
      if (auth.length == 2) {
        username = auth[0];
        password = auth[1];
      }
      parts = parts[1].split(':');
      if (parts.length == 2) {
        host = parts[0];
        port = parts[1];
      }
    } else {
      parts = proxy.split(':');
      if (parts.length == 2) {
        host = parts[0];
        port = parts[1];
      }
    }
  }

  @override
  void initState() {
    // 从appdata.settings[8]获取代理设置
    var proxy = appdata.settings[8];
    if (proxy == "0") {
      type = 'system';
    } else if (proxy.isEmpty) {
      type = 'direct';
    } else {
      parseProxyString(proxy);
    }
    _hostController = TextEditingController(text: host);
    _portController = TextEditingController(text: port);
    _usernameController = TextEditingController(text: username);
    _passwordController = TextEditingController(text: password);
    super.initState();
  }

  @override
  void dispose() {
    _hostController.dispose();
    _portController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ContentDialog(
      title: "代理设置".tl,
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            RadioListTile<String>(
              title: Text("直连".tl),
              value: 'direct',
              groupValue: type,
              onChanged: (v) {
                setState(() {
                  type = v ?? type;
                });
                if (type != 'manual') {
                  appdata.settings[8] = type == 'direct' ? "" : "0";
                  appdata.writeData();
                  setNetworkProxy();
                }
              },
            ),
            RadioListTile<String>(
              title: Text("系统".tl),
              value: 'system',
              groupValue: type,
              onChanged: (v) {
                setState(() {
                  type = v ?? type;
                });
                if (type != 'manual') {
                  appdata.settings[8] = "0";
                  appdata.writeData();
                  setNetworkProxy();
                }
              },
            ),
            RadioListTile<String>(
              title: Text("手动".tl),
              value: 'manual',
              groupValue: type,
              onChanged: (v) {
                setState(() {
                  type = v ?? type;
                });
              },
            ),
            if (type == 'manual') buildManualProxy(),
          ],
        ),
      ),
    );
  }

  var formKey = GlobalKey<FormState>();

  Widget buildManualProxy() {
    return Form(
      key: formKey,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(8.0),
            child: TextFormField(
              decoration: InputDecoration(
                border: const OutlineInputBorder(),
                labelText: "主机".tl,
              ),
              controller: _hostController,
              onChanged: (v) {
                host = v.trim();
              },
              validator: (v) {
                if (v?.isEmpty ?? false) {
                  return "主机不能为空".tl;
                }
                return null;
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(8.0),
            child: TextFormField(
              decoration: InputDecoration(
                border: const OutlineInputBorder(),
                labelText: "端口".tl,
              ),
              controller: _portController,
              onChanged: (v) {
                port = v.trim();
              },
              validator: (v) {
                if (v?.isEmpty ?? true) {
                  return null;
                }
                if (int.tryParse(v!) == null) {
                  return "端口必须是数字".tl;
                }
                return null;
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(8.0),
            child: TextFormField(
              decoration: InputDecoration(
                border: const OutlineInputBorder(),
                labelText: "用户名".tl,
              ),
              controller: _usernameController,
              onChanged: (v) {
                username = v.trim();
              },
              validator: (v) {
                if ((v?.isEmpty ?? false) && password.isNotEmpty) {
                  return "用户名不能为空".tl;
                }
                return null;
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(8.0),
            child: TextFormField(
              decoration: InputDecoration(
                border: const OutlineInputBorder(),
                labelText: "密码".tl,
              ),
              controller: _passwordController,
              onChanged: (v) {
                password = v;
              },
              obscureText: true,
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(8.0),
            child: FilledButton(
              onPressed: () async {
                if (formKey.currentState?.validate() ?? false) {
                  appdata.settings[8] = toProxyStr();
                  await appdata.writeData();
                  await setNetworkProxy();
                  if (mounted) {
                    Navigator.of(context).pop();
                  }
                }
              },
              child: Text("保存".tl),
            ),
          ),
        ],
      ),
    );
  }
}



// 下载线程设置（已移至「存储、下载与同步」页，此处保留公开类供外部引用）
class DownloadThreadsSetting extends StatefulWidget {
  const DownloadThreadsSetting({super.key});

  @override
  State<DownloadThreadsSetting> createState() =>
      _DownloadThreadsSettingState();
}

class _DownloadThreadsSettingState extends State<DownloadThreadsSetting> {
  // 预定义的下载线程选项
  final List<String> threadOptions = ["1", "2", "4", "6", "8", "16"];
  int currentIndex = 2; // 默认为"4"，在数组中的索引是2

  @override
  void initState() {
    super.initState();
    // 从appdata.settings获取下载线程设置
    var savedValue = appdata.settings[79].isEmpty ? "4" : appdata.settings[79];
    // 找到当前值在选项列表中的索引
    currentIndex = threadOptions.indexOf(savedValue);
    if (currentIndex == -1) {
      // 如果保存的值不在选项中，使用默认值
      currentIndex = 2; // "4"
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: const Icon(Icons.download_outlined),
      title: Text("下载线程数".tl),
      subtitle: Slider(
        value: currentIndex.toDouble(),
        min: 0,
        max: (threadOptions.length - 1).toDouble(),
        divisions: threadOptions.length - 1,
        label: threadOptions[currentIndex],
        onChanged: (value) {
                setState(() {
                  currentIndex = value.round();
                  appdata.settings[79] = threadOptions[currentIndex];
                  appdata.updateSettings();
                });
              },
      ),
      trailing: Container(
        constraints: const BoxConstraints(minWidth: 30),
        child: Text(
          threadOptions[currentIndex],
          style: const TextStyle(fontSize: 14),
        ),
      ),
    );
  }
}
