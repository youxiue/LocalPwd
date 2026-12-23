import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 诊断日志：把关键事件持久化到应用私有目录，供用户复现问题后导出分析。
///
/// 仅记录生命周期、路由、锁定/遮罩等非敏感事件，
/// 严禁写入密码、密钥或解密后的内容。
class DiagLog {
  DiagLog._();
  static final DiagLog instance = DiagLog._();

  /// 单个日志文件大小上限，超过后轮转
  static const int _maxFileBytes = 2 * 1024 * 1024;

  /// 保留的历史文件数量（不含当前文件）
  static const int _maxRotatedFiles = 3;

  static const String _currentName = 'diag.log';

  Directory? _dir;
  final List<String> _buffer = [];
  Timer? _flushTimer;
  bool _flushing = false;

  /// 用于高频事件的风暴检测（key -> 最近触发时间）
  final Map<String, List<DateTime>> _burst = {};

  bool get isReady => _dir != null;

  Future<void> init() async {
    try {
      final base = await getApplicationDocumentsDirectory();
      final dir = Directory(p.join(base.path, 'diag'));
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      _dir = dir;
      _flushTimer ??=
          Timer.periodic(const Duration(seconds: 1), (_) => _flush());
      log('DIAG', '==== session start ====');
    } catch (_) {
      // 初始化失败时静默，不影响主流程
    }
  }

  /// 记录一行日志
  void log(String tag, String message) {
    final now = DateTime.now();
    final ts = '${_two(now.hour)}:${_two(now.minute)}:${_two(now.second)}'
        '.${now.millisecond.toString().padLeft(3, '0')}';
    final line = '[$ts][$tag] $message';
    if (kDebugMode) debugPrint(line);
    if (_dir == null) return;
    _buffer.add(line);
    if (_buffer.length >= 50) _flush();
  }

  /// 记录异常（含简要堆栈）
  void error(String tag, String message, [Object? err, StackTrace? st]) {
    log(tag, err == null ? message : '$message | $err');
    if (st != null) {
      final frames = st
          .toString()
          .split('\n')
          .where((l) => l.trim().isNotEmpty)
          .take(8)
          .join(' <- ');
      log(tag, 'stack: $frames');
    }
  }

  /// 统计某个高频事件：在 [window] 内达到 [threshold] 次时返回 true（调用方据此写入现场快照）
  bool trackBurst(
    String key, {
    int threshold = 4,
    Duration window = const Duration(seconds: 5),
  }) {
    final now = DateTime.now();
    final list = _burst.putIfAbsent(key, () => <DateTime>[]);
    list.add(now);
    list.removeWhere((t) => now.difference(t) > window);
    if (list.length >= threshold) {
      list.clear();
      return true;
    }
    return false;
  }

  /// 立即刷盘（导出前或退到后台时调用）
  Future<void> flush() => _flush();

  /// 返回可用于导出的日志文件（当前文件 + 轮转的历史文件）
  Future<List<File>> filesForExport() async {
    await _flush();
    final dir = _dir;
    if (dir == null) return const <File>[];
    final names = <String>[
      _currentName,
      for (var i = 1; i <= _maxRotatedFiles; i++) 'diag.$i.log',
    ];
    final result = <File>[];
    for (final name in names) {
      final file = File(p.join(dir.path, name));
      try {
        if (await file.exists() && await file.length() > 0) {
          result.add(file);
        }
      } catch (_) {
        // 单个文件读取失败忽略
      }
    }
    return result;
  }

  Future<void> _flush() async {
    final dir = _dir;
    if (dir == null || _flushing || _buffer.isEmpty) return;
    _flushing = true;
    final lines = List<String>.from(_buffer);
    _buffer.clear();
    try {
      final file = File(p.join(dir.path, _currentName));
      if (await file.exists() && await file.length() > _maxFileBytes) {
        await _rotate();
      }
      await file.writeAsString('${lines.join('\n')}\n',
          mode: FileMode.append, flush: false);
    } catch (_) {
      // 写入失败忽略，避免日志本身影响业务
    } finally {
      _flushing = false;
    }
  }

  Future<void> _rotate() async {
    final dir = _dir;
    if (dir == null) return;
    final oldest = File(p.join(dir.path, 'diag.$_maxRotatedFiles.log'));
    if (await oldest.exists()) await oldest.delete();
    for (var i = _maxRotatedFiles - 1; i >= 1; i--) {
      final src = File(p.join(dir.path, 'diag.$i.log'));
      if (await src.exists()) {
        await src.rename(p.join(dir.path, 'diag.${i + 1}.log'));
      }
    }
    final current = File(p.join(dir.path, _currentName));
    if (await current.exists()) {
      await current.rename(p.join(dir.path, 'diag.1.log'));
    }
  }

  static String _two(int v) => v < 10 ? '0$v' : '$v';
}
