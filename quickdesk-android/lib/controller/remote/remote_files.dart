import 'package:flutter/material.dart';

import '../../l10n/app_strings.dart';
import '../../protocol/file_transfer.dart';

/// File-only sessions use the current host listing as the transfer boundary.
class RemoteFiles extends StatefulWidget {
  const RemoteFiles({
    super.key,
    required this.device,
    required this.manager,
    required this.onUpload,
    required this.onFolder,
    required this.onDownload,
    required this.onTransfers,
  });

  final String device;
  final FileTransferManager manager;
  final VoidCallback onUpload;
  final VoidCallback onFolder;
  final ValueChanged<List<RemoteEntry>> onDownload;
  final VoidCallback onTransfers;

  @override
  State<RemoteFiles> createState() => _RemoteFilesState();
}

class _RemoteFilesState extends State<RemoteFiles> {
  final _selected = <RemoteEntry>{};

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: widget.manager,
        builder: (context, _) {
          final browser = widget.manager.browser;
          if (browser == null) return const SizedBox.shrink();
          final directory = browser.directory;
          final rows = directory?.entries ?? const <RemoteEntry>[];
          final busy = browser.busy;
          final canSend = !busy && directory != null && !directory.isRoot;
          final chosen = rows.where(_selected.contains).toList();
          final tasks = widget.manager.tasks;
          return Scaffold(
            appBar: AppBar(
              title: Text(widget.device),
              actions: [
                IconButton(
                  tooltip: L10n.t('file.transfers'),
                  onPressed: widget.onTransfers,
                  icon: Badge.count(
                    count: tasks.length,
                    isLabelVisible: tasks.isNotEmpty,
                    child: const Icon(Icons.swap_vert),
                  ),
                ),
              ],
            ),
            body: SafeArea(
                child: Column(children: [
              Row(children: [
                IconButton(
                  tooltip: L10n.t('file.parent'),
                  icon: const Icon(Icons.arrow_upward),
                  onPressed: canSend
                      ? () {
                          _selected.clear();
                          browser.parent();
                        }
                      : null,
                ),
                Expanded(
                    child: Text(
                        directory == null || directory.isRoot
                            ? L10n.t('file.roots')
                            : directory.name,
                        overflow: TextOverflow.ellipsis)),
                IconButton(
                  tooltip: L10n.t('account.refresh'),
                  icon: const Icon(Icons.refresh),
                  onPressed: busy || browser.loading
                      ? null
                      : () {
                          _selected.clear();
                          browser.refresh();
                        },
                ),
              ]),
              if (browser.loading) const LinearProgressIndicator(),
              if (busy || directory?.truncated == true)
                Padding(
                    padding: const EdgeInsets.all(8),
                    child: Text(L10n.t(
                        busy ? 'file.navigationPaused' : 'file.truncated'))),
              Expanded(
                  child: browser.failed
                      ? Center(
                          child: TextButton.icon(
                              onPressed: browser.roots,
                              icon: const Icon(Icons.refresh),
                              label: Text(L10n.t('file.retryBrowse'))))
                      : rows.isEmpty && !browser.loading
                          ? Center(child: Text(L10n.t('file.empty')))
                          : ListView.builder(
                              key: ObjectKey(directory),
                              itemCount: rows.length,
                              itemBuilder: (context, index) {
                                final row = rows[index];
                                final selected = _selected.contains(row);
                                void toggle() {
                                  if (busy || !browser.canDownload(row)) return;
                                  if (!selected && chosen.length >= 256) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(
                                            content:
                                                Text(L10n.t('file.limit'))));
                                    return;
                                  }
                                  setState(() => selected
                                      ? _selected.remove(row)
                                      : _selected.add(row));
                                }

                                return ListTile(
                                  enabled: !busy,
                                  leading: Icon(row.folder
                                      ? Icons.folder_outlined
                                      : Icons.insert_drive_file_outlined),
                                  title: Text(row.name,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis),
                                  subtitle: !row.folder
                                      ? Text('${row.size} B')
                                      : browser.canDownload(row)
                                          ? Text(L10n.t('file.asZip'))
                                          : null,
                                  selected: selected,
                                  onTap: busy
                                      ? null
                                      : row.folder
                                          ? () {
                                              _selected.clear();
                                              browser.open(row);
                                            }
                                          : toggle,
                                  trailing: browser.canDownload(row)
                                      ? Checkbox(
                                          value: selected,
                                          onChanged:
                                              busy ? null : (_) => toggle())
                                      : const Icon(Icons.chevron_right),
                                );
                              },
                            )),
              if (directory != null && !directory.isRoot)
                Padding(
                    padding: const EdgeInsets.all(8),
                    child: Row(children: [
                      IconButton(
                          tooltip: L10n.t('file.upload'),
                          onPressed: canSend ? widget.onUpload : null,
                          icon: const Icon(Icons.file_upload_outlined)),
                      IconButton(
                          tooltip: L10n.t('file.folder'),
                          onPressed: canSend ? widget.onFolder : null,
                          icon: const Icon(Icons.folder_zip_outlined)),
                      Expanded(
                          child: FilledButton.icon(
                        onPressed: !canSend || chosen.isEmpty
                            ? null
                            : () {
                                widget.onDownload(chosen);
                                setState(_selected.clear);
                              },
                        icon: const Icon(Icons.download),
                        label:
                            Text(L10n.t('file.selected', {'n': chosen.length})),
                      )),
                    ])),
            ])),
          );
        },
      );
}
