import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../src/rust/api/transfers.dart' as transfer_api;
import '../state/providers.dart';
import '../theme/design_tokens.dart';
import '../widgets/shimmer_skeleton.dart';

class TransfersScreen extends ConsumerStatefulWidget {
  const TransfersScreen({super.key});

  @override
  ConsumerState<TransfersScreen> createState() => _TransfersScreenState();
}

class _TransfersScreenState extends ConsumerState<TransfersScreen> {
  int _maxUploads = 2;
  int _maxDownloads = 3;

  Future<void> _updateConcurrency(int up, int dl) async {
    setState(() {
      _maxUploads = up;
      _maxDownloads = dl;
    });
    await transfer_api.setTransferConcurrency(
      maxUploads: up,
      maxDownloads: dl,
    );
  }

  @override
  Widget build(BuildContext context) {
    final pal = Theme.of(context).extension<TeleVaultPalette>()!;
    final streamAsync = ref.watch(transferStreamProvider);

    return Column(
      children: [
        Container(
          padding: const EdgeInsets.all(TeleVaultTokens.space16),
          decoration: BoxDecoration(
            color: pal.cardSurface,
            border: Border(bottom: BorderSide(color: pal.divider)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Live Durable Transfer Queue',
                        style: TeleVaultTokens.titleLarge
                            .copyWith(color: pal.textPrimary)),
                    Text(
                      'Exponential FloodWait backoff · Atomic .tv-dl-tmp byte verification',
                      style: TeleVaultTokens.caption
                          .copyWith(color: pal.textSecondary),
                    ),
                  ],
                ),
              ),
              Text('Uploads: $_maxUploads', style: TeleVaultTokens.caption),
              SizedBox(
                width: 120,
                child: Slider(
                  value: _maxUploads.toDouble(),
                  min: 1,
                  max: 6,
                  divisions: 5,
                  onChanged: (v) =>
                      _updateConcurrency(v.round(), _maxDownloads),
                ),
              ),
              Text('Downloads: $_maxDownloads', style: TeleVaultTokens.caption),
              SizedBox(
                width: 120,
                child: Slider(
                  value: _maxDownloads.toDouble(),
                  min: 1,
                  max: 6,
                  divisions: 5,
                  onChanged: (v) =>
                      _updateConcurrency(_maxUploads, v.round()),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: streamAsync.when(
            loading: () => const SkeletonCardGrid(count: 6, isList: true),
            error: (e, _) => Center(child: Text('Transfer stream error: $e')),
            data: (snap) {
              if (snap.jobs.isEmpty) {
                return Center(
                  child: Text(
                    'No transfers queued yet.',
                    style: TeleVaultTokens.bodyMedium
                        .copyWith(color: pal.textSecondary),
                  ),
                );
              }
              return ListView.separated(
                padding: const EdgeInsets.all(TeleVaultTokens.space16),
                itemCount: snap.jobs.length,
                separatorBuilder: (_, __) =>
                    const SizedBox(height: TeleVaultTokens.space8),
                itemBuilder: (_, i) {
                  final j = snap.jobs[i];
                  final total = j.bytesTotal.toDouble();
                  final done = j.bytesDone.toDouble();
                  final pct = total > 0 ? (done / total).clamp(0.0, 1.0) : 0.0;
                  final nowSec =
                      DateTime.now().millisecondsSinceEpoch ~/ 1000;
                  final floodSec = j.nextRetryUnix != null
                      ? (j.nextRetryUnix!.toInt() - nowSec).clamp(0, 9999)
                      : 0;

                  return Card(
                    child: Padding(
                      padding: const EdgeInsets.all(TeleVaultTokens.space12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                j.kind == 'download'
                                    ? Icons.download_outlined
                                    : Icons.upload_outlined,
                                color: pal.brandPrimary,
                              ),
                              const SizedBox(width: TeleVaultTokens.space8),
                              Expanded(
                                child: Text(
                                  j.name,
                                  style: TeleVaultTokens.titleMedium,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              Chip(
                                label: Text(
                                  j.state == 'flood_wait' && floodSec > 0
                                      ? 'FloodWait ${floodSec}s'
                                      : '${j.state.toUpperCase()} (${j.partIndex}/${j.partTotal})',
                                ),
                              ),
                              const SizedBox(width: TeleVaultTokens.space8),
                              if (j.state == 'running' || j.state == 'queued')
                                IconButton(
                                  tooltip: 'Pause',
                                  icon: const Icon(Icons.pause_circle_outline),
                                  onPressed: () =>
                                      transfer_api.pauseTransfer(jobId: j.id),
                                ),
                              if (j.state == 'paused' || j.state == 'failed')
                                IconButton(
                                  tooltip: 'Resume / Retry',
                                  icon: const Icon(Icons.play_circle_outline),
                                  onPressed: () =>
                                      transfer_api.resumeTransfer(jobId: j.id),
                                ),
                              if (j.state != 'completed' &&
                                  j.state != 'cancelled')
                                IconButton(
                                  tooltip: 'Cancel',
                                  icon: const Icon(Icons.cancel_outlined),
                                  onPressed: () =>
                                      transfer_api.cancelTransfer(jobId: j.id),
                                ),
                            ],
                          ),
                          const SizedBox(height: TeleVaultTokens.space8),
                          LinearProgressIndicator(value: pct),
                          const SizedBox(height: TeleVaultTokens.space4),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                '${formatBytes(j.bytesDone)} / ${formatBytes(j.bytesTotal)}',
                                style: TeleVaultTokens.caption
                                    .copyWith(color: pal.textSecondary),
                              ),
                              if (j.errorMessage != null)
                                Expanded(
                                  child: Text(
                                    j.errorMessage!,
                                    textAlign: TextAlign.right,
                                    overflow: TextOverflow.ellipsis,
                                    style: TeleVaultTokens.caption
                                        .copyWith(color: pal.danger),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}
