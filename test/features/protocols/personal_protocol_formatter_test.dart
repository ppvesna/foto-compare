import 'package:flutter_test/flutter_test.dart';
import 'package:photo_compare/features/protocols/protocols.dart';

void main() {
  test('formats a compact plain-text protocol for sharing', () {
    final text = PersonalProtocolFormatter.format(
      CheckProtocol(
        id: 'check-1',
        createdAt: DateTime(2026, 10, 9, 14, 5),
        score: 91.25,
        verdict: 'В норме',
        refSize: '100×100',
        cmpSize: '100×100',
        labId: 'lab-1',
        referenceLabel: 'Эталон 1',
        sampleLabel: 'Образец 2',
        labMatch: 98,
        aiAnalysisPerformed: true,
        aiVerdict: 'допустимо',
        stages: const [
          CheckProtocolStage(
            name: 'Цветовая карта ΔE*76',
            status: 'OK',
            metric: 'max 2,1 · среднее 0,8',
            comment: 'В норме',
          ),
          CheckProtocolStage(
            name: 'Геометрия ЧБ',
            status: 'OK',
            metric: '99,2%',
            comment: 'В норме',
          ),
          CheckProtocolStage(
            name: 'Время обработки',
            status: 'INFO',
            metric: '3,2 сек',
            comment: '',
          ),
        ],
      ),
    );

    expect(text, contains('TRIMATRIX · КРАТКИЙ ПРОТОКОЛ'));
    expect(text, contains('09.10.2026 · 14:05'));
    expect(text, contains('Сходство: 91,3%'));
    expect(text, contains('AI-анализ: выполнен · допустимо'));
    expect(text, contains('Цвет: max 2,1 · среднее 0,8'));
    expect(text, contains('Геометрия: 99,2%'));
    expect(text, isNot(contains('Время обработки')));
    expect(text, isNot(contains('Работа:')));
    expect(text, isNot(contains('Заказчик:')));
  });

  test('old protocols default to no AI analysis', () {
    final protocol = CheckProtocol.fromJson({
      'id': 'legacy',
      'createdAt': DateTime(2026).toIso8601String(),
      'score': 90,
      'verdict': 'PASS',
      'refSize': '10×10',
      'cmpSize': '10×10',
      'labId': '-',
      'labMatch': null,
      'stages': const <Map<String, dynamic>>[],
    });

    expect(protocol.aiAnalysisPerformed, isFalse);
    expect(protocol.aiVerdict, isEmpty);
    expect(protocol.inspectionDecision, 'pending');
    expect(protocol.inspectionDecisionNote, isEmpty);
    expect(protocol.inspectionDecisionAt, isNull);
  });

  test('production decision survives protocol serialization', () {
    final decidedAt = DateTime.utc(2026, 11, 2, 11, 45);
    final protocol = CheckProtocol(
      id: 'decision',
      cameraProfileId: 'camera-3',
      comparisonAlgorithm: 'trimatrix',
      cameraProfileName: 'Рабочее место Пети',
      createdAt: DateTime.utc(2026, 11, 2, 11, 40),
      score: 82,
      verdict: 'Стоп',
      refSize: '10×10',
      cmpSize: '10×10',
      labId: '-',
      labMatch: null,
      inspectionDecision: 'blocked',
      inspectionDecisionNote: 'Полоса по краю',
      inspectionDecisionAt: decidedAt,
      stages: const [],
    );

    final restored = CheckProtocol.fromJson(protocol.toJson());

    expect(restored.comparisonAlgorithm, 'trimatrix');
    expect(restored.cameraProfileId, 'camera-3');
    expect(restored.cameraProfileName, 'Рабочее место Пети');
    final legacy = protocol.toJson()
      ..remove('cameraProfileId')
      ..remove('cameraProfileName');
    expect(CheckProtocol.fromJson(legacy).cameraProfileName, isEmpty);
    expect(CheckProtocol.fromJson(legacy).cameraProfileId, isEmpty);
    expect(restored.inspectionDecision, 'blocked');
    expect(restored.inspectionDecisionNote, 'Полоса по краю');
    expect(restored.inspectionDecisionAt, decidedAt);
  });
}
