import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:protobuf/protobuf.dart';
import 'package:zeon/core/localization/translations.dart';
import 'package:zeon/core/router/dialog/dialog_notifier.dart';
import 'package:zeon/features/settings/widget/settings_surface.dart';

class SettingCheckbox extends ConsumerWidget {
  const SettingCheckbox({
    super.key,
    required this.title,
    required this.values,
    required this.selectedValues,
    required this.setValue,
    this.defaultValue,
    this.t,
    this.icon,
    this.help,
  });

  final String title;
  final List<ProtobufEnum> values;
  final List<ProtobufEnum> selectedValues;
  final Function(List<ProtobufEnum> value) setValue;
  final List<ProtobufEnum>? defaultValue;
  final Map<String, String>? t;
  final IconData? icon;
  final String? help;

  String textWithTranslation(List<ProtobufEnum> e, WidgetRef ref) {
    if (t == null) {
      if (e.isEmpty) return ref.watch(translationsProvider).requireValue.common.empty;
      return e.map((e) => '$e').toList().join(', ');
    } else {
      if (e.isEmpty) return t![''] ?? ref.watch(translationsProvider).requireValue.common.empty;
      return e.map((e) => t!['$e'] ?? '$e').toList().join(', ');
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SettingsTile(
      help: help,
      title: Text(title),
      subtitle: Text(textWithTranslation(selectedValues, ref)),
      leading: icon != null ? Icon(icon) : null,
      onTap: () async {
        final result = await ref
            .read(dialogNotifierProvider.notifier)
            .showSettingCheckbox(
              title: title,
              values: values,
              selectedValues: selectedValues,
              defaultValue: defaultValue,
              t: t,
            );
        if (result is List<ProtobufEnum>) setValue(result);
      },
    );
  }
}
