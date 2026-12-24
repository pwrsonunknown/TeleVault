import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../src/rust/api/auth.dart' as auth_api;
import '../src/rust/api/types.dart';
import '../state/providers.dart';
import '../theme/design_tokens.dart';
import '../widgets/shimmer_skeleton.dart';

class AuthScreen extends ConsumerStatefulWidget {
  const AuthScreen({super.key, required this.onAuthenticated});

  final VoidCallback onAuthenticated;

  @override
  ConsumerState<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends ConsumerState<AuthScreen> {
  final _apiIdController = TextEditingController();
  final _apiHashController = TextEditingController();
  final _phoneController = TextEditingController();
  final _codeController = TextEditingController();
  final _passwordController = TextEditingController();

  bool _busy = false;
  bool _useQrMode = false;
  bool _credsSaved = false;
  bool _editingCreds = false;
  bool _codeSent = false;
  bool _needsPassword = false;
  String? _passwordHint;
  String? _qrUrl;
  String? _error;
  StreamSubscription<QrLoginEvent>? _qrSub;

  @override
  void dispose() {
    _qrSub?.cancel();
    _apiIdController.dispose();
    _apiHashController.dispose();
    _phoneController.dispose();
    _codeController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _saveApiCreds() async {
    final id = int.tryParse(_apiIdController.text.trim());
    final hash = _apiHashController.text.trim();
    if (id == null || id <= 0 || hash.isEmpty) {
      setState(() => _error = 'Enter a valid numeric api_id and api_hash.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await auth_api.saveApiCredentials(apiId: id, apiHash: hash);
      ref.invalidate(apiCredsPreviewProvider);
      setState(() {
        _credsSaved = true;
        _editingCreds = false;
        _useQrMode = false;
        _codeSent = false;
        _needsPassword = false;
        _qrUrl = null;
      });
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sendCode() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await auth_api.startPhoneLogin(phone: _phoneController.text.trim());
      setState(() => _codeSent = true);
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _verifyCode() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final res = await auth_api.submitLoginCode(code: _codeController.text);
      res.when(
        needApiCredentials: () {},
        codeSent: (_) {},
        needPassword: (hint) => setState(() {
          _needsPassword = true;
          _passwordHint = hint;
        }),
        authenticated: (_) => widget.onAuthenticated(),
      );
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _verify2Fa() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await auth_api.submit2FaPassword(password: _passwordController.text);
      widget.onAuthenticated();
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _startQrLogin() {
    _qrSub?.cancel();
    setState(() {
      _useQrMode = true;
      _qrUrl = null;
      _error = null;
    });
    _qrSub = auth_api.startQrLogin().listen((evt) {
      if (!mounted) return;
      evt.when(
        token: (url, _) => setState(() => _qrUrl = url),
        needPassword: (hint) => setState(() {
          _needsPassword = true;
          _passwordHint = hint;
          _useQrMode = false;
        }),
        authenticated: (_) => widget.onAuthenticated(),
        error: (msg) => setState(() => _error = msg),
      );
    }, onError: (e) {
      if (mounted) setState(() => _error = e.toString());
    });
  }

  @override
  Widget build(BuildContext context) {
    final pal = Theme.of(context).extension<TeleVaultPalette>()!;
    final previewAsync = ref.watch(apiCredsPreviewProvider);

    return Scaffold(
      backgroundColor: pal.canvasBase,
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(TeleVaultTokens.space24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(TeleVaultTokens.space24),
                child: previewAsync.when(
                  loading: () => const Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ShimmerBox(height: 28, width: 220),
                      SizedBox(height: 16),
                      ShimmerBox(height: 52),
                      SizedBox(height: 12),
                      ShimmerBox(height: 52),
                    ],
                  ),
                  error: (e, _) => Text('Error: $e'),
                  data: (preview) {
                    final hasCreds =
                        !_editingCreds && (_credsSaved || preview.configured);
                    if (preview.apiIdHint != null &&
                        _apiIdController.text.isEmpty) {
                      _apiIdController.text = preview.apiIdHint.toString();
                    }

                    return AnimatedSwitcher(
                      duration: TeleVaultTokens.durationNormal,
                      child: Column(
                        key: ValueKey(
                            '$hasCreds-$_editingCreds-$_useQrMode-$_codeSent-$_needsPassword'),
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.shield_outlined,
                                  color: pal.brandPrimary, size: 28),
                              const SizedBox(width: TeleVaultTokens.space12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text('TeleVault Direct MTProto',
                                        style: TeleVaultTokens.titleLarge
                                            .copyWith(color: pal.textPrimary)),
                                    Text(
                                      'Zero telemetry · Encrypted DPAPI + AES-256-GCM',
                                      style: TeleVaultTokens.caption
                                          .copyWith(color: pal.textSecondary),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: TeleVaultTokens.space20),
                          if (_error != null) ...[
                            Container(
                              padding:
                                  const EdgeInsets.all(TeleVaultTokens.space12),
                              decoration: BoxDecoration(
                                color: pal.danger.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(
                                    TeleVaultTokens.radiusSm),
                              ),
                              child: Text(_error!,
                                  style: TeleVaultTokens.caption
                                      .copyWith(color: pal.danger)),
                            ),
                            const SizedBox(height: TeleVaultTokens.space12),
                          ],
                          if (!hasCreds) ...[
                            if (preview.fromEnvLocal)
                              Padding(
                                padding: const EdgeInsets.only(
                                    bottom: TeleVaultTokens.space8),
                                child: Text(
                                  'Detected .env.local developer override.',
                                  style: TeleVaultTokens.caption
                                      .copyWith(color: pal.success),
                                ),
                              ),
                            TextField(
                              controller: _apiIdController,
                              decoration: const InputDecoration(
                                labelText: 'Telegram api_id (from my.telegram.org)',
                                border: OutlineInputBorder(),
                              ),
                              keyboardType: TextInputType.number,
                            ),
                            const SizedBox(height: TeleVaultTokens.space12),
                            TextField(
                              controller: _apiHashController,
                              decoration: const InputDecoration(
                                labelText: 'Telegram api_hash',
                                border: OutlineInputBorder(),
                              ),
                              obscureText: true,
                            ),
                            const SizedBox(height: TeleVaultTokens.space16),
                            FilledButton(
                              onPressed: _busy ? null : _saveApiCreds,
                              child: const Text(
                                  'Encrypt & Save API Credentials Locally'),
                            ),
                            if (preview.configured) ...[
                              const SizedBox(height: TeleVaultTokens.space8),
                              TextButton(
                                onPressed: _busy
                                    ? null
                                    : () => setState(() {
                                          _editingCreds = false;
                                          _error = null;
                                        }),
                                child: const Text('Back to Login'),
                              ),
                            ],
                          ] else if (_needsPassword) ...[
                            Text(
                              'Two-Step Verification (2FA)',
                              style: TeleVaultTokens.titleMedium
                                  .copyWith(color: pal.textPrimary),
                            ),
                            if (_passwordHint != null)
                              Padding(
                                padding: const EdgeInsets.only(
                                    top: TeleVaultTokens.space4),
                                child: Text('Hint: $_passwordHint',
                                    style: TeleVaultTokens.caption
                                        .copyWith(color: pal.textSecondary)),
                              ),
                            const SizedBox(height: TeleVaultTokens.space12),
                            TextField(
                              controller: _passwordController,
                              obscureText: true,
                              decoration: const InputDecoration(
                                labelText: 'Cloud Password',
                                border: OutlineInputBorder(),
                              ),
                            ),
                            const SizedBox(height: TeleVaultTokens.space16),
                            FilledButton(
                              onPressed: _busy ? null : _verify2Fa,
                              child: const Text('Unlock Telegram Account'),
                            ),
                          ] else if (_useQrMode) ...[
                            Center(
                              child: _qrUrl == null
                                  ? const ShimmerBox(width: 210, height: 210)
                                  : Container(
                                      padding: const EdgeInsets.all(
                                          TeleVaultTokens.space12),
                                      decoration: BoxDecoration(
                                        color: Colors.white,
                                        borderRadius: BorderRadius.circular(
                                            TeleVaultTokens.radiusMd),
                                      ),
                                      child: QrImageView(
                                        data: _qrUrl!,
                                        size: 200,
                                      ),
                                    ),
                            ),
                            const SizedBox(height: TeleVaultTokens.space12),
                            Text(
                              'Scan in Telegram Mobile → Settings → Devices → Link Desktop Device',
                              textAlign: TextAlign.center,
                              style: TeleVaultTokens.caption
                                  .copyWith(color: pal.textSecondary),
                            ),
                            const SizedBox(height: TeleVaultTokens.space12),
                            TextButton(
                              onPressed: () {
                                _qrSub?.cancel();
                                setState(() => _useQrMode = false);
                              },
                              child: const Text('Use Phone Number Instead'),
                            ),
                          ] else ...[
                            TextField(
                              controller: _phoneController,
                              enabled: !_codeSent,
                              decoration: const InputDecoration(
                                labelText: 'Phone Number (e.g. +14155550100)',
                                border: OutlineInputBorder(),
                              ),
                            ),
                            if (_codeSent) ...[
                              const SizedBox(height: TeleVaultTokens.space12),
                              TextField(
                                controller: _codeController,
                                decoration: const InputDecoration(
                                  labelText: 'Login Code (Telegram / SMS)',
                                  border: OutlineInputBorder(),
                                ),
                              ),
                            ],
                            const SizedBox(height: TeleVaultTokens.space16),
                            FilledButton(
                              onPressed: _busy
                                  ? null
                                  : (_codeSent ? _verifyCode : _sendCode),
                              child: Text(
                                  _codeSent ? 'Sign In' : 'Send Login Code'),
                            ),
                            const SizedBox(height: TeleVaultTokens.space8),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                TextButton.icon(
                                  onPressed: _busy ? null : _startQrLogin,
                                  icon: const Icon(Icons.qr_code_2),
                                  label: const Text('QR Code Login'),
                                ),
                                TextButton(
                                  onPressed: _busy
                                      ? null
                                      : () {
                                          _qrSub?.cancel();
                                          setState(() {
                                            _editingCreds = true;
                                            _credsSaved = false;
                                            _useQrMode = false;
                                            _codeSent = false;
                                            _needsPassword = false;
                                            _error = null;
                                          });
                                        },
                                  child: const Text('Edit API Keys'),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
