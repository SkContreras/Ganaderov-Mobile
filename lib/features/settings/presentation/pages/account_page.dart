import 'package:material_ui/material_ui.dart';

import '../../../auth/domain/auth_gateway.dart';

class AccountPage extends StatefulWidget {
  const AccountPage({super.key, required this.auth});
  final AuthGateway auth;
  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends State<AccountPage> {
  AccountAccess get access => widget.auth as AccountAccess;
  List<({String provider, String id})>? methods;
  Set<String>? available;
  bool busy = false;
  String? message;
  @override
  void initState() {
    super.initState();
    widget.auth.addListener(refresh);
    refresh();
  }

  @override
  void dispose() {
    widget.auth.removeListener(refresh);
    super.dispose();
  }

  void refresh() {
    if (widget.auth.signedIn && !busy) run(() async => null);
  }

  Future<void> run(Future<String?> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      message = null;
    });
    try {
      message = await action();
      if (mounted) methods = await access.identities();
      if (widget.auth case ProviderSettings settings when mounted) {
        try {
          available = await settings.availableProviders();
        } catch (_) {
          available = null;
        }
      }
    } catch (_) {
      message ??= 'No se pudo completar la solicitud. Revisa la conexión y los métodos habilitados para tu cuenta.';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> change(bool password) async {
    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ChangeDialog(password: password, access: access),
    );
    if (mounted && result == true) {
      setState(
        () => message = password
            ? 'Contraseña actualizada.'
            : 'Revisa ambos correos y confirma el cambio.',
      );
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Mi cuenta')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            widget.auth.email ?? '',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          ListTile(
            leading: const Icon(Icons.mail_outline),
            title: const Text('Cambiar correo'),
            onTap: busy ? null : () => change(false),
          ),
          ListTile(
            leading: const Icon(Icons.lock_outline),
            title: const Text('Cambiar contraseña'),
            onTap: busy ? null : () => change(true),
          ),
          const Divider(),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Métodos de acceso',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              IconButton(
                onPressed: busy ? null : refresh,
                tooltip: 'Actualizar métodos',
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          if (busy) const LinearProgressIndicator(),
          if (message != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(message!),
            ),
          if (methods != null) ...[
            for (final item in methods!)
              ListTile(
                title: Text(
                  item.provider == 'email'
                      ? 'Correo electrónico'
                      : linkableProviders[item.provider] ?? item.provider,
                ),
                subtitle: const Text('Vinculado'),
                trailing:
                    methods!.length > 1 &&
                        linkableProviders.containsKey(item.provider)
                    ? IconButton(
                        tooltip: 'Desvincular',
                        icon: const Icon(Icons.link_off),
                        onPressed: busy
                            ? null
                            : () async {
                                final yes = await showDialog<bool>(
                                  context: context,
                                  builder: (c) => AlertDialog(
                                    title: Text(
                                      '¿Desvincular ${item.provider}?',
                                    ),
                                    content: const Text(
                                      'Comprueba que puedes entrar con otro método antes de continuar.',
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () => Navigator.pop(c),
                                        child: const Text('Cancelar'),
                                      ),
                                      FilledButton(
                                        onPressed: () => Navigator.pop(c, true),
                                        child: const Text('Desvincular'),
                                      ),
                                    ],
                                  ),
                                );
                                if (yes == true && mounted) {
                                  await run(() async {
                                    await access.unlink(item.id);
                                    return 'Método desvinculado.';
                                  });
                                }
                              },
                      )
                    : null,
              ),
            if (available == null && widget.auth is ProviderSettings)
              const Text(
                'No se pudieron verificar los proveedores. Actualiza los métodos antes de vincular.',
              ),
            for (final provider in linkableProviders.entries)
              if ((available?.contains(provider.key) ??
                      widget.auth is! ProviderSettings) &&
                  !methods!.any((m) => m.provider == provider.key))
                OutlinedButton.icon(
                  onPressed: busy
                      ? null
                      : () => run(() async {
                          await access.link(provider.key);
                          return 'Completa la vinculación en el navegador.';
                        }),
                  icon: const Icon(Icons.add_link),
                  label: Text('Vincular ${provider.value}'),
                ),
          ],
        ],
      ),
    ),
  );
}

class _ChangeDialog extends StatefulWidget {
  const _ChangeDialog({required this.password, required this.access});
  final bool password;
  final AccountAccess access;
  @override
  State<_ChangeDialog> createState() => _ChangeDialogState();
}

class _ChangeDialogState extends State<_ChangeDialog> {
  final value = TextEditingController(),
      confirm = TextEditingController(),
      code = TextEditingController();
  bool busy = false, sent = false;
  String? error;
  @override
  void dispose() {
    value.dispose();
    confirm.dispose();
    code.dispose();
    super.dispose();
  }

  Future<void> submit({bool resend = false}) async {
    if (busy) return;
    final pass = widget.password;
    final text = pass ? value.text : value.text.trim();
    if (pass
        ? (text.length < 8 || text != confirm.text)
        : !RegExp(r'^[^@\s]+@[^@\s]+$').hasMatch(text)) {
      setState(
        () => error = pass
            ? 'Usa al menos 8 caracteres y repite la misma contraseña.'
            : 'Revisa el nuevo correo.',
      );
      return;
    }
    if (sent && !resend && code.text.trim().isEmpty) {
      setState(() => error = 'Introduce el código recibido.');
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (!sent || resend) {
        await widget.access.requestCode();
        if (mounted) {
          sent = true;
          code.clear();
        }
      } else {
        await widget.access.updateAccount(
          password: pass ? text : null,
          email: pass ? null : text,
          code: code.text,
        );
        if (mounted) Navigator.pop(context, true);
      }
    } catch (_) {
      error = 'No se pudo completar. Revisa el código, los datos y la conexión antes de reintentar.';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy,
    child: AlertDialog(
      scrollable: true,
      title: Text(widget.password ? 'Nueva contraseña' : 'Nuevo correo'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            enabled: !busy && !sent,
            controller: value,
            obscureText: widget.password,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: widget.password
                ? TextInputType.visiblePassword
                : TextInputType.emailAddress,
            decoration: InputDecoration(
              labelText: widget.password
                  ? 'Mínimo 8 caracteres'
                  : 'Correo electrónico',
            ),
          ),
          if (widget.password)
            TextField(
              enabled: !busy && !sent,
              controller: confirm,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Confirmar contraseña',
              ),
            ),
          if (sent) ...[
            TextField(
              enabled: !busy,
              controller: code,
              autofillHints: const [AutofillHints.oneTimeCode],
              decoration: const InputDecoration(
                labelText: 'Código recibido por correo',
              ),
            ),
            TextButton(
              onPressed: busy ? null : () => submit(resend: true),
              child: const Text('Reenviar código'),
            ),
          ],
          if (error != null)
            Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          if (busy) const LinearProgressIndicator(),
        ],
      ),
      actions: [
        TextButton(
          onPressed: busy ? null : () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: busy ? null : submit,
          child: Text(sent ? 'Confirmar' : 'Solicitar código'),
        ),
      ],
    ),
  );
}
