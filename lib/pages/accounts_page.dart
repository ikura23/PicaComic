import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/ui_mode.dart';
import 'package:pica_comic/utils/translations.dart';
import 'package:pica_comic/pages/webview.dart';
import 'package:pica_comic/foundation/js_engine.dart';
import 'package:pica_comic/utils/app_url_launcher.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' show CookieManager, WebUri;

Future<void> _showLoginFailure(
    BuildContext context, String? source, String? message) async {
  final text = message ?? '登录失败，请检查网络和账号信息';
  if (source == 'copy_manga' &&
      (text.contains('Invalid status code: 210') ||
          RegExp(r'"code"\s*:\s*210(?!\d)').hasMatch(text))) {
    await _showCopy210RepairDialog(context, text);
  } else {
    showToast(message: text);
  }
}

Future<void> _showCopy210RepairDialog(BuildContext context, String message) {
  return showDialog<void>(
    context: context,
    builder: (dialogContext) => Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: NetworkError(
            message: message,
            withAppbar: false,
            onCopyRepairComplete: () => Navigator.of(dialogContext).pop(),
          ),
        ),
      ),
    ),
  );
}

class AccountsPageLogic extends StateController {
  final _reLogin = <String, bool>{};
}

class AccountsPage extends StatelessWidget {
  const AccountsPage({super.key});

  AccountsPageLogic get logic => StateController.find<AccountsPageLogic>();

  @override
  Widget build(BuildContext context) {
    var body = StateBuilder<AccountsPageLogic>(
      init: AccountsPageLogic(),
      builder: (logic) {
        Widget body = CustomScrollView(
          slivers: [
            SliverList(
              delegate: SliverChildListDelegate(
                buildContent(context).toList(),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.only(bottom: context.padding.bottom),
            )
          ],
        );
        if (App.isFluent) {
          return Material(
            type: MaterialType.transparency,
            child: body,
          );
        }
        return body;
      },
    );

    if (PopupIndicatorWidget.maybeOf(context) != null) {
      return PopUpWidgetScaffold(title: "账号管理".tl, body: body);
    } else {
      return Scaffold(
        appBar: AppBar(
          title: Text("账号管理".tl),
        ),
        body: body,
      );
    }
  }

  Iterable<Widget> buildContent(BuildContext context) sync* {
    var sources =
        ComicSource.sources.where((element) => element.account != null);
    if (sources.isEmpty) return;

    for (var element in sources) {
      final bool logged = element.isLogin;
      yield Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Text(
          element.name.tl,
          style: const TextStyle(fontSize: 20),
        ),
      );
      if (!logged) {
        yield ListTile(
          title: Text("登录".tl),
          onTap: () async {
            if (element.account!.onLogin != null) {
              await element.account!.onLogin!(context);
            }
            if (element.account!.login != null && context.mounted) {
              await context.to(
                () => _LoginPage(
                  login: element.account!.login!,
                  loginWebsite: element.account!.loginWebsite,
                  registerWebsite: element.account!.registerWebsite,
                  source: element,
                ),
              );
              element.saveData();
            }
            logic.update();
            StateController.findOrNull(tag: "me_page_accounts")?.update();
          },
        );
      }
      if (logged) {
        for (var item in element.account!.infoItems) {
          if (item.builder != null) {
            yield item.builder!(context);
          } else {
            yield ListTile(
              title: Text(item.title.tl),
              subtitle: item.data == null ? null : Text(item.data!()),
              onTap: item.onTap,
            );
          }
        }
        if (element.account!.allowReLogin) {
          bool loading = logic._reLogin[element.key] == true;
          yield ListTile(
            title: Text("重新登录".tl),
            subtitle: Text("如果登录失效点击此处".tl),
            onTap: () async {
              if (logic._reLogin[element.key] == true) return;
              final account = element.data['account'];
              final login = element.account?.login;
              if (login == null || account is! List || account.length < 2 ||
                  account[0] is! String || account[1] is! String) {
                showToast(message: '请通过登录页面重新登录');
                return;
              }
              logic._reLogin[element.key] = true;
              logic.update();
              try {
                final res = await login(account[0], account[1]);
                if (!context.mounted) return;
                if (res.error || res.dataOrNull != true) {
                  await _showLoginFailure(context, element.key, res.errorMessage);
                } else {
                  await element.saveDataAfterLoginSuccess();
                  showToast(message: "重新登录成功".tl);
                }
              } catch (_) {
                if (context.mounted) showToast(message: '重新登录失败，请稍后重试');
              } finally {
                logic._reLogin.remove(element.key);
                if (context.mounted) logic.update();
                StateController.findOrNull(tag: "me_page_accounts")?.update();
              }
            },
            trailing: loading
                ? const SizedBox.square(
                    dimension: 24,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                    ),
                  )
                : const Icon(Icons.refresh),
          );
        }
        yield ListTile(
          title: Text("退出登录".tl),
          onTap: () async {
            element.data["account"] = null;
            element.account?.logout();
            element.saveData();
            // 清除 WebView 的所有 cookies，防止网页登录时自动使用旧凭证
            try {
              var cookieManager = CookieManager.instance();
              await cookieManager.deleteAllCookies();
            } catch (_) {}
            logic.update();
            StateController.findOrNull(tag: "me_page_accounts")?.update();
          },
          trailing: const Icon(Icons.logout),
        );
      }
      yield const Divider();
    }
  }

  void setClipboard(String text) {
    Clipboard.setData(ClipboardData(text: text));
    showToast(message: "已复制".tl, icon: const Icon(Icons.check));
  }
}

class _LoginPage extends StatefulWidget {
  const _LoginPage({required this.login, this.loginWebsite, this.registerWebsite, this.source});

  final LoginFunction login;

  final String? loginWebsite;

  final String? registerWebsite;

  final ComicSource? source;

  @override
  State<_LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<_LoginPage> {
  String username = "";
  String password = "";
  bool loading = false;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: Appbar(
        title: Text("登录".tl),
      ),
      body: Column(children: [
        const Spacer(),
        TextField(
          decoration: InputDecoration(
            labelText: "用户名".tl,
            border: const OutlineInputBorder(),
          ),
          onChanged: (s) {
            username = s;
          },
        ),
        const SizedBox(height: 16),
        TextField(
          decoration: InputDecoration(
            labelText: "密码".tl,
            border: const OutlineInputBorder(),
          ),
          obscureText: true,
          onChanged: (s) {
            password = s;
          },
          onSubmitted: (s) => login(),
        ),
        const SizedBox(height: 32),
        Button.filled(
          isLoading: loading,
          onPressed: login,
          child: Text("继续".tl),
        ),
        const SizedBox(height: 16),
        if ((widget.loginWebsite != null || widget.source != null) &&
            widget.source?.key != "copy_manga" && widget.source?.key != "htmanga" && widget.source?.key != "picacg"
)
          TextButton(
            onPressed: loginWithWebview,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text("通过网页登录".tl),
                const SizedBox(width: 4),
                const Icon(
                  Icons.open_in_browser,
                  size: 16,
                ),
              ],
            ),
          ),
        const Spacer(),
        if (widget.registerWebsite != null)
          TextButton(
            onPressed: () =>
                AppUrlLauncher.launchExternalUrl(widget.registerWebsite!),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text("注册".tl),
                const SizedBox(width: 4),
                const Icon(
                  Icons.open_in_new,
                  size: 16,
                ),
              ],
            ),
          ),
        if (UiMode.m1(context))
          SizedBox(
            height: MediaQuery.of(context).padding.bottom,
          ),
      ]).paddingLeft(32).paddingRight(32).paddingBottom(16),
    );
  }

  Future<void> login() async {
    if (loading) return;
    if (username.isEmpty || password.isEmpty) {
      showToast(message: "不能为空".tl, icon: const Icon(Icons.error_outline));
      return;
    }
    setState(() {
      loading = true;
    });
    try {
      final value = await widget.login(username, password);
      if (!mounted) return;
      if (value.error || value.dataOrNull != true) {
        await _showLoginFailure(context, widget.source?.key, value.errorMessage);
        return;
      }
      if (widget.source != null) {
        await widget.source!.saveDataAfterLoginSuccess();
        if (!mounted) return;
      }
      showToast(message: "登录成功".tl, icon: const Icon(Icons.check));
      StateController.findOrNull(tag: "me_page_accounts")?.update();
      context.pop();
    } catch (_) {
      if (mounted) showToast(message: '登录失败，请稍后重试');
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  void loginWithWebview() async {
    String? loginUrl = widget.loginWebsite;
    if (loginUrl == null && widget.source != null) {
      try {
        var apiUrl = JsEngine().runCode(
          "ComicSource.sources.${widget.source!.key}.apiUrl",
        );
        if (apiUrl is String && apiUrl.isNotEmpty) {
          loginUrl = "$apiUrl/web/login";
        }
      } catch (_) {}
    }
    if (loginUrl == null) return;
    var url = loginUrl;
    bool success = false;
    bool cookiesCleared = false;

    void checkLogin(controller) async {
      if (success) return;
      try {
        var cookieManager = CookieManager.instance();
        var cookies = await cookieManager.getCookies(url: WebUri(url));
        for (var cookie in cookies) {
          if (cookie.name == 'token' && cookie.value.isNotEmpty) {
            success = true;
            if (widget.source != null) {
              try {
                JsEngine().runCode(
                  "ComicSource.sources.${widget.source!.key}.saveData('token', ${jsonEncode(cookie.value)})",
                );
              } catch (_) {}
              widget.source!.data['account'] = 'ok';
              try {
                await widget.source!.saveDataAfterLoginSuccess();
              } catch (_) {
                success = false;
                return;
              }
            }
            showToast(message: "登录成功".tl, icon: const Icon(Icons.check));
            StateController.findOrNull(tag: "me_page_accounts")?.update();
            if (mounted) {
              Navigator.of(context).pop();
            }
            break;
          }
        }
      } catch (_) {}
    }

    if (App.isLinux) {
      if (!await DesktopWebview.isAvailable()) {
        showToast(message: "不支持".tl);
        return;
      }
      var webview = DesktopWebview(
        initialUrl: url,
        onTitleChange: (currentUrl, wv) async {
          if (success) return;
          var cookies = await wv.getCookies(url);
          if (cookies.containsKey('token')) {
            success = true;
            if (widget.source != null) {
              try {
                JsEngine().runCode(
                  "ComicSource.sources.${widget.source!.key}.saveData('token', ${jsonEncode(cookies['token'])})",
                );
              } catch (_) {}
              widget.source!.data['account'] = 'ok';
              try {
                await widget.source!.saveDataAfterLoginSuccess();
              } catch (_) {
                success = false;
                return;
              }
            }
            wv.close();
            showToast(message: "登录成功".tl, icon: const Icon(Icons.check));
            StateController.findOrNull(tag: "me_page_accounts")?.update();
            if (mounted) {
              Navigator.of(context).pop();
            }
          }
        },
      );
      webview.open();
    } else {
      // 使用桌面版 User-Agent，防止移动端跳转到 H5 页面
      const desktopUserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';
      await context.to(() => AppWebview(
        initialUrl: url,
        userAgent: desktopUserAgent,
        onTitleChange: (title, controller) {
          checkLogin(controller);
        },
        onLoadStop: (controller) async {
          // 首次加载页面时清除 cookies，确保登录页面是干净的状态
          if (!cookiesCleared) {
            cookiesCleared = true;
            try {
              await controller.evaluateJavascript(source: '''
                (function() {
                  var cookies = document.cookie.split(";");
                  for (var i = 0; i < cookies.length; i++) {
                    var cookie = cookies[i].trim();
                    if (!cookie) continue;
                    var eqPos = cookie.indexOf("=");
                    var name = eqPos > -1 ? cookie.substr(0, eqPos) : cookie;
                    // 尝试多种方式删除 cookie
                    document.cookie = name + "=;expires=Thu, 01 Jan 1970 00:00:00 GMT;path=/";
                    document.cookie = name + "=;expires=Thu, 01 Jan 1970 00:00:00 GMT;path=/;domain=" + location.hostname;
                    var domainParts = location.hostname.split('.');
                    if (domainParts.length > 1) {
                      var rootDomain = domainParts.slice(-2).join('.');
                      document.cookie = name + "=;expires=Thu, 01 Jan 1970 00:00:00 GMT;path=/;domain=." + rootDomain;
                    }
                  }
                  return document.cookie === "" ? "cleared" : "has_cookies";
                })();
              ''');
              // 清除 cookies 后刷新页面，确保服务器看到干净的请求
              await controller.reload();
              return;
            } catch (_) {}
          }
          checkLogin(controller);
        },
      ));
    }
  }
}
