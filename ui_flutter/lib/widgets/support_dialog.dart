import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import '../theme/design_tokens.dart';

class SupportState {
  SupportState({
    required this.supporterUnlocked,
    required this.launchCount,
    required this.lastPromptUtcMs,
  });

  bool supporterUnlocked;
  int launchCount;
  int lastPromptUtcMs;

  factory SupportState.empty() => SupportState(
        supporterUnlocked: false,
        launchCount: 0,
        lastPromptUtcMs: 0,
      );

  factory SupportState.fromJson(Map<String, dynamic> json) => SupportState(
        supporterUnlocked: json['supporterUnlocked'] == true,
        launchCount: (json['launchCount'] as num?)?.toInt() ?? 0,
        lastPromptUtcMs: (json['lastPromptUtcMs'] as num?)?.toInt() ?? 0,
      );

  Map<String, dynamic> toJson() => {
        'supporterUnlocked': supporterUnlocked,
        'launchCount': launchCount,
        'lastPromptUtcMs': lastPromptUtcMs,
      };
}

class SupportStateStore {
  static Future<File> _stateFile() async {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}${Platform.pathSeparator}support_state.json');
  }

  static Future<SupportState> load() async {
    try {
      final f = await _stateFile();
      if (await f.exists()) {
        final raw = await f.readAsString();
        final map = jsonDecode(raw) as Map<String, dynamic>;
        return SupportState.fromJson(map);
      }
    } catch (_) {}
    return SupportState.empty();
  }

  static Future<void> save(SupportState state) async {
    try {
      final f = await _stateFile();
      await f.parent.create(recursive: true);
      await f.writeAsString(jsonEncode(state.toJson()));
    } catch (_) {}
  }

  static bool shouldAutoPrompt(SupportState state, int nowUtcMs) {
    if (state.supporterUnlocked) return false;
    state.launchCount = (state.launchCount < 0 ? 0 : state.launchCount) + 1;
    final due = state.launchCount == 1 ||
        state.lastPromptUtcMs <= 0 ||
        (nowUtcMs - state.lastPromptUtcMs) >= const Duration(hours: 72).inMilliseconds ||
        state.launchCount % 5 == 0;
    if (due) {
      state.lastPromptUtcMs = nowUtcMs;
    }
    return due;
  }
}

Future<bool?> showSupportDialog(
  BuildContext context, {
  required bool requireCooldown,
  required bool alreadySupporter,
}) {
  return showDialog<bool>(
    context: context,
    barrierDismissible: !requireCooldown || alreadySupporter,
    builder: (ctx) => _SupportDialog(
      requireCooldown: requireCooldown,
      alreadySupporter: alreadySupporter,
    ),
  );
}

class _SupportDialog extends StatefulWidget {
  const _SupportDialog({
    required this.requireCooldown,
    required this.alreadySupporter,
  });

  final bool requireCooldown;
  final bool alreadySupporter;

  @override
  State<_SupportDialog> createState() => _SupportDialogState();
}

class _SupportDialogState extends State<_SupportDialog> {
  Timer? _timer;
  int _secondsLeft = 0;

  @override
  void initState() {
    super.initState();
    if (widget.requireCooldown && !widget.alreadySupporter) {
      _secondsLeft = 5;
      _timer = Timer.periodic(const Duration(seconds: 1), (t) {
        if (!mounted) {
          t.cancel();
          return;
        }
        setState(() {
          _secondsLeft--;
          if (_secondsLeft <= 0) {
            t.cancel();
          }
        });
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pal = Theme.of(context).extension<TeleVaultPalette>()!;
    const amber = Color(0xFFF59E0B);
    final canContinue = _secondsLeft <= 0;

    return Dialog(
      backgroundColor: pal.cardSurface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(TeleVaultTokens.radiusXl),
        side: const BorderSide(color: amber, width: 1.3),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Padding(
          padding: const EdgeInsets.all(TeleVaultTokens.space24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: TeleVaultTokens.space8,
                      vertical: TeleVaultTokens.space4,
                    ),
                    decoration: BoxDecoration(
                      color: amber.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(TeleVaultTokens.radiusSm),
                    ),
                    child: const Text(
                      'INDIE DEV STORY',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: amber,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ),
                  const SizedBox(width: TeleVaultTokens.space12),
                  Expanded(
                    child: Text(
                      'Support TeleVault',
                      style: TeleVaultTokens.titleMedium.copyWith(
                        color: pal.textPrimary,
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: TeleVaultTokens.space12),
              Text(
                'TeleVault was built to turn your own Telegram account into a private, zero-relay desktop cloud drive with Windows DPAPI key protection, AES-256-GCM encrypted Vaults, and native loopback WebDAV mounting — free from subscriptions or tracking.',
                style: TeleVaultTokens.bodyMedium.copyWith(
                  color: pal.textSecondary,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: TeleVaultTokens.space16),
              Center(
                child: Container(
                  padding: const EdgeInsets.all(TeleVaultTokens.space12),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(TeleVaultTokens.radiusLg),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.2),
                        blurRadius: 12,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Image.asset(
                    'assets/support_qr.png',
                    width: 184,
                    height: 184,
                    fit: BoxFit.contain,
                  ),
                ),
              ),
              const SizedBox(height: TeleVaultTokens.space8),
              const Text(
                'Scan with any UPI app (GPay / PhonePe / Paytm / BHIM)',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: amber,
                ),
              ),
              const SizedBox(height: TeleVaultTokens.space12),
              Container(
                padding: const EdgeInsets.all(TeleVaultTokens.space12),
                decoration: BoxDecoration(
                  color: pal.navSurface,
                  borderRadius: BorderRadius.circular(TeleVaultTokens.radiusMd),
                  border: Border.all(color: pal.divider),
                ),
                child: Text(
                  'Supporter Perk: Unlocks the golden Supporter badge and permanently disables periodic reminders. All drive, transfer, preview, and Vault encryption features remain free for everyone.',
                  style: TeleVaultTokens.caption.copyWith(
                    color: pal.textSecondary,
                    height: 1.4,
                  ),
                ),
              ),
              const SizedBox(height: TeleVaultTokens.space16),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  OutlinedButton(
                    onPressed: canContinue ? () => Navigator.of(context).pop(false) : null,
                    child: Text(
                      widget.requireCooldown && !widget.alreadySupporter
                          ? (canContinue ? 'Continue Free (Maybe Later)' : 'Continue Free (${_secondsLeft}s)')
                          : 'Close',
                    ),
                  ),
                  ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFFD97706),
                      foregroundColor: Colors.white,
                    ),
                    onPressed: widget.alreadySupporter ? null : () => Navigator.of(context).pop(true),
                    child: Text(
                      widget.alreadySupporter ? 'Supporter Active' : 'I Donated — Unlock Supporter',
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
