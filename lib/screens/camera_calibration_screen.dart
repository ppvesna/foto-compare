import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../features/capture/capture.dart';
import '../features/capture/infrastructure/calibration_photo.dart';
import '../features/capture/infrastructure/calibration_calculation.dart';
import '../features/capture/presentation/widgets/calibration_photo_view.dart';

class CameraCalibrationScreen extends StatefulWidget {
  final CameraCaptureSettings captureSettings;
  final String cameraName;
  final String resolution;
  final VoidCallback? onClose;

  const CameraCalibrationScreen({
    super.key,
    required this.captureSettings,
    required this.cameraName,
    required this.resolution,
    this.onClose,
  });

  @override
  State<CameraCalibrationScreen> createState() =>
      CameraCalibrationScreenState();
}

class CameraCalibrationScreenState extends State<CameraCalibrationScreen> {
  final _name = TextEditingController();
  final _instrument = TextEditingController();
  List<CameraCalibrationProfile> _profiles = [];
  List<CameraCalibrationProfile> _deviceProfiles = [];
  CameraCalibrationProfile? _editing;
  List<CameraCalibrationPatch> _patches = [];
  bool _editor = false;
  bool _loading = true;
  bool _busy = false;
  bool _dirty = false;
  String _illuminant = '';
  String _observer = '';
  String _filter = '';
  String _reference = '';
  String _densityStatus = '';
  CalibrationPhoto? _photo;
  bool _loadingPhoto = false;
  String? _photoName;
  Rect? _selection;
  final _editorScroll = ScrollController();
  final _photoAnchor = GlobalKey();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _name.dispose();
    _instrument.dispose();
    _editorScroll.dispose();
    _photo?.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final profiles =
          await CameraCalibrationProfileService.loadAll(requireRemote: true);
      final deviceProfiles =
          await CameraCalibrationProfileService.deviceProfilesToImport();
      if (mounted) {
        setState(() {
          _profiles = profiles;
          _deviceProfiles = deviceProfiles;
        });
      }
    } catch (_) {
      if (mounted) {
        _message('Не удалось загрузить профили. Попробуйте ещё раз.');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _open(CameraCalibrationProfile? profile) {
    final settings = profile?.spectrophotometer;
    setState(() {
      _editing = profile;
      _editor = true;
      _dirty = false;
      _name.text = profile?.name ?? '';
      _instrument.text = settings?.instrument ?? '';
      _illuminant = settings?.illuminant ?? '';
      _observer = settings?.observer ?? '';
      _filter = settings?.filter ?? '';
      _reference = settings?.densityReference ?? '';
      _densityStatus = settings?.densityStatus ?? '';
      _patches = profile?.patches.toList() ?? [];
      _photo?.dispose();
      _photo = null;
      _photoName = null;
      _selection = null;
    });
  }

  CameraCalibrationProfile _draft() {
    final now = DateTime.now().toUtc();
    final old = _editing;
    final instrument = SpectrophotometerSettings(
      instrument: _instrument.text.trim(),
      illuminant: _illuminant,
      observer: _observer,
      filter: _filter,
      densityReference: _reference,
      densityStatus: _densityStatus,
      geometry: old?.spectrophotometer?.geometry ?? '',
      apertureMm: old?.spectrophotometer?.apertureMm ?? 0,
      polarization: _filter == 'M3' ? 'С поляризацией' : '',
    );
    return CameraCalibrationProfile(
      id: old?.id ?? 'camera-${now.microsecondsSinceEpoch}',
      name: _name.text.trim(),
      camera: old?.camera ?? widget.cameraName,
      lens: old?.lens ?? '',
      lighting: old?.lighting ?? widget.captureSettings.lighting.label,
      opticalFilter:
          old?.opticalFilter ?? widget.captureSettings.opticalFilter.label,
      measurementCondition:
          old?.measurementCondition ?? CalibrationMeasurementCondition.m1,
      spectrophotometer: instrument,
      patches: List.unmodifiable(_patches),
      model: null,
      enabled: false,
      createdAt: old?.createdAt ?? now,
      updatedAt: now,
    );
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty) {
      _message('Введите название профиля.');
      return;
    }
    final draft = _draft();
    if (!draft.readyToCalculate) {
      _message(draft.calculationIssue ?? 'Заполните обязательные замеры.');
      return;
    }
    setState(() => _busy = true);
    try {
      final model = CameraCalibrationFitter.fit(draft);
      final profile = draft.copyWith(model: model, enabled: true);
      await CameraCalibrationProfileService.save(profile);
      if (!mounted) return;
      setState(() {
        _editing = profile;
        _profiles =
            List.of(CameraCalibrationProfileService.profilesNotifier.value);
        _dirty = false;
        _editor = false;
      });
      _message('Профиль сохранён и выбран для работы.');
    } on CameraCalibrationException catch (error) {
      _message(error.message);
    } catch (_) {
      _message(
          'Не удалось сохранить профиль. Замеры остаются на экране, попробуйте ещё раз.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importDeviceProfiles() async {
    setState(() => _busy = true);
    try {
      for (final profile in _deviceProfiles) {
        await CameraCalibrationProfileService.save(profile, makeActive: false);
      }
      await _load();
    } catch (_) {
      if (mounted) {
        _message(
            'Не удалось перенести профили. Данные на устройстве сохранены.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _use(CameraCalibrationProfile profile) async {
    setState(() => _busy = true);
    try {
      await CameraCalibrationProfileService.setActive(profile.id);
      if (mounted) setState(() {});
    } catch (_) {
      if (mounted) _message('Не удалось выбрать профиль.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Settings calls this before removing the embedded editor on a section change.
  Future<bool> confirmLeave() => _canLeave();

  Future<bool> _canLeave() async {
    if (_busy) return false;
    if (!_dirty) return true;
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Изменения не сохранены'),
            content: const Text('Вернуться без сохранения изменений профиля?'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Продолжить заполнение')),
              TextButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('Вернуться')),
            ],
          ),
        ) ==
        true;
  }

  Future<void> _back() async {
    if (!await _canLeave() || !mounted) return;
    if (_editor) {
      setState(() {
        _editor = false;
        _dirty = false;
      });
    } else if (widget.onClose != null) {
      widget.onClose!();
    } else {
      Navigator.pop(context);
    }
  }

  Future<void> _pickPhoto() async {
    if (_busy) return;
    setState(() => _busy = true);
    CalibrationPhoto? pending;
    try {
      final file = await ImagePicker().pickImage(source: ImageSource.gallery);
      if (file == null || !mounted) return;
      setState(() => _loadingPhoto = true);
      pending = await CalibrationPhoto.decode(await file.readAsBytes());
      if (!mounted) return;
      final previous = _photo;
      setState(() {
        _photo = pending;
        pending = null;
        _photoName = file.name;
        _selection = null;
      });
      previous?.dispose();
    } catch (_) {
      if (mounted) {
        _message('Не удалось прочитать фото. Выберите JPEG или PNG.');
      }
    } finally {
      pending?.dispose();
      if (mounted) {
        setState(() {
          _busy = false;
          _loadingPhoto = false;
        });
      }
    }
  }

  Future<void> _nextColor() async {
    setState(() => _selection = null);
    if (!_editorScroll.hasClients) return;
    await _editorScroll.animateTo(0,
        duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
    if (!mounted) return;
    final photoContext = _photoAnchor.currentContext;
    if (photoContext != null && photoContext.mounted) {
      await Scrollable.ensureVisible(photoContext,
          alignment: .1, duration: const Duration(milliseconds: 200));
    }
  }

  Future<void> _readings({CameraCalibrationPatch? previous}) async {
    final photo = _photo;
    final selection = _selection;
    final newArea = previous == null;
    if (newArea &&
        (photo == null || selection == null || selection.width < 2)) {
      return;
    }
    final left = newArea
        ? selection!.left.floor().clamp(0, photo!.width - 1)
        : previous.sampleLeft;
    final top = newArea
        ? selection!.top.floor().clamp(0, photo!.height - 1)
        : previous.sampleTop;
    final side = newArea
        ? max(
            1,
            min(selection!.width.floor(),
                min(photo!.width - left!, photo.height - top!)))
        : previous.sampleSize;
    var field = previous == null
        ? CameraCalibrationProfile.requiredFields
            .firstWhere((f) => _draft().patchFor(f) == null, orElse: () => 'C')
        : (CameraCalibrationProfile.requiredFields.contains(previous.fieldKey)
            ? previous.fieldKey
            : '+');
    TextEditingController number(double? value) =>
        TextEditingController(text: value?.toString() ?? '');
    final label = TextEditingController(text: previous?.label ?? '');
    final lab = [
      number(previous?.labL),
      number(previous?.labA),
      number(previous?.labB)
    ];
    final densities =
        List.generate(4, (i) => number(previous?.densityForChannel(i)));
    String? error;
    bool calculating = false;
    final densityReference = _reference;
    CalibrationCalculation? calculation;
    var attempt = 0;
    var progress = 'Расчёт по выбранной области…';
    final route = DialogRoute<CameraCalibrationPatch>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(builder: (context, update) {
        final basic = field != '+';
        final channel = ['C', 'M', 'Y', 'K'].indexOf(field);
        return PopScope(
            canPop: !calculating,
            child: AlertDialog(
              title: const Text('Показания цвета'),
              content: SizedBox(
                  width: 480,
                  child: SingleChildScrollView(
                      child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (newArea) ...[
                        SizedBox(
                            height: 140,
                            child: CustomPaint(
                                painter: _SavedAreaPainter(
                                    photo!,
                                    Rect.fromLTWH(
                                        left!.toDouble(),
                                        top!.toDouble(),
                                        side!.toDouble(),
                                        side.toDouble())))),
                        const SizedBox(height: 8),
                        const Text(
                            'Область сохранена. Введите показания прибора, затем запустите расчёт.'),
                      ] else if (previous.samplePreviewPng != null)
                        Image.memory(base64Decode(previous.samplePreviewPng!),
                            height: 100, fit: BoxFit.contain),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String>(
                        key: const ValueKey('calibration-reading-color'),
                        isExpanded: true,
                        initialValue: field,
                        decoration: const InputDecoration(labelText: 'Цвет'),
                        items: [...CameraCalibrationProfile.requiredFields, '+']
                            .map((f) => DropdownMenuItem(
                                value: f,
                                child: Text(f == '+'
                                    ? 'Дополнительный цвет / Pantone'
                                    : f)))
                            .toList(),
                        onChanged: calculating
                            ? null
                            : (value) => update(() {
                                  field = value!;
                                  error = null;
                                }),
                      ),
                      if (!basic) ...[
                        const SizedBox(height: 12),
                        TextField(
                            controller: label,
                            enabled: !calculating,
                            decoration: const InputDecoration(
                                labelText: 'Название цвета / Pantone')),
                      ],
                      const SizedBox(height: 16),
                      Text(basic
                          ? 'Lab — если есть показания прибора'
                          : 'Lab дополнительного цвета'),
                      const SizedBox(height: 8),
                      AbsorbPointer(
                          absorbing: calculating,
                          child: _numbers(['L*', 'a*', 'b*'], lab,
                              enabled: !calculating)),
                      const SizedBox(height: 16),
                      const Text('Плотность — если есть показания прибора'),
                      const SizedBox(height: 8),
                      AbsorbPointer(
                          absorbing: calculating,
                          child: channel >= 0
                              ? _numbers(
                                  ['Плотность $field'], [densities[channel]],
                                  enabled: !calculating)
                              : _numbers(['Dc', 'Dm', 'Dy', 'Dk'], densities,
                                  enabled: !calculating)),
                      if (field == 'Подложка' &&
                          densityReference == 'По бумаге')
                        const Padding(
                            padding: EdgeInsets.only(top: 12),
                            child: Text(
                                'При отсчёте по бумаге плотность подложки принимается за 0. Lab можно оставить пустым.')),
                      if (calculating)
                        Padding(
                            padding: const EdgeInsets.only(top: 16),
                            child: Column(children: [
                              const CircularProgressIndicator(
                                  key:
                                      ValueKey('calibration-area-calculating')),
                              const SizedBox(height: 8),
                              Text(progress),
                            ])),
                      if (error != null)
                        Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: Text(error!,
                                style: const TextStyle(color: Colors.red))),
                    ],
                  ))),
              actions: [
                TextButton(
                    onPressed: () {
                      if (calculating) {
                        ++attempt;
                        calculation?.cancel();
                        update(() {
                          calculating = false;
                          error =
                              'Расчёт отменён. Показания сохранены в форме.';
                        });
                      } else {
                        Navigator.pop(dialogContext);
                      }
                    },
                    child: Text(calculating ? 'Отменить расчёт' : 'Отмена')),
                FilledButton.icon(
                  icon: Icon(calculating
                      ? Icons.hourglass_top
                      : Icons.calculate_outlined),
                  label: Text(
                      calculating ? 'Расчёт…' : 'Рассчитать и сохранить замер'),
                  onPressed: calculating
                      ? null
                      : () async {
                          double? parse(TextEditingController c) =>
                              double.tryParse(
                                  c.text.trim().replaceAll(',', '.'));
                          final lv = lab.map(parse).toList();
                          final dv = densities.map(parse).toList();
                          final anyLab =
                              lab.any((c) => c.text.trim().isNotEmpty);
                          if (anyLab &&
                              (lv.any((v) => v == null || !v.isFinite) ||
                                  lv[0]! < 0 ||
                                  lv[0]! > 100 ||
                                  lv[1]!.abs() > 160 ||
                                  lv[2]!.abs() > 160)) {
                            update(() => error =
                                'Введите полный Lab: L* 0–100, a* и b* от −160 до 160.');
                            return;
                          }
                          for (var i = 0; i < 4; i++) {
                            if (densities[i].text.trim().isNotEmpty &&
                                (dv[i] == null ||
                                    !dv[i]!.isFinite ||
                                    dv[i]! < 0 ||
                                    dv[i]! > 6)) {
                              update(() => error =
                                  'Плотность должна быть числом от 0 до 6.');
                              return;
                            }
                          }
                          if ((!basic &&
                                  (label.text.trim().isEmpty || !anyLab)) ||
                              (basic &&
                                  field != 'Подложка' &&
                                  !anyLab &&
                                  (channel < 0 || dv[channel] == null))) {
                            update(() => error = basic
                                ? 'Введите Lab или плотность выбранного цвета.'
                                : 'Введите название и полный Lab дополнительного цвета.');
                            return;
                          }
                          if (field == 'Подложка' &&
                              !anyLab &&
                              densityReference != 'По бумаге' &&
                              !dv.every((v) => v != null)) {
                            update(() => error =
                                'Введите Lab подложки либо четыре плотности. Для обнуления по бумаге выберите отсчёт «По бумаге» в параметрах прибора.');
                            return;
                          }
                          final currentAttempt = ++attempt;
                          final currentCalculation = CalibrationCalculation();
                          calculation = currentCalculation;
                          update(() {
                            progress = 'Расчёт по выбранной области…';
                            calculating = true;
                            error = null;
                          });
                          try {
                            // Let the progress frame paint before decoding measurement pixels.
                            await Future<void>.delayed(Duration.zero);
                            final rgb = newArea
                                ? await photo!.averageSquare(left!, top!, side!,
                                    calculation: currentCalculation,
                                    onProgress: (value) {
                                    if (dialogContext.mounted &&
                                        attempt == currentAttempt) {
                                      update(() => progress = value);
                                    }
                                  }).timeout(const Duration(seconds: 30),
                                    onTimeout: () {
                                    currentCalculation.cancel();
                                    throw TimeoutException(
                                        'Расчёт области превысил 30 секунд.');
                                  })
                                : null;
                            final id = previous?.id ??
                                'patch-${DateTime.now().microsecondsSinceEpoch}';
                            if (!dialogContext.mounted ||
                                currentAttempt != attempt) {
                              return;
                            }
                            Navigator.pop(
                                dialogContext,
                                CameraCalibrationPatch(
                                  id: id,
                                  label: basic ? field : label.text.trim(),
                                  field: basic ? field : id,
                                  red: rgb?.red ?? previous!.red,
                                  green: rgb?.green ?? previous!.green,
                                  blue: rgb?.blue ?? previous!.blue,
                                  labL: lv[0],
                                  labA: lv[1],
                                  labB: lv[2],
                                  densityC: dv[0],
                                  densityM: dv[1],
                                  densityY: dv[2],
                                  densityK: dv[3],
                                  photoName:
                                      newArea ? _photoName : previous.photoName,
                                  photoWidth: newArea
                                      ? photo!.width
                                      : previous.photoWidth,
                                  photoHeight: newArea
                                      ? photo!.height
                                      : previous.photoHeight,
                                  sampleX: newArea
                                      ? left! + side! ~/ 2
                                      : previous.sampleX,
                                  sampleY: newArea
                                      ? top! + side! ~/ 2
                                      : previous.sampleY,
                                  sampleLeft: left,
                                  sampleTop: top,
                                  sampleSize: side,
                                  sampleRadius: previous?.sampleRadius,
                                  samplePreviewPng: rgb == null
                                      ? previous!.samplePreviewPng
                                      : base64Encode(rgb.thumbnail),
                                ));
                          } catch (failure) {
                            if (dialogContext.mounted &&
                                currentAttempt == attempt) {
                              update(() {
                                calculating = false;
                                error = failure is TimeoutException
                                    ? 'Расчёт занял слишком много времени и остановлен. Показания сохранены — можно повторить.'
                                    : 'Не удалось рассчитать область. Показания сохранены — попробуйте ещё раз или выберите другую область.';
                              });
                            }
                          }
                        },
                ),
              ],
            ));
      }),
    );
    final result = await Navigator.of(context).push(route);
    await route.completed;
    calculation?.cancel();
    for (final c in [label, ...lab, ...densities]) {
      c.dispose();
    }
    if (result == null || !mounted) return;
    setState(() {
      _patches.removeWhere((p) =>
          p.id == result.id ||
          (!p.validation && p.fieldKey == result.fieldKey));
      _patches.add(result);
      _selection = null;
      _dirty = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _editorScroll.hasClients) {
        _editorScroll.animateTo(_editorScroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      }
    });
    _message(
        'Замер ${result.label} рассчитан. RGB: ${result.red.toStringAsFixed(1)} / ${result.green.toStringAsFixed(1)} / ${result.blue.toStringAsFixed(1)}');
  }

  Widget _numbers(List<String> labels, List<TextEditingController> controllers,
          {bool enabled = true}) =>
      Row(children: [
        for (var i = 0; i < labels.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(
              child: TextField(
                  controller: controllers[i],
                  enabled: enabled,
                  keyboardType: const TextInputType.numberWithOptions(
                      decimal: true, signed: true),
                  decoration: InputDecoration(labelText: labels[i]))),
        ],
      ]);

  void _message(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Widget _select(String label, String value, List<String> values,
          void Function(String) change) =>
      DropdownButtonFormField<String>(
        initialValue: value,
        decoration: InputDecoration(labelText: label),
        items: [
          const DropdownMenuItem(value: '', child: Text('Не указано')),
          ...{...values, if (value.isNotEmpty) value}
              .map((v) => DropdownMenuItem(value: v, child: Text(v)))
        ],
        onChanged: _busy
            ? null
            : (v) => setState(() {
                  change(v ?? '');
                  _dirty = true;
                }),
      );

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_editor && !_busy,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _back();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: BackButton(onPressed: _back),
          actions: [
            if (_editor)
              TextButton.icon(
                key: const ValueKey('camera-all-profiles'),
                onPressed: _busy ? null : _back,
                icon: const Icon(Icons.list_alt),
                label: const Text('Все профили'),
              )
          ],
          title: Text(_editor
              ? (_editing == null ? 'Создать профиль камеры' : 'Профиль камеры')
              : 'Профили камер'),
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : AbsorbPointer(
                absorbing: _busy,
                child: _editor ? _editorBody() : _profileList(),
              ),
      ),
    );
  }

  Widget _profileList() {
    final active = CameraCalibrationProfileService.activeProfileNotifier.value;
    return ListView(padding: const EdgeInsets.all(24), children: [
      const Text('Выберите профиль рабочего места или создайте новый.'),
      const SizedBox(height: 16),
      Align(
          alignment: Alignment.centerLeft,
          child: FilledButton.icon(
            onPressed: () => _open(null),
            icon: const Icon(Icons.add),
            label: const Text('Создать профиль'),
          )),
      const SizedBox(height: 16),
      if (_profiles.isEmpty) const Text('Сохранённых профилей пока нет.'),
      if (_deviceProfiles.isNotEmpty)
        Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _importDeviceProfiles,
              icon: const Icon(Icons.cloud_upload_outlined),
              label: const Text(
                  'Перенести прежние профили с этого устройства в учётную запись'),
            )),
      for (final profile in _profiles)
        Card(
            child: ListTile(
          title: Text(profile.name),
          subtitle: Text(profile.model == null
              ? 'Требуется заполнить замеры'
              : (active?.id == profile.id
                  ? 'Текущий профиль'
                  : 'Сохранённый профиль')),
          leading: Icon(active?.id == profile.id
              ? Icons.check_circle
              : Icons.camera_alt_outlined),
          onTap: () => _open(profile),
          trailing: Wrap(spacing: 8, children: [
            if (profile.model != null && active?.id != profile.id)
              TextButton(
                  onPressed: () => _use(profile),
                  child: const Text('Использовать')),
            IconButton(
                onPressed: () => _open(profile),
                tooltip: 'Открыть профиль',
                icon: const Icon(Icons.chevron_right)),
          ]),
        )),
      if (_busy) const LinearProgressIndicator(),
    ]);
  }

  Widget _editorBody() {
    final draft = _draft();
    return ListView(
        controller: _editorScroll,
        padding: const EdgeInsets.all(24),
        children: [
          TextField(
              controller: _name,
              onChanged: (_) => setState(() => _dirty = true),
              decoration: const InputDecoration(
                  labelText: 'Название профиля',
                  hintText: 'Рабочее место дяди Пети')),
          const SizedBox(height: 16),
          const Text(
              'Сначала загрузите фото, выделите область как в лупе и сохраните её. Цвет и показания прибора вводятся в следующем окне.'),
          const SizedBox(height: 12),
          Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                  onPressed: _pickPhoto,
                  icon: const Icon(Icons.add_photo_alternate_outlined),
                  label: Text(
                      _photo == null ? 'Загрузить фото' : 'Заменить фото'))),
          if (_loadingPhoto) ...[
            const SizedBox(height: 12),
            const LinearProgressIndicator(
                key: ValueKey('calibration-photo-loading')),
            const SizedBox(height: 8),
            const Text('Открываю фото…'),
          ],
          if (_photo != null) ...[
            const SizedBox(height: 12),
            Text(_photoName ?? ''),
            const SizedBox(height: 8),
            CalibrationPhotoView(
              key: _photoAnchor,
              photo: _photo!,
              selection: _selection,
              onSelectionChanged: (selection) =>
                  setState(() => _selection = selection),
            ),
            const SizedBox(height: 12),
            Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.icon(
                  key: const ValueKey('save-calibration-area'),
                  onPressed: _selection == null || _selection!.width < 2
                      ? null
                      : () => _readings(),
                  icon: const Icon(Icons.crop),
                  label: const Text('Сохранить область'),
                )),
          ],
          if (_photo != null || _patches.isNotEmpty) ...[
            const SizedBox(height: 16),
            Card(
                child: ExpansionTile(
              title: const Text('Параметры спектрофотометра'),
              subtitle: const Text('Заполните известные параметры прибора'),
              childrenPadding: const EdgeInsets.all(16),
              children: [
                TextField(
                    controller: _instrument,
                    onChanged: (_) => _dirty = true,
                    decoration: const InputDecoration(
                        labelText: 'Прибор · необязательно')),
                const SizedBox(height: 12),
                _select(
                    'Освещение',
                    _illuminant,
                    const [
                      'D50',
                      'D65',
                      'A',
                      'C',
                      'D55',
                      'D75',
                      'F2',
                      'F7',
                      'F11'
                    ],
                    (v) => _illuminant = v),
                const SizedBox(height: 12),
                _select('Угол наблюдателя', _observer, const ['2°', '10°'],
                    (v) => _observer = v),
                const SizedBox(height: 12),
                _select('Фильтр / режим измерения', _filter,
                    const ['M0', 'M1', 'M2', 'M3'], (v) => _filter = v),
                const SizedBox(height: 12),
                _select('Отсчёт плотности', _reference,
                    const ['Абсолютная', 'По бумаге'], (v) => _reference = v),
                const SizedBox(height: 12),
                _select(
                    'Стандарт плотности · если известен',
                    _densityStatus,
                    const ['Status E', 'Status T', 'Status A', 'Status I'],
                    (v) => _densityStatus = v),
              ],
            )),
            const SizedBox(height: 16),
          ],
          if (_patches.isNotEmpty) ...[
            const SizedBox(height: 16),
            const Text('Результаты замеров',
                style: TextStyle(fontWeight: FontWeight.w600)),
            for (final patch in _patches)
              Card(
                  child: ListTile(
                leading: patch.samplePreviewPng == null
                    ? const Icon(Icons.check_circle_outline)
                    : Image.memory(base64Decode(patch.samplePreviewPng!),
                        width: 48, height: 48, fit: BoxFit.cover),
                title: Text(patch.label),
                subtitle: Text(
                    'RGB: ${patch.red.toStringAsFixed(1)} / ${patch.green.toStringAsFixed(1)} / ${patch.blue.toStringAsFixed(1)}'
                    '${patch.hasLab ? '\nLab: ${patch.labL} / ${patch.labA} / ${patch.labB}' : ''}'
                    '${List.generate(4, (i) => patch.densityForChannel(i)).any((v) => v != null) ? '\nПлотности C/M/Y/K: ${List.generate(4, (i) => patch.densityForChannel(i)?.toStringAsFixed(2) ?? '—').join(' / ')}' : ''}'),
                trailing: IconButton(
                    tooltip: 'Изменить показания',
                    icon: const Icon(Icons.edit_outlined),
                    onPressed: () => _readings(previous: patch)),
              )),
          ],
          if (_patches.isNotEmpty) ...[
            const SizedBox(height: 16),
            Wrap(spacing: 12, runSpacing: 8, children: [
              if (_photo != null)
                FilledButton.icon(
                  key: const ValueKey('calibration-next-color'),
                  onPressed: _nextColor,
                  icon: const Icon(Icons.add),
                  label: const Text('Следующий цвет на этом фото'),
                ),
              OutlinedButton.icon(
                key: const ValueKey('calibration-next-photo'),
                onPressed: _pickPhoto,
                icon: const Icon(Icons.add_photo_alternate_outlined),
                label: const Text('Загрузить другое фото'),
              ),
            ]),
            const SizedBox(height: 8),
            const Text(
                'Добавьте замеры остальных цветов. Все полученные результаты остаются в профиле.'),
          ],
          const SizedBox(height: 24),
          Text(
              'Заполнено основных полей: ${CameraCalibrationProfile.requiredFields.where((f) => draft.patchFor(f) != null).length} из 5'),
          const SizedBox(height: 8),
          Text(draft.readyToCalculate
              ? 'Все обязательные замеры заполнены.'
              : draft.calculationIssue ?? 'Заполните обязательные замеры.'),
          const SizedBox(height: 12),
          Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                  key: const ValueKey('save-camera-profile'),
                  onPressed: _busy ? null : _save,
                  icon: const Icon(Icons.save_outlined),
                  label: Text(_busy && !_loadingPhoto
                      ? 'Сохранение…'
                      : 'Сохранить профиль'))),
          const SizedBox(height: 24),
        ]);
  }
}

class _SavedAreaPainter extends CustomPainter {
  final CalibrationPhoto photo;
  final Rect area;
  const _SavedAreaPainter(this.photo, this.area);
  @override
  void paint(Canvas canvas, Size size) {
    final side = min(size.width, size.height);
    final target = Rect.fromLTWH(
        (size.width - side) / 2, (size.height - side) / 2, side, side);
    canvas.drawImageRect(photo.image, area, target, Paint());
  }

  @override
  bool shouldRepaint(covariant _SavedAreaPainter old) =>
      old.photo != photo || old.area != area;
}
