import 'dart:async';
import 'dart:isolate';
import 'package:flutter/services.dart';
import 'package:pica_comic/foundation/js_engine.dart';
import 'package:pica_comic/foundation/log.dart';

class JSPool {
  static const int _maxInstances = 4;
  final List<IsolateJsEngine> _instances = [];
  Future<Uint8List>? _initTask;

  static final JSPool _singleton = JSPool._internal();
  factory JSPool() {
    return _singleton;
  }
  JSPool._internal();

  Future<Uint8List> _loadScript() async {
    try {
      final data = await rootBundle.load("assets/init.js");
      return Uint8List.sublistView(data);
    } catch (_) {
      _initTask = null;
      rethrow;
    }
  }

  void releaseIdle() {
    _instances.removeWhere((worker) {
      if (worker.pendingTasks != 0) return false;
      worker.close();
      return true;
    });
  }

  Future<dynamic> execute(String jsFunction, List<dynamic> args) async {
    final data = await (_initTask ??= _loadScript());
    _instances.removeWhere((worker) => worker.isClosed);
    IsolateJsEngine? selected;
    for (final worker in _instances) {
      if (selected == null || worker.pendingTasks < selected.pendingTasks) {
        selected = worker;
      }
    }
    if (selected == null ||
        (selected.pendingTasks > 0 && _instances.length < _maxInstances)) {
      selected = IsolateJsEngine(data);
      _instances.add(selected);
    }
    return selected.execute(jsFunction, args);
  }
}

class _IsolateJsEngineInitParam {
  final SendPort sendPort;

  final Uint8List jsInit;

  _IsolateJsEngineInitParam(this.sendPort, this.jsInit);
}

class IsolateJsEngine {
  Isolate? _isolate;

  final _ready = Completer<SendPort?>();
  final _receivePort = ReceivePort();
  int _starting = 0;
  bool get isClosed => _isClosed;

  int _counter = 0;
  final Map<int, Completer<dynamic>> _tasks = {};

  bool _isClosed = false;

  int get pendingTasks => _tasks.length + _starting;

  IsolateJsEngine(Uint8List jsInit) {
    _receivePort.listen(_onMessage);
    unawaited(_spawn(jsInit));
  }

  Future<void> _spawn(Uint8List jsInit) async {
    try {
      final port = _receivePort.sendPort;
      final isolate = await Isolate.spawn(
        _run,
        _IsolateJsEngineInitParam(port, jsInit),
        onExit: port,
        onError: port,
      );
      if (_isClosed) {
        isolate.kill(priority: Isolate.immediate);
      } else {
        _isolate = isolate;
      }
    } catch (error) {
      close(error);
    }
  }

  void _onMessage(dynamic message) {
    if (_isClosed) return;
    if (message is SendPort) {
      _ready.complete(message);
    } else if (message is TaskResult) {
      final completer = _tasks.remove(message.id);
      if (completer != null) {
        if (message.error != null) {
          completer.completeError(message.error!);
        } else {
          completer.complete(message.result);
        }
      }
    } else {
      final error = message is Exception ? message : StateError('脚本处理任务已退出');
      Log.error("IsolateJsEngine", error.toString());
      close(error);
    }
  }

  static void _run(_IsolateJsEngineInitParam params) async {
    var sendPort = params.sendPort;
    final port = ReceivePort();
    final engine = JsEngine();
    try {
      JsEngine.cacheJsInit(params.jsInit);
      await engine.init();
      sendPort.send(port.sendPort);
    } catch (e, s) {
      port.close();
      sendPort.send(Exception("Failed to initialize JS engine: $e\n$s"));
      return;
    }
    await for (final message in port) {
      if (message is Task) {
        try {
          final jsFunc = engine.runCode(message.jsFunction);
          if (jsFunc is! JSInvokable) {
            throw Exception(
              "The provided code does not evaluate to a function.",
            );
          }
          try {
            final result = jsFunc.invoke(message.args);
            sendPort.send(TaskResult(message.id, result, null));
          } finally {
            jsFunc.free();
          }
        } catch (e) {
          sendPort.send(TaskResult(message.id, null, e.toString()));
        }
      }
    }
  }

  Future<dynamic> execute(String jsFunction, List<dynamic> args) async {
    _starting++;
    final SendPort? port;
    try {
      port = await _ready.future.timeout(const Duration(seconds: 30));
    } on TimeoutException catch (error) {
      close(error);
      rethrow;
    } finally {
      _starting--;
    }
    if (_isClosed || port == null) throw StateError('脚本处理任务已关闭');
    final id = _counter++;
    final result = Completer<dynamic>();
    _tasks[id] = result;
    try {
      port.send(Task(id, jsFunction, args));
      return await result.future.timeout(const Duration(minutes: 2));
    } on TimeoutException catch (error) {
      _tasks.remove(id);
      close(error);
      rethrow;
    } finally {
      _tasks.remove(id);
    }
  }

  void close([Object? reason]) {
    if (_isClosed) return;
    _isClosed = true;
    if (!_ready.isCompleted) _ready.complete(null);
    _receivePort.close();
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    for (final pending in _tasks.values) {
      pending.completeError(reason ?? StateError('脚本处理任务已关闭'));
    }
    _tasks.clear();
  }
}

class Task {
  final int id;
  final String jsFunction;
  final List<dynamic> args;

  const Task(this.id, this.jsFunction, this.args);
}

class TaskResult {
  final int id;
  final Object? result;
  final String? error;

  const TaskResult(this.id, this.result, this.error);
}
