class CalibrationCalculationCancelled implements Exception {
  const CalibrationCalculationCancelled();
}

class CalibrationCalculation {
  bool _cancelled = false;
  void Function()? _cancelHandler;

  bool get isCancelled => _cancelled;

  void setCancelHandler(void Function()? handler) {
    _cancelHandler = handler;
    if (_cancelled) handler?.call();
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _cancelHandler?.call();
  }

  void throwIfCancelled() {
    if (_cancelled) throw const CalibrationCalculationCancelled();
  }
}
