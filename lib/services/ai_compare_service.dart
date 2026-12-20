import 'dart:convert';
import 'dart:typed_data';
import 'package:image/image.dart' as img;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../features/protocols/domain/ai_analysis.dart';
import '../features/organization/infrastructure/supabase_enterprise_connection_service.dart';

class AiCompareService {
  static const _maxSide = 1024; // макс. сторона перед отправкой в AI

  // Ресайз + кодирование в JPEG для стабильной отправки
  static Uint8List _prepare(Uint8List bytes) {
    final decoded = img.decodeImage(bytes);
    if (decoded == null) return bytes;
    img.Image resized = decoded;
    if (decoded.width > _maxSide || decoded.height > _maxSide) {
      resized = decoded.width >= decoded.height
          ? img.copyResize(decoded, width: _maxSide)
          : img.copyResize(decoded, height: _maxSide);
    }
    return Uint8List.fromList(img.encodeJpg(resized, quality: 88));
  }

  static Future<AiAnalysis> analyze(Uint8List ref, Uint8List cmp,
      {String? organizationId, String? jobId, bool enterprise = false}) async {
    final refData = _prepare(ref);
    final cmpData = _prepare(cmp);

    if (enterprise && organizationId != null) {
      final service =
          SupabaseEnterpriseConnectionService(Supabase.instance.client);
      final connections = await service.load(organizationId);
      if (connections.any((c) => c.kind == 'agent' && c.enabled)) {
        final data = await service
            .request(organizationId, 'agent', 'compare', jobId: jobId, body: {
          'refImage': base64Encode(refData),
          'cmpImage': base64Encode(cmpData),
          'refMediaType': 'image/jpeg',
          'cmpMediaType': 'image/jpeg'
        });
        return AiAnalysis.fromJson(
            Map<String, dynamic>.from(data['analysis'] as Map));
      }
    }
    final response = await Supabase.instance.client.functions.invoke(
      'analyze-print',
      body: {
        'refImage': base64Encode(refData),
        'cmpImage': base64Encode(cmpData),
        'refMediaType': 'image/jpeg',
        'cmpMediaType': 'image/jpeg',
      },
    );

    if (response.status != 200) {
      throw Exception('Ошибка сервера: ${response.status}');
    }

    final data = response.data as Map<String, dynamic>;
    if (data['error'] != null) throw Exception(data['error']);

    return AiAnalysis.fromJson(data['analysis'] as Map<String, dynamic>);
  }

  // Анализ качества одного эталонного изображения
  static Future<AiAnalysis> analyzeReference(Uint8List ref) async {
    final refData = _prepare(ref);
    final response = await Supabase.instance.client.functions.invoke(
      'analyze-print',
      body: {
        'refImage': base64Encode(refData),
        'cmpImage': base64Encode(refData), // тот же снимок
        'refMediaType': 'image/jpeg',
        'cmpMediaType': 'image/jpeg',
        'mode': 'reference_quality', // подсказка для prompt
      },
    );
    if (response.status != 200) {
      throw Exception('Ошибка сервера: ${response.status}');
    }
    final data = response.data as Map<String, dynamic>;
    if (data['error'] != null) throw Exception(data['error']);
    return AiAnalysis.fromJson(data['analysis'] as Map<String, dynamic>);
  }
}
