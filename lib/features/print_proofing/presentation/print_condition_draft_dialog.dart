import 'package:flutter/material.dart';

import '../domain/print_condition.dart';
import '../domain/print_condition_service.dart';

class PrintConditionDraftDialog extends StatefulWidget {
  final PrintConditionSource source;
  final PrintCondition? existing;

  const PrintConditionDraftDialog(
      {super.key, required this.source, this.existing});

  @override
  State<PrintConditionDraftDialog> createState() =>
      _PrintConditionDraftDialogState();
}

class _PrintConditionDraftDialogState extends State<PrintConditionDraftDialog> {
  final _name = TextEditingController();
  final _machine = TextEditingController();
  final _material = TextEditingController();
  final _inks = TextEditingController(text: 'CMYK');
  final _whiteL = TextEditingController();
  final _whiteA = TextEditingController();
  final _whiteB = TextEditingController();
  final _whiteCondition = TextEditingController();
  final _whiteness = TextEditingController();
  final _rows = <PrintInkChannel, Map<String, TextEditingController>>{};
  PrintMethod? _method;
  PrintMaterialType? _materialType;
  double? _visualWhitePercent;
  String? _error;

  bool get _identityReadOnly => widget.existing?.organizationId != null;

  static const _columns = <String, String>{
    'density': 'D 100%',
    'density-tolerance': '±D',
    'tvi-95': 'TVI 95%',
    'tvi-75': 'TVI 75%',
    'tvi-50': 'TVI 50%',
    'tvi-25': 'TVI 25%',
    'tvi-5': 'TVI 5%',
    'minimum-dot': 'Min %',
    'tvi-tolerance': '±TVI',
  };

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    final parameters = existing?.parameters ?? const PrintConditionParameters();
    _name.text = existing?.displayName ?? '';
    _machine.text = existing?.machineName ?? '';
    _material.text = existing?.materialName ?? '';
    _inks.text = existing?.inkSet ?? 'CMYK';
    _method = parameters.method;
    _materialType = parameters.materialType;
    _visualWhitePercent = parameters.visualWhitePercent;
    _whiteL.text = _format(parameters.materialWhitePoint?.l);
    _whiteA.text = _format(parameters.materialWhitePoint?.a);
    _whiteB.text = _format(parameters.materialWhitePoint?.b);
    _whiteCondition.text = parameters.whitePointMeasurementCondition ?? '';
    _whiteness.text = _format(parameters.paperWhiteness);
    for (final channel in PrintInkChannel.values) {
      final target =
          parameters.channels[channel] ?? const PrintChannelTargets();
      final values = <String, double?>{
        'density': target.density100,
        'density-tolerance': target.densityTolerance,
        for (final nominal in PrintChannelTargets.tviNominals)
          'tvi-$nominal': target.tvi[nominal],
        'tvi-tolerance': target.tviTolerance,
        'minimum-dot': target.minimumDot,
      };
      _rows[channel] = {
        for (final entry in values.entries)
          entry.key: TextEditingController(text: _format(entry.value))
      };
    }
  }

  static String _format(double? value) => value == null
      ? ''
      : value == value.roundToDouble()
          ? value.toInt().toString()
          : value.toString();

  @override
  void dispose() {
    for (final c in [
      _name,
      _machine,
      _material,
      _inks,
      _whiteL,
      _whiteA,
      _whiteB,
      _whiteCondition,
      _whiteness,
      ..._rows.values.expand((row) => row.values)
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  double? _number(TextEditingController controller, String label) {
    final text = controller.text.trim();
    if (text.isEmpty) return null;
    final value = double.tryParse(text.replaceAll(',', '.'));
    if (value == null || !value.isFinite) {
      throw FormatException('$label: введите число.');
    }
    return value;
  }

  void _save() {
    try {
      final machine = _machine.text.trim();
      final material = _material.text.trim().isNotEmpty
          ? _material.text.trim()
          : (_materialType?.label ?? '');
      final ink = _inks.text.trim();
      if (machine.isEmpty || material.isEmpty || ink.isEmpty) {
        throw const FormatException('Заполните машину, материал и краски.');
      }
      final targets = <PrintInkChannel, PrintChannelTargets>{};
      for (final entry in _rows.entries) {
        final channel = entry.key;
        double? read(String key) => _number(entry.value[key]!,
            '${channel.name.toUpperCase()} · ${_columns[key]}');
        final tvi = <int, double>{};
        for (final nominal in PrintChannelTargets.tviNominals) {
          final value = read('tvi-$nominal');
          if (value != null) tvi[nominal] = value;
        }
        final row = PrintChannelTargets(
          density100: read('density'),
          densityTolerance: read('density-tolerance'),
          tvi: tvi,
          tviTolerance: read('tvi-tolerance'),
          minimumDot: read('minimum-dot'),
        );
        if (!row.isValid) {
          throw FormatException(
              '${channel.name.toUpperCase()}: проверьте диапазоны плотности, TVI и минимального растра.');
        }
        if (!row.isEmpty) targets[channel] = row;
      }
      final l = _number(_whiteL, 'L*');
      final a = _number(_whiteA, 'a*');
      final b = _number(_whiteB, 'b*');
      PrintMediaWhitePoint? white;
      if (l != null || a != null || b != null) {
        if (l == null || a == null || b == null) {
          throw const FormatException(
              'Заполните все три координаты Lab или очистите их.');
        }
        white = PrintMediaWhitePoint(l: l, a: a, b: b);
        if (!white.isPlausible) {
          throw const FormatException('L*: 0–100; a* и b*: −128…127.');
        }
      }
      final draft = PrintConditionDraft(
        displayName: _name.text.trim().isEmpty
            ? '$machine · $material · $ink'
            : _name.text.trim(),
        machineName: machine,
        materialName: material,
        inkSet: ink,
        measurementCondition:
            widget.existing?.measurementCondition ?? 'D50 · 2° · M1',
        parameters: PrintConditionParameters(
          method: _method,
          materialType: _materialType,
          channels: targets,
          materialWhitePoint: white,
          whitePointMeasurementCondition: _whiteCondition.text.trim().isEmpty
              ? null
              : _whiteCondition.text.trim(),
          paperWhiteness: _number(_whiteness, 'Белизна бумаги'),
          visualWhitePercent: _visualWhitePercent,
        ),
      );
      if (!draft.isValid) {
        throw const FormatException(
            'Проверьте длину названия, машины, материала и системы красок.');
      }
      Navigator.pop(context, draft);
    } on FormatException catch (error) {
      setState(() => _error = error.message);
    }
  }

  Widget _text(String key, String label, TextEditingController controller,
          {String? hint, bool readOnly = false}) =>
      TextField(
          key: ValueKey(key),
          controller: controller,
          readOnly: readOnly,
          decoration:
              InputDecoration(labelText: label, hintText: hint, isDense: true));

  Widget _numeric(String key, String label, TextEditingController controller,
          {bool tableCell = false}) =>
      TextField(
        key: ValueKey(key),
        controller: controller,
        keyboardType:
            const TextInputType.numberWithOptions(decimal: true, signed: true),
        decoration: InputDecoration(
          labelText: tableCell ? null : label,
          hintText: '—',
          isDense: true,
          border: const OutlineInputBorder(),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
        ),
      );

  Widget _targetTable() => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: SizedBox(
          width: 940,
          child: Table(
            columnWidths: const {0: FixedColumnWidth(40)},
            defaultVerticalAlignment: TableCellVerticalAlignment.middle,
            children: [
              TableRow(children: [
                const Text('Канал'),
                for (final title in _columns.values)
                  Padding(
                      padding: const EdgeInsets.all(4),
                      child: Text(title,
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 12))),
              ]),
              for (final channel in PrintInkChannel.values)
                TableRow(children: [
                  Text(channel.name.toUpperCase(),
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                  for (final entry in _columns.entries)
                    Padding(
                        padding: const EdgeInsets.all(3),
                        child: Semantics(
                          label: '${channel.name.toUpperCase()} ${entry.value}',
                          child: _numeric(
                              'print-condition-${channel.name}-${entry.key}',
                              entry.value,
                              _rows[channel]![entry.key]!,
                              tableCell: true),
                        )),
                ]),
            ],
          ),
        ),
      );

  Widget _visualWhitePicker() {
    final value = _visualWhitePercent ?? 100;
    final gray = (value * 2.55).round();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 48,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Positioned(
                      left: 12,
                      right: 12,
                      child: Container(
                        height: 16,
                        decoration: BoxDecoration(
                          gradient: const LinearGradient(
                            colors: [Color(0xFF999999), Colors.white],
                          ),
                          border: Border.all(color: Colors.black38),
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    ),
                    SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 16,
                        activeTrackColor: Colors.transparent,
                        inactiveTrackColor: Colors.transparent,
                        activeTickMarkColor: Colors.transparent,
                        inactiveTickMarkColor: Colors.transparent,
                        thumbColor: Colors.blueGrey,
                        thumbShape:
                            const RoundSliderThumbShape(enabledThumbRadius: 9),
                      ),
                      child: Slider(
                        key: const ValueKey('print-condition-visual-white'),
                        min: 60,
                        max: 100,
                        divisions: 40,
                        value: value,
                        label: '${value.round()}%',
                        onChanged: (v) =>
                            setState(() => _visualWhitePercent = v),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 8),
            Container(
              key: const ValueKey('print-condition-white-preview'),
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: Color.fromARGB(255, gray, gray, gray),
                border: Border.all(color: Colors.black38),
              ),
            ),
          ],
        ),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(_visualWhitePercent == null
                ? 'Не задан'
                : 'Условный оттенок: ${value.round()}%'),
            TextButton(
              key: const ValueKey('print-condition-white-set-clear'),
              onPressed: () => setState(() => _visualWhitePercent =
                  _visualWhitePercent == null ? value : null),
              child: Text(_visualWhitePercent == null ? 'Задать' : 'Очистить'),
            ),
          ],
        ),
        const Text('Визуальная оценка, не измерение Lab и не калибровка.'),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.existing != null
            ? 'Редактировать профиль'
            : widget.source == PrintConditionSource.iccImport
                ? 'Профессиональный ICC'
                : 'Ручной профиль'),
        content: SizedBox(
          width: 970,
          child: SingleChildScrollView(
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  _text(
                      'print-condition-name', 'Название (необязательно)', _name,
                      hint: 'Автоматически по машине, материалу и краскам',
                      readOnly: _identityReadOnly),
                  _text('print-condition-machine', 'Печатная машина', _machine,
                      readOnly: _identityReadOnly),
                  _text('print-condition-material', 'Материал (название)',
                      _material,
                      readOnly: _identityReadOnly),
                  _text('print-condition-inks', 'Система красок', _inks,
                      readOnly: _identityReadOnly),
                  if (_identityReadOnly)
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Text(
                          'Общие поля профиля организации пока доступны только для просмотра. Остальные параметры можно изменить.'),
                    ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<PrintMethod>(
                    key: const ValueKey('print-condition-method'),
                    initialValue: _method,
                    isExpanded: true,
                    decoration:
                        const InputDecoration(labelText: 'Способ печати'),
                    items: [
                      const DropdownMenuItem(
                          value: null, child: Text('Не выбран')),
                      for (final value in PrintMethod.values)
                        DropdownMenuItem(value: value, child: Text(value.label))
                    ],
                    onChanged: (value) => setState(() => _method = value),
                  ),
                  DropdownButtonFormField<PrintMaterialType>(
                    key: const ValueKey('print-condition-material-type'),
                    initialValue: _materialType,
                    isExpanded: true,
                    decoration:
                        const InputDecoration(labelText: 'Тип материала'),
                    items: [
                      const DropdownMenuItem(
                          value: null, child: Text('Не выбран')),
                      for (final value in PrintMaterialType.values)
                        DropdownMenuItem(value: value, child: Text(value.label))
                    ],
                    onChanged: (value) => setState(() => _materialType = value),
                  ),
                  const SizedBox(height: 16),
                  Text('Целевые параметры CMYK',
                      style: Theme.of(context).textTheme.titleSmall),
                  const Text(
                      'Все значения необязательны. TVI — процентные пункты. Подтверждённых ориентиров для сочетаний пока нет; вводите собственные значения.'),
                  const SizedBox(height: 6),
                  _targetTable(),
                  const SizedBox(height: 16),
                  Text('White · Цвет материала',
                      style: Theme.of(context).textTheme.titleSmall),
                  _visualWhitePicker(),
                  ExpansionTile(
                    key: const ValueKey('print-condition-measured-white'),
                    title: const Text('Измеренные параметры (необязательно)'),
                    initiallyExpanded: false,
                    children: [
                      Wrap(spacing: 8, runSpacing: 8, children: [
                        SizedBox(
                            width: 100,
                            child: _numeric(
                                'print-condition-white-l', 'L*', _whiteL)),
                        SizedBox(
                            width: 100,
                            child: _numeric(
                                'print-condition-white-a', 'a*', _whiteA)),
                        SizedBox(
                            width: 100,
                            child: _numeric(
                                'print-condition-white-b', 'b*', _whiteB)),
                      ]),
                      _text('print-condition-white-condition',
                          'Условия измерения белой точки', _whiteCondition,
                          hint: 'Например D50 · 2° · M1'),
                      const SizedBox(height: 8),
                      _numeric('print-condition-whiteness',
                          'Белизна бумаги (справочно)', _whiteness),
                    ],
                  ),
                  const Text(
                      'ICC необязателен. Черновик не применяется к сравнению.'),
                ]),
          ),
        ),
        actions: [
          if (_error != null)
            Text(_error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Отмена')),
          FilledButton(
              onPressed: _save,
              child: Text(widget.existing == null
                  ? 'Создать черновик'
                  : 'Сохранить изменения')),
        ],
      );
}
