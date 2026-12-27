import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// 自定义标题栏与原生窗口（Windows runner）之间的桥接。
///
/// 原生侧通道名 `magic_fetch/window`：接收 minimize / toggleMaximize / close /
/// startDrag / isMaximized 调用，并在窗口最大/还原时主动发送 `maximizedChanged`。
/// 测试或非 Windows 环境没有原生实现时静默忽略。
class WindowChrome {
  WindowChrome._();

  static const MethodChannel _channel = MethodChannel('magic_fetch/window');

  /// 当前窗口是否最大化（用于切换最大化/还原按钮图标）。
  static final ValueNotifier<bool> maximized = ValueNotifier<bool>(false);

  static bool _attached = false;

  /// 注册原生事件监听并同步一次最大化状态；可重复调用。
  static void attach() {
    if (_attached) return;
    _attached = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'maximizedChanged' && call.arguments is bool) {
        maximized.value = call.arguments as bool;
      }
      return null;
    });
    unawaited(_refreshMaximized());
  }

  static Future<void> minimize() => _invoke('minimize');

  static Future<void> close() => _invoke('close');

  static Future<void> startDragging() => _invoke('startDrag');

  static Future<void> toggleMaximize() async {
    try {
      final result = await _channel.invokeMethod<bool>('toggleMaximize');
      if (result != null) maximized.value = result;
    } on Exception {
      // 测试环境或非 Windows 平台无原生实现。
    }
  }

  static Future<void> _refreshMaximized() async {
    try {
      final result = await _channel.invokeMethod<bool>('isMaximized');
      if (result != null) maximized.value = result;
    } on Exception {
      // 测试环境或非 Windows 平台无原生实现。
    }
  }

  static Future<void> _invoke(String method) async {
    try {
      await _channel.invokeMethod<void>(method);
    } on Exception {
      // 测试环境或非 Windows 平台无原生实现。
    }
  }
}
