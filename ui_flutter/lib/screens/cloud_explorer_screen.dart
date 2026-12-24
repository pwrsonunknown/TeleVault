import 'dart:typed_data';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../src/rust/api/server.dart' as server_api;
import '../src/rust/api/storage.dart' as storage_api;
import '../src/rust/api/transfers.dart' as transfer_api;
import '../src/rust/api/types.dart';
import '../state/providers.dart';
import '../theme/design_tokens.dart';
import '../widgets/preview_modal.dart';
import '../widgets/shimmer_skeleton.dart';

enum _SortField { name, size, modified }

class _SpeedSample {
  _SpeedSample(this.bytes, this.at, this.bps);
  BigInt bytes;
  DateTime at;
  double bps;
}

class CloudExplorerScreen extends ConsumerStatefulWidget {
  const CloudExplorerScreen({super.key});

  @override
  ConsumerState<CloudExplorerScreen> createState() =>
      _CloudExplorerScreenState();
}

class _CloudExplorerScreenState extends ConsumerState<CloudExplorerScreen> {
  final _searchCtrl = TextEditingController();
  final _focusNode = FocusNode();
  final Set<String> _selectedIds = <String>{};
  final Map<String, Future<Uint8List?>> _thumbCache = {};
  final Map<String, _SpeedSample> _speedMap = {};

  bool _dragging = false;
  bool _zipFolders = false; // false = Google Drive recursive folder tree upload
  bool _chunkOver2Gb = true;
  bool _syncingIndex = false;
  bool _trayExpanded = true;
  bool _trayDismissed = false;
  int _prevActiveJobs = 0;
  int _prevCompletedJobs = 0;
  String? _selectedVaultId;
  _SortField _sortField = _SortField.name;
  bool _sortAsc = true;

  @override
  void dispose() {
    _searchCtrl.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<Uint8List?> _thumbFutureFor(String entryId) {
    return _thumbCache.putIfAbsent(
      entryId,
      () => storage_api.getThumbnailBytes(entryId: entryId),
    );
  }

  void _invalidateStorage() {
    ref.invalidate(folderEntriesProvider);
    ref.invalidate(rootsProvider);
  }

  void _selectRoot(DriveRootDto root) {
    setState(() => _selectedIds.clear());
    ref.read(explorerSectionProvider.notifier).state = ExplorerSection.drive;
    ref.read(selectedRootIdProvider.notifier).state = root.id;
    ref.read(currentFolderIdProvider.notifier).state = null;
    ref.read(folderBreadcrumbsProvider.notifier).state = [
      (id: null, name: root.title)
    ];
  }

  void _selectSection(ExplorerSection section) {
    setState(() => _selectedIds.clear());
    ref.read(explorerSectionProvider.notifier).state = section;
  }

  void _updateSpeedSamples(List<TransferJobDto> jobs) {
    final now = DateTime.now();
    for (final j in jobs) {
      if (j.state == 'running') {
        final prev = _speedMap[j.id];
        if (prev == null) {
          _speedMap[j.id] = _SpeedSample(j.bytesDone, now, 0);
        } else {
          final dt = now.difference(prev.at).inMilliseconds / 1000.0;
          if (dt >= 0.35) {
            final delta = (j.bytesDone - prev.bytes).toDouble();
            if (delta >= 0) {
              final inst = delta / dt;
              final smoothed =
                  prev.bps <= 0 ? inst : (prev.bps * 0.65 + inst * 0.35);
              _speedMap[j.id] = _SpeedSample(j.bytesDone, now, smoothed);
            }
          }
        }
      } else if (j.state == 'completed' ||
          j.state == 'cancelled' ||
          j.state == 'failed') {
        _speedMap.remove(j.id);
      }
    }
  }

  Future<void> _handlePathsDrop(List<String> paths) async {
    if (paths.isEmpty) return;
    if (ref.read(explorerSectionProvider) != ExplorerSection.drive) {
      ref.read(explorerSectionProvider.notifier).state = ExplorerSection.drive;
    }
    final rootId = ref.read(selectedRootIdProvider);
    final parentId = ref.read(currentFolderIdProvider);
    final requests = paths
        .map((p) => UploadRequestDto(
              localPath: p,
              rootId: rootId,
              parentId: parentId,
              zipIfFolder: _zipFolders,
              chunkOver2Gb: _chunkOver2Gb,
              vaultId: _selectedVaultId,
            ))
        .toList();

    try {
      await transfer_api.enqueueUploads(items: requests);
      if (mounted) {
        setState(() {
          _trayDismissed = false;
          _trayExpanded = true;
        });
        _invalidateStorage();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Upload queue failed: $e')),
        );
      }
    }
  }

  Future<void> _pickAndUploadFiles() async {
    final res = await FilePicker.platform.pickFiles(allowMultiple: true);
    if (res == null) return;
    final paths = res.paths.whereType<String>().toList();
    await _handlePathsDrop(paths);
  }

  Future<void> _pickAndUploadFolder({bool? forceZip}) async {
    final dir = await FilePicker.platform.getDirectoryPath(
      dialogTitle: 'Select Folder to Upload to Telegram',
    );
    if (dir == null || dir.isEmpty) return;
    final rootId = ref.read(selectedRootIdProvider);
    final parentId = ref.read(currentFolderIdProvider);
    try {
      if (ref.read(explorerSectionProvider) != ExplorerSection.drive) {
        ref.read(explorerSectionProvider.notifier).state =
            ExplorerSection.drive;
      }
      await transfer_api.enqueueUploads(items: [
        UploadRequestDto(
          localPath: dir,
          rootId: rootId,
          parentId: parentId,
          zipIfFolder: forceZip ?? _zipFolders,
          chunkOver2Gb: _chunkOver2Gb,
          vaultId: _selectedVaultId,
        ),
      ]);
      if (mounted) {
        setState(() {
          _trayDismissed = false;
          _trayExpanded = true;
        });
        _invalidateStorage();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Folder upload failed: $e')),
        );
      }
    }
  }

  Future<void> _promptNewFolder() async {
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New Folder'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Folder Name',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
              child: const Text('Create')),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    try {
      await storage_api.createVirtualFolder(
        rootId: ref.read(selectedRootIdProvider),
        parentId: ref.read(currentFolderIdProvider),
        name: name,
      );
      _invalidateStorage();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Create folder failed: $e')),
        );
      }
    }
  }

  Future<void> _promptNewChannel() async {
    final titleCtrl = TextEditingController();
    final aboutCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New Private Telegram Channel Drive'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
                controller: titleCtrl,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Channel Title',
                  border: OutlineInputBorder(),
                )),
            const SizedBox(height: 12),
            TextField(
                controller: aboutCtrl,
                decoration: const InputDecoration(
                  labelText: 'Description (optional)',
                  border: OutlineInputBorder(),
                )),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Create Channel')),
        ],
      ),
    );
    if (ok != true || titleCtrl.text.trim().isEmpty) return;
    try {
      final created = await storage_api.createChannelRoot(
        title: titleCtrl.text.trim(),
        about: aboutCtrl.text.trim(),
      );
      ref.invalidate(rootsProvider);
      _selectRoot(created);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Create channel failed: $e')),
        );
      }
    }
  }

  Future<void> _promptRemoteUrlUpload() async {
    final urlCtrl = TextEditingController();
    final maxMbCtrl = TextEditingController(text: '500');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Upload from Remote URL (Bounded Range)'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: urlCtrl,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'HTTP/HTTPS File URL',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: maxMbCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Max Size (MB)',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Queue Upload')),
        ],
      ),
    );
    if (ok != true || urlCtrl.text.trim().isEmpty) return;
    final maxMb = int.tryParse(maxMbCtrl.text.trim()) ?? 500;
    try {
      await transfer_api.enqueueRemoteUrlUpload(
        url: urlCtrl.text.trim(),
        rootId: ref.read(selectedRootIdProvider),
        parentId: ref.read(currentFolderIdProvider),
        maxBytes: BigInt.from(maxMb) * BigInt.from(1024 * 1024),
        vaultId: _selectedVaultId,
      );
      if (mounted) {
        setState(() {
          _trayDismissed = false;
          _trayExpanded = true;
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('URL upload failed: $e')),
        );
      }
    }
  }

  Future<void> _refreshFromTelegram([String? rootIdOverride]) async {
    setState(() => _syncingIndex = true);
    try {
      final count = await storage_api.syncRemoteRootIndex(
        rootId: rootIdOverride ?? ref.read(selectedRootIdProvider),
        maxMessages: 200,
      );
      _invalidateStorage();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Indexed $count remote message(s).')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Sync failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _syncingIndex = false);
    }
  }

  Future<void> _handleRootMenuAction(DriveRootDto root, String action) async {
    if (action == 'sync') {
      await _refreshFromTelegram(root.id);
      return;
    }

    if (action == 'clear') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Clear Cached Files in "${root.title}"?'),
          content: const Text(
            'Removes all locally indexed items and transfer queue rows for this root. Telegram messages on servers are untouched.',
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Clear Cache')),
          ],
        ),
      );
      if (ok != true) return;
      try {
        final n = await storage_api.clearRootIndex(
          rootId: root.id,
          clearTransfers: true,
        );
        if (ref.read(selectedRootIdProvider) == root.id) {
          setState(() => _selectedIds.clear());
          ref.read(currentFolderIdProvider.notifier).state = null;
          ref.read(folderBreadcrumbsProvider.notifier).state = [
            (id: null, name: root.title)
          ];
        }
        _invalidateStorage();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
                content:
                    Text('Cleared ${n.toInt()} item(s) from "${root.title}".')),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Clear failed: $e')),
          );
        }
      }
      return;
    }

    if (action == 'remove_root') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Remove "${root.title}"?'),
          content: const Text(
            'Removes this channel root and all its indexed files from TeleVault. The channel on Telegram is left untouched.',
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Remove')),
          ],
        ),
      );
      if (ok != true) return;
      try {
        await storage_api.removeStorageRoot(rootId: root.id);
        if (ref.read(selectedRootIdProvider) == root.id) {
          setState(() => _selectedIds.clear());
          ref.read(selectedRootIdProvider.notifier).state = 'saved_messages';
          ref.read(currentFolderIdProvider.notifier).state = null;
          ref.read(folderBreadcrumbsProvider.notifier).state = [
            (id: null, name: 'Saved Messages')
          ];
        }
        _invalidateStorage();
        ref.invalidate(syncMappingsProvider);
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Remove failed: $e')),
          );
        }
      }
    }
  }

  Future<void> _showRootContextMenu(
      DriveRootDto root, Offset globalPos) async {
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        globalPos.dx,
        globalPos.dy,
        globalPos.dx + 1,
        globalPos.dy + 1,
      ),
      items: [
        const PopupMenuItem(
          value: 'sync',
          child: ListTile(
            dense: true,
            leading: Icon(Icons.sync, size: 18),
            title: Text('Sync from Telegram'),
          ),
        ),
        const PopupMenuItem(
          value: 'clear',
          child: ListTile(
            dense: true,
            leading: Icon(Icons.cleaning_services_outlined, size: 18),
            title: Text('Clear Cached Files'),
          ),
        ),
        if (root.kind != RootKindDto.savedMessages)
          const PopupMenuItem(
            value: 'remove_root',
            child: ListTile(
              dense: true,
              leading: Icon(Icons.delete_outline, size: 18),
              title: Text('Remove Channel Root'),
            ),
          ),
      ],
    );
    if (action != null) {
      await _handleRootMenuAction(root, action);
    }
  }

  void _openEntry(DriveEntryDto entry) {
    if (entry.isDir) {
      setState(() => _selectedIds.clear());
      if (ref.read(explorerSectionProvider) != ExplorerSection.drive) {
        ref.read(explorerSectionProvider.notifier).state =
            ExplorerSection.drive;
        ref.read(selectedRootIdProvider.notifier).state = entry.rootId;
        ref.read(currentFolderIdProvider.notifier).state = entry.id;
        ref.read(folderBreadcrumbsProvider.notifier).state = [
          (id: null, name: entry.rootId == 'saved_messages' ? 'My Drive' : 'Drive'),
          (id: entry.id, name: entry.name),
        ];
        return;
      }
      ref.read(currentFolderIdProvider.notifier).state = entry.id;
      final crumbs = ref.read(folderBreadcrumbsProvider);
      ref.read(folderBreadcrumbsProvider.notifier).state = [
        ...crumbs,
        (id: entry.id, name: entry.name),
      ];
      return;
    }

    if (entry.isLocked) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
              'File belongs to a locked Vault. Unlock it in Sync & Vaults.'),
        ),
      );
      return;
    }

    showDialog(
      context: context,
      builder: (_) => EntryPreviewModal(entry: entry),
    );
  }

  Future<void> _renameEntry(DriveEntryDto entry) async {
    final ctrl = TextEditingController(text: entry.name);
    final newName = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rename'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Name',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
              child: const Text('Save')),
        ],
      ),
    );
    if (newName == null || newName.isEmpty || newName == entry.name) return;
    try {
      await storage_api.renameEntry(entryId: entry.id, newName: newName);
      _invalidateStorage();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Rename failed: $e')),
        );
      }
    }
  }

  Future<void> _downloadEntries(List<DriveEntryDto> entries) async {
    final fileIds = entries.where((e) => !e.isDir).map((e) => e.id).toList();
    if (fileIds.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('Select one or more files inside a folder to download.')),
      );
      return;
    }
    final dir = await FilePicker.platform.getDirectoryPath(
      dialogTitle: entries.length == 1
          ? 'Choose folder to save "${entries.first.name}"'
          : 'Choose folder to save ${fileIds.length} files',
    );
    // Cancel cleanly if user dismisses the Windows folder dialog!
    if (dir == null || dir.isEmpty) return;

    try {
      await transfer_api.enqueueDownloads(entryIds: fileIds, destDir: dir);
      if (mounted) {
        setState(() {
          _trayDismissed = false;
          _trayExpanded = true;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content:
                  Text('Downloading ${fileIds.length} file(s) to $dir')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Download failed: $e')),
        );
      }
    }
  }

  Future<void> _moveEntryDialog(DriveEntryDto entry) async {
    final roots = ref.read(rootsProvider).valueOrNull ?? [];
    String targetRootId = entry.rootId;
    List<DriveEntryDto> folders =
        await storage_api.listRootFolders(rootId: targetRootId);
    folders = folders.where((f) => f.id != entry.id).toList();
    String? targetParentId = entry.parentId;

    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => AlertDialog(
          title: Text('Move "${entry.name}"'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DropdownButtonFormField<String>(
                  initialValue: targetRootId,
                  decoration: const InputDecoration(
                    labelText: 'Destination Drive',
                    border: OutlineInputBorder(),
                  ),
                  items: roots
                      .map((r) => DropdownMenuItem(
                            value: r.id,
                            child: Text(r.title),
                          ))
                      .toList(),
                  onChanged: (val) async {
                    if (val == null) return;
                    final nextFolders =
                        await storage_api.listRootFolders(rootId: val);
                    setModalState(() {
                      targetRootId = val;
                      folders =
                          nextFolders.where((f) => f.id != entry.id).toList();
                      targetParentId = null;
                    });
                  },
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String?>(
                  initialValue: folders.any((f) => f.id == targetParentId)
                      ? targetParentId
                      : null,
                  decoration: const InputDecoration(
                    labelText: 'Destination Folder',
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('/ (Drive Root)'),
                    ),
                    ...folders.map((f) => DropdownMenuItem<String?>(
                          value: f.id,
                          child: Text(f.name),
                        )),
                  ],
                  onChanged: (val) =>
                      setModalState(() => targetParentId = val),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Move Here')),
          ],
        ),
      ),
    );
    if (confirmed != true) return;
    try {
      await storage_api.moveEntry(
        entryId: entry.id,
        targetRootId: targetRootId,
        targetParentId: targetParentId,
      );
      _invalidateStorage();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Moved "${entry.name}".')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Move failed: $e')),
        );
      }
    }
  }

  Future<void> _showFileDetails(DriveEntryDto entry) async {
    final pal = Theme.of(context).extension<TeleVaultPalette>()!;
    final roots = ref.read(rootsProvider).valueOrNull ?? [];
    final rootTitle = roots
            .where((r) => r.id == entry.rootId)
            .map((r) => r.title)
            .firstOrNull ??
        entry.rootId;
    final style = _fileStyleFor(entry, pal);

    String? streamUrl;
    if (!entry.isDir && !entry.isLocked) {
      try {
        streamUrl = await server_api.getMediaStreamUrl(entryId: entry.id);
      } catch (_) {}
    }

    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            Icon(style.icon, color: style.color),
            const SizedBox(width: 10),
            Expanded(
              child: Text(entry.name, overflow: TextOverflow.ellipsis),
            ),
          ],
        ),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                _DetailRow('Type', entry.isDir ? 'Virtual Folder' : '${style.label} (${entry.mimeType})'),
                _DetailRow(
                    'Size',
                    entry.isDir
                        ? '—'
                        : '${formatBytes(entry.sizeBytes)} (${entry.sizeBytes} bytes)'),
                _DetailRow('Storage Drive', rootTitle),
                _DetailRow(
                  'Telegram Message ID',
                  entry.telegramMsgId != null
                      ? '#${entry.telegramMsgId}'
                      : (entry.isDir ? 'Virtual folder (local SQLite)' : 'None'),
                ),
                if (entry.isChunked)
                  _DetailRow('Multi-part Chunks', '${entry.chunkCount} parts'),
                _DetailRow(
                  'Encryption',
                  entry.vaultId != null
                      ? (entry.isLocked
                          ? 'AES-256-GCM Vault (Locked)'
                          : 'AES-256-GCM Vault (Unlocked)')
                      : 'Telegram MTProto Transport',
                ),
                _DetailRow('Created', _formatFullDate(entry.createdUnix)),
                _DetailRow('Modified', _formatFullDate(entry.modifiedUnix)),
                if (entry.sha256Hex != null)
                  _DetailRow('SHA-256', entry.sha256Hex!),
                if (streamUrl != null) ...[
                  const Divider(height: 20),
                  Text('Localhost Stream URL (127.0.0.1)',
                      style: TeleVaultTokens.caption
                          .copyWith(color: pal.textSecondary)),
                  const SizedBox(height: 4),
                  SelectableText(
                    streamUrl,
                    style: TextStyle(
                      fontFamily: TeleVaultTokens.fontFamilyMono,
                      fontSize: 11.5,
                      color: pal.textPrimary,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          if (!entry.isDir)
            OutlinedButton.icon(
              onPressed: () {
                Navigator.pop(ctx);
                _downloadEntries([entry]);
              },
              icon: const Icon(Icons.download_outlined, size: 16),
              label: const Text('Download...'),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _moveToBin(List<String> ids) async {
    if (ids.isEmpty) return;
    try {
      await storage_api.moveEntriesToBin(entryIds: ids);
      setState(() => _selectedIds.removeAll(ids));
      _invalidateStorage();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Moved ${ids.length} item(s) to Bin.')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Move to bin failed: $e')),
        );
      }
    }
  }

  Future<void> _restoreFromBin(List<String> ids) async {
    if (ids.isEmpty) return;
    try {
      await storage_api.restoreEntriesFromBin(entryIds: ids);
      setState(() => _selectedIds.removeAll(ids));
      _invalidateStorage();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Restored ${ids.length} item(s).')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Restore failed: $e')),
        );
      }
    }
  }

  Future<void> _removeEntries(
    List<String> ids, {
    required bool alsoDeleteTelegram,
    String? label,
  }) async {
    if (ids.isEmpty) return;
    if (alsoDeleteTelegram) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Delete Permanently from Telegram?'),
          content: Text(
            'This will permanently delete ${label ?? '${ids.length} item(s)'} from your Telegram chat/channel AND remove them from TeleVault.',
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Delete Forever'),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }

    try {
      await storage_api.deleteEntriesPermanently(
        entryIds: ids,
        alsoDeleteTelegram: alsoDeleteTelegram,
      );
      setState(() => _selectedIds.removeAll(ids));
      _invalidateStorage();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(alsoDeleteTelegram
                ? 'Deleted ${ids.length} item(s) from Telegram & local index.'
                : 'Removed ${ids.length} item(s) from local index.'),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Remove failed: $e')),
        );
      }
    }
  }

  Future<void> _emptyBin() async {
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Empty Bin?'),
        content: const Text(
          'Choose whether to remove items from your local TeleVault index only, or also delete their Telegram messages permanently.',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          OutlinedButton(
              onPressed: () => Navigator.pop(ctx, 'local'),
              child: const Text('Clear Index Only')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, 'telegram'),
              child: const Text('Delete Forever (Telegram + Index)')),
        ],
      ),
    );
    if (choice == null) return;
    try {
      await storage_api.emptyBin(alsoDeleteTelegram: choice == 'telegram');
      setState(() => _selectedIds.clear());
      _invalidateStorage();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Empty Bin failed: $e')),
        );
      }
    }
  }

  Future<void> _handleEntryAction(DriveEntryDto entry, String action) async {
    switch (action) {
      case 'open':
        _openEntry(entry);
      case 'download':
        await _downloadEntries([entry]);
      case 'rename':
        await _renameEntry(entry);
      case 'copy':
        try {
          await storage_api.makeEntryCopy(entryId: entry.id);
          _invalidateStorage();
        } catch (e) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('Copy failed: $e')),
            );
          }
        }
      case 'move':
        await _moveEntryDialog(entry);
      case 'star':
        await storage_api.toggleStar(
            entryId: entry.id, starred: !entry.isStarred);
        _invalidateStorage();
      case 'details':
        await _showFileDetails(entry);
      case 'bin':
        await _moveToBin([entry.id]);
      case 'restore':
        await _restoreFromBin([entry.id]);
      case 'remove_local':
        await _removeEntries([entry.id],
            alsoDeleteTelegram: false, label: '"${entry.name}"');
      case 'delete_telegram':
        await _removeEntries([entry.id],
            alsoDeleteTelegram: true, label: '"${entry.name}"');
    }
  }

  List<PopupMenuEntry<String>> _buildEntryMenuItems(
      DriveEntryDto entry, ExplorerSection section) {
    if (section == ExplorerSection.bin) {
      return const [
        PopupMenuItem(
          value: 'restore',
          child: ListTile(
            dense: true,
            leading: Icon(Icons.restore_from_trash, size: 18),
            title: Text('Restore from bin'),
          ),
        ),
        PopupMenuItem(
          value: 'details',
          child: ListTile(
            dense: true,
            leading: Icon(Icons.info_outline, size: 18),
            title: Text('File details'),
          ),
        ),
        PopupMenuDivider(),
        PopupMenuItem(
          value: 'remove_local',
          child: ListTile(
            dense: true,
            leading: Icon(Icons.remove_circle_outline, size: 18),
            title: Text('Remove from TeleVault index'),
          ),
        ),
        PopupMenuItem(
          value: 'delete_telegram',
          child: ListTile(
            dense: true,
            leading: Icon(Icons.delete_forever_outlined, size: 18),
            title: Text('Delete permanently (Telegram + Index)'),
          ),
        ),
      ];
    }

    return [
      PopupMenuItem(
        value: 'open',
        child: ListTile(
          dense: true,
          leading: Icon(
            entry.isDir
                ? Icons.folder_open_outlined
                : Icons.visibility_outlined,
            size: 18,
          ),
          title: Text(entry.isDir ? 'Open folder' : 'Preview'),
        ),
      ),
      if (!entry.isDir)
        const PopupMenuItem(
          value: 'download',
          child: ListTile(
            dense: true,
            leading: Icon(Icons.download_outlined, size: 18),
            title: Text('Download...'),
          ),
        ),
      const PopupMenuItem(
        value: 'rename',
        child: ListTile(
          dense: true,
          leading: Icon(Icons.drive_file_rename_outline, size: 18),
          title: Text('Rename'),
          trailing: Text('F2', style: TextStyle(fontSize: 11)),
        ),
      ),
      if (!entry.isDir)
        const PopupMenuItem(
          value: 'copy',
          child: ListTile(
            dense: true,
            leading: Icon(Icons.file_copy_outlined, size: 18),
            title: Text('Make a copy'),
          ),
        ),
      const PopupMenuDivider(),
      const PopupMenuItem(
        value: 'move',
        child: ListTile(
          dense: true,
          leading: Icon(Icons.drive_file_move_outlined, size: 18),
          title: Text('Organise · Move to folder...'),
        ),
      ),
      PopupMenuItem(
        value: 'star',
        child: ListTile(
          dense: true,
          leading: Icon(
            entry.isStarred ? Icons.star : Icons.star_outline,
            size: 18,
          ),
          title: Text(
              entry.isStarred ? 'Remove from Starred' : 'Add to Starred'),
        ),
      ),
      const PopupMenuItem(
        value: 'details',
        child: ListTile(
          dense: true,
          leading: Icon(Icons.info_outline, size: 18),
          title: Text('File information · Details'),
        ),
      ),
      const PopupMenuDivider(),
      const PopupMenuItem(
        value: 'bin',
        child: ListTile(
          dense: true,
          leading: Icon(Icons.delete_outline, size: 18),
          title: Text('Move to bin'),
          trailing: Text('Del', style: TextStyle(fontSize: 11)),
        ),
      ),
      const PopupMenuItem(
        value: 'remove_local',
        child: ListTile(
          dense: true,
          leading: Icon(Icons.remove_circle_outline, size: 18),
          title: Text('Remove from TeleVault index'),
        ),
      ),
      const PopupMenuItem(
        value: 'delete_telegram',
        child: ListTile(
          dense: true,
          leading: Icon(Icons.delete_forever_outlined, size: 18),
          title: Text('Delete permanently (Telegram + Index)'),
        ),
      ),
    ];
  }

  Future<void> _showEntryContextMenu(
      DriveEntryDto entry, Offset globalPos, ExplorerSection section) async {
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        globalPos.dx,
        globalPos.dy,
        globalPos.dx + 1,
        globalPos.dy + 1,
      ),
      items: _buildEntryMenuItems(entry, section),
    );
    if (action != null) {
      await _handleEntryAction(entry, action);
    }
  }

  Future<void> _showCanvasContextMenu(
      Offset globalPos, List<DriveEntryDto> currentItems) async {
    final section = ref.read(explorerSectionProvider);
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        globalPos.dx,
        globalPos.dy,
        globalPos.dx + 1,
        globalPos.dy + 1,
      ),
      items: [
        if (section == ExplorerSection.drive) ...[
          const PopupMenuItem(
            value: 'new_folder',
            child: ListTile(
              dense: true,
              leading: Icon(Icons.create_new_folder_outlined, size: 18),
              title: Text('New folder'),
            ),
          ),
          const PopupMenuItem(
            value: 'upload_files',
            child: ListTile(
              dense: true,
              leading: Icon(Icons.upload_file_outlined, size: 18),
              title: Text('File upload'),
            ),
          ),
          const PopupMenuItem(
            value: 'upload_folder',
            child: ListTile(
              dense: true,
              leading: Icon(Icons.drive_folder_upload_outlined, size: 18),
              title: Text('Folder upload'),
            ),
          ),
          const PopupMenuItem(
            value: 'sync',
            child: ListTile(
              dense: true,
              leading: Icon(Icons.sync, size: 18),
              title: Text('Sync from Telegram'),
            ),
          ),
        ],
        if (currentItems.isNotEmpty) ...[
          const PopupMenuDivider(),
          const PopupMenuItem(
            value: 'select_all',
            child: ListTile(
              dense: true,
              leading: Icon(Icons.select_all, size: 18),
              title: Text('Select all items'),
            ),
          ),
        ],
      ],
    );
    switch (action) {
      case 'new_folder':
        await _promptNewFolder();
      case 'upload_files':
        await _pickAndUploadFiles();
      case 'upload_folder':
        await _pickAndUploadFolder();
      case 'sync':
        await _refreshFromTelegram();
      case 'select_all':
        setState(() {
          _selectedIds.addAll(currentItems.map((e) => e.id));
        });
    }
  }

  List<DriveEntryDto> _sortItems(List<DriveEntryDto> raw) {
    final list = List<DriveEntryDto>.from(raw);
    int cmp(DriveEntryDto a, DriveEntryDto b) {
      if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
      int res;
      switch (_sortField) {
        case _SortField.name:
          res = a.name.toLowerCase().compareTo(b.name.toLowerCase());
        case _SortField.size:
          res = a.sizeBytes.compareTo(b.sizeBytes);
        case _SortField.modified:
          res = a.modifiedUnix.compareTo(b.modifiedUnix);
      }
      return _sortAsc ? res : -res;
    }

    list.sort(cmp);
    return list;
  }

  void _toggleSelect(String id) {
    setState(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
      } else {
        _selectedIds.add(id);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final pal = Theme.of(context).extension<TeleVaultPalette>()!;
    final section = ref.watch(explorerSectionProvider);
    final rootsAsync = ref.watch(rootsProvider);
    final selectedRoot = ref.watch(selectedRootIdProvider);
    final breadcrumbs = ref.watch(folderBreadcrumbsProvider);
    final entriesAsync = ref.watch(folderEntriesProvider);
    final isGrid = ref.watch(explorerGridModeProvider);
    final vaults = ref.watch(vaultKeysProvider).valueOrNull ?? [];
    final transfersAsync = ref.watch(transferStreamProvider);
    final currentItems = entriesAsync.valueOrNull?.items ?? const [];

    // Auto-refresh Drive view when active uploads/downloads complete!
    ref.listen<AsyncValue<TransferSnapshotDto>>(transferStreamProvider,
        (_, next) {
      final snap = next.valueOrNull;
      if (snap == null) return;
      _updateSpeedSamples(snap.jobs);
      final activeNow = snap.activeUploads + snap.activeDownloads;
      final completedNow =
          snap.jobs.where((j) => j.state == 'completed').length;
      if (activeNow < _prevActiveJobs || completedNow > _prevCompletedJobs) {
        _invalidateStorage();
      }
      if (activeNow > _prevActiveJobs) {
        setState(() {
          _trayDismissed = false;
          _trayExpanded = true;
        });
      }
      _prevActiveJobs = activeNow;
      _prevCompletedJobs = completedNow;
    });

    final jobs = transfersAsync.valueOrNull?.jobs ?? const [];
    final activeOrRecentJobs = jobs
        .where((j) =>
            j.state == 'running' ||
            j.state == 'queued' ||
            j.state == 'verifying' ||
            j.state == 'flood_wait')
        .toList();
    final trayJobs = jobs.take(6).toList();
    final hasAnyJobs = trayJobs.isNotEmpty;

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.delete): () {
          if (_selectedIds.isNotEmpty && section != ExplorerSection.bin) {
            _moveToBin(_selectedIds.toList());
          }
        },
        const SingleActivator(LogicalKeyboardKey.f2): () {
          if (_selectedIds.length == 1) {
            final match =
                currentItems.where((e) => e.id == _selectedIds.first).firstOrNull;
            if (match != null) _renameEntry(match);
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyA, control: true): () {
          if (currentItems.isNotEmpty) {
            setState(() => _selectedIds.addAll(currentItems.map((e) => e.id)));
          }
        },
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_selectedIds.isNotEmpty) {
            setState(() => _selectedIds.clear());
          }
        },
      },
      child: Focus(
        focusNode: _focusNode,
        autofocus: true,
        child: DropTarget(
          onDragEntered: (_) => setState(() => _dragging = true),
          onDragExited: (_) => setState(() => _dragging = false),
          onDragDone: (details) async {
            setState(() => _dragging = false);
            await _handlePathsDrop(details.files.map((f) => f.path).toList());
          },
          child: Stack(
            children: [
              Row(
                children: [
                  // -----------------------------------------------------------
                  // Left Google Drive Navigation Sidebar
                  // -----------------------------------------------------------
                  Container(
                    width: 240,
                    decoration: BoxDecoration(
                      color: pal.navSurface.withValues(alpha: 0.72),
                      border: Border(right: BorderSide(color: pal.divider)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Google Drive "+ New" Menu Button
                        Padding(
                          padding: const EdgeInsets.fromLTRB(
                            TeleVaultTokens.space16,
                            TeleVaultTokens.space16,
                            TeleVaultTokens.space16,
                            TeleVaultTokens.space12,
                          ),
                          child: PopupMenuButton<String>(
                            tooltip: 'Create folder or upload',
                            onSelected: (act) async {
                              switch (act) {
                                case 'new_folder':
                                  await _promptNewFolder();
                                case 'upload_files':
                                  await _pickAndUploadFiles();
                                case 'upload_folder_tree':
                                  await _pickAndUploadFolder(forceZip: false);
                                case 'upload_folder_zip':
                                  await _pickAndUploadFolder(forceZip: true);
                                case 'remote_url':
                                  await _promptRemoteUrlUpload();
                                case 'new_channel':
                                  await _promptNewChannel();
                              }
                            },
                            itemBuilder: (_) => const [
                              PopupMenuItem(
                                value: 'new_folder',
                                child: ListTile(
                                  dense: true,
                                  leading: Icon(
                                      Icons.create_new_folder_outlined,
                                      size: 18),
                                  title: Text('New folder'),
                                ),
                              ),
                              PopupMenuDivider(),
                              PopupMenuItem(
                                value: 'upload_files',
                                child: ListTile(
                                  dense: true,
                                  leading:
                                      Icon(Icons.upload_file_outlined, size: 18),
                                  title: Text('File upload'),
                                ),
                              ),
                              PopupMenuItem(
                                value: 'upload_folder_tree',
                                child: ListTile(
                                  dense: true,
                                  leading: Icon(
                                      Icons.drive_folder_upload_outlined,
                                      size: 18),
                                  title: Text('Folder upload (Mirror subfolders)'),
                                ),
                              ),
                              PopupMenuItem(
                                value: 'upload_folder_zip',
                                child: ListTile(
                                  dense: true,
                                  leading: Icon(Icons.folder_zip_outlined,
                                      size: 18),
                                  title: Text('Folder upload (As single ZIP)'),
                                ),
                              ),
                              PopupMenuItem(
                                value: 'remote_url',
                                child: ListTile(
                                  dense: true,
                                  leading: Icon(Icons.link, size: 18),
                                  title: Text('Remote URL upload'),
                                ),
                              ),
                              PopupMenuDivider(),
                              PopupMenuItem(
                                value: 'new_channel',
                                child: ListTile(
                                  dense: true,
                                  leading:
                                      Icon(Icons.campaign_outlined, size: 18),
                                  title: Text('New private channel drive'),
                                ),
                              ),
                            ],
                            child: Container(
                              height: 46,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: TeleVaultTokens.space16),
                              decoration: BoxDecoration(
                                color: pal.cardElevated,
                                borderRadius: BorderRadius.circular(
                                    TeleVaultTokens.radiusXl),
                                border: Border.all(color: pal.cardStroke),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.08),
                                    blurRadius: 8,
                                    offset: const Offset(0, 2),
                                  ),
                                ],
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.add,
                                      color: pal.brandPrimary, size: 22),
                                  const SizedBox(width: TeleVaultTokens.space8),
                                  Text(
                                    'New',
                                    style: TeleVaultTokens.titleMedium
                                        .copyWith(color: pal.textPrimary),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),

                        // Quick Google Drive Sections (Recent, Starred, Bin)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: TeleVaultTokens.space8),
                          child: Column(
                            children: [
                              _SidebarSectionTile(
                                icon: Icons.schedule,
                                label: 'Recent',
                                active: section == ExplorerSection.recent,
                                onTap: () =>
                                    _selectSection(ExplorerSection.recent),
                              ),
                              _SidebarSectionTile(
                                icon: Icons.star_outline,
                                label: 'Starred',
                                active: section == ExplorerSection.starred,
                                onTap: () =>
                                    _selectSection(ExplorerSection.starred),
                              ),
                              _SidebarSectionTile(
                                icon: Icons.delete_outline,
                                label: 'Bin',
                                active: section == ExplorerSection.bin,
                                onTap: () =>
                                    _selectSection(ExplorerSection.bin),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: TeleVaultTokens.space8),
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: TeleVaultTokens.space16,
                            vertical: TeleVaultTokens.space4,
                          ),
                          child: Text(
                            'TELEGRAM DRIVES',
                            style: TeleVaultTokens.caption.copyWith(
                              color: pal.textMuted,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 0.6,
                            ),
                          ),
                        ),
                        Expanded(
                          child: rootsAsync.when(
                            loading: () => const Padding(
                              padding: EdgeInsets.all(TeleVaultTokens.space12),
                              child: Column(
                                children: [
                                  ShimmerBox(height: 36),
                                  SizedBox(height: 8),
                                  ShimmerBox(height: 36),
                                ],
                              ),
                            ),
                            error: (e, _) => Padding(
                              padding:
                                  const EdgeInsets.all(TeleVaultTokens.space12),
                              child: Text('Error: $e'),
                            ),
                            data: (roots) => ListView(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: TeleVaultTokens.space8),
                              children: roots.map((r) {
                                final active =
                                    section == ExplorerSection.drive &&
                                        r.id == selectedRoot;
                                return GestureDetector(
                                  onSecondaryTapDown: (d) =>
                                      _showRootContextMenu(r, d.globalPosition),
                                  child: Container(
                                    margin: const EdgeInsets.only(bottom: 2),
                                    decoration: BoxDecoration(
                                      color: active
                                          ? pal.brandPrimary
                                              .withValues(alpha: 0.14)
                                          : Colors.transparent,
                                      borderRadius: BorderRadius.circular(
                                          TeleVaultTokens.radiusPill),
                                    ),
                                    child: ListTile(
                                      dense: true,
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(
                                            TeleVaultTokens.radiusPill),
                                      ),
                                      onTap: () => _selectRoot(r),
                                      leading: Icon(
                                        r.kind == RootKindDto.savedMessages
                                            ? Icons.cloud_done_outlined
                                            : Icons.campaign_outlined,
                                        size: 18,
                                        color: active
                                            ? pal.brandPrimary
                                            : pal.textSecondary,
                                      ),
                                      title: Text(
                                        r.kind == RootKindDto.savedMessages
                                            ? 'My Drive'
                                            : r.title,
                                        overflow: TextOverflow.ellipsis,
                                        style:
                                            TeleVaultTokens.bodyMedium.copyWith(
                                          color: active
                                              ? pal.brandPrimary
                                              : pal.textPrimary,
                                          fontWeight: active
                                              ? FontWeight.w600
                                              : FontWeight.w400,
                                        ),
                                      ),
                                      subtitle: Text(
                                        '${formatBytes(r.totalBytes)} · ${r.itemCount}',
                                        style: TeleVaultTokens.caption.copyWith(
                                            color: pal.textMuted, fontSize: 11),
                                      ),
                                      trailing: PopupMenuButton<String>(
                                        tooltip: 'Root options',
                                        padding: EdgeInsets.zero,
                                        icon: Icon(Icons.more_vert,
                                            size: 16, color: pal.textMuted),
                                        onSelected: (act) =>
                                            _handleRootMenuAction(r, act),
                                        itemBuilder: (_) => [
                                          const PopupMenuItem(
                                              value: 'sync',
                                              child: Text('Sync from Telegram')),
                                          const PopupMenuItem(
                                              value: 'clear',
                                              child:
                                                  Text('Clear cached files')),
                                          if (r.kind !=
                                              RootKindDto.savedMessages)
                                            const PopupMenuItem(
                                                value: 'remove_root',
                                                child:
                                                    Text('Remove channel root')),
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              }).toList(),
                            ),
                          ),
                        ),
                        Divider(height: 1, color: pal.divider),
                        // Upload modes & encryption controls
                        Padding(
                          padding: const EdgeInsets.all(TeleVaultTokens.space12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              DropdownButtonFormField<String?>(
                                initialValue: _selectedVaultId,
                                isExpanded: true,
                                decoration: const InputDecoration(
                                  isDense: true,
                                  labelText: 'Upload Encryption',
                                  border: OutlineInputBorder(),
                                  contentPadding: EdgeInsets.symmetric(
                                      horizontal: 10, vertical: 8),
                                ),
                                items: [
                                  const DropdownMenuItem<String?>(
                                    value: null,
                                    child: Text('Standard (MTProto)',
                                        overflow: TextOverflow.ellipsis),
                                  ),
                                  ...vaults.map((v) => DropdownMenuItem<String?>(
                                        value: v.id,
                                        child: Text('Vault: ${v.label}',
                                            overflow: TextOverflow.ellipsis),
                                      )),
                                ],
                                onChanged: (v) =>
                                    setState(() => _selectedVaultId = v),
                              ),
                              const SizedBox(height: TeleVaultTokens.space8),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  FilterChip(
                                    label: Text(
                                      _zipFolders
                                          ? 'Folder: ZIP'
                                          : 'Folder: Mirror',
                                      style: const TextStyle(fontSize: 11.5),
                                    ),
                                    visualDensity: VisualDensity.compact,
                                    selected: _zipFolders,
                                    onSelected: (v) =>
                                        setState(() => _zipFolders = v),
                                  ),
                                  FilterChip(
                                    label: const Text('Split >2 GB',
                                        style: TextStyle(fontSize: 11.5)),
                                    visualDensity: VisualDensity.compact,
                                    selected: _chunkOver2Gb,
                                    onSelected: (v) =>
                                        setState(() => _chunkOver2Gb = v),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),

                  // -----------------------------------------------------------
                  // Right Main Google Drive Workspace
                  // -----------------------------------------------------------
                  Expanded(
                    child: Column(
                      children: [
                        // Search + Sort + View Controls + Live Upload Indicator
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: TeleVaultTokens.space16,
                            vertical: TeleVaultTokens.space12,
                          ),
                          decoration: BoxDecoration(
                            color: pal.cardSurface,
                            border:
                                Border(bottom: BorderSide(color: pal.divider)),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: ConstrainedBox(
                                  constraints:
                                      const BoxConstraints(maxWidth: 440),
                                  child: SizedBox(
                                    height: 40,
                                    child: TextField(
                                      controller: _searchCtrl,
                                      onChanged: (v) => ref
                                          .read(explorerQueryProvider.notifier)
                                          .state = v,
                                      decoration: InputDecoration(
                                        hintText: 'Search in Drive',
                                        prefixIcon:
                                            const Icon(Icons.search, size: 19),
                                        suffixIcon: _searchCtrl.text.isNotEmpty
                                            ? IconButton(
                                                icon: const Icon(Icons.close,
                                                    size: 16),
                                                onPressed: () {
                                                  _searchCtrl.clear();
                                                  ref
                                                      .read(explorerQueryProvider
                                                          .notifier)
                                                      .state = '';
                                                },
                                              )
                                            : null,
                                        filled: true,
                                        fillColor: pal.navSurface,
                                        contentPadding:
                                            const EdgeInsets.symmetric(
                                                horizontal:
                                                    TeleVaultTokens.space12),
                                        border: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(
                                              TeleVaultTokens.radiusPill),
                                          borderSide:
                                              BorderSide(color: pal.cardStroke),
                                        ),
                                        enabledBorder: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(
                                              TeleVaultTokens.radiusPill),
                                          borderSide:
                                              BorderSide(color: pal.cardStroke),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: TeleVaultTokens.space12),
                              PopupMenuButton<_SortField>(
                                tooltip: 'Sort by',
                                onSelected: (f) => setState(() {
                                  if (_sortField == f) {
                                    _sortAsc = !_sortAsc;
                                  } else {
                                    _sortField = f;
                                    _sortAsc = true;
                                  }
                                }),
                                itemBuilder: (_) => const [
                                  PopupMenuItem(
                                      value: _SortField.name,
                                      child: Text('Name')),
                                  PopupMenuItem(
                                      value: _SortField.size,
                                      child: Text('Size')),
                                  PopupMenuItem(
                                      value: _SortField.modified,
                                      child: Text('Last modified')),
                                ],
                                child: Container(
                                  height: 36,
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 10),
                                  decoration: BoxDecoration(
                                    border: Border.all(color: pal.cardStroke),
                                    borderRadius: BorderRadius.circular(
                                        TeleVaultTokens.radiusSm),
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(
                                        _sortAsc
                                            ? Icons.arrow_upward
                                            : Icons.arrow_downward,
                                        size: 15,
                                        color: pal.textSecondary,
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        switch (_sortField) {
                                          _SortField.name => 'Name',
                                          _SortField.size => 'Size',
                                          _SortField.modified => 'Modified',
                                        },
                                        style: TeleVaultTokens.caption
                                            .copyWith(color: pal.textPrimary),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(width: TeleVaultTokens.space8),
                              SegmentedButton<bool>(
                                showSelectedIcon: false,
                                segments: const [
                                  ButtonSegment<bool>(
                                    value: false,
                                    icon: Icon(Icons.view_list, size: 18),
                                    tooltip: 'List layout',
                                  ),
                                  ButtonSegment<bool>(
                                    value: true,
                                    icon: Icon(Icons.grid_view, size: 18),
                                    tooltip: 'Grid layout',
                                  ),
                                ],
                                selected: {isGrid},
                                onSelectionChanged: (s) => ref
                                    .read(explorerGridModeProvider.notifier)
                                    .state = s.first,
                              ),
                              if (hasAnyJobs) ...[
                                const SizedBox(width: TeleVaultTokens.space8),
                                ActionChip(
                                  avatar: activeOrRecentJobs.isNotEmpty
                                      ? SizedBox(
                                          width: 14,
                                          height: 14,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: pal.brandPrimary,
                                          ),
                                        )
                                      : Icon(Icons.cloud_upload_outlined,
                                          size: 16, color: pal.brandPrimary),
                                  label: Text(
                                    activeOrRecentJobs.isNotEmpty
                                        ? '${activeOrRecentJobs.length} active'
                                        : 'Transfers',
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                  onPressed: () => setState(() {
                                    _trayDismissed = false;
                                    _trayExpanded = true;
                                  }),
                                ),
                              ],
                              const SizedBox(width: TeleVaultTokens.space8),
                              OutlinedButton.icon(
                                onPressed: _syncingIndex
                                    ? null
                                    : () => _refreshFromTelegram(),
                                icon: _syncingIndex
                                    ? const SizedBox(
                                        width: 15,
                                        height: 15,
                                        child: CircularProgressIndicator(
                                            strokeWidth: 2),
                                      )
                                    : const Icon(Icons.sync, size: 18),
                                label:
                                    Text(_syncingIndex ? 'Syncing...' : 'Sync'),
                              ),
                            ],
                          ),
                        ),

                        // Breadcrumbs OR Bulk Selection Toolbar
                        Container(
                          height: 46,
                          padding: const EdgeInsets.symmetric(
                              horizontal: TeleVaultTokens.space16),
                          decoration: BoxDecoration(
                            color: _selectedIds.isNotEmpty
                                ? pal.brandPrimary.withValues(alpha: 0.1)
                                : pal.canvasBase,
                            border:
                                Border(bottom: BorderSide(color: pal.divider)),
                          ),
                          child: _selectedIds.isNotEmpty
                              ? Row(
                                  children: [
                                    IconButton(
                                      tooltip: 'Clear selection',
                                      icon: const Icon(Icons.close, size: 18),
                                      onPressed: () =>
                                          setState(() => _selectedIds.clear()),
                                    ),
                                    Text(
                                      '${_selectedIds.length} selected',
                                      style: TeleVaultTokens.titleMedium
                                          .copyWith(color: pal.brandPrimary),
                                    ),
                                    const Spacer(),
                                    TextButton.icon(
                                      onPressed: () => setState(() {
                                        _selectedIds.addAll(
                                            currentItems.map((e) => e.id));
                                      }),
                                      icon: const Icon(Icons.select_all,
                                          size: 18),
                                      label: const Text('Select all'),
                                    ),
                                    if (section == ExplorerSection.bin) ...[
                                      TextButton.icon(
                                        onPressed: () => _restoreFromBin(
                                            _selectedIds.toList()),
                                        icon: const Icon(
                                            Icons.restore_from_trash,
                                            size: 18),
                                        label: const Text('Restore'),
                                      ),
                                    ] else ...[
                                      TextButton.icon(
                                        onPressed: () {
                                          final chosen = currentItems
                                              .where((e) =>
                                                  _selectedIds.contains(e.id))
                                              .toList();
                                          _downloadEntries(chosen);
                                        },
                                        icon: const Icon(
                                            Icons.download_outlined,
                                            size: 18),
                                        label: const Text('Download...'),
                                      ),
                                      TextButton.icon(
                                        onPressed: () =>
                                            _moveToBin(_selectedIds.toList()),
                                        icon: const Icon(Icons.delete_outline,
                                            size: 18),
                                        label: const Text('Move to bin'),
                                      ),
                                    ],
                                    TextButton.icon(
                                      onPressed: () => _removeEntries(
                                        _selectedIds.toList(),
                                        alsoDeleteTelegram: false,
                                      ),
                                      icon: const Icon(
                                          Icons.remove_circle_outline,
                                          size: 18),
                                      label: const Text('Remove index'),
                                    ),
                                    TextButton.icon(
                                      style: TextButton.styleFrom(
                                          foregroundColor: pal.danger),
                                      onPressed: () => _removeEntries(
                                        _selectedIds.toList(),
                                        alsoDeleteTelegram: true,
                                      ),
                                      icon: const Icon(
                                          Icons.delete_forever_outlined,
                                          size: 18),
                                      label: const Text('Delete forever'),
                                    ),
                                  ],
                                )
                              : Row(
                                  children: [
                                    Expanded(
                                      child: switch (section) {
                                        ExplorerSection.recent => Text(
                                            'Recent files',
                                            style: TeleVaultTokens.titleMedium
                                                .copyWith(
                                                    color: pal.textPrimary),
                                          ),
                                        ExplorerSection.starred => Text(
                                            'Starred',
                                            style: TeleVaultTokens.titleMedium
                                                .copyWith(
                                                    color: pal.textPrimary),
                                          ),
                                        ExplorerSection.bin => Row(
                                            children: [
                                              Text(
                                                'Bin',
                                                style: TeleVaultTokens
                                                    .titleMedium
                                                    .copyWith(
                                                        color: pal.textPrimary),
                                              ),
                                              const SizedBox(width: 12),
                                              if (currentItems.isNotEmpty)
                                                OutlinedButton.icon(
                                                  onPressed: _emptyBin,
                                                  icon: const Icon(
                                                      Icons.delete_sweep_outlined,
                                                      size: 16),
                                                  label:
                                                      const Text('Empty bin'),
                                                ),
                                            ],
                                          ),
                                        ExplorerSection.drive =>
                                          SingleChildScrollView(
                                            scrollDirection: Axis.horizontal,
                                            child: Row(
                                              children: [
                                                for (int i = 0;
                                                    i < breadcrumbs.length;
                                                    i++) ...[
                                                  if (i > 0)
                                                    Icon(Icons.chevron_right,
                                                        size: 18,
                                                        color: pal.textMuted),
                                                  InkWell(
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            TeleVaultTokens
                                                                .radiusSm),
                                                    onTap: () {
                                                      final target =
                                                          breadcrumbs[i];
                                                      setState(() =>
                                                          _selectedIds.clear());
                                                      ref
                                                          .read(
                                                              currentFolderIdProvider
                                                                  .notifier)
                                                          .state = target.id;
                                                      ref
                                                              .read(
                                                                  folderBreadcrumbsProvider
                                                                      .notifier)
                                                              .state =
                                                          breadcrumbs.sublist(
                                                              0, i + 1);
                                                    },
                                                    child: Padding(
                                                      padding: const EdgeInsets
                                                          .symmetric(
                                                          horizontal: 8,
                                                          vertical: 4),
                                                      child: Text(
                                                        i == 0 &&
                                                                selectedRoot ==
                                                                    'saved_messages'
                                                            ? 'My Drive'
                                                            : breadcrumbs[i]
                                                                .name,
                                                        style: (i ==
                                                                    breadcrumbs
                                                                            .length -
                                                                        1
                                                                ? TeleVaultTokens
                                                                    .titleMedium
                                                                : TeleVaultTokens
                                                                    .bodyMedium)
                                                            .copyWith(
                                                          color: i ==
                                                                  breadcrumbs
                                                                          .length -
                                                                      1
                                                              ? pal.textPrimary
                                                              : pal
                                                                  .textSecondary,
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ],
                                            ),
                                          ),
                                      },
                                    ),
                                    Text(
                                      '${currentItems.length} item(s)',
                                      style: TeleVaultTokens.caption
                                          .copyWith(color: pal.textMuted),
                                    ),
                                    if (currentItems.isNotEmpty) ...[
                                      const SizedBox(width: 8),
                                      IconButton(
                                        tooltip: 'Select all',
                                        icon: Icon(Icons.checklist_rtl,
                                            size: 18, color: pal.textSecondary),
                                        onPressed: () => setState(() {
                                          _selectedIds.addAll(
                                              currentItems.map((e) => e.id));
                                        }),
                                      ),
                                    ],
                                  ],
                                ),
                        ),

                        // Main File Grid / Details List
                        Expanded(
                          child: GestureDetector(
                            behavior: HitTestBehavior.translucent,
                            onSecondaryTapDown: (d) => _showCanvasContextMenu(
                                d.globalPosition, currentItems),
                            child: AnimatedSwitcher(
                              duration: TeleVaultTokens.durationFast,
                              child: entriesAsync.when(
                                loading: () => SkeletonCardGrid(
                                  key: const ValueKey('skeleton'),
                                  isList: !isGrid,
                                ),
                                error: (e, _) => Center(
                                    child: Text('Error loading files: $e')),
                                data: (paged) {
                                  final sorted = _sortItems(paged.items);
                                  if (sorted.isEmpty) {
                                    return Center(
                                      key: const ValueKey('empty'),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            section == ExplorerSection.bin
                                                ? Icons.delete_outline
                                                : Icons.cloud_upload_outlined,
                                            size: 56,
                                            color: pal.textMuted,
                                          ),
                                          const SizedBox(
                                              height: TeleVaultTokens.space12),
                                          Text(
                                            switch (section) {
                                              ExplorerSection.bin =>
                                                'Bin is empty',
                                              ExplorerSection.starred =>
                                                'No starred files or folders yet',
                                              ExplorerSection.recent =>
                                                'No recent files yet',
                                              ExplorerSection.drive =>
                                                'Drop files or folders here, or click "+ New"',
                                            },
                                            style: TeleVaultTokens.titleMedium
                                                .copyWith(
                                                    color: pal.textSecondary),
                                          ),
                                          if (section == ExplorerSection.drive)
                                            Padding(
                                              padding: const EdgeInsets.only(
                                                  top: 6),
                                              child: Text(
                                                'Folders upload recursively preserving nested subfolders · Right-click any item for options',
                                                style: TeleVaultTokens.caption
                                                    .copyWith(
                                                        color: pal.textMuted),
                                              ),
                                            ),
                                        ],
                                      ),
                                    );
                                  }

                                  if (!isGrid) {
                                    return Column(
                                      key: ValueKey('list-${sorted.length}'),
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 16, vertical: 8),
                                          decoration: BoxDecoration(
                                            border: Border(
                                                bottom: BorderSide(
                                                    color: pal.divider)),
                                          ),
                                          child: Row(
                                            children: [
                                              const SizedBox(width: 34),
                                              Expanded(
                                                flex: 5,
                                                child: Text('Name',
                                                    style: TeleVaultTokens
                                                        .caption
                                                        .copyWith(
                                                            color: pal
                                                                .textSecondary,
                                                            fontWeight:
                                                                FontWeight
                                                                    .w600)),
                                              ),
                                              SizedBox(
                                                width: 96,
                                                child: Text('File size',
                                                    style: TeleVaultTokens
                                                        .caption
                                                        .copyWith(
                                                            color: pal
                                                                .textSecondary,
                                                            fontWeight:
                                                                FontWeight
                                                                    .w600)),
                                              ),
                                              SizedBox(
                                                width: 112,
                                                child: Text('Type',
                                                    style: TeleVaultTokens
                                                        .caption
                                                        .copyWith(
                                                            color: pal
                                                                .textSecondary,
                                                            fontWeight:
                                                                FontWeight
                                                                    .w600)),
                                              ),
                                              SizedBox(
                                                width: 108,
                                                child: Text('Modified',
                                                    style: TeleVaultTokens
                                                        .caption
                                                        .copyWith(
                                                            color: pal
                                                                .textSecondary,
                                                            fontWeight:
                                                                FontWeight
                                                                    .w600)),
                                              ),
                                              const SizedBox(width: 76),
                                            ],
                                          ),
                                        ),
                                        Expanded(
                                          child: ListView.separated(
                                            padding: EdgeInsets.only(
                                                bottom: (!_trayDismissed &&
                                                        hasAnyJobs)
                                                    ? 96
                                                    : 16),
                                            itemCount: sorted.length,
                                            separatorBuilder: (_, __) =>
                                                Divider(
                                                    height: 1,
                                                    color: pal.divider),
                                            itemBuilder: (ctx, i) {
                                              final entry = sorted[i];
                                              return _DriveListRow(
                                                entry: entry,
                                                selected: _selectedIds
                                                    .contains(entry.id),
                                                menuItems: _buildEntryMenuItems(
                                                    entry, section),
                                                onToggleSelect: () =>
                                                    _toggleSelect(entry.id),
                                                onOpen: () => _openEntry(entry),
                                                onSecondaryTap: (pos) =>
                                                    _showEntryContextMenu(
                                                        entry, pos, section),
                                                onAction: (act) =>
                                                    _handleEntryAction(
                                                        entry, act),
                                              );
                                            },
                                          ),
                                        ),
                                      ],
                                    );
                                  }

                                  final folders =
                                      sorted.where((e) => e.isDir).toList();
                                  final files =
                                      sorted.where((e) => !e.isDir).toList();

                                  return CustomScrollView(
                                    key: ValueKey('grid-${sorted.length}'),
                                    slivers: [
                                      if (folders.isNotEmpty) ...[
                                        SliverToBoxAdapter(
                                          child: Padding(
                                            padding: const EdgeInsets.fromLTRB(
                                                16, 16, 16, 8),
                                            child: Text('Folders',
                                                style: TeleVaultTokens
                                                    .titleMedium
                                                    .copyWith(
                                                        color:
                                                            pal.textSecondary)),
                                          ),
                                        ),
                                        SliverPadding(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 16),
                                          sliver: SliverGrid(
                                            gridDelegate:
                                                const SliverGridDelegateWithMaxCrossAxisExtent(
                                              maxCrossAxisExtent: 240,
                                              mainAxisExtent: 56,
                                              mainAxisSpacing: 10,
                                              crossAxisSpacing: 10,
                                            ),
                                            delegate:
                                                SliverChildBuilderDelegate(
                                              (ctx, i) {
                                                final f = folders[i];
                                                return _DriveFolderTile(
                                                  entry: f,
                                                  selected: _selectedIds
                                                      .contains(f.id),
                                                  menuItems:
                                                      _buildEntryMenuItems(
                                                          f, section),
                                                  onToggleSelect: () =>
                                                      _toggleSelect(f.id),
                                                  onOpen: () => _openEntry(f),
                                                  onSecondaryTap: (pos) =>
                                                      _showEntryContextMenu(
                                                          f, pos, section),
                                                  onAction: (act) =>
                                                      _handleEntryAction(
                                                          f, act),
                                                );
                                              },
                                              childCount: folders.length,
                                            ),
                                          ),
                                        ),
                                      ],
                                      if (files.isNotEmpty) ...[
                                        SliverToBoxAdapter(
                                          child: Padding(
                                            padding: const EdgeInsets.fromLTRB(
                                                16, 18, 16, 8),
                                            child: Text('Files',
                                                style: TeleVaultTokens
                                                    .titleMedium
                                                    .copyWith(
                                                        color:
                                                            pal.textSecondary)),
                                          ),
                                        ),
                                        SliverPadding(
                                          padding: EdgeInsets.fromLTRB(
                                            16,
                                            0,
                                            16,
                                            (!_trayDismissed && hasAnyJobs)
                                                ? 110
                                                : 24,
                                          ),
                                          sliver: SliverGrid(
                                            gridDelegate:
                                                const SliverGridDelegateWithMaxCrossAxisExtent(
                                              maxCrossAxisExtent: 230,
                                              mainAxisSpacing: 12,
                                              crossAxisSpacing: 12,
                                              childAspectRatio: 0.96,
                                            ),
                                            delegate:
                                                SliverChildBuilderDelegate(
                                              (ctx, i) {
                                                final file = files[i];
                                                return _DriveFileCard(
                                                  entry: file,
                                                  selected: _selectedIds
                                                      .contains(file.id),
                                                  thumbFuture: file.hasThumbnail
                                                      ? _thumbFutureFor(file.id)
                                                      : null,
                                                  menuItems:
                                                      _buildEntryMenuItems(
                                                          file, section),
                                                  onToggleSelect: () =>
                                                      _toggleSelect(file.id),
                                                  onOpen: () =>
                                                      _openEntry(file),
                                                  onSecondaryTap: (pos) =>
                                                      _showEntryContextMenu(
                                                          file, pos, section),
                                                  onAction: (act) =>
                                                      _handleEntryAction(
                                                          file, act),
                                                );
                                              },
                                              childCount: files.length,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  );
                                },
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),

              // ---------------------------------------------------------------
              // Floating Google Drive-Style Upload & Transfer Progress Tray
              // ---------------------------------------------------------------
              if (hasAnyJobs && !_trayDismissed)
                Positioned(
                  right: 20,
                  bottom: 16,
                  child: _FloatingTransferTray(
                    jobs: trayJobs,
                    speedMap: _speedMap,
                    expanded: _trayExpanded,
                    onToggleExpand: () =>
                        setState(() => _trayExpanded = !_trayExpanded),
                    onClose: () => setState(() => _trayDismissed = true),
                    onCancelJob: (id) => transfer_api.cancelTransfer(jobId: id),
                    onResumeJob: (id) => transfer_api.resumeTransfer(jobId: id),
                    onOpenQueueTab: () => ref
                        .read(activeNavProvider.notifier)
                        .state = NavSection.transfers,
                  ),
                ),

              // Drag Overlay
              if (_dragging)
                Positioned.fill(
                  child: Container(
                    color: pal.brandPrimary.withValues(alpha: 0.14),
                    child: Center(
                      child: Card(
                        child: Padding(
                          padding:
                              const EdgeInsets.all(TeleVaultTokens.space24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.cloud_upload_rounded,
                                  size: 48, color: pal.brandPrimary),
                              const SizedBox(height: 12),
                              Text(
                                _zipFolders
                                    ? 'Drop files or folders (ZIP mode) to upload'
                                    : 'Drop files or nested folders to upload to TeleVault',
                                style: TeleVaultTokens.titleLarge
                                    .copyWith(color: pal.brandPrimary),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FloatingTransferTray extends StatelessWidget {
  const _FloatingTransferTray({
    required this.jobs,
    required this.speedMap,
    required this.expanded,
    required this.onToggleExpand,
    required this.onClose,
    required this.onCancelJob,
    required this.onResumeJob,
    required this.onOpenQueueTab,
  });

  final List<TransferJobDto> jobs;
  final Map<String, _SpeedSample> speedMap;
  final bool expanded;
  final VoidCallback onToggleExpand;
  final VoidCallback onClose;
  final ValueChanged<String> onCancelJob;
  final ValueChanged<String> onResumeJob;
  final VoidCallback onOpenQueueTab;

  @override
  Widget build(BuildContext context) {
    final pal = Theme.of(context).extension<TeleVaultPalette>()!;
    final active = jobs
        .where((j) =>
            j.state == 'running' ||
            j.state == 'queued' ||
            j.state == 'verifying' ||
            j.state == 'flood_wait')
        .toList();
    final uploadingCount = active.where((j) => j.kind != 'download').length;
    final downloadingCount = active.where((j) => j.kind == 'download').length;

    var totalBytes = BigInt.zero;
    var doneBytes = BigInt.zero;
    double totalSpeedBps = 0;
    for (final j in active) {
      totalBytes += j.bytesTotal;
      doneBytes += j.bytesDone;
      totalSpeedBps += speedMap[j.id]?.bps ?? 0;
    }
    final aggPct = totalBytes > BigInt.zero
        ? (doneBytes.toDouble() / totalBytes.toDouble()).clamp(0.0, 1.0)
        : 0.0;
    final aggEta = _formatEta(
      remainingBytes: (totalBytes - doneBytes).toDouble().clamp(0, double.infinity),
      bps: totalSpeedBps,
    );

    final headerTitle = active.isEmpty
        ? '${jobs.length} transfer(s) finished'
        : uploadingCount > 0 && downloadingCount > 0
            ? 'Uploading $uploadingCount · Downloading $downloadingCount'
            : uploadingCount > 0
                ? 'Uploading $uploadingCount item${uploadingCount == 1 ? '' : 's'}'
                : 'Downloading $downloadingCount item${downloadingCount == 1 ? '' : 's'}';

    return Material(
      elevation: 10,
      color: pal.cardElevated,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(TeleVaultTokens.radiusLg),
        side: BorderSide(color: pal.cardStroke),
      ),
      child: SizedBox(
        width: 376,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Header
            InkWell(
              onTap: onToggleExpand,
              borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(TeleVaultTokens.radiusLg)),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                child: Row(
                  children: [
                    if (active.isNotEmpty) ...[
                      SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          value: aggPct > 0 ? aggPct : null,
                          strokeWidth: 2.4,
                          color: pal.brandPrimary,
                        ),
                      ),
                      const SizedBox(width: 10),
                    ] else ...[
                      Icon(Icons.check_circle, size: 18, color: pal.success),
                      const SizedBox(width: 10),
                    ],
                    Expanded(
                      child: Text(
                        headerTitle,
                        style: TeleVaultTokens.titleMedium
                            .copyWith(color: pal.textPrimary),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Full Transfer Queue',
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.open_in_new, size: 16),
                      onPressed: onOpenQueueTab,
                    ),
                    IconButton(
                      tooltip: expanded ? 'Collapse' : 'Expand',
                      visualDensity: VisualDensity.compact,
                      icon: Icon(
                        expanded
                            ? Icons.keyboard_arrow_down
                            : Icons.keyboard_arrow_up,
                        size: 20,
                      ),
                      onPressed: onToggleExpand,
                    ),
                    IconButton(
                      tooltip: 'Hide',
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: onClose,
                    ),
                  ],
                ),
              ),
            ),

            if (active.isNotEmpty)
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                color: pal.navSurface,
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        totalSpeedBps > 0
                            ? '${(aggPct * 100).round()}% · ${_formatSpeed(totalSpeedBps)} · $aggEta'
                            : 'Starting transfer... (${(aggPct * 100).round()}%)',
                        style: TeleVaultTokens.caption
                            .copyWith(color: pal.textSecondary),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (active.isNotEmpty)
                      TextButton(
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: const Size(0, 26),
                        ),
                        onPressed: () {
                          for (final j in active) {
                            onCancelJob(j.id);
                          }
                        },
                        child: const Text('Cancel all'),
                      ),
                  ],
                ),
              ),

            if (expanded) ...[
              Divider(height: 1, color: pal.divider),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: jobs.length,
                  itemBuilder: (ctx, i) {
                    final j = jobs[i];
                    final pct = j.bytesTotal > BigInt.zero
                        ? (j.bytesDone.toDouble() / j.bytesTotal.toDouble())
                            .clamp(0.0, 1.0)
                        : (j.state == 'completed' ? 1.0 : 0.0);
                    final bps = speedMap[j.id]?.bps ?? 0;
                    final eta = _formatEta(
                      remainingBytes: (j.bytesTotal - j.bytesDone)
                          .toDouble()
                          .clamp(0, double.infinity),
                      bps: bps,
                    );
                    final statusSub = switch (j.state) {
                      'running' =>
                        '${(pct * 100).round()}% · ${formatBytes(j.bytesDone)} / ${formatBytes(j.bytesTotal)}${bps > 0 ? ' · $eta' : ''}',
                      'verifying' => 'Verifying checksum...',
                      'queued' => 'Waiting in queue...',
                      'flood_wait' => 'Telegram rate limit backoff...',
                      'completed' =>
                        '${j.kind == 'download' ? 'Downloaded' : 'Uploaded'} · ${formatBytes(j.bytesTotal)}',
                      'failed' => j.errorMessage ?? 'Failed',
                      'cancelled' => 'Cancelled',
                      _ => j.state,
                    };

                    return Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 8),
                      child: Row(
                        children: [
                          Icon(
                            j.kind == 'download'
                                ? Icons.download_rounded
                                : Icons.upload_rounded,
                            size: 18,
                            color: j.state == 'failed'
                                ? pal.danger
                                : pal.brandPrimary,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  j.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TeleVaultTokens.bodyMedium
                                      .copyWith(color: pal.textPrimary),
                                ),
                                Text(
                                  statusSub,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TeleVaultTokens.caption.copyWith(
                                    fontSize: 11,
                                    color: j.state == 'failed'
                                        ? pal.danger
                                        : pal.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          if (j.state == 'completed')
                            Icon(Icons.check_circle,
                                size: 20, color: pal.success)
                          else if (j.state == 'failed' || j.state == 'paused')
                            IconButton(
                              tooltip: 'Retry',
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.refresh, size: 18),
                              onPressed: () => onResumeJob(j.id),
                            )
                          else if (j.state == 'cancelled')
                            Icon(Icons.cancel_outlined,
                                size: 18, color: pal.textMuted)
                          else
                            Stack(
                              alignment: Alignment.center,
                              children: [
                                SizedBox(
                                  width: 24,
                                  height: 24,
                                  child: CircularProgressIndicator(
                                    value: j.state == 'running' && pct > 0
                                        ? pct
                                        : null,
                                    strokeWidth: 2.5,
                                    color: pal.brandPrimary,
                                    backgroundColor: pal.divider,
                                  ),
                                ),
                                InkWell(
                                  onTap: () => onCancelJob(j.id),
                                  child: const Icon(Icons.close, size: 11),
                                ),
                              ],
                            ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SidebarSectionTile extends StatelessWidget {
  const _SidebarSectionTile({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final pal = Theme.of(context).extension<TeleVaultPalette>()!;
    return Container(
      margin: const EdgeInsets.only(bottom: 2),
      decoration: BoxDecoration(
        color: active
            ? pal.brandPrimary.withValues(alpha: 0.14)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(TeleVaultTokens.radiusPill),
      ),
      child: ListTile(
        dense: true,
        visualDensity: VisualDensity.compact,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(TeleVaultTokens.radiusPill),
        ),
        onTap: onTap,
        leading: Icon(
          icon,
          size: 18,
          color: active ? pal.brandPrimary : pal.textSecondary,
        ),
        title: Text(
          label,
          style: TeleVaultTokens.bodyMedium.copyWith(
            color: active ? pal.brandPrimary : pal.textPrimary,
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }
}

class _DriveFolderTile extends StatelessWidget {
  const _DriveFolderTile({
    required this.entry,
    required this.selected,
    required this.menuItems,
    required this.onToggleSelect,
    required this.onOpen,
    required this.onSecondaryTap,
    required this.onAction,
  });

  final DriveEntryDto entry;
  final bool selected;
  final List<PopupMenuEntry<String>> menuItems;
  final VoidCallback onToggleSelect;
  final VoidCallback onOpen;
  final ValueChanged<Offset> onSecondaryTap;
  final ValueChanged<String> onAction;

  @override
  Widget build(BuildContext context) {
    final pal = Theme.of(context).extension<TeleVaultPalette>()!;
    return GestureDetector(
      onSecondaryTapDown: (d) => onSecondaryTap(d.globalPosition),
      child: Material(
        color: selected
            ? pal.brandPrimary.withValues(alpha: 0.16)
            : pal.cardSurface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(TeleVaultTokens.radiusMd),
          side: BorderSide(
            color: selected ? pal.brandPrimary : pal.cardStroke,
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(TeleVaultTokens.radiusMd),
          onTap: onOpen,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              children: [
                GestureDetector(
                  onTap: onToggleSelect,
                  child: Icon(
                    selected ? Icons.check_box : Icons.folder_rounded,
                    size: 22,
                    color: selected ? pal.brandPrimary : pal.warning,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    entry.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TeleVaultTokens.bodyMedium.copyWith(
                      color: pal.textPrimary,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                if (entry.isStarred)
                  Padding(
                    padding: const EdgeInsets.only(right: 2),
                    child: Icon(Icons.star, size: 14, color: pal.warning),
                  ),
                PopupMenuButton<String>(
                  tooltip: 'More actions',
                  padding: EdgeInsets.zero,
                  icon: const Icon(Icons.more_vert, size: 18),
                  onSelected: onAction,
                  itemBuilder: (_) => menuItems,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DriveFileCard extends StatelessWidget {
  const _DriveFileCard({
    required this.entry,
    required this.selected,
    required this.thumbFuture,
    required this.menuItems,
    required this.onToggleSelect,
    required this.onOpen,
    required this.onSecondaryTap,
    required this.onAction,
  });

  final DriveEntryDto entry;
  final bool selected;
  final Future<Uint8List?>? thumbFuture;
  final List<PopupMenuEntry<String>> menuItems;
  final VoidCallback onToggleSelect;
  final VoidCallback onOpen;
  final ValueChanged<Offset> onSecondaryTap;
  final ValueChanged<String> onAction;

  @override
  Widget build(BuildContext context) {
    final pal = Theme.of(context).extension<TeleVaultPalette>()!;
    final style = _fileStyleFor(entry, pal);

    return GestureDetector(
      onSecondaryTapDown: (d) => onSecondaryTap(d.globalPosition),
      child: Material(
        color: selected
            ? pal.brandPrimary.withValues(alpha: 0.14)
            : pal.cardSurface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(TeleVaultTokens.radiusLg),
          side: BorderSide(
            color: selected ? pal.brandPrimary : pal.cardStroke,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(TeleVaultTokens.radiusLg),
          onTap: onOpen,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    GestureDetector(
                      onTap: onToggleSelect,
                      child: Icon(
                        selected ? Icons.check_box : style.icon,
                        size: 18,
                        color: selected ? pal.brandPrimary : style.color,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        entry.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TeleVaultTokens.bodyMedium.copyWith(
                          color: pal.textPrimary,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    if (entry.isStarred)
                      Padding(
                        padding: const EdgeInsets.only(right: 2),
                        child: Icon(Icons.star, size: 14, color: pal.warning),
                      ),
                    if (entry.vaultId != null)
                      Padding(
                        padding: const EdgeInsets.only(right: 2),
                        child: Icon(
                          entry.isLocked ? Icons.lock : Icons.lock_open,
                          size: 14,
                          color: entry.isLocked ? pal.danger : pal.success,
                        ),
                      ),
                    PopupMenuButton<String>(
                      tooltip: 'More actions',
                      padding: EdgeInsets.zero,
                      icon: const Icon(Icons.more_vert, size: 18),
                      onSelected: onAction,
                      itemBuilder: (_) => menuItems,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: ClipRRect(
                    borderRadius:
                        BorderRadius.circular(TeleVaultTokens.radiusMd),
                    child: Container(
                      color: pal.navSurface,
                      child: thumbFuture != null
                          ? FutureBuilder<Uint8List?>(
                              future: thumbFuture,
                              builder: (ctx, snap) {
                                final bytes = snap.data;
                                if (bytes != null && bytes.isNotEmpty) {
                                  return Image.memory(bytes, fit: BoxFit.cover);
                                }
                                return _TypeBadgePlaceholder(
                                    style: style, name: entry.name);
                              },
                            )
                          : _TypeBadgePlaceholder(
                              style: style, name: entry.name),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Text(
                      formatBytes(entry.sizeBytes),
                      style: TeleVaultTokens.caption
                          .copyWith(color: pal.textSecondary),
                    ),
                    if (entry.isChunked)
                      Text(
                        ' · ${entry.chunkCount} parts',
                        style: TeleVaultTokens.caption
                            .copyWith(color: pal.textMuted),
                      ),
                    const Spacer(),
                    Text(
                      _formatShortDate(entry.modifiedUnix),
                      style: TeleVaultTokens.caption
                          .copyWith(color: pal.textMuted),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DriveListRow extends StatelessWidget {
  const _DriveListRow({
    required this.entry,
    required this.selected,
    required this.menuItems,
    required this.onToggleSelect,
    required this.onOpen,
    required this.onSecondaryTap,
    required this.onAction,
  });

  final DriveEntryDto entry;
  final bool selected;
  final List<PopupMenuEntry<String>> menuItems;
  final VoidCallback onToggleSelect;
  final VoidCallback onOpen;
  final ValueChanged<Offset> onSecondaryTap;
  final ValueChanged<String> onAction;

  @override
  Widget build(BuildContext context) {
    final pal = Theme.of(context).extension<TeleVaultPalette>()!;
    final style = _fileStyleFor(entry, pal);

    return GestureDetector(
      onSecondaryTapDown: (d) => onSecondaryTap(d.globalPosition),
      child: Material(
        color: selected
            ? pal.brandPrimary.withValues(alpha: 0.12)
            : Colors.transparent,
        child: InkWell(
          onTap: onOpen,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              children: [
                Checkbox(
                  value: selected,
                  visualDensity: VisualDensity.compact,
                  onChanged: (_) => onToggleSelect(),
                ),
                const SizedBox(width: 4),
                Icon(style.icon, size: 20, color: style.color),
                const SizedBox(width: 10),
                Expanded(
                  flex: 5,
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          entry.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TeleVaultTokens.bodyMedium
                              .copyWith(color: pal.textPrimary),
                        ),
                      ),
                      if (entry.isStarred) ...[
                        const SizedBox(width: 6),
                        Icon(Icons.star, size: 14, color: pal.warning),
                      ],
                      if (entry.vaultId != null) ...[
                        const SizedBox(width: 6),
                        Icon(
                          entry.isLocked ? Icons.lock : Icons.lock_open,
                          size: 14,
                          color: entry.isLocked ? pal.danger : pal.success,
                        ),
                      ],
                    ],
                  ),
                ),
                SizedBox(
                  width: 96,
                  child: Text(
                    entry.isDir ? '—' : formatBytes(entry.sizeBytes),
                    style: TeleVaultTokens.caption
                        .copyWith(color: pal.textSecondary),
                  ),
                ),
                SizedBox(
                  width: 112,
                  child: Text(
                    entry.isDir ? 'Folder' : style.label,
                    overflow: TextOverflow.ellipsis,
                    style: TeleVaultTokens.caption
                        .copyWith(color: pal.textSecondary),
                  ),
                ),
                SizedBox(
                  width: 108,
                  child: Text(
                    _formatShortDate(entry.modifiedUnix),
                    style:
                        TeleVaultTokens.caption.copyWith(color: pal.textMuted),
                  ),
                ),
                SizedBox(
                  width: 76,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      if (!entry.isDir)
                        IconButton(
                          tooltip: 'Download...',
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.download_outlined, size: 18),
                          onPressed: () => onAction('download'),
                        ),
                      PopupMenuButton<String>(
                        tooltip: 'More actions',
                        padding: EdgeInsets.zero,
                        icon: const Icon(Icons.more_vert, size: 18),
                        onSelected: onAction,
                        itemBuilder: (_) => menuItems,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final pal = Theme.of(context).extension<TeleVaultPalette>()!;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 150,
            child: Text(
              label,
              style:
                  TeleVaultTokens.caption.copyWith(color: pal.textSecondary),
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: TeleVaultTokens.bodyMedium
                  .copyWith(color: pal.textPrimary, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }
}

class _TypeBadgePlaceholder extends StatelessWidget {
  const _TypeBadgePlaceholder({required this.style, required this.name});

  final _FileStyle style;
  final String name;

  @override
  Widget build(BuildContext context) {
    final ext = _extensionBadge(name, style.label);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(style.icon, size: 36, color: style.color),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: style.color.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(
              ext,
              style: TextStyle(
                color: style.color,
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.5,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FileStyle {
  const _FileStyle(this.icon, this.color, this.label);

  final IconData icon;
  final Color color;
  final String label;
}

_FileStyle _fileStyleFor(DriveEntryDto entry, TeleVaultPalette pal) {
  if (entry.isDir) {
    return _FileStyle(Icons.folder_rounded, pal.warning, 'Folder');
  }
  final mime = entry.mimeType.toLowerCase();
  final lowerName = entry.name.toLowerCase();
  if (mime.startsWith('image/') ||
      lowerName.endsWith('.png') ||
      lowerName.endsWith('.jpg') ||
      lowerName.endsWith('.jpeg') ||
      lowerName.endsWith('.webp') ||
      lowerName.endsWith('.gif')) {
    return _FileStyle(Icons.image_outlined, pal.accentTeal, 'Image');
  }
  if (mime.startsWith('video/') ||
      lowerName.endsWith('.mp4') ||
      lowerName.endsWith('.mkv') ||
      lowerName.endsWith('.mov') ||
      lowerName.endsWith('.webm') ||
      lowerName.endsWith('.avi') ||
      lowerName.endsWith('.m4v')) {
    return _FileStyle(Icons.movie_outlined, pal.danger, 'Video');
  }
  if (mime.startsWith('audio/') ||
      lowerName.endsWith('.mp3') ||
      lowerName.endsWith('.flac') ||
      lowerName.endsWith('.wav') ||
      lowerName.endsWith('.m4a') ||
      lowerName.endsWith('.ogg')) {
    return _FileStyle(Icons.audiotrack_outlined, pal.brandPrimary, 'Audio');
  }
  if (mime == 'application/pdf' || lowerName.endsWith('.pdf')) {
    return _FileStyle(Icons.picture_as_pdf_outlined, pal.danger, 'PDF');
  }
  if (lowerName.endsWith('.pptx')) {
    return _FileStyle(Icons.slideshow_outlined, pal.warning, 'Slides');
  }
  if (lowerName.endsWith('.xlsx') ||
      lowerName.endsWith('.csv') ||
      lowerName.endsWith('.tsv')) {
    return _FileStyle(Icons.table_chart_outlined, pal.success, 'Sheet');
  }
  if (lowerName.endsWith('.docx')) {
    return _FileStyle(Icons.article_outlined, pal.info, 'Document');
  }
  if (lowerName.endsWith('.zip') ||
      lowerName.endsWith('.7z') ||
      lowerName.endsWith('.rar') ||
      lowerName.endsWith('.tar') ||
      lowerName.endsWith('.gz')) {
    return _FileStyle(Icons.folder_zip_outlined, pal.warning, 'Archive');
  }
  if (mime.startsWith('text/') ||
      lowerName.endsWith('.txt') ||
      lowerName.endsWith('.md') ||
      lowerName.endsWith('.json')) {
    return _FileStyle(Icons.description_outlined, pal.info, 'Text');
  }
  return _FileStyle(
      Icons.insert_drive_file_outlined, pal.brandPrimary, 'File');
}

String _extensionBadge(String name, String fallback) {
  final dot = name.lastIndexOf('.');
  if (dot > 0 && dot < name.length - 1) {
    final ext = name.substring(dot + 1).toUpperCase();
    if (ext.length <= 5) return ext;
  }
  return fallback.toUpperCase();
}

String _formatShortDate(int unixSeconds) {
  if (unixSeconds <= 0) return '—';
  final dt =
      DateTime.fromMillisecondsSinceEpoch(unixSeconds * 1000, isUtc: true)
          .toLocal();
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  return '${months[dt.month - 1]} ${dt.day}, ${dt.year}';
}

String _formatFullDate(int unixSeconds) {
  if (unixSeconds <= 0) return '—';
  final dt =
      DateTime.fromMillisecondsSinceEpoch(unixSeconds * 1000, isUtc: true)
          .toLocal();
  final h = dt.hour.toString().padLeft(2, '0');
  final m = dt.minute.toString().padLeft(2, '0');
  return '${_formatShortDate(unixSeconds)} at $h:$m';
}

String _formatSpeed(double bps) {
  if (bps < 1024) return '${bps.round()} B/s';
  if (bps < 1024 * 1024) return '${(bps / 1024).toStringAsFixed(1)} KB/s';
  return '${(bps / (1024 * 1024)).toStringAsFixed(1)} MB/s';
}

String _formatEta({required double remainingBytes, required double bps}) {
  if (bps <= 1) return 'calculating...';
  final secs = (remainingBytes / bps).ceil();
  if (secs < 60) return '~${secs}s left';
  final mins = secs ~/ 60;
  final remS = secs % 60;
  if (mins < 60) return '~${mins}m ${remS}s left';
  final hrs = mins ~/ 60;
  final remM = mins % 60;
  return '~${hrs}h ${remM}m left';
}
