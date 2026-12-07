// Carte « Télécommande Android TV » de l'onglet Appareils : appairage par le code
// affiché sur la TV, puis les boutons de la manette pilotent la box en Wi-Fi.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../controller_manager.dart' show LinkState;
import '../i18n.dart';
import '../outputs/tv_remote.dart';
import 'widgets.dart';

class TvRemoteCard extends StatelessWidget {
  final AppState app;
  const TvRemoteCard({super.key, required this.app});

  @override
  Widget build(BuildContext context) {
    final tv = app.tv;
    return ListenableBuilder(
      listenable: Listenable.merge([tv.state, tv.name]),
      builder: (context, _) {
        final name = tv.host == null ? null : tv.name.value ?? tv.host;
        if (name == null) {
          return GroupCard(
            children: [
              SettingRow(
                icon: Icons.tv_rounded,
                color: Tones.teal,
                title: tr('Piloter une Android TV'),
                subtitle: tr('NVIDIA Shield, Google TV… : tes boutons servent de télécommande, en Wi-Fi'),
                onTap: () => pairTv(context, app),
              ),
            ],
          );
        }
        final connected = tv.state.value == LinkState.connected;
        return GroupCard(
          children: [
            SettingRow(
              icon: Icons.tv_rounded,
              color: connected ? Tones.teal : Tones.grey,
              title: name,
              subtitle: connected
                  ? tr('Reliée. Choisis les actions « TV » dans les boutons de ta manette.')
                  : tr('Connexion… La TV doit être allumée, sur le même Wi-Fi.'),
              trailing: IconButton(
                tooltip: tr('Oublier cette TV'),
                onPressed: tv.forget,
                icon: const Icon(Icons.close_rounded),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Choix de la TV puis saisie du code qu'elle affiche.
Future<void> pairTv(BuildContext context, AppState app) async {
  final tv = app.tv;
  unawaited(tv.scan());
  final picked = await showModalBottomSheet<TvCandidate>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (c) => ListenableBuilder(
      listenable: Listenable.merge([tv.candidates, tv.scanning]),
      builder: (c, _) => SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(c).bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(tr('Android TV'), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              Text(tr('Allume la TV. Le téléphone et la TV doivent être sur le même Wi-Fi.')),
              const SizedBox(height: 12),
              for (final s in tv.candidates.value)
                ListTile(
                  leading: const Icon(Icons.tv_rounded),
                  title: Text(s.name),
                  subtitle: Text(s.host),
                  onTap: () => Navigator.pop(c, s),
                ),
              if (tv.scanning.value)
                ListTile(
                  leading: const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2)),
                  title: Text(tr('Recherche…')),
                )
              else if (tv.candidates.value.isEmpty)
                ListTile(
                  leading: const Icon(Icons.search_off_rounded),
                  title: Text(tr('Rien trouvé')),
                  trailing: TextButton(onPressed: tv.scan, child: Text(tr('Réessayer'))),
                ),
              ListTile(
                leading: const Icon(Icons.edit_rounded),
                title: Text(tr('Entrer l’adresse IP de la TV')),
                subtitle: Text(tr('Sur la TV : Paramètres › Réseau et Internet')),
                onTap: () async {
                  final ip = await _askText(
                    c,
                    title: tr('Adresse IP de la TV'),
                    hint: '192.168.1.20',
                    keyboard: TextInputType.number,
                  );
                  if (ip != null && ip.isNotEmpty && c.mounted) Navigator.pop(c, TvCandidate(ip, ip));
                },
              ),
            ],
          ),
        ),
      ),
    ),
  );
  if (picked == null || !context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  final error = await _withProgress(context, tv.startPairing(picked));
  if (error != null) {
    messenger.showSnackBar(SnackBar(content: Text(error)));
    return;
  }
  if (!context.mounted) {
    await tv.cancelPairing();
    return;
  }
  final ok = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (c) => _CodeDialog(tv: tv, picked: picked),
  );
  if (ok != true) {
    await tv.cancelPairing();
    return;
  }
  messenger.showSnackBar(SnackBar(content: Text(tr('Appairée avec {0}', [picked.name]))));
}

Future<T> _withProgress<T>(BuildContext context, Future<T> work) async {
  final nav = Navigator.of(context);
  unawaited(
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    ),
  );
  try {
    return await work;
  } finally {
    nav.pop();
  }
}

Future<String?> _askText(BuildContext context, {required String title, String? hint, TextInputType? keyboard}) {
  final ctl = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: ctl,
        autofocus: true,
        keyboardType: keyboard,
        decoration: InputDecoration(hintText: hint),
        onSubmitted: (v) => Navigator.pop(c, v.trim()),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: Text(tr('Annuler'))),
        FilledButton(onPressed: () => Navigator.pop(c, ctl.text.trim()), child: Text(tr('OK'))),
      ],
    ),
  );
}

class _CodeDialog extends StatefulWidget {
  final TvRemote tv;
  final TvCandidate picked;
  const _CodeDialog({required this.tv, required this.picked});

  @override
  State<_CodeDialog> createState() => _CodeDialogState();
}

class _CodeDialogState extends State<_CodeDialog> {
  final _code = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final error = await widget.tv.finishPairing(widget.picked, _code.text);
    if (!mounted) return;
    if (error == null) {
      Navigator.pop(context, true);
      return;
    }
    setState(() {
      _busy = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(tr('Code affiché sur la TV')),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(tr('Tape les 6 caractères affichés sur {0}.', [widget.picked.name])),
        const SizedBox(height: 12),
        TextField(
          controller: _code,
          autofocus: true,
          maxLength: 6,
          textCapitalization: TextCapitalization.characters,
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp('[0-9a-fA-F]')),
            TextInputFormatter.withFunction((_, v) => v.copyWith(text: v.text.toUpperCase())),
          ],
          style: const TextStyle(fontSize: 24, letterSpacing: 6, fontWeight: FontWeight.w700),
          decoration: InputDecoration(errorText: _error, errorMaxLines: 3),
          onSubmitted: (_) => _submit(),
        ),
      ],
    ),
    actions: [
      TextButton(onPressed: _busy ? null : () => Navigator.pop(context, false), child: Text(tr('Annuler'))),
      FilledButton(onPressed: _busy ? null : _submit, child: Text(tr('Appairer'))),
    ],
  );
}
