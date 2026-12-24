import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_acrylic/flutter_acrylic.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';
import 'package:window_manager/window_manager.dart';
import 'screens/auth_screen.dart';
import 'screens/cloud_explorer_screen.dart';
import 'screens/home_dashboard_screen.dart';
import 'screens/mount_settings_screen.dart';
import 'screens/sync_vaults_screen.dart';
import 'screens/transfers_screen.dart';
import 'src/rust/api.dart' as core_api;
import 'src/rust/frb_generated.dart';
import 'state/providers.dart';
import 'theme/app_theme.dart';
import 'theme/design_tokens.dart';
import 'widgets/shimmer_skeleton.dart';
import 'widgets/support_dialog.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();

  // Load core_rust.dll directly from executable directory when staged in Release
  final exeDir = File(Platform.resolvedExecutable).parent.path;
  final bundledDll = File('$exeDir\\core_rust.dll');
  await RustLib.init(
    externalLibrary:
        bundledDll.existsSync() ? ExternalLibrary.open(bundledDll.path) : null,
  );

  if (Platform.isWindows) {
    await windowManager.ensureInitialized();
    await Window.initialize();
    const winOpts = WindowOptions(
      size: Size(1240, 780),
      minimumSize: Size(960, 640),
      center: true,
      title: 'TeleVault',
      titleBarStyle: TitleBarStyle.hidden,
    );
    await windowManager.waitUntilReadyToShow(winOpts, () async {
      await windowManager.show();
      await windowManager.focus();
      await Window.setEffect(
        effect: WindowEffect.mica,
        dark: false,
      );
    });
  }

  runApp(const ProviderScope(child: TeleVaultApp()));
}

class TeleVaultApp extends ConsumerWidget {
  const TeleVaultApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(themeModeProvider);
    return MaterialApp(
      title: 'TeleVault',
      debugShowCheckedModeBanner: false,
      theme: TeleVaultTheme.light(),
      darkTheme: TeleVaultTheme.dark(),
      themeMode: mode,
      home: const _TeleVaultShell(),
    );
  }
}

class _TeleVaultShell extends ConsumerStatefulWidget {
  const _TeleVaultShell();

  @override
  ConsumerState<_TeleVaultShell> createState() => _TeleVaultShellState();
}

class _TeleVaultShellState extends ConsumerState<_TeleVaultShell> {
  bool _booting = true;
  bool _authenticated = false;
  bool _supporterUnlocked = false;
  bool _supportChecked = false;
  String? _bootError;

  @override
  void initState() {
    super.initState();
    _bootCore();
  }

  Future<void> _bootCore() async {
    try {
      final supportDir = await getApplicationSupportDirectory();
      final status = await core_api.initCore(appDataDir: supportDir.path);
      final supportState = await SupportStateStore.load();
      ref.read(coreStatusProvider.notifier).state = status;
      if (mounted) {
        setState(() {
          _authenticated = status.sessionAuthenticated;
          _supporterUnlocked = supportState.supporterUnlocked;
          _booting = false;
        });
        _maybeScheduleSupportPrompt(supportState);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _bootError = e.toString();
          _booting = false;
        });
      }
    }
  }

  Future<void> _maybeScheduleSupportPrompt(SupportState supportState) async {
    if (_supportChecked) return;
    _supportChecked = true;
    final due = SupportStateStore.shouldAutoPrompt(
      supportState,
      DateTime.now().toUtc().millisecondsSinceEpoch,
    );
    await SupportStateStore.save(supportState);
    if (!due || !mounted) return;
    await Future.delayed(const Duration(seconds: 2));
    if (!mounted) return;
    await _openSupportModal(requireCooldown: true);
  }

  Future<void> _openSupportModal({required bool requireCooldown}) async {
    final activated = await showSupportDialog(
      context,
      requireCooldown: requireCooldown,
      alreadySupporter: _supporterUnlocked,
    );
    if (activated == true) {
      final st = await SupportStateStore.load();
      st.supporterUnlocked = true;
      st.lastPromptUtcMs = DateTime.now().toUtc().millisecondsSinceEpoch;
      await SupportStateStore.save(st);
      if (mounted) {
        setState(() => _supporterUnlocked = true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = Theme.of(context).extension<TeleVaultPalette>()!;
    final activeNav = ref.watch(activeNavProvider);

    return Scaffold(
      backgroundColor: pal.canvasBase,
      body: Column(
        children: [
          // Custom PC Manager Title Bar
          GestureDetector(
            onPanStart: (_) => windowManager.startDragging(),
            child: Container(
              height: TeleVaultTokens.titleBarHeight,
              padding: const EdgeInsets.symmetric(
                  horizontal: TeleVaultTokens.space12),
              decoration: BoxDecoration(
                color: pal.navSurface,
                border: Border(bottom: BorderSide(color: pal.divider)),
              ),
              child: Row(
                children: [
                  Icon(Icons.cloud_done_outlined,
                      size: 18, color: pal.brandPrimary),
                  const SizedBox(width: TeleVaultTokens.space8),
                  Text('TeleVault',
                      style: TeleVaultTokens.titleMedium
                          .copyWith(color: pal.textPrimary)),
                  const SizedBox(width: TeleVaultTokens.space8),
                  Text('Private Telegram Drive',
                      style: TeleVaultTokens.caption
                          .copyWith(color: pal.textMuted)),
                  if (_supporterUnlocked) ...[
                    const SizedBox(width: TeleVaultTokens.space8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: TeleVaultTokens.space8,
                        vertical: TeleVaultTokens.space2,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF59E0B).withValues(alpha: 0.18),
                        borderRadius:
                            BorderRadius.circular(TeleVaultTokens.radiusPill),
                        border: Border.all(
                            color: const Color(0xFFF59E0B).withValues(alpha: 0.5)),
                      ),
                      child: const Text(
                        'SUPPORTER',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFFF59E0B),
                        ),
                      ),
                    ),
                  ],
                  const Spacer(),
                  IconButton(
                    iconSize: 16,
                    onPressed: () => windowManager.minimize(),
                    icon: const Icon(Icons.remove),
                  ),
                  IconButton(
                    iconSize: 16,
                    onPressed: () async {
                      if (await windowManager.isMaximized()) {
                        await windowManager.unmaximize();
                      } else {
                        await windowManager.maximize();
                      }
                    },
                    icon: const Icon(Icons.crop_square),
                  ),
                  IconButton(
                    iconSize: 16,
                    onPressed: () => windowManager.close(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: AnimatedSwitcher(
              duration: TeleVaultTokens.durationNormal,
              child: _booting
                  ? const Padding(
                      key: ValueKey('boot-skeleton'),
                      padding: EdgeInsets.all(TeleVaultTokens.space24),
                      child: SkeletonCardGrid(count: 6),
                    )
                  : _bootError != null
                      ? Center(
                          key: const ValueKey('boot-error'),
                          child: Text('Core startup failed: $_bootError'),
                        )
                      : !_authenticated
                          ? AuthScreen(
                              key: const ValueKey('auth'),
                              onAuthenticated: () =>
                                  setState(() => _authenticated = true),
                            )
                          : Row(
                              key: const ValueKey('workspace'),
                              children: [
                                _PcManagerNavRail(
                                  selected: activeNav,
                                  supporterUnlocked: _supporterUnlocked,
                                  onSelect: (n) => ref
                                      .read(activeNavProvider.notifier)
                                      .state = n,
                                  onOpenSupport: () =>
                                      _openSupportModal(requireCooldown: false),
                                ),
                                Expanded(
                                  child: AnimatedSwitcher(
                                    duration: TeleVaultTokens.durationFast,
                                    child: switch (activeNav) {
                                      NavSection.home =>
                                        const HomeDashboardScreen(
                                            key: ValueKey('home')),
                                      NavSection.explorer =>
                                        const CloudExplorerScreen(
                                            key: ValueKey('explorer')),
                                      NavSection.syncVaults =>
                                        const SyncVaultsScreen(
                                            key: ValueKey('sync')),
                                      NavSection.transfers =>
                                        const TransfersScreen(
                                            key: ValueKey('transfers')),
                                      NavSection.mountSettings =>
                                        MountSettingsScreen(
                                          key: const ValueKey('mount'),
                                          onLoggedOut: () => setState(
                                              () => _authenticated = false),
                                        ),
                                    },
                                  ),
                                ),
                              ],
                            ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PcManagerNavRail extends StatelessWidget {
  const _PcManagerNavRail({
    required this.selected,
    required this.supporterUnlocked,
    required this.onSelect,
    required this.onOpenSupport,
  });

  final NavSection selected;
  final bool supporterUnlocked;
  final ValueChanged<NavSection> onSelect;
  final VoidCallback onOpenSupport;

  @override
  Widget build(BuildContext context) {
    final pal = Theme.of(context).extension<TeleVaultPalette>()!;
    const items = [
      (NavSection.home, Icons.health_and_safety_outlined, 'Storage Health'),
      (NavSection.explorer, Icons.folder_outlined, 'Cloud Explorer'),
      (NavSection.syncVaults, Icons.lock_clock_outlined, 'Sync & Vaults'),
      (NavSection.transfers, Icons.swap_vert_circle_outlined, 'Live Transfers'),
      (
        NavSection.mountSettings,
        Icons.settings_outlined,
        'Drive Mount & Settings'
      ),
    ];

    return Container(
      width: TeleVaultTokens.navRailWidth,
      padding: const EdgeInsets.all(TeleVaultTokens.space12),
      decoration: BoxDecoration(
        color: pal.navSurface,
        border: Border(right: BorderSide(color: pal.divider)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final item in items)
            Padding(
              padding: const EdgeInsets.only(bottom: TeleVaultTokens.space4),
              child: InkWell(
                borderRadius: BorderRadius.circular(TeleVaultTokens.radiusMd),
                onTap: () => onSelect(item.$1),
                child: AnimatedContainer(
                  duration: TeleVaultTokens.durationFast,
                  padding: const EdgeInsets.symmetric(
                    horizontal: TeleVaultTokens.space12,
                    vertical: TeleVaultTokens.space12,
                  ),
                  decoration: BoxDecoration(
                    color: selected == item.$1
                        ? pal.cardSurface
                        : Colors.transparent,
                    borderRadius:
                        BorderRadius.circular(TeleVaultTokens.radiusMd),
                    border: selected == item.$1
                        ? Border.all(color: pal.cardStroke)
                        : null,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        item.$2,
                        size: 20,
                        color: selected == item.$1
                            ? pal.brandPrimary
                            : pal.textSecondary,
                      ),
                      const SizedBox(width: TeleVaultTokens.space12),
                      Expanded(
                        child: Text(
                          item.$3,
                          style: TeleVaultTokens.bodyMedium.copyWith(
                            color: selected == item.$1
                                ? pal.textPrimary
                                : pal.textSecondary,
                            fontWeight: selected == item.$1
                                ? FontWeight.w600
                                : FontWeight.w400,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          const Spacer(),
          Padding(
            padding: const EdgeInsets.only(bottom: TeleVaultTokens.space8),
            child: InkWell(
              borderRadius: BorderRadius.circular(TeleVaultTokens.radiusMd),
              onTap: onOpenSupport,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: TeleVaultTokens.space12,
                  vertical: TeleVaultTokens.space8,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFF59E0B).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(TeleVaultTokens.radiusMd),
                  border: Border.all(
                    color: const Color(0xFFF59E0B).withValues(alpha: 0.4),
                  ),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.favorite_outline,
                        size: 16, color: Color(0xFFF59E0B)),
                    const SizedBox(width: TeleVaultTokens.space8),
                    Expanded(
                      child: Text(
                        supporterUnlocked ? 'Supporter ❤' : 'Support Dev ❤',
                        style: TeleVaultTokens.bodyMedium.copyWith(
                          color: const Color(0xFFF59E0B),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Text(
            '127.0.0.1 Loopback Only',
            style: TeleVaultTokens.caption.copyWith(color: pal.textMuted),
          ),
        ],
      ),
    );
  }
}
