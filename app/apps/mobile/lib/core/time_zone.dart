import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

bool _timeZonesInitialized = false;

DateTime dateTimeInZone(DateTime value, String? zoneName) {
  if (!_timeZonesInitialized) {
    tz_data.initializeTimeZones();
    _timeZonesInitialized = true;
  }
  try {
    final zone = tz.getLocation(
      zoneName?.trim().isNotEmpty == true ? zoneName!.trim() : 'Asia/Jakarta',
    );
    final converted = tz.TZDateTime.from(value.toUtc(), zone);
    return DateTime(
      converted.year,
      converted.month,
      converted.day,
      converted.hour,
      converted.minute,
      converted.second,
      converted.millisecond,
      converted.microsecond,
    );
  } on tz.LocationNotFoundException {
    return value.toLocal();
  }
}

String indonesiaZoneLabel(String? zoneName) => switch (zoneName) {
  'Asia/Jakarta' => 'WIB',
  'Asia/Makassar' => 'WITA',
  'Asia/Jayapura' => 'WIT',
  _ => zoneName?.trim().isNotEmpty == true ? zoneName!.trim() : 'WIB',
};

DateTime dateTimeFromZone(DateTime civilTime, String? zoneName) {
  if (!_timeZonesInitialized) {
    tz_data.initializeTimeZones();
    _timeZonesInitialized = true;
  }
  try {
    final zone = tz.getLocation(
      zoneName?.trim().isNotEmpty == true ? zoneName!.trim() : 'Asia/Jakarta',
    );
    return tz.TZDateTime(
      zone,
      civilTime.year,
      civilTime.month,
      civilTime.day,
      civilTime.hour,
      civilTime.minute,
      civilTime.second,
      civilTime.millisecond,
      civilTime.microsecond,
    ).toUtc();
  } on tz.LocationNotFoundException {
    return DateTime.utc(
      civilTime.year,
      civilTime.month,
      civilTime.day,
      civilTime.hour,
      civilTime.minute,
      civilTime.second,
    );
  }
}
