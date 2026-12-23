import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';

import 'app/app.dart';
import 'core/services/diag_log.dart';

void main() {
  runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();

    // 初始化诊断日志（持久化到应用私有目录，便于事后导出）
    await DiagLog.instance.init();

    // 捕获未处理的框架异常
    FlutterError.onError = (details) {
      DiagLog.instance.error(
        'FLUTTER_ERROR',
        details.exceptionAsString(),
        details.exception,
        details.stack,
      );
      FlutterError.presentError(details);
    };

    // 捕获引擎层未处理异常（如平台通道异常）
    PlatformDispatcher.instance.onError = (error, stack) {
      DiagLog.instance.error('UNCAUGHT', '$error', error, stack);
      return true;
    };

    runApp(const LocalPwdApp());
  }, (error, stack) {
    DiagLog.instance.error('ZONE', '$error', error, stack);
  });
}
