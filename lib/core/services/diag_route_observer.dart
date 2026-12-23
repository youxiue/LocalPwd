import 'package:flutter/widgets.dart';
import 'package:get/get.dart';

import 'diag_log.dart';

/// 路由观察者：把每次路由变更写入诊断日志。
/// 锁定/解锁的跳转竞态往往表现为同一时间窗内反复 push/pop 解锁页。
class DiagRouteObserver extends GetObserver {
  @override
  void didPush(Route route, Route? previousRoute) {
    DiagLog.instance
        .log('ROUTE', 'push ${_name(route)} (prev=${_name(previousRoute)})');
    _checkStorm();
    super.didPush(route, previousRoute);
  }

  @override
  void didPop(Route route, Route? previousRoute) {
    DiagLog.instance
        .log('ROUTE', 'pop ${_name(route)} (prev=${_name(previousRoute)})');
    _checkStorm();
    super.didPop(route, previousRoute);
  }

  @override
  void didReplace({Route? newRoute, Route? oldRoute}) {
    DiagLog.instance.log(
        'ROUTE', 'replace ${_name(newRoute)} (old=${_name(oldRoute)})');
    _checkStorm();
    super.didReplace(newRoute: newRoute, oldRoute: oldRoute);
  }

  @override
  void didRemove(Route route, Route? previousRoute) {
    DiagLog.instance
        .log('ROUTE', 'remove ${_name(route)} (prev=${_name(previousRoute)})');
    _checkStorm();
    super.didRemove(route, previousRoute);
  }

  /// 5 秒内路由变更达到 4 次即视为异常风暴，写入现场快照
  void _checkStorm() {
    if (DiagLog.instance.trackBurst('route.change')) {
      DiagLog.instance.log('BURST',
          'route change storm! current=${Get.currentRoute} '
          'previous=${Get.previousRoute}');
    }
  }

  String _name(Route? route) =>
      route?.settings.name ?? route.runtimeType.toString();
}
