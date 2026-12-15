int readerPrefetchCount({
  required int configured,
  required bool ios,
  required bool busy,
  required int usedBytes,
  required int maximumBytes,
  required int pending,
  bool memoryPressure = false,
}) {
  if (memoryPressure) return 0;
  if (configured <= 0 ||
      maximumBytes <= 0 ||
      pending >= 4 ||
      usedBytes >= maximumBytes) {
    return 0;
  }
  final limit = ios ? 2 : 15;
  if (busy || pending > 0 || usedBytes * 4 >= maximumBytes * 3) return 1;
  return configured.clamp(0, limit);
}
