import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import '../domain/check_protocol.dart';
import '../domain/personal_protocol_formatter.dart';

class ProtocolBundle {
  static String report(CheckProtocol protocol) {
    final ai = protocol.aiReport;
    final decision = switch (protocol.inspectionDecision) {
      'approved' => 'Допущен',
      'blocked' => 'Заблокирован',
      _ => 'Без решения',
    };
    return [
      PersonalProtocolFormatter.format(protocol),
      '',
      'Проверка №${protocol.attemptNumber}',
      'Исполнитель: ${protocol.executorName.isEmpty ? protocol.ownerUserId : protocol.executorName}',
      'Решение: $decision',
      if (protocol.inspectionDecisionAt != null)
        'Время решения: ${protocol.inspectionDecisionAt!.toIso8601String()}',
      if (protocol.inspectionDecisionNote?.isNotEmpty == true)
        'Причина: ${protocol.inspectionDecisionNote}',
      '',
      'Этапы проверки:',
      for (final stage in protocol.stages)
        '${stage.name}: ${stage.status} · ${stage.metric}\n${stage.comment}',
      if (ai != null) ...[
        '',
        'AI-анализ: ${ai.verdict}',
        ai.summary,
        for (final issue in ai.issues)
          '${issue.type} · ${issue.severity} · ${issue.location}: ${issue.description}',
        ...ai.recommendations,
      ],
      '',
      'Параметры расчёта и профиль камеры:',
      const JsonEncoder.withIndent('  ').convert(protocol.comparisonParameters),
    ].join('\n');
  }

  static Uint8List encode(Map<String, Uint8List> files) {
    final archive = Archive();
    for (final entry in files.entries) {
      archive.addFile(ArchiveFile(entry.key, entry.value.length, entry.value));
    }
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }
}
