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

const _notice = 'Вставьте ссылку vless:// или JSON сервера. Ссылки на подписки других VPN-операторов не принимаются.';
const _reconnect = 'При сохранении VPN переподключится.';

class PersonalServersPage extends ConsumerStatefulWidget {
  const PersonalServersPage({super.key});

  @override
  ConsumerState<PersonalServersPage> createState() => _PersonalServersPageState();
}

class _PersonalServersPageState extends ConsumerState<PersonalServersPage> {
  bool _deleting = false;

  Future<void> _delete(List<PersonalServer> servers, int index) async {
    final connected = ref.read(connectionNotifierProvider).valueOrNull?.isConnected ?? false;
    final confirmed = await ref
        .read(dialogNotifierProvider.notifier)
        .showConfirmation(
          title: 'Удалить сервер?',
          message:
              '«${servers[index].name}» исчезнет из общего списка. Чтобы вернуть сервер, понадобится его конфигурация.'
              '${connected ? ' VPN переподключится.' : ''}',
          positiveBtnTxt: 'Удалить',
        );
    if (!mounted || !confirmed || _deleting) return;
    setState(() => _deleting = true);
    try {
      await ref.read(personalServiceProvider).save(servers, [...servers]..removeAt(index));
      if (mounted) ref.read(inAppNotificationControllerProvider).showSuccessToast('Сервер удалён');
    } catch (error) {
      if (mounted) {
        CustomToast.error(
          error is FormatException ? error.message : 'Не удалось удалить сервер. Повторите попытку.',
        ).show(context);
      }
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = ref.watch(personalServersProvider);
    final status = ref.watch(connectionNotifierProvider).valueOrNull;
    final busy = _deleting || (status?.isSwitching ?? false);
    return Scaffold(
      appBar: AppBar(centerTitle: false, title: const Text(personalProfileName)),
      body: items.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) => SettingsList(
          children: [
            const SettingsHint(message: 'Не удалось прочитать личные серверы. Сохранённые данные не изменены.'),
            OutlinedButton(onPressed: () => ref.invalidate(personalServersProvider), child: const Text('Повторить')),
          ],
        ),
        data: (servers) => SettingsList(
          children: [
            if (servers.isEmpty) ...[
              const SettingsHint(
                message:
                    'Свои серверы появятся в общем списке вместе с серверами ZEON. Они хранятся только на этом устройстве.',
              ),
              Material(
                color: Theme.of(context).colorScheme.secondaryContainer,
                borderRadius: BorderRadius.circular(20),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: _ServerEditor(servers: servers, inline: true),
                ),
              ),
            ] else ...[
              SettingsGroup(
                children: [
                  SettingsTile(
                    leading: const Icon(Icons.add_circle_outline_rounded),
                    title: const Text('Добавить сервер'),
                    enabled: !busy,
                    onTap: () => showZeonDialog<void>(context, _ServerEditor(servers: servers)),
                  ),
                ],
              ),
              SettingsGroup(
                title: 'Мои серверы · ${servers.length}',
                children: [
                  for (var i = 0; i < servers.length; i++)
                    SettingsTile(
                      leading: const Icon(Icons.dns_outlined),
                      title: Text(servers[i].name, overflow: TextOverflow.ellipsis, maxLines: 2),
                      subtitle: Text(
                        '${servers[i].protocol.toUpperCase()} · ${servers[i].host}:${servers[i].port}',
                        textDirection: TextDirection.ltr,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      enabled: !busy,
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Изменить сервер',
                            icon: const Icon(Icons.edit_outlined),
                            onPressed: busy
                                ? null
                                : () => showZeonDialog<void>(context, _ServerEditor(servers: servers, index: i)),
                          ),
                          IconButton(
                            tooltip: 'Удалить сервер',
                            icon: Icon(Icons.delete_outline_rounded, color: Theme.of(context).colorScheme.error),
                            onPressed: busy ? null : () => _delete(servers, i),
                          ),
                        ],
                      ),
                      onTap: () => showZeonDialog<void>(context, _ServerEditor(servers: servers, index: i)),
                    ),
                ],
              ),
              if (_deleting) const LinearProgressIndicator(),
              const SettingsHint(
                message:
                    'В общем списке эти серверы отмечены как «Личный». Они хранятся только на этом устройстве и участвуют в автовыборе.',
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ServerEditor extends ConsumerStatefulWidget {
  const _ServerEditor({required this.servers, this.index, this.inline = false});

  final List<PersonalServer> servers;
  final int? index;
  final bool inline;

  @override
  ConsumerState<_ServerEditor> createState() => _ServerEditorState();
}

class _ServerEditorState extends ConsumerState<_ServerEditor> {
  final _config = TextEditingController();
  late final _name = TextEditingController(text: _initial?.name);
  PersonalServer? get _initial => widget.index == null ? null : widget.servers[widget.index!];
  bool _showConfig = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _config.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    try {
      final value = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim() ?? '';
      if (!mounted || _busy) return;
      if (value.isEmpty) {
        setState(() => _error = 'В буфере обмена нет текста.');
        return;
      }
      _config.text = value;
      setState(() => _error = null);
    } catch (_) {
      if (mounted) setState(() => _error = 'Вставьте текст вручную.');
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
      final current = widget.servers;
      final editing = _initial;
      final incoming = editing != null && !_showConfig ? [editing] : PersonalServer.parse(_config.text);
      if (incoming.length == 1 && (editing != null || _name.text.trim().isNotEmpty)) {
        incoming[0] = incoming.single.renamed(_name.text);
      } else if (incoming.length > 1 && _name.text.trim().isNotEmpty) {
        throw const FormatException('Оставьте название пустым, чтобы добавить несколько серверов.');
      }
      final updated = mergePersonalServers(current, incoming, replaceIndex: widget.index);
      final count = updated.length - current.length;
      final skipped = incoming.length - count;
      final notifications = ref.read(inAppNotificationControllerProvider);
      await ref.read(personalServiceProvider).save(current, updated, editedIndex: widget.index);
      notifications.showSuccessToast(
        editing != null
            ? 'Сервер изменён'
            : 'Добавлено серверов — $count${skipped > 0 ? '. Пропущено повторов — $skipped' : ''}',
      );
      if (mounted && !widget.inline) Navigator.of(context).pop();
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Не удалось сохранить серверы. Повторите попытку.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final editing = _initial;
    final status = ref.watch(connectionNotifierProvider).valueOrNull;
    final theme = Theme.of(context);
    final disabled = _busy || (status?.isSwitching ?? false);
    final action = _busy
        ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2))
        : Text(editing == null ? 'Добавить' : 'Сохранить');
    final fields = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (editing == null || _showConfig) ...[
          Text(_notice, style: theme.textTheme.bodyMedium),
          const SizedBox(height: 12),
          TextField(
            controller: _config,
            enabled: !_busy,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            textDirection: TextDirection.ltr,
            keyboardType: TextInputType.multiline,
            minLines: 3,
            maxLines: 6,
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            decoration: const InputDecoration(
              labelText: 'Конфигурация',
              hintText: 'vless://…  или  { … }',
              alignLabelWithHint: true,
              border: OutlineInputBorder(),
            ),
          ),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton.icon(
              onPressed: _busy ? null : _paste,
              icon: const Icon(Icons.content_paste_rounded, size: 19),
              label: const Text('Вставить'),
            ),
          ),
          if (editing == null)
            Text('Несколько ссылок VLESS вставляйте по одной на строку.', style: theme.textTheme.bodySmall),
        ] else ...[
          Text(
            '${editing.protocol.toUpperCase()} · ${editing.host}:${editing.port}',
            style: theme.textTheme.bodyMedium,
          ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              icon: const Icon(Icons.visibility_outlined),
              onPressed: _busy
                  ? null
                  : () {
                      _config.text = editing.source;
                      setState(() => _showConfig = true);
                    },
              label: const Text('Показать и изменить конфигурацию'),
            ),
          ),
        ],
        const SizedBox(height: 16),
        TextField(
          controller: _name,
          enabled: !_busy,
          maxLength: PersonalServer.maxNameLength,
          textInputAction: TextInputAction.done,
          onChanged: (_) {
            if (_error != null) setState(() => _error = null);
          },
          decoration: InputDecoration(
            labelText: editing == null ? 'Название (необязательно)' : 'Название',
            border: const OutlineInputBorder(),
          ),
        ),
        if (status?.isConnected ?? false) Text(_reconnect, style: theme.textTheme.bodySmall),
        if (_error != null)
          Semantics(
            liveRegion: true,
            child: Text(_error!, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.error)),
          ),
        if (widget.inline) ...[
          const SizedBox(height: 16),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(48, 50)),
            onPressed: disabled ? null : _submit,
            child: action,
          ),
        ],
      ],
    );
    if (widget.inline) return fields;
    return ZeonDialog(
      title: Text(editing == null ? 'Добавить сервер' : 'Изменить сервер'),
      canDismiss: !_busy,
      content: fields,
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.of(context).pop(), child: const Text('Отмена')),
        TextButton(onPressed: disabled ? null : _submit, child: action),
      ],
    );
  }
}
