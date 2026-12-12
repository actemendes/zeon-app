import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:zeon/core/notification/in_app_notification_controller.dart';
import 'package:zeon/core/router/dialog/dialog_notifier.dart';
import 'package:zeon/core/router/dialog/widgets/zeon_dialog.dart';
import 'package:zeon/features/connection/notifier/connection_notifier.dart';
import 'package:zeon/features/profile/personal/personal_profile.dart';
import 'package:zeon/features/profile/personal/personal_server.dart';
import 'package:zeon/features/profile/personal/personal_servers_service.dart';
import 'package:zeon/features/settings/widget/settings_surface.dart';
import 'package:zeon/utils/alerts.dart';

const _saveError = 'Не удалось сохранить. Попробуйте ещё раз.';
const _checkingError = 'Не удалось проверить конфигурацию.';
const _spinner = SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2));

String _address(PersonalServer server) {
  final host = server.host.contains(':') ? '[${server.host}]' : server.host;
  return '$host:${server.port}';
}

class PersonalServersPage extends ConsumerStatefulWidget {
  const PersonalServersPage({super.key});

  @override
  ConsumerState<PersonalServersPage> createState() => _PersonalServersPageState();
}

class _PersonalServersPageState extends ConsumerState<PersonalServersPage> {
  bool _busy = false;
  String? _error;

  Future<void> _open(List<PersonalServer> servers, {int? index, bool manual = false}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    PersonalDraft? draft;
    try {
      final service = ref.read(personalServiceProvider);
      if (index != null) {
        draft = await service.inspect(servers, index);
      } else if (!manual) {
        final data = await Clipboard.getData(Clipboard.kTextPlain);
        if (!mounted) return;
        final value = data?.text?.trim() ?? '';
        if (value.isEmpty) throw const FormatException('В буфере обмена нет текста.');
        draft = await service.prepare(servers, value);
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = switch (error) {
            FormatException(:final message) => message,
            PlatformException() => 'Нет доступа к буферу. Введите вручную.',
            _ => _checkingError,
          };
        });
      }
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
    await showZeonDialog<void>(context, _ServerSheet(servers: servers, initial: draft));
  }

  Future<void> _delete(List<PersonalServer> servers, int index) async {
    final connected = ref.read(connectionNotifierProvider).valueOrNull?.isConnected ?? false;
    final confirmed = await ref
        .read(dialogNotifierProvider.notifier)
        .showConfirmation(
          title: 'Удалить сервер?',
          message: '«${servers[index].name}» исчезнет из списка.${connected ? ' VPN переподключится.' : ''}',
          positiveBtnTxt: 'Удалить',
        );
    if (!mounted || !confirmed || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(personalServiceProvider).delete(servers, index);
      if (mounted) ref.read(inAppNotificationControllerProvider).showSuccessToast('Сервер удалён');
    } catch (error) {
      if (mounted) CustomToast.error(error is FormatException ? error.message : _saveError).show(context);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = ref.watch(personalServersProvider);
    final switching = ref.watch(connectionNotifierProvider.select((s) => s.valueOrNull?.isSwitching ?? false));
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(centerTitle: false, title: const Text(personalProfileName)),
      body: items.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) => SettingsList(
          children: [
            const SettingsHint(message: 'Не удалось открыть список серверов.'),
            OutlinedButton(onPressed: () => ref.invalidate(personalServersProvider), child: const Text('Повторить')),
          ],
        ),
        data: (servers) => SettingsList(
          children: [
            Material(
              borderRadius: BorderRadius.circular(20),
              color: cs.secondaryContainer,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 20, 16, 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('VLESS или JSON', style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 5),
                    Text(
                      'Ссылки на подписки не принимаются.',
                      style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                    ),
                    const SizedBox(height: 18),
                    FilledButton.icon(
                      onPressed: _busy ? null : () => _open(servers),
                      icon: _busy ? _spinner : const Icon(Icons.content_paste_rounded, size: 20),
                      label: const Text('Вставить из буфера', textAlign: TextAlign.center),
                      style: FilledButton.styleFrom(
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                        minimumSize: const Size(48, 50),
                      ),
                    ),
                    if (_error != null) _InlineError(_error!),
                    TextButton(
                      onPressed: _busy ? null : () => _open(servers, manual: true),
                      child: const Text('Ввести вручную'),
                    ),
                  ],
                ),
              ),
            ),
            if (servers.isNotEmpty) ...[
              const SizedBox(height: 20),
              SettingsGroup(
                title: 'Мои серверы · ${servers.length}',
                children: [
                  for (var i = 0; i < servers.length; i++)
                    SettingsTile(
                      leading: const Icon(Icons.dns_outlined),
                      title: Text(servers[i].name, overflow: TextOverflow.ellipsis, maxLines: 2),
                      subtitle: Text(
                        '${servers[i].protocol.toUpperCase()} · ${_address(servers[i])}',
                        textDirection: TextDirection.ltr,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      enabled: !_busy,
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Параметры сервера',
                            icon: const Icon(Icons.tune_rounded),
                            onPressed: _busy ? null : () => _open(servers, index: i),
                          ),
                          IconButton(
                            tooltip: 'Удалить сервер',
                            icon: Icon(Icons.delete_outline_rounded, color: cs.error),
                            onPressed: _busy || switching ? null : () => _delete(servers, i),
                          ),
                        ],
                      ),
                      onTap: () => _open(servers, index: i),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _InlineError extends StatelessWidget {
  const _InlineError(this.message);
  final String message;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: Semantics(
      liveRegion: true,
      child: Text(
        message,
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.error),
      ),
    ),
  );
}

enum _Step { input, review, rename }

class _ServerSheet extends ConsumerStatefulWidget {
  const _ServerSheet({required this.servers, this.initial});

  final List<PersonalServer> servers;
  final PersonalDraft? initial;

  @override
  ConsumerState<_ServerSheet> createState() => _ServerSheetState();
}

class _ServerSheetState extends ConsumerState<_ServerSheet> {
  final _field = TextEditingController();
  late PersonalDraft? _draft = widget.initial;
  late _Step _step = _draft == null ? _Step.input : _Step.review;
  bool _busy = false;
  String? _error;
  int _row = 0;

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  void _show(_Step step, {int row = 0}) {
    FocusScope.of(context).unfocus();
    _field.text = switch (step) {
      _Step.rename => _draft!.server(row).name,
      _Step.input => _draft?.server(row).source ?? '',
      _Step.review => '',
    };
    setState(() {
      _step = step;
      _error = null;
      _row = row;
    });
  }

  void _back() {
    if (_step == _Step.review || _draft == null) {
      Navigator.of(context).pop();
    } else {
      _show(_Step.review);
    }
  }

  Future<void> _submit() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final service = ref.read(personalServiceProvider);
      if (_step == _Step.rename) {
        _draft = _draft!.renamed(_row, _field.text);
        _show(_Step.review);
      } else if (_step == _Step.input) {
        _draft = await service.prepare(widget.servers, _field.text, editedIndex: widget.initial?.editedIndex);
        if (mounted) _show(_Step.review);
      } else {
        final draft = _draft!;
        final notifications = ref.read(inAppNotificationControllerProvider);
        await service.commit(draft);
        notifications.showSuccessToast(
          draft.editedIndex != null
              ? 'Сервер изменён'
              : draft.count == 1
              ? 'Сервер добавлен'
              : 'Добавлено серверов — ${draft.count}',
        );
        if (mounted) Navigator.of(context).pop();
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error is FormatException
              ? error.message
              : _step == _Step.review
              ? _saveError
              : _checkingError,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = ref.watch(connectionNotifierProvider).valueOrNull;
    final draft = _draft;
    final reviewing = _step == _Step.review && draft != null;
    final unchanged = reviewing && draft.editedIndex != null && identical(draft, widget.initial);
    final renaming = _step == _Step.rename;
    final title = switch (_step) {
      _Step.input => 'Конфигурация',
      _Step.rename => 'Название',
      _Step.review when unchanged => 'Сервер',
      _Step.review when draft!.count > 1 => 'Проверено · ${draft.count}',
      _Step.review => 'Проверено',
    };
    final action = switch (_step) {
      _Step.input => 'Проверить',
      _Step.rename => 'Готово',
      _Step.review when unchanged => 'Изменить',
      _Step.review when draft!.editedIndex != null => 'Сохранить',
      _Step.review => 'Добавить',
    };
    final saving = reviewing && !unchanged;
    return ZeonDialog(
      canDismiss: !_busy,
      title: Text(title),
      icon: Icon(
        saving
            ? Icons.check_circle_outline_rounded
            : renaming
            ? Icons.edit_outlined
            : Icons.dns_outlined,
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (reviewing) ...[
            for (var i = 0; i < draft.count; i++) ...[
              if (i > 0) const Divider(height: 24),
              _ServerSummary(
                key: ObjectKey(draft.server(i)),
                draft: draft,
                row: i,
                rename: _busy ? null : () => _show(_Step.rename, row: i),
              ),
            ],
            if (draft.skipped > 0) Text('Пропущено повторов — ${draft.skipped}.'),
            if (saving && (status?.isConnected ?? false)) const Text('VPN переподключится.'),
          ] else
            TextField(
              key: ValueKey(_step),
              controller: _field,
              enabled: !_busy,
              autofocus: true,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              textDirection: renaming ? null : TextDirection.ltr,
              keyboardType: renaming ? TextInputType.text : TextInputType.multiline,
              minLines: renaming ? 1 : 3,
              maxLines: renaming ? 1 : 6,
              maxLength: renaming ? PersonalServer.maxNameLength : null,
              textInputAction: renaming ? TextInputAction.done : TextInputAction.newline,
              onSubmitted: renaming ? (_) => _submit() : null,
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              decoration: InputDecoration(
                hintText: renaming ? 'Название сервера' : 'vless://… или JSON',
                border: const OutlineInputBorder(),
              ),
            ),
          if (_error != null) _InlineError(_error!),
        ],
      ),
      actions: [
        TextButton(onPressed: _busy ? null : _back, child: Text(unchanged ? 'Закрыть' : 'Отмена')),
        TextButton(
          onPressed: _busy || (saving && (status?.isSwitching ?? false))
              ? null
              : unchanged
              ? () => _show(_Step.input)
              : _submit,
          child: _busy ? _spinner : Text(action),
        ),
      ],
    );
  }
}

class _ServerSummary extends StatefulWidget {
  const _ServerSummary({super.key, required this.draft, required this.row, required this.rename});

  final PersonalDraft draft;
  final int row;
  final VoidCallback? rename;

  @override
  State<_ServerSummary> createState() => _ServerSummaryState();
}

class _ServerSummaryState extends State<_ServerSummary> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final server = widget.draft.server(widget.row);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Text(server.name, style: theme.textTheme.titleMedium)),
            IconButton(tooltip: 'Переименовать', icon: const Icon(Icons.edit_outlined), onPressed: widget.rename),
          ],
        ),
        Text(_address(server), textDirection: TextDirection.ltr, style: theme.textTheme.bodyMedium),
        const SizedBox(height: 6),
        Text(widget.draft.protocol(widget.row), style: theme.textTheme.bodySmall),
        const SizedBox(height: 8),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            onPressed: () => setState(() => _expanded = !_expanded),
            label: Text(_expanded ? 'Скрыть параметры' : 'Все параметры'),
            icon: Icon(_expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded),
          ),
        ),
        if (_expanded)
          Container(
            decoration: BoxDecoration(color: theme.colorScheme.surface, borderRadius: BorderRadius.circular(14)),
            padding: const EdgeInsets.all(12),
            child: SelectableText(
              widget.draft.parameters(widget.row),
              textDirection: TextDirection.ltr,
              style: TextStyle(fontFamily: 'monospace', fontSize: 13, height: 1.5, color: theme.colorScheme.onSurface),
            ),
          ),
      ],
    );
  }
}
