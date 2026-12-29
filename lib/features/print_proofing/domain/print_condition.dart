enum PrintConditionSource {
  quickCamera,
  iccImport,
}

extension PrintConditionSourceLabel on PrintConditionSource {
  String get label => switch (this) {
        PrintConditionSource.quickCamera => 'Быстрый профиль камеры',
        PrintConditionSource.iccImport => 'Профессиональный ICC',
      };
}

enum PrintConditionStatus {
  draft,
  verified,
  published,
  archived,
}

extension PrintConditionStatusLabel on PrintConditionStatus {
  String get label => switch (this) {
        PrintConditionStatus.draft => 'Черновик',
        PrintConditionStatus.verified => 'Проверен',
        PrintConditionStatus.published => 'Опубликован',
        PrintConditionStatus.archived => 'Архив',
      };
}

class PrintMediaWhitePoint {
  final double l;
  final double a;
  final double b;

  const PrintMediaWhitePoint({
    required this.l,
    required this.a,
    required this.b,
  });

  bool get isPlausible =>
      l.isFinite &&
      a.isFinite &&
      b.isFinite &&
      l >= 0 &&
      l <= 100 &&
      a >= -128 &&
      a <= 127 &&
      b >= -128 &&
      b <= 127;

  Map<String, dynamic> toJson() => {'l': l, 'a': a, 'b': b};

  factory PrintMediaWhitePoint.fromJson(Map<String, dynamic> json) =>
      PrintMediaWhitePoint(
        l: (json['l'] as num).toDouble(),
        a: (json['a'] as num).toDouble(),
        b: (json['b'] as num).toDouble(),
      );
}

enum PrintMethod { offset, flexo, gravure, digital, other }

extension PrintMethodLabel on PrintMethod {
  String get label => switch (this) {
        PrintMethod.offset => 'Офсет',
        PrintMethod.flexo => 'Флексо',
        PrintMethod.gravure => 'Глубокая',
        PrintMethod.digital => 'Цифровая',
        PrintMethod.other => 'Другое',
      };
}

enum PrintMaterialType { coatedPaper, uncoatedPaper, board, film, foil, other }

extension PrintMaterialTypeLabel on PrintMaterialType {
  String get label => switch (this) {
        PrintMaterialType.coatedPaper => 'Мелованная бумага',
        PrintMaterialType.uncoatedPaper => 'Немелованная бумага',
        PrintMaterialType.board => 'Картон',
        PrintMaterialType.film => 'Плёнка',
        PrintMaterialType.foil => 'Фольга',
        PrintMaterialType.other => 'Другое',
      };
}

enum PrintInkChannel { c, m, y, k }

/// Optional operator targets, not certification limits. TVI is measured in
/// percentage points, not percent of the nominal dot value.
class PrintChannelTargets {
  static const tviNominals = [95, 75, 50, 25, 5];
  final double? density100;
  final double? densityTolerance;
  final Map<int, double> tvi;
  final double? tviTolerance;
  final double? minimumDot;

  const PrintChannelTargets({
    this.density100,
    this.densityTolerance,
    this.tvi = const {},
    this.tviTolerance,
    this.minimumDot,
  });

  bool get isEmpty =>
      density100 == null &&
      densityTolerance == null &&
      tvi.isEmpty &&
      tviTolerance == null &&
      minimumDot == null;

  bool get isValid =>
      _inRange(density100, 0) &&
      _inRange(densityTolerance, 0) &&
      _inRange(tviTolerance, 0, 100) &&
      _inRange(minimumDot, 0, 100) &&
      tvi.entries.every((e) =>
          tviNominals.contains(e.key) &&
          _inRange(e.value, -e.key.toDouble(), 100 - e.key.toDouble()));

  static bool _inRange(double? value, double min, [double? max]) =>
      value == null ||
      (value.isFinite && value >= min && (max == null || value <= max));

  Map<String, dynamic> toJson() => {
        if (density100 != null) 'density100': density100,
        if (densityTolerance != null) 'densityTolerance': densityTolerance,
        if (tvi.isNotEmpty)
          'tvi': {for (final e in tvi.entries) '${e.key}': e.value},
        if (tviTolerance != null) 'tviTolerance': tviTolerance,
        if (minimumDot != null) 'minimumDot': minimumDot,
      };

  factory PrintChannelTargets.fromJson(Map<String, dynamic> json) =>
      PrintChannelTargets(
        density100: (json['density100'] as num?)?.toDouble(),
        densityTolerance: (json['densityTolerance'] as num?)?.toDouble(),
        tvi: {
          for (final e in (json['tvi'] as Map? ?? {}).entries)
            int.parse(e.key as String): (e.value as num).toDouble()
        },
        tviTolerance: (json['tviTolerance'] as num?)?.toDouble(),
        minimumDot: (json['minimumDot'] as num?)?.toDouble(),
      );
}

class PrintConditionParameters {
  final PrintMethod? method;
  final PrintMaterialType? materialType;
  final Map<PrintInkChannel, PrintChannelTargets> channels;
  // User measurements, deliberately separate from ICC / verification evidence.
  final PrintMediaWhitePoint? materialWhitePoint;
  final String? whitePointMeasurementCondition;
  final double? paperWhiteness;
  // Visual sRGB gray level, not a measured white point or paper whiteness.
  final double? visualWhitePercent;

  const PrintConditionParameters({
    this.method,
    this.materialType,
    this.channels = const {},
    this.materialWhitePoint,
    this.whitePointMeasurementCondition,
    this.paperWhiteness,
    this.visualWhitePercent,
  });

  bool get isValid =>
      channels.values.every((v) => v.isValid) &&
      (materialWhitePoint?.isPlausible ?? true) &&
      (paperWhiteness?.isFinite ?? true) &&
      (visualWhitePercent == null ||
          (visualWhitePercent!.isFinite &&
              visualWhitePercent! >= 60 &&
              visualWhitePercent! <= 100));

  Map<String, dynamic> toJson() => {
        if (method != null) 'method': method!.name,
        if (materialType != null) 'materialType': materialType!.name,
        if (channels.isNotEmpty)
          'channels': {
            for (final entry in channels.entries)
              if (!entry.value.isEmpty) entry.key.name: entry.value.toJson(),
          },
        if (materialWhitePoint != null)
          'materialWhitePoint': materialWhitePoint!.toJson(),
        if (whitePointMeasurementCondition != null)
          'whitePointMeasurementCondition': whitePointMeasurementCondition,
        if (paperWhiteness != null) 'paperWhiteness': paperWhiteness,
        if (visualWhitePercent != null)
          'visualWhitePercent': visualWhitePercent,
      };

  factory PrintConditionParameters.fromJson(Map<String, dynamic> json) =>
      PrintConditionParameters(
        method: json['method'] == null
            ? null
            : PrintMethod.values.byName(json['method'] as String),
        materialType: json['materialType'] == null
            ? null
            : PrintMaterialType.values.byName(json['materialType'] as String),
        channels: {
          for (final e in (json['channels'] as Map? ?? {}).entries)
            PrintInkChannel.values.byName(e.key as String):
                PrintChannelTargets.fromJson(
                    Map<String, dynamic>.from(e.value as Map))
        },
        materialWhitePoint: json['materialWhitePoint'] == null
            ? null
            : PrintMediaWhitePoint.fromJson(
                Map<String, dynamic>.from(json['materialWhitePoint'] as Map)),
        whitePointMeasurementCondition:
            json['whitePointMeasurementCondition'] as String?,
        paperWhiteness: (json['paperWhiteness'] as num?)?.toDouble(),
        visualWhitePercent: (json['visualWhitePercent'] as num?)?.toDouble(),
      );
}

class QuickPrintProfileEvidence {
  final String cameraCalibrationProfileId;
  final int trainingPatchCount;
  final int validationPatchCount;
  final double? averageDeltaE;
  final double? maximumDeltaE;

  const QuickPrintProfileEvidence({
    required this.cameraCalibrationProfileId,
    required this.trainingPatchCount,
    required this.validationPatchCount,
    this.averageDeltaE,
    this.maximumDeltaE,
  });

  bool get isVerified =>
      cameraCalibrationProfileId.trim().isNotEmpty &&
      trainingPatchCount >= 4 &&
      validationPatchCount > 0 &&
      averageDeltaE != null &&
      maximumDeltaE != null &&
      averageDeltaE!.isFinite &&
      maximumDeltaE!.isFinite;
}

class IccPrintProfileEvidence {
  final String fileName;
  final int sizeBytes;
  final String profileClass;
  final String dataColorSpace;
  final String connectionSpace;
  final String version;
  final bool structurallyValid;

  const IccPrintProfileEvidence({
    required this.fileName,
    required this.sizeBytes,
    required this.profileClass,
    required this.dataColorSpace,
    required this.connectionSpace,
    required this.version,
    required this.structurallyValid,
  });

  bool get isSupportedOutputProfile =>
      structurallyValid &&
      profileClass == 'prtr' &&
      dataColorSpace == 'CMYK' &&
      (connectionSpace == 'Lab ' || connectionSpace == 'XYZ ');
}

class PrintCondition {
  final String id;
  final String? organizationId;
  final String? ownerUserId;
  final String displayName;
  final String machineName;
  final String materialName;
  final String inkSet;
  final PrintConditionSource source;
  final PrintConditionStatus status;
  final PrintMediaWhitePoint? mediaWhitePoint;
  final String measurementCondition;
  final PrintConditionParameters parameters;
  final QuickPrintProfileEvidence? quickEvidence;
  final IccPrintProfileEvidence? iccEvidence;
  final bool customerVisible;
  final bool usedInJobs;
  final DateTime createdAt;
  final DateTime updatedAt;

  const PrintCondition({
    required this.id,
    required this.organizationId,
    this.ownerUserId,
    required this.displayName,
    required this.machineName,
    required this.materialName,
    required this.inkSet,
    required this.source,
    required this.status,
    required this.measurementCondition,
    this.parameters = const PrintConditionParameters(),
    required this.customerVisible,
    this.usedInJobs = false,
    required this.createdAt,
    required this.updatedAt,
    this.mediaWhitePoint,
    this.quickEvidence,
    this.iccEvidence,
  });

  bool get hasIdentity =>
      displayName.trim().isNotEmpty &&
      machineName.trim().isNotEmpty &&
      materialName.trim().isNotEmpty &&
      inkSet.trim().isNotEmpty;

  bool get hasPublishableEvidence => switch (source) {
        PrintConditionSource.quickCamera => quickEvidence?.isVerified == true &&
            mediaWhitePoint?.isPlausible == true,
        PrintConditionSource.iccImport =>
          iccEvidence?.isSupportedOutputProfile == true,
      };

  bool get canPublish => hasIdentity && hasPublishableEvidence;

  bool get customerSelectable =>
      status == PrintConditionStatus.published && customerVisible && canPublish;
}
