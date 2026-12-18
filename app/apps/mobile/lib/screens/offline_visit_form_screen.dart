import 'dart:io';
import 'dart:typed_data';

import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../models/offline_client_visit.dart';
import '../services/auth_service.dart';
import '../services/location_service.dart';
import '../services/offline_attendance_queue.dart' show createIdempotencyKey;
import '../services/offline_photo_storage.dart';
import '../theme/app_theme.dart';
import 'proof_camera_screen.dart';

/// Form kunjungan client yang dapat dipakai tanpa login aktif maupun dari
/// dalam aplikasi. Data dan foto disimpan ke antrean lokal persisten lalu
/// dikirim otomatis setelah ada sesi dan koneksi.
class OfflineVisitFormScreen extends StatefulWidget {
  const OfflineVisitFormScreen({
    super.key,
    required this.auth,
    this.locationService,
    this.offlineDirectory,
  });

  final AuthService auth;
  final LocationService? locationService;
  final Future<Directory> Function()? offlineDirectory;

  @override
  State<OfflineVisitFormScreen> createState() => _OfflineVisitFormScreenState();
}

class _OfflineVisitFormScreenState extends State<OfflineVisitFormScreen> {
  late final LocationService _location;
  final ImagePicker _picker = ImagePicker();
  final TextEditingController _clientName = TextEditingController();
  final TextEditingController _clientAddress = TextEditingController();
  final TextEditingController _notes = TextEditingController();
  final TextEditingController _latitude = TextEditingController();
  final TextEditingController _longitude = TextEditingController();
  GpsReading? _gps;
  String? _locationMessage;
  bool _locating = false;
  Uint8List? _photo;
  String _photoName = 'kunjungan.jpg';
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _location = widget.locationService ?? LocationService();
    _refreshLocation();
  }

  @override
  void dispose() {
    _clientName.dispose();
    _clientAddress.dispose();
    _notes.dispose();
    _latitude.dispose();
    _longitude.dispose();
    super.dispose();
  }

  Future<void> _refreshLocation() async {
    if (_locating) return;
    setState(() {
      _locating = true;
      _locationMessage = null;
    });
    try {
      final reading = await _location.current();
      if (!mounted) return;
      setState(() {
        _gps = reading;
        _latitude.text = reading.latitude.toStringAsFixed(6);
        _longitude.text = reading.longitude.toStringAsFixed(6);
      });
    } on LocationUnavailableException catch (error) {
      if (!mounted) return;
      setState(() => _locationMessage = error.message);
    } catch (_) {
      if (!mounted) return;
      setState(
        () => _locationMessage = 'Lokasi GPS belum tersedia. Isi koordinat manual atau simpan tanpa koordinat.',
      );
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  Future<void> _capturePhoto() async {
    final photo = await Navigator.of(context).push<Uint8List>(
      MaterialPageRoute<Uint8List>(builder: (_) => const ProofCameraScreen()),
    );
    if (photo == null || !mounted) return;
    setState(() {
      _photo = photo;
      _photoName = 'kunjungan.jpg';
    });
  }

  Future<void> _pickPhoto() async {
    try {
      final picked = await _picker.pickImage(
        source: ImageSource.gallery,
        imageQuality: 85,
        maxWidth: 1600,
      );
      if (picked == null || !mounted) return;
      final bytes = await picked.readAsBytes();
      if (!mounted) return;
      setState(() {
        _photo = bytes;
        _photoName = picked.name;
      });
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Gambar tidak dapat dipilih.')),
      );
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _save() async {
    if (_saving) return;
    final name = _clientName.text.trim();
    final notes = _notes.text.trim();
    if (name.length < 2) {
      _showMessage('Nama client minimal 2 karakter.');
      return;
    }
    if (notes.length < 3) {
      _showMessage('Keterangan kunjungan wajib diisi.');
      return;
    }
    final latText = _latitude.text.trim();
    final lngText = _longitude.text.trim();
    double? latitude;
    double? longitude;
    if (latText.isNotEmpty || lngText.isNotEmpty) {
      latitude = double.tryParse(latText);
      longitude = double.tryParse(lngText);
      if (latitude == null || longitude == null) {
        _showMessage('Koordinat latitude dan longitude harus berupa angka.');
        return;
      }
      if (latitude < -90 ||
          latitude > 90 ||
          longitude < -180 ||
          longitude > 180) {
        _showMessage('Koordinat lokasi tidak valid.');
        return;
      }
    }
    setState(() => _saving = true);
    try {
      final key = createIdempotencyKey();
      var photoPath = '';
      if (_photo != null) {
        final directory =
            await (widget.offlineDirectory ??
                offlineClientVisitPhotoDirectory)();
        await directory.create(recursive: true);
        final extension = _extension(_photoName);
        photoPath = '${directory.path}/$key$extension';
        await File(photoPath).writeAsBytes(_photo!, flush: true);
      }
      await widget.auth.visitQueue.add(
        OfflineClientVisitEntry(
          idempotencyKey: key,
          kind: 'AD_HOC',
          clientName: name,
          clientAddress: _clientAddress.text.trim(),
          notes: notes,
          latitude: latitude,
          longitude: longitude,
          accuracyMeters: _gps?.accuracyMeters ?? 0,
          photoPath: photoPath,
          photoName: _photoName,
          clientCapturedAt: DateTime.now().toUtc(),
        ),
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (_) {
      if (!mounted) return;
      _showMessage('Kunjungan gagal disimpan ke antrean lokal.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _extension(String filename) {
    final lower = filename.toLowerCase();
    if (lower.endsWith('.png')) return '.png';
    if (lower.endsWith('.webp')) return '.webp';
    return '.jpg';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        title: const Text('Input Kunjungan (Offline)'),
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.yellowSoft,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.yellowLine),
            ),
            child: const Text(
              'Data kunjungan disimpan lokal beserta fotonya. Setelah ada '
              'koneksi dan Anda masuk ke akun, kunjungan dikirim otomatis '
              'ke server (Publik lalu Lokal Kantor).',
              style: TextStyle(
                fontSize: 11.5,
                height: 1.4,
                color: AppColors.yellowInk,
              ),
            ),
          ),
          const SizedBox(height: 14),
          TextField(
            key: const Key('visit-client-name'),
            controller: _clientName,
            textInputAction: TextInputAction.next,
            maxLength: 160,
            decoration: const InputDecoration(
              labelText: 'Nama client / tujuan kunjungan',
              hintText: 'Contoh: PT Nusantara Jaya',
              counterText: '',
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            key: const Key('visit-client-address'),
            controller: _clientAddress,
            textInputAction: TextInputAction.next,
            maxLength: 500,
            decoration: const InputDecoration(
              labelText: 'Alamat client',
              hintText: 'Alamat lokasi kunjungan',
              counterText: '',
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            key: const Key('visit-notes'),
            controller: _notes,
            minLines: 2,
            maxLines: 4,
            maxLength: 1000,
            decoration: const InputDecoration(
              labelText: 'Catatan kunjungan',
              hintText: 'Tujuan, hasil, PIC yang ditemui, atau kendala.',
            ),
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: _gps == null ? AppColors.yellowSoft : AppColors.greenSoft,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: _gps == null
                    ? AppColors.yellowLine
                    : AppColors.greenLine,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.my_location,
                      size: 15,
                      color: AppColors.greenDark,
                    ),
                    const SizedBox(width: 6),
                    const Expanded(
                      child: Text(
                        'Lokasi GPS (opsional)',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.ink,
                        ),
                      ),
                    ),
                    TextButton.icon(
                      key: const Key('visit-refresh-location'),
                      onPressed: _locating ? null : _refreshLocation,
                      icon: _locating
                          ? const SizedBox.square(
                              dimension: 12,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.refresh, size: 15),
                      label: const Text('Refresh'),
                    ),
                  ],
                ),
                if (_locationMessage != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text(
                      _locationMessage!,
                      style: const TextStyle(
                        fontSize: 10.5,
                        color: AppColors.yellowInk,
                      ),
                    ),
                  ),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const Key('visit-latitude'),
                        controller: _latitude,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                          signed: true,
                        ),
                        decoration: const InputDecoration(
                          labelText: 'Latitude',
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        key: const Key('visit-longitude'),
                        controller: _longitude,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                          signed: true,
                        ),
                        decoration: const InputDecoration(
                          labelText: 'Longitude',
                          isDense: true,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  key: const Key('visit-camera'),
                  onPressed: _saving ? null : _capturePhoto,
                  icon: const Icon(Icons.photo_camera_outlined, size: 17),
                  label: const Text('Kamera'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  key: const Key('visit-gallery'),
                  onPressed: _saving ? null : _pickPhoto,
                  icon: const Icon(Icons.photo_library_outlined, size: 17),
                  label: const Text('Galeri'),
                ),
              ),
            ],
          ),
          if (_photo != null) ...[
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(9),
              child: Image.memory(
                _photo!,
                key: const Key('visit-photo-preview'),
                width: double.infinity,
                height: 120,
                fit: BoxFit.cover,
              ),
            ),
          ],
          const SizedBox(height: 14),
          SizedBox(
            height: 46,
            child: FilledButton.icon(
              key: const Key('visit-save'),
              onPressed: _saving ? null : _save,
              icon: _saving
                  ? const SizedBox.square(
                      dimension: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.save_outlined, size: 17),
              label: Text(_saving ? 'Menyimpan…' : 'Simpan ke Antrean Lokal'),
            ),
          ),
        ],
      ),
    );
  }
}
