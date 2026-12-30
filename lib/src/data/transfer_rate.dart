/// Per-transfer byte samples, independent of wall-clock changes and the
/// opposite direction. Short bursts settle over roughly half a second.
class TransferRate {
  TransferRate({int initialBytes = 0}) : _lastBytes = initialBytes;
  int _lastUs = 0, _lastBytes;
  double _rate = 0;

  int get bytesPerSecond => _rate.round();

  void sample(int bytes, int elapsedUs) {
    final interval = elapsedUs - _lastUs;
    if (bytes < _lastBytes || elapsedUs < _lastUs) {
      _rate = 0;
      _lastBytes = bytes;
      _lastUs = elapsedUs;
      return;
    }
    if (interval < 80000) return;
    final current =
        (bytes - _lastBytes) * Duration.microsecondsPerSecond / interval;
    final weight = _rate == 0 ? 1.0 : (interval / 480000).clamp(.22, 1.0);
    _rate += (current - _rate) * weight;
    _lastBytes = bytes;
    _lastUs = elapsedUs;
  }
}
