/// A local calendar day, shared across restarts and the Windows tray.
class UpdatePreferences {
  const UpdatePreferences({
    this.enabled = false,
    this.checkedDay,
    this.ignoredVersion,
  });

  final bool enabled;
  final int? checkedDay;
  final String? ignoredVersion;

  factory UpdatePreferences.read(Object? data) {
    if (data is! Map) return const UpdatePreferences();
    return UpdatePreferences(
      enabled: data['enabled'] == true,
      checkedDay: data['checkedDay'] is int ? data['checkedDay'] as int : null,
      ignoredVersion: data['ignoredVersion'] is String
          ? data['ignoredVersion'] as String
          : null,
    );
  }

  Map<String, Object?> toMap() => {
    'enabled': enabled,
    'checkedDay': ?checkedDay,
    'ignoredVersion': ?ignoredVersion,
  };

  static int day(DateTime time) {
    final local = time.toLocal();
    return local.year * 10000 + local.month * 100 + local.day;
  }

  bool isDue(DateTime now) => enabled && checkedDay != day(now);

  UpdatePreferences toggle(bool value) => UpdatePreferences(
    enabled: value,
    checkedDay: checkedDay,
    ignoredVersion: ignoredVersion,
  );

  UpdatePreferences checked(DateTime now, {String? ignore}) =>
      UpdatePreferences(
        enabled: enabled,
        checkedDay: day(now),
        ignoredVersion: ignore ?? ignoredVersion,
      );
}
