import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../src/rust/api/auth.dart' as auth_api;
import '../src/rust/api/server.dart' as server_api;
import '../src/rust/api/system.dart' as system_api;
import '../src/rust/api/types.dart';
import '../state/providers.dart';
import '../theme/design_tokens.dart';
import '../widgets/uac_shield_button.dart';

class MountSettingsScreen extends ConsumerStatefulWidget {
  const MountSettingsScreen({super.key, required this.onLoggedOut});

  final VoidCallback onLoggedOut;

  @override
  ConsumerState<MountSettingsScreen> createState() =>
      _MountSettingsScreenState();
}

class _MountSettingsScreenState extends ConsumerState<MountSettingsScreen> {
  final _portCtrl = TextEditingController(text: '8551');
  final _driveCtrl = TextEditingController(text: 'T:');
  bool _uacBusy = false;
  String? _statusMessage;

  @override
  void dispose() {
    _portCtrl.dispose();
    _driveCtrl.dispose();
    super.dispose();
  }

  Future<void> _toggleServer({
    bool? webdavEnabled,
    bool? webdavWritable,
    bool? apiEnabled,
  }) async {
    final cur = ref.read(loopbackConfigProvider);
    final port = int.tryParse(_portCtrl.text.trim()) ?? cur.port;
    final next = LoopbackServerConfigDto(
      webdavEnabled: webdavEnabled ?? cur.webdavEnabled,
      webdavWritable: webdavWritable ?? cur.webdavWritable,
      apiEnabled: apiEnabled ?? cur.apiEnabled,
      port: port.clamp(1024, 65535),
    );
    await applyLoopbackConfig(ref, next);
  }

  Future<void> _runUac(ElevatedActionDto action) async {
    setState(() {
      _uacBusy = true;
      _statusMessage = null;
    });
    try {
      final cfg = ref.read(loopbackConfigProvider);
      final st = await system_api.runElevatedAction(
        action: action,
        port: cfg.port,
      );
      ref.read(windowsStatusProvider.notifier).state = st;
      setState(() => _statusMessage = st.message);
    } catch (e) {
      setState(() => _statusMessage = 'Elevation failed: $e');
    } finally {
      if (mounted) setState(() => _uacBusy = false);
    }
  }

  Future<void> _mountDrive() async {
    try {
      final msg = await system_api.mountWebdavDrive(
          driveLetter: _driveCtrl.text.trim());
      setState(() => _statusMessage = msg);
    } catch (e) {
      setState(() => _statusMessage = e.toString());
    }
  }

  Future<void> _unmountDrive() async {
    try {
      await system_api.unmountWebdavDrive(driveLetter: _driveCtrl.text.trim());
      setState(() => _statusMessage = 'Unmounted ${_driveCtrl.text.trim()}');
    } catch (e) {
      setState(() => _statusMessage = e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = Theme.of(context).extension<TeleVaultPalette>()!;
    final cfg = ref.watch(loopbackConfigProvider);
    final srv = ref.watch(loopbackStatusProvider);
    final win = ref.watch(windowsStatusProvider);
    final themeMode = ref.watch(themeModeProvider);

    return ListView(
      padding: const EdgeInsets.all(TeleVaultTokens.space24),
      children: [
        Text('Drive Mount, Loopback WebDAV & Settings',
            style:
                TeleVaultTokens.displayLarge.copyWith(color: pal.textPrimary)),
        const SizedBox(height: TeleVaultTokens.space4),
        Text(
          'Bound strictly to 127.0.0.1 · SHA-256 capability token auth · UAC isolated to ElevateWorker.exe',
          style:
              TeleVaultTokens.bodyMedium.copyWith(color: pal.textSecondary),
        ),
        const SizedBox(height: TeleVaultTokens.space20),
        if (_statusMessage != null) ...[
          Card(
            color: pal.brandPrimary.withValues(alpha: 0.08),
            child: Padding(
              padding: const EdgeInsets.all(TeleVaultTokens.space12),
              child: Text(_statusMessage!, style: TeleVaultTokens.bodyMedium),
            ),
          ),
          const SizedBox(height: TeleVaultTokens.space12),
        ],
        Card(
          child: Padding(
            padding: const EdgeInsets.all(TeleVaultTokens.space16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Loopback WebDAV & Local REST API (127.0.0.1)',
                    style: TeleVaultTokens.titleLarge),
                const SizedBox(height: TeleVaultTokens.space12),
                Row(
                  children: [
                    SizedBox(
                      width: 120,
                      child: TextField(
                        controller: _portCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Port',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: TeleVaultTokens.space16),
                    Expanded(
                      child: SwitchListTile(
                        title: const Text('Enable Loopback WebDAV Server'),
                        subtitle: const Text(
                            'Exposes /dav/<token>/TeleVault/ strictly on 127.0.0.1'),
                        value: cfg.webdavEnabled,
                        onChanged: (v) => _toggleServer(webdavEnabled: v),
                      ),
                    ),
                  ],
                ),
                SwitchListTile(
                  title: const Text('Allow WebDAV Writes (MKCOL / DELETE)'),
                  subtitle: const Text('Defaults to read-only safety mode'),
                  value: cfg.webdavWritable,
                  onChanged: cfg.webdavEnabled
                      ? (v) => _toggleServer(webdavWritable: v)
                      : null,
                ),
                SwitchListTile(
                  title: const Text('Enable Local REST API (/api/v1)'),
                  subtitle:
                      const Text('Bearer token authenticated OpenAPI endpoint'),
                  value: cfg.apiEnabled,
                  onChanged: (v) => _toggleServer(apiEnabled: v),
                ),
                if (srv?.webdavUrl != null) ...[
                  const Divider(),
                  Row(
                    children: [
                      Expanded(
                        child: SelectableText(
                          srv!.webdavUrl!,
                          style: const TextStyle(
                            fontFamily: TeleVaultTokens.fontFamilyMono,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Copy WebDAV URL',
                        icon: const Icon(Icons.copy),
                        onPressed: () => Clipboard.setData(
                            ClipboardData(text: srv.webdavUrl!)),
                      ),
                      OutlinedButton.icon(
                        onPressed: () async {
                          await server_api.rotateCapabilityToken();
                          await _toggleServer();
                        },
                        icon: const Icon(Icons.refresh),
                        label: const Text('Rotate Token'),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: TeleVaultTokens.space16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(TeleVaultTokens.space16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const UacShieldBadge(size: 18),
                    const SizedBox(width: TeleVaultTokens.space8),
                    Text('Windows File Explorer & UAC Actions',
                        style: TeleVaultTokens.titleLarge),
                  ],
                ),
                const SizedBox(height: TeleVaultTokens.space8),
                Text(
                  'TeleVault.exe remains non-elevated (asInvoker) so Explorer drag-and-drop works. '
                  'Admin actions launch ElevateWorker.exe on demand via ShellExecuteExW("runas").',
                  style: TeleVaultTokens.caption
                      .copyWith(color: pal.textSecondary),
                ),
                const SizedBox(height: TeleVaultTokens.space12),
                if (win != null)
                  Padding(
                    padding:
                        const EdgeInsets.only(bottom: TeleVaultTokens.space12),
                    child: Wrap(
                      spacing: 8,
                      children: [
                        Chip(
                            label: Text(
                                'WebClient: ${win.webclientRunning ? "Running" : "Stopped"}')),
                        Chip(
                            label: Text(
                                'Loopback Firewall: ${win.firewallRulePresent ? "Active" : "Not Set"}')),
                        Chip(
                            label: Text(
                                'Context Menu: ${win.contextMenuRegistered ? "Registered" : "Not Set"}')),
                      ],
                    ),
                  ),
                Wrap(
                  spacing: TeleVaultTokens.space12,
                  runSpacing: TeleVaultTokens.space12,
                  children: [
                    UacActionButton(
                      label: 'Start WebClient Service',
                      busy: _uacBusy,
                      onPressed: () =>
                          _runUac(ElevatedActionDto.enableWebClientService),
                    ),
                    UacActionButton(
                      label: 'Configure Loopback Firewall',
                      busy: _uacBusy,
                      onPressed: () =>
                          _runUac(ElevatedActionDto.configureLoopbackFirewall),
                    ),
                    UacActionButton(
                      label: 'Register Explorer Context Menu',
                      busy: _uacBusy,
                      onPressed: () =>
                          _runUac(ElevatedActionDto.registerExplorerContextMenu),
                    ),
                    UacActionButton(
                      label: 'Check Admin Status',
                      busy: _uacBusy,
                      onPressed: () =>
                          _runUac(ElevatedActionDto.queryAdminStatus),
                    ),
                  ],
                ),
                const SizedBox(height: TeleVaultTokens.space16),
                Row(
                  children: [
                    SizedBox(
                      width: 100,
                      child: TextField(
                        controller: _driveCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Drive',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: TeleVaultTokens.space12),
                    FilledButton.icon(
                      onPressed: cfg.webdavEnabled ? _mountDrive : null,
                      icon: const Icon(Icons.storage),
                      label: const Text('Mount in Explorer'),
                    ),
                    const SizedBox(width: TeleVaultTokens.space8),
                    OutlinedButton(
                      onPressed: _unmountDrive,
                      child: const Text('Unmount'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: TeleVaultTokens.space16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(TeleVaultTokens.space16),
            child: Row(
              children: [
                const Text('Appearance'),
                const SizedBox(width: TeleVaultTokens.space16),
                SegmentedButton<ThemeMode>(
                  segments: const [
                    ButtonSegment(value: ThemeMode.system, label: Text('System')),
                    ButtonSegment(value: ThemeMode.light, label: Text('Light')),
                    ButtonSegment(value: ThemeMode.dark, label: Text('Dark')),
                  ],
                  selected: {themeMode},
                  onSelectionChanged: (s) =>
                      ref.read(themeModeProvider.notifier).state = s.first,
                ),
                const Spacer(),
                OutlinedButton.icon(
                  onPressed: () async {
                    await auth_api.logout();
                    widget.onLoggedOut();
                  },
                  icon: const Icon(Icons.logout),
                  label: const Text('Sign Out'),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
