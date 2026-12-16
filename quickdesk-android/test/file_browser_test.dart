import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/controller/remote/remote_files.dart';
import 'package:quickdesk_android/l10n/app_strings.dart';
import 'package:quickdesk_android/protocol/file_transfer.dart';
import 'package:quickdesk_android/protocol/proto/wire.dart';

import 'file_transfer_test.dart'
    show FakeFileChannel, waitUntil, emptyField, metadata, payload;

const drive = '11111111111111111111111111111111';
const directory = '22222222222222222222222222222222';
const file = '33333333333333333333333333333333';
const folder = '44444444444444444444444444444444';

Uint8List row(String id, String name, {bool isFolder = false}) =>
    lengthDelimitedField(
        5,
        concatBytes([
          lengthDelimitedField(1, id),
          lengthDelimitedField(2, name),
          varintField(3, isFolder),
          varintField(4, 123),
        ]));

Uint8List reply(int request, List<Uint8List> entries,
        {String id = '', bool last = true, bool truncated = false}) =>
    concatBytes([
      varintField(1, request),
      if (id.isNotEmpty) lengthDelimitedField(2, id),
      if (id.isNotEmpty) lengthDelimitedField(3, 'Work'),
      ...entries,
      varintField(6, last),
      varintField(7, truncated),
    ]);

void main() {
  late FileTransferManager manager;
  late Map<String, FakeFileChannel> pipes;
  setUp(() {
    pipes = {};
    manager = FileTransferManager.withChannelFactory(
        (label) async => pipes[label] = FakeFileChannel());
  });
  tearDown(() => manager.dispose());

  Future<FakeFileChannel> openFolder({bool folders = true}) async {
    manager.enableBrowser(folders: folders);
    final browser = manager.browser!;
    await waitUntil(
        () => pipes['quickdesk-file-browser']?.sent.isNotEmpty == true);
    final pipe = pipes['quickdesk-file-browser']!;
    expect(pipe.sent.single, varintField(1, 1));
    pipe.reply(reply(1, [row(drive, 'C:', isFolder: true)]));
    final root = browser.directory!.entries.single;
    expect(browser.canDownload(root), isFalse);
    browser.open(root);
    expect(pipe.sent.last,
        concatBytes([varintField(1, 2), lengthDelimitedField(2, drive)]));
    expect(browser.directory, isNull);
    pipe.reply(reply(1, []));
    pipe.reply(reply(2, [row(file, 'report.txt')], id: directory, last: false));
    expect(browser.directory, isNull);
    pipe.reply(reply(2, [row(folder, 'Reports', isFolder: true)],
        id: directory, truncated: true));
    expect(browser.directory!.truncated, isTrue);
    return pipe;
  }

  test(
      'selected channels send only the current opaque ID, including ZIP directories',
      () async {
    final pipe = await openFolder();
    final browser = manager.browser!;
    final location = browser.directory!;
    final target = await Directory.systemTemp.createTemp('qd-browser-test-');
    try {
      final source = await File('${target.path}/file.txt').writeAsString('hi');
      final upload =
          manager.enqueueUpload('file.txt', source.path, destination: location);
      expect(upload, startsWith('quickdesk-file-transfer-'));
      await waitUntil(() => (pipes[upload]?.sent.length ?? 0) >= 3);
      expect(
          pipes[upload]!.sent.first,
          lengthDelimitedField(
              1,
              concatBytes([
                lengthDelimitedField(1, 'file.txt'),
                varintField(2, 2),
                lengthDelimitedField(3, directory),
              ])));
      browser.parent();
      expect(pipe.sent.length, 2);
      pipes[upload]!.reply(emptyField(4));
      await waitUntil(() => !browser.busy);
      browser.download(location.entries, target.path);
      for (final (index, token) in [(1, file), (2, 'qd-folder:$folder')]) {
        final label = manager.tasks[index].id;
        expect(label, startsWith('quickdesk-file-transfer-'));
        await waitUntil(() => pipes[label]?.sent.isNotEmpty == true);
        final channel = pipes[label]!;
        expect(channel.sent.first,
            lengthDelimitedField(5, lengthDelimitedField(1, token)));
        channel.reply(metadata(index == 1 ? 'report.txt' : 'Reports.zip', 2));
        channel.reply(payload([80, 75]));
        channel.reply(emptyField(3));
        await waitUntil(() => channel.closed);
        expect(manager.tasks[index].status, FileTransferStatus.completed);
      }
      expect(manager.tasks.last.savedPath, endsWith('Reports.zip'));
      browser.refresh();
      pipe.reply(reply(3, [row(file, 'report.txt')], id: directory));
      expect(() => browser.download(location.entries, target.path),
          throwsStateError);
      expect(
          () => manager.enqueueUpload('file.txt', source.path,
              destination: location),
          throwsStateError);
      expect(pipes.length, 4);
    } finally {
      await target.delete(recursive: true);
    }
  });

  test(
      'rejects unsupported folders, path-like IDs and partial mismatched listings',
      () async {
    final pipe = await openFolder(folders: false);
    final browser = manager.browser!;
    expect(() => manager.enqueueDownload('ignored'), throwsStateError);
    expect(
        () => manager.enqueueUpload('report.txt', 'ignored'), throwsStateError);
    final sub = browser.directory!.entries.last;
    expect(browser.canDownload(sub), isFalse);
    expect(() => browser.download([sub], 'ignored'), throwsStateError);
    browser.open(sub);
    pipe.reply(reply(3, [row(file, 'entry')], id: directory, last: false));
    pipe.reply(reply(3, [], id: folder));
    expect(browser.failed, isTrue);
    expect(browser.directory, isNull);
    expect(pipe.closed, isTrue);
    browser.roots();
    await waitUntil(() =>
        pipes['quickdesk-file-browser']!.sent.isNotEmpty &&
        pipes['quickdesk-file-browser'] != pipe);
    pipes['quickdesk-file-browser']!
        .reply(reply(4, [row('../file', 'invalid', isFolder: true)]));
    expect(browser.failed, isTrue);
    expect(browser.directory, isNull);
  });

  testWidgets('file-only page navigates without downloading drive roots',
      (tester) async {
    manager.enableBrowser(folders: true);
    var chosen = <RemoteEntry>[];
    await tester.pumpWidget(MaterialApp(
        home: RemoteFiles(
      device: 'Fixture',
      manager: manager,
      onUpload: () {},
      onFolder: () {},
      onDownload: (entries) => chosen = entries,
      onTransfers: () {},
    )));
    final pipe = pipes['quickdesk-file-browser']!;
    pipe.reply(reply(1, [row(drive, 'C:', isFolder: true)]));
    await tester.pumpAndSettle();
    expect(find.byType(Checkbox), findsNothing);
    expect(find.byIcon(Icons.file_upload_outlined), findsNothing);
    await tester.tap(find.text('C:'));
    await tester.pump();
    pipe.reply(reply(
        2, [row(file, 'report.txt'), row(folder, 'Reports', isFolder: true)],
        id: directory));
    await tester.pumpAndSettle();
    expect(find.byType(Checkbox), findsNWidgets(2));
    expect(find.byIcon(Icons.file_upload_outlined), findsOneWidget);
    await tester.tap(find.text('report.txt'));
    await tester.tap(find.byType(Checkbox).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text(L10n.t('file.selected', {'n': 2})));
    expect(chosen.map((e) => e.name), ['report.txt', 'Reports']);
    expect(pipe.sent.length, 2);
    await tester.pumpWidget(const SizedBox());
  });
}
