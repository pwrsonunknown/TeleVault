import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../src/rust/api/storage.dart' as storage_api;
import '../src/rust/api/types.dart';
import '../state/providers.dart';
import '../theme/design_tokens.dart';
import '../widgets/radial_gauge.dart';
import '../widgets/shimmer_skeleton.dart';

class HomeDashboardScreen extends ConsumerWidget {
  const HomeDashboardScreen({super.key});

  Future<void> _confirmResetAllCache(
      BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Reset Local Index & Transfers'),
        content: const Text(
          'This removes all cached folders, file entries, linked channel roots, sync mappings, and queued/failed transfer rows from this computer so you start fresh with the current Telegram account.\n\nNothing is deleted from Telegram servers.',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Reset Local Cache'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await storage_api.resetAllCachedAccountData();
      ref.read(selectedRootIdProvider.notifier).state = 'saved_messages';
      ref.read(currentFolderIdProvider.notifier).state = null;
      ref.read(folderBreadcrumbsProvider.notifier).state = [
        (id: null, name: 'Saved Messages')
      ];
      ref.invalidate(rootsProvider);
      ref.invalidate(folderEntriesProvider);
      ref.invalidate(syncMappingsProvider);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text(
                  'Cleared cached index and previous account storage roots.')),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Reset failed: $e')),
        );
      }
    }
  }

  Future<void> _handleRootAction(
    BuildContext context,
    WidgetRef ref,
    DriveRootDto root,
    String action,
  ) async {
    if (action == 'open') {
      ref.read(explorerSectionProvider.notifier).state = ExplorerSection.drive;
      ref.read(selectedRootIdProvider.notifier).state = root.id;
      ref.read(currentFolderIdProvider.notifier).state = null;
      ref.read(folderBreadcrumbsProvider.notifier).state = [
        (id: null, name: root.title)
      ];
      ref.read(activeNavProvider.notifier).state = NavSection.explorer;
      return;
    }

    if (action == 'sync') {
      try {
        final count = await storage_api.syncRemoteRootIndex(
          rootId: root.id,
          maxMessages: 200,
        );
        ref.invalidate(rootsProvider);
        ref.invalidate(folderEntriesProvider);
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Indexed $count item(s) in ${root.title}.')),
          );
        }
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Sync failed: $e')),
          );
        }
      }
      return;
    }

    if (action == 'clear') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Clear Cached Index for "${root.title}"?'),
          content: const Text(
            'Removes all locally indexed files/folders and stale transfer jobs under this storage root without deleting anything on Telegram.',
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
        final removed = await storage_api.clearRootIndex(
          rootId: root.id,
          clearTransfers: true,
        );
        if (ref.read(selectedRootIdProvider) == root.id) {
          ref.read(currentFolderIdProvider.notifier).state = null;
          ref.read(folderBreadcrumbsProvider.notifier).state = [
            (id: null, name: root.title)
          ];
        }
        ref.invalidate(rootsProvider);
        ref.invalidate(folderEntriesProvider);
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
                content: Text(
                    'Removed ${removed.toInt()} cached item(s) from ${root.title}.')),
          );
        }
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Failed to clear cache: $e')),
          );
        }
      }
      return;
    }

    if (action == 'remove_root') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Remove "${root.title}" from TeleVault?'),
          content: const Text(
            'Removes this channel root and all its locally indexed files from TeleVault. The Telegram channel itself is not deleted.',
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Remove Root')),
          ],
        ),
      );
      if (ok != true) return;
      try {
        await storage_api.removeStorageRoot(rootId: root.id);
        if (ref.read(selectedRootIdProvider) == root.id) {
          ref.read(selectedRootIdProvider.notifier).state = 'saved_messages';
          ref.read(currentFolderIdProvider.notifier).state = null;
          ref.read(folderBreadcrumbsProvider.notifier).state = [
            (id: null, name: 'Saved Messages')
          ];
        }
        ref.invalidate(rootsProvider);
        ref.invalidate(folderEntriesProvider);
        ref.invalidate(syncMappingsProvider);
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Removed "${root.title}" from TeleVault.')),
          );
        }
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Failed to remove root: $e')),
          );
        }
      }
    }
  }

  Future<void> _showRootContextMenu(
    BuildContext context,
    WidgetRef ref,
    DriveRootDto root,
    Offset globalPosition,
  ) async {
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        globalPosition.dx,
        globalPosition.dy,
        globalPosition.dx + 1,
        globalPosition.dy + 1,
      ),
      items: [
        const PopupMenuItem(
          value: 'open',
          child: ListTile(
            dense: true,
            leading: Icon(Icons.folder_open_outlined, size: 18),
            title: Text('Open in Cloud Explorer'),
          ),
        ),
        const PopupMenuItem(
          value: 'sync',
          child: ListTile(
            dense: true,
            leading: Icon(Icons.sync, size: 18),
            title: Text('Sync Recent Messages'),
          ),
        ),
        const PopupMenuItem(
          value: 'clear',
          child: ListTile(
            dense: true,
            leading: Icon(Icons.cleaning_services_outlined, size: 18),
            title: Text('Clear Cached Files from Index'),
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
    if (action != null && context.mounted) {
      await _handleRootAction(context, ref, root, action);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pal = Theme.of(context).extension<TeleVaultPalette>()!;
    final rootsAsync = ref.watch(rootsProvider);
    final transfersAsync = ref.watch(transferStreamProvider);
    final vaultsAsync = ref.watch(vaultKeysProvider);
    final loopback = ref.watch(loopbackStatusProvider);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: ListView(
        padding: const EdgeInsets.all(TeleVaultTokens.space24),
        children: [
          FluentReveal(
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Storage Health & Overview',
                          style: TeleVaultTokens.displayLarge
                              .copyWith(color: pal.textPrimary)),
                      const SizedBox(height: TeleVaultTokens.space4),
                      Text(
                        'Direct MTProto connection · Zero external telemetry · DPAPI encrypted metadata',
                        style: TeleVaultTokens.bodyMedium
                            .copyWith(color: pal.textSecondary),
                      ),
                    ],
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: () => _confirmResetAllCache(context, ref),
                  icon: const Icon(Icons.cleaning_services_outlined),
                  label: const Text('Clear Cached Index'),
                ),
                const SizedBox(width: TeleVaultTokens.space8),
                FilledButton.icon(
                  onPressed: () {
                    ref.read(activeNavProvider.notifier).state =
                        NavSection.explorer;
                  },
                  icon: const Icon(Icons.folder_open_outlined),
                  label: const Text('Open Cloud Explorer'),
                ),
              ],
            ),
          ),
          const SizedBox(height: TeleVaultTokens.space20),
          rootsAsync.when(
            loading: () => const Row(
              children: [
                Expanded(child: ShimmerBox(height: 168)),
                SizedBox(width: TeleVaultTokens.space16),
                Expanded(child: ShimmerBox(height: 168)),
                SizedBox(width: TeleVaultTokens.space16),
                Expanded(child: ShimmerBox(height: 168)),
              ],
            ),
            error: (e, _) => Card(
              child: Padding(
                padding: const EdgeInsets.all(TeleVaultTokens.space16),
                child: Text('Failed loading roots: $e'),
              ),
            ),
            data: (roots) {
              var totalBytes = BigInt.zero;
              var totalItems = BigInt.zero;
              for (final r in roots) {
                totalBytes += r.totalBytes;
                totalItems += r.itemCount;
              }
              final snap = transfersAsync.valueOrNull;
              final activeCount =
                  (snap?.activeUploads ?? 0) + (snap?.activeDownloads ?? 0);
              final vaultCount = vaultsAsync.valueOrNull?.length ?? 0;

              return Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: FluentReveal(
                          delayMs: 40,
                          child: _HealthMetricCard(
                            title: 'Indexed Cloud Volume',
                            gaugeValue: totalItems == BigInt.zero
                                ? 0.0
                                : (totalBytes.toDouble() /
                                        (50.0 * 1024 * 1024 * 1024))
                                    .clamp(0.12, 1.0),
                            gaugeLabel: formatBytes(totalBytes),
                            gaugeSub: '${totalItems.toInt()} objects',
                            accent: pal.brandPrimary,
                            footer: '${roots.length} Storage Root(s)',
                          ),
                        ),
                      ),
                      const SizedBox(width: TeleVaultTokens.space16),
                      Expanded(
                        child: FluentReveal(
                          delayMs: 90,
                          child: _HealthMetricCard(
                            title: 'Transfer Pipeline',
                            gaugeValue: activeCount > 0
                                ? (activeCount / 8).clamp(0.1, 1.0)
                                : 0.0,
                            gaugeLabel: '$activeCount',
                            gaugeSub: 'Active tasks',
                            accent: pal.accentTeal,
                            footer:
                                '${snap?.activeUploads ?? 0} up · ${snap?.activeDownloads ?? 0} down',
                          ),
                        ),
                      ),
                      const SizedBox(width: TeleVaultTokens.space16),
                      Expanded(
                        child: FluentReveal(
                          delayMs: 140,
                          child: _HealthMetricCard(
                            title: 'Privacy & Loopback',
                            gaugeValue: 1.0,
                            gaugeLabel:
                                loopback?.running == true ? '127.0.0.1' : 'Locked',
                            gaugeSub: loopback?.running == true
                                ? 'Port ${loopback!.port}'
                                : 'Isolated',
                            accent: pal.success,
                            footer: '$vaultCount AES-256-GCM Vault key(s)',
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: TeleVaultTokens.space24),
                  Row(
                    children: [
                      Text('Telegram Storage Roots',
                          style: TeleVaultTokens.titleLarge
                              .copyWith(color: pal.textPrimary)),
                      const SizedBox(width: TeleVaultTokens.space12),
                      Text(
                        'Right-click any root to clear cached files or remove it',
                        style: TeleVaultTokens.caption
                            .copyWith(color: pal.textMuted),
                      ),
                    ],
                  ),
                  const SizedBox(height: TeleVaultTokens.space12),
                  Wrap(
                    spacing: TeleVaultTokens.space12,
                    runSpacing: TeleVaultTokens.space12,
                    children: roots.map((r) {
                      return SizedBox(
                        width: 320,
                        child: GestureDetector(
                          onSecondaryTapDown: (details) =>
                              _showRootContextMenu(
                                  context, ref, r, details.globalPosition),
                          child: Card(
                            child: InkWell(
                              borderRadius: BorderRadius.circular(
                                  TeleVaultTokens.radiusLg),
                              onTap: () =>
                                  _handleRootAction(context, ref, r, 'open'),
                              child: Padding(
                                padding: const EdgeInsets.all(
                                    TeleVaultTokens.cardPadding),
                                child: Row(
                                  children: [
                                    CircleAvatar(
                                      backgroundColor: pal.brandPrimary
                                          .withValues(alpha: 0.12),
                                      child: Icon(
                                        r.kind == RootKindDto.savedMessages
                                            ? Icons.bookmark_outline
                                            : Icons.campaign_outlined,
                                        color: pal.brandPrimary,
                                      ),
                                    ),
                                    const SizedBox(
                                        width: TeleVaultTokens.space12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(r.title,
                                              style: TeleVaultTokens.titleMedium
                                                  .copyWith(
                                                      color: pal.textPrimary),
                                              overflow: TextOverflow.ellipsis),
                                          Text(
                                            '${formatBytes(r.totalBytes)} · ${r.itemCount} items',
                                            style: TeleVaultTokens.caption
                                                .copyWith(
                                                    color: pal.textSecondary),
                                          ),
                                        ],
                                      ),
                                    ),
                                    PopupMenuButton<String>(
                                      tooltip: 'Root options',
                                      icon: Icon(Icons.more_vert,
                                          size: 18, color: pal.textMuted),
                                      onSelected: (act) =>
                                          _handleRootAction(context, ref, r, act),
                                      itemBuilder: (_) => [
                                        const PopupMenuItem(
                                            value: 'open',
                                            child: Text('Open in Explorer')),
                                        const PopupMenuItem(
                                            value: 'sync',
                                            child: Text('Sync Recent Messages')),
                                        const PopupMenuItem(
                                            value: 'clear',
                                            child: Text(
                                                'Clear Cached Files from Index')),
                                        if (r.kind != RootKindDto.savedMessages)
                                          const PopupMenuItem(
                                              value: 'remove_root',
                                              child: Text('Remove Channel Root')),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _HealthMetricCard extends StatelessWidget {
  const _HealthMetricCard({
    required this.title,
    required this.gaugeValue,
    required this.gaugeLabel,
    required this.gaugeSub,
    required this.accent,
    required this.footer,
  });

  final String title;
  final double gaugeValue;
  final String gaugeLabel;
  final String gaugeSub;
  final Color accent;
  final String footer;

  @override
  Widget build(BuildContext context) {
    final pal = Theme.of(context).extension<TeleVaultPalette>()!;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(TeleVaultTokens.space16),
        child: Column(
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: Text(title,
                  style: TeleVaultTokens.titleMedium
                      .copyWith(color: pal.textPrimary)),
            ),
            const SizedBox(height: TeleVaultTokens.space12),
            RadialHealthGauge(
              progress: gaugeValue,
              valueLabel: gaugeLabel,
              subtitle: gaugeSub,
              accentColor: accent,
            ),
            const SizedBox(height: TeleVaultTokens.space8),
            Text(footer,
                style:
                    TeleVaultTokens.caption.copyWith(color: pal.textSecondary)),
          ],
        ),
      ),
    );
  }
}
