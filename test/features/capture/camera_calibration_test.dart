import 'package:flutter_test/flutter_test.dart';
import 'package:photo_compare/features/capture/capture.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('camera calibration fits Lab and density from training patches', () {
    final now = DateTime.utc(2026, 9, 27);
    final profile = CameraCalibrationProfile(
      id: 'profile-1',
      name: 'Studio D50',
      camera: 'USB camera',
      lens: '35 mm',
      lighting: 'D50',
      opticalFilter: 'UV-cut',
      measurementCondition: CalibrationMeasurementCondition.m1,
      patches: [
        _patch('white', 255, 255, 255),
        _patch('black', 0, 0, 0),
        _patch('red', 255, 0, 0),
        _patch('green', 0, 255, 0),
        _patch('blue', 0, 0, 255),
        _patch('gray', 128, 128, 128),
        _patch('validation-1', 64, 180, 220, validation: true),
        _patch('validation-2', 210, 80, 40, validation: true),
      ],
      model: null,
      enabled: false,
      createdAt: now,
      updatedAt: now,
    );

    final model = CameraCalibrationFitter.fit(profile);
    final lab = model.labForRgb(64, 180, 220);
    final density = model.densityForRgb(64, 180, 220);

    expect(lab.l, closeTo(_l(64, 180, 220), 0.0001));
    expect(lab.a, closeTo(_a(64, 180, 220), 0.0001));
    expect(lab.b, closeTo(_b(64, 180, 220), 0.0001));
    expect(density, isNotNull);
    expect(density!.c, closeTo(_dc(64, 180, 220), 0.0001));
    expect(model.validationMeanDeltaE, closeTo(0, 0.0001));
    expect(model.validationDensityMae, closeTo(0, 0.0001));
  });

  test('CMYK density anchors honor paper reference without creating Lab', () {
    final profile = _densityProfile();
    expect(profile.readyToCalculate, isTrue);
    final model = CameraCalibrationFitter.fit(profile);
    expect(model.hasLab, isFalse);
    final paper = model.densityForRgb(245, 245, 245)!;
    expect(
        [paper.c, paper.m, paper.y, paper.k], everyElement(closeTo(0, 1e-8)));
    for (var i = 0; i < 4; i++) {
      final p = profile.patchFor(CameraCalibrationProfile.requiredFields[i])!;
      final actual = model.densityForRgb(p.red, p.green, p.blue)!;
      expect([actual.c, actual.m, actual.y, actual.k][i], closeTo(1.5, 1e-8));
    }
    final restored = CameraCalibrationProfile.fromJson(
        profile.copyWith(model: model).toJson());
    expect(restored.model!.hasLab, isFalse);
    expect(restored.patchFor('M')!.labL, isNull);
    expect(restored.model!.densityForRgb(200, 30, 200)!.m, closeTo(1.5, 1e-8));
  });

  test('CMYK densities and paper Lab are a complete paper-relative profile',
      () {
    final base = _densityProfile();
    const paper = CameraCalibrationPatch(
        id: 'paper',
        field: 'Подложка',
        label: 'Подложка',
        red: 245,
        green: 245,
        blue: 245,
        labL: 96,
        labA: 0,
        labB: -2);
    final profile = base.copyWith(patches: [
      ...base.patches.where((p) => p.fieldKey != 'Подложка'),
      paper,
    ]);
    expect(profile.readyToCalculate, isTrue);
    expect(profile.calculationIssue, isNull);
    final model = CameraCalibrationFitter.fit(profile);
    expect(model.hasLab, isFalse);
    expect(model.densityForRgb(30, 200, 200)!.c, closeTo(1.5, 1e-8));
    expect(model.densityForRgb(245, 245, 245)!.c, closeTo(0, 1e-8));
    final saved = CameraCalibrationProfile.fromJson(profile.toJson());
    expect(saved.patchFor('Подложка')!.labL, 96);
    final unknown = profile.copyWith(spectrophotometer: _settings(''));
    expect(unknown.readyToCalculate, isFalse);
    expect(unknown.calculationIssue, contains('выберите отсчёт'));
    final absolute =
        profile.copyWith(spectrophotometer: _settings('Абсолютная'));
    expect(absolute.readyToCalculate, isFalse);
    expect(absolute.calculationIssue, contains('Dc, Dm, Dy и Dk подложки'));
  });

  test('absolute densities retain substrate density and require its readings',
      () {
    final profile = _densityProfile(absolute: true);
    expect(profile.hasCompleteDensity, isTrue);
    final model = CameraCalibrationFitter.fit(profile);
    final paper = model.densityForRgb(245, 245, 245)!;
    expect(
        [paper.c, paper.m, paper.y, paper.k], everyElement(closeTo(.1, 1e-8)));
    final missingPaper = profile.copyWith(
        patches:
            profile.patches.where((p) => p.fieldKey != 'Подложка').toList());
    expect(missingPaper.readyToCalculate, isFalse);
    final missingK = profile.copyWith(
        patches: profile.patches.where((p) => p.fieldKey != 'K').toList());
    expect(missingK.readyToCalculate, isFalse);
  });

  test('Lab set can save without density or known instrument settings', () {
    final profile = _densityProfile();
    final labProfile = profile.copyWith(patches: [
      for (final p in profile.patches)
        CameraCalibrationPatch(
            id: p.id,
            field: p.fieldKey,
            label: p.label,
            red: p.red,
            green: p.green,
            blue: p.blue,
            labL: _l(p.red, p.green, p.blue),
            labA: _a(p.red, p.green, p.blue),
            labB: _b(p.red, p.green, p.blue)),
    ], spectrophotometer: _settings(''));
    expect(labProfile.hasCompleteLab, isTrue);
    expect(labProfile.hasCompleteDensity, isFalse);
    final model = CameraCalibrationFitter.fit(labProfile);
    expect(model.hasLab, isTrue);
    expect(model.labForRgb(100, 150, 200).l, closeTo(_l(100, 150, 200), .001));
    expect(model.densityForRgb(100, 150, 200), isNull);
  });

  test('identical ink and paper areas cannot create a density correction', () {
    final profile = _densityProfile();
    final bad = profile.copyWith(patches: [
      for (final p in profile.patches)
        if (p.fieldKey == 'C')
          CameraCalibrationPatch(
              id: p.id,
              field: 'C',
              label: 'C',
              red: 245,
              green: 245,
              blue: 245,
              densityC: 1.5)
        else
          p,
    ]);
    expect(() => CameraCalibrationFitter.fit(bad),
        throwsA(isA<CameraCalibrationException>()));
  });

  test('switching profiles preserves measurements of both workstations',
      () async {
    final first = _densityProfile();
    final now = DateTime.now();
    final second = CameraCalibrationProfile(
      id: 'second',
      name: 'Другое рабочее место',
      camera: '',
      lens: '',
      lighting: '',
      opticalFilter: '',
      measurementCondition: CalibrationMeasurementCondition.m1,
      patches: first.patches,
      model: CameraCalibrationFitter.fit(first),
      enabled: true,
      createdAt: now,
      updatedAt: now,
    );
    await CameraCalibrationProfileService.save(first.copyWith(
        model: CameraCalibrationFitter.fit(first), enabled: true));
    await CameraCalibrationProfileService.save(second);
    await CameraCalibrationProfileService.setActive(first.id);
    expect((await CameraCalibrationProfileService.loadActive())!.id, first.id);
    expect(await CameraCalibrationProfileService.loadAll(), hasLength(2));
  });

  test('camera calibration profile persists as the active profile', () async {
    final now = DateTime.utc(2026, 9, 27);
    final profile = CameraCalibrationProfile(
      id: 'profile-1',
      name: 'Studio D50',
      camera: 'USB camera',
      lens: '35 mm',
      lighting: 'D50',
      opticalFilter: 'UV-cut',
      measurementCondition: CalibrationMeasurementCondition.m1,
      spectrophotometer: const SpectrophotometerSettings(
        instrument: 'Прибор 1',
        illuminant: 'D65',
        observer: '10°',
        geometry: '45°:0°',
        apertureMm: 4,
        densityStatus: 'Status E',
        densityReference: 'По бумаге',
        polarization: 'Без поляризации',
      ),
      patches: [_patch('white', 255, 255, 255)],
      model: null,
      enabled: false,
      createdAt: now,
      updatedAt: now,
    );

    await CameraCalibrationProfileService.save(profile);
    final loaded = await CameraCalibrationProfileService.loadActive();

    expect(loaded?.id, 'profile-1');
    expect(loaded?.patches.single.label, 'white');
    expect(loaded?.measurementCondition, CalibrationMeasurementCondition.m1);
    expect(loaded?.spectrophotometer?.toJson(),
        profile.spectrophotometer?.toJson());
    expect(
        profile.copyWith(enabled: true).spectrophotometer?.illuminant, 'D65');
    final legacy = profile.toJson()..remove('spectrophotometer');
    expect(CameraCalibrationProfile.fromJson(legacy).spectrophotometer, isNull);
    expect(CameraCalibrationProfile.fromJson(legacy).patches.single.label,
        'white');
  });
}

CameraCalibrationPatch _patch(
  String label,
  double red,
  double green,
  double blue, {
  bool validation = false,
}) {
  return CameraCalibrationPatch(
    id: label,
    label: label,
    red: red,
    green: green,
    blue: blue,
    labL: _l(red, green, blue),
    labA: _a(red, green, blue),
    labB: _b(red, green, blue),
    densityC: _dc(red, green, blue),
    densityM: _dm(red, green, blue),
    densityY: _dy(red, green, blue),
    densityK: _dk(red, green, blue),
    validation: validation,
  );
}

double _n(double value) => value / 255;
double _l(double r, double g, double b) =>
    10 + 30 * _n(r) + 40 * _n(g) + 20 * _n(b);
double _a(double r, double g, double b) =>
    -5 + 50 * _n(r) - 30 * _n(g) + 10 * _n(b);
double _b(double r, double g, double b) =>
    2 - 10 * _n(r) + 20 * _n(g) + 40 * _n(b);
double _dc(double r, double g, double b) =>
    0.1 + 1.2 * _n(r) + 0.1 * _n(g) + 0.2 * _n(b);
double _dm(double r, double g, double b) =>
    0.2 + 0.1 * _n(r) + 1.1 * _n(g) + 0.1 * _n(b);
double _dy(double r, double g, double b) =>
    0.15 + 0.1 * _n(r) + 0.2 * _n(g) + 1.0 * _n(b);
double _dk(double r, double g, double b) =>
    0.05 + 0.3 * _n(r) + 0.5 * _n(g) + 0.2 * _n(b);

SpectrophotometerSettings _settings(String reference) =>
    SpectrophotometerSettings(
      instrument: '',
      illuminant: '',
      observer: '',
      geometry: '',
      apertureMm: 0,
      densityStatus: '',
      densityReference: reference,
      polarization: '',
    );

CameraCalibrationProfile _densityProfile({bool absolute = false}) {
  final now = DateTime.now();
  return CameraCalibrationProfile(
    id: 'density-profile',
    name: 'Плотности',
    camera: '',
    lens: '',
    lighting: '',
    opticalFilter: '',
    measurementCondition: CalibrationMeasurementCondition.m1,
    spectrophotometer: _settings(absolute ? 'Абсолютная' : 'По бумаге'),
    patches: [
      const CameraCalibrationPatch(
          id: 'c',
          field: 'C',
          label: 'C',
          red: 30,
          green: 200,
          blue: 200,
          densityC: 1.5),
      const CameraCalibrationPatch(
          id: 'm',
          field: 'M',
          label: 'M',
          red: 200,
          green: 30,
          blue: 200,
          densityM: 1.5),
      const CameraCalibrationPatch(
          id: 'y',
          field: 'Y',
          label: 'Y',
          red: 200,
          green: 200,
          blue: 30,
          densityY: 1.5),
      const CameraCalibrationPatch(
          id: 'k',
          field: 'K',
          label: 'K',
          red: 30,
          green: 30,
          blue: 30,
          densityK: 1.5),
      CameraCalibrationPatch(
          id: 'paper',
          field: 'Подложка',
          label: 'Подложка',
          red: 245,
          green: 245,
          blue: 245,
          densityC: absolute ? .1 : null,
          densityM: absolute ? .1 : null,
          densityY: absolute ? .1 : null,
          densityK: absolute ? .1 : null),
    ],
    model: null,
    enabled: false,
    createdAt: now,
    updatedAt: now,
  );
}
