import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../src/rust/api/sync.dart' as sync_api;
import '../src/rust/api/types.dart';
import '../src/rust/api/vault.dart' as vault_api;
import '../state/providers.dart';
import '../theme/design_tokens.dart';
import '../widgets/shimmer_skeleton.dart';

class SyncVaultsScreen extends ConsumerStatefulWidget {
  const SyncVaultsScreen({super.key});

  @override
  ConsumerState<SyncVaultsScreen> createState() => _SyncVaultsScreenState();
}

class _SyncVaultsScreenState extends ConsumerState<SyncVaultsScreen> {
  SyncPlanPreviewDto? _preview;
  bool _busySync = false;

  Future<void> _addMapping() async {
    final localDir = await FilePicker.platform.getDirectoryPath();
    if (localDir == null || !mounted) return;
    final roots = ref.read(rootsProvider).valueOrNull ?? [];
    if (roots.isEmpty) return;

    String rootId = roots.first.id;
    SyncDirectionDto dir = SyncDirectionDto.bidirectional;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Map Local Folder for 3-Way Sync'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Local: $localDir', style: TeleVaultTokens.caption),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: rootId,
                decoration: const InputDecoration(labelText: 'Telegram Root'),
                items: roots
                    .map((r) => DropdownMenuItem(value: r.id, child: Text(r.title)))
                    .toList(),
                onChanged: (v) => setS(() => rootId = v ?? rootId),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<SyncDirectionDto>(
                initialValue: dir,
                decoration: const InputDecoration(labelText: 'Sync Direction'),
                items: const [
                  DropdownMenuItem(
                    value: SyncDirectionDto.bidirectional,
                    child: Text('Bidirectional (3-way diff)'),
                  ),
                  DropdownMenuItem(
                    value: SyncDirectionDto.uploadOnly,
                    child: Text('Upload Only'),
                  ),
                  DropdownMenuItem(
                    value: SyncDirectionDto.downloadOnly,
                    child: Text('Download Only'),
                  ),
                ],
                onChanged: (v) => setS(() => dir = v ?? dir),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Save Mapping')),
          ],
        ),
      ),
    );

    if (ok == true) {
      await sync_api.addSyncMapping(
        localPath: localDir,
        rootId: rootId,
        remoteFolderId: null,
        direction: dir,
      );
      ref.invalidate(syncMappingsProvider);
    }
  }

  Future<void> _checkSync(String mappingId) async {
    setState(() => _busySync = true);
    try {
      final p = await sync_api.runSyncCheck(mappingId: mappingId);
      setState(() => _preview = p);
      if (p.conflicts.isNotEmpty && mounted) {
        await _openConflictDialog(p);
      }
    } finally {
      if (mounted) setState(() => _busySync = false);
    }
  }

  Future<void> _openConflictDialog(SyncPlanPreviewDto preview) async {
    final choices = {
      for (final c in preview.conflicts) c.relPath: ConflictChoiceDto.keepBoth,
    };

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text('Resolve ${preview.conflicts.length} Sync Conflict(s)'),
          content: SizedBox(
            width: 560,
            height: 320,
            child: ListView.separated(
              itemCount: preview.conflicts.length,
              separatorBuilder: (_, __) => const Divider(),
              itemBuilder: (_, i) {
                final c = preview.conflicts[i];
                return Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(c.relPath, style: TeleVaultTokens.titleMedium),
                          Text(
                            'Local: ${formatBytes(c.localSize)} · Remote: ${formatBytes(c.remoteSize)}',
                            style: TeleVaultTokens.caption,
                          ),
                        ],
                      ),
                    ),
                    DropdownButton<ConflictChoiceDto>(
                      value: choices[c.relPath],
                      items: const [
                        DropdownMenuItem(
                            value: ConflictChoiceDto.keepLocal,
                            child: Text('Keep Local')),
                        DropdownMenuItem(
                            value: ConflictChoiceDto.keepRemote,
                            child: Text('Keep Remote')),
                        DropdownMenuItem(
                            value: ConflictChoiceDto.keepBoth,
                            child: Text('Keep Both')),
                      ],
                      onChanged: (v) {
                        if (v != null) setS(() => choices[c.relPath] = v);
                      },
                    ),
                  ],
                );
              },
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Apply Choices')),
          ],
        ),
      ),
    );

    if (ok == true) {
      final updated = await sync_api.resolveSyncConflicts(
        mappingId: preview.mappingId,
        resolutions: choices.entries
            .map((e) => ConflictResolutionDto(relPath: e.key, choice: e.value))
            .toList(),
      );
      setState(() => _preview = updated);
    }
  }

  Future<void> _executeSync(SyncPlanPreviewDto preview) async {
    bool confirmMass = false;
    if (preview.requiresMassDeleteConfirm) {
      final pct = (preview.deletionRatio * 100).toStringAsFixed(1);
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Mass-Deletion Safety Guard (>50%)'),
          content: Text(
            'This sync plan would delete $pct% of the synced tree '
            '(${preview.localDeletes} local, ${preview.remoteDeletes} remote). '
            'Confirm only if these deletions are intentional.',
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Abort Sync')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Confirm Deletions'),
            ),
          ],
        ),
      );
      if (ok != true) return;
      confirmMass = true;
    }

    await sync_api.executeSyncPlan(
      mappingId: preview.mappingId,
      confirmMassDelete: confirmMass,
    );
    setState(() => _preview = null);
    ref.invalidate(syncMappingsProvider);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Sync plan executed safely.')),
      );
    }
  }

  Future<void> _createVault() async {
    final labelCtrl = TextEditingController();
    final passCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Create AES-256-GCM Vault Key'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
                controller: labelCtrl,
                decoration: const InputDecoration(labelText: 'Vault Label')),
            const SizedBox(height: 8),
            TextField(
              controller: passCtrl,
              obscureText: true,
              decoration: const InputDecoration(
                  labelText: 'Passphrase (min 8 chars, Argon2id)'),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Create Vault')),
        ],
      ),
    );
    if (ok != true) return;
    final bundle = await vault_api.createVaultKey(
      label: labelCtrl.text.trim(),
      passphrase: passCtrl.text,
    );
    ref.invalidate(vaultKeysProvider);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Export Vault Recovery Key'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Store this 256-bit recovery key offline. It is shown once and can unlock your encrypted Vault files if you forget the passphrase.',
            ),
            const SizedBox(height: 12),
            SelectableText(
              bundle.recoveryKeyHex,
              style: const TextStyle(
                fontFamily: TeleVaultTokens.fontFamilyMono,
                fontSize: 12,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () =>
                Clipboard.setData(ClipboardData(text: bundle.recoveryKeyHex)),
            child: const Text('Copy Key'),
          ),
          FilledButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Saved')),
        ],
      ),
    );
  }

  Future<void> _unlockVault(VaultKeyDto vault) async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Unlock Vault: ${vault.label}'),
        content: TextField(
          controller: ctrl,
          obscureText: true,
          decoration: const InputDecoration(
              labelText: 'Passphrase or 64-char Recovery Key'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Unlock')),
        ],
      ),
    );
    if (ok == true) {
      await vault_api.unlockVault(
          vaultId: vault.id, passphraseOrRecovery: ctrl.text);
      ref.invalidate(vaultKeysProvider);
      ref.invalidate(folderEntriesProvider);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = Theme.of(context).extension<TeleVaultPalette>()!;
    final mappingsAsync = ref.watch(syncMappingsProvider);
    final vaultsAsync = ref.watch(vaultKeysProvider);

    return ListView(
      padding: const EdgeInsets.all(TeleVaultTokens.space24),
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('3-Way Folder Sync & Encrypted Vaults',
                      style: TeleVaultTokens.displayLarge
                          .copyWith(color: pal.textPrimary)),
                  Text(
                    'Compares Local vs Remote vs Synced baseline · >50% mass-deletion guard · Client-side AES-256-GCM',
                    style: TeleVaultTokens.bodyMedium
                        .copyWith(color: pal.textSecondary),
                  ),
                ],
              ),
            ),
            FilledButton.icon(
              onPressed: _addMapping,
              icon: const Icon(Icons.add),
              label: const Text('Map Sync Folder'),
            ),
            const SizedBox(width: TeleVaultTokens.space8),
            OutlinedButton.icon(
              onPressed: _createVault,
              icon: const Icon(Icons.vpn_key_outlined),
              label: const Text('New Vault Key'),
            ),
          ],
        ),
        const SizedBox(height: TeleVaultTokens.space20),
        if (_preview != null) ...[
          Card(
            color: _preview!.pausedRemoteOffline ||
                    _preview!.requiresMassDeleteConfirm
                ? pal.warning.withValues(alpha: 0.12)
                : pal.cardElevated,
            child: Padding(
              padding: const EdgeInsets.all(TeleVaultTokens.space16),
              child: Row(
                children: [
                  Icon(Icons.compare_arrows, color: pal.brandPrimary),
                  const SizedBox(width: TeleVaultTokens.space12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Sync Plan: ${_preview!.uploads} uploads, ${_preview!.downloads} downloads, '
                          '${_preview!.localDeletes + _preview!.remoteDeletes} deletions '
                          '(${(_preview!.deletionRatio * 100).toStringAsFixed(1)}%)',
                          style: TeleVaultTokens.titleMedium,
                        ),
                        if (_preview!.blockReason != null)
                          Text(_preview!.blockReason!,
                              style: TeleVaultTokens.caption
                                  .copyWith(color: pal.danger)),
                      ],
                    ),
                  ),
                  if (_preview!.conflicts.isNotEmpty)
                    OutlinedButton(
                      onPressed: () => _openConflictDialog(_preview!),
                      child: const Text('Resolve Conflicts'),
                    ),
                  const SizedBox(width: TeleVaultTokens.space8),
                  FilledButton(
                    onPressed: _preview!.pausedRemoteOffline ||
                            _preview!.conflicts.isNotEmpty
                        ? null
                        : () => _executeSync(_preview!),
                    child: const Text('Execute Plan'),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: TeleVaultTokens.space16),
        ],
        Text('Sync Folder Mappings',
            style: TeleVaultTokens.titleLarge.copyWith(color: pal.textPrimary)),
        const SizedBox(height: TeleVaultTokens.space8),
        mappingsAsync.when(
          loading: () => const ShimmerBox(height: 110),
          error: (e, _) => Text('Error: $e'),
          data: (mappings) {
            if (mappings.isEmpty) {
              return const Card(
                child: Padding(
                  padding: EdgeInsets.all(TeleVaultTokens.space16),
                  child: Text('No folder mappings yet. Click "Map Sync Folder" to begin.'),
                ),
              );
            }
            return Column(
              children: mappings
                  .map((m) => Card(
                        margin: const EdgeInsets.only(
                            bottom: TeleVaultTokens.space8),
                        child: ListTile(
                          leading: const Icon(Icons.sync_outlined),
                          title: Text(m.localPath),
                          subtitle: Text(
                              'Root: ${m.rootId} · Mode: ${m.direction.name}'),
                          trailing: FilledButton.tonal(
                            onPressed:
                                _busySync ? null : () => _checkSync(m.id),
                            child: const Text('Run 3-Way Check'),
                          ),
                        ),
                      ))
                  .toList(),
            );
          },
        ),
        const SizedBox(height: TeleVaultTokens.space24),
        Text('AES-256-GCM Vault Keys',
            style: TeleVaultTokens.titleLarge.copyWith(color: pal.textPrimary)),
        const SizedBox(height: TeleVaultTokens.space8),
        vaultsAsync.when(
          loading: () => const ShimmerBox(height: 96),
          error: (e, _) => Text('Error: $e'),
          data: (vaults) {
            if (vaults.isEmpty) {
              return const Card(
                child: Padding(
                  padding: EdgeInsets.all(TeleVaultTokens.space16),
                  child: Text('No client-side Vault keys created yet.'),
                ),
              );
            }
            return Column(
              children: vaults
                  .map((v) => Card(
                        margin: const EdgeInsets.only(
                            bottom: TeleVaultTokens.space8),
                        child: ListTile(
                          leading: Icon(
                            v.isUnlocked ? Icons.lock_open : Icons.lock,
                            color: v.isUnlocked ? pal.success : pal.danger,
                          ),
                          title: Text(v.label),
                          subtitle: Text(v.isUnlocked
                              ? 'Unlocked in memory (DEK active)'
                              : 'Locked — fails closed on read/upload'),
                          trailing: v.isUnlocked
                              ? OutlinedButton(
                                  onPressed: () async {
                                    await vault_api.lockVault(vaultId: v.id);
                                    ref.invalidate(vaultKeysProvider);
                                    ref.invalidate(folderEntriesProvider);
                                  },
                                  child: const Text('Lock Vault'),
                                )
                              : FilledButton(
                                  onPressed: () => _unlockVault(v),
                                  child: const Text('Unlock'),
                                ),
                        ),
                      ))
                  .toList(),
            );
          },
        ),
      ],
    );
  }
}
