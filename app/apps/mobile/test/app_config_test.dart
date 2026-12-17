import 'package:absensi_mobile/core/app_config.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('membaca API_PUBLIC_URL dan API_LOCAL_URL dari format .env', () {
    final values = parseDotEnv('''
# komentar
API_PUBLIC_URL="https://absensi.example.com/"
export API_LOCAL_URL='http://192.168.1.10:3000/'
''');
    expect(values['API_PUBLIC_URL'], 'https://absensi.example.com/');
    expect(values['API_LOCAL_URL'], 'http://192.168.1.10:3000/');

    final config = AppConfig.fromEnvContent('''
API_PUBLIC_URL="https://absensi.example.com/"
API_LOCAL_URL='http://192.168.1.10:3000/'
''');
    expect(config.publicUrl, 'https://absensi.example.com');
    expect(config.localUrl, 'http://192.168.1.10:3000');
    expect(config.defaultBaseUrl, 'https://absensi.example.com');
    expect(config.probeTimeout, const Duration(seconds: 4));
  });

  test('menolak kedua URL kosong dengan pesan konfigurasi jelas', () {
    expect(
      () => AppConfig.fromEnvContent('API_PUBLIC_URL=""\nAPI_LOCAL_URL=""'),
      throwsA(
        isA<AppConfigException>().having(
          (error) => error.message,
          'message',
          contains('API_PUBLIC_URL dan API_LOCAL_URL'),
        ),
      ),
    );
  });

  test('API_PUBLIC_URL menerima HTTP untuk IP publik non-TLS', () {
    final config = AppConfig.fromEnvContent(
      'API_PUBLIC_URL=http://103.93.132.214:3013/\nAPI_LOCAL_URL=',
    );
    expect(config.publicUrl, 'http://103.93.132.214:3013');
    expect(config.localUrl, isNull);
    expect(config.defaultBaseUrl, 'http://103.93.132.214:3013');
    expect(config.hasPublic, true);
  });

  test('API_PUBLIC_URL menolak skema selain http dan https', () {
    expect(
      () => AppConfig.fromEnvContent(
        'API_PUBLIC_URL=ftp://103.93.132.214:3013\nAPI_LOCAL_URL=',
      ),
      throwsA(
        isA<AppConfigException>().having(
          (error) => error.message,
          'message',
          contains('http:// atau https://'),
        ),
      ),
    );
  });

  test('API_LOCAL_URL HTTP hanya untuk host LAN/privat', () {
    final config = AppConfig.fromEnvContent(
      'API_PUBLIC_URL=https://absensi.example.com\n'
      'API_LOCAL_URL=http://10.20.30.40:3010',
    );
    expect(config.localUrl, 'http://10.20.30.40:3010');

    expect(
      () => AppConfig.fromEnvContent(
        'API_PUBLIC_URL=https://absensi.example.com\n'
        'API_LOCAL_URL=http://absensi.example.com',
      ),
      throwsA(isA<AppConfigException>()),
    );
  });

  test('URL tidak valid menolak dengan nama variabel', () {
    expect(
      () => AppConfig.fromEnvContent('API_PUBLIC_URL=not-a-url\nAPI_LOCAL_URL='),
      throwsA(
        isA<AppConfigException>().having(
          (error) => error.message,
          'message',
          contains('API_PUBLIC_URL'),
        ),
      ),
    );
  });

  test('hanya API_LOCAL_URL valid tetap boleh dipakai', () {
    final config = AppConfig.fromEnvContent(
      'API_PUBLIC_URL=\nAPI_LOCAL_URL=http://localhost:3000',
    );
    expect(config.publicUrl, isNull);
    expect(config.localUrl, 'http://localhost:3000');
    expect(config.defaultBaseUrl, 'http://localhost:3000');
  });
}
