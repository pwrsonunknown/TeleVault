import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../src/rust/api.dart' as core_api;
import '../src/rust/api/auth.dart' as auth_api;
import '../src/rust/api/server.dart' as server_api;
import '../src/rust/api/storage.dart' as storage_api;
import '../src/rust/api/sync.dart' as sync_api;
import '../src/rust/api/transfers.dart' as transfer_api;
import '../src/rust/api/types.dart';
import '../src/rust/api/vault.dart' as vault_api;

enum NavSection {
  home,
  explorer,
  syncVaults,
  transfers,
  mountSettings,
}

enum ExplorerSection {
  drive,
  recent,
  starred,
  bin,
}

final activeNavProvider = StateProvider<NavSection>((_) => NavSection.home);
final explorerSectionProvider =
    StateProvider<ExplorerSection>((_) => ExplorerSection.drive);
final themeModeProvider = StateProvider<ThemeMode>((_) => ThemeMode.system);
final coreStatusProvider = StateProvider<CoreStatus?>((_) => null);

final apiCredsPreviewProvider = FutureProvider<ApiCredsPreviewDto>((ref) async {
  return auth_api.getApiCredsPreview();
});

final rootsProvider = FutureProvider<List<DriveRootDto>>((ref) async {
  return storage_api.listRoots();
});

final selectedRootIdProvider = StateProvider<String>((_) => 'saved_messages');
final currentFolderIdProvider = StateProvider<String?>((_) => null);
final folderBreadcrumbsProvider =
    StateProvider<List<({String? id, String name})>>(
  (_) => [(id: null, name: 'Root')],
);
final explorerQueryProvider = StateProvider<String>((_) => '');
final explorerGridModeProvider = StateProvider<bool>((_) => true);

final folderEntriesProvider = FutureProvider<PagedEntriesDto>((ref) async {
  final section = ref.watch(explorerSectionProvider);
  final rootId = ref.watch(selectedRootIdProvider);
  final folderId = ref.watch(currentFolderIdProvider);
  final q = ref.watch(explorerQueryProvider).trim().toLowerCase();

  if (section == ExplorerSection.recent) {
    var items = await storage_api.listRecentEntries(limit: 120);
    if (q.isNotEmpty) {
      items = items.where((e) => e.name.toLowerCase().contains(q)).toList();
    }
    return PagedEntriesDto(totalCount: BigInt.from(items.length), items: items);
  }
  if (section == ExplorerSection.starred) {
    var items = await storage_api.listStarredEntries();
    if (q.isNotEmpty) {
      items = items.where((e) => e.name.toLowerCase().contains(q)).toList();
    }
    return PagedEntriesDto(totalCount: BigInt.from(items.length), items: items);
  }
  if (section == ExplorerSection.bin) {
    var items = await storage_api.listBinEntries();
    if (q.isNotEmpty) {
      items = items.where((e) => e.name.toLowerCase().contains(q)).toList();
    }
    return PagedEntriesDto(totalCount: BigInt.from(items.length), items: items);
  }

  return storage_api.listFolder(
    rootId: rootId,
    folderId: folderId,
    offset: 0,
    limit: 500,
    query: q.isEmpty ? null : q,
  );
});

final transferStreamProvider = StreamProvider<TransferSnapshotDto>((ref) {
  return transfer_api.subscribeTransfers();
});

final vaultKeysProvider = FutureProvider<List<VaultKeyDto>>((ref) async {
  return vault_api.listVaultKeys();
});

final syncMappingsProvider = FutureProvider<List<SyncMappingDto>>((ref) async {
  return sync_api.listSyncMappings();
});

final loopbackConfigProvider = StateProvider<LoopbackServerConfigDto>(
  (_) => const LoopbackServerConfigDto(
    webdavEnabled: false,
    webdavWritable: false,
    apiEnabled: false,
    port: 8551,
  ),
);

final loopbackStatusProvider =
    StateProvider<LoopbackServerStatusDto?>((_) => null);

final windowsStatusProvider =
    StateProvider<WindowsIntegrationStatusDto?>((_) => null);

Future<void> refreshCoreStatus(WidgetRef ref, String appDataDir) async {
  final st = await core_api.initCore(appDataDir: appDataDir);
  ref.read(coreStatusProvider.notifier).state = st;
  ref.invalidate(apiCredsPreviewProvider);
}

Future<void> applyLoopbackConfig(
  WidgetRef ref,
  LoopbackServerConfigDto cfg,
) async {
  ref.read(loopbackConfigProvider.notifier).state = cfg;
  final status = await server_api.configureLoopbackServer(config: cfg);
  ref.read(loopbackStatusProvider.notifier).state = status;
}

String formatBytes(BigInt bytes) {
  final val = bytes.toDouble();
  if (val < 1024) return '${bytes.toInt()} B';
  if (val < 1024 * 1024) return '${(val / 1024).toStringAsFixed(1)} KB';
  if (val < 1024 * 1024 * 1024) {
    return '${(val / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(val / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}
