import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic_fetch_app/core/window_chrome.dart';
import 'package:magic_fetch_app/features/window/window_title_bar.dart';
import 'package:magic_fetch_app/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('magic_fetch/window');
  final calls = <String>[];

  setUp(() {
    calls.clear();
    WindowChrome.maximized.value = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          switch (call.method) {
            case 'toggleMaximize':
              return !WindowChrome.maximized.value;
            case 'isMaximized':
              return false;
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('窗口操作经通道转发：最小化/拖动/关闭/最大化切换', () async {
    await WindowChrome.minimize();
    await WindowChrome.startDragging();
    await WindowChrome.close();
    expect(calls, ['minimize', 'startDrag', 'close']);

    await WindowChrome.toggleMaximize();
    expect(WindowChrome.maximized.value, isTrue);
    await WindowChrome.toggleMaximize();
    expect(WindowChrome.maximized.value, isFalse);
  });

  testWidgets('自定义标题栏按钮调用窗口操作并切换最大化/还原图标', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: const Scaffold(
          body: Align(
            alignment: Alignment.topRight,
            child: WindowTitleBar(),
          ),
        ),
      ),
    );
    expect(find.byIcon(Icons.remove_rounded), findsOneWidget);
    expect(find.byIcon(Icons.crop_square_rounded), findsOneWidget);
    expect(find.byIcon(Icons.close_rounded), findsOneWidget);

    await tester.tap(find.byIcon(Icons.remove_rounded));
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pump();
    expect(calls, containsAll(['minimize', 'close']));

    await tester.tap(find.byIcon(Icons.crop_square_rounded));
    await tester.pump();
    expect(WindowChrome.maximized.value, isTrue);
    expect(find.byIcon(Icons.crop_square_rounded), findsNothing);
    expect(find.byIcon(Icons.filter_none_rounded), findsOneWidget);

    await tester.tap(find.byIcon(Icons.filter_none_rounded));
    await tester.pump();
    expect(WindowChrome.maximized.value, isFalse);
    expect(find.byIcon(Icons.crop_square_rounded), findsOneWidget);
  });

  testWidgets('窗口按钮悬停有灰色底色并平滑过渡', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: const Scaffold(
          body: Align(
            alignment: Alignment.topRight,
            child: WindowTitleBar(),
          ),
        ),
      ),
    );
    final iconFinder = find.byIcon(Icons.remove_rounded);
    final containerFinder = find
        .ancestor(of: iconFinder, matching: find.byType(Container))
        .first;
    Color? colorOf() => tester.widget<Container>(containerFinder).color;
    expect(colorOf()!.a, 0);

    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await gesture.moveTo(tester.getCenter(iconFinder));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 70));
    final midAlpha = colorOf()!.a;
    expect(midAlpha, greaterThan(0));
    expect(midAlpha, lessThan(1));
    await tester.pump(const Duration(milliseconds: 120));
    final palette = buildAppTheme(Brightness.light)
        .extension<AppPalette>()!;
    expect(colorOf(), palette.line);

    await gesture.moveTo(const Offset(10, 300));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(colorOf()!.a, 0);
  });

  testWidgets('原生 maximizedChanged 通知更新最大化状态', (tester) async {
    // 清掉 outgoing mock，让模拟的原生消息送达 WindowChrome 注册的 Dart 处理器。
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    WindowChrome.attach();
    const codec = StandardMethodCodec();
    final done = Completer<void>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          'magic_fetch/window',
          codec.encodeMethodCall(const MethodCall('maximizedChanged', true)),
          (_) => done.complete(),
        );
    await done.future;
    expect(WindowChrome.maximized.value, isTrue);
  });
}
