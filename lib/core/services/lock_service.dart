import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';

import '../constants/app_constants.dart';
import 'auth_service.dart';
import 'clipboard_service.dart';
import 'diag_log.dart';

/// 自动锁定服务：监控 App 生命周期，超时自动锁定 + 遮罩
class LockService with WidgetsBindingObserver {
  LockService._();
  static final LockService instance = LockService._();

  static const _channel = MethodChannel('com.localpwd.local_pwd/secure');

  final _auth = AuthService.instance;
  Timer? _lockTimer;
  Timer? _maskTimer;
  DateTime? _pausedTime;

  /// 定时器代次：回到前台或锁定时递增，
  /// 用于丢弃仍在异步读取配置过程中的过期定时任务（防止回前台后误锁定）
  int _timerEpoch = 0;

  /// 遮罩可见性（退后台时显示，回前台时隐藏）
  final isMasked = false.obs;

  void init() {
    WidgetsBinding.instance.addObserver(this);
    // 监听原生锁屏广播，锁屏后立即要求重新解锁
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'onScreenLocked':
        DiagLog.instance.log(
            'NATIVE', 'onScreenLocked (lifecycle=${WidgetsBinding.instance.lifecycleState})');
        lockNow();
        break;
      case 'nativeLifecycle':
        final state = call.arguments as String? ?? 'unknown';
        DiagLog.instance.log('NATIVE', 'lifecycle=$state');
        if (DiagLog.instance
            .trackBurst('native.lifecycle', threshold: 8, window: const Duration(seconds: 5))) {
          DiagLog.instance.log('BURST', 'native lifecycle storm! last=$state');
        }
        break;
    }
    return null;
  }

  /// 遮罩状态变更的唯一入口：统一记录日志并做翻转风暴检测
  void _setMasked(bool value, String source) {
    if (isMasked.value == value) return;
    isMasked.value = value;
    DiagLog.instance.log(
        'MASK',
        'mask=$value (src=$source) route=${Get.currentRoute} '
        'lifecycle=${WidgetsBinding.instance.lifecycleState} '
        'paused=${_pausedTime != null} epoch=$_timerEpoch');
    if (DiagLog.instance
        .trackBurst('mask.flip', threshold: 6, window: const Duration(seconds: 5))) {
      DiagLog.instance.log(
          'BURST',
          'mask flip storm! route=${Get.currentRoute} mask=$value '
          'paused=${_pausedTime != null} epoch=$_timerEpoch '
          'lifecycle=${WidgetsBinding.instance.lifecycleState}');
    }
  }

  /// 手机锁屏或超时时立即锁定：清空密钥/剪贴板并跳转到解锁页
  void lockNow() {
    DiagLog.instance.log(
        'LOCK', 'lockNow (lifecycle=${WidgetsBinding.instance.lifecycleState})');
    _lockAndRoute();
  }

  /// 锁定应用的唯一入口：清密钥、清剪贴板、跳转解锁页
  void _lockAndRoute() {
    DiagLog.instance.log(
        'LOCK',
        '_lockAndRoute enter route=${Get.currentRoute} '
        'lifecycle=${WidgetsBinding.instance.lifecycleState}');
    _timerEpoch++; // 使挂起的定时任务全部失效
    _lockTimer?.cancel();
    _lockTimer = null;
    _maskTimer?.cancel();
    _pausedTime = null;
    _auth.lock();
    ClipboardService.instance.clear();
    _setMasked(false, 'lockAndRoute');
    try {
      if (Get.currentRoute != AppConstants.routeUnlock) {
        DiagLog.instance.log('LOCK', 'navigate -> ${AppConstants.routeUnlock}');
        Get.offAllNamed(AppConstants.routeUnlock);
      } else {
        DiagLog.instance.log('LOCK', 'already on unlock page, skip nav');
      }
    } catch (e, st) {
      DiagLog.instance.error('LOCK', 'navigate failed', e, st);
      // 导航上下文不可用时忽略
    }
  }

  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _channel.setMethodCallHandler(null);
    _lockTimer?.cancel();
    _maskTimer?.cancel();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    DiagLog.instance.log(
        'LIFECYCLE',
        '$state route=${Get.currentRoute} mask=${isMasked.value} '
        'paused=${_pausedTime != null} epoch=$_timerEpoch');
    // 一次正常的前后台往返会产生约 6 次生命周期事件，故阈值取 8 以免误报
    if (DiagLog.instance
        .trackBurst('lifecycle', threshold: 8, window: const Duration(seconds: 5))) {
      DiagLog.instance.log('BURST', 'lifecycle storm! last=$state');
    }
    switch (state) {
      case AppLifecycleState.inactive:
        // 延迟 200ms 显示遮罩，避免对话框/键盘导致的闪烁
        _maskTimer?.cancel();
        _maskTimer = Timer(const Duration(milliseconds: 200), () {
          _setMasked(true, 'maskTimer(inactive)');
        });
        break;
      case AppLifecycleState.paused:
        _maskTimer?.cancel();
        _setMasked(true, 'paused');
        _pausedTime = DateTime.now();
        DiagLog.instance.flush();
        _startLockTimer();
        break;
      case AppLifecycleState.resumed:
        // 递增代次：使后台期间尚未完成配置读取的过期定时任务失效，
        // 否则回到前台后会突然弹出一个迟到的锁定（表现为"用着用着要求重新验证"）
        _timerEpoch++;
        _maskTimer?.cancel();
        _lockTimer?.cancel();
        _lockTimer = null;
        if (_pausedTime != null) {
          _checkLockTime();
        } else {
          // 仅对话框/键盘/生物识别弹窗导致的 inactive → resumed，无需解锁
          _setMasked(false, 'resumed(noPause)');
        }
        break;
      default:
        break;
    }
  }

  void _startLockTimer() {
    final epoch = _timerEpoch;
    _auth.getAutoLockMinutes().then((minutes) {
      _scheduleLockTimer(epoch, Duration(minutes: minutes));
    }).catchError((_) {
      // 读取配置失败时使用默认值
      _scheduleLockTimer(
          epoch, Duration(minutes: AppConstants.defaultAutoLockMinutes));
    });
  }

  /// 仅当代次未变化（期间没有回前台/锁定）时才真正挂上定时器，
  /// 且回调触发时应用必须仍处于后台，避免在前台使用中误锁定
  void _scheduleLockTimer(int epoch, Duration duration) {
    if (epoch != _timerEpoch) {
      DiagLog.instance.log(
          'TIMER', 'lockTimer skipped (stale epoch=$epoch vs $_timerEpoch)');
      return;
    }
    DiagLog.instance.log(
        'TIMER', 'lockTimer scheduled in ${duration.inSeconds}s (epoch=$epoch)');
    _lockTimer = Timer(duration, () {
      DiagLog.instance.log(
          'TIMER',
          'lockTimer FIRED (epoch=$epoch vs $_timerEpoch, '
          'lifecycle=${WidgetsBinding.instance.lifecycleState})');
      if (epoch != _timerEpoch) return;
      final state = WidgetsBinding.instance.lifecycleState;
      if (state != AppLifecycleState.paused) return;
      lockNow();
    });
  }

  void _checkLockTime() async {
    if (_pausedTime == null) return;
    try {
      final minutes = await _auth.getAutoLockMinutes();
      final elapsed = DateTime.now().difference(_pausedTime!);
      DiagLog.instance.log('LOCK',
          'checkLockTime elapsed=${elapsed.inSeconds}s limit=${minutes * 60}s');
      if (elapsed.inMinutes >= minutes) {
        _lockAndRoute();
        await Future.delayed(const Duration(milliseconds: 100));
      }
      _pausedTime = null;
      _setMasked(false, 'checkLockTime');
    } catch (e, st) {
      DiagLog.instance.error('LOCK', 'checkLockTime failed', e, st);
      _pausedTime = null;
      _setMasked(false, 'checkLockTime(error)');
    }
  }
}
