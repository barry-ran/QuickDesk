import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/api/device_access.dart';
import 'package:quickdesk_android/controller/connect_page.dart';
import 'package:quickdesk_android/controller/home_page.dart';
import 'package:quickdesk_android/controller/host_access.dart';
import 'package:quickdesk_android/controller/local_access.dart';
import 'package:quickdesk_android/l10n/app_strings.dart';
import 'package:quickdesk_android/protocol/session_access.dart';
import 'package:quickdesk_android/protocol/signaling/lan_pair.dart';
import 'package:quickdesk_android/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _capture = bool.fromEnvironment('ANDROID_ACCESS_SCREENSHOTS');

class _FakeAccess extends DeviceAccess {
  _FakeAccess() : super('wss://example.invalid', '123456789');
  @override
  Future<AccessCapabilities> capabilities() async => AccessCapabilities.from({
        'version': 2,
        'online': true,
        'host_supported': true,
        'access_code_enabled': true,
        'password_set': true,
        'allow_requests': true,
      });
  @override
  Future<DeviceTrust?> savedTrust() async => null;
  @override
  Future<DeviceTrust?> legacyTrust() async => null;
  @override
  Future<Payload> requestJson(String method, String path,
          {Object? body,
          String? bearer,
          Duration timeout = const Duration(seconds: 10)}) async =>
      fail('No HTTP calls in the layout fixture');
}

Future<void> _fonts() async {
  if (!_capture) return;
  final regular = await File('C:/Windows/Fonts/msyh.ttc').readAsBytes();
  final bold = await File('C:/Windows/Fonts/msyhbd.ttc').readAsBytes();
  for (final family in ['Roboto', 'FixtureUI']) {
    final loader = FontLoader(family)
      ..addFont(Future.value(ByteData.sublistView(regular)))
      ..addFont(Future.value(ByteData.sublistView(bold)));
    await loader.load();
  }
  await (FontLoader('MaterialIcons')
        ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
      .load();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_fonts);
  for (final locale in AppLocale.values) {
    for (final narrow in [false, true]) {
      final width = narrow ? 320 : 390;
      final scale = narrow ? 1.35 : 1.0;
      final dark = locale == AppLocale.en;
      final label = '${locale.name}-${width}w-${(scale * 100).round()}pct';
      testWidgets('controller, request and review fit $label', (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width.toDouble(), narrow ? 700 : 844);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        SharedPreferences.setMockInitialValues({
          'connection_history': jsonEncode([
            {
              'deviceId': '987654321',
              'favorite': true,
              'name': dark ? 'Studio laptop' : '工作室笔记本',
              'lastConnectedAt': 10
            },
            {
              'deviceId': '456789123',
              'favorite': false,
              'name': dark ? 'Office' : '办公室电脑',
              'lastConnectedAt': 9
            },
          ])
        });
        L10n.locale = locale;
        final boundary = GlobalKey();
        Future<void> shot(String title) async {
          expect(tester.takeException(), isNull, reason: '$label/$title');
          if (!_capture) return;
          final target = boundary.currentContext!.findRenderObject()
              as RenderRepaintBoundary;
          await tester.runAsync(() async {
            final image = await target.toImage(pixelRatio: 1.5);
            final bytes =
                await image.toByteData(format: ui.ImageByteFormat.png);
            image.dispose();
            final dir =
                await Directory('build/access-screens').create(recursive: true);
            await File('${dir.path}/$label-$title.png')
                .writeAsBytes(bytes!.buffer.asUint8List());
          });
        }

        final base = dark ? AppTheme.dark() : AppTheme.light();
        final theme = !_capture
            ? base
            : base.copyWith(
                textTheme: base.textTheme.apply(fontFamily: 'FixtureUI'),
                filledButtonTheme: FilledButtonThemeData(
                    style: base.filledButtonTheme.style?.copyWith(
                  textStyle: WidgetStatePropertyAll(base.textTheme.labelLarge
                      ?.copyWith(
                          fontFamily: 'FixtureUI',
                          fontWeight: FontWeight.w600)),
                )),
                primaryTextTheme:
                    base.primaryTextTheme.apply(fontFamily: 'FixtureUI'),
                appBarTheme: base.appBarTheme.copyWith(
                    titleTextStyle: base.appBarTheme.titleTextStyle
                        ?.copyWith(fontFamily: 'FixtureUI')));
        await tester.pumpWidget(RepaintBoundary(
            key: boundary,
            child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: theme,
                builder: (context, child) => MediaQuery(
                    data: MediaQuery.of(context)
                        .copyWith(textScaler: TextScaler.linear(scale)),
                    child: child!),
                home: HomePage(pages: [
                  ConnectPage(accessFactory: (settings, id) => _FakeAccess()),
                  const SizedBox(),
                  const SizedBox()
                ]))));
        await tester.pumpAndSettle();
        await shot('home');
        await tester.enterText(find.byType(TextField).first, '123 456 789');
        await tester.tap(find.text(L10n.t('access.next')));
        await tester.pumpAndSettle();
        await shot('connect');
        await tester.tap(
            find.byWidgetPredicate((w) => w is DropdownButtonFormField).first);
        await tester.pumpAndSettle();
        await tester.tap(find.text(L10n.t('access.request')).last);
        await tester.pumpAndSettle();
        await shot('request');
        final context = tester.element(find.byType(ConnectPage));
        final row = {
          'name': dark ? 'Support laptop' : '支持人员的电脑',
          'ip': '192.168.1.22',
          'role': 'view',
          'trust_days': 7,
          'expires_at':
              DateTime.now().add(const Duration(seconds: 45)).toIso8601String()
        };
        unawaited(showDialog<int>(
            context: context, builder: (_) => ApprovalDialog(row: row)));
        await tester.pumpAndSettle();
        await shot('approve');
        await tester.tap(find.text(L10n.t('access.decline')));
        await tester.pumpAndSettle();
        final prompt = LanReview('192.168.1.22', '9D8AC53B72', SessionRole.view,
            1, DateTime.now().add(const Duration(seconds: 83)));
        unawaited(reviewLan(tester.element(find.byType(ConnectPage)), prompt,
            host: true));
        await tester.pumpAndSettle();
        await shot('pair');
        prompt.end();
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox());
      });
    }
  }
}
