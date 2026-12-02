import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../providers/banking_ui_provider.dart';
import '../../../ui/device.dart';
import '../../../ui/snack_bars/snack_bar.dart';
import '../../../ui/widgets/default_container.dart';
import 'helpers/enable_banking_certificate_file_picker.dart';
import 'helpers/pem_file_picker.dart';
import 'widgets/confirm_clear_credentials_dialog.dart';
import 'widgets/confirm_regenerate_key_dialog.dart';

const _applicationsUrl = 'https://enablebanking.com/cp/applications';
const _privacyPolicyUrl = 'https://sossoldi.com/it/docs/privacy-policy/';

// Hidden single-line text fields remove pasted newlines, so reconstruct the PEM envelope before signing or saving its unchanged base64 payload.
String _restorePrivateKeyPem(String value) {
  final match = RegExp(
    r'^-----BEGIN (PRIVATE KEY|RSA PRIVATE KEY)-----\s*([A-Za-z0-9+/=\s]+)-----END \1-----$',
  ).firstMatch(value.trim());
  if (match == null) return value;
  final label = match.group(1)!;
  final payload = match.group(2)!.replaceAll(RegExp(r'\s'), '');
  final lines = <String>[];
  for (var offset = 0; offset < payload.length; offset += 64) {
    final end = offset + 64 < payload.length ? offset + 64 : payload.length;
    lines.add(payload.substring(offset, end));
  }
  return '-----BEGIN $label-----\n${lines.join('\n')}\n-----END $label-----';
}

class EnableBankingSetupPage extends ConsumerStatefulWidget {
  const EnableBankingSetupPage({super.key});

  @override
  ConsumerState<EnableBankingSetupPage> createState() =>
      _EnableBankingSetupPageState();
}

class _EnableBankingSetupPageState
    extends ConsumerState<EnableBankingSetupPage> {
  final appId = TextEditingController();
  final pem = TextEditingController();
  final redirect = TextEditingController(text: kEbRelayRedirectUri);
  late final store = ref.read(enableBankingCredentialsStoreProvider);
  Future<void> writes = Future.value();
  late int setupRevision;
  final appField = GlobalKey();
  final keyField = GlobalKey();
  final redirectField = GlobalKey();
  final appFocus = FocusNode();
  final keyFocus = FocusNode();
  bool existing = false;
  bool loading = true;
  bool loadFailed = false;
  EnableBankingConfig? verifiedConfig;
  bool busy = false;
  bool editing = false;
  bool pemVisible = false;
  String? draftKey;
  String? certificate;
  String? error;
  String? verificationError;
  String? appError;
  String? keyError;
  String? redirectError;

  @override
  void initState() {
    super.initState();
    setupRevision = store.beginSetupEditing();
    unawaited(_load());
  }

  @override
  void dispose() {
    appFocus.dispose();
    keyFocus.dispose();
    appId.dispose();
    pem.dispose();
    redirect.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      await store.flushSetupWrites();
      if (!mounted) return;
      final config = await ref.read(enableBankingSettingsProvider.future);
      if (config != null) await store.clearVerifiedSetupDraft();
      final draft = await store.readSetupDraft();
      if (!mounted) return;
      setState(() {
        verifiedConfig = config;
        loadFailed = false;
        if (draft != null) {
          existing = draft.existingCredentials;
          appId.text = draft.appId;
          redirect.text = draft.redirectUri;
          draftKey = draft.privateKeyPem;
          certificate = draft.certificatePem;
        } else if (config != null) {
          appId.text = config.appId;
          redirect.text = config.redirectUri;
        }
        loading = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          loading = false;
          loadFailed = true;
          error = 'Could not load your saved setup. Try again.';
        });
      }
    }
  }

  EnableBankingSetupDraft _snapshot() => EnableBankingSetupDraft(
    existingCredentials: existing,
    appId: appId.text.trim(),
    redirectUri: redirect.text.trim(),
    privateKeyPem: pem.text.trim().isEmpty
        ? draftKey
        : _restorePrivateKeyPem(pem.text),
    certificatePem: pem.text.trim().isEmpty ? certificate : null,
  );

  /// Serialize writes so a slower keystroke write cannot overwrite a regenerated key.
  Future<bool> _persist() async {
    final snapshot = _snapshot();
    final revision = setupRevision;
    final operation = store.saveSetupDraftIfCurrent(snapshot, revision);
    writes = operation.then<void>((_) {}).catchError((Object _) {});
    try {
      return await operation;
    } catch (_) {
      if (mounted) {
        setState(
          () => error =
              'Could not save your progress securely. Keep this screen open and try again.',
        );
      }
      return false;
    }
  }

  void _privateKeyChanged(String value) {
    certificate = null;
    draftKey = value.trim().isEmpty ? null : _restorePrivateKeyPem(value);
    _changed(value);
  }

  void _changed(String _) {
    setState(() {
      appError = null;
      keyError = null;
      redirectError = null;
      verificationError = null;
    });
    unawaited(_persist());
  }

  void _useExistingCredentials(bool value) {
    setState(() {
      existing = value;
      verificationError = null;
      appError = null;
      keyError = null;
      redirectError = null;
    });
    unawaited(_persist());
  }

  Future<void> _generate() async {
    if (busy) return;
    if (draftKey != null || pem.text.trim().isNotEmpty) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => ConfirmRegenerateKeyDialog(
          onPressed: () => Navigator.pop(context, true),
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    setState(() {
      busy = true;
      error = null;
      keyError = null;
      verificationError = null;
    });
    try {
      final material = await ref
          .read(enableBankingKeyGeneratorProvider)
          .generate();
      if (!mounted) return;
      final previousKey = draftKey;
      final previousCertificate = certificate;
      final previousPem = pem.text;
      draftKey = material.privateKeyPem;
      certificate = material.certificatePem;
      pem.clear();
      final saved = await _persist();
      if (!mounted) return;
      setState(() {
        if (!saved) {
          draftKey = previousKey;
          certificate = previousCertificate;
          pem.text = previousPem;
        }
        busy = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          busy = false;
          error =
              'Could not generate your key. Your previous setup was kept. Try again.';
        });
      }
    }
  }

  Future<void> _export() async {
    if (certificate == null || busy) return;
    setState(() => busy = true);
    final path = await EnableBankingCertificateFilePicker.saveCertificateFile(
      certificate!,
      context,
    );
    if (!mounted) return;
    setState(() {
      busy = false;
      if (path == null) {
        error =
            'Your certificate is still saved here. You can export it again.';
      } else {
        error = null;
      }
    });
  }

  Future<void> _copy(String value, String message) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (mounted) showSnackBar(context, message: message);
  }

  Future<void> _paste(
    TextEditingController controller, {
    required bool secret,
  }) async {
    final previous = controller.value;
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted ||
        busy ||
        (secret && !existing) ||
        controller.value != previous) {
      return;
    }
    final value = data?.text?.trim();
    if (value == null || value.isEmpty) return;
    controller.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
    if (secret) {
      _privateKeyChanged(value);
    } else {
      _changed(value);
    }
  }

  Future<void> _import() async {
    if (busy) return;
    try {
      final file = await PemFilePicker.pickPemFile(context);
      if (file == null) return;
      final contents = await file.readAsString();
      if (!mounted) return;
      pem.text = contents.trim();
      _privateKeyChanged(pem.text);
    } catch (_) {
      if (mounted) {
        setState(
          () => keyError =
              'Could not read this private key. Choose a readable PEM file.',
        );
      }
    }
  }

  Future<void> _portal() async {
    if (!await _persist() || !mounted) return;
    try {
      final opened = await launchUrl(
        Uri.parse(_applicationsUrl),
        mode: LaunchMode.externalApplication,
      );
      if (!opened && mounted) {
        setState(
          () => error =
              'Could not open Enable Banking. Try again. Your progress is saved.',
        );
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => error =
              'Could not open Enable Banking. Try again. Your progress is saved.',
        );
      }
    }
  }

  Future<void> _verify() async {
    if (busy) return;
    setState(() {
      error = null;
      verificationError = null;
      appError = null;
      keyError = null;
      redirectError = null;
    });
    if (appId.text.trim().isEmpty) {
      setState(() => appError = 'Enter your Enable Banking application ID');
      _focusError(appField, appFocus);
      return;
    }
    String? key = pem.text.trim().isEmpty
        ? draftKey
        : _restorePrivateKeyPem(pem.text);
    if (!mounted) return;
    if (key == null || key.isEmpty || (!existing && certificate == null)) {
      setState(
        () => keyError = existing
            ? 'Enter or import the private key matching your application'
            : 'Generate a key and public certificate for your application',
      );
      _focusError(keyField, existing ? keyFocus : null);
      return;
    }
    try {
      validateEnableBankingRedirect(redirect.text.trim());
    } catch (_) {
      setState(
        () => redirectError =
            'Choose the return address registered for this application',
      );
      _focusError(redirectField, null);
      return;
    }
    try {
      ref
          .read(enableBankingAuthProvider)
          .buildJwt(appId: appId.text.trim(), privateKeyPem: key);
    } catch (_) {
      setState(
        () => keyError =
            'This private key could not be read. Import the matching PEM file or check the pasted key.',
      );
      _focusError(keyField, existing ? keyFocus : null);
      return;
    }
    setState(() => busy = true);
    if (!await _persist() || !mounted) {
      if (mounted) setState(() => busy = false);
      return;
    }
    final container = ProviderScope.containerOf(context, listen: false);
    final settings = ref.read(enableBankingSettingsProvider.notifier);
    final attemptRevision = setupRevision;
    try {
      await settings.save(
        appId: appId.text.trim(),
        privateKeyPem: key,
        config: EnableBankingConfig(
          appId: appId.text.trim(),
          redirectUri: redirect.text.trim(),
        ),
      );
      final failure = container.read(enableBankingSettingsProvider).error;
      if (failure != null) {
        if (mounted) {
          setState(() => verificationError = bankingErrorMessage(failure));
        }
        return;
      }
      if (store.setupRevision != attemptRevision ||
          container.read(enableBankingSettingsProvider).value == null) {
        return;
      }
      await writes;
      try {
        await store.clearVerifiedSetupDraft();
      } catch (_) {
        if (mounted) {
          setState(
            () => error =
                'Credentials were verified. Could not remove the setup draft; retry from settings.',
          );
        }
        return;
      }
      if (!mounted || store.setupRevision != attemptRevision) return;
      setState(() {
        verifiedConfig = container.read(enableBankingSettingsProvider).value;
        editing = false;
        draftKey = null;
        certificate = null;
        pem.clear();
      });
      showSnackBar(context, message: 'Credentials verified and saved');
      await Navigator.of(context).pushNamed('/connect-bank');
    } catch (failure) {
      if (mounted) {
        setState(() => verificationError = bankingErrorMessage(failure));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _edit() async {
    EnableBankingSetupDraft? draft;
    try {
      draft = await store.readSetupDraft();
    } catch (_) {
      if (mounted) {
        setState(
          () => error = 'Could not open the saved replacement. Try again.',
        );
      }
      return;
    }
    if (!mounted) return;
    setState(() {
      editing = true;
      verificationError = null;
      if (draft == null) {
        existing = false;
        draftKey = null;
        certificate = null;
        appId.clear();
        redirect.text = kEbRelayRedirectUri;
      }
    });
  }

  Future<void> _restartDraft() async {
    final restart = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Restart unfinished setup?'),
        content: const Text(
          'This removes the unfinished key and certificate. Your verified credentials and imported transactions are kept.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Restart'),
          ),
        ],
      ),
    );
    if (restart != true || !mounted) return;
    setState(() => busy = true);
    try {
      await writes;
      await store.clearDraftPrivateKey();
      if (!mounted) return;
      setupRevision = store.beginSetupEditing();
      setState(() {
        existing = false;
        draftKey = null;
        certificate = null;
        appId.clear();
        pem.clear();
        redirect.text = kEbRelayRedirectUri;
        error = null;
        verificationError = null;
      });
      ref.invalidate(enableBankingSettingsProvider);
      await _load();
    } catch (_) {
      if (mounted) {
        setState(
          () => error = 'Could not reset the unfinished setup. Try again.',
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _clear() async {
    if (busy) return;
    setState(() => busy = true);
    await writes;
    await ref.read(enableBankingSettingsProvider.notifier).clear();
    if (!mounted) return;
    if (ref.read(enableBankingSettingsProvider).hasError) {
      setState(() {
        busy = false;
        error = 'Could not clear your credentials. Try again.';
      });
      return;
    }
    setupRevision = store.beginSetupEditing();
    setState(() {
      busy = false;
      loadFailed = false;
      editing = false;
      verifiedConfig = null;
      existing = false;
      draftKey = null;
      certificate = null;
      appId.clear();
      pem.clear();
      redirect.text = kEbRelayRedirectUri;
      error = null;
      verificationError = null;
    });
  }

  void _focusError(GlobalKey field, FocusNode? focus) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      focus?.requestFocus();
      final target = field.currentContext;
      if (target != null) {
        unawaited(
          Scrollable.ensureVisible(
            target,
            alignment: 0.1,
            duration: const Duration(milliseconds: 200),
          ),
        );
      }
    });
  }

  void _confirmClear() {
    showDialog(
      context: context,
      builder: (context) => ConfirmClearCredentialsDialog(
        onPressed: () {
          Navigator.pop(context);
          unawaited(_clear());
        },
      ),
    );
  }

  Widget _button(
    String label,
    VoidCallback action, {
    bool primary = false,
    IconData? icon,
  }) {
    final theme = Theme.of(context);
    final style = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size(48, 48)),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: Sizes.lg, vertical: Sizes.md),
      ),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Sizes.borderRadius),
        ),
      ),
      foregroundColor: primary
          ? null
          : WidgetStatePropertyAll(theme.colorScheme.onSurface),
      side: primary ? null : WidgetStatePropertyAll(_separator),
    );
    final child = icon == null
        ? Text(label, textAlign: TextAlign.center)
        : Row(
            spacing: Sizes.md,
            children: [
              Expanded(child: Text(label, style: theme.textTheme.bodyLarge)),
              Icon(icon, size: 20),
            ],
          );
    return SizedBox(
      width: double.infinity,
      child: primary
          ? ElevatedButton(
              onPressed: busy ? null : action,
              style: style,
              child: child,
            )
          : OutlinedButton(
              onPressed: busy ? null : action,
              style: style,
              child: child,
            ),
    );
  }

  BorderSide get _separator => BorderSide(
    color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.16),
  );

  Widget _divider() =>
      Divider(height: 1, thickness: 1, color: _separator.color);

  Widget _modeAction() => TextButton(
    onPressed: busy ? null : () => _useExistingCredentials(!existing),
    style: TextButton.styleFrom(
      minimumSize: const Size(48, 48),
      padding: const EdgeInsets.symmetric(vertical: Sizes.sm),
      foregroundColor: Theme.of(context).colorScheme.primary,
    ),
    child: Row(
      spacing: Sizes.md,
      children: [
        Expanded(
          child: Text(
            existing
                ? 'Set up a new application'
                : 'I already have credentials',
            style: Theme.of(context).textTheme.bodyLarge,
          ),
        ),
        const Icon(Icons.chevron_right, size: 20),
      ],
    ),
  );

  Widget _notice(String text, {Key? key}) => Semantics(
    key: key,
    liveRegion: true,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Text(
        text,
        style: TextStyle(color: Theme.of(context).colorScheme.onSurface),
      ),
    ),
  );

  Widget _input(
    TextEditingController controller,
    String label, {
    String? issue,
    bool secret = false,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: Sizes.xs,
    children: [
      ExcludeSemantics(
        child: Text(label, style: Theme.of(context).textTheme.bodyLarge),
      ),
      Semantics(
        label: label,
        child: TextField(
          key: controller == appId ? appField : keyField,
          focusNode: controller == appId ? appFocus : keyFocus,
          controller: controller,
          enabled: !busy,
          obscureText: secret && !pemVisible,
          maxLines: secret && pemVisible ? 6 : 1,
          autocorrect: false,
          enableSuggestions: false,
          style: Theme.of(context).textTheme.bodyMedium,
          onChanged: secret ? _privateKeyChanged : _changed,
          decoration: InputDecoration(
            filled: true,
            fillColor: Theme.of(context).colorScheme.surface,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: Sizes.md,
              vertical: Sizes.md,
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(Sizes.borderRadius),
              borderSide: _separator,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(Sizes.borderRadius),
            ),
            errorText: issue,
            errorMaxLines: 5,
            suffixIcon: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (secret)
                  IconButton(
                    tooltip: pemVisible
                        ? 'Hide private key'
                        : 'Show private key',
                    onPressed: () => setState(() => pemVisible = !pemVisible),
                    icon: Icon(
                      pemVisible ? Icons.visibility_off : Icons.visibility,
                    ),
                  ),
                IconButton(
                  tooltip: secret
                      ? 'Paste private key'
                      : 'Paste Application ID',
                  onPressed: busy
                      ? null
                      : () => unawaited(_paste(controller, secret: secret)),
                  icon: const Icon(Icons.content_paste),
                ),
              ],
            ),
          ),
        ),
      ),
    ],
  );

  List<Widget> _summary(EnableBankingConfig config) => [
    _heading('Bank sync is configured'),
    _description(
      'Your credentials are stored securely on this device. Manage your bank connections below.',
    ),
    DefaultContainer(
      margin: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            config.environment == EnableBankingEnvironment.sandbox
                ? 'Sandbox · verified'
                : 'Production · verified',
            style: Theme.of(context).textTheme.bodyLarge,
          ),
          _actionRow('Application ID: ${config.appId}', [
            _copyIcon(
              config.appId,
              'Copy Application ID',
              'Application ID copied',
            ),
          ]),
        ],
      ),
    ),
    _button(
      'Linked banks',
      () => Navigator.of(context).pushNamed('/connect-bank'),
      primary: true,
    ),
    _button(
      draftKey == null ? 'Replace credentials' : 'Resume replacement',
      () => unawaited(_edit()),
    ),
    _button('Clear credentials', _confirmClear),
  ];

  Widget _heading(String text) => Semantics(
    header: true,
    child: Text(text, style: Theme.of(context).textTheme.headlineLarge),
  );

  Widget _description(String text) =>
      Text(text, style: Theme.of(context).textTheme.bodySmall);

  Widget _section(String title, List<Widget> children) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: Sizes.md,
    children: [
      _divider(),
      Semantics(
        header: true,
        child: Text(title, style: Theme.of(context).textTheme.titleLarge),
      ),
      ...children,
    ],
  );

  Widget _actionRow(String text, List<Widget> actions) => Row(
    spacing: Sizes.sm,
    children: [
      Expanded(
        child: Text(text, style: Theme.of(context).textTheme.bodyMedium),
      ),
      ...actions,
    ],
  );

  Widget _copyIcon(String value, String tooltip, String message) => IconButton(
    tooltip: tooltip,
    onPressed: busy ? null : () => unawaited(_copy(value, message)),
    icon: const Icon(Icons.content_copy, size: 20),
  );

  Widget _registrationField(String label, String value, {String? copyLabel}) =>
      Row(
        spacing: Sizes.sm,
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: Sizes.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: Sizes.xs,
                children: [
                  Text(label, style: Theme.of(context).textTheme.bodyLarge),
                  _description(value),
                ],
              ),
            ),
          ),
          if (copyLabel != null) _copyIcon(value, copyLabel, '$label copied'),
        ],
      );

  List<Widget> _newApplication() => [
    _section('1. Open Enable Banking', [
      _description(
        'Sign in with your personal email. Under API applications, choose Production and select Generate outside the browser and import public certificate.',
      ),
      _button(
        'Open Enable Banking',
        () => unawaited(_portal()),
        icon: Icons.open_in_new,
      ),
    ]),
    _section('2. Fill in the application details', [
      DefaultContainer(
        margin: EdgeInsets.zero,
        padding: const EdgeInsets.symmetric(horizontal: Sizes.lg),
        child: Column(
          children: [
            _registrationField(
              'Application name',
              'Choose a name you will recognize.',
            ),
            _divider(),
            _registrationField(
              'Allowed redirect URL',
              redirect.text,
              copyLabel: 'Copy return address',
            ),
            _divider(),
            _registrationField(
              'Application description',
              'Explain that you use Sossoldi to view your accounts and transactions.',
            ),
            _divider(),
            _registrationField(
              'Data protection email',
              'Enter your personal email address.',
            ),
            _divider(),
            _registrationField(
              'Privacy policy URL',
              _privacyPolicyUrl,
              copyLabel: 'Copy privacy URL',
            ),
            _divider(),
            _registrationField(
              'Terms URL',
              _privacyPolicyUrl,
              copyLabel: 'Copy terms URL',
            ),
          ],
        ),
      ),
      _description('This address currently hosts the Sossoldi privacy notice.'),
      if (redirectError != null) _notice(redirectError!, key: redirectField),
    ]),
    _section('3. Add the public certificate', [
      _description(
        certificate == null
            ? 'Generate your key and public certificate. Your private key stays on this device.'
            : 'Upload the public certificate in Enable Banking, then select Register.',
      ),
      if (keyError != null) _notice(keyError!, key: keyField),
      if (certificate == null)
        _button(
          'Generate key & certificate',
          () => unawaited(_generate()),
          icon: Icons.vpn_key_outlined,
        )
      else
        _actionRow('Public certificate', [
          _copyIcon(
            certificate!,
            'Copy public certificate',
            'Public certificate copied',
          ),
          IconButton(
            tooltip: 'Export public certificate',
            onPressed: busy ? null : () => unawaited(_export()),
            icon: const Icon(Icons.file_download_outlined, size: 20),
          ),
        ]),
    ]),
    _section('4. Link your bank account in Enable Banking', [
      _description(
        'In the Control Panel, select Activate by linking accounts on your application. Authorize access to your own bank account, then return to Sossoldi when the application is Active.',
      ),
    ]),
    _section('5. Enter the Application ID', [
      _description(
        'In Enable Banking, the Application ID appears in parentheses after the application name. Copy only the ID inside the parentheses.',
      ),
      _input(appId, 'Application ID', issue: appError),
    ]),
  ];

  List<Widget> _existingApplication() => [
    _description(
      'Enter the Application ID shown in parentheses after your application name in Enable Banking, and the matching private key.',
    ),
    _input(appId, 'Application ID', issue: appError),
    _input(pem, 'Private key (PEM)', issue: keyError, secret: true),
    if (draftKey != null && pem.text.isEmpty)
      const Text(
        'A private key is already saved for this setup. Leave this field empty to use it.',
      ),
    _button(
      'Import private key from file',
      () => unawaited(_import()),
      icon: Icons.upload_file_outlined,
    ),
    _section('Registered return address', [
      _description(
        'Choose the exact address registered in Enable Banking. The environment is detected when your credentials are verified.',
      ),
      DropdownButtonFormField<String>(
        key: redirectField,
        initialValue:
            {kEbRedirectUri, kEbRelayRedirectUri}.contains(redirect.text)
            ? redirect.text
            : kEbRelayRedirectUri,
        isExpanded: true,
        decoration: InputDecoration(
          labelText: 'Registered return address',
          errorText: redirectError,
          errorMaxLines: 5,
          filled: true,
          fillColor: Theme.of(context).colorScheme.surface,
          contentPadding: const EdgeInsets.all(Sizes.md),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(Sizes.borderRadius),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(Sizes.borderRadius),
            borderSide: _separator,
          ),
        ),
        items: const [
          DropdownMenuItem(
            value: kEbRelayRedirectUri,
            child: Text('HTTPS return page'),
          ),
          DropdownMenuItem(
            value: kEbRedirectUri,
            child: Text('Direct app link'),
          ),
        ],
        onChanged: busy
            ? null
            : (value) {
                redirect.text = value!;
                _changed(value);
              },
      ),
    ]),
  ];

  List<Widget> _setupContents() => [
    _heading(existing ? 'Use existing credentials' : 'Set up Enable Banking'),
    _modeAction(),
    if (existing) ..._existingApplication() else ..._newApplication(),
    if (verificationError != null) _notice(verificationError!),
    _button('Verify and continue', () => unawaited(_verify()), primary: true),
    if (!existing &&
        certificate != null &&
        (keyError != null || verificationError != null))
      _button(
        'Generate a replacement key',
        () => unawaited(_generate()),
        icon: Icons.vpn_key_outlined,
      ),
  ];

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(enableBankingSettingsProvider);
    final config = settings.value ?? verifiedConfig;
    final summary = config != null && !editing;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Bank sync'),
        leading: IconButton(
          tooltip: 'Back',
          icon: const Icon(Icons.arrow_back_ios_new),
          onPressed: busy ? null : () => Navigator.pop(context),
        ),
      ),
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : SafeArea(
              top: false,
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(
                  Sizes.lg,
                  Sizes.xl,
                  Sizes.lg,
                  Sizes.xl,
                ),
                physics: const BouncingScrollPhysics(),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 600),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: Sizes.lg,
                      children: [
                        if (busy) ...[
                          const LinearProgressIndicator(
                            semanticsLabel: 'Please wait',
                          ),
                          _notice('Please wait…'),
                        ],
                        if (error != null) _notice(error!),
                        if (loadFailed)
                          _button('Try loading again', () {
                            ref.invalidate(enableBankingSettingsProvider);
                            unawaited(_load());
                          }),
                        if (loadFailed)
                          _button('Clear credentials', _confirmClear),
                        if (loadFailed)
                          _button(
                            'Restart unfinished setup',
                            () => unawaited(_restartDraft()),
                          ),
                        if (!loadFailed)
                          ...summary ? _summary(config) : _setupContents(),
                        if (editing)
                          _button(
                            'Return to configured account',
                            () => setState(() => editing = false),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}
