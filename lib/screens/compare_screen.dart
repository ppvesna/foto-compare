import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;
import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, HardwareKeyboard, KeyEvent;
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../config/app_theme.dart';
import '../capabilities/storage/storage.dart';
import '../features/billing/billing.dart';
import '../features/capture/capture.dart';
import '../features/color_analysis/color_analysis.dart';
import '../features/organization/organization.dart';
import '../features/production/production.dart';
import '../features/print_proofing/print_proofing.dart';
import '../features/print_proofing/presentation/pdf_proof_workspace.dart';
import '../widgets/selection_outline.dart';
import '../widgets/workspace_photo_background.dart';
import '../widgets/xp_widgets.dart';
import '../widgets/pixel_text.dart';
import '../services/compare_service.dart';
import '../services/compare_settings_service.dart';
import '../features/references/references.dart';
import '../services/homography_dart.dart' show canonicalDim;
import '../services/opencv_service.dart';
import '../services/ai_compare_service.dart';
import '../services/barcode_service.dart';
import '../services/anchor_refinement_service.dart';
import '../services/calibration_settings_service.dart';
import '../services/lab_fingerprint_service.dart';
import '../services/ocr_service.dart';
import '../features/protocols/protocols.dart';
import '../features/protocols/infrastructure/protocol_bundle.dart';
import '../features/protocols/presentation/organization_protocol_details.dart';
import '../services/web_compare_worker_stub.dart'
    if (dart.library.html) '../services/web_compare_worker_web.dart'
    as web_worker;
import '../config/app_config.dart';
import '../widgets/crop_frame_screen.dart';

enum _ResultMapMode { deltaE, geometry, overlay, barcode, ocr }

enum _InspectionTool { point, loupe }

enum _WorkspaceView { reference, sample, comparison }

enum _ReferenceReplacementChoice { useNew, keepPrevious }

typedef _SampleLedgerEntry = ({
  int sampleNo,
  String key,
  CheckProtocol? protocol,
  List<ProductionInspectionHistoryItem> attempts,
});

class _JobSelectionDraft {
  final String jobNumber;
  final String? customerId;
  final String customerName;
  final String requestedCustomerName;

  const _JobSelectionDraft({
    required this.jobNumber,
    this.customerId,
    required this.customerName,
    required this.requestedCustomerName,
  });
}

/// Snapshot of the print-area photos and their aligned comparison images.
/// The source photos retain their original pixel density after cropping.
@visibleForTesting
class CompareImageInputs {
  final Uint8List sourceReference;
  final Uint8List sourceSample;
  final Uint8List reference;
  final Uint8List sample;

  CompareImageInputs({
    required this.sourceReference,
    required this.sourceSample,
    Uint8List? alignedReference,
    Uint8List? alignedSample,
  })  : reference = alignedReference ?? sourceReference,
        sample = alignedSample ?? sourceSample;

  Future<CheckProtocolStage> checkBarcodes({
    required bool enabled,
    required bool allowed,
    required bool compareValues,
    Future<CheckProtocolStage> Function(
      Uint8List reference,
      Uint8List sample, {
      required bool enabled,
      required bool allowed,
      required bool compareValues,
    })? check,
    void Function(bool isReference, List<BarcodeResult> codes)? onScan,
  }) =>
      check == null
          ? BarcodeService.check(sourceReference, sourceSample,
              enabled: enabled,
              allowed: allowed,
              compareValues: compareValues,
              onScan: onScan)
          : check(
              sourceReference,
              sourceSample,
              enabled: enabled,
              allowed: allowed,
              compareValues: compareValues,
            );

  Future<CheckProtocolStage> checkOcr({
    required EntitlementSnapshot entitlements,
    required bool enabled,
    Future<OcrResult> Function(Uint8List)? recognizeImage,
    void Function(bool isReference, OcrResult result)? onScan,
    void Function(TextDiff diff)? onCompared,
    void Function(String message)? onDiagnostic,
    void Function(bool isReference, int percent)? onProgress,
  }) =>
      OcrService.check(
        sourceReference,
        sourceSample,
        entitlements: entitlements,
        enabled: enabled,
        recognizeImage: recognizeImage,
        onScan: onScan,
        onCompared: onCompared,
        onDiagnostic: onDiagnostic,
        onProgress: onProgress,
      );
}

/// Converts original print-area pixels to normalized aligned-image coordinates.
@visibleForTesting
List<Offset> projectRecognitionCorners(
  List<Offset> corners, {
  required Size sourceSize,
  Size? alignedSize,
  List<double>? homography,
  double sourceScale = 1,
}) {
  if (corners.length < 3 || sourceSize.isEmpty) return [];
  final target = alignedSize ?? sourceSize;
  if (target.isEmpty || (homography != null && homography.length != 9)) {
    return [];
  }
  final output = <Offset>[];
  for (final corner in corners) {
    var p = corner;
    if (homography != null) {
      final x = p.dx * sourceScale, y = p.dy * sourceScale;
      final h = homography;
      final w = h[6] * x + h[7] * y + h[8];
      if (!w.isFinite || w.abs() < 1e-9) return [];
      p = Offset(
          (h[0] * x + h[1] * y + h[2]) / w, (h[3] * x + h[4] * y + h[5]) / w);
    }
    final normalized = Offset(p.dx / target.width, p.dy / target.height);
    if (!normalized.isFinite) return [];
    output.add(normalized);
  }
  return output;
}

typedef _RecognitionMark = ({List<Offset> corners, Color color, String label});

/// Compact, scrollable tool column over the lower-right of the image canvas.
@visibleForTesting
class ComparisonSideTools extends StatelessWidget {
  final Widget canvas;
  final List<Widget> Function(double rowHeight, bool compact) tools;

  const ComparisonSideTools({
    super.key,
    required this.canvas,
    required this.tools,
  });

  @override
  Widget build(BuildContext context) {
    // The canvas determines its own height on the reference/sample screens.
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = (constraints.maxWidth * .18)
            .clamp(min(72.0, constraints.maxWidth * .20), 220.0)
            .toDouble();
        return Stack(
          children: [
            canvas,
            Positioned(
              right: 5,
              bottom: 5,
              top: 5,
              width: width,
              child: LayoutBuilder(
                builder: (context, panelConstraints) {
                  final height =
                      (panelConstraints.maxHeight * .055).clamp(28.0, 35.0);
                  return Align(
                    alignment: Alignment.bottomRight,
                    child: Material(
                      key: const ValueKey('comparison-side-tools'),
                      color: const Color(0xD9263438),
                      borderRadius: BorderRadius.circular(8),
                      child: Padding(
                        padding: const EdgeInsets.all(3),
                        child: SingleChildScrollView(
                          primary: false,
                          child: Semantics(
                            label: 'Инструменты сравнения',
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (final tool in tools(height, width < 120))
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                        vertical: 1.5),
                                    child: tool,
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }
}

class CompareScreen extends StatefulWidget {
  final EntitlementSnapshot entitlements;
  final OrganizationAccess organizationAccess;
  final CustomerDirectoryService? customerDirectoryService;
  final PrintConditionService? printConditionService;
  final Future<XFile?> Function()? pdfPicker;
  final ProductionJobService? productionJobService;
  final ProtocolCloudRepository? protocolCloudRepository;
  final JobReferenceRepository? jobReferenceRepository;
  final StorageSettingsScope storageSettingsScope;
  final CheckUsageService? checkUsageService;
  final ProductionWorkflowService? productionWorkflowService;
  final ProductionWorkUnit? inspectionUnit;
  final VoidCallback? onCheckUsageChanged;
  final ProductionJobContext? initialJob;
  final VoidCallback? onBackToWorks;
  final ValueChanged<Future<bool> Function()?>? onExitGuardChanged;
  final String backTooltip;
  final bool canOpenChat;
  final bool showStoredHistory;
  final String historyOwnerId;
  final String executorName;
  final CheckProtocol? personalRetry;
  final Future<void> Function()? onOpenPersonalChecks;
  // App navigation lives in MainShell; the restricted role view uses this to
  // send customer representatives back to their job chat.
  final ValueChanged<int>? onNavigate;

  const CompareScreen({
    super.key,
    required this.entitlements,
    required this.organizationAccess,
    this.customerDirectoryService,
    this.printConditionService,
    this.pdfPicker,
    this.productionJobService,
    this.protocolCloudRepository,
    this.jobReferenceRepository,
    this.storageSettingsScope = const StorageSettingsScope.legacy(),
    this.checkUsageService,
    this.productionWorkflowService,
    this.inspectionUnit,
    this.onCheckUsageChanged,
    this.initialJob,
    this.onBackToWorks,
    this.onExitGuardChanged,
    this.backTooltip = 'Вернуться к работам',
    this.canOpenChat = true,
    this.showStoredHistory = true,
    this.executorName = '',
    this.personalRetry,
    this.onOpenPersonalChecks,
    this.historyOwnerId = 'guest',
    this.onNavigate,
  });

  @override
  State<CompareScreen> createState() => _CompareScreenState();
}

class _CompareScreenState extends State<CompareScreen> {
  static const Color _hudGreen = Color(0xFF70FF96);
  static const Color _hudGreenSecondary = Color(0xFF54EE80);
  static const Color _hudGreenLabel = Color(0xFF31D463);
  static const Color _hudWarning = Color(0xFFFF843D);
  static const Color _hudError = Color(0xFFFF4F55);

  Uint8List? _refImg;
  Uint8List? _cmpImg;
  final _picker = ImagePicker();
  bool _comparing = false;
  String? _compareStatus;
  final List<String> _compareSteps = [];
  final List<_TimedStep> _timedSteps = [];
  Stopwatch? _stageWatch;
  bool _aiLoading = false;
  CompareResult? _result;
  bool _productionDecisionBusy = false;
  String _inspectionDecision = 'pending';
  String _inspectionDecisionNote = '';
  DateTime? _inspectionDecisionAt;
  AiAnalysis? _aiResult;
  CheckProtocolStage _barcodeStage = BarcodeService.notChecked;
  CheckProtocolStage _ocrStage = OcrService.notChecked;
  List<BarcodeResult>? _referenceCodes, _sampleCodes;
  OcrResult? _referenceText, _sampleText;
  TextDiff? _textDiff;
  String? _ocrDiagnostic;
  Size? _recognitionAlignedSize;
  double _recognitionSampleScale = 1;
  List<double>? _recognitionHomography;
  Uint8List? _recognitionAlignedSample;

  LabFingerprint? _refLabFingerprint;
  LabFingerprint? _cmpLabFingerprint;
  double? _labFingerprintMatch;

  bool _allows(ProductCapability capability) =>
      widget.entitlements.allows(capability);

  List<CheckProtocol> get _scopedCheckHistory => CheckHistoryService.forScope(
        ownerUserId: widget.historyOwnerId,
        organizationId: widget.organizationAccess.organizationId,
      );

  void _showPlanRequired(String feature) {
    xpDlg(
      context,
      'Нет доступа',
      '$feature не входит в текущий план.',
    );
  }

  bool _isToday(DateTime value) {
    final now = DateTime.now();
    final local = value.toLocal();
    return local.year == now.year &&
        local.month == now.month &&
        local.day == now.day;
  }

  Future<bool> _hasDailyCheckQuota() async {
    final limit = widget.entitlements.limit(UsageLimit.checksPerDay);
    if (limit == null) return true;
    final usageService = widget.checkUsageService;
    if (usageService != null) {
      try {
        final usage = await usageService.load();
        if (!mounted) return false;
        if (!usage.limitReached) return true;
        _showDailyCheckLimit(usage);
        return false;
      } catch (_) {
        if (mounted) {
          await xpDlg(
            context,
            'Счётчик проверок недоступен',
            'Не удалось проверить общий дневной лимит на сервере. Повторите после восстановления соединения.',
          );
        }
        return false;
      }
    }
    final used = _scopedCheckHistory.where((p) => _isToday(p.createdAt)).length;
    if (used < limit) return true;
    xpDlg(
      context,
      'Дневной лимит',
      'Использовано $used из $limit проверок. Новая проверка будет доступна после обновления лимита.',
    );
    return false;
  }

  void _showDailyCheckLimit(CheckUsageSnapshot usage) {
    xpDlg(
      context,
      'Дневной лимит',
      'Использовано ${usage.used} из ${usage.limit} проверок. Новая проверка будет доступна после смены серверного дня (UTC).',
    );
  }

  Uint8List? _refAligned;
  Uint8List? _cmpAligned;
  final _workspaceScrollCtrl = ScrollController();

  final _refAlignCtrl = TransformationController();
  final _cmpAlignCtrl = TransformationController();
  List<Offset>? _refAnchorPts;
  List<Offset>? _cmpAnchorPts;
  Size? _refImgSize;
  Size? _cmpImgSize;
  int _calStep = 0;
  List<Offset> _tempRefPts = [];
  List<Offset> _tempCmpPts = [];
  bool _anchorRefining = false;
  static const int _minAnchorPts = 4;
  static const int _maxAnchorPts = 8;

  bool _stacking = false;
  bool _imageBusy = false;
  bool _refCropApplied = false;
  bool _cmpCropApplied = false;
  String _imageBusyLabel = 'Обработка изображения...';
  double _diffSlider = 0.5;
  _ResultMapMode _resultMapMode = _ResultMapMode.deltaE;
  bool _exactDeltaEReady = false;
  bool _exactDeltaEComputing = false;
  bool _exactDeltaERequested = false;
  _InspectionTool? _inspectionTool;
  final _resultCmpCtrl = TransformationController();
  _WorkspaceView _workspaceView = _WorkspaceView.reference;
  _PointProbe? _pointProbe;
  bool _pointProbeBusy = false;
  _AreaLoupe? _areaLoupe;
  Offset? _loupeDragStart;
  Rect? _loupeDraftRect;
  Size? _loupeImageSize;

  String? _savedRefLabel;
  String? _activeReferenceId;
  List<SavedReferenceProfile> _savedReferences = [];
  bool _referenceRestorePending = false;
  SavedReferenceProfile? _referenceReplacementBackup;
  String _jobNumber = '';
  String? _cloudJobId;
  List<OrganizationCustomer> _organizationCustomers = const [];
  String? _selectedCustomerId;
  String _selectedCustomerName = '';
  String _requestedCustomerName = '';
  bool _customerConfirmed = false;
  bool _customerDirectoryAvailable = true;
  Future<void>? _customerDirectoryLoadFuture;
  int _sampleNo = 1;
  String? _activeProtocolId;
  DateTime? _activeProtocolCreatedAt;
  String? _activeProtocolSampleImageId;
  int? _activeProtocolSampleNo;
  CheckProtocol? _currentProtocol;
  Future<void> _protocolWriteQueue = Future<void>.value();
  Future<void> _cloudProtocolSyncQueue = Future<void>.value();
  List<CheckProtocol> _personalCloudProtocols = [];
  List<CheckProtocol> _personalPendingProtocols = [];
  final Map<String, String> _cloudSaveState = {};
  _SampleLedgerEntry? _repeatSample;
  bool get _isRepeatingSample => _repeatSample != null;
  String? _expandedSampleKey;
  bool _expandedSampleShowsAi = false;
  Map<(String, String), CheckProtocol> _serverSampleProtocols = const {};
  int _inspectionHistoryRequest = 0;
  final _sampleLedgerHorizontalScroll = ScrollController();
  Map<String, ProductionInspectionHistoryItem> _inspectionHistoryByProtocol =
      const {};
  List<ProductionInspectionHistoryItem> _serverInspectionHistory = const [];
  int _serverSampleCount = 0;

  static const int _uiImageCacheWidth = 1600;

  Widget _uiImage(
    Uint8List bytes, {
    BoxFit fit = BoxFit.contain,
    double? width,
    double? height,
  }) {
    return Image.memory(
      bytes,
      fit: fit,
      width: width,
      height: height,
      cacheWidth: _uiImageCacheWidth,
      filterQuality: FilterQuality.medium,
      gaplessPlayback: true,
    );
  }

  Future<Size> _readImageSize(Uint8List bytes) async {
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final image = frame.image;
      final size = Size(image.width.toDouble(), image.height.toDouble());
      image.dispose();
      return size;
    } catch (_) {
      final decoded = await compute(_decodeSize, bytes);
      return Size(decoded.width.toDouble(), decoded.height.toDouble());
    }
  }

  // ── Калибровка / Layout Profile ──────────────────
  LayoutProfile? _layoutProfile;
  bool _calibrating = false;
  CalibrationPointSettings _calibrationSettings =
      CalibrationPointSettings.defaults;
  ColorMeasurementSettings _measurementSettings =
      ColorMeasurementSettings.defaults;
  CameraCaptureSettings _cameraCaptureSettings = CameraCaptureSettings.defaults;
  CameraCalibrationProfile? _cameraCalibrationProfile;
  CameraCalibrationProfile? _comparisonCameraProfile;
  PrintCondition? _selectedPrintCondition;
  Uint8List? _pdfReference;
  String? _pdfName;
  bool _pdfPicking = false;
  bool _pdfProofActive = false;
  bool _pdfProofEnabled = false;
  int _pdfScopeRevision = 0;

  String? get _printProfileScope =>
      widget.organizationAccess.organizationId ??
      (widget.entitlements.plan == PlanTier.pro &&
              widget.historyOwnerId.isNotEmpty &&
              widget.historyOwnerId != 'guest'
          ? widget.historyOwnerId
          : null);

  bool get _canOpenPdfProof =>
      !_comparing &&
      !_aiLoading &&
      !_exactDeltaEComputing &&
      !_imageBusy &&
      !_calibrating &&
      !_stacking &&
      !_productionDecisionBusy &&
      _calStep == 0 &&
      !_referenceRestorePending;

  Future<void> _selectPrintProfile() async {
    final service = widget.printConditionService;
    final scope = _printProfileScope;
    if (service == null || scope == null) {
      await xpDlg(context, 'Профиль условий печати',
          'Профили недоступны в текущей области доступа.');
      return;
    }
    final scopeRevision = _pdfScopeRevision;
    final profiles = service.listConditions(scope);
    final selected = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Профиль условий печати'),
        content: SizedBox(
          width: 400,
          child: FutureBuilder<List<PrintCondition>>(
            future: profiles,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snapshot.hasError) {
                return const Text('Не удалось загрузить профили.');
              }
              return SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ListTile(
                      key: const ValueKey('print-profile-none'),
                      title: const Text('Не выбран'),
                      trailing: _selectedPrintCondition == null
                          ? const Icon(Icons.check)
                          : null,
                      onTap: () => Navigator.pop(context, ''),
                    ),
                    for (final p in snapshot.data ?? const <PrintCondition>[])
                      if (p.status != PrintConditionStatus.archived)
                        ListTile(
                          key: ValueKey('print-profile-${p.id}'),
                          title: Text(p.displayName),
                          subtitle:
                              Text('${p.materialName} · ${p.status.label}'),
                          trailing: _selectedPrintCondition?.id == p.id
                              ? const Icon(Icons.check)
                              : null,
                          onTap: () => Navigator.pop(context, p.id),
                        ),
                  ],
                ),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Закрыть'),
          ),
        ],
      ),
    );
    if (!mounted || selected == null || scopeRevision != _pdfScopeRevision) {
      return;
    }
    if (selected.isEmpty) {
      setState(() => _selectedPrintCondition = null);
      return;
    }
    final available = await profiles;
    if (!mounted || scopeRevision != _pdfScopeRevision) return;
    setState(() => _selectedPrintCondition =
        available.firstWhere((p) => p.id == selected));
  }

  Future<void> _pickPdfReference() async {
    if (!_pdfProofEnabled ||
        !_canOpenPdfProof ||
        _pdfPicking ||
        _pdfProofActive) {
      return;
    }
    final scopeRevision = _pdfScopeRevision;
    setState(() => _pdfPicking = true);
    try {
      final file = await (widget.pdfPicker?.call() ??
          FilePicker.pickFile(
              type: FileType.custom,
              allowedExtensions: const ['pdf']).then((file) => file?.xFile));
      if (file == null || !mounted || scopeRevision != _pdfScopeRevision) {
        return;
      }
      final bytes = await file.readAsBytes();
      if (!mounted || scopeRevision != _pdfScopeRevision) return;
      // Do not hand arbitrary HTML or images to the browser PDF viewer.
      if (bytes.length < 5 || String.fromCharCodes(bytes.take(5)) != '%PDF-') {
        await xpDlg(
            context, 'PDF не прочитан', 'Выберите корректный PDF-файл.');
        return;
      }
      if (!_pdfProofEnabled || !_canOpenPdfProof) return;
      setState(() {
        _pdfReference = bytes;
        _pdfName = file.name;
      });
      if (mounted) {
        await xpDlg(context, 'PDF-эталон загружен',
            '${file.name} · Откройте «Цветопроба PDF» в меню образца.');
      }
    } catch (_) {
      if (mounted && scopeRevision == _pdfScopeRevision) {
        await xpDlg(context, 'PDF не прочитан', 'Не удалось открыть файл.');
      }
    } finally {
      if (mounted && scopeRevision == _pdfScopeRevision) {
        setState(() => _pdfPicking = false);
      }
    }
  }

  Future<void> _openPdfProof() async {
    if (!_pdfProofEnabled ||
        !_canOpenPdfProof ||
        _pdfPicking ||
        _pdfProofActive) {
      return;
    }
    if (_pdfReference == null) {
      await xpDlg(context, 'PDF-эталон не загружен',
          'Сначала загрузите PDF-эталон через меню «⋯» эталона.');
    } else {
      setState(() => _pdfProofActive = true);
    }
  }

  Widget _profileHudSelector(
    String label,
    String? name,
    Key key,
    VoidCallback onTap,
  ) {
    final value = name ?? 'Не выбран';
    return Padding(
      padding: const EdgeInsets.only(top: 5),
      child: Tooltip(
        message: '$label: $value',
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: key,
            onTap: _canOpenPdfProof && !_pdfPicking ? onTap : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  PixelText(text: label, color: _hudGreenLabel, pixelSize: 1.2),
                  const SizedBox(height: 3),
                  Text(
                    value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11,
                      height: 1.1,
                      color: _hudGreenSecondary,
                      fontWeight: FontWeight.w600,
                      shadows: [Shadow(color: Colors.black, blurRadius: 3)],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _onPdfProofSetting() {
    final enabled = CompareSettingsService.notifier.value.pdfProofEnabled;
    if (!mounted || enabled == _pdfProofEnabled) return;
    setState(() {
      _pdfProofEnabled = enabled;
      if (!enabled) _pdfProofActive = false;
    });
  }

  @override
  void initState() {
    super.initState();
    widget.onExitGuardChanged?.call(_confirmLeaveDraft);
    _applyInitialJob(widget.initialJob);
    _referenceRestorePending = widget.initialJob != null;
    _initializePersonalReferences();
    _loadCalibrationSettings();
    _loadColorMeasurementSettings();
    _loadCameraCaptureSettings();
    _loadCameraCalibrationProfile();
    CompareSettingsService.notifier.addListener(_onPdfProofSetting);
    CompareSettingsService.load();
    _loadCustomerDirectory();
    _loadInspectionHistory();
    CalibrationSettingsService.notifier.addListener(_onCalibrationSettings);
    CameraCalibrationProfileService.activeProfileNotifier.addListener(
      _onCameraCalibrationProfile,
    );
    HardwareKeyboard.instance.addHandler(_handleCtrlKey);
  }

  Future<void> _initializePersonalReferences() async {
    await _loadSavedReference();
    await _loadPersonalCloudProtocols();
    if (mounted) {
      _resendOrganizationPending();
      _resendExplicitArchives();
    }
    final retry = widget.personalRetry;
    if (mounted &&
        retry != null &&
        retry.ownerUserId == widget.historyOwnerId &&
        retry.organizationId.isEmpty) {
      await _prepareSampleRetry((
        sampleNo: retry.sampleNo,
        key: 'local-${retry.id}',
        protocol: retry,
        attempts: const []
      ));
    }
  }

  Future<void> _loadPersonalCloudProtocols() async {
    if (widget.organizationAccess.organizationId == null) {
      final local =
          CheckHistoryService.forScope(ownerUserId: widget.historyOwnerId);
      final pending = <CheckProtocol>[];
      for (final p
          in local.where((p) => p.localSummary && p.cloudLocation.isEmpty)) {
        try {
          pending.add(await PersonalProtocolCache.hydrate(p));
        } catch (_) {/* Keep the index even if local storage is unavailable. */}
      }
      if (mounted) setState(() => _personalPendingProtocols = pending);
    }
    final repository = widget.protocolCloudRepository;
    if (widget.organizationAccess.organizationId != null ||
        repository is! PersonalProtocolArchive) {
      return;
    }
    try {
      final records = await repository!.listAccessibleProtocols(limit: 1000000);
      if (!mounted) return;
      setState(() {
        _personalCloudProtocols = records
            .where((r) =>
                r.protocol.ownerUserId == widget.historyOwnerId &&
                r.protocol.organizationId.isEmpty)
            .map((r) => r.protocol)
            .toList();
        final current = _currentProtocol;
        final remote = _personalCloudProtocols
            .where((p) => p.id == current?.id)
            .firstOrNull;
        if (current != null && remote != null) {
          _currentProtocol = CheckProtocol.fromJson(
              {...current.toJson(), 'archived': remote.archived});
        }
        if (_activeProtocolId == null &&
            _repeatSample == null &&
            _result == null) {
          _sampleNo = _nextSampleNumberFor(minValue: _sampleNo);
        }
      });
    } catch (e) {
      debugPrint('Personal archive unavailable: $e');
    }
  }

  @override
  void didUpdateWidget(covariant CompareScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.historyOwnerId != widget.historyOwnerId ||
        oldWidget.organizationAccess.organizationId !=
            widget.organizationAccess.organizationId ||
        oldWidget.entitlements.plan != widget.entitlements.plan ||
        oldWidget.organizationAccess.role != widget.organizationAccess.role ||
        !setEquals(oldWidget.organizationAccess.functions,
            widget.organizationAccess.functions) ||
        oldWidget.initialJob?.jobId != widget.initialJob?.jobId) {
      _pdfScopeRevision++;
      _selectedPrintCondition = null;
      _pdfReference = null;
      _pdfName = null;
      _pdfProofActive = false;
      _pdfPicking = false;
    }

    if (oldWidget.protocolCloudRepository != widget.protocolCloudRepository) {
      _loadPersonalCloudProtocols();
      _resendOrganizationPending();
      _resendExplicitArchives();
    }
    if (oldWidget.organizationAccess.organizationId !=
        widget.organizationAccess.organizationId) {
      _loadCustomerDirectory();
      _loadInspectionHistory();
    }
    if (oldWidget.initialJob?.jobId != widget.initialJob?.jobId) {
      setState(() {
        _applyInitialJob(widget.initialJob);
        _repeatSample = null;
        _referenceRestorePending = widget.initialJob != null;
        _workspaceView = _WorkspaceView.reference;
        _refImg = null;
        _refImgSize = null;
        _refCropApplied = false;
        _savedRefLabel = null;
        _activeReferenceId = null;
        _referenceReplacementBackup = null;
        _layoutProfile = null;
        _refAnchorPts = null;
        _cmpImg = null;
        _cmpImgSize = null;
        _cmpCropApplied = false;
        _cmpAnchorPts = null;
        _clearComputedResultState();
      });
      _loadSavedReference();
      _loadInspectionHistory();
    }
    if (oldWidget.inspectionUnit?.id != widget.inspectionUnit?.id) {
      _loadInspectionHistory();
    }
  }

  void _applyInitialJob(ProductionJobContext? job) {
    if (job == null) return;
    _jobNumber = job.jobNumber;
    _cloudJobId = job.jobId;
    _selectedCustomerId = job.customerId;
    _selectedCustomerName = job.customerConfirmed ? job.customerName : '';
    _requestedCustomerName = job.customerConfirmed ? '' : job.customerName;
    _customerConfirmed = job.customerConfirmed;
  }

  CustomerDirectoryService get _customerDirectoryService =>
      widget.customerDirectoryService ??
      SupabaseCustomerDirectoryService(Supabase.instance.client);

  ProductionJobService get _productionJobService =>
      widget.productionJobService ??
      SupabaseProductionJobService(Supabase.instance.client);

  Future<void> _loadInspectionHistory() async {
    final organizationId = widget.organizationAccess.organizationId;
    final workflow = widget.productionWorkflowService;
    final request = ++_inspectionHistoryRequest;
    if (organizationId == null || workflow == null) return;
    final jobId = _currentJobId;
    final jobNumber = _currentJobNumber;
    try {
      final history = await workflow.listInspectionHistory(
        organizationId: organizationId,
        search: jobNumber,
        limit: 100,
      );
      if (!mounted || request != _inspectionHistoryRequest) return;
      final jobHistory = history
          .where(
            (item) =>
                item.jobId == jobId ||
                (jobNumber.isNotEmpty && item.jobNumber == jobNumber),
          )
          .toList(growable: false);
      final sampleKeys = {
        for (final item in jobHistory)
          '${item.batchNumber}:${item.unitNumber}:${item.inspectionNumber}',
      };
      final serverProtocols = await _loadServerSampleProtocols(
        organizationId,
        jobHistory,
      );
      if (!mounted ||
          request != _inspectionHistoryRequest ||
          jobId != _currentJobId ||
          jobNumber != _currentJobNumber) {
        return;
      }
      setState(() {
        _serverSampleProtocols = serverProtocols;
        _serverInspectionHistory = jobHistory;
        _inspectionHistoryByProtocol = {
          for (final item in jobHistory)
            if (item.protocolId.isNotEmpty) item.protocolId: item,
        };
        _serverSampleCount = jobHistory.fold(
          sampleKeys.length,
          (count, attempt) => max(count, attempt.sampleNumber ?? 0),
        );
        if (_activeProtocolId == null &&
            _result == null &&
            _repeatSample == null) {
          _sampleNo = _nextSampleNumberFor(minValue: _sampleNo);
        }
      });
    } catch (_) {
      // Local protocols remain usable when the server history is unavailable.
    }
  }

  Future<Map<(String, String), CheckProtocol>> _loadServerSampleProtocols(
    String organizationId,
    List<ProductionInspectionHistoryItem> history,
  ) async {
    final repository = widget.protocolCloudRepository;
    if (repository is! OrganizationProtocolLookup) return const {};
    final protocolIds = {
      for (final item in history)
        if (item.protocolId.isNotEmpty) item.protocolId,
    };
    if (protocolIds.isEmpty) return const {};
    try {
      return await (repository as OrganizationProtocolLookup)
          .loadOrganizationProtocols(
        organizationId: organizationId,
        protocolIds: protocolIds,
      );
    } catch (_) {
      // Server history still has the sample, score and decision.
      return const {};
    }
  }

  Future<void> _loadCustomerDirectory() {
    final organizationId = widget.organizationAccess.organizationId;
    if (organizationId == null) return Future.value();
    final activeLoad = _customerDirectoryLoadFuture;
    if (activeLoad != null) return activeLoad;

    final load = _loadCustomerDirectoryOnce(organizationId);
    _customerDirectoryLoadFuture = load;
    return load.whenComplete(() {
      if (identical(_customerDirectoryLoadFuture, load)) {
        _customerDirectoryLoadFuture = null;
      }
    });
  }

  Future<void> _loadCustomerDirectoryOnce(String organizationId) async {
    try {
      final customers =
          await _customerDirectoryService.listCustomers(organizationId);
      if (!mounted) return;
      setState(() {
        _organizationCustomers = customers;
        _customerDirectoryAvailable = true;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _customerDirectoryAvailable = false);
    }
  }

  Future<void> _loadCalibrationSettings() async {
    final settings = await CalibrationSettingsService.load();
    if (mounted) setState(() => _calibrationSettings = settings);
  }

  Future<void> _loadColorMeasurementSettings() async {
    final settings = await ColorMeasurementSettingsService.load();
    if (mounted) setState(() => _measurementSettings = settings);
  }

  Future<void> _loadCameraCaptureSettings() async {
    final settings = await CameraCaptureSettingsService.load();
    if (mounted) setState(() => _cameraCaptureSettings = settings);
  }

  Future<void> _loadCameraCalibrationProfile() async {
    final profile = await CameraCalibrationProfileService.loadActive();
    if (mounted) setState(() => _cameraCalibrationProfile = profile);
  }

  void _onCameraCalibrationProfile() {
    if (!mounted) return;
    setState(() {
      _cameraCalibrationProfile =
          CameraCalibrationProfileService.activeProfileNotifier.value;
    });
  }

  void _onCalibrationSettings() {
    if (!mounted) return;
    setState(() {
      _calibrationSettings = CalibrationSettingsService.notifier.value;
    });
  }

  late final _references = ReferenceStorage(
      ownerUserId: widget.historyOwnerId,
      organizationId: widget.organizationAccess.organizationId);

  late final _layoutStorage = LayoutProfileStorage(
      ownerUserId: widget.historyOwnerId,
      organizationId: widget.organizationAccess.organizationId);

  Future<void> _loadSavedReference() async {
    var refs = await _references.loadProfiles();
    SavedReferenceProfile? active;
    final organizationId = widget.organizationAccess.organizationId;
    final jobId = _cloudJobId;
    if (organizationId != null && jobId != null && jobId.isNotEmpty) {
      final repository = widget.jobReferenceRepository;
      var loadedFromCloud = false;
      final hasPendingReference = await _references.isJobUploadPending(jobId);
      if (hasPendingReference) active = await _references.loadForJob(jobId);
      if (repository != null && active == null) {
        try {
          final cloudReference = await repository.loadActive(
            organizationId: organizationId,
            jobId: jobId,
          );
          if (cloudReference != null) {
            loadedFromCloud = true;
            active = cloudReference;
            try {
              active = await _references.saveProfile(
                id: cloudReference.id,
                bytes: cloudReference.bytes,
                label: cloudReference.label,
                layoutProfile: cloudReference.layoutProfile,
              );
              await _references.bindToJob(
                jobId: jobId,
                referenceId: active.id,
              );
              refs = await _references.loadProfiles();
            } catch (error, stackTrace) {
              debugPrint(
                'Job reference local cache failed: $error\n$stackTrace',
              );
              refs = [
                cloudReference,
                ...refs.where((item) => item.id != cloudReference.id),
              ];
            }
          }
        } catch (_) {
          // The device cache keeps an assigned reference usable offline.
        }
      }
      active ??= await _references.loadForJob(jobId);
      active ??= _referenceFromExistingJobHistory(refs, jobId);
      if (active != null) {
        try {
          await _references.bindToJob(
            jobId: jobId,
            referenceId: active.id,
          );
        } catch (error, stackTrace) {
          debugPrint('Job reference binding cache failed: $error\n$stackTrace');
        }
        if (!loadedFromCloud && repository != null) {
          try {
            await repository.saveActive(
              organizationId: organizationId,
              jobId: jobId,
              reference: active,
            );
            if (repository is OrganizationJobReferenceUpload) {
              await _references.bindToJob(
                  jobId: jobId, referenceId: active.id, pendingUpload: false);
            }
          } catch (_) {
            // Local recovery remains valid while cloud synchronization waits.
          }
        }
      }
    }
    // A new personal check starts empty. Saved references remain available
    // through the reference menu; only an assigned organization job restores one.
    if (!mounted) return;
    setState(() {
      _savedReferences = refs;
      _referenceRestorePending = false;
    });
    if (active != null) {
      await _activateSavedReference(
        active,
        showMessage: false,
        openSample: organizationId != null && jobId != null,
      );
    }
  }

  SavedReferenceProfile? _referenceFromExistingJobHistory(
    List<SavedReferenceProfile> references,
    String jobId,
  ) {
    final jobNumber = _currentJobNumber;
    for (final protocol in _scopedCheckHistory) {
      final sameJob = protocol.jobId == jobId ||
          (jobNumber.isNotEmpty && protocol.jobNumber == jobNumber);
      if (!sameJob) continue;
      for (final reference in references) {
        if (protocol.referenceId.isNotEmpty &&
            reference.id == protocol.referenceId) {
          return reference;
        }
      }
    }
    return null;
  }

  Future<void> _assignReferenceToCurrentJob(
    SavedReferenceProfile reference,
  ) async {
    final organizationId = widget.organizationAccess.organizationId;
    final jobId = _cloudJobId;
    if (organizationId == null || jobId == null || jobId.isEmpty) return;
    final repository = widget.jobReferenceRepository;
    if (repository is OrganizationJobReferenceUpload) {
      await _references.bindToJob(
          jobId: jobId, referenceId: reference.id, pendingUpload: true);
      try {
        await repository!.saveActive(
            organizationId: organizationId, jobId: jobId, reference: reference);
        await _references.bindToJob(
            jobId: jobId, referenceId: reference.id, pendingUpload: false);
      } catch (_) {
        // The locally assigned reference remains usable and awaits the server.
      }
      return;
    }
    if (repository != null) {
      await repository.saveActive(
        organizationId: organizationId,
        jobId: jobId,
        reference: reference,
      );
      try {
        await _references.bindToJob(
          jobId: jobId,
          referenceId: reference.id,
        );
      } catch (error, stackTrace) {
        debugPrint('Job reference binding cache failed: $error\n$stackTrace');
      }
      return;
    }
    await _references.bindToJob(
      jobId: jobId,
      referenceId: reference.id,
    );
  }

  Future<void> _activateSavedReference(
    SavedReferenceProfile item, {
    bool showMessage = true,
    bool openSample = false,
    bool resetSample = false,
  }) async {
    try {
      if (!_isRepeatingSample) await _references.setActive(item.id);
    } catch (error, stackTrace) {
      debugPrint('Reference active cache failed: $error\n$stackTrace');
    }
    if (!mounted) return;
    final profile = item.layoutProfile;
    final storedSize = profile != null &&
            profile.refImageWidth > 0 &&
            profile.refImageHeight > 0
        ? Size(
            profile.refImageWidth.toDouble(),
            profile.refImageHeight.toDouble(),
          )
        : Size.zero;
    final storedAnchors = storedSize.isEmpty
        ? null
        : profile?.refAnchors
            .map(
              (a) => Offset(
                a.x * storedSize.width,
                a.y * storedSize.height,
              ),
            )
            .toList();
    setState(() {
      _workspaceView =
          openSample ? _WorkspaceView.sample : _WorkspaceView.reference;
      _refImg = item.bytes;
      _refCropApplied = true;
      _refImgSize = storedSize.isEmpty ? null : storedSize;
      _savedRefLabel = item.label;
      _activeReferenceId = item.id;
      _layoutProfile = profile;
      _refAnchorPts = storedAnchors;
      _cmpAligned = null;
      _recognitionAlignedSample = null;
      _refAligned = null;
      _cmpAnchorPts = null;
      if (resetSample) {
        _cmpImg = null;
        _cmpCropApplied = false;
        _cmpImgSize = null;
      }
      _calStep = 0;
      _tempRefPts = [];
      _tempCmpPts = [];
      _clearComputedResultState();
      _referenceReplacementBackup = null;
      _sampleNo = _repeatSample?.sampleNo ?? _nextSampleNumberFor();
    });
    if (showMessage) {
      xpDlg(
        context,
        'Эталон выбран',
        profile == null
            ? '${item.label}\nТочки ещё не сохранены.'
            : '${item.label}\nТочек: ${profile.refAnchors.length}',
      );
    }
    final size = await _readImageSize(item.bytes);
    if (!mounted || _activeReferenceId != item.id) return;
    final anchors = profile?.refAnchors
        .map((a) => Offset(a.x * size.width, a.y * size.height))
        .toList();
    setState(() {
      _refImgSize = size;
      _refAnchorPts = anchors;
    });
  }

  // ── Калибровка: пошаговая расстановка точек прямо на панелях ───────────
  Future<void> _startCalibration() async {
    if (_refImg == null || _cmpImg == null) return;
    if (widget.inspectionUnit != null && _result != null) return;
    Size? refSize = _refImgSize;
    Size? cmpSize = _cmpImgSize;
    refSize ??= await _readImageSize(_refImg!);
    cmpSize ??= await _readImageSize(_cmpImg!);
    final storedRefPtsRaw = _layoutProfile?.refAnchors
        .map((a) => Offset(a.x * refSize!.width, a.y * refSize.height))
        .toList();
    final storedRefPts = storedRefPtsRaw?.take(_maxAnchorPts).toList();
    if (!mounted) return;
    final cropTimedSteps =
        _timedSteps.where((step) => step.label.startsWith('Обрезка ')).toList();
    setState(() {
      _calStep =
          storedRefPts == null || storedRefPts.length < _minAnchorPts ? 1 : 2;
      _workspaceView =
          _calStep == 1 ? _WorkspaceView.reference : _WorkspaceView.sample;
      _tempRefPts = storedRefPts ?? [];
      _tempCmpPts = [];
      _refImgSize = refSize;
      _cmpImgSize = cmpSize;
      _cmpAligned = null;
      _recognitionAlignedSample = null;
      _cmpAnchorPts = null;
      _result = null;
      _exactDeltaEReady = false;
      _exactDeltaEComputing = false;
      _exactDeltaERequested = false;
      _activeProtocolId = null;
      _activeProtocolCreatedAt = null;
      _activeProtocolSampleImageId = null;
      _activeProtocolSampleNo = null;
      _currentProtocol = null;
      _inspectionDecision = 'pending';
      _inspectionDecisionNote = '';
      _inspectionDecisionAt = null;
      _pointProbe = null;
      _areaLoupe = null;
      _loupeDraftRect = null;
      _loupeDragStart = null;
      _compareStatus = null;
      _compareSteps.clear();
      _timedSteps
        ..clear()
        ..addAll(cropTimedSteps);
      _stageWatch = null;
      _refAlignCtrl.value = Matrix4.identity();
      _cmpAlignCtrl.value = Matrix4.identity();
      if (storedRefPts != null) _refAnchorPts = storedRefPts;
    });
  }

  void _cancelCalibration() {
    setState(() {
      _calStep = 0;
      _tempRefPts = [];
      _tempCmpPts = [];
      _stageWatch = null;
    });
  }

  Future<void> _addPanelPoint(Offset imgCoord) async {
    if (_anchorRefining) return;
    final step = _calStep;
    if (step == 1 && _tempRefPts.length >= _maxAnchorPts) return;
    if (step == 2 && _tempCmpPts.length >= _maxAnchorPts) return;
    final bytes = step == 1
        ? _refImg
        : step == 2
            ? _cmpImg
            : null;
    if (bytes == null) return;

    final imageSize = step == 1 ? _refImgSize : _cmpImgSize;
    final resolvedSize = imageSize ?? await _readImageSize(bytes);
    if (!mounted || _calStep != step) return;
    final usesPrecisionLoupe = _calibrationSettings.loupeEnabled;
    final precise = usesPrecisionLoupe
        ? await _showAnchorLoupe(
            bytes: bytes,
            imageSize: resolvedSize,
            roughPoint: imgCoord,
            pointIndex:
                step == 1 ? _tempRefPts.length + 1 : _tempCmpPts.length + 1,
            title: step == 1 ? 'Точка на эталоне' : 'Точка на образце',
            defaultZoom: _calibrationSettings.loupeZoom,
          )
        : imgCoord;
    if (precise == null || !mounted || _calStep != step) return;

    // В лупе оператор уже выбрал точную точку. Повторный магнит
    // раньше снова декодировал весь файл ради окна 24×24 px.
    // Магнит остаётся для быстрого режима без лупы.
    var refined = precise;
    final shouldRefine =
        !usesPrecisionLoupe && _calibrationSettings.magnetMaxShiftPx > 0.1;
    if (shouldRefine) {
      setState(() => _anchorRefining = true);
      refined = await AnchorRefinementService.refine(
        bytes,
        precise,
        maxShift: _calibrationSettings.magnetMaxShiftPx,
      );
      if (!mounted) return;
    }
    setState(() {
      _anchorRefining = false;
      if (_calStep != step) return;
      if (step == 1 && _tempRefPts.length < _maxAnchorPts) {
        _tempRefPts = [..._tempRefPts, refined];
      } else if (step == 2 && _tempCmpPts.length < _maxAnchorPts) {
        _tempCmpPts = [..._tempCmpPts, refined];
      }
    });
  }

  Future<Offset?> _showAnchorLoupe({
    required Uint8List bytes,
    required Size imageSize,
    required Offset roughPoint,
    required int pointIndex,
    required String title,
    required double defaultZoom,
  }) {
    return showDialog<Offset>(
      context: context,
      barrierDismissible: true,
      builder: (_) => _AnchorLoupeDialog(
        bytes: bytes,
        imageSize: imageSize,
        roughPoint: roughPoint,
        pointIndex: pointIndex,
        title: title,
        defaultZoom: defaultZoom,
      ),
    );
  }

  Future<void> _showReferencePointHelper(int pointIndex) async {
    final bytes = _refImg;
    final imageSize = _refImgSize;
    if (bytes == null || imageSize == null || _tempRefPts.isEmpty) return;
    final activeIndex = pointIndex.clamp(1, _tempRefPts.length);
    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (_) => ReferencePointHelperDialog(
        bytes: bytes,
        imageSize: imageSize,
        points: List<Offset>.from(_tempRefPts),
        activeIndex: activeIndex,
      ),
    );
  }

  void _undoLastPoint() {
    setState(() {
      if (_calStep == 1 && _tempRefPts.isNotEmpty) {
        _tempRefPts = _tempRefPts.sublist(0, _tempRefPts.length - 1);
      } else if (_calStep == 2 && _tempCmpPts.isNotEmpty) {
        _tempCmpPts = _tempCmpPts.sublist(0, _tempCmpPts.length - 1);
      }
    });
  }

  // Шаг 1 → сохраняем эталон с точками → 2 (переключаем на образец)
  Future<void> _advanceToStep2() async {
    if (_tempRefPts.length < _minAnchorPts) return;
    final saved = await _saveReferenceAnchorsFromPoints(_tempRefPts);
    if (!saved || !mounted) return;
    final cropTimedSteps =
        _timedSteps.where((step) => step.label.startsWith('Обрезка ')).toList();
    setState(() {
      _calStep = 2;
      _workspaceView = _WorkspaceView.sample;
      _tempCmpPts = [];
      _cmpAligned = null;
      _recognitionAlignedSample = null;
      _cmpAnchorPts = null;
      _result = null;
      _pointProbe = null;
      _areaLoupe = null;
      _loupeDraftRect = null;
      _loupeDragStart = null;
      _compareStatus = null;
      _compareSteps.clear();
      _timedSteps
        ..clear()
        ..addAll(cropTimedSteps);
      _stageWatch = null;
    });
  }

  Future<bool> _saveReferenceAnchorsFromPoints(List<Offset> refPts) async {
    if (_refImg == null || refPts.length < _minAnchorPts) return false;
    final refSize = _refImgSize ?? await _readImageSize(_refImg!);
    if (!mounted) return false;
    final name = _savedRefLabel ?? await _promptProfileName();
    if (name == null || !mounted) return false;
    final refW = refSize.width;
    final refH = refSize.height;
    final refAnchors = refPts
        .asMap()
        .entries
        .map(
          (e) => AnchorPoint(
            id: _anchorId(e.key, refPts.length),
            x: e.value.dx / refW,
            y: e.value.dy / refH,
            type: 'corner',
            confidence: 1.0,
          ),
        )
        .toList();
    final profile = LayoutProfile(
      id: _activeReferenceId ??
          _layoutProfile?.id ??
          DateTime.now().millisecondsSinceEpoch.toString(),
      name: name,
      refAnchors: refAnchors,
      homography: const [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0],
      cropRegion: CropRegion.defaultCrop,
      widthMm: AppConfig.printWidthMm,
      heightMm: AppConfig.printHeightMm,
      refImageWidth: refSize.width.round(),
      refImageHeight: refSize.height.round(),
      alignment: null,
      createdAt: _layoutProfile?.createdAt ?? DateTime.now(),
    );
    if (!_isRepeatingSample) await _layoutStorage.save(profile);
    if (!mounted) return false;
    setState(() {
      _layoutProfile = profile;
      _savedRefLabel = name;
      _activeReferenceId = profile.id;
      _refAnchorPts = List<Offset>.from(refPts);
      _refImgSize = refSize;
    });
    // The cropped reference is saved before calibration. Once the operator
    // confirms its points, enrich that same reference instead of leaving the
    // library entry permanently marked as having no saved points.
    if (_isRepeatingSample) return true;
    return _saveCurrentReference();
  }

  // Шаг 2 → расчёт
  Future<void> _runAlignmentFromPoints({bool runCompareAfter = false}) async {
    if (_tempCmpPts.length != _tempRefPts.length) return;
    final refPts = List<Offset>.from(_tempRefPts);
    final cmpPts = List<Offset>.from(_tempCmpPts);
    var shouldRunCompare = false;
    setState(() {
      _calStep = 3;
      _calibrating = true;
    });
    try {
      _startTimedStage('Расчёт совмещения по ${refPts.length} точкам...');
      final AlignByAnchorsResult? alignResult;
      if (web_worker.isWebCompareWorkerSupported) {
        final workerResult = await web_worker.runWebAlignmentWorker(
          reference: _refImg!,
          sample: _cmpImg!,
          referencePoints: Float64List.fromList(
            refPts.expand((point) => [point.dx, point.dy]).toList(),
          ),
          samplePoints: Float64List.fromList(
            cmpPts.expand((point) => [point.dx, point.dy]).toList(),
          ),
          canonicalLongPx: canonicalDim(
            max(AppConfig.printWidthMm, AppConfig.printHeightMm),
          ),
          maxSourceDim: 1600,
          onProgress: _setCompareStatus,
        );
        alignResult = AlignByAnchorsResult(
          alignedBytes: workerResult['alignedPng'] as Uint8List,
          refCanonicalBytes: workerResult['referencePng'] as Uint8List,
          homography: List<double>.from(
            workerResult['homography'] as Float64List,
          ),
          reprojError: workerResult['reprojError'] as double,
          eccScore: 0,
          confidence: workerResult['confidence'] as double,
          quality: workerResult['quality'] as String,
          refinedSrcPoints: cmpPts,
        );
      } else {
        alignResult = await OpenCvService.alignByAnchors(
          _refImg!,
          _cmpImg!,
          refPts,
          cmpPts,
        );
      }
      _finishTimedStage(label: 'Расчёт совмещения');
      if (!mounted) return;
      if (alignResult == null) {
        xpDlg(
          context,
          'Ошибка',
          'Не удалось рассчитать совмещение. Попробуйте расставить точки точнее.',
        );
        setState(() {
          _calStep = 1;
          _tempRefPts = [];
          _tempCmpPts = [];
        });
        return;
      }
      final resolvedAlignment = alignResult;

      final canUseAlignment = resolvedAlignment.isAcceptable;
      final ok = await _showAlignmentValidation(
        resolvedAlignment,
        canAccept: canUseAlignment,
      );
      if (!mounted) return;
      if (!canUseAlignment) {
        setState(() {
          _calStep = 2;
          _tempCmpPts = [];
        });
        return;
      }
      if (!ok || !mounted) {
        setState(() {
          _calStep = 0;
          _tempRefPts = [];
          _tempCmpPts = [];
        });
        return;
      }

      final name = _savedRefLabel ?? await _promptProfileName();
      if (name == null || !mounted) {
        setState(() {
          _calStep = 0;
          _tempRefPts = [];
          _tempCmpPts = [];
        });
        return;
      }

      final refSize = await _readImageSize(_refImg!);
      final sampleSize = _cmpImgSize ?? await _readImageSize(_cmpImg!);
      final alignedSize =
          await _readImageSize(resolvedAlignment.refCanonicalBytes ?? _refImg!);
      final resizedAlignment = resolvedAlignment.refCanonicalBytes != null &&
          !identical(resolvedAlignment.alignedBytes, _cmpImg);
      if (!mounted) return;
      final refW = refSize.width;
      final refH = refSize.height;
      final refAnchors = refPts
          .asMap()
          .entries
          .map(
            (e) => AnchorPoint(
              id: _anchorId(e.key, refPts.length),
              x: e.value.dx / refW,
              y: e.value.dy / refH,
              type: 'corner',
              confidence: 1.0,
            ),
          )
          .toList();

      final profile = LayoutProfile(
        id: _activeReferenceId ??
            _layoutProfile?.id ??
            DateTime.now().millisecondsSinceEpoch.toString(),
        name: name,
        refAnchors: refAnchors,
        homography: resolvedAlignment.homography,
        cropRegion: CropRegion.defaultCrop,
        widthMm: AppConfig.printWidthMm,
        heightMm: AppConfig.printHeightMm,
        refImageWidth: refSize.width.round(),
        refImageHeight: refSize.height.round(),
        alignment: AlignmentInfo(
          reprojectionError: resolvedAlignment.reprojError,
          eccScore: resolvedAlignment.eccScore,
          confidence: resolvedAlignment.confidence,
        ),
        createdAt: _layoutProfile?.createdAt ?? DateTime.now(),
      );
      if (!_isRepeatingSample) await _layoutStorage.save(profile);
      if (!mounted) return;
      setState(() {
        _layoutProfile = profile;
        _savedRefLabel = name;
        _activeReferenceId = profile.id;
        _cmpAligned = resolvedAlignment.alignedBytes;
        _refAligned = resolvedAlignment.refCanonicalBytes;
        _cmpImgSize = sampleSize;
        _refImgSize = refSize;
        _recognitionAlignedSize = alignedSize;
        _recognitionAlignedSample = resolvedAlignment.alignedBytes;
        _recognitionHomography = List.of(resolvedAlignment.homography);
        _recognitionSampleScale = resizedAlignment
            ? 1600 / max(sampleSize.width, sampleSize.height)
            : 1;
        _refAnchorPts = refPts;
        _cmpAnchorPts = cmpPts;
        _calStep = 0;
        _tempRefPts = [];
        _tempCmpPts = [];
      });

      if (runCompareAfter) {
        shouldRunCompare = true;
        _setCompareStatus('Совмещение рассчитано. Запускаю сравнение...');
      } else {
        xpDlg(
          context,
          'Профиль сохранён',
          '"$name"\nТочность точек: ${resolvedAlignment.reprojError.toStringAsFixed(1)} пкс. Профиль готов к работе.',
        );
      }
    } catch (error, stackTrace) {
      debugPrint('Alignment failed: $error\n$stackTrace');
      if (mounted) {
        _setCompareStatus(
          'Не удалось рассчитать совмещение. Точки образца можно указать заново.',
        );
        await xpDlg(
          context,
          'Расчёт не выполнен',
          'Браузер не смог обработать изображения. '
              'Повторите расстановку точек.',
        );
        if (mounted) {
          setState(() {
            _calStep = 2;
            _tempCmpPts = [];
          });
        }
      }
    } finally {
      _finishTimedStage(label: 'Расчёт совмещения');
      if (mounted) {
        setState(() {
          _calibrating = false;
          if (_calStep == 3) _calStep = 0;
        });
      }
    }
    if (shouldRunCompare && mounted) {
      await _yieldUi();
      await _runCompare();
    }
  }

  // Validation dialog — возвращает true если пользователь принял результат
  Future<bool> _showAlignmentValidation(
    AlignByAnchorsResult r, {
    bool confirmOnly = false,
    bool canAccept = true,
  }) async {
    final status = !canAccept
        ? 'Точки не совпадают'
        : r.reprojError < 3.0
            ? 'Точки совмещены точно'
            : r.reprojError < 6.0
                ? 'Точки совмещены'
                : 'Проверьте точки';
    final color = !canAccept
        ? Colors.red
        : r.reprojError < 3.0
            ? Colors.green
            : r.reprojError < 6.0
                ? Colors.lightGreen
                : Colors.orange;
    final hasImageCorrelation = r.eccScore > 0.0;

    return await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Row(
              children: [
                Icon(Icons.tune, color: color, size: 20),
                const SizedBox(width: 8),
                Text(
                  status,
                  style: TextStyle(fontSize: 15, color: color),
                ),
              ],
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _validationRow(
                  'Точность точек',
                  '${r.reprojError.toStringAsFixed(2)} пкс',
                  r.reprojError < 3.0 ? Colors.green : Colors.orange,
                ),
                if (hasImageCorrelation)
                  _validationRow(
                    'Сходство структуры',
                    '${(r.eccScore * 100).toStringAsFixed(1)}%',
                    r.eccScore > 0.9 ? Colors.green : Colors.orange,
                  ),
                if (r.reprojError >= 3.0) ...[
                  const SizedBox(height: 10),
                  Text(
                    canAccept
                        ? 'Ошибка выше идеальной нормы. Для фото под углом это допустимо, но после сохранения проверьте наложение и карту отличий.'
                        : 'Точки не совпадают как пары. Профиль не будет сохранён: переставьте точки образца в том же порядке, что на эталоне.',
                    style: TextStyle(fontSize: 12, height: 1.35, color: color),
                  ),
                ],
              ],
            ),
            actions: !canAccept
                ? [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('Переставить точки'),
                    ),
                  ]
                : confirmOnly
                    ? [
                        TextButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          child: const Text('OK'),
                        ),
                      ]
                    : [
                        TextButton(
                          onPressed: () => Navigator.pop(ctx, false),
                          child: const Text('Отмена'),
                        ),
                        TextButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          child: const Text('Сохранить профиль'),
                        ),
                      ],
          ),
        ) ??
        false;
  }

  Widget _validationRow(String label, String value, Color color) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: const TextStyle(fontSize: 13)),
            Text(
              value,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.bold,
                color: color,
              ),
            ),
          ],
        ),
      );

  static ({int width, int height}) _decodeSize(Uint8List bytes) {
    final decoded = img.decodeImage(bytes);
    return (width: decoded?.width ?? 0, height: decoded?.height ?? 0);
  }

  static String _anchorId(int index, int total) {
    const names4 = ['top_left', 'top_right', 'bottom_right', 'bottom_left'];
    if (total == 4 && index < 4) return names4[index];
    return 'pt_$index';
  }

  Future<String?> _promptProfileName() async {
    final ctrl = TextEditingController(
      text:
          'Профиль ${DateTime.now().day}.${DateTime.now().month}.${DateTime.now().year}',
    );
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Название профиля'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Название'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(
              ctx,
              ctrl.text.trim().isEmpty ? 'Профиль' : ctrl.text.trim(),
            ),
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    widget.onExitGuardChanged?.call(null);
    HardwareKeyboard.instance.removeHandler(_handleCtrlKey);
    CalibrationSettingsService.notifier.removeListener(_onCalibrationSettings);
    CompareSettingsService.notifier.removeListener(_onPdfProofSetting);
    CameraCalibrationProfileService.activeProfileNotifier.removeListener(
      _onCameraCalibrationProfile,
    );
    _workspaceScrollCtrl.dispose();
    _sampleLedgerHorizontalScroll.dispose();
    _refAlignCtrl.dispose();
    _cmpAlignCtrl.dispose();
    _resultCmpCtrl.dispose();
    super.dispose();
  }

  // ── Зум/панорамирование картинок разрешён только при зажатом
  // Ctrl — иначе колесо мыши/трекпад над картинкой перехватывает
  // скролл страницы вместо её прокрутки.
  bool _ctrlHeld = false;
  bool _handleCtrlKey(KeyEvent event) {
    final held = HardwareKeyboard.instance.isControlPressed;
    if (held != _ctrlHeld) setState(() => _ctrlHeld = held);
    return false;
  }

  // ── Сброс масштаба всех зумируемых панелей ────────
  void _resetZoomControllers() {
    _refAlignCtrl.value = Matrix4.identity();
    _cmpAlignCtrl.value = Matrix4.identity();
    _resultCmpCtrl.value = Matrix4.identity();
  }

  void _clearComputedResultState() {
    _comparing = false;
    _comparisonCameraProfile = null;
    _result = null;
    _compareStatus = null;
    _compareSteps.clear();
    _timedSteps.clear();
    _stageWatch = null;
    _exactDeltaEReady = false;
    _exactDeltaEComputing = false;
    _exactDeltaERequested = false;
    _activeProtocolId = null;
    _activeProtocolCreatedAt = null;
    _activeProtocolSampleImageId = null;
    _activeProtocolSampleNo = null;
    _currentProtocol = null;
    _aiResult = null;
    _inspectionDecision = 'pending';
    _inspectionDecisionNote = '';
    _inspectionDecisionAt = null;
    _barcodeStage = BarcodeService.notChecked;
    _ocrStage = OcrService.notChecked;
    _clearRecognitionDetails();
    _refLabFingerprint = null;
    _cmpLabFingerprint = null;
    _labFingerprintMatch = null;
    _inspectionTool = null;
    _pointProbe = null;
    _areaLoupe = null;
    _loupeDraftRect = null;
    _loupeDragStart = null;
    _loupeImageSize = null;
    _diffSlider = 0.5;
    _resultMapMode = _ResultMapMode.geometry;
  }

  // ── Выбрать снимок: слить оба → коррекция перспективы → сохранить ──
  // ref = выбранный (лучший), src = второй; если src == null — только коррекция
  void _openFullScreen(Uint8List bytes) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => _FullScreenViewer(bytes: bytes),
      ),
    );
  }

  Future<void> _selectRef(Uint8List ref, [Uint8List? src]) async {
    setState(() {
      _stacking = true;
    });
    try {
      final fused =
          src != null ? await OpenCvService.fuseImages(ref, src) : ref;
      if (!mounted) return;
      final sz = await _readImageSize(fused);
      if (!mounted) return;
      setState(() {
        _refImg = fused;
        _refCropApplied = false;
        _refImgSize = sz;
        _savedRefLabel = null;
        _activeReferenceId = null;
        _refAligned = null;
        _cmpAligned = null;
        _recognitionAlignedSample = null;
        _layoutProfile = null;
        _refAnchorPts = null;
        _cmpAnchorPts = null;
        _calStep = 0;
        _tempRefPts = [];
        _tempCmpPts = [];
        _clearComputedResultState();
      });
    } finally {
      if (mounted) setState(() => _stacking = false);
    }
  }

  void _clearRecognitionDetails() {
    _referenceCodes = _sampleCodes = null;
    _referenceText = _sampleText = null;
    _textDiff = null;
    _ocrDiagnostic = null;
  }

  bool get _canRunAiAnalysis =>
      !_aiLoading &&
      !_comparing &&
      _result != null &&
      _activeProtocolId != null &&
      (_refAligned ?? _refImg) != null &&
      (_cmpAligned ?? _cmpImg) != null;

  // ── AI-анализ образца ─────────────────
  Future<void> _runAiAnalysis() async {
    if (_aiLoading || _comparing || _result == null) return;
    if (!_allows(ProductCapability.aiAnalysis)) {
      _showPlanRequired('AI-анализ');
      return;
    }
    final ref = _refAligned ?? _refImg;
    final cmp = _cmpAligned ?? _cmpImg;
    final protocolId = _activeProtocolId;
    if (ref == null || cmp == null || protocolId == null) return;
    setState(() => _aiLoading = true);
    try {
      final analysis = await AiCompareService.analyze(ref, cmp,
          organizationId: widget.organizationAccess.organizationId,
          jobId: _currentJobId,
          enterprise: widget.entitlements.plan == PlanTier.enterprise);
      if (!mounted || _activeProtocolId != protocolId) return;
      setState(() => _aiResult = analysis);
      await _saveCheckResult(aiProtocolId: protocolId);
    } catch (e) {
      if (mounted && _activeProtocolId == protocolId) {
        xpDlg(context, 'Ошибка AI', e.toString());
      }
    } finally {
      if (mounted) setState(() => _aiLoading = false);
    }
  }

  // ── Сравнение ─────────────────────────────────────
  String _fmtDuration(Duration d) {
    final ms = d.inMilliseconds;
    if (ms < 1000) return '$ms мс';
    final seconds = ms / 1000;
    if (seconds < 60) return '${seconds.toStringAsFixed(1)} сек';
    final minutes = seconds ~/ 60;
    final rest = seconds % 60;
    return '$minutes мин ${rest.toStringAsFixed(0)} сек';
  }

  void _finishTimedStage({String? label}) {
    final watch = _stageWatch;
    final title = label ?? _compareStatus;
    if (watch == null || title == null) return;
    watch.stop();
    _stageWatch = null;
    if (!mounted) return;
    setState(() {
      _timedSteps.add(_TimedStep(title, watch.elapsed));
    });
  }

  void _startTimedStage(String message) {
    _finishTimedStage();
    _stageWatch = Stopwatch()..start();
    _setCompareStatus(message);
  }

  void _setCompareStatus(String message) {
    if (!mounted) return;
    setState(() {
      _compareStatus = message;
      if (_compareSteps.isEmpty || _compareSteps.last != message) {
        _compareSteps.add(message);
      }
    });
  }

  Future<void> _yieldUi() {
    return Future<void>.delayed(const Duration(milliseconds: 16));
  }

  bool get _canRunAlignedCompare =>
      _refImg != null &&
      _cmpImg != null &&
      _layoutProfile != null &&
      _cmpAligned != null &&
      _calStep == 0 &&
      !_calibrating;

  bool get _canCalculateAndCompare =>
      _refImg != null &&
      _cmpImg != null &&
      _calStep == 2 &&
      !_calibrating &&
      _tempRefPts.isNotEmpty &&
      _tempCmpPts.length == _tempRefPts.length;

  bool get _canStartCompareAction =>
      _canRunAlignedCompare || _canCalculateAndCompare;

  String get _currentJobNumber => _jobNumber.trim();

  String get _currentJobId {
    if (_cloudJobId != null && _cloudJobId!.isNotEmpty) return _cloudJobId!;
    final raw = _currentJobNumber;
    if (raw.isEmpty) return 'job-local';
    final safe = raw
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    if (safe.isNotEmpty) return 'job-$safe';
    final encoded =
        raw.runes.take(24).map((r) => r.toRadixString(16)).join('-');
    return encoded.isEmpty ? 'job-local' : 'job-$encoded';
  }

  String get _currentCustomerName => _customerConfirmed
      ? _selectedCustomerName
      : _requestedCustomerName.trim();

  bool get _hasRequiredJobContext {
    if (widget.organizationAccess.organizationId == null) return true;
    if (_currentJobNumber.isEmpty) return false;
    return _currentCustomerName.isNotEmpty;
  }

  String get _currentSampleLabel => 'Отпечаток $_sampleNo';

  DateTime? get _currentReferenceCreatedAt {
    final referenceId = _activeReferenceId;
    if (referenceId != null) {
      for (final reference in _savedReferences) {
        if (reference.id == referenceId) return reference.createdAt;
      }
    }
    return _layoutProfile?.createdAt;
  }

  String _referenceDateTimeLabel(DateTime createdAt, {bool withTitle = true}) {
    final local = createdAt.toLocal();
    final date = '${local.day.toString().padLeft(2, '0')}.'
        '${local.month.toString().padLeft(2, '0')}.'
        '${local.year}';
    final time = '${local.hour.toString().padLeft(2, '0')}:'
        '${local.minute.toString().padLeft(2, '0')}';
    return withTitle ? 'ЭТАЛОН $date $time' : '$time $date';
  }

  String get _referenceHudValue {
    final createdAt = _currentReferenceCreatedAt;
    return createdAt == null ? 'ЭТАЛОН' : _referenceDateTimeLabel(createdAt);
  }

  String _protocolReferenceLabel(CheckProtocol protocol) {
    for (final reference in _savedReferences) {
      final sameId = protocol.referenceId.isNotEmpty &&
          reference.id == protocol.referenceId;
      final sameLabel = protocol.referenceId.isEmpty &&
          reference.label == protocol.referenceLabel;
      if (sameId || sameLabel) {
        return _referenceDateTimeLabel(reference.createdAt, withTitle: false);
      }
    }
    final sameAsCurrent = protocol.referenceId.isNotEmpty
        ? protocol.referenceId == _activeReferenceId
        : protocol.referenceLabel == _savedRefLabel;
    final currentCreatedAt = _currentReferenceCreatedAt;
    if (sameAsCurrent && currentCreatedAt != null) {
      return _referenceDateTimeLabel(currentCreatedAt, withTitle: false);
    }
    // Legacy references use their creation epoch (milliseconds or microseconds)
    // as the ID, so their timestamp remains available without the photo cache.
    final id = protocol.referenceId;
    if (RegExp(r'^\d{13}$|^\d{16}$').hasMatch(id)) {
      final epoch = int.parse(id);
      final createdAt = id.length == 16
          ? DateTime.fromMicrosecondsSinceEpoch(epoch)
          : DateTime.fromMillisecondsSinceEpoch(epoch);
      if (createdAt.year >= 2000 && !createdAt.isAfter(protocol.createdAt)) {
        return _referenceDateTimeLabel(createdAt, withTitle: false);
      }
    }
    return '—';
  }

  int _nextSampleNumberFor({int minValue = 1}) {
    final jobNumber = _currentJobNumber;
    final jobId = _currentJobId;
    var maxNo = _serverSampleCount;
    for (final p in [
      ..._scopedCheckHistory,
      ..._personalCloudProtocols,
      ..._personalPendingProtocols
    ]) {
      final sameJob = p.jobId == jobId ||
          (jobNumber.isNotEmpty && p.jobNumber == jobNumber);
      if (sameJob) maxNo = max(maxNo, p.sampleNo);
    }
    return max(minValue, maxNo + 1);
  }

  bool get _isInspectionSpecialist =>
      widget.organizationAccess.role == OrganizationRole.employee &&
      widget.organizationAccess.functions.contains(
        OrganizationMemberFunction.inspectionSpecialist,
      );

  bool get _canStartNextSample =>
      !_comparing &&
      !_exactDeltaEComputing &&
      !_aiLoading &&
      !_productionDecisionBusy &&
      !_imageBusy &&
      (widget.inspectionUnit == null ||
          (_isInspectionSpecialist &&
              _activeProtocolId != null &&
              _inspectionHistoryByProtocol.containsKey(_activeProtocolId)));

  Future<void> _runCompare() async {
    if (_pdfProofActive ||
        _pdfPicking ||
        _comparing ||
        _aiLoading ||
        _exactDeltaEComputing) {
      return;
    }
    if (!_allows(ProductCapability.runInspection)) {
      _showPlanRequired('Сравнение изображений');
      return;
    }
    if (!widget.organizationAccess
        .allows(OrganizationPermission.runInspection)) {
      xpDlg(
        context,
        'Нет права',
        'Роль «${widget.organizationAccess.role.label}» не может запускать проверки.',
      );
      return;
    }
    if (!await _hasDailyCheckQuota() ||
        !mounted ||
        _pdfProofActive ||
        _pdfPicking) {
      return;
    }
    if (!_hasRequiredJobContext) {
      xpDlg(
        context,
        'Работа не задана',
        widget.organizationAccess.organizationId == null
            ? 'Введите номер работы.'
            : 'Введите номер работы и выберите заказчика.',
      );
      return;
    }
    final sourceRef = _refImg;
    final sourceCmp = _cmpImg;
    if (sourceRef == null || sourceCmp == null) {
      xpDlg(context, 'Ошибка', 'Загрузите оба изображения');
      return;
    }
    final images = CompareImageInputs(
      sourceReference: sourceRef,
      sourceSample: sourceCmp,
      alignedReference: _refAligned,
      alignedSample: _cmpAligned,
    );
    final ref = images.reference;
    final cmp = images.sample;
    if (!_canRunAlignedCompare) {
      if (_canCalculateAndCompare) {
        await _runAlignmentFromPoints(runCompareAfter: true);
        return;
      }
      xpDlg(
        context,
        'Нужен этап «Рассчитать»',
        'Сначала выберите эталон, поставьте точки на образце и нажмите «Рассчитать». После этого можно запускать сравнение.',
      );
      return;
    }
    if (widget.inspectionUnit != null) {
      if (!_isInspectionSpecialist || _result != null) return;
    }
    if (!await _confirmLeaveDraft() || !mounted) return;
    final comparisonSettings = await CompareSettingsService.load();
    if (!mounted || _pdfProofActive || _pdfPicking) return;
    final comparisonPixelStep = comparisonSettings.pixelStepFor(
      fullComparisonAllowed: _allows(ProductCapability.exactDeltaE),
    );
    final useTrimatrix = comparisonSettings.trimatrixEnabled;
    final fastComparison = !useTrimatrix && comparisonPixelStep > 1;
    final preservedTimedSteps = _timedSteps
        .where(
          (s) =>
              s.label.startsWith('Обрезка ') ||
              s.label.startsWith('Расчёт совмещения'),
        )
        .toList();
    setState(() {
      _comparing = true;
      final profile = _cameraCalibrationProfile;
      _comparisonCameraProfile =
          profile?.enabled == true && profile?.model != null ? profile : null;
      _workspaceView = _WorkspaceView.comparison;
      _inspectionTool = null;
      _aiResult = null;
      _inspectionDecision = 'pending';
      _inspectionDecisionNote = '';
      _inspectionDecisionAt = null;
      _barcodeStage = BarcodeService.notChecked;
      _ocrStage = OcrService.notChecked;
      _clearRecognitionDetails();
      _refLabFingerprint = null;
      _cmpLabFingerprint = null;
      _labFingerprintMatch = null;
      _result = null;
      _exactDeltaEReady = false;
      _exactDeltaEComputing = false;
      _exactDeltaERequested = false;
      _activeProtocolId = null;
      _activeProtocolCreatedAt = null;
      _activeProtocolSampleImageId = null;
      _activeProtocolSampleNo = null;
      _currentProtocol = null;
      _pointProbe = null;
      _areaLoupe = null;
      _loupeDraftRect = null;
      _loupeDragStart = null;
      _compareSteps
        ..clear()
        ..add('Готовлю изображения к проверке...');
      _timedSteps
        ..clear()
        ..addAll(preservedTimedSteps);
      _stageWatch = null;
      _compareStatus = 'Готовлю изображения к проверке...';
      _resultMapMode = _ResultMapMode.geometry;
    });
    _resultCmpCtrl.value = Matrix4.identity();
    try {
      _startTimedStage(
        useTrimatrix
            ? 'Этап 1/4: Триматрикс — зонное сравнение…'
            : fastComparison
                ? 'Этап 1/4: быстрая проверка геометрии и цвета через пиксель…'
                : 'Этап 1/4: полная проверка геометрии и цвета по каждому пикселю…',
      );
      await _yieldUi();
      final measurementSettings = await ColorMeasurementSettingsService.load();
      final cameraCaptureSettings = await CameraCaptureSettingsService.load();
      if (!mounted) return;
      setState(() {
        _measurementSettings = measurementSettings;
        _cameraCaptureSettings = cameraCaptureSettings;
      });
      final compareResult = await CompareService.compare(
        ref,
        cmp,
        pixelStep: comparisonPixelStep,
        trimatrixEnabled: useTrimatrix,
        measurementSettings: measurementSettings,
        onProgress: (message) => _setCompareStatus(message),
      );
      if (!mounted) return;
      setState(() {
        _result = compareResult;
        _exactDeltaEReady = !fastComparison;
      });
      _finishTimedStage(
          label: useTrimatrix
              ? 'Триматрикс · зонная пирамида и ЧБ геометрия'
              : fastComparison
                  ? 'ЧБ геометрия и цвет · быстрая проверка'
                  : 'ЧБ геометрия и цвет · полная проверка');
      _setCompareStatus(_geometryStatusLine(compareResult));

      final barcodeAllowed = _allows(ProductCapability.barcode);
      final scanBarcodes = comparisonSettings.barcodeEnabled &&
          barcodeAllowed &&
          BarcodeService.isAvailable;
      if (scanBarcodes) {
        _startTimedStage('Этап 2/4: проверяю штрихкоды и QR...');
        await _yieldUi();
      }
      final barcodeStage = await images.checkBarcodes(
        enabled: comparisonSettings.barcodeEnabled,
        allowed: barcodeAllowed,
        compareValues: comparisonSettings.barcodeValueMatch,
        onScan: (isReference, codes) {
          if (isReference) {
            _referenceCodes = codes;
          } else {
            _sampleCodes = codes;
          }
        },
      );
      if (!mounted) return;
      setState(() => _barcodeStage = barcodeStage);
      _setCompareStatus(
          'Штрихкоды: ${barcodeStage.status} · ${barcodeStage.metric}.');
      if (scanBarcodes) {
        _finishTimedStage(label: 'Штрихкоды и QR');
      }

      final scanOcr = comparisonSettings.ocrEnabled &&
          OcrService.isAllowed(widget.entitlements) &&
          OcrService.isAvailable;
      if (scanOcr) {
        _startTimedStage('Этап 3/4: проверяю текст OCR...');
        await _yieldUi();
      }
      final ocrStage = await images.checkOcr(
        entitlements: widget.entitlements,
        enabled: comparisonSettings.ocrEnabled,
        onScan: (isReference, result) {
          if (isReference) {
            _referenceText = result;
          } else {
            _sampleText = result;
          }
        },
        onCompared: (diff) => _textDiff = diff,
        onDiagnostic: (message) => _ocrDiagnostic = message,
        onProgress: (isReference, percent) {
          if (!mounted || !_comparing) return;
          // Update the existing live status, not the history of completed stages.
          setState(() {
            _compareStatus =
                'Этап 3/4: OCR · ${isReference ? 'эталон' : 'образец'} $percent%';
          });
        },
      );
      if (!mounted) return;
      setState(() => _ocrStage = ocrStage);
      _setCompareStatus('OCR: ${ocrStage.status} · ${ocrStage.metric}.');
      if (scanOcr) {
        _finishTimedStage(label: 'OCR / текст');
      }

      _startTimedStage('Этап 4/4: строю Lab ID и сохраняю протокол...');
      await _yieldUi();
      final fingerprints = await Future.wait([
        LabFingerprintService.create(ref),
        LabFingerprintService.create(cmp),
      ]);
      if (!mounted) return;
      setState(() {
        _refLabFingerprint = fingerprints[0];
        _cmpLabFingerprint = fingerprints[1];
        _labFingerprintMatch = LabFingerprintService.matchScore(
          _refLabFingerprint,
          _cmpLabFingerprint,
        );
      });
      _setCompareStatus(
        'Lab ID готов: совпадение ${_fmt(_labFingerprintMatch)}%.',
      );
      _finishTimedStage(label: 'Lab ID');

      try {
        await _saveCheckResult();
        _setCompareStatus(
          useTrimatrix
              ? 'Проверка Триматрикс завершена.'
              : fastComparison
                  ? 'Предварительная проверка готова. Откройте «ΔE цвет» для полного расчёта.'
                  : 'Полная проверка готова. Цвет рассчитан по каждому пикселю.',
        );
      } on DailyCheckLimitException catch (error) {
        _showDailyCheckLimit(error.snapshot);
        _setCompareStatus('Проверка завершена, но дневной лимит уже исчерпан.');
      } catch (_) {
        _setCompareStatus(
          'Проверка завершена. Локальный протокол не сохранён.',
        );
      }
    } catch (e) {
      if (mounted) xpDlg(context, 'Ошибка сравнения', e.toString());
    } finally {
      _finishTimedStage();
      if (mounted) setState(() => _comparing = false);
      if (mounted && _exactDeltaERequested && _result != null) {
        setState(() => _exactDeltaERequested = false);
        await _runExactDeltaE();
      }
    }
  }

  // ── Сводные значения по Lab-зонам ────────────────
  Future<void> _selectResultMapMode(_ResultMapMode mode) async {
    if (mounted) {
      setState(() {
        _resultMapMode = mode;
        if (_inspectionTool == _InspectionTool.point) {
          _inspectionTool = null;
          _pointProbe = null;
        }
        if (mode != _ResultMapMode.deltaE) {
          _exactDeltaERequested = false;
        }
      });
    }
    if (mode != _ResultMapMode.deltaE ||
        _result == null ||
        _exactDeltaEReady ||
        _exactDeltaEComputing) {
      return;
    }
    if (!_allows(ProductCapability.exactDeltaE)) {
      _setCompareStatus(
        'Открыта предварительная карта Delta E. Точный расчёт не входит в текущий план.',
      );
      return;
    }
    if (_comparing) {
      setState(() => _exactDeltaERequested = true);
      _setCompareStatus(
        'Точная Delta E добавлена в очередь после OCR и Lab ID.',
      );
      return;
    }
    await _runExactDeltaE();
  }

  Future<void> _runExactDeltaE() async {
    if (!_allows(ProductCapability.exactDeltaE)) {
      _showPlanRequired('Точная Delta E');
      return;
    }
    final ref = _refAligned ?? _refImg;
    final cmp = _cmpAligned ?? _cmpImg;
    final preliminary = _result;
    if (ref == null || cmp == null || preliminary == null) return;

    setState(() => _exactDeltaEComputing = true);
    _startTimedStage('Точная Delta E: проверяю каждый пиксель...');
    try {
      await _yieldUi();
      final exactFuture = CompareService.compare(
        ref,
        cmp,
        pixelStep: 1,
        includeGeometry: false,
        includeCanonical: false,
        measurementSettings: _measurementSettings,
        onProgress: (message) => _setCompareStatus(message),
      );
      final exact = await exactFuture;
      if (!mounted) return;
      final current = _result ?? preliminary;
      setState(() {
        _result = CompareResult(
          similarity: exact.similarity,
          ssim: current.ssim,
          meanDeltaE: exact.meanDeltaE,
          maxDeltaE: exact.maxDeltaE,
          defectZoneCount: exact.defectZoneCount,
          defectAreaPercent: exact.defectAreaPercent,
          refCanonical: exact.refCanonical ?? current.refCanonical,
          cmpCanonical: exact.cmpCanonical ?? current.cmpCanonical,
          diffPixels: exact.diffPixels,
          totalPixels: exact.totalPixels,
          refSize: exact.refSize,
          cmpSize: exact.cmpSize,
          diffL3: exact.diffL3,
          geometryScore: current.geometryScore,
          geometryShiftPx: current.geometryShiftPx,
          geometryMissingPercent: current.geometryMissingPercent,
          geometryExtraPercent: current.geometryExtraPercent,
          geometryOverlapPixels: current.geometryOverlapPixels,
          geometryMissingPixels: current.geometryMissingPixels,
          geometryExtraPixels: current.geometryExtraPixels,
          geometryDiff: current.geometryDiff,
          geometryRefCanonical: current.geometryRefCanonical,
          geometryCmpCanonical: current.geometryCmpCanonical,
        );
        _exactDeltaEReady = true;
      });
      _finishTimedStage(label: 'Точная Delta E (все пиксели)');
      _setCompareStatus(
        'Точная ${_measurementSettings.deltaEFormula.shortLabel} готова: max ${_fmt(exact.maxDeltaE)}, '
        'среднее ${_fmt(exact.meanDeltaE)}.',
      );
      try {
        await _saveCheckResult();
      } on DailyCheckLimitException catch (error) {
        _showDailyCheckLimit(error.snapshot);
        _setCompareStatus('Точная Delta E готова, дневной лимит уже исчерпан.');
      } catch (_) {
        _setCompareStatus(
          'Точная Delta E готова. Локальный протокол не обновлён.',
        );
      }
    } catch (e) {
      if (mounted) {
        xpDlg(context, 'Ошибка Delta E', e.toString());
      }
    } finally {
      _finishTimedStage();
      if (mounted) setState(() => _exactDeltaEComputing = false);
    }
  }

  double? _meanOf(List<double>? values) {
    if (values == null || values.isEmpty) return null;
    final active = values.where((v) => v.isFinite).toList();
    if (active.isEmpty) return null;
    return active.reduce((a, b) => a + b) / active.length;
  }

  double? _maxOf(List<double>? values) {
    if (values == null || values.isEmpty) return null;
    final active = values.where((v) => v.isFinite).toList();
    if (active.isEmpty) return null;
    return active.reduce(max);
  }

  int? _countAbove(List<double>? values, double threshold) {
    if (values == null || values.isEmpty) return null;
    return values.where((v) => v.isFinite && v >= threshold).length;
  }

  String _overallStatus(double score) {
    if (score >= 90) return 'В норме';
    if (score >= 80) return 'Проверить';
    if (score >= 65) return 'Требует проверки';
    return 'Критично';
  }

  String _shortStatus(double score) {
    if (score >= 90) return 'OK';
    if (score >= 80) return 'Проверить';
    if (score >= 65) return 'Контроль';
    return 'Критично';
  }

  List<CheckProtocolStage> _checkProtocolStages(CompareResult r) {
    final colorOk = (r.maxDeltaE ?? 0) < 6 && (r.meanDeltaE ?? 0) < 3;
    final geometryOk =
        (r.geometryScore ?? 0) >= 96 && (r.geometryShiftPx ?? 0) <= 1.2;
    final labOk = (_labFingerprintMatch ?? 100) >= 92;

    return [
      CheckProtocolStage(
        name: 'Подготовка',
        status: 'OK',
        metric: '${r.refSize} → ${r.cmpSize}',
        comment: 'Изображения загружены, обрезка и калибровка применены.',
      ),
      CheckProtocolStage(
        name: r.isTrimatrix
            ? 'Триматрикс · зонное сравнение'
            : _exactDeltaEReady
                ? 'Цветовая карта ${_measurementSettings.deltaEFormula.shortLabel}'
                : 'Цветовая карта ${_measurementSettings.deltaEFormula.shortLabel} (быстрая проверка)',
        status: _exactDeltaEReady
            ? (colorOk ? 'OK' : 'Внимание')
            : 'Предварительно',
        metric:
            'max ${_fmt(r.maxDeltaE)} · среднее ${_fmt(r.meanDeltaE)} · ${r.diffPercent.toStringAsFixed(1)}%',
        comment: r.isTrimatrix
            ? 'Пирамида 3×3 → 9×9 → 27×27, сохранённый алгоритм Триматрикс.'
            : !_exactDeltaEReady
                ? 'Быстрая оценка через пиксель. Для точного заключения откройте «ΔE цвет».'
                : colorOk
                    ? 'Цветовые отклонения в пределах рабочего порога.'
                    : 'Есть зоны с заметным цветовым отличием.',
      ),
      if (r.isTrimatrix)
        for (final (label, values) in [
          ('Общий', r.labLevel0),
          ('3×3', r.labLevel1),
          ('9×9', r.labLevel2),
          ('27×27', r.labLevel3),
        ])
          CheckProtocolStage(
            name: 'Триматрикс · $label',
            status: 'INFO',
            metric:
                'среднее ${_fmt(_meanOf(values))} · max ${_fmt(_maxOf(values))}',
            comment: '${values?.length ?? 0} зон. Сохранённая зонная схема.',
          ),
      CheckProtocolStage(
        name: 'Геометрия ЧБ',
        status: geometryOk ? 'OK' : 'Внимание',
        metric:
            '${_fmt(r.geometryScore)}% · сдвиг ${_fmt(r.geometryShiftPx)} px',
        comment: _geometryStatusLine(r),
      ),
      _barcodeStage,
      _ocrStage,
      CheckProtocolStage(
        name: 'Lab ID',
        status: labOk ? 'OK' : 'Внимание',
        metric:
            '${_shortLabId(_refLabFingerprint?.labId)} · ${_fmt(_labFingerprintMatch)}%',
        comment: 'Сохранён локальный Lab-паспорт последней проверки.',
      ),
      if (_timedSteps.isNotEmpty)
        CheckProtocolStage(
          name: 'Время обработки',
          status: 'INFO',
          metric: _timingSummary(),
          comment: 'Локальные замеры этапов этой проверки.',
        ),
      CheckProtocolStage(
        name: 'Итог',
        status: _exactDeltaEReady ? _overallStatus(r.score) : 'Предварительно',
        metric: '${r.score.toStringAsFixed(1)}%',
        comment: _exactDeltaEReady
            ? 'Общий результат без отправки в базу.'
            : 'Окончательный PASS/FAIL будет доступен после точной Delta E.',
      ),
    ];
  }

  String _timingSummary() {
    if (_timedSteps.isEmpty) return '-';
    return _timedSteps
        .map((s) => '${s.label}: ${_fmtDuration(s.duration)}')
        .join(' · ');
  }

  String _fmt(num? value) => value == null ? '-' : value.toStringAsFixed(1);

  bool _displayScorePasses(double score) =>
      double.parse(score.toStringAsFixed(1)) >= 90;

  String _fmtDensity(double value) =>
      value.toStringAsFixed(1).replaceAll('.', ',');

  String _densityLine(OpticalDensityMeasurement density) =>
      'C=${_fmtDensity(density.cyan)}  '
      'M=${_fmtDensity(density.magenta)}  '
      'Y=${_fmtDensity(density.yellow)}  '
      'K=${_fmtDensity(density.black)}';

  int _loupeMagnificationPercent() =>
      (_resultCmpCtrl.value.getMaxScaleOnAxis() * 100).round();

  // ── Сохранить локальный протокол последней проверки ──
  Future<void> _queueProtocolWrite(Future<void> Function() write) {
    final task =
        _protocolWriteQueue.catchError((Object _) {}).then((_) => write());
    _protocolWriteQueue = task;
    return task;
  }

  Future<void> _saveCheckResult({String? aiProtocolId}) => _queueProtocolWrite(
      () => _saveCheckResultNow(aiProtocolId: aiProtocolId));

  Future<void> _saveCheckResultNow({String? aiProtocolId}) async {
    if (!mounted ||
        (aiProtocolId != null && _activeProtocolId != aiProtocolId)) {
      return;
    }
    if (!_allows(ProductCapability.protocolHistory) &&
        widget.inspectionUnit == null) {
      return;
    }
    final r = _result;
    if (r == null) return;
    final replacingCurrent = _activeProtocolId != null &&
        _activeProtocolCreatedAt != null &&
        _activeProtocolSampleImageId != null &&
        _activeProtocolSampleNo != null;
    final now = replacingCurrent ? _activeProtocolCreatedAt! : DateTime.now();
    final referenceId = _activeReferenceId ?? '';
    final jobNumber = _currentJobNumber;
    final repeat = _repeatSample;
    final personalRetry = !replacingCurrent &&
        repeat != null &&
        repeat.attempts.isEmpty &&
        widget.organizationAccess.organizationId == null;
    final sampleNumber = replacingCurrent
        ? _activeProtocolSampleNo!
        : repeat?.sampleNo ?? _nextSampleNumberFor(minValue: _sampleNo);
    final protocolId =
        replacingCurrent ? _activeProtocolId! : CheckProtocol.newId();
    final sampleImageId = replacingCurrent
        ? _activeProtocolSampleImageId!
        : '$_currentJobId-sample-$sampleNumber-$protocolId';
    final decision =
        replacingCurrent ? _inspectionHistoryByProtocol[protocolId] : null;
    var protocol = CheckProtocol(
      id: protocolId,
      archiveState:
          replacingCurrent && _currentProtocol?.isExplicitlySaved == true
              ? 'saved'
              : 'draft',
      archiveDestination:
          replacingCurrent ? _currentProtocol?.archiveDestination ?? '' : '',
      differenceMapDigest:
          r.diffL3 == null ? '' : sha256.convert(r.diffL3!).toString(),
      revision: replacingCurrent ? (_currentProtocol?.revision ?? 1) + 1 : 1,
      executorName: widget.executorName,
      sampleKey: replacingCurrent
          ? _currentProtocol?.sampleKey ?? ''
          : repeat?.protocol?.sampleKey.isNotEmpty == true
              ? repeat!.protocol!.sampleKey
              : '$_currentJobId/$sampleNumber',
      attemptNumber: replacingCurrent
          ? _currentProtocol?.attemptNumber ?? 1
          : repeat == null
              ? 1
              : repeat.attempts.isNotEmpty
                  ? repeat.attempts.last.attemptNumber + 1
                  : personalRetry
                      ? repeat.protocol!.attemptNumber + 1
                      : CheckProtocol.nextAttemptNumber(repeat.protocol!, [
                          ..._personalCloudProtocols,
                          ..._personalPendingProtocols,
                          ...CheckHistoryService.checks.value
                        ]),
      comparisonParameters: replacingCurrent &&
              _currentProtocol?.comparisonParameters.isNotEmpty == true
          ? _currentProtocol!.comparisonParameters
          : {
              'deltaEFormula': _measurementSettings.deltaEFormula.name,
              'apertureMm': _measurementSettings.aperture.diameterMm,
              'captureLighting': _cameraCaptureSettings.lighting.name,
              'captureFilter': _cameraCaptureSettings.opticalFilter.name,
              'cameraProfile': _comparisonCameraProfile?.toJson(),
              'referenceLayout': _layoutProfile?.toJson(),
              'algorithm': r.isTrimatrix ? 'trimatrix' : 'pixel',
            },
      createdAt: now,
      ownerUserId: widget.historyOwnerId,
      organizationId: widget.organizationAccess.organizationId ?? '',
      jobId: _currentJobId,
      jobNumber: jobNumber,
      customerId: _selectedCustomerId ?? '',
      customerName: _currentCustomerName,
      customerConfirmed: _customerConfirmed,
      score: r.score,
      verdict: _exactDeltaEReady ? _overallStatus(r.score) : 'Предварительно',
      refSize: r.refSize,
      cmpSize: r.cmpSize,
      labId: _shortLabId(_refLabFingerprint?.labId),
      referenceId: referenceId,
      referenceLabel: _savedRefLabel ?? _layoutProfile?.name ?? 'Эталон',
      sampleLabel: 'Отпечаток $sampleNumber',
      sampleImageId: sampleImageId,
      sampleNo: sampleNumber,
      labMatch: _labFingerprintMatch,
      deltaEFormula: _measurementSettings.deltaEFormula.shortLabel,
      captureLighting: _cameraCaptureSettings.lighting.label,
      captureFilter: _cameraCaptureSettings.opticalFilter.label,
      cameraProfileId: _comparisonCameraProfile?.id ?? '',
      cameraProfileName: _comparisonCameraProfile?.name ?? '',
      comparisonAlgorithm: r.isTrimatrix ? 'trimatrix' : 'pixel',
      apertureMm: _measurementSettings.aperture.diameterMm,
      aiAnalysisPerformed: _aiResult != null,
      aiVerdict: _aiResult?.verdict ?? '',
      aiReport: _aiResult,
      inspectionDecision: decision?.decisionStatus ?? _inspectionDecision,
      inspectionDecisionNote: decision?.decisionNote ?? _inspectionDecisionNote,
      inspectionDecisionAt: _inspectionDecisionAt,
      stages: _checkProtocolStages(r),
    );
    if (aiProtocolId != null &&
        widget.organizationAccess.organizationId == null &&
        _currentProtocol != null) {
      protocol = CheckProtocol.fromJson({
        ..._currentProtocol!.toJson(),
        'revision': _currentProtocol!.revision + 1,
        'aiAnalysisPerformed': protocol.aiAnalysisPerformed,
        'aiVerdict': protocol.aiVerdict,
        'aiReport': protocol.aiReport?.toJson(),
      });
    }
    final refImage = _refImg;
    final cmpImage = _cmpImg;
    if (!mounted) return;
    final settings =
        await StorageSettingsService.load(scope: widget.storageSettingsScope);
    Future<CheckProtocol> retainProtocol(CheckProtocol p) =>
        PersonalProtocolCache.retain(p,
            reference: refImage,
            sample: cmpImage,
            preview: r.diffL3,
            metadataEdit:
                aiProtocolId == null ? null : PersonalProtocolMetadataEdit.ai);
    if (personalRetry) {
      protocol = await CheckHistoryService.saveRetry(protocol,
          source: repeat.protocol!,
          knownHistory: [
            ..._personalCloudProtocols,
            ..._personalPendingProtocols
          ],
          retainAll: true,
          prepareIndex: retainProtocol);
    } else {
      protocol = await retainProtocol(protocol);
      await CheckHistoryService.saveLast(protocol, retainAll: true);
    }
    if (mounted)
      setState(() {
        _sampleNo = sampleNumber;
        _currentProtocol = protocol;
        _activeProtocolId = protocolId;
        _activeProtocolCreatedAt = now;
        _activeProtocolSampleImageId = sampleImageId;
        _activeProtocolSampleNo = sampleNumber;
      });
    if (!replacingCurrent && widget.checkUsageService != null) {
      await widget.checkUsageService!.recordCompletedCheck(
        checkId: protocol.id,
        jobId: widget.entitlements.usesOrganizationPlan ? protocol.jobId : null,
      );
      widget.onCheckUsageChanged?.call();
    }
    final unit = widget.inspectionUnit;
    final workflow = widget.productionWorkflowService;
    if (!replacingCurrent && unit != null && workflow != null) {
      if (repeat == null) {
        await workflow.recordInspectionAttempt(
          unitId: unit.id,
          protocolId: protocolId,
          score: r.score,
        );
      } else {
        await workflow.recordInspectionRetry(
          attemptId: repeat.attempts.last.attemptId,
          protocolId: protocolId,
          score: r.score,
        );
      }
    }
    if (!replacingCurrent &&
        protocol.organizationId.isNotEmpty &&
        widget.protocolCloudRepository is OrganizationProtocolCard) {
      try {
        await (widget.protocolCloudRepository as OrganizationProtocolCard)
            .recordOrganizationCard(protocol);
      } catch (error) {
        // The workflow attempt and local draft have already been recorded.
        debugPrint('Organization card unavailable: $error');
      }
    }
    final archived = await PersonalProtocolCache.archiveAfterComparison(
        protocol,
        protocol.isExplicitlySaved && protocol.archiveDestination.isNotEmpty
            ? protocol.archiveDestination
            : _archiveDestination(settings),
        autoSave: settings.autoSave);
    if (archived.isExplicitlySaved) _acceptSavedArchive(archived);
    if (!replacingCurrent && unit != null && workflow != null && mounted) {
      await _loadInspectionHistory();
    }
  }

  bool _archiveBusy = false;
  String _archiveDestination(StorageSettings settings) {
    final org = widget.organizationAccess.organizationId != null;
    final location = settings.primaryLocation;
    if (_allows(ProductCapability.cloudSync) &&
        _allows(ProductCapability.cloudAssets)) {
      if (org && location == AssetStorageLocation.organizationDrive ||
          !org && location == AssetStorageLocation.googleDrive)
        return location.name;
    }
    return AssetStorageLocation.device.name;
  }

  Future<void> _archiveProtocol(
      CheckProtocol protocol, StorageSettings settings) async {
    final destination =
        protocol.isExplicitlySaved && protocol.archiveDestination.isNotEmpty
            ? protocol.archiveDestination
            : _archiveDestination(settings);
    final saved = await PersonalProtocolCache.archive(protocol, destination);
    _acceptSavedArchive(saved);
  }

  void _acceptSavedArchive(CheckProtocol saved) {
    if (mounted && _currentProtocol?.id == saved.id) {
      setState(() => _currentProtocol = saved);
    }
    if (saved.archiveUploadPending) {
      _cloudProtocolSyncQueue = _cloudProtocolSyncQueue
          .catchError((Object _) {})
          .then((_) => _sendExplicitArchive(saved));
      unawaited(_cloudProtocolSyncQueue);
    }
  }

  Future<void> _sendExplicitArchive(CheckProtocol protocol) async {
    final repo = widget.protocolCloudRepository;
    if (repo == null ||
        protocol.ownerUserId != widget.historyOwnerId ||
        protocol.organizationId !=
            (widget.organizationAccess.organizationId ?? '') ||
        !_allows(ProductCapability.cloudAssets) ||
        !_allows(ProductCapability.cloudSync)) return;
    try {
      final result = await PersonalProtocolCache.syncArchive(protocol, repo);
      if (mounted &&
          _currentProtocol?.id == result.id &&
          (_currentProtocol?.revision ?? 0) <= result.revision) {
        setState(() => _currentProtocol = result);
      }
    } catch (error) {
      debugPrint('Archive upload pending: $error');
      if (mounted)
        _setCompareStatus('Архив сохранён на устройстве. Ожидает отправки.');
    }
  }

  Future<bool> _saveCurrentArchive() async {
    if (_archiveBusy) return false;
    setState(() => _archiveBusy = true);
    try {
      await _queueProtocolWrite(() async {
        final protocol = _currentProtocol;
        if (protocol == null || protocol.isDiscarded)
          throw StateError('Нет результата проверки.');
        final settings = await StorageSettingsService.load(
            scope: widget.storageSettingsScope);
        await _archiveProtocol(protocol, settings);
      });
      return true;
    } catch (error) {
      if (mounted)
        await xpDlg(context, 'Проверка не сохранена', error.toString());
      return false;
    } finally {
      if (mounted) setState(() => _archiveBusy = false);
    }
  }

  Future<void> _downloadCurrentArchive() async {
    final p = _currentProtocol;
    if (p == null) return;
    try {
      final bytes = await PersonalProtocolCache.localBundle(p);
      if (bytes == null) throw StateError('Локальный архив не найден.');
      await FilePicker.saveFile(
          fileName: 'Trimatrix-${p.id}.zip',
          bytes: bytes,
          mimeType: 'application/zip');
    } catch (error) {
      if (mounted) await xpDlg(context, 'Архив не открыт', error.toString());
    }
  }

  Future<bool> _confirmLeaveDraft() async {
    if (_archiveBusy ||
        _comparing ||
        _exactDeltaEComputing ||
        _aiLoading ||
        _productionDecisionBusy) return false;
    await _protocolWriteQueue.catchError((Object _) {});
    if (!mounted) return false;
    final draft = _currentProtocol;
    if (draft == null || !draft.isDraft) return true;
    final choice = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
              title: const Text('Сохранить проверку?'),
              content: const Text('Результат ещё не сохранён в архив.'),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Отмена')),
                TextButton(
                    onPressed: () => Navigator.pop(context, 'discard'),
                    child: const Text('Не сохранять')),
                FilledButton(
                    onPressed: () => Navigator.pop(context, 'save'),
                    child: const Text('Сохранить')),
              ],
            ));
    if (choice == 'save') return _saveCurrentArchive();
    if (choice != 'discard' || !mounted) return false;
    final discarded = await PersonalProtocolCache.discardDraft(draft);
    if (mounted) setState(() => _currentProtocol = discarded);
    return true;
  }

  void _resendExplicitArchives() {
    for (final p in CheckHistoryService.forScope(
            ownerUserId: widget.historyOwnerId,
            organizationId: widget.organizationAccess.organizationId)
        .where((p) => p.archiveUploadPending)) {
      _cloudProtocolSyncQueue = _cloudProtocolSyncQueue
          .catchError((Object _) {})
          .then((_) => _sendExplicitArchive(p));
    }
    unawaited(_cloudProtocolSyncQueue);
  }

  Future<void> _syncOrganizationProtocol(CheckProtocol protocol) async {
    final repository = widget.protocolCloudRepository;
    if (repository == null ||
        protocol.organizationId != widget.organizationAccess.organizationId ||
        protocol.ownerUserId != widget.historyOwnerId ||
        !_allows(ProductCapability.cloudSync) ||
        !_allows(ProductCapability.cloudAssets)) {
      return;
    }
    if (mounted) {
      setState(() => _cloudSaveState[protocol.id] = 'Ожидает отправки');
    }
    try {
      final saved =
          await PersonalProtocolCache.syncOrganization(protocol, repository);
      if (!mounted) return;
      setState(() {
        _cloudSaveState[protocol.id] =
            saved ? 'Сервер организации ✓' : 'Ожидает отправки';
        if (saved && _currentProtocol?.id == protocol.id) {
          _currentProtocol = CheckHistoryService.forScope(
                ownerUserId: widget.historyOwnerId,
                organizationId: protocol.organizationId,
              ).where((p) => p.id == protocol.id).firstOrNull ??
              _currentProtocol;
        }
      });
      if (saved) {
        _setCompareStatus('Проверка сохранена на сервере организации.');
      }
    } catch (error) {
      debugPrint('Organization protocol pending: $error');
      if (mounted) {
        setState(() => _cloudSaveState[protocol.id] = 'Ожидает отправки');
        _setCompareStatus(
            'Проверка с исходниками сохранена на устройстве. Ожидает отправки.');
      }
    }
  }

  void _resendOrganizationPending() {
    final org = widget.organizationAccess.organizationId;
    if (org == null) return;
    final pending = CheckHistoryService.forScope(
            ownerUserId: widget.historyOwnerId, organizationId: org)
        .where((p) => p.organizationUploadPending && !p.isExplicitlySaved);
    for (final protocol in pending) {
      _cloudProtocolSyncQueue = _cloudProtocolSyncQueue
          .catchError((Object _) {})
          .then((_) => _syncOrganizationProtocol(protocol));
    }
    unawaited(_cloudProtocolSyncQueue);
  }

  Future<void> _syncProtocolToCloud(CheckProtocol protocol,
      Uint8List? differenceMap, Uint8List? refImage, Uint8List? cmpImage,
      {SavedReferenceProfile? uploadedReference}) async {
    if (protocol.organizationId.isNotEmpty) {
      await _syncOrganizationProtocol(protocol);
      return;
    }
    if (mounted) setState(() => _cloudSaveState[protocol.id] = 'На устройстве');
    try {
      final repository = widget.protocolCloudRepository;
      if (repository == null) return;
      final settings = await StorageSettingsService.load(
        scope: widget.storageSettingsScope,
      );
      if (settings.primaryLocation == AssetStorageLocation.device ||
          !settings.syncProtocolMetadata) {
        return;
      }
      if (!_allows(ProductCapability.cloudSync) ||
          !_allows(ProductCapability.cloudAssets)) {
        return;
      }
      if (mounted) {
        setState(() => _cloudSaveState[protocol.id] = 'Отправляется…');
      }
      final preview = !settings.syncPreviews || differenceMap == null
          ? null
          : settings.primaryLocation == AssetStorageLocation.googleDrive
              ? differenceMap
              : await ProtocolPreviewService.create(differenceMap);
      await repository.saveProtocol(
        protocol,
        previewPng: preview,
        referenceImage: settings.syncOriginals ? refImage : null,
        sampleImage: settings.syncOriginals ? cmpImage : null,
      );
      if (widget.organizationAccess.organizationId == null &&
          settings.primaryLocation == AssetStorageLocation.googleDrive) {
        var confirmed = false;
        try {
          confirmed = await PersonalProtocolCache.confirmed(protocol);
          if (confirmed &&
              settings.syncOriginals &&
              uploadedReference != null) {
            await _references.releaseUnboundCopy(uploadedReference);
          }
        } catch (e) {
          debugPrint('Cloud saved; local cleanup deferred: $e');
        }
        if (mounted) {
          setState(() {
            _personalCloudProtocols = [
              protocol,
              ..._personalCloudProtocols.where((p) => p.id != protocol.id)
            ];
            if (confirmed) {
              _personalPendingProtocols.removeWhere((p) =>
                  p.id == protocol.id && p.revision <= protocol.revision);
            }
            confirmed = confirmed && !_hasPendingPersonalProtocol(protocol.id);
            _cloudSaveState[protocol.id] =
                confirmed ? 'Google Drive ✓' : 'На устройстве';
          });
        }
        if (!confirmed) {
          _setCompareStatus('Последняя версия протокола ожидает отправки.');
          return;
        }
      } else if (mounted) {
        setState(() => _cloudSaveState[protocol.id] = 'Облако ✓');
      }
      _setCompareStatus(
        settings.syncOriginals
            ? 'Протокол, эталон, образец и результат сохранены.'
            : preview == null
                ? 'Протокол сохранён локально и в облаке.'
                : 'Протокол и превью карты отличий сохранены в облаке.',
      );
    } catch (error, stackTrace) {
      if (mounted) {
        setState(() => _cloudSaveState[protocol.id] = 'Ошибка отправки');
      }
      debugPrint('Cloud protocol sync failed: $error\n$stackTrace');
      _setCompareStatus(
        'Протокол сохранён на устройстве, но облачный архив не сохранён. '
        'Повторите позже или обратитесь к администратору.',
      );
    }
  }

  String _shortLabId(String? value) {
    if (value == null || value.isEmpty) return '-';
    return value.length <= 8 ? value : value.substring(0, 8);
  }

  // ── Кроп рамкой ──────────────────────────────────
  Future<void> _cropImage(bool isRef) async {
    final src = isRef ? _refImg : _cmpImg;
    if (src == null) return;
    final selection = await CropFrameScreen.show(
      context,
      src,
      title: isRef ? 'Рамка — Эталон' : 'Рамка — Образец',
    );
    if (selection != null && mounted) {
      if (isRef) _rememberReferenceForReplacement();
      final cropWatch = Stopwatch()..start();
      final timingLabel = isRef ? 'Обрезка эталона' : 'Обрезка образца';
      var cropCompleted = false;
      setState(() {
        _imageBusy = true;
        _imageBusyLabel = 'Применение границы обработки...';
      });
      try {
        ({Uint8List bytes, int width, int height}) cropped;
        if (web_worker.isWebCompareWorkerSupported) {
          cropped = await web_worker.runWebCropWorker(
            image: src,
            x: selection.x,
            y: selection.y,
            width: selection.width,
            height: selection.height,
            onProgress: (message) {
              if (mounted) setState(() => _imageBusyLabel = message);
            },
          );
        } else {
          final bytes = await CropFrameScreen.apply(src, selection);
          cropped = (
            bytes: bytes,
            width: selection.width,
            height: selection.height,
          );
        }
        if (!mounted) return;
        final newSize = Size(
          cropped.width.toDouble(),
          cropped.height.toDouble(),
        );
        setState(() {
          // Точки незавершённой калибровки (_tempRefPts/_tempCmpPts) записаны
          // в пиксельных координатах старого (необрезанного) изображения —
          // после обрезки они "уезжают" относительно нового кадра, поэтому
          // сбрасываем калибровку целиком, а не только подтверждённые точки.
          _calStep = 0;
          _tempRefPts = [];
          _tempCmpPts = [];
          if (isRef) {
            _workspaceView = _WorkspaceView.reference;
            _refCropApplied = true;
            _layoutProfile = null;
            _refImg = cropped.bytes;
            _refImgSize = newSize;
            _savedRefLabel = null;
            _activeReferenceId = null;
            _refAligned = null;
            _refAnchorPts = null;
            _cmpAligned = null;
            _recognitionAlignedSample = null;
            _cmpAnchorPts = null;
          } else {
            _workspaceView = _WorkspaceView.sample;
            _cmpCropApplied = true;
            _cmpImg = cropped.bytes;
            _cmpImgSize = newSize;
            _cmpAligned = null;
            _recognitionAlignedSample = null;
            _cmpAnchorPts = null;
          }
          _clearComputedResultState();
        });
        cropCompleted = true;
      } catch (error) {
        if (mounted) {
          xpDlg(context, 'Ошибка применения рамки', error.toString());
        }
      } finally {
        cropWatch.stop();
        if (mounted) {
          setState(() {
            _imageBusy = false;
            if (cropCompleted) {
              _timedSteps.removeWhere((step) => step.label == timingLabel);
              _timedSteps.add(_TimedStep(timingLabel, cropWatch.elapsed));
            }
          });
        }
      }
    }
  }

  // ── Выбор фото ───────────────────────────────────
  Future<void> _pickImage(
    bool isRef, {
    bool replacingExisting = false,
  }) async {
    if (!await _confirmLeaveDraft() || !mounted) return;
    final result = await showModalBottomSheet<String>(
      context: context,
      builder: (_) => Material(
        color: AppTheme.silver,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Text('📂', style: TextStyle(fontSize: 20)),
              title: const Text('Открыть файл'),
              onTap: () => Navigator.pop(context, 'file'),
            ),
            ListTile(
              leading: const Text('🖼️', style: TextStyle(fontSize: 20)),
              title: const Text('Галерея'),
              onTap: () => Navigator.pop(context, 'gallery'),
            ),
            ListTile(
              leading: const Text('📷', style: TextStyle(fontSize: 20)),
              title: const Text('Камера'),
              onTap: () => Navigator.pop(context, 'camera'),
            ),
          ],
        ),
      ),
    );
    if (result == null) return;

    final source =
        result == 'camera' ? ImageSource.camera : ImageSource.gallery;
    final x = await _picker.pickImage(source: source, imageQuality: 92);
    if (x == null) return;
    if (isRef && replacingExisting && !_isRepeatingSample) {
      _rememberReferenceForReplacement();
    }

    setState(() {
      _imageBusy = true;
      _imageBusyLabel = isRef ? 'Загрузка эталона...' : 'Загрузка образца...';
    });
    try {
      final bytes = await x.readAsBytes();
      if (isRef) {
        // Подготавливаем новый эталон и сбрасываем прежний результат.
        if (!mounted) return;
        setState(() {
          _workspaceView = _WorkspaceView.reference;
          _refCropApplied = false;
        });
        await _selectRef(bytes);
      } else {
        final sz = await _readImageSize(bytes);
        if (!mounted) return;
        setState(() {
          _workspaceView = _WorkspaceView.sample;
          _cmpImg = bytes;
          _cmpCropApplied = false;
          _cmpImgSize = sz;
          _cmpAligned = null;
          _recognitionAlignedSample = null;
          _cmpAnchorPts = null;
          _calStep = 0;
          _tempRefPts = [];
          _tempCmpPts = [];
          _clearComputedResultState();
        });
      }
    } finally {
      if (mounted) setState(() => _imageBusy = false);
    }
  }

  Future<void> _startNextSample() async {
    if (!_canStartNextSample || !await _confirmLeaveDraft()) return;
    final wasRepeating = _isRepeatingSample;
    final restoreReference =
        wasRepeating && widget.organizationAccess.organizationId != null;
    final nextSampleNumber = _nextSampleNumberFor(minValue: _sampleNo + 1);
    setState(() {
      _workspaceView = _WorkspaceView.sample;
      _sampleNo = nextSampleNumber;
      _cmpImg = null;
      _cmpCropApplied = false;
      _cmpImgSize = null;
      _cmpAligned = null;
      _recognitionAlignedSample = null;
      _cmpAnchorPts = null;
      _calStep = 0;
      _tempRefPts = [];
      _tempCmpPts = [];
      _clearComputedResultState();
      _referenceReplacementBackup = null;
      if (wasRepeating) _repeatSample = null;
      if (restoreReference) {
        _refImg = null;
        _refImgSize = null;
        _refAligned = null;
        _refCropApplied = false;
        _activeReferenceId = null;
        _savedRefLabel = null;
        _layoutProfile = null;
        _refAnchorPts = null;
      }
    });
    _cmpAlignCtrl.value = Matrix4.identity();
    _resultCmpCtrl.value = Matrix4.identity();
    if (restoreReference) await _loadSavedReference();
    if (mounted && _refImg != null) await _pickImage(false);
  }

  Future<void> _finishInspection() async {
    if (!await _confirmLeaveDraft()) return;
    final back = widget.onBackToWorks;
    if (back != null) {
      back();
      return;
    }
    _resetComparison();
  }

  Future<void> _showSavedReferencePicker() async {
    if (!await _confirmLeaveDraft() || !mounted) return;
    final choices = List<SavedReferenceProfile>.of(_savedReferences);
    final cloudReferences = <String>{};
    for (final p in _personalCloudProtocols) {
      if (!choices.any((r) => r.id == p.referenceId) &&
          cloudReferences.add(p.referenceId)) {
        choices.add(SavedReferenceProfile(
            id: 'cloud:${p.id}',
            label: '${p.referenceLabel} · Google Drive',
            bytes: Uint8List(0),
            layoutProfile: null,
            createdAt: p.createdAt));
      }
    }
    if (choices.isEmpty) {
      await xpDlg(
        context,
        'Сохранённые эталоны',
        'Пока нет сохранённых эталонов.',
      );
      return;
    }
    var selected = await showModalBottomSheet<SavedReferenceProfile>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(18, 4, 18, 8),
              child: Text(
                'Выберите эталон',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
              ),
            ),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: choices.length,
                itemBuilder: (context, index) {
                  final reference = choices[index];
                  return ListTile(
                    title: Text(reference.label),
                    subtitle: Text(
                      reference.layoutProfile == null
                          ? 'Без сохранённых точек'
                          : 'Точек: ${reference.layoutProfile!.refAnchors.length}',
                    ),
                    onTap: () => Navigator.pop(context, reference),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
    if (selected == null || !mounted) return;
    if (selected.id.startsWith('cloud:')) {
      final protocol = _personalCloudProtocols
          .where((p) => 'cloud:${p.id}' == selected!.id)
          .first;
      try {
        final bytes =
            await (widget.protocolCloudRepository as PersonalProtocolArchive)
                .loadReference(protocol);
        if (bytes == null) throw StateError('Эталон отсутствует в облаке.');
        selected = SavedReferenceProfile(
            id: protocol.referenceId,
            label: protocol.referenceLabel,
            bytes: bytes,
            layoutProfile: null,
            createdAt: protocol.createdAt);
      } catch (e) {
        if (mounted) await xpDlg(context, 'Эталон не открыт', e.toString());
        return;
      }
    }
    if (_isRepeatingSample) {
      await _activateSavedReference(selected, showMessage: false);
      return;
    }
    final replacesCurrent =
        _cmpImg != null && _activeReferenceId != selected.id;
    setState(() {
      _imageBusy = true;
      _imageBusyLabel = 'Закрепляю эталон за работой...';
    });
    try {
      await _assignReferenceToCurrentJob(selected);
      if (mounted) {
        await _activateSavedReference(
          selected,
          openSample: true,
          resetSample: replacesCurrent,
        );
      }
    } catch (error) {
      if (mounted) {
        await xpDlg(
          context,
          'Эталон не заменён',
          'Рабочим остался прежний эталон. Повторите после восстановления связи.\n\n$error',
        );
      }
    } finally {
      if (mounted) setState(() => _imageBusy = false);
    }
  }

  bool get _currentReferenceIsStored {
    final id = _activeReferenceId;
    return id != null && _savedReferences.any((item) => item.id == id);
  }

  String get _automaticReferenceLabel {
    final current = _savedRefLabel?.trim();
    if (current != null && current.isNotEmpty) return current;
    final previous = _referenceReplacementBackup?.label.trim();
    if (previous != null && previous.isNotEmpty) return previous;
    final work = _currentJobNumber.trim();
    return work.isEmpty ? 'Эталон' : 'Эталон $work';
  }

  void _rememberReferenceForReplacement() {
    if (_referenceReplacementBackup != null ||
        !_currentReferenceIsStored ||
        _refImg == null ||
        _activeReferenceId == null) {
      return;
    }
    SavedReferenceProfile? stored;
    for (final item in _savedReferences) {
      if (item.id == _activeReferenceId) {
        stored = item;
        break;
      }
    }
    _referenceReplacementBackup = stored ??
        SavedReferenceProfile(
          id: _activeReferenceId!,
          label: _savedRefLabel ?? 'Эталон',
          bytes: _refImg!,
          layoutProfile: _layoutProfile,
          createdAt: DateTime.now(),
        );
  }

  Future<_ReferenceReplacementChoice> _confirmReferenceReplacement() async {
    return await showDialog<_ReferenceReplacementChoice>(
          context: context,
          barrierDismissible: false,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Новый эталон'),
            content: const Text(
              'Использовать подготовленный эталон для этой работы или '
              'оставить прежний?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(
                  dialogContext,
                  _ReferenceReplacementChoice.keepPrevious,
                ),
                child: const Text('Оставить прежний'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(
                  dialogContext,
                  _ReferenceReplacementChoice.useNew,
                ),
                child: const Text('Использовать новый'),
              ),
            ],
          ),
        ) ??
        _ReferenceReplacementChoice.keepPrevious;
  }

  Future<bool> _prepareReferenceForSample() async {
    if (_refImg == null) return false;
    if (!_isRepeatingSample && _currentReferenceIsStored) return true;
    if (!_refCropApplied) {
      await xpDlg(
        context,
        'Рамка эталона',
        _isRepeatingSample
            ? 'Сначала выделите область нового эталона.'
            : 'Сначала выделите область эталона. После перехода к образцу '
                'обрезанный эталон сохранится автоматически.',
      );
      return false;
    }
    if (_isRepeatingSample) return true;
    final previous = _referenceReplacementBackup;
    if (previous != null) {
      final choice = await _confirmReferenceReplacement();
      if (!mounted) return false;
      if (choice == _ReferenceReplacementChoice.keepPrevious) {
        await _activateSavedReference(previous, showMessage: false);
        return mounted;
      }
    }
    return _saveCurrentReference();
  }

  Future<void> _openSampleStage({bool requestImage = false}) async {
    if (!await _prepareReferenceForSample() || !mounted) return;
    setState(() => _workspaceView = _WorkspaceView.sample);
    if (requestImage && _cmpImg == null) await _pickImage(false);
  }

  Future<bool> _saveCurrentReference({bool showConfirmation = false}) async {
    final bytes = _refImg;
    if (bytes == null) return false;
    final label = _automaticReferenceLabel;
    // A confirmed replacement updates the reference already assigned to the
    // job. Creating a fresh id here would leave two visually identical
    // references in the picker even though the job can have only one active
    // reference.
    final referenceId = _referenceReplacementBackup?.id ??
        _activeReferenceId ??
        _layoutProfile?.id ??
        DateTime.now().microsecondsSinceEpoch.toString();
    final candidate = SavedReferenceProfile(
      id: referenceId,
      label: label,
      bytes: bytes,
      layoutProfile: _layoutProfile,
      createdAt: DateTime.now(),
    );
    final organizationId = widget.organizationAccess.organizationId;
    final jobId = _cloudJobId;
    final repository = widget.jobReferenceRepository;
    final usesCloudJobReference = organizationId != null &&
        jobId != null &&
        jobId.isNotEmpty &&
        repository != null;
    final replacingExisting = _referenceReplacementBackup != null;

    setState(() {
      _imageBusy = true;
      _imageBusyLabel = 'Сохраняю эталон...';
    });
    try {
      SavedReferenceProfile saved;
      if (usesCloudJobReference &&
          repository is! OrganizationJobReferenceUpload) {
        await _assignReferenceToCurrentJob(candidate);
        saved = candidate;
        try {
          saved = await _references.saveProfile(
            id: candidate.id,
            bytes: candidate.bytes,
            label: candidate.label,
            layoutProfile: candidate.layoutProfile,
          );
        } catch (error, stackTrace) {
          debugPrint('Reference local cache failed: $error\n$stackTrace');
        }
      } else {
        saved = await _references.saveProfile(
          id: candidate.id,
          bytes: candidate.bytes,
          label: candidate.label,
          layoutProfile: candidate.layoutProfile,
        );
        await _assignReferenceToCurrentJob(saved);
      }
      if (!mounted) return false;
      setState(() {
        _savedReferences = [
          saved,
          ..._savedReferences.where((item) => item.id != saved.id),
        ];
        _savedRefLabel = saved.label;
        _activeReferenceId = saved.id;
        _referenceReplacementBackup = null;
        if (replacingExisting) {
          _cmpImg = null;
          _cmpCropApplied = false;
          _cmpImgSize = null;
          _cmpAligned = null;
          _recognitionAlignedSample = null;
          _cmpAnchorPts = null;
          _clearComputedResultState();
        }
      });
      if (showConfirmation) {
        await xpDlg(
          context,
          'Эталон сохранён',
          '"${saved.label}" сохранён и закреплён за этой работой.',
        );
      }
      return true;
    } catch (error) {
      if (mounted) {
        await xpDlg(
          context,
          'Эталон не сохранён',
          replacingExisting
              ? 'Не удалось закрепить новый эталон. Рабочим остался прежний.\n\n$error'
              : 'Не удалось закрепить первый эталон за работой. '
                  'Переход к образцу остановлен.\n\n$error',
        );
      }
      return false;
    } finally {
      if (mounted) setState(() => _imageBusy = false);
    }
  }

  _SampleLedgerEntry? get _currentSampleMenuEntry {
    final protocolId = _activeProtocolId;
    if (protocolId == null) return null;
    return _sampleLedgerEntries(CheckHistoryService.checks.value)
        .where((entry) =>
            entry.protocol?.id == protocolId ||
            entry.attempts.lastOrNull?.protocolId == protocolId)
        .firstOrNull;
  }

  List<ProductionInspectionDecision> _sampleDecisionActions(
    _SampleLedgerEntry entry,
  ) {
    if (_canDecidePersonalSample(entry)) {
      return [
        if (_sampleLedgerDecision(entry) != 'approved')
          ProductionInspectionDecision.approved,
        if (_sampleLedgerDecision(entry) != 'blocked')
          ProductionInspectionDecision.blocked,
      ];
    }
    final attempt = entry.attempts.lastOrNull;
    if (!_isInspectionSpecialist ||
        attempt == null ||
        widget.productionWorkflowService == null) {
      return const [];
    }
    return switch (_sampleLedgerDecision(entry)) {
      'checking' || 'pending' => const [
          ProductionInspectionDecision.approved,
          ProductionInspectionDecision.blocked,
        ],
      'blocked' => attempt.recheckedAfterBlock
          ? const [ProductionInspectionDecision.approved]
          : const [],
      _ => const [ProductionInspectionDecision.blocked],
    };
  }

  bool _canDecidePersonalSample(_SampleLedgerEntry entry) =>
      widget.organizationAccess.organizationId == null &&
      !widget.entitlements.usesOrganizationPlan &&
      widget.entitlements.plan != PlanTier.free &&
      widget.historyOwnerId.isNotEmpty &&
      widget.historyOwnerId != 'guest' &&
      entry.attempts.isEmpty &&
      entry.protocol?.localSummary == false &&
      entry.protocol?.archived == false &&
      entry.protocol?.organizationId == '' &&
      entry.protocol?.ownerUserId == widget.historyOwnerId;

  Future<void> _chooseSampleCameraProfile() async {
    final profilesFuture = CameraCalibrationProfileService.loadAll(
      requireRemote: true,
    );
    var saving = false;
    String? error;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, updateDialog) {
          Future<void> select(String? id) async {
            if (saving) return;
            updateDialog(() {
              saving = true;
              error = null;
            });
            try {
              await CameraCalibrationProfileService.setActive(id);
              if (dialogContext.mounted) Navigator.pop(dialogContext);
            } catch (_) {
              if (dialogContext.mounted) {
                updateDialog(() {
                  saving = false;
                  error = 'Не удалось сменить профиль. Попробуйте ещё раз.';
                });
              }
            }
          }

          return PopScope(
            canPop: !saving,
            child: AlertDialog(
              title: const Text('Профиль камеры'),
              content: SizedBox(
                width: 420,
                height:
                    min(360, max(120, MediaQuery.sizeOf(context).height - 260)),
                child: FutureBuilder<List<CameraCalibrationProfile>>(
                  future: profilesFuture,
                  builder: (context, snapshot) {
                    if (snapshot.connectionState != ConnectionState.done) {
                      return const SizedBox(
                        height: 80,
                        child: Center(child: CircularProgressIndicator()),
                      );
                    }
                    if (snapshot.hasError) {
                      return const Text('Не удалось загрузить профили камеры.');
                    }
                    final activeId = CameraCalibrationProfileService
                        .activeProfileNotifier.value?.id;
                    final profiles = snapshot.data ?? const [];
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Выбор для следующих измерений. Сохранённые проверки не изменятся.',
                          style: TextStyle(fontSize: 12),
                        ),
                        const SizedBox(height: 8),
                        Flexible(
                          child: ListView(
                            shrinkWrap: true,
                            children: [
                              ListTile(
                                key: const ValueKey('sample-camera-none'),
                                enabled: !saving,
                                title: const Text('Без профиля'),
                                trailing: activeId == null
                                    ? const Icon(Icons.check)
                                    : null,
                                onTap: () => select(null),
                              ),
                              for (final profile in profiles)
                                ListTile(
                                  key: ValueKey('sample-camera-${profile.id}'),
                                  enabled: !saving && profile.model != null,
                                  title: Text(profile.name),
                                  subtitle: profile.model == null
                                      ? const Text('Профиль не заполнен')
                                      : null,
                                  trailing: profile.id == activeId
                                      ? const Icon(Icons.check)
                                      : null,
                                  onTap: () => select(profile.id),
                                ),
                            ],
                          ),
                        ),
                        if (saving) const LinearProgressIndicator(),
                        if (error != null)
                          Text(error!,
                              style: const TextStyle(color: Colors.red)),
                      ],
                    );
                  },
                ),
              ),
              actions: [
                TextButton(
                  onPressed: saving ? null : () => Navigator.pop(dialogContext),
                  child: const Text('Закрыть'),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _handleModeMenu(
    _WorkspaceView view,
    String value,
  ) async {
    if (view == _WorkspaceView.sample && value.startsWith('sample-')) {
      final entry = _currentSampleMenuEntry;
      if (entry == null) return;
      if (value == 'sample-retry') {
        await _prepareSampleRetry(entry);
      } else {
        final decision = value == 'sample-approve'
            ? ProductionInspectionDecision.approved
            : ProductionInspectionDecision.blocked;
        if (!_comparing && _sampleDecisionActions(entry).contains(decision)) {
          await _decideSample(entry, decision);
        }
      }
      return;
    }
    switch (value) {
      case 'pdfReference':
        await _pickPdfReference();
      case 'pdfProof':
        await _openPdfProof();
      case 'cameraProfile':
        if (view == _WorkspaceView.sample) await _chooseSampleCameraProfile();
      case 'replace':
        if (view == _WorkspaceView.sample && _isRepeatingSample) {
          if (!await _prepareReferenceForSample() || !mounted) return;
        }
        await _pickImage(
          view == _WorkspaceView.reference,
          replacingExisting: view == _WorkspaceView.reference,
        );
      case 'crop':
        await _cropImage(view == _WorkspaceView.reference);
      case 'saved':
        await _showSavedReferencePicker();
    }
  }

  // ── Build ─────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    if (!widget.organizationAccess
        .allows(OrganizationPermission.runInspection)) {
      return _restrictedInspectionView();
    }
    return Container(
      margin: const EdgeInsets.fromLTRB(7, 6, 7, 5),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: AppTheme.appBackground,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTheme.workspaceChromeLine),
        boxShadow: const [
          BoxShadow(
            color: Color(0x180E2A31),
            blurRadius: 8,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        children: [
          if (_pdfProofActive && _pdfReference != null)
            Expanded(
                child: PdfProofWorkspace(
              fileName: _pdfName!,
              bytes: _pdfReference!,
              profileName: _selectedPrintCondition?.displayName,
              onChooseProfile: _selectPrintProfile,
              onExit: () => setState(() => _pdfProofActive = false),
            ))
          else ...[
            _workspaceCommandBar(),
            Expanded(child: _hudWorkbench()),
            if (_calStep != 0 ||
                (_workspaceView == _WorkspaceView.comparison &&
                    (_result == null ||
                        (_comparing &&
                            (_compareStatus?.startsWith('Этап 3/4:') ??
                                false)))))
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: _activeParameterStrip(),
              ),
          ],
        ],
      ),
    );
  }

  Widget _restrictedInspectionView() {
    return Container(
      key: const ValueKey('comparison-role-restricted'),
      margin: const EdgeInsets.fromLTRB(7, 6, 7, 5),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: AppTheme.appBackground,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTheme.workspaceChromeLine),
        boxShadow: const [
          BoxShadow(
            color: Color(0x180E2A31),
            blurRadius: 8,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Container(
            padding: const EdgeInsets.fromLTRB(22, 24, 22, 22),
            decoration: BoxDecoration(
              color: AppTheme.surface,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: AppTheme.line),
              boxShadow: AppTheme.shadowSubtle,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 54,
                  height: 54,
                  decoration: const BoxDecoration(
                    color: Color(0xFFE3F1F2),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.forum_outlined,
                    color: Color(0xFF1F747A),
                    size: 27,
                  ),
                ),
                const SizedBox(height: 15),
                const Text(
                  'Проверку выполняет производственная команда',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w900,
                    color: AppTheme.graphite,
                  ),
                ),
                const SizedBox(height: 9),
                Text(
                  'Заказчик не загружает эталоны и не запускает сравнение. '
                  'В чате работы доступны только сообщения и файлы, которые '
                  'представитель заказчика со стороны компании отправил ему.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.45,
                    color: Colors.blueGrey.shade700,
                  ),
                ),
                if (widget.onNavigate != null) ...[
                  const SizedBox(height: 18),
                  FilledButton.icon(
                    key: const ValueKey('comparison-open-chat'),
                    onPressed: () => widget.onNavigate!(2),
                    icon: const Icon(Icons.chat_bubble_outline, size: 18),
                    label: const Text('Перейти в чат'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _resetComparison() {
    setState(() {
      _repeatSample = null;
      _workspaceView = _WorkspaceView.reference;
      _refImg = null;
      _refCropApplied = false;
      _refImgSize = null;
      _cmpImg = null;
      _cmpCropApplied = false;
      _cmpImgSize = null;
      _refAligned = null;
      _cmpAligned = null;
      _recognitionAlignedSample = null;
      _layoutProfile = null;
      _refAnchorPts = null;
      _cmpAnchorPts = null;
      _calStep = 0;
      _tempRefPts = [];
      _tempCmpPts = [];
      _savedRefLabel = null;
      _activeReferenceId = null;
      _referenceReplacementBackup = null;
      _clearComputedResultState();
      _resetZoomControllers();
    });
  }

  Widget _workspaceCommandBar() {
    return LayoutBuilder(
      builder: (context, _) {
        return DecoratedBox(
          key: const ValueKey('workspace-command-bar'),
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: [Color(0xFF223238), Color(0xFF30464D)],
            ),
            border: Border(
              bottom: BorderSide(color: Color(0xFF568087)),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: SizedBox(
              height: 38,
              child: Row(
                children: [
                  if (widget.onBackToWorks != null) ...[
                    IconButton(
                      key: const ValueKey('back-to-works'),
                      tooltip: widget.backTooltip,
                      onPressed: _finishInspection,
                      style: _workspaceIconButtonStyle(),
                      icon: const Icon(Icons.arrow_back_rounded, size: 18),
                    ),
                    const SizedBox(width: 4),
                  ],
                  Expanded(child: _workspaceModeSelector()),
                  const SizedBox(width: 5),
                  if (widget.onNavigate != null) ...[
                    if (widget.canOpenChat)
                      _workspaceAppTool(
                        key: const ValueKey('comparison-open-chat-action'),
                        icon: Icons.chat_bubble_outline_rounded,
                        tooltip: 'Чат',
                        onTap: () => widget.onNavigate!(2),
                      ),
                    _workspaceAppTool(
                      key: const ValueKey('comparison-open-settings-action'),
                      icon: Icons.tune_rounded,
                      tooltip: 'Настройки',
                      onTap: () => widget.onNavigate!(3),
                    ),
                  ],
                  IconButton(
                    key: const ValueKey('comparison-next-sample'),
                    tooltip: 'Следующий образец',
                    onPressed: _result != null && _canStartNextSample
                        ? _startNextSample
                        : null,
                    style: _workspaceIconButtonStyle(
                      disabledForegroundColor: const Color(0xFFA9BEC3),
                    ),
                    icon: const Icon(Icons.arrow_forward_rounded, size: 18),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _workspaceModeSelector() {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Expanded(
          child: _workspaceModeButton(
            _WorkspaceView.reference,
            'Эталон',
          ),
        ),
        const SizedBox(width: 3),
        Expanded(
          child: _workspaceModeButton(
            _WorkspaceView.sample,
            'Образец',
          ),
        ),
        const SizedBox(width: 3),
        Expanded(
          child: _workspaceModeButton(
            _WorkspaceView.comparison,
            'Сравнение',
          ),
        ),
      ],
    );
  }

  Widget _workspaceModeButton(
    _WorkspaceView view,
    String label,
  ) {
    final selected = _workspaceView == view;
    final calibrationView = _calStep == 1
        ? _WorkspaceView.reference
        : _calStep == 2 || _calStep == 3
            ? _WorkspaceView.sample
            : null;
    final enabled = _calStep == 0 || calibrationView == view;
    final menuEnabled = _calStep == 0 && !_comparing && !_imageBusy;
    final sampleEntry =
        view == _WorkspaceView.sample ? _currentSampleMenuEntry : null;
    return Tooltip(
      message: label,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        height: 36,
        decoration: BoxDecoration(
          color: selected ? const Color(0xA34D747A) : const Color(0x38394F55),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? const Color(0xFF86B5BA) : const Color(0x70677F84),
          ),
          boxShadow: [
            const BoxShadow(
              color: Color(0x660C171A),
              blurRadius: 5,
              offset: Offset(0, 3),
            ),
            if (selected)
              const BoxShadow(
                color: Color(0x335EC5CC),
                blurRadius: 7,
              ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Row(
          children: [
            Expanded(
              child: InkWell(
                key: ValueKey('workspace-mode-${view.name}'),
                onTap: enabled ? () => _selectWorkspace(view) : null,
                child: Center(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                      color: enabled
                          ? selected
                              ? const Color(0xFFF3FBFC)
                              : const Color(0xFFD1DEE1)
                          : const Color(0xFF7F9298),
                      shadows: const [
                        Shadow(color: Color(0x88000000), blurRadius: 3),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (view == _WorkspaceView.comparison)
              _workspaceOverflowMenu()
            else
              SizedBox(
                width: 26,
                child: PopupMenuButton<String>(
                  key: ValueKey('workspace-mode-${view.name}-menu'),
                  tooltip: 'Действия: $label',
                  enabled: menuEnabled,
                  padding: EdgeInsets.zero,
                  color: const Color(0xFFF7FAFC),
                  onSelected: (value) => _handleModeMenu(view, value),
                  itemBuilder: (context) => [
                    PopupMenuItem(
                      value: 'replace',
                      child: Text(
                        view == _WorkspaceView.reference
                            ? 'Другой эталон'
                            : 'Другой образец',
                      ),
                    ),
                    PopupMenuItem(
                      value: 'crop',
                      enabled: view == _WorkspaceView.reference
                          ? _refImg != null
                          : _cmpImg != null,
                      child: const Text('Изменить рамку'),
                    ),
                    if (_pdfProofEnabled && view == _WorkspaceView.reference)
                      PopupMenuItem(
                        key: const ValueKey('reference-menu-pdf'),
                        value: 'pdfReference',
                        enabled: _canOpenPdfProof && !_pdfPicking,
                        child: const Text('Загрузить PDF-эталон'),
                      ),
                    if (_pdfProofEnabled && view == _WorkspaceView.sample)
                      PopupMenuItem(
                        key: const ValueKey('sample-menu-pdf-proof'),
                        value: 'pdfProof',
                        enabled: _canOpenPdfProof && !_pdfPicking,
                        child: const Text('Цветопроба PDF'),
                      ),
                    if (view == _WorkspaceView.sample)
                      PopupMenuItem(
                        key: const ValueKey('sample-menu-camera-profile'),
                        value: 'cameraProfile',
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('Сменить профиль камеры'),
                            Text(
                              _cameraCalibrationProfile?.name ?? 'Без профиля',
                              style: const TextStyle(
                                  fontSize: 11, color: Colors.grey),
                            ),
                          ],
                        ),
                      ),
                    if (sampleEntry != null &&
                        ((_isInspectionSpecialist &&
                                sampleEntry.attempts.isNotEmpty) ||
                            _canDecidePersonalSample(sampleEntry))) ...[
                      const PopupMenuDivider(),
                      PopupMenuItem<String>(
                        enabled: false,
                        child: Text(
                            'Действия с образцом №${sampleEntry.sampleNo}'),
                      ),
                      if (sampleEntry.attempts.isNotEmpty ||
                          _canDecidePersonalSample(sampleEntry))
                        PopupMenuItem(
                          key: const ValueKey('sample-menu-retry'),
                          value: 'sample-retry',
                          enabled: _canPrepareSampleRetry,
                          child: const Text('Проверить ещё раз'),
                        ),
                      for (final decision
                          in _sampleDecisionActions(sampleEntry))
                        PopupMenuItem(
                          key: ValueKey('sample-menu-${decision.name}'),
                          value:
                              decision == ProductionInspectionDecision.approved
                                  ? 'sample-approve'
                                  : 'sample-block',
                          enabled: !_productionDecisionBusy && !_comparing,
                          child: Text(
                              decision == ProductionInspectionDecision.approved
                                  ? 'Допустить'
                                  : 'Заблокировать'),
                        ),
                    ],
                    if (view == _WorkspaceView.reference) ...[
                      const PopupMenuDivider(),
                      const PopupMenuItem(
                        value: 'saved',
                        child: Text('Выбрать сохранённый'),
                      ),
                    ],
                  ],
                  child: const Center(
                    child: Icon(
                      Icons.more_horiz_rounded,
                      size: 19,
                      color: Color(0xFFD1DEE1),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  ButtonStyle _workspaceIconButtonStyle({Color? disabledForegroundColor}) {
    return IconButton.styleFrom(
      foregroundColor: const Color(0xFFD5E2E5),
      disabledForegroundColor: disabledForegroundColor,
      minimumSize: const Size(38, 38),
      maximumSize: const Size(38, 38),
      backgroundColor: const Color(0x4D394F55),
      side: const BorderSide(color: Color(0x70677F84)),
      shadowColor: const Color(0xAA0C171A),
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    );
  }

  Widget _workspaceAppTool({
    required Key key,
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: IconButton(
        key: key,
        onPressed: onTap,
        style: _workspaceIconButtonStyle(),
        icon: Icon(icon, size: 19),
      ),
    );
  }

  Widget _workspaceOverflowMenu() {
    final hasResult = _result != null;
    final showShortProtocol =
        widget.organizationAccess.organizationId == null && hasResult;
    return SizedBox(
      width: 26,
      height: 36,
      child: PopupMenuButton<String>(
        key: const ValueKey('workspace-mode-comparison-menu'),
        tooltip: 'Ещё',
        padding: EdgeInsets.zero,
        color: const Color(0xFFF7FAFC),
        icon: const Icon(
          Icons.more_horiz_rounded,
          size: 19,
          color: Color(0xFFD5E2E5),
        ),
        onSelected: _handleWorkspaceMenu,
        itemBuilder: (context) => hasResult
            ? [
                if (widget.onOpenPersonalChecks != null)
                  const PopupMenuItem(
                      value: 'personalLibrary',
                      child: Text('Проверки и архив')),
                const PopupMenuItem(
                  value: 'data',
                  child: Text('Результат и параметры'),
                ),
                const PopupMenuItem(
                  value: 'steps',
                  child: Text('Все этапы'),
                ),
                PopupMenuItem(
                  key: const ValueKey('comparison-menu-ai'),
                  value: 'ai',
                  enabled: _canRunAiAnalysis,
                  child: const Text('Запустить проверку AI'),
                ),
                if (showShortProtocol)
                  const PopupMenuItem(
                    value: 'shortProtocol',
                    child: Text('Краткий протокол'),
                  ),
                const PopupMenuDivider(),
                const PopupMenuItem(
                  key: ValueKey('comparison-finish'),
                  value: 'finish',
                  child: Text('Завершить проверку'),
                ),
                const PopupMenuDivider(),
                const PopupMenuItem(
                  value: 'new',
                  child: Text('Начать заново'),
                ),
              ]
            : [
                if (widget.onOpenPersonalChecks != null)
                  const PopupMenuItem(
                      value: 'personalLibrary',
                      child: Text('Проверки и архив')),
                const PopupMenuItem(
                  value: 'steps',
                  child: Text('Все этапы'),
                ),
                const PopupMenuItem(
                  value: 'data',
                  child: Text('Данные и параметры'),
                ),
                const PopupMenuItem(
                  value: 'savedReference',
                  child: Text('Выбрать сохранённый эталон'),
                ),
                const PopupMenuDivider(),
                const PopupMenuItem(
                  value: 'new',
                  child: Text('Начать заново'),
                ),
              ],
      ),
    );
  }

  Future<void> _handleWorkspaceMenu(String value) async {
    if (value == 'personalLibrary') {
      await widget.onOpenPersonalChecks?.call();
      await _loadPersonalCloudProtocols();
      return;
    }
    switch (value) {
      case 'steps':
        _showWorkflowSheet();
      case 'data':
        _showInspectorSheet();
      case 'savedReference':
        await _showSavedReferencePicker();
      case 'ai':
        await _runAiAnalysis();
      case 'shortProtocol':
        await _showPersonalShortProtocol();
      case 'finish':
        _finishInspection();
      case 'new':
        if (await _confirmLeaveDraft()) _resetComparison();
    }
  }

  Widget _hudWorkbench() {
    return LayoutBuilder(
      builder: (context, constraints) {
        return Stack(
          children: [
            Positioned.fill(
              child: Scrollbar(
                controller: _workspaceScrollCtrl,
                thumbVisibility: true,
                child: SingleChildScrollView(
                  controller: _workspaceScrollCtrl,
                  padding: const EdgeInsets.all(12),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: max(0, constraints.maxHeight - 24),
                    ),
                    child: _workspaceBody(),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  _WorkflowAction _currentWorkflowAction(List<_WorkflowAction> actions) {
    for (final action in actions) {
      if (action.active || action.busy) return action;
    }
    if (_result != null) return actions[6];
    for (final action in actions) {
      if (!action.done && action.onTap != null) return action;
    }
    return actions.last;
  }

  Widget _activeStatusHud({required double maxWidth}) {
    final narrow = maxWidth < 620;
    final width = narrow ? min(148.0, (maxWidth - 30) * 0.46) : 230.0;
    final result = _result;
    final status = result == null
        ? _canStartCompareAction
            ? 'ГОТОВО К СРАВНЕНИЮ'
            : 'ПОДГОТОВКА'
        : !_exactDeltaEReady
            ? 'ПРЕДВАРИТЕЛЬНО'
            : _shortStatus(result.score).toUpperCase();
    final statusColor = result == null
        ? _hudGreen
        : !_exactDeltaEReady
            ? _hudWarning
            : _displayScorePasses(result.score)
                ? _hudGreen
                : _hudError;
    Widget line(
      String keyLabel,
      String value,
      Color color, {
      bool uppercase = true,
      double top = 5,
    }) {
      return Padding(
        padding: EdgeInsets.only(top: top),
        child: Tooltip(
          message: value,
          child: PixelText(
            key: ValueKey('active-status-value-$keyLabel'),
            text: value,
            color: color,
            pixelSize: 1.5,
            uppercase: uppercase,
          ),
        ),
      );
    }

    List<Widget> densityLines(
      String keyPrefix,
      String title,
      OpticalDensityMeasurement density,
    ) {
      return [
        line('$keyPrefix-title', title, _hudGreen, top: 8),
        line(
          '$keyPrefix-c',
          'Dc=${_fmtDensity(density.cyan)}',
          _hudGreenSecondary,
          uppercase: false,
          top: 4,
        ),
        line(
          '$keyPrefix-m',
          'Dm=${_fmtDensity(density.magenta)}',
          _hudGreenSecondary,
          uppercase: false,
          top: 4,
        ),
        line(
          '$keyPrefix-y',
          'Dy=${_fmtDensity(density.yellow)}',
          _hudGreenSecondary,
          uppercase: false,
          top: 4,
        ),
        line(
          '$keyPrefix-k',
          'Dk=${_fmtDensity(density.black)}',
          _hudGreenSecondary,
          uppercase: false,
          top: 4,
        ),
      ];
    }

    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: width),
      child: DecoratedBox(
        decoration: const BoxDecoration(),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 5),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: statusColor,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: statusColor.withValues(alpha: 0.55),
                          blurRadius: 8,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: PixelText(
                      key: const ValueKey('current-status-text'),
                      text: status,
                      color: statusColor,
                      pixelSize: 1.9,
                    ),
                  ),
                ],
              ),
              _profileHudSelector(
                'Профиль печати',
                _selectedPrintCondition?.displayName,
                const ValueKey('comparison-print-profile'),
                _selectPrintProfile,
              ),
              _profileHudSelector(
                'Профиль камеры',
                _cameraCalibrationProfile == null
                    ? null
                    : _cameraCalibrationProfile!.enabled &&
                            _cameraCalibrationProfile!.model != null
                        ? _cameraCalibrationProfile!.name
                        : '${_cameraCalibrationProfile!.name} (не готов)',
                const ValueKey('comparison-camera-profile'),
                _chooseSampleCameraProfile,
              ),
              if (_currentJobNumber.isNotEmpty)
                line(
                  'РАБОТА',
                  _currentJobNumber,
                  _serverInspectionHistory.any(
                    (sample) => sample.decisionStatus == 'blocked',
                  )
                      ? _hudError
                      : _hudGreen,
                ),
              if (_savedRefLabel != null && _savedRefLabel!.trim().isNotEmpty)
                line(
                  'ЭТАЛОН',
                  _referenceHudValue,
                  _hudGreenSecondary,
                ),
              if (!narrow && _currentCustomerName.isNotEmpty)
                line(
                  'ЗАКАЗЧИК',
                  _currentCustomerName,
                  _hudGreenSecondary,
                ),
              if (result != null)
                line(
                  'СХОДСТВО',
                  '${result.score.toStringAsFixed(1)}%',
                  _displayScorePasses(result.score) ? _hudGreen : _hudError,
                ),
              if (result != null &&
                  _inspectionTool == _InspectionTool.point) ...[
                if (_pointProbe == null)
                  line(
                    'point-hint',
                    _pointProbeBusy
                        ? 'ИЗМЕРЯЮ ТОЧКУ...'
                        : 'НАЖМИТЕ НА ИЗОБРАЖЕНИЕ',
                    _hudGreenSecondary,
                    top: 8,
                  )
                else ...[
                  line(
                    'point-delta',
                    '${_pointProbe!.formulaLabel}=${_pointProbe!.deltaE.toStringAsFixed(2).replaceAll('.', ',')}',
                    _pointProbe!.deltaE <= 3 ? _hudGreen : _hudError,
                    top: 8,
                  ),
                  line(
                    'point-source',
                    _pointProbe!.measurementSource.toUpperCase(),
                    _hudGreenSecondary,
                    top: 4,
                  ),
                  ...densityLines(
                    'point-reference',
                    'ЭТАЛОН',
                    _pointProbe!.refDensity,
                  ),
                  ...densityLines(
                    'point-sample',
                    'ОБРАЗЕЦ',
                    _pointProbe!.cmpDensity,
                  ),
                ],
              ] else if (result != null &&
                  _inspectionTool == _InspectionTool.loupe) ...[
                line(
                  'loupe-status',
                  _areaLoupe == null
                      ? 'ВЫДЕЛИТЕ ОБЛАСТЬ'
                      : 'УВЕЛИЧЕНИЕ ${_loupeMagnificationPercent()}%',
                  _hudGreenSecondary,
                  top: 8,
                ),
              ] else if (result != null) ...[
                line(
                  'result-difference',
                  'ОТЛИЧИЯ ${result.diffPercent.toStringAsFixed(1)}%',
                  statusColor,
                  top: 8,
                ),
                if (result.maxDeltaE != null)
                  line(
                    'result-delta-max',
                    'MAX ΔE ${result.maxDeltaE!.toStringAsFixed(1)}',
                    statusColor,
                    top: 4,
                  ),
                if (result.defectZoneCount != null)
                  line(
                    'result-zones',
                    'ЗОНЫ ${result.defectZoneCount}',
                    statusColor,
                    top: 4,
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  _WorkflowAction? _primaryScreenAction() {
    if (_result != null || _calStep != 0) return null;
    final actions = _workflowActions();
    return _currentWorkflowAction(actions);
  }

  String _screenActionLabel(_WorkflowAction action) {
    return switch (action.number) {
      '1' => 'Указать работу',
      '2' => 'Загрузить эталон',
      '3' => 'Выделить область эталона',
      '4' => _isRepeatingSample && _workspaceView == _WorkspaceView.reference
          ? 'Использовать эталон и загрузить образец'
          : 'Загрузить образец',
      '5' => 'Выделить область образца',
      '6' => 'Совместить изображения',
      '7' => 'Запустить сравнение',
      _ => action.label,
    };
  }

  Widget _sampleCameraCaption({bool completed = false}) {
    final active = _cameraCalibrationProfile;
    final name = completed
        ? (_currentProtocol?.cameraProfileName ??
            _comparisonCameraProfile?.name ??
            '')
        : (active?.enabled == true && active?.model != null
            ? active!.name
            : '');
    final label = name.trim().isEmpty ? 'Без профиля' : 'Камера: $name';
    return Tooltip(
      message: label,
      child: Text(
        label,
        key: const ValueKey('current-sample-camera'),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          fontSize: 11,
          height: 1.25,
          color: Color(0xFF9CDCE2),
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _screenActionPrompt(_WorkflowAction action) {
    final enabled = action.onTap != null && !action.busy;
    final label = action.busy ? 'Выполняется…' : _screenActionLabel(action);
    return IgnorePointer(
      child: Container(
        width: 226,
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          color: const Color(0xE3263438),
          borderRadius: BorderRadius.circular(8),
          border: Border(
            left: BorderSide(
              color: enabled ? _hudGreen : const Color(0xFF708187),
              width: 3,
            ),
          ),
          boxShadow: const [
            BoxShadow(
              color: Color(0x66000000),
              blurRadius: 12,
              offset: Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            PixelText(
              key: const ValueKey('current-sample-number'),
              text: 'ОБРАЗЕЦ $_sampleNo',
              color: _hudWarning,
              pixelSize: 1.2,
            ),
            const SizedBox(height: 6),
            _sampleCameraCaption(),
            const SizedBox(height: 6),
            const PixelText(
              text: 'СЛЕДУЮЩЕЕ ДЕЙСТВИЕ',
              color: Color(0xFF9BB0B6),
              pixelSize: 0.78,
            ),
            const SizedBox(height: 4),
            Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                height: 1.18,
                color: enabled ? Colors.white : const Color(0xFFBAC8CC),
                fontWeight: FontWeight.w800,
              ),
            ),
            if (enabled) ...[
              const SizedBox(height: 5),
              const Text(
                'Нажмите на изображение',
                style: TextStyle(
                  fontSize: 9,
                  color: Color(0xFFD7EDF2),
                  fontFamily: 'monospace',
                  letterSpacing: 0.25,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _currentSampleStatusHud({required double maxWidth}) {
    final compact = maxWidth < 620;
    final status =
        _inspectionHistoryByProtocol[_activeProtocolId]?.decisionStatus ??
            _inspectionDecision;
    final (label, color) = switch (status) {
      'approved' => ('ДОПУЩЕН', _hudGreen),
      'blocked' => ('СТОП', _hudError),
      _ => ('ПРОВЕРЕН', _hudWarning),
    };
    return Container(
      width: compact ? 150 : 212,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xD9263438),
        borderRadius: BorderRadius.circular(8),
        border: Border(left: BorderSide(color: color, width: 3)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          PixelText(
            text: 'ОБРАЗЕЦ $_sampleNo',
            color: _hudGreenSecondary,
            pixelSize: compact ? 1.35 : 1.7,
          ),
          const SizedBox(height: 6),
          _sampleCameraCaption(completed: true),
          const SizedBox(height: 6),
          PixelText(
            text: label,
            color: color,
            pixelSize: compact ? 1.2 : 1.4,
          ),
        ],
      ),
    );
  }

  Widget _activeParameterStrip() {
    final result = _result;
    final items = <String>[];
    if (_calStep == 1) {
      items.add('ЭТАЛОН ${_tempRefPts.length}/$_minAnchorPts ТОЧКИ');
    } else if (_calStep == 2 || _calStep == 3) {
      items.add('ОБРАЗЕЦ ${_tempCmpPts.length}/${_tempRefPts.length} ТОЧЕК');
    } else if (_compareStatus != null && _comparing) {
      items.add(_compareStatus!.toUpperCase());
    } else if (result != null) {
      if (_loupeDragStart != null) {
        items.add('ВЫДЕЛИТЕ ОБЛАСТЬ НА ИЗОБРАЖЕНИИ');
      } else if (_inspectionTool == _InspectionTool.point) {
        final probe = _pointProbe;
        if (probe == null) {
          items.add('НАЖМИТЕ НА ИЗОБРАЖЕНИЕ');
        } else {
          items.add('${probe.formulaLabel} ${probe.deltaE.toStringAsFixed(2)}');
          items.add(probe.measurementSource.toUpperCase());
          items.add('ЭТАЛОН ${_densityLine(probe.refDensity)}');
          items.add('ОБРАЗЕЦ ${_densityLine(probe.cmpDensity)}');
        }
      } else if (_inspectionTool == _InspectionTool.loupe) {
        final loupe = _areaLoupe;
        if (loupe == null) {
          items.add('ЗАЖМИТЕ И ПРОТЯНИТЕ ПО ИЗОБРАЖЕНИЮ');
        } else {
          items.add('УВЕЛИЧЕНИЕ ${_loupeMagnificationPercent()}%');
          items.add('ПОВТОРНОЕ НАЖАТИЕ — СБРОС');
        }
      } else {
        items.add('СХОДСТВО ${result.score.toStringAsFixed(1)}%');
        items.add('ОТЛИЧИЯ ${result.diffPercent.toStringAsFixed(1)}%');
        if (result.maxDeltaE != null) {
          items.add('MAX ΔE ${result.maxDeltaE!.toStringAsFixed(1)}');
        }
        if (result.defectZoneCount != null) {
          items.add('ЗОНЫ ${result.defectZoneCount}');
        }
        if (_areaLoupe != null ||
            (_loupeMagnificationPercent() - 100).abs() > 1) {
          items.add('УВЕЛИЧЕНИЕ ${_loupeMagnificationPercent()}%');
        }
      }
    } else {
      switch (_workspaceView) {
        case _WorkspaceView.reference:
          items.add(_refImg == null ? 'ЭТАЛОН НЕ ЗАГРУЖЕН' : 'ЭТАЛОН ГОТОВ');
        case _WorkspaceView.sample:
          items.add(_cmpImg == null ? 'ОБРАЗЕЦ НЕ ЗАГРУЖЕН' : 'ОБРАЗЕЦ ГОТОВ');
        case _WorkspaceView.comparison:
          items.add('ОЖИДАНИЕ СРАВНЕНИЯ');
      }
    }

    return Semantics(
      label: items.join(' · '),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Wrap(
            spacing: 12,
            runSpacing: 6,
            children: [
              for (var index = 0; index < items.length; index++)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (index > 0) ...[
                      Container(
                        width: 3,
                        height: 3,
                        color: _hudGreenLabel,
                      ),
                      const SizedBox(width: 9),
                    ],
                    PixelText(
                      key: ValueKey('active-parameter-$index'),
                      text: items[index],
                      color: index == 0 ? _hudGreen : _hudGreenSecondary,
                      pixelSize: 1.35,
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _showWorkflowSheet() {
    final actions = _workflowActions();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFFF4F7F8),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (sheetContext) => SafeArea(
        top: false,
        child: FractionallySizedBox(
          heightFactor: 0.82,
          child: Column(
            children: [
              _sheetHeader('Все этапы', () => Navigator.pop(sheetContext)),
              Expanded(
                child: ListView.separated(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
                  itemCount: actions.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 6),
                  itemBuilder: (context, index) {
                    final action = actions[index];
                    return _workflowActionTile(
                      _WorkflowAction(
                        action.number,
                        action.label,
                        action.icon,
                        done: action.done,
                        active: action.active,
                        busy: action.busy,
                        onTap: action.onTap == null
                            ? null
                            : () {
                                Navigator.pop(sheetContext);
                                action.onTap!();
                              },
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showInspectorSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFFF4F7F8),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (sheetContext) => SafeArea(
        top: false,
        child: FractionallySizedBox(
          heightFactor: 0.88,
          child: Column(
            children: [
              _sheetHeader(
                'Данные и параметры',
                () => Navigator.pop(sheetContext),
              ),
              Expanded(child: _inspectorPanel(compact: true)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sheetHeader(String title, VoidCallback onClose) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 8, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
            ),
          ),
          IconButton(
            onPressed: onClose,
            tooltip: 'Закрыть',
            icon: const Icon(Icons.close),
          ),
        ],
      ),
    );
  }

  Widget _photoWithRecognition(Widget canvas) {
    return _withCanvasStatus(
      _result == null
          ? canvas
          : ComparisonSideTools(
              canvas: canvas,
              tools: (height, compact) => [
                _recognitionMode(
                    barcode: true, height: height, compact: compact),
                _recognitionMode(
                    barcode: false, height: height, compact: compact),
              ],
            ),
    );
  }

  Widget _sideTool({
    required Key key,
    required String label,
    required String tooltip,
    required IconData icon,
    required double height,
    required bool compact,
    required VoidCallback onTap,
    bool selected = false,
  }) {
    final color = selected ? const Color(0xFF195F64) : const Color(0xFFD5E2E5);
    return Tooltip(
      message: tooltip,
      child: InkWell(
        key: key,
        onTap: onTap,
        borderRadius: BorderRadius.circular(5),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          height: height,
          padding: EdgeInsets.symmetric(horizontal: compact ? 3 : 7),
          decoration: BoxDecoration(
            color: selected ? const Color(0xFFBEDDE0) : const Color(0xFF394F55),
            borderRadius: BorderRadius.circular(5),
          ),
          child: Row(
            children: [
              if (!compact) ...[
                Icon(icon, size: 15, color: color),
                const SizedBox(width: 6),
              ],
              Expanded(
                child: Text(
                  label,
                  maxLines: compact ? 2 : 1,
                  textAlign: compact ? TextAlign.center : TextAlign.start,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: compact ? 10 : 11,
                    height: 1.1,
                    fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                    color: color,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _recognitionMode({
    required bool barcode,
    required double height,
    required bool compact,
  }) {
    return _sideTool(
      key: ValueKey(barcode ? 'result-mode-barcode' : 'result-mode-ocr'),
      label: barcode ? 'Штрихкоды' : 'OCR',
      tooltip: barcode ? 'Штрихкоды и QR' : 'Распознавание текста (OCR)',
      icon: barcode ? Icons.qr_code_2 : Icons.text_fields,
      height: height,
      compact: compact,
      selected: _resultMapMode ==
          (barcode ? _ResultMapMode.barcode : _ResultMapMode.ocr),
      onTap: () {
        final mode = barcode ? _ResultMapMode.barcode : _ResultMapMode.ocr;
        setState(() {
          _inspectionTool = null;
          _pointProbe = null;
          _areaLoupe = null;
          _loupeDragStart = null;
          _loupeDraftRect = null;
        });
        unawaited(_selectResultMapMode(
            _resultMapMode == mode ? _ResultMapMode.overlay : mode));
      },
    );
  }

  bool get _recognitionModeSelected =>
      _result != null &&
      _inspectionTool == null &&
      (_resultMapMode == _ResultMapMode.barcode ||
          _resultMapMode == _ResultMapMode.ocr);

  Size? get _currentRecognitionAlignedSize =>
      identical(_recognitionAlignedSample, _cmpAligned) && _cmpAligned != null
          ? _recognitionAlignedSize
          : null;

  List<_RecognitionMark> _recognitionMarks({
    required bool reference,
    required bool comparison,
    required bool aligned,
  }) {
    if (!_recognitionModeSelected) return [];
    final source = reference ? _refImgSize : _cmpImgSize;
    if (source == null || source.isEmpty) return [];
    final target =
        !reference && aligned ? _currentRecognitionAlignedSize : null;
    if (!reference &&
        aligned &&
        (target == null || _recognitionHomography == null)) return [];
    final marks = <_RecognitionMark>[];
    void add(List<Offset> points, Color color, String label) {
      final projected = projectRecognitionCorners(points,
          sourceSize: source,
          alignedSize: target,
          homography: target == null ? null : _recognitionHomography,
          sourceScale: _recognitionSampleScale);
      if (projected.isNotEmpty) {
        marks.add((corners: projected, color: color, label: label));
      }
    }

    if (_resultMapMode == _ResultMapMode.barcode) {
      final codes = reference ? _referenceCodes : _sampleCodes;
      final other = reference ? _sampleCodes : _referenceCodes;
      final compared = comparison &&
          (_barcodeStage.status == 'OK' || _barcodeStage.status == 'Внимание');
      for (final code in codes ?? const <BarcodeResult>[]) {
        final match =
            compared && (other?.any((c) => c.value == code.value) ?? false);
        add(
            code.corners,
            !compared
                ? Colors.blueGrey
                : match
                    ? Colors.green
                    : Colors.red,
            !compared
                ? code.displayFormat
                : match
                    ? 'Совпадение 100%'
                    : 'Код отличается');
      }
    } else {
      final result = reference ? _referenceText : _sampleText;
      if (result == null || result.hasError) return [];
      final diff = _textDiff;
      final changed =
          comparison && _ocrStage.status == 'Внимание' && diff != null;
      final blocks = comparison
          ? changed
              ? OcrService.changedBlocks(
                  result, reference ? diff.missingIndices : diff.extraIndices)
              : const <OcrBlock>[]
          : result.blocks;
      for (final block in blocks) {
        final box =
            Rect.fromLTRB(block.left, block.top, block.right, block.bottom);
        if (box.isEmpty) continue;
        add(
            [box.topLeft, box.topRight, box.bottomRight, box.bottomLeft],
            changed ? Colors.red : Colors.blueGrey,
            changed ? 'Текст отличается' : '');
      }
    }
    return marks;
  }

  Widget _recognitionStatus(
      {required bool reference, required bool comparison}) {
    final barcode = _resultMapMode == _ResultMapMode.barcode;
    final stage = barcode ? _barcodeStage : _ocrStage;
    final codes = reference ? _referenceCodes : _sampleCodes;
    final text = reference ? _referenceText : _sampleText;
    final count = barcode ? codes?.length : text?.blocks.length;
    final successful = comparison && stage.status == 'OK';
    final different = comparison && stage.status == 'Внимание';
    final label = successful
        ? 'Совпадение 100%'
        : different
            ? 'Отличия · ${stage.metric}'
            : !comparison &&
                    count != null &&
                    count > 0 &&
                    (barcode || text?.hasError != true)
                ? 'Распознано: $count'
                : stage.status;
    final detail =
        !barcode && _ocrDiagnostic != null ? _ocrDiagnostic! : stage.comment;
    return Tooltip(
      message: detail,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: const Color(0xE6263438),
          borderRadius: BorderRadius.circular(5),
          border: Border.all(
              color: successful
                  ? Colors.green
                  : different
                      ? Colors.red
                      : Colors.blueGrey),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          child: Text(
            !barcode && _ocrDiagnostic != null ? '$label · $detail' : label,
            key: const ValueKey('recognition-visual-status'),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 11, color: Colors.white),
          ),
        ),
      ),
    );
  }

  Widget _recognitionLayer({
    required bool reference,
    required bool comparison,
    required bool aligned,
    required Size imageSize,
  }) {
    return IgnorePointer(
      child: CustomPaint(
        painter: _RecognitionMarksPainter(
          marks: _recognitionMarks(
              reference: reference, comparison: comparison, aligned: aligned),
          imageSize: imageSize,
        ),
      ),
    );
  }

  void _showAiDetails() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .65,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _sheetHeader('AI-анализ', () => Navigator.pop(context)),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: _aiInspectorSection(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _resultModeTools(double height, bool compact) {
    Widget mode(
      _ResultMapMode value,
      String label,
      String tooltip,
      IconData icon,
    ) {
      return _sideTool(
        key: ValueKey('result-mode-${value.name}'),
        label: label,
        tooltip: tooltip,
        icon: icon,
        height: height,
        compact: compact,
        selected:
            _inspectionTool != _InspectionTool.point && _resultMapMode == value,
        onTap: () => _selectResultMapMode(value),
      );
    }

    Widget inspectionMode({bool loupe = false}) {
      final scale = _loupeMagnificationPercent();
      final selected = loupe
          ? _loupeDragStart != null ||
              _areaLoupe != null ||
              (scale - 100).abs() > 1
          : _inspectionTool == _InspectionTool.point;
      return _sideTool(
        key: ValueKey(loupe ? 'result-loupe-control' : 'result-mode-point'),
        label: loupe ? 'Лупа $scale%' : 'Контроль точки',
        tooltip: loupe
            ? (selected ? 'Сбросить увеличение' : 'Увеличить область')
            : 'Контроль точки',
        icon: loupe ? Icons.search_rounded : Icons.gps_fixed,
        height: height,
        compact: compact,
        selected: selected,
        onTap: loupe
            ? _toggleAreaLoupeControl
            : () => _toggleInspectionTool(_InspectionTool.point),
      );
    }

    return [
      mode(
        _ResultMapMode.deltaE,
        _result?.isTrimatrix == true
            ? 'Триматрикс'
            : _exactDeltaEComputing
                ? 'ΔE · расчёт'
                : _exactDeltaEReady
                    ? 'ΔE · точно'
                    : _allows(ProductCapability.exactDeltaE)
                        ? 'ΔE цвет'
                        : 'ΔE · оценка',
        _result?.isTrimatrix == true
            ? 'Карта зон Триматрикс'
            : 'Цветовая карта Delta E',
        Icons.palette_outlined,
      ),
      mode(
        _ResultMapMode.geometry,
        'Геометрия ЧБ',
        'Геометрия чёрно-белого изображения',
        Icons.contrast,
      ),
      mode(
        _ResultMapMode.overlay,
        'Наложение',
        'Наложение эталона и образца',
        Icons.layers_outlined,
      ),
      inspectionMode(),
      AnimatedBuilder(
        animation: _resultCmpCtrl,
        builder: (context, _) => inspectionMode(loupe: true),
      ),
      _recognitionMode(barcode: true, height: height, compact: compact),
      _recognitionMode(barcode: false, height: height, compact: compact),
      _sideTool(
        key: const ValueKey('result-mode-ai'),
        label: _aiLoading ? 'AI · проверка…' : 'AI-анализ',
        tooltip: 'Просмотр AI-анализа',
        icon: Icons.auto_awesome_outlined,
        height: height,
        compact: compact,
        onTap: _showAiDetails,
      ),
    ];
  }

  void _toggleAreaLoupeControl() {
    final scale = _resultCmpCtrl.value.getMaxScaleOnAxis();
    final reset = _loupeDragStart != null ||
        _loupeDraftRect != null ||
        _areaLoupe != null ||
        (scale - 1).abs() > 0.01;
    if (reset) {
      _resultCmpCtrl.value = Matrix4.identity();
      setState(() {
        _areaLoupe = null;
        _loupeDraftRect = null;
        _loupeDragStart = null;
        _loupeImageSize = null;
      });
      return;
    }
    setState(() {
      // Offset.infinite marks the one-shot selection as armed. Pan start
      // replaces it with the first real image coordinate.
      _loupeDragStart = Offset.infinite;
      _loupeDraftRect = null;
    });
  }

  List<_WorkflowAction> _workflowActions() {
    final personal = widget.organizationAccess.organizationId == null;
    final hasJob = _hasRequiredJobContext;
    final hasRef = _refImg != null;
    final hasSample = _cmpImg != null;
    final aligned = _canRunAlignedCompare;
    // Загрузка или обрезка образца не завершает рамку эталона. Иначе при
    // подготовке файлов в обратном порядке действие «Рамка эталона» исчезало.
    final refCropDone = _refCropApplied || aligned || _result != null;
    final sampleCropDone = _cmpCropApplied || aligned || _result != null;
    return [
      _WorkflowAction(
        '1',
        personal
            ? 'Личная проверка'
            : widget.initialJob == null
                ? 'Работа и заказчик'
                : 'Работа ${_currentJobNumber.trim()}',
        Icons.assignment_outlined,
        done: hasJob,
        active: !hasJob,
        onTap: personal
            ? null
            : widget.initialJob == null
                ? _editJobNumber
                : null,
      ),
      _WorkflowAction(
        '2',
        _referenceRestorePending
            ? 'Загружаю эталон работы'
            : 'Загрузить эталон',
        Icons.upload_file,
        done: hasRef,
        active: hasJob && !hasRef && !_referenceRestorePending,
        busy: _referenceRestorePending,
        onTap: _imageBusy || _referenceRestorePending
            ? null
            : () {
                _selectWorkspace(_WorkspaceView.reference);
                _pickImage(true);
              },
      ),
      _WorkflowAction(
        '3',
        'Рамка эталона',
        Icons.crop,
        done: refCropDone,
        active: hasRef && !refCropDone,
        onTap: hasRef && !_imageBusy ? () => _cropImage(true) : null,
      ),
      _WorkflowAction(
        '4',
        'Загрузить отпечаток',
        Icons.add_a_photo_outlined,
        done: hasSample,
        active: hasRef && refCropDone && !hasSample,
        onTap: hasRef && !_imageBusy
            ? () => _openSampleStage(requestImage: true)
            : null,
      ),
      _WorkflowAction(
        '5',
        'Рамка отпечатка',
        Icons.crop,
        done: sampleCropDone,
        active: hasSample && !sampleCropDone,
        onTap: hasSample && !_imageBusy ? () => _cropImage(false) : null,
      ),
      _WorkflowAction(
        '6',
        'Совмещение',
        Icons.control_camera_outlined,
        done: aligned,
        active: hasRef && hasSample && !aligned,
        busy: _calibrating,
        onTap:
            hasRef && hasSample && !_imageBusy && !_calibrating && _calStep == 0
                ? _startCalibration
                : null,
      ),
      _WorkflowAction(
        '7',
        _result == null || widget.inspectionUnit != null
            ? 'Сравнить'
            : 'Сравнить повторно',
        Icons.compare,
        done: _result != null,
        active: _result == null && _canStartCompareAction,
        busy: _comparing,
        onTap: _canStartCompareAction &&
                !_comparing &&
                !_imageBusy &&
                (_result == null || widget.inspectionUnit == null)
            ? _runCompare
            : null,
      ),
    ];
  }

  Widget _workflowActionTile(_WorkflowAction action) {
    final enabled = action.onTap != null;
    final color = action.done
        ? AppTheme.simHigh
        : action.active
            ? AppTheme.blue
            : enabled
                ? const Color(0xFF64748B)
                : Colors.grey.shade500;
    return Tooltip(
      message: action.label,
      child: InkWell(
        onTap: action.onTap,
        borderRadius: BorderRadius.circular(8),
        child: Opacity(
          opacity:
              enabled || action.done || action.active || action.busy ? 1 : 0.62,
          child: Container(
            constraints: const BoxConstraints(minHeight: 54),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
            decoration: BoxDecoration(
              color: action.active ? Colors.white : const Color(0xFFF5F7F8),
              border: Border.all(
                color: color.withValues(alpha: action.active ? 0.95 : 0.45),
              ),
              borderRadius: BorderRadius.circular(8),
              boxShadow: action.active ? AppTheme.shadowSubtle : null,
            ),
            child: Row(
              children: [
                Container(
                  width: 24,
                  height: 24,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(7),
                    border: Border.all(color: Colors.white70),
                  ),
                  child: action.busy
                      ? const SizedBox(
                          width: 12,
                          height: 12,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.8,
                            color: Colors.white,
                          ),
                        )
                      : action.done
                          ? const Icon(
                              Icons.check,
                              size: 15,
                              color: Colors.white,
                            )
                          : Text(
                              action.number,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        action.label,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10.5,
                          height: 1.15,
                          color: enabled || action.done
                              ? Colors.black87
                              : Colors.black45,
                          fontWeight: action.active || action.done
                              ? FontWeight.w800
                              : FontWeight.w600,
                        ),
                      ),
                      if (action.active)
                        const Padding(
                          padding: EdgeInsets.only(top: 2),
                          child: Text(
                            'Следующий шаг',
                            style: TextStyle(
                              fontSize: 8.5,
                              color: AppTheme.blue,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Icon(action.icon, size: 16, color: color),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _selectWorkspace(_WorkspaceView view) {
    final calibrationView = _calStep == 1
        ? _WorkspaceView.reference
        : _calStep == 2 || _calStep == 3
            ? _WorkspaceView.sample
            : null;
    if (calibrationView != null && calibrationView != view) return;
    if (view == _WorkspaceView.sample &&
        _refImg != null &&
        (_isRepeatingSample || !_currentReferenceIsStored)) {
      unawaited(_openSampleStage());
      return;
    }
    setState(() {
      _workspaceView = view;
      if (view == _WorkspaceView.comparison) _inspectionTool = null;
    });
  }

  Widget _workspaceBody() {
    if (_calStep != 0) return _calibrationWorkbench();
    return switch (_workspaceView) {
      _WorkspaceView.reference => _photoWithRecognition(_referenceWorkspace()),
      _WorkspaceView.sample => _photoWithRecognition(_sampleWorkspace()),
      _WorkspaceView.comparison => _comparisonStage(),
    };
  }

  Widget _withCanvasStatus(Widget canvas) {
    return LayoutBuilder(
      builder: (context, constraints) => ClipRect(
        child: Stack(
          children: [
            canvas,
            Positioned(
              top: 0,
              left: 0,
              bottom: 0,
              child: Align(
                alignment: Alignment.topLeft,
                child: SingleChildScrollView(
                  primary: false,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _activeStatusHud(maxWidth: constraints.maxWidth),
                      if (_calStep == 0 && _result != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 5),
                          child: _currentSampleStatusHud(
                              maxWidth: constraints.maxWidth),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _referenceWorkspace() {
    return _stagePanel(
      title: 'Эталон',
      subtitle: _currentReferenceIsStored
          ? 'Сохранён: $_savedRefLabel'
          : _savedRefLabel != null
              ? 'Готов к сохранению: $_savedRefLabel'
              : (_refImg == null ? 'Загрузите цифровой файл' : 'Эталон готов'),
      bytes: _refImg,
      transformationController: _refAlignCtrl,
      onOpen: _refImg != null ? () => _openFullScreen(_refImg!) : null,
    );
  }

  Widget _sampleWorkspace() {
    return _stagePanel(
      title: 'Образец',
      subtitle: _cmpImg == null
          ? 'Снимите или загрузите проверяемую распечатку'
          : 'Основная зона анализа',
      bytes: _cmpAligned ?? _cmpImg,
      transformationController: _cmpAlignCtrl,
      onOpen: _cmpImg != null
          ? () => _openFullScreen(_cmpAligned ?? _cmpImg!)
          : null,
    );
  }

  Widget _stagePanel({
    required String title,
    required String subtitle,
    required Uint8List? bytes,
    required TransformationController transformationController,
    VoidCallback? onOpen,
  }) {
    const ratio = 16 / 9;
    final busy = _stacking || _imageBusy;
    final busyLabel = _stacking ? 'Объединение снимков...' : _imageBusyLabel;
    final action = _primaryScreenAction();
    final actionTap = action?.busy == false ? action?.onTap : null;
    return Semantics(
      label: '$title. $subtitle',
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: AspectRatio(
          aspectRatio: ratio,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: AppTheme.canvas,
              border: Border.all(color: const Color(0xFF69757A)),
            ),
            child: busy
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const CircularProgressIndicator(
                          color: Color(0xFF75DEE8),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          busyLabel,
                          style: const TextStyle(
                            fontSize: 11,
                            color: Color(0xFF9FB3BC),
                          ),
                        ),
                      ],
                    ),
                  )
                : Stack(
                    fit: StackFit.expand,
                    children: [
                      if (bytes == null)
                        const WorkspacePhotoBackground()
                      else
                        ClipRect(
                          child: InteractiveViewer(
                            transformationController: transformationController,
                            boundaryMargin: const EdgeInsets.all(80),
                            minScale: 0.5,
                            maxScale: 10.0,
                            panEnabled: _ctrlHeld,
                            scaleEnabled: _ctrlHeld,
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                _uiImage(bytes, fit: BoxFit.contain),
                                if (_recognitionModeSelected)
                                  _recognitionLayer(
                                    reference: _workspaceView ==
                                        _WorkspaceView.reference,
                                    comparison: false,
                                    aligned: _workspaceView ==
                                            _WorkspaceView.sample &&
                                        _cmpAligned != null,
                                    imageSize: _workspaceView ==
                                            _WorkspaceView.reference
                                        ? _refImgSize ?? Size.zero
                                        : (_cmpAligned != null
                                                ? _currentRecognitionAlignedSize
                                                : _cmpImgSize) ??
                                            Size.zero,
                                  ),
                              ],
                            ),
                          ),
                        ),
                      if (_recognitionModeSelected)
                        Positioned(
                          top: 8,
                          right: 8,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 250),
                            child: _recognitionStatus(
                              reference:
                                  _workspaceView == _WorkspaceView.reference,
                              comparison: false,
                            ),
                          ),
                        ),
                      if (action != null)
                        Positioned.fill(
                          child: Semantics(
                            button: true,
                            label: _screenActionLabel(action),
                            child: InkWell(
                              key: const ValueKey('workspace-primary-action'),
                              onTap: actionTap,
                              onDoubleTap: onOpen,
                              child: const SizedBox.expand(),
                            ),
                          ),
                        )
                      else if (onOpen != null)
                        Positioned.fill(
                          child: GestureDetector(onDoubleTap: onOpen),
                        ),
                      if (action != null)
                        Positioned(
                          top: 12,
                          right: 12,
                          child: _screenActionPrompt(action),
                        ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  Widget _comparisonStage() {
    final r = _result;
    final action = _primaryScreenAction();
    final actionTap = action?.busy == false ? action?.onTap : null;
    return LayoutBuilder(
      builder: (context, constraints) {
        final availableWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        final viewportHeight =
            constraints.minHeight.isFinite ? constraints.minHeight : 0.0;
        final visibleEntries = _sampleLedgerEntries(
          CheckHistoryService.checks.value,
        );
        final showLedger =
            r != null || (visibleEntries.isNotEmpty && !_comparing);
        final ledgerHeight =
            showLedger ? _sampleLedgerHeight(visibleEntries.length) : 0.0;
        final chromeHeight = r == null ? 0.0 : 34.0;
        final naturalHeight = availableWidth * 9 / 16 + chromeHeight;
        final stageHeight = max(viewportHeight - ledgerHeight, naturalHeight);

        final stage = SizedBox(
          width: double.infinity,
          height: stageHeight,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: AppTheme.appBackground,
                border: Border.all(color: AppTheme.line),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (r != null) ...[
                    if (_currentProtocol != null)
                      Align(
                        alignment: Alignment.centerRight,
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          if (_currentProtocol!.isExplicitlySaved)
                            IconButton(
                                tooltip: 'Скачать проверку (ZIP)',
                                onPressed: _archiveBusy
                                    ? null
                                    : _downloadCurrentArchive,
                                icon: const Icon(Icons.download_outlined,
                                    size: 16)),
                          TextButton.icon(
                            key: const ValueKey('save-check-archive'),
                            onPressed: _archiveBusy ||
                                    _comparing ||
                                    _exactDeltaEComputing ||
                                    _currentProtocol!.isDiscarded ||
                                    (_currentProtocol!.isExplicitlySaved &&
                                        !_currentProtocol!.archiveUploadPending)
                                ? null
                                : _saveCurrentArchive,
                            icon: const Icon(Icons.save_outlined, size: 16),
                            label: Text(_currentProtocol!.archiveUploadPending
                                ? 'Повторить отправку'
                                : _currentProtocol!.isExplicitlySaved
                                    ? 'Сохранено'
                                    : 'Сохранить проверку'),
                          ),
                        ]),
                      ),
                    Expanded(
                      child: _withCanvasStatus(ComparisonSideTools(
                        canvas: _resultMapOverlay(r),
                        tools: _resultModeTools,
                      )),
                    ),
                    Container(
                      height: 34,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      decoration: const BoxDecoration(
                        color: AppTheme.workspaceChrome,
                        border: Border(
                          top: BorderSide(
                            color: AppTheme.workspaceChromeLine,
                          ),
                        ),
                      ),
                      child: Row(
                        children: [
                          const Text('Эталон', style: TextStyle(fontSize: 9)),
                          Expanded(
                            child: SliderTheme(
                              data: SliderTheme.of(context).copyWith(
                                trackHeight: 2,
                                thumbShape: const RoundSliderThumbShape(
                                  enabledThumbRadius: 7,
                                ),
                                overlayShape: SliderComponentShape.noOverlay,
                              ),
                              child: Slider(
                                value: _diffSlider,
                                onChanged: (v) =>
                                    setState(() => _diffSlider = v),
                                activeColor: AppTheme.blue,
                              ),
                            ),
                          ),
                          Text(
                            _inspectionTool == _InspectionTool.point ||
                                    (_resultMapMode == _ResultMapMode.overlay ||
                                        _recognitionModeSelected)
                                ? 'Образец'
                                : 'Образец + карта',
                            style: const TextStyle(fontSize: 9),
                          ),
                        ],
                      ),
                    ),
                  ] else if (_comparing)
                    const Expanded(
                      child: Center(
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  else ...[
                    Expanded(
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (_refImg == null && _cmpImg == null)
                            const WorkspacePhotoBackground()
                          else
                            const ColoredBox(color: AppTheme.canvas),
                          if (action != null)
                            Positioned.fill(
                              child: Semantics(
                                button: true,
                                label: _screenActionLabel(action),
                                child: InkWell(
                                  key: const ValueKey(
                                    'workspace-primary-action',
                                  ),
                                  onTap: actionTap,
                                  child: const SizedBox.expand(),
                                ),
                              ),
                            ),
                          if (action != null)
                            Positioned(
                              top: 12,
                              right: 12,
                              child: _screenActionPrompt(action),
                            ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );

        final canvas = r == null ? _withCanvasStatus(stage) : stage;
        if (!showLedger) return canvas;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [canvas, _sampleCheckLedger()],
        );
      },
    );
  }

  bool _hasPendingPersonalProtocol(String id) =>
      _personalPendingProtocols.any((p) => p.id == id) ||
      CheckHistoryService.forScope(ownerUserId: widget.historyOwnerId)
          .any((p) => p.id == id && p.localSummary && p.cloudLocation.isEmpty);

  Widget _archiveLedgerCell(CheckProtocol? protocol) {
    final status = _personalCloudStatus(protocol);
    if (protocol == null ||
        (!protocol.isDraft && !protocol.archiveUploadPending) ||
        protocol.ownerUserId != widget.historyOwnerId) {
      return _sampleLedgerCell(status, flex: 5);
    }
    return Expanded(
        flex: 5,
        child: InkWell(
          onTap: _archiveBusy
              ? null
              : () async {
                  try {
                    if (protocol.isDraft) {
                      final settings = await StorageSettingsService.load(
                          scope: widget.storageSettingsScope);
                      await _archiveProtocol(protocol, settings);
                    } else {
                      await _sendExplicitArchive(protocol);
                    }
                  } catch (error) {
                    if (mounted)
                      await xpDlg(
                          context, 'Проверка не сохранена', error.toString());
                  }
                },
          child: Tooltip(
            message:
                protocol.isDraft ? 'Сохранить проверку' : 'Повторить отправку',
            child: Text(status,
                style: const TextStyle(
                    fontSize: 10, decoration: TextDecoration.underline)),
          ),
        ));
  }

  String _personalCloudStatus(CheckProtocol? protocol) {
    if (protocol?.isDraft == true) return 'Черновик';
    if (protocol?.isDiscarded == true) return 'Не сохранён';
    if (protocol?.archiveUploadPending == true) return 'Ожидает отправки';
    if (protocol?.isExplicitlySaved == true) {
      return protocol!.cloudLocation.isEmpty
          ? 'На устройстве ✓'
          : '${protocol.cloudLocation} ✓';
    }
    if (widget.organizationAccess.organizationId != null) {
      if (protocol == null) return 'Нет сведений';
      if (protocol.organizationUploadPending) return 'Ожидает отправки';
      return protocol.cloudLocation.isEmpty
          ? 'Нет сведений'
          : '${protocol.cloudLocation} ✓';
    }
    if (protocol == null) return 'На устройстве';
    final status = _cloudSaveState[protocol.id];
    if (_hasPendingPersonalProtocol(protocol.id)) {
      return status == 'Отправляется…' || status == 'Ошибка отправки'
          ? status!
          : 'На устройстве';
    }
    final uploaded = protocol.cloudLocation.isNotEmpty ||
        _personalCloudProtocols
            .any((p) => p.id == protocol.id && p.revision >= protocol.revision);
    // An older success label must not leak onto a newly revised row.
    if (status == 'Google Drive ✓' && !uploaded) return 'На устройстве';
    return status ?? (uploaded ? 'Google Drive ✓' : 'На устройстве');
  }

  List<CheckProtocol> _protocolsForCurrentJob(
    List<CheckProtocol> protocols,
  ) {
    final merged = {
      for (final p in _personalCloudProtocols) p.id: p,
      for (final p in _personalPendingProtocols) p.id: p
    };
    for (final p in protocols) {
      if (!p.localSummary || !merged.containsKey(p.id)) merged[p.id] = p;
    }
    protocols = merged.values.toList();
    final organizationId = widget.organizationAccess.organizationId ?? '';
    final jobId = _currentJobId;
    final jobNumber = _currentJobNumber;
    final list = protocols.where((protocol) {
      if (protocol.archived) return false;
      final sameScope = organizationId.isNotEmpty
          ? protocol.organizationId == organizationId
          : protocol.organizationId.isEmpty &&
              protocol.ownerUserId == widget.historyOwnerId;
      if (!sameScope) return false;
      if (jobNumber.isEmpty) return protocol.jobId == jobId;
      return protocol.jobId == jobId || protocol.jobNumber == jobNumber;
    }).toList();
    final result = _result;
    final current = _currentProtocol ??
        (result == null ? null : _currentProtocolForSharing(result));
    if (current != null && !current.archived) {
      list.removeWhere((p) => p.id == current.id);
      list.add(current);
    }
    list.sort((a, b) {
      final bySample = b.sampleNo.compareTo(a.sampleNo);
      return bySample != 0 ? bySample : b.createdAt.compareTo(a.createdAt);
    });
    return list;
  }

  List<_SampleLedgerEntry> _sampleLedgerEntries(
    List<CheckProtocol> protocols,
  ) {
    final localProtocols = _protocolsForCurrentJob(protocols);
    final localById = {
      for (final protocol in localProtocols)
        (protocol.ownerUserId, protocol.id): protocol
    };
    final serverGroups = <String, List<ProductionInspectionHistoryItem>>{};
    for (final item in _serverInspectionHistory) {
      final key = '${item.batchNumber}:${item.unitNumber}:'
          '${item.inspectionNumber}';
      serverGroups.putIfAbsent(key, () => []).add(item);
    }
    final chronological = serverGroups.entries.toList()
      ..forEach(
        (entry) => entry.value.sort(
          (a, b) => a.attemptNumber.compareTo(b.attemptNumber),
        ),
      )
      ..sort(
        (a, b) =>
            a.value.first.attemptedAt.compareTo(b.value.first.attemptedAt),
      );

    final representedProtocols = <String>{};
    final entries = <_SampleLedgerEntry>[];
    for (final indexed in chronological.indexed) {
      final attempts = indexed.$2.value;
      final latest = attempts.last;
      final protocol =
          localById[(latest.protocolOwnerUserId, latest.protocolId)] ??
              _serverSampleProtocols[(
                latest.protocolOwnerUserId,
                latest.protocolId
              )];
      representedProtocols
          .addAll(attempts.map((attempt) => attempt.protocolId));
      entries.add((
        sampleNo: latest.sampleNumber ?? indexed.$1 + 1,
        key: 'server-${indexed.$2.key}',
        protocol: protocol,
        attempts: attempts,
      ));
    }

    for (final protocol in localProtocols) {
      if (representedProtocols.contains(protocol.id)) continue;
      entries.add((
        sampleNo: protocol.sampleNo,
        key: 'local-${protocol.id}',
        protocol: protocol,
        attempts: const [],
      ));
    }
    entries.sort((a, b) {
      final bySample = b.sampleNo.compareTo(a.sampleNo);
      if (bySample != 0) return bySample;
      return _sampleLedgerCreatedAt(b).compareTo(_sampleLedgerCreatedAt(a));
    });
    return entries;
  }

  DateTime _sampleLedgerCreatedAt(_SampleLedgerEntry entry) =>
      entry.attempts.isNotEmpty
          ? entry.attempts.last.attemptedAt
          : entry.protocol!.createdAt;

  double _sampleLedgerScore(_SampleLedgerEntry entry) =>
      entry.attempts.isNotEmpty
          ? entry.attempts.last.score
          : entry.protocol!.score;

  String _sampleLedgerDecision(_SampleLedgerEntry entry) =>
      entry.attempts.isNotEmpty
          ? entry.attempts.last.decisionStatus
          : _resolvedProtocolDecision(entry.protocol!);

  String _inspectionDecisionLabel(String decision) => switch (decision) {
        'approved' => 'Допущен',
        'blocked' => 'Заблокирован',
        _ => '',
      };

  Color _inspectionDecisionColor(String decision) => switch (decision) {
        'approved' => const Color(0xFF5BE681),
        'blocked' => const Color(0xFFFF6268),
        _ => const Color(0xFF9EB0B5),
      };

  String _resolvedProtocolDecision(CheckProtocol protocol) {
    final localDecision = protocol.inspectionDecision;
    if (localDecision == 'approved' || localDecision == 'blocked') {
      return localDecision!;
    }
    return _inspectionHistoryByProtocol[protocol.id]?.decisionStatus ??
        localDecision ??
        'pending';
  }

  String _protocolTime(DateTime value) {
    final local = value.toLocal();
    return '${local.hour.toString().padLeft(2, '0')}:'
        '${local.minute.toString().padLeft(2, '0')}';
  }

  Widget _sampleLedgerCell(
    String text, {
    required int flex,
    Color? color,
    bool bold = false,
    TextAlign align = TextAlign.left,
  }) {
    return Expanded(
      flex: flex,
      child: Tooltip(
        message: text,
        child: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: align,
          style: TextStyle(
            fontSize: 10,
            color: color ?? const Color(0xFFD8E4E8),
            fontWeight: bold ? FontWeight.w800 : FontWeight.w600,
          ),
        ),
      ),
    );
  }

  double _sampleLedgerHeight(int rowCount) {
    final visibleRows = min(5, max(1, rowCount));
    return 27 + visibleRows * 31;
  }

  Widget _sampleCheckLedger() {
    return DecoratedBox(
      key: const ValueKey('sample-check-ledger'),
      decoration: const BoxDecoration(
        color: Color(0xFF202C30),
        border: Border(top: BorderSide(color: Color(0xFF4D6870))),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          const minTableWidth = 1240.0;
          return Scrollbar(
            controller: _sampleLedgerHorizontalScroll,
            thumbVisibility: constraints.maxWidth < minTableWidth,
            scrollbarOrientation: ScrollbarOrientation.bottom,
            child: SingleChildScrollView(
              controller: _sampleLedgerHorizontalScroll,
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.only(
                bottom: constraints.maxWidth < minTableWidth ? 8 : 0,
              ),
              child: SizedBox(
                width: max(minTableWidth, constraints.maxWidth),
                child: ValueListenableBuilder<List<CheckProtocol>>(
                  valueListenable: CheckHistoryService.checks,
                  builder: (context, protocols, _) {
                    final rows = _sampleLedgerEntries(protocols);
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _sampleLedgerColumns(),
                        if (rows.isEmpty)
                          const SizedBox(
                            height: 31,
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: Padding(
                                padding: EdgeInsets.symmetric(horizontal: 10),
                                child: Text(
                                  'Проверка ещё не сохранена',
                                  style: TextStyle(
                                      fontSize: 10, color: Color(0xFF9EB0B5)),
                                ),
                              ),
                            ),
                          ),
                        for (final (index, entry) in rows.indexed)
                          _sampleLedgerRow(entry, index),
                      ],
                    );
                  },
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _sampleLedgerColumns() {
    return Container(
      height: 27,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      color: const Color(0xFF2B3B40),
      child: Row(
        children: [
          _sampleLedgerCell('Эталон', flex: 5, bold: true),
          _sampleLedgerCell('Образец', flex: 3, bold: true),
          _sampleLedgerCell('Время проверки', flex: 5, bold: true),
          _sampleLedgerCell('Камера', flex: 4, bold: true),
          _sampleLedgerCell('Сходство', flex: 3, bold: true),
          _sampleLedgerCell('AI-анализ', flex: 5, bold: true),
          _sampleLedgerCell('Этап', flex: 3, bold: true),
          _sampleLedgerCell('Статус', flex: 5, bold: true),
          _sampleLedgerCell('Хранение', flex: 5, bold: true),
          _sampleLedgerCell('Работа', flex: 4, bold: true),
          _sampleLedgerCell('Заказчик', flex: 4, bold: true),
          _sampleLedgerCell('Проверок', flex: 3, bold: true),
          _sampleLedgerCell('Исполнитель', flex: 4, bold: true),
          _sampleLedgerCell('Причина', flex: 5, bold: true),
        ],
      ),
    );
  }

  Widget _sampleLedgerRow(_SampleLedgerEntry entry, int index) {
    final attempt = entry.attempts.lastOrNull;
    final expansionKey =
        '${widget.organizationAccess.organizationId}:$_currentJobId:${entry.key}';
    final expanded = _expandedSampleKey == expansionKey;
    final protocol = entry.protocol;
    final current = _activeProtocolId != null &&
        (protocol?.id == _activeProtocolId ||
            attempt?.protocolId == _activeProtocolId);
    final showAi = expanded && _expandedSampleShowsAi;
    final showProtocol = expanded && !showAi;
    final report = (current ? _aiResult : null) ?? protocol?.aiReport;
    final hasAi = report != null || protocol?.aiAnalysisPerformed == true;
    final aiBusy = current && _aiLoading;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: current
              ? const Color(0xFF28474C)
              : index.isEven
                  ? const Color(0xFF202C30)
                  : const Color(0xFF243237),
          child: Semantics(
            expanded: showProtocol,
            child: InkWell(
              key: ValueKey('sample-ledger-row-${entry.key}'),
              onTap: () => setState(() {
                _expandedSampleKey = showProtocol ? null : expansionKey;
                _expandedSampleShowsAi = false;
              }),
              child: SizedBox(
                height: 31,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Row(
                    children: [
                      _sampleLedgerCell(
                        protocol == null
                            ? '—'
                            : _protocolReferenceLabel(protocol),
                        flex: 5,
                        color: current ? _hudGreen : null,
                        bold: current,
                      ),
                      Expanded(
                        flex: 3,
                        child: Row(
                          children: [
                            _sampleLedgerCell('№${entry.sampleNo}',
                                flex: 1,
                                color: current ? _hudGreen : null,
                                bold: current),
                            Icon(
                              showProtocol
                                  ? Icons.expand_less
                                  : Icons.expand_more,
                              size: 14,
                              color: const Color(0xFFD8E4E8),
                            ),
                            const SizedBox(width: 4),
                          ],
                        ),
                      ),
                      _sampleLedgerCell(
                          _referenceDateTimeLabel(_sampleLedgerCreatedAt(entry),
                              withTitle: false),
                          flex: 5),
                      _sampleLedgerCell(
                        protocol?.cameraProfileName.trim().isNotEmpty == true
                            ? protocol!.cameraProfileName
                            : '—',
                        flex: 4,
                      ),
                      _sampleLedgerCell(
                          protocol?.localSummary == true
                              ? '—'
                              : '${_sampleLedgerScore(entry).toStringAsFixed(1)}%',
                          flex: 3),
                      _sampleAiCell(
                        entry,
                        verdict: report?.verdict ?? protocol?.aiVerdict ?? '',
                        hasReport: hasAi,
                        busy: aiBusy,
                        canExpand: current && _result != null,
                        expanded: showAi,
                        onTap: () {
                          setState(() {
                            _expandedSampleKey = showAi ? null : expansionKey;
                            _expandedSampleShowsAi = !showAi;
                          });
                        },
                      ),
                      _sampleStageCell(entry),
                      Expanded(
                        flex: 5,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: _sampleStatusBadge(entry),
                        ),
                      ),
                      _archiveLedgerCell(protocol),
                      _sampleLedgerCell(
                          attempt?.jobNumber ?? protocol?.jobNumber ?? '',
                          flex: 4),
                      _sampleLedgerCell(
                          attempt?.customerName ?? protocol?.customerName ?? '',
                          flex: 4),
                      _sampleLedgerCell(
                          attempt == null
                              ? '${protocol?.attemptNumber ?? 1}'
                              : '${entry.attempts.length}',
                          flex: 3),
                      _sampleLedgerCell(
                          attempt?.attemptedByName ??
                              protocol?.executorName ??
                              '',
                          flex: 4),
                      _sampleLedgerCell(
                          attempt?.decisionNote ??
                              protocol?.inspectionDecisionNote ??
                              '',
                          flex: 5),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (showAi)
          _sampleAiReport(
            report,
            hasReport: hasAi,
            busy: aiBusy,
            current: current,
          ),
        if (showProtocol) ...[
          if (_organizationArchiveDetails(protocol) case final details?)
            details
          else if (protocol != null && protocol.stages.isNotEmpty)
            _protocolStageTable(protocol.stages)
          else
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text(
                'Таблица результатов для этой проверки недоступна.',
                style: TextStyle(fontSize: 11, color: Color(0xFFD8E4E8)),
              ),
            ),
          for (final previous in entry.attempts.reversed.skip(1))
            _previousAttemptTile(previous),
        ],
      ],
    );
  }

  Widget? _organizationArchiveDetails(CheckProtocol? protocol) {
    final organizationId = widget.organizationAccess.organizationId;
    final repository = widget.protocolCloudRepository;
    if (protocol == null ||
        organizationId == null ||
        protocol.organizationId != organizationId) {
      return null;
    }
    final server = _serverSampleProtocols[(protocol.ownerUserId, protocol.id)];
    final card = server != null &&
            server.revision >= protocol.revision &&
            server.archiveAssetId.isNotEmpty
        ? server
        : protocol;
    final remote = card.archiveAssetId.isNotEmpty &&
        repository is OrganizationProtocolArchive;
    final local =
        card.isExplicitlySaved && card.ownerUserId == widget.historyOwnerId;
    if (!remote && !local) return null;
    return Material(
      color: AppTheme.surface,
      child: OrganizationProtocolDetails(
        key: ValueKey((
          card.organizationId,
          card.ownerUserId,
          card.id,
          card.revision,
          card.archiveAssetId
        )),
        load: () async {
          if (remote) {
            return (repository as OrganizationProtocolArchive)
                .openOrganizationProtocol(card);
          }
          final zip = await PersonalProtocolCache.localBundle(card);
          if (zip == null) return (protocol: card, zip: null);
          final full = ProtocolBundle.readProtocol(zip);
          if (full.id != card.id ||
              full.ownerUserId != card.ownerUserId ||
              full.organizationId != card.organizationId ||
              full.jobId != card.jobId ||
              full.revision != card.revision) {
            throw StateError('Архив не соответствует карточке проверки.');
          }
          return (protocol: full, zip: zip);
        },
        summaryBuilder: (full) => _protocolStageTable(full.stages),
      ),
    );
  }

  Widget _previousAttemptTile(ProductionInspectionHistoryItem attempt) {
    final protocol = _protocolsForCurrentJob(CheckHistoryService.checks.value)
            .where((item) =>
                item.id == attempt.protocolId &&
                item.ownerUserId == attempt.protocolOwnerUserId)
            .firstOrNull ??
        _serverSampleProtocols[(
          attempt.protocolOwnerUserId,
          attempt.protocolId
        )];
    return Material(
      color: AppTheme.surface,
      child: ExpansionTile(
        dense: true,
        title: Text('Попытка №${attempt.attemptNumber} · '
            '${_protocolTime(attempt.attemptedAt)} · ${attempt.score.toStringAsFixed(1)}%'),
        children: [
          if (_organizationArchiveDetails(protocol) case final details?)
            details
          else if (protocol != null && protocol.stages.isNotEmpty)
            _protocolStageTable(protocol.stages)
          else
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text('Сохранены время и оценка попытки.'),
            ),
        ],
      ),
    );
  }

  bool get _canPrepareSampleRetry =>
      (_isInspectionSpecialist ||
          (widget.organizationAccess.organizationId == null &&
              widget.historyOwnerId != 'guest' &&
              widget.entitlements.plan != PlanTier.free)) &&
      !_referenceRestorePending &&
      !_imageBusy &&
      !_comparing &&
      _calStep == 0 &&
      !_calibrating &&
      !_exactDeltaEComputing &&
      !_aiLoading &&
      !_productionDecisionBusy;

  Widget _sampleStageCell(_SampleLedgerEntry entry) {
    const color = Color(0xFFFFA253);
    if ((!_isInspectionSpecialist || entry.attempts.isEmpty) &&
        !_canDecidePersonalSample(entry)) {
      return _sampleLedgerCell('Проверен', flex: 3, color: color, bold: true);
    }
    return Expanded(
      flex: 3,
      child: Align(
        alignment: Alignment.centerLeft,
        child: PopupMenuButton<bool>(
          key: ValueKey('repeat-sample-${entry.key}'),
          tooltip: 'Проверен · образец №${entry.sampleNo}',
          enabled: _canPrepareSampleRetry,
          onSelected: (_) => _prepareSampleRetry(entry),
          itemBuilder: (context) => const [
            PopupMenuItem(value: true, child: Text('Проверить ещё раз')),
          ],
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    entry.protocol?.attemptNumber != null &&
                            entry.protocol!.attemptNumber > 1
                        ? 'Проверен ${entry.protocol!.attemptNumber}'
                        : 'Проверен',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: color,
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                const Icon(Icons.expand_more, color: color, size: 12),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _prepareSampleRetry(_SampleLedgerEntry entry) async {
    if (!_canPrepareSampleRetry || !await _confirmLeaveDraft()) return;
    if (entry.attempts.isEmpty && !_canDecidePersonalSample(entry)) return;
    final attempt = entry.attempts.lastOrNull;
    final organizationId = widget.organizationAccess.organizationId;
    final repository = widget.protocolCloudRepository;
    final usesCurrentReference =
        _activeProtocolId == (attempt?.protocolId ?? entry.protocol?.id);
    final currentReference = usesCurrentReference ? _refImg : null;
    final currentProfile = usesCurrentReference ? _layoutProfile : null;
    final currentSize = usesCurrentReference ? _refImgSize : null;

    setState(() {
      _imageBusy = true;
      _imageBusyLabel = 'Открываю эталон предыдущей проверки…';
    });
    Uint8List? reference = currentReference;
    var referenceFailed = false;
    try {
      if (reference == null &&
          organizationId == null &&
          repository is PersonalProtocolArchive &&
          entry.protocol != null) {
        try {
          reference = await (repository as PersonalProtocolArchive)
              .loadReference(entry.protocol!);
        } catch (_) {
          referenceFailed = true;
        }
      }
      if (reference == null &&
          entry.protocol != null &&
          entry.protocol!.ownerUserId == widget.historyOwnerId) {
        reference = await PersonalProtocolCache.reference(entry.protocol!);
      }
      if (reference == null && organizationId == null) {
        final saved = (await _references.loadProfiles())
            .where((r) => r.id == entry.protocol?.referenceId)
            .firstOrNull;
        reference = saved?.bytes;
      }
      if (reference == null &&
          organizationId != null &&
          attempt != null &&
          repository is OrganizationProtocolReference) {
        reference = await (repository as OrganizationProtocolReference)
            .loadOrganizationReference(
          organizationId: organizationId,
          jobId: attempt.jobId,
          ownerUserId: attempt.protocolOwnerUserId,
          protocolId: attempt.protocolId,
        );
      }
    } catch (_) {
      referenceFailed = true;
    } finally {
      if (mounted) setState(() => _imageBusy = false);
    }
    if (!mounted ||
        (attempt != null && _currentJobId != attempt.jobId) ||
        widget.organizationAccess.organizationId != organizationId) {
      return;
    }
    setState(() {
      _clearComputedResultState();
      _repeatSample = entry;
      if (attempt == null && entry.protocol != null) {
        _cloudJobId = entry.protocol!.jobId;
        _jobNumber = entry.protocol!.jobNumber;
      }
      _sampleNo = entry.sampleNo;
      _workspaceView = _WorkspaceView.reference;
      _refImg = reference;
      _refImgSize = currentSize;
      _refCropApplied = reference != null;
      _refAligned = null;
      _refAnchorPts = null;
      _layoutProfile = currentProfile;
      _activeReferenceId =
          reference == null ? null : entry.protocol?.referenceId;
      _savedRefLabel =
          reference == null ? null : entry.protocol?.referenceLabel ?? 'Эталон';
      _cmpImg = null;
      _cmpImgSize = null;
      _cmpCropApplied = false;
      _cmpAligned = null;
      _recognitionAlignedSample = null;
      _cmpAnchorPts = null;
      _calStep = 0;
      _tempRefPts = [];
      _tempCmpPts = [];
      _referenceReplacementBackup = null;
      _resetZoomControllers();
    });
    if (_workspaceScrollCtrl.hasClients) _workspaceScrollCtrl.jumpTo(0);
    if (reference == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(referenceFailed
              ? 'Не удалось открыть эталон из архива. Загрузите эталон для этой попытки.'
              : 'Эталон не сохранён в архиве. Загрузите эталон для этой попытки.'),
        ),
      );
    }
  }

  Widget _sampleAiCell(
    _SampleLedgerEntry entry, {
    required String verdict,
    required bool hasReport,
    required bool busy,
    required bool canExpand,
    required bool expanded,
    required VoidCallback onTap,
  }) {
    if (!hasReport && !busy && !canExpand) {
      return _sampleLedgerCell(
        entry.protocol == null ? '—' : 'не выполнялся',
        flex: 5,
      );
    }
    final text = busy
        ? 'Анализ…'
        : hasReport
            ? (verdict.isEmpty ? 'Отчёт AI' : verdict)
            : 'не выполнялся';
    return Expanded(
      flex: 5,
      child: Semantics(
        expanded: expanded,
        child: Tooltip(
          message: hasReport
              ? 'AI-отчёт · образец №${entry.sampleNo}'
              : busy
                  ? 'AI анализирует изображения'
                  : 'Открыть AI-проверку',
          child: InkWell(
            key: ValueKey('sample-ai-${entry.key}'),
            onTap: (hasReport || canExpand || busy) ? onTap : null,
            child: Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Color(0xFF9CDCE2),
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  const SizedBox(width: 3),
                  Icon(
                    expanded ? Icons.expand_less : Icons.expand_more,
                    size: 14,
                    color: const Color(0xFF9CDCE2),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _sampleAiReport(
    AiAnalysis? report, {
    required bool hasReport,
    required bool busy,
    required bool current,
  }) {
    return Container(
      key: const ValueKey('sample-ai-report'),
      color: AppTheme.surface,
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'AI-отчёт',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          if (busy)
            const Text('AI анализирует изображения…')
          else if (report != null)
            ..._aiReportContent(report)
          else
            Text(hasReport
                ? 'Для этой проверки сохранилась только оценка AI.'
                : 'Отчёт ещё не получен.'),
          if (current && !busy)
            TextButton(
              key: const ValueKey('sample-ai-run'),
              onPressed: _canRunAiAnalysis ? _runAiAnalysis : null,
              child: const Text('Запустить проверку AI'),
            ),
        ],
      ),
    );
  }

  Widget _sampleStatusBadge(_SampleLedgerEntry entry) {
    final status = _sampleLedgerDecision(entry);
    final label = _inspectionDecisionLabel(status);
    final color = _inspectionDecisionColor(status);
    final attempt = entry.attempts.lastOrNull;
    final actions = _sampleDecisionActions(entry);
    final chooseDecision = actions.length == 2;
    final action = chooseDecision ? null : actions.firstOrNull;
    final actionable = chooseDecision || action != null;
    final actionLabel = action == ProductionInspectionDecision.approved
        ? 'Допустить'
        : 'Заблокировать';
    final decisionAt =
        attempt == null ? entry.protocol?.inspectionDecisionAt : null;
    final shape = StadiumBorder(
      side:
          BorderSide(color: color.withValues(alpha: actionable ? 0.55 : 0.28)),
    );
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              label.isEmpty ? 'Без решения' : label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10,
                height: 1.2,
                fontWeight: FontWeight.w800,
                color: color,
              ),
            ),
          ),
          if (actionable) ...[
            const SizedBox(width: 3),
            Icon(Icons.swap_horiz_rounded, color: color, size: 14),
          ],
        ],
      ),
    );
    return Material(
      color: color.withValues(alpha: actionable ? 0.16 : 0.09),
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: chooseDecision
          ? PopupMenuButton<ProductionInspectionDecision>(
              key: ValueKey('sample-decision-${entry.key}'),
              tooltip: 'Назначить решение',
              enabled: !_productionDecisionBusy && !_comparing,
              onSelected: (decision) => _decideSample(entry, decision),
              itemBuilder: (context) => const [
                PopupMenuItem(
                  value: ProductionInspectionDecision.approved,
                  child: Text('Допустить'),
                ),
                PopupMenuItem(
                  value: ProductionInspectionDecision.blocked,
                  child: Text('Заблокировать'),
                ),
              ],
              child: content,
            )
          : action != null
              ? Tooltip(
                  message: actionLabel,
                  child: InkWell(
                    key: ValueKey('sample-decision-${entry.key}'),
                    customBorder: shape,
                    hoverColor: color.withValues(alpha: 0.16),
                    onTap: _productionDecisionBusy || _comparing
                        ? null
                        : () => _decideSample(entry, action),
                    child: content,
                  ),
                )
              : decisionAt == null
                  ? content
                  : Tooltip(
                      message: '$label · ${_protocolTime(decisionAt)}',
                      child: content,
                    ),
    );
  }

  Future<void> _decideSample(
    _SampleLedgerEntry entry,
    ProductionInspectionDecision decision,
  ) async {
    final sampleNo = entry.sampleNo;
    final attempt = entry.attempts.lastOrNull;
    final personal = _canDecidePersonalSample(entry);
    final workflow = widget.productionWorkflowService;
    if ((!personal &&
            (!_isInspectionSpecialist ||
                workflow == null ||
                attempt == null)) ||
        !_sampleDecisionActions(entry).contains(decision) ||
        _comparing ||
        _productionDecisionBusy) {
      return;
    }
    final approve = decision == ProductionInspectionDecision.approved;
    final action = approve ? 'Допустить' : 'Заблокировать';
    var note = '';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('$action образец №$sampleNo?'),
        content: approve
            ? null
            : TextField(
                autofocus: true,
                minLines: 2,
                maxLines: 5,
                maxLength: 1000,
                onChanged: (value) => note = value,
                decoration: const InputDecoration(
                  labelText: 'Причина (необязательно)',
                ),
              ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(action),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || _productionDecisionBusy) return;

    setState(() => _productionDecisionBusy = true);
    try {
      if (personal) {
        await _queueProtocolWrite(() async {
          final local = CheckHistoryService.checks.value
              .where((protocol) =>
                  protocol.id == entry.protocol!.id &&
                  protocol.ownerUserId == widget.historyOwnerId &&
                  protocol.organizationId.isEmpty)
              .firstOrNull;
          final candidates = [
            if (local != null) await PersonalProtocolCache.hydrate(local),
            if (_currentProtocol?.id == entry.protocol!.id) _currentProtocol!,
            ..._personalPendingProtocols
                .where((p) => p.id == entry.protocol!.id),
            ..._personalCloudProtocols.where((p) => p.id == entry.protocol!.id),
            entry.protocol!,
          ].where((p) => !p.localSummary).toList()
            ..sort((a, b) => b.revision.compareTo(a.revision));
          final original = candidates.firstOrNull;
          if (original == null ||
              original.inspectionDecision !=
                  entry.protocol!.inspectionDecision) {
            throw StateError('Решение изменилось. Выберите статус ещё раз.');
          }
          final at = DateTime.now();
          var updated = CheckProtocol.fromJson({
            ...original.toJson(),
            'revision': original.revision + 1,
            'inspectionDecision': approve ? 'approved' : 'blocked',
            'inspectionDecisionNote': note.trim(),
            'inspectionDecisionAt': at.toIso8601String(),
          });
          if (original.archiveState.isNotEmpty) {
            updated = await PersonalProtocolCache.retain(updated,
                metadataEdit: PersonalProtocolMetadataEdit.decision);
            await CheckHistoryService.saveLast(updated, retainAll: true);
            if (mounted && _currentProtocol?.id == updated.id) {
              setState(() {
                _currentProtocol = updated;
                _inspectionDecision = updated.inspectionDecision!;
                _inspectionDecisionNote = updated.inspectionDecisionNote ?? '';
                _inspectionDecisionAt = at;
              });
            }
            if (updated.isExplicitlySaved) {
              await _archiveProtocol(
                  updated,
                  await StorageSettingsService.load(
                      scope: widget.storageSettingsScope));
            }
            return;
          }
          final settings = await StorageSettingsService.load(
              scope: widget.storageSettingsScope);
          if (settings.primaryLocation == AssetStorageLocation.googleDrive) {
            updated = await PersonalProtocolCache.retain(updated,
                metadataEdit: PersonalProtocolMetadataEdit.decision);
          }
          final index =
              settings.primaryLocation == AssetStorageLocation.googleDrive
                  ? PersonalProtocolCache.summary(updated, uploaded: false)
                  : updated;
          if (local == null) {
            await CheckHistoryService.saveLast(index, retainAll: true);
          } else {
            await CheckHistoryService.updateProtocol(index);
          }
          if (!mounted) return;
          setState(() => _personalPendingProtocols = [
                updated,
                ..._personalPendingProtocols.where((p) => p.id != updated.id)
              ]);
          if (_currentProtocol?.id == updated.id) {
            setState(() {
              _currentProtocol = updated;
              _inspectionDecision = updated.inspectionDecision!;
              _inspectionDecisionNote = updated.inspectionDecisionNote ?? '';
              _inspectionDecisionAt = at;
            });
          }
          _cloudProtocolSyncQueue = _cloudProtocolSyncQueue
              .catchError((Object _) {})
              .then((_) => _syncProtocolToCloud(updated, null, null, null));
          unawaited(_cloudProtocolSyncQueue);
        });
      } else {
        await workflow!.decideInspection(
          attemptId: attempt!.attemptId,
          expectedStatus: attempt.decisionStatus,
          decision: decision,
          note: note.trim(),
        );
        if (!mounted) return;
        await _loadInspectionHistory();
        final local = CheckHistoryService.forScope(
                ownerUserId: widget.historyOwnerId,
                organizationId: widget.organizationAccess.organizationId)
            .where((p) =>
                p.id == attempt.protocolId &&
                p.archiveState.isNotEmpty &&
                !p.isDiscarded)
            .firstOrNull;
        if (local != null) {
          await _queueProtocolWrite(() async {
            final updated = await PersonalProtocolCache.retain(
                CheckProtocol.fromJson({
                  ...local.toJson(),
                  'revision': local.revision + 1,
                  'inspectionDecision': approve ? 'approved' : 'blocked',
                  'inspectionDecisionNote': note.trim(),
                  'inspectionDecisionAt': DateTime.now().toIso8601String(),
                }),
                metadataEdit: PersonalProtocolMetadataEdit.decision);
            await CheckHistoryService.saveLast(updated, retainAll: true);
            if (mounted && _currentProtocol?.id == updated.id)
              setState(() => _currentProtocol = updated);
            if (updated.isExplicitlySaved) {
              await _archiveProtocol(
                  updated,
                  await StorageSettingsService.load(
                      scope: widget.storageSettingsScope));
            }
          });
        }
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
              'Образец №$sampleNo: ${approve ? 'допущен' : 'заблокирован'}.'),
        ),
      );
    } catch (error) {
      if (mounted) {
        await _loadInspectionHistory();
        if (mounted) {
          await xpDlg(context, 'Решение не сохранено', error.toString());
        }
      }
    } finally {
      if (mounted) setState(() => _productionDecisionBusy = false);
    }
  }

  Widget _compareProgressPanel({bool compact = false}) {
    final visibleSteps = compact && _compareSteps.length > 4
        ? _compareSteps.sublist(_compareSteps.length - 4)
        : _compareSteps;
    final visibleTimedSteps = compact && _timedSteps.length > 6
        ? _timedSteps.sublist(_timedSteps.length - 6)
        : _timedSteps;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: _comparing ? const Color(0xFFEAF3FF) : const Color(0xFFEAF8EF),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: _comparing ? AppTheme.blueLight : AppTheme.simHigh,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (_comparing)
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                const Icon(Icons.check_circle, size: 15, color: Colors.green),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _compareStatus ?? '',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          if (visibleTimedSteps.isNotEmpty) ...[
            const SizedBox(height: 7),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.62),
                borderRadius: BorderRadius.circular(7),
                border: Border.all(color: const Color(0xFFD6E0EA)),
              ),
              child: Column(
                children: visibleTimedSteps
                    .map(
                      (s) => Padding(
                        padding: const EdgeInsets.only(bottom: 3),
                        child: Row(children: [
                          const Icon(
                            Icons.timer_outlined,
                            size: 12,
                            color: Colors.black54,
                          ),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              s.label,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 10,
                                color: Colors.black87,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          Text(
                            _fmtDuration(s.duration),
                            style: const TextStyle(
                              fontSize: 10,
                              color: Colors.black54,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ]),
                      ),
                    )
                    .toList(),
              ),
            ),
          ],
          if (visibleSteps.length > 1) ...[
            const SizedBox(height: 7),
            ...visibleSteps.map(
              (s) => Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      s == _compareStatus && _comparing
                          ? Icons.radio_button_checked
                          : Icons.done,
                      size: 12,
                      color: s == _compareStatus && _comparing
                          ? AppTheme.blue
                          : Colors.green.shade700,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        s,
                        style: const TextStyle(
                          fontSize: 10,
                          height: 1.25,
                          color: Colors.black87,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  void _toggleInspectionTool(_InspectionTool tool) {
    final turningOff = _inspectionTool == tool;
    final resetLoupe = _inspectionTool == _InspectionTool.loupe && turningOff;
    if (resetLoupe) _resultCmpCtrl.value = Matrix4.identity();
    setState(() {
      _inspectionTool = turningOff ? null : tool;
      if (tool == _InspectionTool.point || turningOff) {
        _pointProbe = null;
      }
      if (resetLoupe) {
        _areaLoupe = null;
        _loupeDraftRect = null;
        _loupeDragStart = null;
        _loupeImageSize = null;
      }
      if (!turningOff && tool == _InspectionTool.loupe) {
        _pointProbe = null;
      }
    });
  }

  Widget _resultMapOverlay(CompareResult r) {
    if (_recognitionModeSelected) {
      final reference = _diffSlider < .5;
      final imageSize =
          _currentRecognitionAlignedSize ?? _refImgSize ?? Size.zero;
      return Stack(
        fit: StackFit.expand,
        children: [
          _diffOverlay(null, _refAligned ?? _refImg, _cmpAligned ?? _cmpImg,
              _resultCmpCtrl,
              imageSize: imageSize, recognition: true),
          Positioned(
            top: 8,
            right: 8,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 260),
              child: _recognitionStatus(reference: reference, comparison: true),
            ),
          ),
        ],
      );
    }
    final displayMode = _inspectionTool == _InspectionTool.point
        ? _ResultMapMode.overlay
        : _resultMapMode;
    final diff = switch (displayMode) {
      _ResultMapMode.deltaE => r.diffL3,
      _ResultMapMode.geometry => r.geometryDiff,
      _ResultMapMode.overlay ||
      _ResultMapMode.barcode ||
      _ResultMapMode.ocr =>
        null,
    };
    final refBase = displayMode == _ResultMapMode.geometry
        ? r.geometryRefCanonical ?? r.refCanonical
        : r.refCanonical;
    final cmpBase = displayMode == _ResultMapMode.geometry
        ? r.geometryCmpCanonical ?? r.cmpCanonical
        : r.cmpCanonical;
    return _diffOverlay(
      diff,
      refBase,
      cmpBase,
      _resultCmpCtrl,
      imageSize: _parseImageSize(r.refSize),
    );
  }

  Size _parseImageSize(String label) {
    final normalized = label.toLowerCase().replaceAll('x', '×');
    final parts = normalized.split('×');
    if (parts.length == 2) {
      final w = double.tryParse(parts[0].trim());
      final h = double.tryParse(parts[1].trim());
      if (w != null && h != null && w > 0 && h > 0) {
        return Size(w, h);
      }
    }
    return const Size(1600, 900);
  }

  bool get _showAreaLoupePanel =>
      _inspectionTool == _InspectionTool.loupe || _areaLoupe != null;

  Widget _pointProbePanel() {
    final probe = _pointProbe;
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: const Color(0xFFC9E2F0)),
        borderRadius: BorderRadius.circular(8),
        boxShadow: AppTheme.shadowSubtle,
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: const BoxDecoration(
            color: Color(0xFFEAF6FC),
            borderRadius: BorderRadius.vertical(top: Radius.circular(8)),
          ),
          child: Row(children: [
            const Expanded(
              child: Text(
                'Контроль точки',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w900),
              ),
            ),
            Text(
              _pointProbeBusy
                  ? 'измеряю...'
                  : probe == null
                      ? 'кликните по карте'
                      : 'измерено',
              style: const TextStyle(fontSize: 10, color: Colors.black54),
            ),
          ]),
        ),
        if (probe == null)
          const Padding(
            padding: EdgeInsets.all(10),
            child: Text(
              'Наведите курсор на интересное место в окне сравнения и кликните мышью. Здесь появятся плотности Dc, Dm, Dy, Dk для эталона и образца, а также ΔE.',
              style:
                  TextStyle(fontSize: 11, height: 1.35, color: Colors.black54),
            ),
          )
        else
          Container(
            color: const Color(0xFFF8FAFC),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _probeCell(
                  'ΔE точки',
                  '${probe.formulaLabel} ${probe.deltaE.toStringAsFixed(2)}',
                  flex: 2,
                ),
                _probeCell(
                  'Плотность эталона',
                  _densityLine(probe.refDensity),
                  flex: 3,
                ),
                _probeCell(
                  'Плотность образца',
                  _densityLine(probe.cmpDensity),
                  flex: 3,
                ),
                _probeCell(
                  'Lab',
                  'эталон ${probe.refLab.label}\nобразец ${probe.cmpLab.label}',
                  flex: 3,
                ),
                _probeCell(
                  'Измерение',
                  '${probe.measurementSource}\n'
                      'апертура ${probe.apertureLabel} · '
                      '${probe.sampledPixels} px',
                  flex: 3,
                ),
              ],
            ),
          ),
      ]),
    );
  }

  Widget _areaLoupePanel() {
    final loupe = _areaLoupe;
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: const Color(0xFFC9E2F0)),
        borderRadius: BorderRadius.circular(8),
        boxShadow: AppTheme.shadowSubtle,
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: const BoxDecoration(
            color: Color(0xFFEAF6FC),
            borderRadius: BorderRadius.vertical(top: Radius.circular(8)),
          ),
          child: Row(children: [
            const Expanded(
              child: Text(
                'Лупа области',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w900),
              ),
            ),
            Text(
              loupe == null
                  ? 'выделите область мышью'
                  : 'увеличение ${_loupeMagnificationPercent()}%',
              style: const TextStyle(fontSize: 10, color: Colors.black54),
            ),
          ]),
        ),
        if (loupe == null)
          const Padding(
            padding: EdgeInsets.all(10),
            child: Text(
              'Зажмите мышь на карте сравнения и выделите прямоугольник. Окно сравнения приблизит выбранное место; ползунок над картой переключает эталон и образец.',
              style:
                  TextStyle(fontSize: 11, height: 1.35, color: Colors.black54),
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.all(8),
            child: Row(children: [
              const Icon(Icons.zoom_in, size: 16, color: Color(0xFF1D6E68)),
              const SizedBox(width: 7),
              const Expanded(
                child: Text(
                  'Область приближена в окне сравнения. Двигайте ползунок: эталон ↔ образец.',
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.35,
                    color: Colors.black54,
                  ),
                ),
              ),
              XpBtn(
                label: 'Сбросить',
                icon: Icons.restart_alt,
                primary: true,
                width: 138,
                onPressed: () {
                  _resultCmpCtrl.value = Matrix4.identity();
                  setState(() {
                    _areaLoupe = null;
                    _loupeDraftRect = null;
                    _loupeDragStart = null;
                  });
                },
              ),
            ]),
          ),
      ]),
    );
  }

  Widget _probeCell(String title, String value, {int flex = 1}) {
    return Expanded(
      flex: flex,
      child: Container(
        constraints: const BoxConstraints(minHeight: 58),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
        decoration: const BoxDecoration(
          border: Border(right: BorderSide(color: Color(0xFFC9E2F0))),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
            title,
            style: const TextStyle(
              fontSize: 9,
              color: Colors.black54,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            value,
            style: const TextStyle(
              fontSize: 10,
              height: 1.25,
              fontWeight: FontWeight.w800,
            ),
          ),
        ]),
      ),
    );
  }

  CheckProtocol _currentProtocolForSharing(CompareResult result) {
    return _currentProtocol ??
        CheckProtocol(
          id: 'current-$_sampleNo',
          createdAt: DateTime.now(),
          ownerUserId: widget.historyOwnerId,
          organizationId: widget.organizationAccess.organizationId ?? '',
          jobId: _currentJobId,
          jobNumber: _currentJobNumber,
          customerId: _selectedCustomerId ?? '',
          customerName: _currentCustomerName,
          customerConfirmed: _customerConfirmed,
          score: result.score,
          verdict: _exactDeltaEReady
              ? _overallStatus(result.score)
              : 'Предварительно',
          refSize: result.refSize,
          cmpSize: result.cmpSize,
          labId: _shortLabId(_refLabFingerprint?.labId),
          referenceId: _activeReferenceId ?? '',
          referenceLabel: _savedRefLabel ?? _layoutProfile?.name ?? 'Эталон',
          sampleLabel: _currentSampleLabel,
          sampleNo: _sampleNo,
          labMatch: _labFingerprintMatch,
          deltaEFormula: _measurementSettings.deltaEFormula.shortLabel,
          captureLighting: _cameraCaptureSettings.lighting.label,
          captureFilter: _cameraCaptureSettings.opticalFilter.label,
          cameraProfileId: _comparisonCameraProfile?.id ?? '',
          cameraProfileName: _comparisonCameraProfile?.name ?? '',
          comparisonAlgorithm: result.isTrimatrix ? 'trimatrix' : 'pixel',
          apertureMm: _measurementSettings.aperture.diameterMm,
          aiAnalysisPerformed: _aiResult != null,
          aiVerdict: _aiResult?.verdict ?? '',
          aiReport: _aiResult,
          inspectionDecision: _inspectionDecision,
          inspectionDecisionNote: _inspectionDecisionNote,
          inspectionDecisionAt: _inspectionDecisionAt,
          stages: _checkProtocolStages(result),
        );
  }

  String? _personalProtocolText() {
    final result = _result;
    if (result == null) return null;
    return PersonalProtocolFormatter.format(
      _currentProtocolForSharing(result),
    );
  }

  Future<void> _copyPersonalProtocol(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Краткий протокол скопирован'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  Future<void> _showPersonalShortProtocol() async {
    final text = _personalProtocolText();
    if (text == null) {
      await xpDlg(
        context,
        'Краткий протокол',
        'Сначала выполните сравнение.',
      );
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Краткий протокол'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520, maxHeight: 460),
          child: SingleChildScrollView(
            child: SelectableText(
              text,
              style: const TextStyle(fontSize: 13, height: 1.45),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Закрыть'),
          ),
          FilledButton.icon(
            onPressed: () async {
              Navigator.pop(dialogContext);
              await _copyPersonalProtocol(text);
            },
            icon: const Icon(Icons.copy_rounded, size: 17),
            label: const Text('Копировать'),
          ),
        ],
      ),
    );
  }

  Widget _protocolStageTable(List<CheckProtocolStage> stages) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          color: AppTheme.silver,
          child: Row(
            children: [
              _protocolCell('Этап', flex: 3, bold: true),
              _protocolCell('Статус', flex: 2, bold: true),
              _protocolCell('Метрика', flex: 3, bold: true),
              _protocolCell('Комментарий', flex: 5, bold: true),
            ],
          ),
        ),
        ...stages.asMap().entries.map((entry) {
          final i = entry.key;
          final stage = entry.value;
          return Container(
            color: i.isEven ? Colors.white : const Color(0xFFF5F8FB),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _protocolCell(stage.name, flex: 3),
                _protocolCell(stage.status, flex: 2),
                _protocolCell(stage.metric, flex: 3),
                _protocolCell(stage.comment, flex: 5),
              ],
            ),
          );
        }),
      ],
    );
  }

  Widget _protocolCell(String text, {int flex = 1, bool bold = false}) {
    return Expanded(
      flex: flex,
      child: Container(
        constraints: const BoxConstraints(minHeight: 34),
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 7),
        decoration: const BoxDecoration(
          border: Border(right: BorderSide(color: AppTheme.border)),
        ),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 10,
            height: 1.25,
            fontWeight: bold ? FontWeight.bold : FontWeight.normal,
          ),
        ),
      ),
    );
  }

  Widget _calibrationWorkbench() {
    if (_refImg == null || _cmpImg == null) {
      return const SizedBox.shrink();
    }
    final title = _calStep == 1
        ? 'Калибровка: точки на эталоне'
        : _calStep == 2
            ? 'Калибровка: точки на образце'
            : 'Калибровка: расчёт совмещения';
    final message = _calStep == 1
        ? 'Быстрый режим: 4 точки достаточно. 5-8 точки оператор добавляет сам как контрольные, если фото снято под углом.'
        : _calStep == 2
            ? 'Перенесите те же ${_tempRefPts.length} точки на образец в том же порядке. Если нужно напомнить место, откройте сбоку помощник точек эталона.'
            : 'OpenCV рассчитывает гомографию и проверяет качество совмещения.';

    return _xpWindow(
      title: title,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _toolBtn(Icons.undo, 'Убрать последнюю точку',
              _calStep == 1 || _calStep == 2 ? _undoLastPoint : null),
          _toolBtn(Icons.close, 'Отмена', _cancelCalibration, danger: true),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _calibrationBanner(message),
          const SizedBox(height: 8),
          _calibrationControls(),
          const SizedBox(height: 8),
          LayoutBuilder(builder: (_, constraints) {
            final panelWidth = constraints.maxWidth;
            final viewportHeight = MediaQuery.sizeOf(context).height;
            final panelHeight = (viewportHeight - 245).clamp(460.0, 980.0);
            if (_calStep == 2) {
              final hasNextReferencePoint =
                  _tempCmpPts.length < _tempRefPts.length;
              return _calibrationPointPanel(
                label: 'Образец - ставьте точки',
                bytes: _cmpImg!,
                imgSize: _cmpImgSize,
                anchorPts: _cmpAnchorPts,
                ctrl: _cmpAlignCtrl,
                availableWidth: panelWidth,
                panelHeightOverride: panelHeight,
                placing: true,
                tempPts: _tempCmpPts,
                onTap: _addPanelPoint,
                onUndo: _undoLastPoint,
                minPts:
                    _tempRefPts.isEmpty ? _minAnchorPts : _tempRefPts.length,
                referenceHelperPoint:
                    hasNextReferencePoint ? _tempCmpPts.length + 1 : null,
                onShowReferenceHelper: hasNextReferencePoint
                    ? () => _showReferencePointHelper(
                          _tempCmpPts.length + 1,
                        )
                    : null,
              );
            }
            if (_calStep == 3) {
              return const SizedBox.shrink();
            }
            return _calibrationPointPanel(
              label: 'Эталон - ставьте точки',
              bytes: _refImg!,
              imgSize: _refImgSize,
              anchorPts: _refAnchorPts,
              ctrl: _refAlignCtrl,
              availableWidth: panelWidth,
              panelHeightOverride: panelHeight,
              placing: true,
              tempPts: _tempRefPts,
              onTap: _addPanelPoint,
              onUndo: _undoLastPoint,
              minPts: _minAnchorPts,
            );
          }),
        ]),
      ),
    );
  }

  Widget _calibrationBanner(String message) {
    final color = _calStep == 1
        ? AppTheme.blue
        : _calStep == 2
            ? const Color(0xFF1D6E68)
            : AppTheme.simMid;
    return Container(
      padding: const EdgeInsets.all(9),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        border: Border.all(color: color.withValues(alpha: 0.65)),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(Icons.control_camera, size: 16, color: color),
        const SizedBox(width: 7),
        Expanded(
          child: Text(
            message,
            style: TextStyle(fontSize: 11, height: 1.35, color: color),
          ),
        ),
      ]),
    );
  }

  Widget _calibrationControls() {
    if (_calStep == 3) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          SizedBox(width: 10),
          Text('Расчёт совмещения...', style: TextStyle(fontSize: 12)),
        ]),
      );
    }
    if (_calStep == 1) {
      return _calibrationActionStrip(
        counter: _pointCounter('Эталон', _tempRefPts.length, _minAnchorPts),
        back:
            XpBtn(label: 'Отмена', danger: true, onPressed: _cancelCalibration),
        next: XpBtn(
          label: 'Далее к образцу ›',
          primary: true,
          onPressed: _tempRefPts.length >= _minAnchorPts
              ? () => _advanceToStep2()
              : null,
        ),
      );
    }
    return _calibrationActionStrip(
      counter: _pointCounter('Образец', _tempCmpPts.length, _tempRefPts.length),
      back: XpBtn(
        label: '‹ Назад',
        onPressed: () => setState(() {
          _calStep = 1;
          _tempCmpPts = [];
        }),
      ),
      next: XpBtn(
        label: 'Рассчитать ›',
        primary: true,
        onPressed:
            _tempCmpPts.length == _tempRefPts.length && _tempRefPts.isNotEmpty
                ? _runAlignmentFromPoints
                : null,
      ),
    );
  }

  Widget _calibrationActionStrip({
    required Widget counter,
    required Widget back,
    required Widget next,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFFF6F8FB),
        border: Border.all(color: const Color(0xFFD6E0EA)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          back,
          const Spacer(),
          counter,
          const Spacer(),
          next,
        ],
      ),
    );
  }

  Widget _pointCounter(String label, int count, int required) {
    final ok = count >= required && required > 0;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: BoxDecoration(
        color: ok ? AppTheme.simHigh.withValues(alpha: 0.10) : Colors.white,
        border: Border.all(color: ok ? AppTheme.simHigh : AppTheme.silverDark),
      ),
      child: Text(
        label == 'Эталон'
            ? '$label: $count / $required точки · до $_maxAnchorPts по выбору'
            : '$label: $count / $required точек',
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.bold,
          color: ok ? AppTheme.simHigh : Colors.black87,
        ),
      ),
    );
  }

  Widget _referencePointHelperButton({
    required int pointIndex,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: 'Показать точку $pointIndex на эталоне',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: const ValueKey('reference-point-helper'),
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: const Color(0xD92B353A),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFF70FF96), width: 1.4),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x66000000),
                  blurRadius: 7,
                  offset: Offset(0, 2),
                ),
              ],
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                const Icon(
                  Icons.visibility_outlined,
                  size: 24,
                  color: Color(0xFF70FF96),
                ),
                Positioned(
                  right: 4,
                  top: 4,
                  child: Container(
                    width: 17,
                    height: 17,
                    alignment: Alignment.center,
                    decoration: const BoxDecoration(
                      color: Color(0xFFFF8A3D),
                      shape: BoxShape.circle,
                    ),
                    child: Text(
                      '$pointIndex',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 9,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _calibrationPointPanel({
    required String label,
    required Uint8List bytes,
    required Size? imgSize,
    required List<Offset>? anchorPts,
    required TransformationController ctrl,
    required double availableWidth,
    double? panelHeightOverride,
    bool placing = false,
    List<Offset> tempPts = const [],
    void Function(Offset)? onTap,
    VoidCallback? onUndo,
    int minPts = 4,
    int? referenceHelperPoint,
    VoidCallback? onShowReferenceHelper,
  }) {
    final imageSize = imgSize;
    final panelHeight =
        panelHeightOverride ?? (availableWidth * 9 / 16).clamp(280.0, 520.0);

    Rect imageRect(Size boxSize) {
      if (imageSize == null || imageSize.width <= 0 || imageSize.height <= 0) {
        return Offset.zero & boxSize;
      }
      final scale = min(
        boxSize.width / imageSize.width,
        boxSize.height / imageSize.height,
      );
      final w = imageSize.width * scale;
      final h = imageSize.height * scale;
      return Rect.fromLTWH(
        (boxSize.width - w) / 2,
        (boxSize.height - h) / 2,
        w,
        h,
      );
    }

    Offset? toImagePoint(Offset local, Size boxSize) {
      if (imageSize == null || imageSize.width <= 0 || imageSize.height <= 0) {
        return null;
      }
      final rect = imageRect(boxSize);
      if (!rect.contains(local)) return null;
      final x = (local.dx - rect.left) / rect.width * imageSize.width;
      final y = (local.dy - rect.top) / rect.height * imageSize.height;
      return Offset(x, y);
    }

    List<Widget> pointWidgets(Size boxSize, List<Offset> points, Color color) {
      if (imageSize == null) return [];
      final rect = imageRect(boxSize);
      return points.asMap().entries.map((entry) {
        final p = entry.value;
        final x = rect.left + p.dx / imageSize.width * rect.width;
        final y = rect.top + p.dy / imageSize.height * rect.height;
        return Positioned.fill(
          child: _AnchorPointMarker(
            ctrl: ctrl,
            x: x,
            y: y,
            index: entry.key + 1,
            color: color,
            viewportSize: boxSize,
          ),
        );
      }).toList();
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        color: placing ? AppTheme.blue : AppTheme.blueDark,
        child: Row(children: [
          Expanded(
            child: Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (placing)
            Text(
              minPts == _minAnchorPts && tempPts.length > minPts
                  ? '${tempPts.length} / $_maxAnchorPts'
                  : '${tempPts.length} / $minPts',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11,
                fontWeight: FontWeight.bold,
              ),
            ),
        ]),
      ),
      LayoutBuilder(builder: (_, constraints) {
        final boxSize = Size(constraints.maxWidth, panelHeight);
        return Container(
          height: panelHeight,
          color: const Color(0xFF101216),
          child: ClipRect(
            child: Stack(
              children: [
                Positioned.fill(
                  child: InteractiveViewer(
                    transformationController: ctrl,
                    boundaryMargin: const EdgeInsets.all(80),
                    minScale: 0.8,
                    maxScale: 10.0,
                    panEnabled: _ctrlHeld,
                    scaleEnabled: _ctrlHeld,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapUp: onTap == null
                          ? null
                          : (details) {
                              final p =
                                  toImagePoint(details.localPosition, boxSize);
                              if (p != null) onTap(p);
                            },
                      child: SizedBox(
                        width: boxSize.width,
                        height: boxSize.height,
                        child: Stack(children: [
                          Positioned.fill(
                            child: _uiImage(bytes, fit: BoxFit.contain),
                          ),
                          Positioned.fill(
                            child: IgnorePointer(
                              child: CustomPaint(
                                painter:
                                    _ImageBoundsPainter(imageRect(boxSize)),
                              ),
                            ),
                          ),
                          ...pointWidgets(
                            boxSize,
                            anchorPts ?? [],
                            const Color(0xFF65F58B),
                          ),
                          ...pointWidgets(
                            boxSize,
                            tempPts,
                            const Color(0xFFFF8A3D),
                          ),
                          if (placing)
                            Positioned.fill(
                              child: IgnorePointer(
                                child: Container(
                                  decoration: BoxDecoration(
                                    border: Border.all(
                                      color: AppTheme.blueLight,
                                      width: 2,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ]),
                      ),
                    ),
                  ),
                ),
                if (referenceHelperPoint != null &&
                    onShowReferenceHelper != null)
                  Positioned(
                    right: 12,
                    top: 12,
                    child: _referencePointHelperButton(
                      pointIndex: referenceHelperPoint,
                      onTap: onShowReferenceHelper,
                    ),
                  ),
              ],
            ),
          ),
        );
      }),
      Container(
        color: const Color(0xFFE7E8E4),
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
        child: Row(children: [
          Expanded(
            child: Text(
              placing
                  ? _anchorRefining
                      ? 'Ищу ближайший ч/б контраст рядом с кликом...'
                      : _calibrationSettings.loupeEnabled
                          ? (minPts > _minAnchorPts
                              ? 'Клик - открыть лупу. Перенесите все выбранные точки. Ctrl+скролл/драг - зум и сдвиг.'
                              : 'Клик - открыть лупу. 4 точки достаточно, 5-8 точки контрольные по выбору. Ctrl+скролл/драг - зум и сдвиг.')
                          : (minPts > _minAnchorPts
                              ? 'Клик - точка без лупы. Перенесите все выбранные точки. Ctrl+скролл/драг - зум и сдвиг.'
                              : 'Клик - точка без лупы. 4 точки достаточно, 5-8 точки контрольные по выбору. Ctrl+скролл/драг - зум и сдвиг.')
                  : 'Ctrl+скролл/драг - зум и перемещение.',
              style: const TextStyle(fontSize: 10, color: Colors.black54),
            ),
          ),
          if (placing) ...[
            _ZoomBtn(label: '−', onTap: () => _zoomCalibration(ctrl, 0.77)),
            const SizedBox(width: 4),
            _ZoomBtn(label: '+', onTap: () => _zoomCalibration(ctrl, 1.3)),
            const SizedBox(width: 4),
            _ZoomBtn(label: '⊡', onTap: () => ctrl.value = Matrix4.identity()),
            const SizedBox(width: 6),
            XpBtn(
              label: 'Убрать',
              onPressed: tempPts.isNotEmpty ? onUndo : null,
            ),
          ],
        ]),
      ),
    ]);
  }

  void _zoomCalibration(TransformationController ctrl, double factor) {
    final m = ctrl.value.clone();
    m.scaleByDouble(factor, factor, 1, 1);
    final s = m.getMaxScaleOnAxis();
    if (s < 0.8 || s > 10.0) return;
    ctrl.value = m;
  }

  Widget _inspectorPanel({bool compact = false}) {
    final r = _result;
    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFFF2F6F7),
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'АКТИВНЫЕ ДАННЫЕ',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w800,
                fontFamily: 'monospace',
                letterSpacing: 0.8,
                color: Color(0xFF607681),
              ),
            ),
            const SizedBox(height: 10),
            _inspectorStatusCard(),
            if (widget.organizationAccess.organizationId != null) ...[
              const SizedBox(height: 8),
              _jobInspectorSection(),
            ],
            const SizedBox(height: 8),
            _referenceProfilesInspector(),
            const SizedBox(height: 8),
            _inspectorSection('Файлы', [
              _checkRow(
                'Эталон',
                _refImg != null ? 'готов' : 'не загружен',
                _refImg != null,
              ),
              _checkRow(
                'Отпечаток',
                _cmpImg != null ? 'готов' : 'не загружен',
                _cmpImg != null,
              ),
              _checkRow(
                'Профиль точек',
                _layoutProfile?.name ?? 'не выбран',
                _layoutProfile != null,
              ),
            ]),
            if (_calStep != 0) ...[
              const SizedBox(height: 8),
              _calibrationInspector(),
            ],
            if (r != null) ...[
              const SizedBox(height: 8),
              _inspectorSection('Метрики', [
                _metricLine('MAE', '${r.similarity.toStringAsFixed(1)}%'),
                if (r.labScore != null)
                  _metricLine(
                    'Lab score',
                    '${r.labScore!.toStringAsFixed(1)}%',
                  ),
                _metricLine('Отличий', '${r.diffPixels} px'),
                if (r.shiftDL != null || r.shiftDA != null)
                  _metricLine(
                    'Цвет',
                    _colorComment(r.shiftDL, r.shiftDA, r.shiftDB),
                  ),
              ]),
              const SizedBox(height: 8),
              _levelConclusionsSection(r),
              const SizedBox(height: 8),
              _technicalConclusionSection(r),
            ],
            const SizedBox(height: 8),
            _inspectorSection('OCR и коды', [
              _checkRow(
                'OCR',
                _ocrStage.status == 'OK' ? _ocrStage.metric : _ocrStage.status,
                _ocrStage.status == 'OK',
              ),
              _checkRow(
                'Штрихкоды',
                _barcodeStage.status == 'OK'
                    ? _barcodeStage.metric
                    : _barcodeStage.status,
                _barcodeStage.status == 'OK',
              ),
            ]),
            const SizedBox(height: 8),
            _aiInspectorSection(),
            if (r != null &&
                (_inspectionTool == _InspectionTool.point ||
                    _pointProbe != null)) ...[
              const SizedBox(height: 8),
              _pointProbePanel(),
            ],
            if (r != null && _showAreaLoupePanel) ...[
              const SizedBox(height: 8),
              _areaLoupePanel(),
            ],
            if (_compareStatus != null) ...[
              const SizedBox(height: 8),
              _compareProgressPanel(compact: true),
            ],
          ],
        ),
      ),
    );
  }

  Widget _inspectorStatusCard() {
    final r = _result;
    final status = r == null
        ? 'ОЖИДАНИЕ'
        : !_exactDeltaEReady
            ? 'ПРЕДВАРИТЕЛЬНО'
            : _shortStatus(r.score);
    final color = r == null || !_exactDeltaEReady
        ? AppTheme.blueDark
        : AppTheme.simColor(r.score);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        border: Border.all(color: color.withValues(alpha: 0.34)),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            status,
            style: TextStyle(
              fontSize: 16,
              color: color,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            r == null
                ? _referenceRestorePending
                    ? 'Восстанавливаю сохранённый эталон этой работы.'
                    : 'Загрузите эталон и образец, затем запустите сравнение.'
                : !_exactDeltaEReady
                    ? 'Сходство ${r.score.toStringAsFixed(1)}% · Delta E уровня 2'
                    : 'Сходство ${r.score.toStringAsFixed(1)}%',
            style: const TextStyle(fontSize: 11, color: Colors.black54),
          ),
        ],
      ),
    );
  }

  Future<void> _editJobNumber() async {
    await _loadCustomerDirectory();
    if (!mounted) return;
    var jobNumberInput = _currentJobNumber;
    var requestedCustomerInput = _requestedCustomerName;
    var selectedCustomerId = _selectedCustomerId;
    var selectedCustomerName = _selectedCustomerName;
    var customerNotFound =
        !_customerConfirmed && _requestedCustomerName.trim().isNotEmpty;
    if (!_customerDirectoryAvailable &&
        widget.organizationAccess.organizationId != null &&
        selectedCustomerId == null) {
      customerNotFound = true;
    }
    String? validationError;
    final selectedCustomer = _organizationCustomers
        .where((customer) => customer.id == selectedCustomerId)
        .firstOrNull;
    final value = await showDialog<_JobSelectionDraft>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Работа и заказчик'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextFormField(
                    initialValue: jobNumberInput,
                    autofocus: true,
                    decoration: const InputDecoration(
                      labelText: 'Номер работы из техзадания',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (text) => jobNumberInput = text,
                  ),
                  if (widget.organizationAccess.organizationId != null) ...[
                    const SizedBox(height: 12),
                    if (!_customerDirectoryAvailable)
                      const Text(
                        'Справочник временно недоступен. Введите название заказчика из техзадания.',
                        style: TextStyle(
                          fontSize: 11,
                          color: Colors.black54,
                        ),
                      )
                    else if (!customerNotFound)
                      Autocomplete<OrganizationCustomer>(
                        initialValue: TextEditingValue(
                          text: selectedCustomer?.displayLabel ?? '',
                        ),
                        displayStringForOption: (customer) =>
                            customer.displayLabel,
                        optionsBuilder: (text) {
                          final query = text.text.trim().toLowerCase();
                          return _organizationCustomers
                              .where(
                                (customer) =>
                                    query.isEmpty ||
                                    customer.code
                                        .toLowerCase()
                                        .contains(query) ||
                                    customer.name.toLowerCase().contains(query),
                              )
                              .take(10);
                        },
                        onSelected: (customer) {
                          setDialogState(() {
                            selectedCustomerId = customer.id;
                            selectedCustomerName = customer.name;
                            validationError = null;
                          });
                        },
                        fieldViewBuilder: (
                          context,
                          textController,
                          focusNode,
                          onSubmitted,
                        ) {
                          return TextField(
                            controller: textController,
                            focusNode: focusNode,
                            decoration: const InputDecoration(
                              labelText: 'Заказчик: код или название',
                              border: OutlineInputBorder(),
                            ),
                            onChanged: (text) {
                              final selected = _organizationCustomers
                                  .where(
                                    (customer) =>
                                        customer.id == selectedCustomerId,
                                  )
                                  .firstOrNull;
                              if (selected == null ||
                                  text != selected.displayLabel) {
                                selectedCustomerId = null;
                                selectedCustomerName = '';
                              }
                            },
                            onSubmitted: (_) => onSubmitted(),
                          );
                        },
                      ),
                    CheckboxListTile(
                      value: customerNotFound,
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: const Text(
                        'Заказчик не найден',
                        style: TextStyle(fontSize: 12),
                      ),
                      subtitle: const Text(
                        'Проверка продолжится, администратор получит заявку.',
                        style: TextStyle(fontSize: 10),
                      ),
                      onChanged: _customerDirectoryAvailable
                          ? (checked) => setDialogState(() {
                                customerNotFound = checked == true;
                                validationError = null;
                              })
                          : null,
                    ),
                    if (customerNotFound)
                      TextFormField(
                        initialValue: requestedCustomerInput,
                        decoration: const InputDecoration(
                          labelText: 'Название точно как в техзадании',
                          border: OutlineInputBorder(),
                        ),
                        onChanged: (text) => requestedCustomerInput = text,
                      ),
                  ],
                  if (validationError != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      validationError!,
                      style: const TextStyle(
                        fontSize: 11,
                        color: Colors.red,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () {
                final number = jobNumberInput.trim();
                final requestedName = requestedCustomerInput.trim();
                if (number.isEmpty) {
                  setDialogState(
                    () => validationError = 'Введите номер работы.',
                  );
                  return;
                }
                if (widget.organizationAccess.organizationId != null &&
                    !customerNotFound &&
                    selectedCustomerId == null) {
                  setDialogState(
                    () => validationError = 'Выберите заказчика из списка.',
                  );
                  return;
                }
                if (widget.organizationAccess.organizationId != null &&
                    customerNotFound &&
                    requestedName.length < 2) {
                  setDialogState(
                    () => validationError =
                        'Введите название заказчика из техзадания.',
                  );
                  return;
                }
                Navigator.pop(
                  dialogContext,
                  _JobSelectionDraft(
                    jobNumber: number,
                    customerId: customerNotFound ? null : selectedCustomerId,
                    customerName: customerNotFound ? '' : selectedCustomerName,
                    requestedCustomerName:
                        customerNotFound ? requestedName : '',
                  ),
                );
              },
              child: const Text('Продолжить'),
            ),
          ],
        ),
      ),
    );
    if (value == null || !mounted) return;
    setState(() {
      _jobNumber = value.jobNumber;
      _selectedCustomerId = value.customerId;
      _selectedCustomerName = value.customerName;
      _requestedCustomerName = value.requestedCustomerName;
      _customerConfirmed = value.customerId != null;
      _cloudJobId = null;
      _sampleNo = _nextSampleNumberFor();
    });

    final organizationId = widget.organizationAccess.organizationId;
    if (organizationId == null) return;
    try {
      final job = await _productionJobService.openJob(
        organizationId: organizationId,
        jobNumber: value.jobNumber,
        customerId: value.customerId,
        requestedCustomerName: value.requestedCustomerName.isEmpty
            ? null
            : value.requestedCustomerName,
      );
      if (!mounted) return;
      setState(() {
        _cloudJobId = job.jobId;
        _selectedCustomerId = job.customerId;
        _selectedCustomerName = job.customerConfirmed ? job.customerName : '';
        _requestedCustomerName = job.customerConfirmed ? '' : job.customerName;
        _customerConfirmed = job.customerConfirmed;
      });
    } catch (_) {
      if (mounted) {
        xpDlg(
          context,
          'Работа сохранена локально',
          'Проверку можно продолжать. После подключения миграции 012 или восстановления сети повторно откройте «Работа и заказчик», чтобы создать связь с организацией.',
        );
      }
    }
  }

  Widget _jobInspectorSection() {
    final hasJob = _currentJobNumber.isNotEmpty;
    final referenceLabel = _savedRefLabel ?? _layoutProfile?.name;
    final aiPerformed =
        _aiResult != null || (_currentProtocol?.aiAnalysisPerformed ?? false);
    final aiVerdict = _aiResult?.verdict ?? _currentProtocol?.aiVerdict ?? '';
    final aiStatus = _aiLoading
        ? 'выполняется'
        : aiPerformed
            ? 'выполнен${aiVerdict.isEmpty ? '' : ' · $aiVerdict'}'
            : 'не выполнялся';
    return _inspectorSection('Работа и образец', [
      _jobInfoTile(
        'Работа',
        hasJob ? _currentJobNumber : 'не задана',
        hasJob,
        maxLines: 2,
      ),
      const SizedBox(height: 6),
      if (widget.organizationAccess.organizationId != null) ...[
        _jobInfoTile(
          _customerConfirmed ? 'Заказчик' : 'Заказчик · не подтверждён',
          _currentCustomerName.isEmpty ? 'не выбран' : _currentCustomerName,
          _currentCustomerName.isNotEmpty,
        ),
        const SizedBox(height: 6),
      ],
      Row(
        children: [
          Expanded(
            child: _jobInfoTile(
              'Эталон',
              referenceLabel ?? 'не выбран',
              referenceLabel != null,
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: _jobInfoTile(
              'Образец',
              '№$_sampleNo',
              _cmpImg != null,
            ),
          ),
        ],
      ),
      const SizedBox(height: 6),
      _jobInfoTile('AI-анализ', aiStatus, aiPerformed || _aiLoading),
    ]);
  }

  Widget _jobInfoTile(
    String label,
    String value,
    bool active, {
    int maxLines = 1,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
      decoration: BoxDecoration(
        color: active ? const Color(0xFFEAF6F8) : const Color(0xFFF7F9FA),
        border: Border.all(
          color: active ? const Color(0xFF8ACDD5) : const Color(0xFFD8E2E6),
        ),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 9,
            color: Colors.black54,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 2),
        Tooltip(
          message: value,
          child: Text(
            value,
            maxLines: maxLines,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w900),
          ),
        ),
      ]),
    );
  }

  Widget _referenceProfilesInspector() {
    if (_savedReferences.isEmpty) {
      return _inspectorSection('Эталоны', [
        const Text(
          'Сохранённых эталонов пока нет. После калибровки профиль появится здесь.',
          style: TextStyle(fontSize: 11, height: 1.35, color: Colors.black54),
        ),
      ]);
    }
    return _inspectorSection('Эталоны', [
      ..._savedReferences.take(6).map((item) {
        final selected = item.id == _activeReferenceId;
        final points = item.layoutProfile?.refAnchors.length ?? 0;
        return Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: InkWell(
            onTap: () => _activateSavedReference(item),
            borderRadius: BorderRadius.circular(8),
            child: Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: selected ? const Color(0xFFEAF6FC) : Colors.white,
                border: Border.all(
                  color: selected ? AppTheme.blue : AppTheme.border,
                ),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(children: [
                Icon(
                  selected ? Icons.radio_button_checked : Icons.image,
                  size: 16,
                  color: selected ? AppTheme.blue : Colors.black54,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.label,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        points == 0 ? 'точки не сохранены' : '$points точек',
                        style: const TextStyle(
                          fontSize: 10,
                          color: Colors.black54,
                        ),
                      ),
                    ],
                  ),
                ),
              ]),
            ),
          ),
        );
      }),
    ]);
  }

  Widget _calibrationInspector() {
    final text = _calStep == 1
        ? 'Эталон: ${_tempRefPts.length} / $_minAnchorPts точки, до $_maxAnchorPts по выбору оператора'
        : _calStep == 2
            ? 'Образец: ${_tempCmpPts.length} / ${_tempRefPts.length} точек'
            : 'Расчёт совмещения...';
    return _inspectorSection('Точки', [
      Text(text, style: const TextStyle(fontSize: 11, height: 1.35)),
      const SizedBox(height: 6),
      Text(
        _calStep == 1
            ? 'Ставьте четыре быстрые точки по понятным местам. Пятую добавляйте только при сильной перспективе.'
            : _calStep == 2
                ? 'Сверху показан мини-эталон: переносите точки по номерам, без запоминания на память.'
                : 'Идёт расчёт совмещения.',
        style: const TextStyle(fontSize: 11, color: Colors.black54),
      ),
    ]);
  }

  Widget _aiInspectorSection() {
    if (_aiLoading) {
      return _inspectorSection('AI анализ', const [
        Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            SizedBox(width: 10),
            Text('AI анализирует изображения...',
                style: TextStyle(fontSize: 11)),
          ]),
        ),
      ]);
    }

    final ai = _aiResult;
    if (ai == null) {
      return _inspectorSection('AI анализ', const [
        Text(
          'Запустите AI-проверку в строке образца или меню сравнения.',
          style: TextStyle(fontSize: 11, height: 1.4, color: Colors.black54),
        ),
      ]);
    }

    return _inspectorSection('AI анализ', _aiReportContent(ai));
  }

  List<Widget> _aiReportContent(AiAnalysis ai) {
    return [
      _aiVerdictBadge(ai),
      if (ai.issues.isNotEmpty) ...[
        const SizedBox(height: 8),
        ...ai.issues.map(_aiIssueTile),
      ],
      if (ai.recommendations.isNotEmpty) ...[
        const SizedBox(height: 8),
        const Text(
          'Рекомендации',
          style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 4),
        ...ai.recommendations.map(
          (text) => Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('• ', style: TextStyle(fontSize: 11)),
              Expanded(
                child: Text(
                  text,
                  style: const TextStyle(fontSize: 11, height: 1.35),
                ),
              ),
            ]),
          ),
        ),
      ],
    ];
  }

  Widget _technicalConclusionSection(CompareResult r) {
    final shift = _layoutProfile?.reprojError;
    final defectZones = r.defectZoneCount ?? 0;
    final maxDe = r.maxDeltaE;
    final meanDe = r.meanDeltaE;
    final defectArea = r.defectAreaPercent;
    return _inspectorSection('Техническое заключение', [
      _verdictBanner(_technicalVerdict(r, shift)),
      const SizedBox(height: 6),
      _metricLine(
        'Макс. ΔE',
        maxDe == null ? 'нет данных' : maxDe.toStringAsFixed(1),
      ),
      _metricLine(
        'Среднее ΔE',
        meanDe == null ? 'нет данных' : meanDe.toStringAsFixed(1),
      ),
      _metricLine(
        'Пятна/зоны',
        defectZones == 0
            ? 'не обнаружены'
            : '$defectZones зон${defectArea == null ? '' : ' · ${defectArea.toStringAsFixed(1)}%'}',
      ),
      _metricLine(
        'Смещение',
        shift == null ? 'нет профиля' : '${shift.toStringAsFixed(1)} px',
      ),
      _metricLine('Цвет', _colorComment(r.shiftDL, r.shiftDA, r.shiftDB)),
    ]);
  }

  Widget _levelConclusionsSection(CompareResult r) {
    final items = _levelConclusions(r);
    return _inspectorSection(
      'Заключение по уровням',
      [
        for (final item in items) ...[
          _levelConclusionTile(item),
          if (item != items.last) const SizedBox(height: 6),
        ],
      ],
    );
  }

  List<_LevelConclusion> _levelConclusions(CompareResult r) {
    return [
      _backgroundConclusion(r),
      _detailConclusion(r),
      _precisionConclusion(r),
    ];
  }

  _LevelConclusion _backgroundConclusion(CompareResult r) {
    final meanDe = _meanOf(r.labLevel1) ?? _meanOf(r.labLevel0) ?? r.meanDeltaE;
    final maxDe =
        _maxNullable(_maxOf(r.labLevel1), _maxOf(r.labLevel0)) ?? r.maxDeltaE;
    final colorShift = (r.shiftDL?.abs() ?? 0) > 2 ||
        (r.shiftDA?.abs() ?? 0) > 3 ||
        (r.shiftDB?.abs() ?? 0) > 3;
    final status = (meanDe ?? 0) >= 9 || (maxDe ?? 0) >= 18
        ? 'Критично'
        : (meanDe ?? 0) >= 3 || (maxDe ?? 0) >= 6 || colorShift
            ? 'Проверить'
            : 'OK';
    final metric = _deMetric(meanDe, maxDe);
    final message = status == 'OK'
        ? 'Фон и общий тон стабильны.'
        : 'Есть общий сдвиг фона/тона: ${_colorComment(r.shiftDL, r.shiftDA, r.shiftDB)}.';
    return _LevelConclusion(
      key: 'background',
      title: 'Фон и общий тон',
      status: status,
      message: message,
      metric: metric,
    );
  }

  _LevelConclusion _detailConclusion(CompareResult r) {
    final meanDe = _meanOf(r.labLevel2) ?? _meanOf(r.labLevel3) ?? r.meanDeltaE;
    final maxDe = _maxOf(r.labLevel2) ?? _maxOf(r.labLevel3) ?? r.maxDeltaE;
    final zones = _countAbove(r.labLevel2, 6.0) ??
        _countAbove(r.labLevel3, 6.0) ??
        r.defectZoneCount ??
        0;
    final status = (meanDe ?? 0) >= 9 || (maxDe ?? 0) >= 18 || zones >= 24
        ? 'Критично'
        : (meanDe ?? 0) >= 3 || (maxDe ?? 0) >= 6 || zones > 0
            ? 'Проверить'
            : 'OK';
    final message = status == 'OK'
        ? 'Детали изображения, предметы и тон объектов совпадают.'
        : 'Есть отклонения в деталях: $zones зон выше ΔE 6.';
    return _LevelConclusion(
      key: 'details',
      title: 'Детали изображения',
      status: status,
      message: message,
      metric: _deMetric(meanDe, maxDe),
    );
  }

  _LevelConclusion _precisionConclusion(CompareResult r) {
    final maxDe = r.maxDeltaE;
    final zones = r.defectZoneCount ?? 0;
    final area = r.defectAreaPercent ?? 0;
    final status = (maxDe ?? 0) >= 18 || zones >= 36 || area >= 8
        ? 'Критично'
        : (maxDe ?? 0) >= 6 || zones > 0 || area >= 0.5
            ? 'Проверить'
            : 'OK';
    final message = status == 'OK'
        ? 'Точки, мусор и мелкие локальные дефекты не обнаружены.'
        : 'Обнаружены мелкие локальные дефекты: $zones зон, ${area.toStringAsFixed(1)}% площади.';
    return _LevelConclusion(
      key: 'precision',
      title: 'Точки и мусор',
      status: status,
      message: message,
      metric: maxDe == null
          ? 'нет ΔE'
          : 'max ΔE ${maxDe.toStringAsFixed(1)} · ${area.toStringAsFixed(1)}%',
    );
  }

  Widget _levelConclusionTile(_LevelConclusion item) {
    final color = _statusColor(item.status);
    return Container(
      padding: const EdgeInsets.all(9),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        border: Border.all(color: color.withValues(alpha: 0.45)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              item.status,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 9,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              item.title,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
            ),
          ),
        ]),
        const SizedBox(height: 5),
        Text(item.message, style: const TextStyle(fontSize: 11, height: 1.35)),
        const SizedBox(height: 3),
        Text(
          item.metric,
          style: const TextStyle(fontSize: 10, color: Colors.black54),
        ),
      ]),
    );
  }

  Color _statusColor(String status) {
    return status == 'Критично'
        ? AppTheme.simLow
        : status == 'Проверить' || status == 'Контроль'
            ? AppTheme.simMid
            : AppTheme.simHigh;
  }

  double? _maxNullable(double? a, double? b) {
    if (a == null) return b;
    if (b == null) return a;
    return max(a, b);
  }

  String _deMetric(double? meanDe, double? maxDe) {
    final mean = meanDe == null ? 'нет' : meanDe.toStringAsFixed(1);
    final maxValue = maxDe == null ? 'нет' : maxDe.toStringAsFixed(1);
    return 'среднее ΔE $mean · max ΔE $maxValue';
  }

  Widget _verdictBanner(String text) {
    final lower = text.toLowerCase();
    final color = lower.contains('крит')
        ? AppTheme.simLow
        : lower.contains('вним')
            ? AppTheme.simMid
            : AppTheme.simHigh;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        border: Border.all(color: color.withValues(alpha: 0.5)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12,
          height: 1.35,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }

  String _technicalVerdict(CompareResult r, double? shiftPx) {
    final maxDe = r.maxDeltaE ?? 0;
    final meanDe = r.meanDeltaE ?? 0;
    final defectZones = r.defectZoneCount ?? 0;
    final shift = shiftPx ?? 0;
    if (maxDe >= 18 || meanDe >= 9 || defectZones >= 36 || shift >= 6) {
      return 'Критичные отклонения: требуется остановить и проверить макет, совмещение и печать.';
    }
    if (maxDe >= 6 || meanDe >= 3 || defectZones > 0 || shift >= 2) {
      return 'Есть отклонения: проверьте подсвеченные зоны и решите по допускам тиража.';
    }
    return 'Существенных отклонений не обнаружено.';
  }

  Widget _inspectorSection(String title, List<Widget> children) {
    return Container(
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: const Color(0xFFD8E2E6)),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 7),
          ...children,
        ],
      ),
    );
  }

  Widget _checkRow(String label, String value, bool ok) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: Row(
        children: [
          Icon(
            ok ? Icons.check_circle : Icons.radio_button_unchecked,
            size: 14,
            color: ok ? AppTheme.simHigh : Colors.grey,
          ),
          const SizedBox(width: 6),
          Expanded(child: Text(label, style: const TextStyle(fontSize: 11))),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.right,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                color: ok ? Colors.black87 : Colors.black45,
                fontWeight: ok ? FontWeight.w600 : FontWeight.normal,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _metricLine(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 74,
            child: Text(
              label,
              style: const TextStyle(fontSize: 10, color: Colors.black54),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  Widget _xpWindow({
    required String title,
    required Widget child,
    Widget? trailing,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: AppTheme.silver,
        border: Border.all(color: AppTheme.border),
        boxShadow: AppTheme.shadowSubtle,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(8, 5, 6, 5),
            decoration: const BoxDecoration(gradient: AppTheme.blueGrad),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                if (trailing != null) trailing,
              ],
            ),
          ),
          child,
        ],
      ),
    );
  }

  Widget _toolBtn(
    IconData icon,
    String tip,
    VoidCallback? onTap, {
    bool primary = false,
    bool danger = false,
  }) {
    final enabled = onTap != null;
    final bg = danger
        ? const Color(0xFFB4232A)
        : primary
            ? const Color(0xFF2563EB)
            : const Color(0xFFF8FAFC);
    final border = danger
        ? const Color(0xFF7F1D1D)
        : primary
            ? const Color(0xFF1D4ED8)
            : const Color(0xFFCBD5E1);
    final fg = primary || danger ? Colors.white : const Color(0xFF1F2937);
    return Tooltip(
      message: tip,
      child: GestureDetector(
        onTap: onTap,
        child: Opacity(
          opacity: enabled ? 1 : 0.35,
          child: Container(
            width: 34,
            height: 32,
            margin: const EdgeInsets.only(left: 6),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: border),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x260F172A),
                  blurRadius: 7,
                  offset: Offset(0, 3),
                ),
                BoxShadow(
                  color: Color(0x55FFFFFF),
                  blurRadius: 1,
                  offset: Offset(0, -1),
                ),
              ],
            ),
            child: Icon(icon, size: 18, color: fg),
          ),
        ),
      ),
    );
  }

  Widget _aiVerdictBadge(AiAnalysis ai) {
    final colors = {
      'отлично': AppTheme.simHigh,
      'хорошо': AppTheme.simHigh,
      'удовлетворительно': AppTheme.simMid,
      'плохо': AppTheme.simLow,
    };
    final color = colors[ai.verdict] ?? AppTheme.simMid;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                ai.verdict.toUpperCase(),
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: color,
                ),
              ),
              const Spacer(),
              Text(
                '${ai.score.toStringAsFixed(0)}%',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: color,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(ai.summary, style: const TextStyle(fontSize: 11, height: 1.5)),
        ],
      ),
    );
  }

  Widget _aiIssueTile(PrintIssue issue) {
    final color = Color(issue.severityColor);
    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        border: Border(left: BorderSide(color: color, width: 3)),
        color: color.withValues(alpha: 0.05),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                issue.type,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  color: color,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                '• ${issue.severity}',
                style: TextStyle(fontSize: 10, color: color),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  issue.location,
                  style: const TextStyle(fontSize: 10, color: Colors.grey),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            issue.description,
            style: const TextStyle(fontSize: 11, height: 1.4),
          ),
        ],
      ),
    );
  }

  // Карта ΔE поверх канонического ref/cmp — оба в одной системе координат,
  // что и diffL3 (см. compareImages в OpenCvPlugin.kt), наложение точное.
  // _cmpAligned/_cmpImg сюда НЕ годятся — они в другом масштабе/letterbox
  // и дают видимое смещение подсветки относительно картинки.
  // Ползунок кросс-фейдит эталон → образец, подсветка отличий проявляется
  // вместе с образцом.
  Widget _diffOverlay(
    Uint8List? diffPng,
    Uint8List? canonRef,
    Uint8List? canonCmp,
    TransformationController ctrl, {
    required Size imageSize,
    bool recognition = false,
  }) {
    final Uint8List? refBase = canonRef ?? _refImg;
    final Uint8List? cmpBase = canonCmp ?? _cmpAligned ?? _cmpImg;
    return ClipRect(
      child: AspectRatio(
        aspectRatio: 16 / 9,
        child: Container(
          color: AppTheme.canvas,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final boxSize = Size(constraints.maxWidth, constraints.maxHeight);
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: refBase != null &&
                        cmpBase != null &&
                        !_pointProbeBusy &&
                        _inspectionTool == _InspectionTool.point
                    ? (details) => unawaited(
                          _sampleResultPoint(
                            local: details.localPosition,
                            viewportSize: boxSize,
                            imageSize: imageSize,
                            refBytes: refBase,
                            cmpBytes: cmpBase,
                            ctrl: ctrl,
                          ),
                        )
                    : null,
                child: Stack(children: [
                  InteractiveViewer(
                    transformationController: ctrl,
                    boundaryMargin: const EdgeInsets.all(double.infinity),
                    minScale: 0.5,
                    maxScale: 8.0,
                    panEnabled: _ctrlHeld,
                    scaleEnabled: _ctrlHeld,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (refBase != null)
                          _uiImage(refBase, fit: BoxFit.contain),
                        if (cmpBase != null)
                          Opacity(
                            opacity: _diffSlider,
                            child: _uiImage(cmpBase, fit: BoxFit.contain),
                          ),
                        if (diffPng != null)
                          Opacity(
                            opacity: _diffSlider,
                            child: _uiImage(diffPng, fit: BoxFit.contain),
                          ),
                        if (recognition)
                          _recognitionLayer(
                            reference: _diffSlider < .5,
                            comparison: true,
                            aligned: _diffSlider >= .5 && _cmpAligned != null,
                            imageSize: imageSize,
                          ),
                        if (_pointProbe != null)
                          CustomPaint(
                            painter: _ProbePointPainter(
                              normalized: _pointProbe!.normalized,
                              imageSize: _pointProbe!.imageSize,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (_loupeDraftRect != null || _areaLoupe != null)
                    Positioned.fill(
                      key: const ValueKey('loupe-outline-layer'),
                      child: SelectionOutline(
                        key: const ValueKey('loupe-selection-outline'),
                        normalized:
                            _loupeDraftRect ?? _areaLoupe!.normalizedRect,
                        imageSize: _loupeImageSize ??
                            _areaLoupe?.imageSize ??
                            Size.zero,
                        controller: ctrl,
                        color: Colors.white,
                        strokeWidth: 2,
                      ),
                    ),
                  if (refBase != null &&
                      cmpBase != null &&
                      (_inspectionTool == _InspectionTool.loupe ||
                          _loupeDragStart != null))
                    Positioned.fill(
                      // Keep the recognizer alive when the outline is inserted.
                      key: const ValueKey('loupe-input-layer'),
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onPanStart: (details) => _startAreaLoupeSelection(
                          local: details.localPosition,
                          viewportSize: boxSize,
                          imageSize: imageSize,
                          ctrl: ctrl,
                        ),
                        onPanUpdate: (details) => _updateAreaLoupeSelection(
                          local: details.localPosition,
                          viewportSize: boxSize,
                          imageSize: imageSize,
                          ctrl: ctrl,
                        ),
                        onPanEnd: (_) => _finishAreaLoupeSelection(
                          viewportSize: boxSize,
                          imageSize: imageSize,
                          ctrl: ctrl,
                        ),
                      ),
                    ),
                ]),
              );
            },
          ),
        ),
      ),
    );
  }

  Future<void> _sampleResultPoint({
    required Offset local,
    required Size viewportSize,
    required Size imageSize,
    required Uint8List refBytes,
    required Uint8List cmpBytes,
    required TransformationController ctrl,
  }) async {
    if (_pointProbeBusy) return;
    final scenePoint = ctrl.toScene(local);
    final rect = _containedImageRect(viewportSize, imageSize);
    if (!rect.contains(scenePoint)) return;

    final nx = ((scenePoint.dx - rect.left) / rect.width).clamp(0.0, 1.0);
    final ny = ((scenePoint.dy - rect.top) / rect.height).clamp(0.0, 1.0);
    setState(() => _pointProbeBusy = true);

    late final PointColorMeasurement refMeasurement;
    late final PointColorMeasurement cmpMeasurement;
    var measuredImageSize = imageSize;
    try {
      if (web_worker.isWebCompareWorkerSupported) {
        final workerResult = await web_worker.runWebPointWorker(
          reference: refBytes,
          sample: cmpBytes,
          normalizedX: nx,
          normalizedY: ny,
          diameterMm: _measurementSettings.aperture.diameterMm,
          pixelsPerMm: AppConfig.canonicalPixelsPerMm,
        );
        refMeasurement = PointColorMeasurement(
          lab: LabColor(
            (workerResult['refL'] as num).toDouble(),
            (workerResult['refA'] as num).toDouble(),
            (workerResult['refB'] as num).toDouble(),
          ),
          red: (workerResult['refRed'] as num).toDouble(),
          green: (workerResult['refGreen'] as num).toDouble(),
          blue: (workerResult['refBlue'] as num).toDouble(),
          sampledPixels: workerResult['refSampledPixels'] as int,
        );
        cmpMeasurement = PointColorMeasurement(
          lab: LabColor(
            (workerResult['sampleL'] as num).toDouble(),
            (workerResult['sampleA'] as num).toDouble(),
            (workerResult['sampleB'] as num).toDouble(),
          ),
          red: (workerResult['sampleRed'] as num).toDouble(),
          green: (workerResult['sampleGreen'] as num).toDouble(),
          blue: (workerResult['sampleBlue'] as num).toDouble(),
          sampledPixels: workerResult['sampleSampledPixels'] as int,
        );
        measuredImageSize = Size(
          (workerResult['refWidth'] as int).toDouble(),
          (workerResult['refHeight'] as int).toDouble(),
        );
      } else {
        final ref = img.decodeImage(refBytes);
        final cmp = img.decodeImage(cmpBytes);
        if (ref == null || cmp == null) {
          throw StateError('Не удалось прочитать изображения');
        }
        final rx = (nx * (ref.width - 1)).round().clamp(0, ref.width - 1);
        final ry = (ny * (ref.height - 1)).round().clamp(0, ref.height - 1);
        final cx = (nx * (cmp.width - 1)).round().clamp(0, cmp.width - 1);
        final cy = (ny * (cmp.height - 1)).round().clamp(0, cmp.height - 1);
        refMeasurement = ColorMeasurementEngine.measurePoint(
          ref,
          x: rx,
          y: ry,
          settings: _measurementSettings,
          pixelsPerMm: AppConfig.canonicalPixelsPerMm,
        );
        cmpMeasurement = ColorMeasurementEngine.measurePoint(
          cmp,
          x: cx,
          y: cy,
          settings: _measurementSettings,
          pixelsPerMm: AppConfig.canonicalPixelsPerMm,
        );
        measuredImageSize = Size(
          ref.width.toDouble(),
          ref.height.toDouble(),
        );
      }
      if (!mounted || _inspectionTool != _InspectionTool.point) return;

      var refLab = refMeasurement.lab;
      var cmpLab = cmpMeasurement.lab;
      var refDensity = OpticalDensityMeasurement.imageRelativeFromRgb(
        refMeasurement.red,
        refMeasurement.green,
        refMeasurement.blue,
      );
      var cmpDensity = OpticalDensityMeasurement.imageRelativeFromRgb(
        cmpMeasurement.red,
        cmpMeasurement.green,
        cmpMeasurement.blue,
      );
      final calibrationProfile = _cameraCalibrationProfile;
      final calibrationModel = calibrationProfile?.model;
      if (calibrationProfile?.enabled == true && calibrationModel != null) {
        if (calibrationModel.hasLab) {
          final calibratedRefLab = calibrationModel.labForRgb(
            refMeasurement.red,
            refMeasurement.green,
            refMeasurement.blue,
          );
          final calibratedCmpLab = calibrationModel.labForRgb(
            cmpMeasurement.red,
            cmpMeasurement.green,
            cmpMeasurement.blue,
          );
          refLab = LabColor(
            calibratedRefLab.l,
            calibratedRefLab.a,
            calibratedRefLab.b,
          );
          cmpLab = LabColor(
            calibratedCmpLab.l,
            calibratedCmpLab.a,
            calibratedCmpLab.b,
          );
        }
        final calibratedRefDensity = calibrationModel.densityForRgb(
          refMeasurement.red,
          refMeasurement.green,
          refMeasurement.blue,
        );
        final calibratedCmpDensity = calibrationModel.densityForRgb(
          cmpMeasurement.red,
          cmpMeasurement.green,
          cmpMeasurement.blue,
        );
        final calibratedDensityReady =
            calibrationModel.densityAnchors != null ||
                calibrationModel.validationDensityMae != null;
        if (calibratedDensityReady && calibratedRefDensity != null) {
          refDensity = OpticalDensityMeasurement(
            cyan: calibratedRefDensity.c,
            magenta: calibratedRefDensity.m,
            yellow: calibratedRefDensity.y,
            black: calibratedRefDensity.k,
          );
        }
        if (calibratedDensityReady && calibratedCmpDensity != null) {
          cmpDensity = OpticalDensityMeasurement(
            cyan: calibratedCmpDensity.c,
            magenta: calibratedCmpDensity.m,
            yellow: calibratedCmpDensity.y,
            black: calibratedCmpDensity.k,
          );
        }
      }
      setState(() {
        _pointProbe = _PointProbe(
          normalized: Offset(nx, ny),
          imageSize: measuredImageSize,
          refLab: _LabColor.fromLab(refLab),
          cmpLab: _LabColor.fromLab(cmpLab),
          refDensity: refDensity,
          cmpDensity: cmpDensity,
          deltaE: ColorDifferenceCalculator.deltaE(
            refLab,
            cmpLab,
            _measurementSettings.deltaEFormula,
          ),
          formulaLabel: _measurementSettings.deltaEFormula.shortLabel,
          measurementSource:
              calibrationProfile?.enabled == true && calibrationModel != null
                  ? calibrationModel.validationDensityMae == null
                      ? 'профиль ${calibrationProfile!.name} · D по изображению'
                      : 'профиль ${calibrationProfile!.name}'
                  : 'по изображению',
          apertureLabel: _measurementSettings.aperture.label,
          sampledPixels: min(
            refMeasurement.sampledPixels,
            cmpMeasurement.sampledPixels,
          ),
        );
      });
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось измерить точку: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _pointProbeBusy = false);
    }
  }

  void _startAreaLoupeSelection({
    required Offset local,
    required Size viewportSize,
    required Size imageSize,
    required TransformationController ctrl,
  }) {
    final p = _normalizedOverlayPoint(
      local: local,
      viewportSize: viewportSize,
      imageSize: imageSize,
      ctrl: ctrl,
    );
    if (p == null) return;
    setState(() {
      _loupeDragStart = p;
      _loupeDraftRect = Rect.fromPoints(p, p);
      _loupeImageSize = imageSize;
    });
  }

  void _updateAreaLoupeSelection({
    required Offset local,
    required Size viewportSize,
    required Size imageSize,
    required TransformationController ctrl,
  }) {
    final start = _loupeDragStart;
    if (start == null) return;
    final p = _normalizedOverlayPoint(
      local: local,
      viewportSize: viewportSize,
      imageSize: imageSize,
      ctrl: ctrl,
    );
    if (p == null) return;
    setState(() {
      _loupeDraftRect = _normalizedRectFromPoints(start, p);
      _loupeImageSize = imageSize;
    });
  }

  void _finishAreaLoupeSelection({
    required Size viewportSize,
    required Size imageSize,
    required TransformationController ctrl,
  }) {
    final draft = _loupeDraftRect;
    if (draft == null) return;
    final normalized = _expandLoupeRect(draft);
    final refCrop = _cropSizeForImage(imageSize, normalized);
    setState(() {
      _areaLoupe = _AreaLoupe(
        normalizedRect: normalized,
        imageSize: imageSize,
        refWidth: refCrop.width,
        refHeight: refCrop.height,
        cmpWidth: refCrop.width,
        cmpHeight: refCrop.height,
      );
      _loupeDraftRect = null;
      _loupeDragStart = null;
      _loupeImageSize = imageSize;
    });
    _zoomComparisonToRect(
      normalized,
      viewportSize: viewportSize,
      imageSize: imageSize,
      ctrl: ctrl,
    );
  }

  void _zoomComparisonToRect(
    Rect normalized, {
    required Size viewportSize,
    required Size imageSize,
    required TransformationController ctrl,
  }) {
    final imageRect = _containedImageRect(viewportSize, imageSize);
    if (imageRect.width <= 0 || imageRect.height <= 0) return;
    final target = Rect.fromLTRB(
      imageRect.left + normalized.left * imageRect.width,
      imageRect.top + normalized.top * imageRect.height,
      imageRect.left + normalized.right * imageRect.width,
      imageRect.top + normalized.bottom * imageRect.height,
    );
    if (target.width <= 1 || target.height <= 1) return;
    final scale = (min(viewportSize.width / target.width,
                viewportSize.height / target.height) *
            0.86)
        .clamp(0.7, 8.0);
    final tx = viewportSize.width / 2 - target.center.dx * scale;
    final ty = viewportSize.height / 2 - target.center.dy * scale;
    ctrl.value = Matrix4.identity()
      ..translateByDouble(tx, ty, 0, 1)
      ..scaleByDouble(scale, scale, scale, 1);
  }

  Offset? _normalizedOverlayPoint({
    required Offset local,
    required Size viewportSize,
    required Size imageSize,
    required TransformationController ctrl,
  }) {
    final scenePoint = ctrl.toScene(local);
    final rect = _containedImageRect(viewportSize, imageSize);
    if (!rect.contains(scenePoint)) return null;
    return Offset(
      ((scenePoint.dx - rect.left) / rect.width).clamp(0.0, 1.0),
      ((scenePoint.dy - rect.top) / rect.height).clamp(0.0, 1.0),
    );
  }

  Rect _normalizedRectFromPoints(Offset a, Offset b) {
    return Rect.fromLTRB(
      min(a.dx, b.dx).clamp(0.0, 1.0),
      min(a.dy, b.dy).clamp(0.0, 1.0),
      max(a.dx, b.dx).clamp(0.0, 1.0),
      max(a.dy, b.dy).clamp(0.0, 1.0),
    );
  }

  Rect _expandLoupeRect(Rect rect) {
    const minSide = 0.035;
    var left = rect.left;
    var top = rect.top;
    var right = rect.right;
    var bottom = rect.bottom;
    if (right - left < minSide) {
      final c = (left + right) / 2;
      left = (c - minSide / 2).clamp(0.0, 1.0 - minSide);
      right = left + minSide;
    }
    if (bottom - top < minSide) {
      final c = (top + bottom) / 2;
      top = (c - minSide / 2).clamp(0.0, 1.0 - minSide);
      bottom = top + minSide;
    }
    return Rect.fromLTRB(left, top, right, bottom);
  }

  ({int width, int height}) _cropSizeForImage(Size imageSize, Rect normalized) {
    final width = max(1, (normalized.width * imageSize.width).round());
    final height = max(1, (normalized.height * imageSize.height).round());
    return (width: width, height: height);
  }

  Rect _containedImageRect(Size box, Size image) {
    if (box.width <= 0 ||
        box.height <= 0 ||
        image.width <= 0 ||
        image.height <= 0) {
      return Offset.zero & box;
    }
    final scale = min(box.width / image.width, box.height / image.height);
    final w = image.width * scale;
    final h = image.height * scale;
    return Rect.fromLTWH((box.width - w) / 2, (box.height - h) / 2, w, h);
  }

  // Текстовый комментарий о цветовом сдвиге образца относительно эталона.
  // da > 0 → образец краснее; da < 0 → зеленее
  // db > 0 → образец желтее;  db < 0 → синее
  // dL > 0 → образец темнее;  dL < 0 → светлее
  String _colorComment(double? dL, double? da, double? db) {
    if (dL == null && da == null && db == null) return 'Нет данных';
    final parts = <String>[];
    const thresh = 3.0; // порог значимости в единицах OpenCV Lab
    if (dL != null && dL.abs() > 2.0) {
      parts.add(
        dL > 0
            ? 'образец темнее на ${dL.abs().toStringAsFixed(1)} L*'
            : 'образец светлее на ${dL.abs().toStringAsFixed(1)} L*',
      );
    }
    if (da != null && da.abs() > thresh) {
      parts.add(
        da > 0
            ? 'смещение в красный (+${da.toStringAsFixed(1)} a*)'
            : 'смещение в зелёный (${da.toStringAsFixed(1)} a*)',
      );
    }
    if (db != null && db.abs() > thresh) {
      parts.add(
        db > 0
            ? 'смещение в жёлтый (+${db.toStringAsFixed(1)} b*)'
            : 'смещение в синий (${db.toStringAsFixed(1)} b*)',
      );
    }
    if (parts.isEmpty) return 'Общий тон в норме (глобальный сдвиг < порога)';
    return parts.join(' · ');
  }

  String _geometryStatusLine(CompareResult r) {
    final score = r.geometryScore;
    if (score == null) return 'Геометрия текста и штрихов: нет данных.';
    final shift = r.geometryShiftPx ?? 0;
    if (score >= 96 && shift <= 1.2) {
      return 'Геометрия текста и штрихов в норме.';
    }
    if (score >= 90) {
      return 'Геометрия текста и штрихов: есть небольшие отклонения.';
    }
    return 'Геометрия текста и штрихов требует проверки.';
  }
}

// Полноэкранный просмотр с зумом
class _FullScreenViewer extends StatelessWidget {
  final Uint8List bytes;
  const _FullScreenViewer({required this.bytes});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        elevation: 0,
      ),
      body: InteractiveViewer(
        minScale: 0.5,
        maxScale: 12.0,
        child: Center(child: Image.memory(bytes)),
      ),
    );
  }
}

// Якорная точка с цифрой рядом. Размер точки и подписи остаётся
// постоянным на экране независимо от зума InteractiveViewer — мы
// слушаем ctrl и компенсируем масштаб обратным Transform.scale, а
// смещение подписи от точки тоже пересчитываем через inv, чтобы оно
// не "разъезжалось" при увеличении.
class _AnchorPointMarker extends StatelessWidget {
  final TransformationController ctrl;
  final double x, y;
  final int index;
  final Color color;
  final Size? viewportSize;
  final bool emphasized;
  const _AnchorPointMarker({
    required this.ctrl,
    required this.x,
    required this.y,
    required this.index,
    this.color = Colors.red,
    this.viewportSize,
    this.emphasized = false,
  });

  static const double _dotSize = 12;
  static const double _activeDotSize = 17;
  static const double _labelOffset = 18;
  static const double _labelSize = 16;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: ctrl,
      builder: (_, __) {
        final scale = ctrl.value.getMaxScaleOnAxis();
        final inv = scale <= 0 ? 1.0 : 1 / scale;
        final off = _labelOffset * inv;
        final dotSize = emphasized ? _activeDotSize : _dotSize;
        var labelLeft = x + off;
        var labelTop = y - off - _labelSize;
        final viewport = viewportSize;
        if (viewport != null) {
          if (labelLeft + _labelSize > viewport.width - 2) {
            labelLeft = x - off - _labelSize;
          }
          if (labelTop < 2) labelTop = y + off;
          labelLeft = labelLeft.clamp(2.0, max(2.0, viewport.width - 18));
          labelTop = labelTop.clamp(2.0, max(2.0, viewport.height - 18));
        }
        return Stack(
          children: [
            Positioned(
              left: x - dotSize / 2,
              top: y - dotSize / 2,
              width: dotSize,
              height: dotSize,
              child: Transform.scale(
                scale: inv,
                child: Container(
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.14),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: color,
                      width: emphasized ? 2.4 : 1.8,
                    ),
                    boxShadow: const [
                      BoxShadow(color: Colors.black87, blurRadius: 3),
                    ],
                  ),
                  child: Center(
                    child: Container(
                      width: 3,
                      height: 3,
                      decoration: BoxDecoration(
                        color: color,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: labelLeft,
              top: labelTop,
              width: _labelSize,
              height: _labelSize,
              child: Transform.scale(
                scale: inv,
                child: Container(
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: Colors.black87,
                    borderRadius: BorderRadius.circular(3),
                    border: Border.all(color: color, width: 1),
                  ),
                  child: Text(
                    '$index',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 9,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _WorkflowAction {
  final String number;
  final String label;
  final IconData icon;
  final bool done;
  final bool active;
  final bool busy;
  final VoidCallback? onTap;

  const _WorkflowAction(
    this.number,
    this.label,
    this.icon, {
    required this.done,
    required this.active,
    this.busy = false,
    this.onTap,
  });
}

class _TimedStep {
  final String label;
  final Duration duration;

  const _TimedStep(this.label, this.duration);
}

class _LevelConclusion {
  final String key;
  final String title;
  final String status;
  final String message;
  final String metric;

  const _LevelConclusion({
    required this.key,
    required this.title,
    required this.status,
    required this.message,
    required this.metric,
  });
}

class _PointProbe {
  final Offset normalized;
  final Size imageSize;
  final _LabColor refLab;
  final _LabColor cmpLab;
  final OpticalDensityMeasurement refDensity;
  final OpticalDensityMeasurement cmpDensity;
  final double deltaE;
  final String formulaLabel;
  final String measurementSource;
  final String apertureLabel;
  final int sampledPixels;

  const _PointProbe({
    required this.normalized,
    required this.imageSize,
    required this.refLab,
    required this.cmpLab,
    required this.refDensity,
    required this.cmpDensity,
    required this.deltaE,
    required this.formulaLabel,
    required this.measurementSource,
    required this.apertureLabel,
    required this.sampledPixels,
  });
}

class _AreaLoupe {
  final Rect normalizedRect;
  final Size imageSize;
  final int refWidth;
  final int refHeight;
  final int cmpWidth;
  final int cmpHeight;

  const _AreaLoupe({
    required this.normalizedRect,
    required this.imageSize,
    required this.refWidth,
    required this.refHeight,
    required this.cmpWidth,
    required this.cmpHeight,
  });
}

class _LabColor {
  final double l;
  final double a;
  final double b;

  const _LabColor(this.l, this.a, this.b);

  factory _LabColor.fromLab(LabColor lab) => _LabColor(lab.l, lab.a, lab.b);

  String get label =>
      'L ${l.toStringAsFixed(1)}  a ${a.toStringAsFixed(1)}  b ${b.toStringAsFixed(1)}';
}

class _ImageBoundsPainter extends CustomPainter {
  final Rect rect;

  const _ImageBoundsPainter(this.rect);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white.withValues(alpha: 0.22)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    canvas.drawRect(rect, paint);
  }

  @override
  bool shouldRepaint(covariant _ImageBoundsPainter oldDelegate) {
    return oldDelegate.rect != rect;
  }
}

class ReferencePointHelperDialog extends StatefulWidget {
  final Uint8List bytes;
  final Size imageSize;
  final List<Offset> points;
  final int activeIndex;

  const ReferencePointHelperDialog({
    super.key,
    required this.bytes,
    required this.imageSize,
    required this.points,
    required this.activeIndex,
  });

  @override
  State<ReferencePointHelperDialog> createState() =>
      _ReferencePointHelperDialogState();
}

class _ReferencePointHelperDialogState
    extends State<ReferencePointHelperDialog> {
  final TransformationController _controller = TransformationController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _zoom(double factor) {
    final matrix = _controller.value.clone()
      ..multiply(Matrix4.diagonal3Values(factor, factor, 1));
    final scale = matrix.getMaxScaleOnAxis();
    if (scale < 1 || scale > 8) return;
    _controller.value = matrix;
  }

  void _focusActive(Size viewport, Rect imageRect) {
    final point = widget.points[widget.activeIndex - 1];
    final x =
        imageRect.left + point.dx / widget.imageSize.width * imageRect.width;
    final y =
        imageRect.top + point.dy / widget.imageSize.height * imageRect.height;
    const scale = 3.0;
    final matrix = Matrix4.diagonal3Values(scale, scale, 1)
      ..setTranslationRaw(
        viewport.width / 2 - x * scale,
        viewport.height / 2 - y * scale,
        0,
      );
    _controller.value = matrix;
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.sizeOf(context);
    final dialogWidth = min(980.0, media.width - 28);
    final dialogHeight = min(760.0, media.height - 40);
    final previewScale = min(
      1.0,
      3072 / max(widget.imageSize.width, widget.imageSize.height),
    );
    final cacheWidth = max(1, (widget.imageSize.width * previewScale).round());
    final cacheHeight =
        max(1, (widget.imageSize.height * previewScale).round());

    return Dialog(
      insetPadding: const EdgeInsets.all(14),
      backgroundColor: const Color(0xFF1F282D),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: SizedBox(
        width: dialogWidth,
        height: dialogHeight,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
              child: Row(
                children: [
                  const Icon(
                    Icons.visibility_outlined,
                    color: Color(0xFF70FF96),
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Эталон · точка ${widget.activeIndex}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    tooltip: 'Закрыть',
                    icon: const Icon(Icons.close, color: Colors.white70),
                  ),
                ],
              ),
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final viewport = constraints.biggest;
                  final fit = min(
                    viewport.width / widget.imageSize.width,
                    viewport.height / widget.imageSize.height,
                  );
                  final imageRect = Rect.fromLTWH(
                    (viewport.width - widget.imageSize.width * fit) / 2,
                    (viewport.height - widget.imageSize.height * fit) / 2,
                    widget.imageSize.width * fit,
                    widget.imageSize.height * fit,
                  );
                  return ClipRect(
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: InteractiveViewer(
                            transformationController: _controller,
                            boundaryMargin: const EdgeInsets.all(160),
                            minScale: 1,
                            maxScale: 8,
                            child: SizedBox(
                              width: viewport.width,
                              height: viewport.height,
                              child: Stack(
                                children: [
                                  Positioned.fromRect(
                                    rect: imageRect,
                                    child: Image.memory(
                                      widget.bytes,
                                      fit: BoxFit.fill,
                                      cacheWidth: cacheWidth,
                                      cacheHeight: cacheHeight,
                                      gaplessPlayback: true,
                                      filterQuality: FilterQuality.medium,
                                    ),
                                  ),
                                  for (var index = 0;
                                      index < widget.points.length;
                                      index++)
                                    Positioned.fill(
                                      child: _AnchorPointMarker(
                                        ctrl: _controller,
                                        x: imageRect.left +
                                            widget.points[index].dx /
                                                widget.imageSize.width *
                                                imageRect.width,
                                        y: imageRect.top +
                                            widget.points[index].dy /
                                                widget.imageSize.height *
                                                imageRect.height,
                                        index: index + 1,
                                        color: index + 1 == widget.activeIndex
                                            ? const Color(0xFFFF8A3D)
                                            : const Color(0xFF65F58B),
                                        viewportSize: viewport,
                                        emphasized:
                                            index + 1 == widget.activeIndex,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          right: 10,
                          top: 10,
                          child: Column(
                            children: [
                              _ReferenceHelperControl(
                                icon: Icons.gps_fixed,
                                tooltip: 'К точке ${widget.activeIndex}',
                                onTap: () => _focusActive(viewport, imageRect),
                              ),
                              const SizedBox(height: 5),
                              _ReferenceHelperControl(
                                icon: Icons.add,
                                tooltip: 'Увеличить',
                                onTap: () => _zoom(1.3),
                              ),
                              const SizedBox(height: 5),
                              _ReferenceHelperControl(
                                icon: Icons.remove,
                                tooltip: 'Уменьшить',
                                onTap: () => _zoom(0.77),
                              ),
                              const SizedBox(height: 5),
                              _ReferenceHelperControl(
                                icon: Icons.fit_screen,
                                tooltip: 'Вся карта',
                                onTap: () =>
                                    _controller.value = Matrix4.identity(),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ReferenceHelperControl extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  const _ReferenceHelperControl({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: const Color(0xD92B353A),
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(6),
          child: SizedBox(
            width: 36,
            height: 36,
            child: Icon(icon, size: 18, color: const Color(0xFF70FF96)),
          ),
        ),
      ),
    );
  }
}

class _AnchorLoupeDialog extends StatefulWidget {
  final Uint8List bytes;
  final Size imageSize;
  final Offset roughPoint;
  final int pointIndex;
  final String title;
  final double defaultZoom;

  const _AnchorLoupeDialog({
    required this.bytes,
    required this.imageSize,
    required this.roughPoint,
    required this.pointIndex,
    required this.title,
    required this.defaultZoom,
  });

  @override
  State<_AnchorLoupeDialog> createState() => _AnchorLoupeDialogState();
}

class _AnchorLoupeDialogState extends State<_AnchorLoupeDialog> {
  static const double _maxPreviewEdge = 3072;
  ui.Image? _image;
  late Offset _center;
  Offset? _selectedPoint;
  late double _zoom;

  @override
  void initState() {
    super.initState();
    _center = _clampPoint(widget.roughPoint);
    _zoom = widget.defaultZoom;
    _decode();
  }

  Future<void> _decode() async {
    final previewScale = min(
      1.0,
      _maxPreviewEdge / max(widget.imageSize.width, widget.imageSize.height),
    );
    final targetWidth = max(1, (widget.imageSize.width * previewScale).round());
    final targetHeight =
        max(1, (widget.imageSize.height * previewScale).round());
    final codec = await ui.instantiateImageCodec(
      widget.bytes,
      targetWidth: targetWidth,
      targetHeight: targetHeight,
    );
    final frame = await codec.getNextFrame();
    codec.dispose();
    if (!mounted) {
      frame.image.dispose();
      return;
    }
    setState(() => _image = frame.image);
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  Offset _clampPoint(Offset p) {
    return Offset(
      p.dx.clamp(0.0, widget.imageSize.width - 1.0),
      p.dy.clamp(0.0, widget.imageSize.height - 1.0),
    );
  }

  Rect _sourceRect(double side) {
    final imageW = widget.imageSize.width;
    final imageH = widget.imageSize.height;
    final sourceSide =
        (side / _zoom).clamp(18.0, min(imageW, imageH)).toDouble();
    var left = _center.dx - sourceSide / 2;
    var top = _center.dy - sourceSide / 2;
    left = left.clamp(0.0, max(0.0, imageW - sourceSide));
    top = top.clamp(0.0, max(0.0, imageH - sourceSide));
    return Rect.fromLTWH(left, top, sourceSide, sourceSide);
  }

  Offset _localToImage(Offset local, double side, Rect source) {
    return _clampPoint(
      Offset(
        source.left + local.dx / side * source.width,
        source.top + local.dy / side * source.height,
      ),
    );
  }

  void _pan(DragUpdateDetails details, double side, Rect source) {
    final dx = details.delta.dx / side * source.width;
    final dy = details.delta.dy / side * source.height;
    setState(() => _center = _clampPoint(_center.translate(-dx, -dy)));
  }

  void _selectPoint(Offset local, double side, Rect source) {
    final point = _localToImage(local, side, source);
    setState(() {
      _selectedPoint = point;
      _center = point;
    });
  }

  @override
  Widget build(BuildContext context) {
    final image = _image;
    return Dialog(
      insetPadding: const EdgeInsets.all(14),
      backgroundColor: const Color(0xFF111419),
      child: LayoutBuilder(builder: (context, constraints) {
        final availableW = MediaQuery.sizeOf(context).width - 44;
        final availableH = MediaQuery.sizeOf(context).height - 170;
        final side = min(availableW, availableH).clamp(300.0, 680.0);
        final source = _sourceRect(side);
        return Padding(
          padding: const EdgeInsets.all(12),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              Expanded(
                child: Text(
                  '${widget.title} #${widget.pointIndex}',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Text(
                _selectedPoint == null
                    ? 'выберите точку'
                    : 'x ${_selectedPoint!.dx.toStringAsFixed(1)}  y ${_selectedPoint!.dy.toStringAsFixed(1)}',
                style: const TextStyle(color: Colors.white70, fontSize: 11),
              ),
            ]),
            const SizedBox(height: 8),
            GestureDetector(
              onTapDown: image == null
                  ? null
                  : (details) =>
                      _selectPoint(details.localPosition, side, source),
              onPanUpdate: image == null
                  ? null
                  : (details) => _pan(details, side, source),
              child: Container(
                width: side,
                height: side,
                color: Colors.black,
                child: image == null
                    ? const Center(
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : CustomPaint(
                        painter: _AnchorLoupePainter(
                          image: image,
                          originalImageSize: widget.imageSize,
                          source: source,
                          roughPoint: widget.roughPoint,
                          selectedPoint: _selectedPoint,
                        ),
                      ),
              ),
            ),
            const SizedBox(height: 8),
            Row(children: [
              _LoupeZoomBtn(
                label: '4x',
                selected: _zoom == 4.0,
                onTap: () => setState(() => _zoom = 4.0),
              ),
              const SizedBox(width: 6),
              _LoupeZoomBtn(
                label: '8x',
                selected: _zoom == 8.0,
                onTap: () => setState(() => _zoom = 8.0),
              ),
              const SizedBox(width: 6),
              _LoupeZoomBtn(
                label: '12x',
                selected: _zoom == 12.0,
                onTap: () => setState(() => _zoom = 12.0),
              ),
              const Spacer(),
              ElevatedButton(
                onPressed: _selectedPoint == null
                    ? null
                    : () => Navigator.pop(context, _selectedPoint),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.cyanAccent,
                  foregroundColor: Colors.black,
                  disabledBackgroundColor: Colors.white12,
                  disabledForegroundColor: Colors.white38,
                ),
                child: const Text('Поставить точку'),
              ),
              const SizedBox(width: 8),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Отмена'),
              ),
            ]),
            Text(
              _selectedPoint == null
                  ? 'Клик в лупе выбирает место. После выбора нажмите «Поставить точку».'
                  : 'Красный прицел - выбранная точка. Можно кликнуть ещё раз точнее.',
              style: const TextStyle(color: Colors.white60, fontSize: 11),
            ),
          ]),
        );
      }),
    );
  }
}

class _LoupeZoomBtn extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _LoupeZoomBtn({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return OutlinedButton(
      onPressed: onTap,
      style: OutlinedButton.styleFrom(
        foregroundColor: selected ? Colors.black : Colors.white,
        backgroundColor: selected ? Colors.white : Colors.transparent,
        side: BorderSide(color: selected ? Colors.white : Colors.white38),
        minimumSize: const Size(48, 34),
      ),
      child: Text(label),
    );
  }
}

class _AnchorLoupePainter extends CustomPainter {
  final ui.Image image;
  final Size originalImageSize;
  final Rect source;
  final Offset roughPoint;
  final Offset? selectedPoint;

  const _AnchorLoupePainter({
    required this.image,
    required this.originalImageSize,
    required this.source,
    required this.roughPoint,
    required this.selectedPoint,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final dest = Offset.zero & size;
    final paint = Paint()..filterQuality = FilterQuality.none;
    final sourceScaleX = image.width / originalImageSize.width;
    final sourceScaleY = image.height / originalImageSize.height;
    final previewSource = Rect.fromLTRB(
      source.left * sourceScaleX,
      source.top * sourceScaleY,
      source.right * sourceScaleX,
      source.bottom * sourceScaleY,
    );
    canvas.drawImageRect(image, previewSource, dest, paint);

    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.14)
      ..strokeWidth = 1;
    if (source.width <= 120) {
      final startX = source.left.ceil();
      final endX = source.right.floor();
      for (var x = startX; x <= endX; x += 5) {
        final dx = (x - source.left) / source.width * size.width;
        canvas.drawLine(Offset(dx, 0), Offset(dx, size.height), gridPaint);
      }
      final startY = source.top.ceil();
      final endY = source.bottom.floor();
      for (var y = startY; y <= endY; y += 5) {
        final dy = (y - source.top) / source.height * size.height;
        canvas.drawLine(Offset(0, dy), Offset(size.width, dy), gridPaint);
      }
    }

    final centerPaint = Paint()
      ..color = Colors.cyanAccent
          .withValues(alpha: selectedPoint == null ? 0.95 : 0.36)
      ..strokeWidth = 1.4;
    final center = Offset(size.width / 2, size.height / 2);
    canvas.drawLine(
        center.translate(-18, 0), center.translate(18, 0), centerPaint);
    canvas.drawLine(
        center.translate(0, -18), center.translate(0, 18), centerPaint);

    if (source.contains(roughPoint)) {
      final rough = Offset(
        (roughPoint.dx - source.left) / source.width * size.width,
        (roughPoint.dy - source.top) / source.height * size.height,
      );
      final roughPaint = Paint()
        ..color = Colors.amber
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2;
      canvas.drawCircle(rough, 9, roughPaint);
    }

    final selected = selectedPoint;
    if (selected != null && source.contains(selected)) {
      final p = Offset(
        (selected.dx - source.left) / source.width * size.width,
        (selected.dy - source.top) / source.height * size.height,
      );
      final shadow = Paint()
        ..color = Colors.black
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4;
      final white = Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4;
      final red = Paint()
        ..color = Colors.redAccent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4;
      for (final paint in [shadow, white, red]) {
        canvas.drawCircle(p, 13, paint);
        canvas.drawLine(p.translate(-24, 0), p.translate(-7, 0), paint);
        canvas.drawLine(p.translate(7, 0), p.translate(24, 0), paint);
        canvas.drawLine(p.translate(0, -24), p.translate(0, -7), paint);
        canvas.drawLine(p.translate(0, 7), p.translate(0, 24), paint);
      }
      final fill = Paint()
        ..color = Colors.redAccent
        ..style = PaintingStyle.fill;
      canvas.drawCircle(p, 2.4, fill);
    }
  }

  @override
  bool shouldRepaint(covariant _AnchorLoupePainter oldDelegate) {
    return oldDelegate.image != image ||
        oldDelegate.originalImageSize != originalImageSize ||
        oldDelegate.source != source ||
        oldDelegate.roughPoint != roughPoint ||
        oldDelegate.selectedPoint != selectedPoint;
  }
}

class _RecognitionMarksPainter extends CustomPainter {
  final List<_RecognitionMark> marks;
  final Size imageSize;

  _RecognitionMarksPainter({required this.marks, required this.imageSize});

  @override
  void paint(Canvas canvas, Size size) {
    if (imageSize.isEmpty || size.isEmpty) return;
    final scale =
        min(size.width / imageSize.width, size.height / imageSize.height);
    final imageRect = Rect.fromCenter(
        center: size.center(Offset.zero),
        width: imageSize.width * scale,
        height: imageSize.height * scale);
    canvas.save();
    canvas.clipRect(imageRect);
    for (final mark in marks) {
      final points = mark.corners
          .map((p) => Offset(imageRect.left + p.dx * imageRect.width,
              imageRect.top + p.dy * imageRect.height))
          .toList();
      final path = Path()..addPolygon(points, true);
      canvas.drawPath(path, Paint()..color = mark.color.withValues(alpha: .10));
      canvas.drawPath(
          path,
          Paint()
            ..color = mark.color
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2);
      if (mark.label.isNotEmpty) {
        final text = TextPainter(
          text: TextSpan(
              text: mark.label,
              style: const TextStyle(color: Colors.white, fontSize: 10)),
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: imageRect.width);
        final bounds = path.getBounds();
        final x = bounds.left
            .clamp(imageRect.left,
                max(imageRect.left, imageRect.right - text.width - 6))
            .toDouble();
        final y = (bounds.top - text.height - 4)
            .clamp(imageRect.top,
                max(imageRect.top, imageRect.bottom - text.height - 4))
            .toDouble();
        canvas.drawRect(Rect.fromLTWH(x, y, text.width + 6, text.height + 4),
            Paint()..color = mark.color);
        text.paint(canvas, Offset(x + 3, y + 2));
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _RecognitionMarksPainter oldDelegate) => true;
}

class _ProbePointPainter extends CustomPainter {
  final Offset normalized;
  final Size imageSize;

  const _ProbePointPainter({required this.normalized, required this.imageSize});

  @override
  void paint(Canvas canvas, Size size) {
    final rect = _containedRect(size, imageSize);
    final center = Offset(
      rect.left + normalized.dx * rect.width,
      rect.top + normalized.dy * rect.height,
    );
    final outer = Paint()
      ..color = Colors.black
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3;
    final inner = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4;
    for (final paint in [outer, inner]) {
      canvas.drawCircle(center, 8, paint);
      canvas.drawLine(center.translate(-14, 0), center.translate(-5, 0), paint);
      canvas.drawLine(center.translate(5, 0), center.translate(14, 0), paint);
      canvas.drawLine(center.translate(0, -14), center.translate(0, -5), paint);
      canvas.drawLine(center.translate(0, 5), center.translate(0, 14), paint);
    }
  }

  Rect _containedRect(Size box, Size image) {
    if (box.width <= 0 ||
        box.height <= 0 ||
        image.width <= 0 ||
        image.height <= 0) {
      return Offset.zero & box;
    }
    final scale = min(box.width / image.width, box.height / image.height);
    final w = image.width * scale;
    final h = image.height * scale;
    return Rect.fromLTWH((box.width - w) / 2, (box.height - h) / 2, w, h);
  }

  @override
  bool shouldRepaint(covariant _ProbePointPainter oldDelegate) {
    return oldDelegate.normalized != normalized ||
        oldDelegate.imageSize != imageSize;
  }
}

class _ZoomBtn extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  const _ZoomBtn({required this.label, required this.onTap});
  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: onTap,
        child: Container(
          width: 26,
          height: 22,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: Colors.white,
            border: Border.all(color: Colors.grey.shade400),
          ),
          child: Text(
            label,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
          ),
        ),
      );
}
