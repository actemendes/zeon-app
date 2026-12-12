import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:zeon/core/notification/in_app_notification_controller.dart';
import 'package:zeon/core/router/dialog/dialog_notifier.dart';
import 'package:zeon/core/router/dialog/widgets/zeon_dialog.dart';
import 'package:zeon/features/connection/notifier/connection_notifier.dart';
import 'package:zeon/features/profile/personal/personal_api.dart';
import 'package:zeon/features/profile/personal/personal_probe.dart';
import 'package:zeon/features/profile/personal/personal_profile.dart';
import 'package:zeon/features/profile/personal/personal_server.dart';
import 'package:zeon/features/profile/personal/personal_servers_service.dart';
import 'package:zeon/features/profile/personal/personal_sync.dart';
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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refresh();
    });
  }

  Future<void> _refresh() async {
    try {
      await ref.read(personalSyncProvider.notifier).refresh();
    } catch (_) {
      if (mounted) const CustomToast.error('Не удалось обновить личный профиль.').show(context);
    }
  }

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
    final sync = ref.watch(personalSyncProvider);
    final requests = sync.requests.where((request) => request.expiresAt.isAfter(DateTime.now())).toList();
    final switching = ref.watch(connectionNotifierProvider.select((s) => s.valueOrNull?.isSwitching ?? false));
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    Widget list({required List<Widget> children}) => SettingsList(
      children: [
        if (sync.error case final error?) SettingsHint(message: error),
        if (requests.isNotEmpty)
          SettingsGroup(
            title: 'Запросы поддержки ZEON',
            children: [
              for (final request in requests)
                SettingsTile(
                  key: ValueKey(request.id),
                  leading: const Icon(Icons.support_agent_rounded),
                  title: Text(switch (request.action) {
                    SupportAction.list => 'Поделиться списком серверов',
                    SupportAction.delete => 'Удалить сервер',
                    SupportAction.add => 'Добавить сервер',
                  }),
                  subtitle: Text('До ${TimeOfDay.fromDateTime(request.expiresAt.toLocal()).format(context)}'),
                  enabled: !_busy && !sync.busy,
                  onTap: () => showZeonDialog<void>(context, _SupportSheet(request: request)),
                ),
            ],
          ),
        ...children,
        if (sync.managedNames.isNotEmpty) ...[
          if (items.valueOrNull?.isNotEmpty != true) const SizedBox(height: 20),
          SettingsGroup(
            title: 'По услуге ZEON',
            children: [
              for (final name in sync.managedNames)
                SettingsTile(leading: const Icon(Icons.verified_outlined), title: Text(name)),
            ],
          ),
        ],
      ],
    );
    return Scaffold(
      appBar: AppBar(
        centerTitle: false,
        title: const Text(personalProfileName),
        actions: [
          IconButton(
            tooltip: 'Обновить личный профиль',
            icon: sync.busy ? _spinner : const Icon(Icons.refresh_rounded),
            onPressed: _busy || sync.busy ? null : _refresh,
          ),
        ],
      ),
      body: items.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) => list(
          children: [
            const SettingsHint(message: 'Не удалось открыть список серверов.'),
            OutlinedButton(onPressed: () => ref.invalidate(personalServersProvider), child: const Text('Повторить')),
          ],
        ),
        data: (servers) => list(
          children: [
            Material(
              borderRadius: BorderRadius.circular(20),
              color: cs.secondaryContainer,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 20, 16, 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Ссылка на сервер или JSON',
                      style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                    ),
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

/// Dismissing the sheet never grants access. Approval is bound to the exact
/// preview shown here, so the next request always requires another decision.
class _SupportSheet extends ConsumerStatefulWidget {
  const _SupportSheet({required this.request});
  final SupportRequest request;

  @override
  ConsumerState<_SupportSheet> createState() => _SupportSheetState();
}

class _SupportSheetState extends ConsumerState<_SupportSheet> {
  SupportPreview? _preview;
  String? _error;
  bool _saving = false;

  String _message(Object error, String fallback) =>
      error is FormatException && error.message.isNotEmpty ? error.message : fallback;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      try {
        final preview = await ref.read(personalSyncProvider.notifier).preview(widget.request);
        if (mounted) setState(() => _preview = preview);
      } catch (error) {
        if (mounted) setState(() => _error = _message(error, 'Не удалось проверить запрос.'));
      }
    });
  }

  Future<void> _decide({SupportPreview? approval}) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await ref.read(personalSyncProvider.notifier).decide(widget.request, approval: approval);
    } catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = _message(error, 'Не удалось выполнить запрос. Попробуйте ещё раз.');
        });
      }
      return;
    }
    if (!mounted) return;
    final message = approval == null
        ? 'Запрос отклонён'
        : switch (widget.request.action) {
            SupportAction.list => 'Список отправлен',
            SupportAction.add => 'Сервер добавлен',
            SupportAction.delete => 'Сервер удалён',
          };
    ref.read(inAppNotificationControllerProvider).showSuccessToast(message);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final request = widget.request;
    final sync = ref.watch(personalSyncProvider);
    final active = request.expiresAt.isAfter(DateTime.now()) && sync.requests.any(request.matches);
    final preview = _preview;
    final status = ref.watch(connectionNotifierProvider).valueOrNull;
    final modifies = request.action != SupportAction.list;
    final switching = modifies && (status?.isSwitching ?? false);
    final (title, action, explanation) = switch (request.action) {
      SupportAction.list => (
        'Отправить список?',
        'Отправить',
        preview?.servers.isEmpty == true
            ? 'Поддержка ZEON увидит, что список личных серверов на этом устройстве пуст.'
            : 'Поддержка ZEON один раз получит названия, адреса, протоколы и служебные ID этих серверов. '
                  'Ключи останутся на устройстве.',
      ),
      SupportAction.delete => (
        'Удалить сервер?',
        'Удалить',
        'Поддержка ZEON предлагает удалить сервер с этого устройства.',
      ),
      SupportAction.add => (
        'Добавить сервер?',
        'Добавить',
        'Поддержка ZEON предлагает добавить сервер на это устройство.',
      ),
    };
    return ZeonDialog(
      icon: const Icon(Icons.support_agent_rounded),
      title: Text(title),
      canDismiss: !_saving,
      primaryAction: request.action != SupportAction.delete,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_saving)
            const Center(child: _spinner)
          else if (!active)
            Text(_error ?? 'Запрос больше не действует.')
          else ...[
            if (preview != null) ...[
              Text(explanation),
              for (final server in preview.servers) ...[
                const SizedBox(height: 12),
                Text(server.name, style: Theme.of(context).textTheme.titleMedium),
                Text('${server.protocol.toUpperCase()} · ${_address(server)}', textDirection: TextDirection.ltr),
              ],
              if (switching)
                const Text('Дождитесь переключения VPN.')
              else if (modifies && (status?.isConnected ?? false))
                const Text('VPN переподключится.'),
            ] else if (_error == null)
              const Center(child: _spinner),
          ],
          if (active && _error != null && !_saving) _InlineError(_error!),
        ],
      ),
      actions: active || _saving
          ? [
              TextButton(onPressed: _saving || sync.busy ? null : () => _decide(), child: const Text('Отклонить')),
              TextButton(
                style: request.action == SupportAction.delete
                    ? TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error)
                    : null,
                onPressed: _saving || sync.busy || switching || preview == null
                    ? null
                    : () => _decide(approval: preview),
                child: Text(action),
              ),
            ]
          : [TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Закрыть'))],
    );
  }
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
  int? _testing;
  final _results = <int, int>{};

  Future<void> _probe(int row) async {
    if (_testing != null || _busy) return;
    final draft = _draft!;
    setState(() {
      _testing = row;
      _results.remove(row);
    });
    var result = -1;
    try {
      result = await probePersonalServer(draft.parameters(row));
    } catch (_) {
      // Never put platform messages or credentials into a toast.
    } finally {
      if (mounted) {
        setState(() {
          _testing = null;
          if (identical(_draft, draft)) _results[row] = result;
        });
      }
    }
  }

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
        _results.clear();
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
      _Step.review when draft!.count > 1 => 'Распознано · ${draft.count}',
      _Step.review => 'Распознано',
    };
    final action = switch (_step) {
      _Step.input => 'Разобрать',
      _Step.rename => 'Готово',
      _Step.review when unchanged => 'Изменить',
      _Step.review when draft!.editedIndex != null => 'Сохранить',
      _Step.review => 'Добавить',
    };
    final saving = reviewing && !unchanged;
    final testing = _testing != null;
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
                rename: _busy || testing ? null : () => _show(_Step.rename, row: i),
              ),
              if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android)
                _ConnectionCheck(
                  result: _results[i],
                  testing: _testing == i,
                  onPressed: _busy || testing ? null : () => _probe(i),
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
                hintText: renaming ? 'Название сервера' : 'VLESS, SS, VMess, Trojan, HY2 или JSON',
                border: const OutlineInputBorder(),
              ),
            ),
          if (_error != null) _InlineError(_error!),
        ],
      ),
      actions: [
        TextButton(onPressed: _busy ? null : _back, child: Text(unchanged ? 'Закрыть' : 'Отмена')),
        TextButton(
          onPressed: _busy || testing || (saving && (status?.isSwitching ?? false))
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

class _ConnectionCheck extends StatelessWidget {
  const _ConnectionCheck({required this.result, required this.testing, required this.onPressed});

  final int? result;
  final bool testing;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final outcome = switch (result) {
      null => null,
      -2 => 'Отключите VPN и повторите проверку.',
      -3 => 'Проверка недоступна для этой конфигурации.',
      final int ms when ms > 0 => 'Соединение установлено · $ms мс',
      _ => 'Нет ответа. Проверьте сеть и параметры сервера.',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextButton.icon(
          icon: testing ? _spinner : const Icon(Icons.network_check_rounded),
          label: Text(
            testing
                ? 'Подключение…'
                : result == null
                ? 'Проверить соединение'
                : 'Проверить ещё раз',
          ),
          onPressed: onPressed,
        ),
        if (outcome != null)
          Semantics(
            liveRegion: true,
            child: Text(
              outcome,
              style: theme.textTheme.bodySmall?.copyWith(
                color: result! > 0 ? theme.colorScheme.primary : theme.colorScheme.onSurfaceVariant,
              ),
            ),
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
