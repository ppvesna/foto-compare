import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import '../../../capabilities/storage/storage.dart';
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
      'Профиль камеры: ${protocol.cameraProfileName.isEmpty ? 'Не выбран' : protocol.cameraProfileName}',
      'Формула цветового различия: ${protocol.deltaEFormula}',
      'Апертура: ${protocol.apertureMm.toString().replaceAll('.', ',')} мм',
      'Освещение: ${protocol.captureLighting}',
      'Оптический фильтр: ${protocol.captureFilter}',
      if (protocol.comparisonAlgorithm == 'trimatrix') 'Алгоритм: Trimatrix',
      if (protocol.comparisonAlgorithm == 'pixel')
        'Алгоритм: попиксельное сравнение',
    ].join('\n');
  }

  static Uint8List full(
    CheckProtocol protocol, {
    required Uint8List reference,
    required Uint8List sample,
    required Uint8List preview,
  }) =>
      encode({
        'protocol.json':
            Uint8List.fromList(utf8.encode(jsonEncode(protocol.toJson()))),
        'Протокол.txt': Uint8List.fromList(utf8.encode(report(protocol))),
        'Эталон.${detectImageAssetFormat(reference).extension}': reference,
        'Образец.${detectImageAssetFormat(sample).extension}': sample,
        'Карта отличий.png': preview,
      });

  static Uint8List? extract(Uint8List zip, String prefix) {
    final files = ZipDecoder().decodeBytes(zip);
    for (final file in files.files) {
      if (file.isFile && file.name.startsWith(prefix)) {
        return Uint8List.fromList(file.content);
      }
    }
    return null;
  }

  static CheckProtocol readProtocol(Uint8List zip) {
    final files = ZipDecoder().decodeBytes(zip);
    final file = files.files
        .where((file) => file.isFile && file.name == 'protocol.json')
        .single;
    return CheckProtocol.fromJson(Map<String, dynamic>.from(
        jsonDecode(utf8.decode(file.content)) as Map));
  }

  static Uint8List encode(Map<String, Uint8List> files) {
    final archive = Archive();
    for (final entry in files.entries) {
      archive.addFile(ArchiveFile(entry.key, entry.value.length, entry.value));
    }
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }
}
