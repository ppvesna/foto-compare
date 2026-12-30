import 'dart:convert';

import 'package:uuid/uuid.dart';

import 'ai_analysis.dart';

class CheckProtocol {
  final String id;
  final DateTime createdAt;
  final String ownerUserId;
  final String organizationId;
  final String jobId;
  final String jobNumber;
  final String customerId;
  final String customerName;
  final bool customerConfirmed;
  final double score;
  final String verdict;
  final String refSize;
  final String cmpSize;
  final String labId;
  final String referenceId;
  final String referenceLabel;
  final String sampleLabel;
  final String sampleImageId;
  final int sampleNo;
  final double? labMatch;
  final String deltaEFormula;
  final String captureLighting;
  final String captureFilter;
  final String cameraProfileId;
  final String cameraProfileName;
  final String comparisonAlgorithm;
  final double apertureMm;
  final bool aiAnalysisPerformed;
  final String aiVerdict;
  final AiAnalysis? aiReport;
  // Nullable only for hot-upgraded/legacy in-memory objects. JSON loading and
  // every new protocol still receive the explicit safe defaults below.
  final String? inspectionDecision;
  final String? inspectionDecisionNote;
  final DateTime? inspectionDecisionAt;
  final List<CheckProtocolStage> stages;
  final int attemptNumber;
  final String sampleKey;
  final bool archived;
  final Map<String, dynamic> comparisonParameters;
  final String executorName;
  final bool localSummary;
  final bool organizationUploadPending;
  final String cloudLocation;
  // Empty denotes a legacy record. Drafts never participate in cloud sync.
  final String archiveState;
  final String archiveDestination;
  final String archiveAssetId;
  bool get isDraft => archiveState == 'draft';
  bool get isDiscarded => archiveState == 'discarded';
  bool get isExplicitlySaved => archiveState == 'saved';
  bool get archiveUploadPending =>
      isExplicitlySaved &&
      archiveDestination.isNotEmpty &&
      archiveDestination != 'device' &&
      cloudLocation.isEmpty;
  final int revision;
  // null: older protocol; empty: this calculation produced no map.
  final String? differenceMapDigest;

  const CheckProtocol({
    required this.id,
    required this.createdAt,
    this.ownerUserId = '',
    this.organizationId = '',
    this.jobId = '',
    this.jobNumber = '',
    this.customerId = '',
    this.customerName = '',
    this.customerConfirmed = false,
    required this.score,
    required this.verdict,
    required this.refSize,
    required this.cmpSize,
    required this.labId,
    this.referenceId = '',
    this.referenceLabel = 'Эталон',
    this.sampleLabel = 'Образец',
    this.sampleImageId = '',
    this.sampleNo = 1,
    required this.labMatch,
    this.deltaEFormula = 'ΔE*76',
    this.captureLighting = 'D65',
    this.captureFilter = 'Без фильтра',
    this.cameraProfileId = '',
    this.cameraProfileName = '',
    this.comparisonAlgorithm = '',
    this.apertureMm = 2,
    this.aiAnalysisPerformed = false,
    this.aiVerdict = '',
    this.aiReport,
    this.inspectionDecision = 'pending',
    this.inspectionDecisionNote = '',
    this.inspectionDecisionAt,
    required this.stages,
    this.attemptNumber = 1,
    this.sampleKey = '',
    this.archived = false,
    this.comparisonParameters = const {},
    this.executorName = '',
    this.localSummary = false,
    this.organizationUploadPending = false,
    this.cloudLocation = '',
    this.archiveState = '',
    this.archiveDestination = '',
    this.archiveAssetId = '',
    this.revision = 1,
    this.differenceMapDigest,
  });

  factory CheckProtocol.fromJson(Map<String, dynamic> json) => CheckProtocol(
        id: json['id'] as String,
        differenceMapDigest: json['differenceMapDigest'] as String?,
        revision: (json['revision'] as num?)?.toInt() ?? 1,
        attemptNumber: (json['attemptNumber'] as num?)?.toInt() ?? 1,
        sampleKey: json['sampleKey'] as String? ?? '',
        archived: json['archived'] == true,
        comparisonParameters: Map<String, dynamic>.from(
            json['comparisonParameters'] as Map? ?? const {}),
        executorName: json['executorName'] as String? ?? '',
        localSummary: json['localSummary'] == true,
        organizationUploadPending: json['organizationUploadPending'] == true,
        cloudLocation: json['cloudLocation'] as String? ?? '',
        archiveState: json['archiveState'] as String? ?? '',
        archiveDestination: json['archiveDestination'] as String? ?? '',
        archiveAssetId: json['archiveAssetId'] as String? ?? '',
        createdAt: DateTime.parse(json['createdAt'] as String),
        ownerUserId: json['ownerUserId'] as String? ?? '',
        organizationId: json['organizationId'] as String? ?? '',
        jobId: json['jobId'] as String? ?? '',
        jobNumber: json['jobNumber'] as String? ?? '',
        customerId: json['customerId'] as String? ?? '',
        customerName: json['customerName'] as String? ?? '',
        customerConfirmed: json['customerConfirmed'] as bool? ?? false,
        score: (json['score'] as num).toDouble(),
        verdict: json['verdict'] as String,
        refSize: json['refSize'] as String,
        cmpSize: json['cmpSize'] as String,
        labId: json['labId'] as String? ?? '-',
        referenceId: json['referenceId'] as String? ?? '',
        referenceLabel: json['referenceLabel'] as String? ?? 'Эталон',
        sampleLabel: json['sampleLabel'] as String? ?? 'Образец',
        sampleImageId: json['sampleImageId'] as String? ?? '',
        sampleNo: (json['sampleNo'] as num?)?.toInt() ?? 1,
        labMatch: (json['labMatch'] as num?)?.toDouble(),
        deltaEFormula: json['deltaEFormula'] as String? ?? 'ΔE*76',
        captureLighting: json['captureLighting'] as String? ??
            json['illuminant'] as String? ??
            'D65',
        captureFilter: json['captureFilter'] as String? ??
            json['measurementCondition'] as String? ??
            'Без фильтра',
        cameraProfileId: json['cameraProfileId'] as String? ?? '',
        cameraProfileName: json['cameraProfileName'] as String? ?? '',
        comparisonAlgorithm: json['comparisonAlgorithm'] as String? ?? '',
        apertureMm: (json['apertureMm'] as num?)?.toDouble() ?? 2,
        aiAnalysisPerformed: json['aiAnalysisPerformed'] as bool? ?? false,
        aiVerdict: json['aiVerdict'] as String? ?? '',
        aiReport: json['aiReport'] is Map<String, dynamic>
            ? AiAnalysis.fromJson(json['aiReport'] as Map<String, dynamic>)
            : null,
        inspectionDecision: json['inspectionDecision'] as String? ?? 'pending',
        inspectionDecisionNote: json['inspectionDecisionNote'] as String? ?? '',
        inspectionDecisionAt: json['inspectionDecisionAt'] == null
            ? null
            : DateTime.tryParse(json['inspectionDecisionAt'] as String),
        stages: (json['stages'] as List)
            .map((e) => CheckProtocolStage.fromJson(
                  Map<String, dynamic>.from(e as Map),
                ))
            .toList(),
      );

  // For older protocols without a map fingerprint, only known metadata edits
  // can carry over the previous comparison's map.
  bool canInheritDifferenceMap(CheckProtocol previous) {
    if (differenceMapDigest != null || previous.differenceMapDigest != null) {
      return differenceMapDigest != null &&
          differenceMapDigest!.isNotEmpty &&
          differenceMapDigest == previous.differenceMapDigest;
    }
    String comparison(CheckProtocol p) {
      final values = p.toJson();
      for (final key in const [
        'revision',
        'archiveState',
        'archiveDestination',
        'archiveAssetId',
        'cloudLocation',
        'archived',
        'inspectionDecision',
        'inspectionDecisionNote',
        'inspectionDecisionAt',
        'aiAnalysisPerformed',
        'aiVerdict',
        'aiReport'
      ]) {
        values.remove(key);
      }
      if (p.organizationId.isNotEmpty) {
        values.remove('organizationUploadPending');
        values.remove('cloudLocation');
      }
      return jsonEncode(values);
    }

    return comparison(this) == comparison(previous);
  }

  // Timestamp IDs collide when separate tabs finish in the same millisecond.
  static String newId() => const Uuid().v4();

  /// Calculates the next number for a snapshot of history. Allocation must be
  /// performed under the same lock as insertion (CheckHistoryService.saveRetry).
  static int nextAttemptNumber(
      CheckProtocol source, Iterable<CheckProtocol> history) {
    var latest = source.attemptNumber;
    for (final p in history) {
      final sameSample = source.sampleKey.isNotEmpty && p.sampleKey.isNotEmpty
          ? p.sampleKey == source.sampleKey
          : p.jobId == source.jobId && p.sampleNo == source.sampleNo;
      if (p.ownerUserId == source.ownerUserId &&
          p.organizationId == source.organizationId &&
          sameSample &&
          p.attemptNumber > latest) {
        latest = p.attemptNumber;
      }
    }
    return latest + 1;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'revision': revision,
        if (archiveState.isNotEmpty) 'archiveState': archiveState,
        if (archiveDestination.isNotEmpty)
          'archiveDestination': archiveDestination,
        if (archiveAssetId.isNotEmpty) 'archiveAssetId': archiveAssetId,
        if (differenceMapDigest != null)
          'differenceMapDigest': differenceMapDigest,
        'attemptNumber': attemptNumber,
        'sampleKey': sampleKey,
        'archived': archived,
        'comparisonParameters': comparisonParameters,
        'executorName': executorName,
        'localSummary': localSummary,
        if (organizationUploadPending) 'organizationUploadPending': true,
        'cloudLocation': cloudLocation,
        'createdAt': createdAt.toIso8601String(),
        'ownerUserId': ownerUserId,
        'organizationId': organizationId,
        'jobId': jobId,
        'jobNumber': jobNumber,
        'customerId': customerId,
        'customerName': customerName,
        'customerConfirmed': customerConfirmed,
        'score': score,
        'verdict': verdict,
        'refSize': refSize,
        'cmpSize': cmpSize,
        'labId': labId,
        'referenceId': referenceId,
        'referenceLabel': referenceLabel,
        'sampleLabel': sampleLabel,
        'sampleImageId': sampleImageId,
        'sampleNo': sampleNo,
        'labMatch': labMatch,
        'deltaEFormula': deltaEFormula,
        'captureLighting': captureLighting,
        'captureFilter': captureFilter,
        'cameraProfileId': cameraProfileId,
        'cameraProfileName': cameraProfileName,
        'comparisonAlgorithm': comparisonAlgorithm,
        'apertureMm': apertureMm,
        'aiAnalysisPerformed': aiAnalysisPerformed,
        'aiVerdict': aiVerdict,
        if (aiReport != null) 'aiReport': aiReport!.toJson(),
        'inspectionDecision': inspectionDecision,
        'inspectionDecisionNote': inspectionDecisionNote,
        'inspectionDecisionAt': inspectionDecisionAt?.toIso8601String(),
        'stages': stages.map((e) => e.toJson()).toList(),
      };
}

class CheckProtocolStage {
  final String name;
  final String status;
  final String metric;
  final String comment;

  const CheckProtocolStage({
    required this.name,
    required this.status,
    required this.metric,
    required this.comment,
  });

  factory CheckProtocolStage.fromJson(Map<String, dynamic> json) =>
      CheckProtocolStage(
        name: json['name'] as String,
        status: json['status'] as String,
        metric: json['metric'] as String,
        comment: json['comment'] as String,
      );

  Map<String, dynamic> toJson() => {
        'name': name,
        'status': status,
        'metric': metric,
        'comment': comment,
      };
}
