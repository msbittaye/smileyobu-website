import 'dart:io';

import 'i18n/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

/// Parcel and proof-of-delivery photos, kept in the app's own storage.
class SpectrumPhotos {
  static final ImagePicker _picker = ImagePicker();

  /// 1280 px wide at quality 65: about 100–200 KB, still clear enough to see the parcel and the door.
  static Future<String?> pick({required ImageSource source, required String prefix, double width = 1280}) async {
    final picked = await _picker.pickImage(source: source, maxWidth: width, imageQuality: 65);
    if (picked == null) return null;
    return _store(picked, prefix);
  }

  static Future<String> _store(XFile picked, String prefix) async {
    final dir = await getApplicationDocumentsDirectory();
    final folder = Directory('${dir.path}/spectrum_photos');
    if (!await folder.exists()) await folder.create(recursive: true);
    final dot = picked.path.lastIndexOf('.');
    final extension = dot > 0 ? picked.path.substring(dot) : '.jpg';
    final target = '${folder.path}/${prefix}_${DateTime.now().millisecondsSinceEpoch}$extension';
    await File(picked.path).copy(target);
    return target;
  }

  /// Android may close the app while the camera is open (common on low
  /// memory or battery saver). The photo taken is then handed back the next
  /// time the app asks for it. Returns null when there is nothing to recover.
  static Future<String?> recoverLostPhoto(String prefix) async {
    if (!Platform.isAndroid) return null;
    try {
      final response = await _picker.retrieveLostData();
      if (response.isEmpty) return null;
      final files = response.files;
      final file = response.file ?? (files != null && files.isNotEmpty ? files.first : null);
      if (file == null) return null;
      return await _store(file, prefix);
    } catch (_) {
      return null;
    }
  }

  static Future<String?> takePhoto(String prefix) => pick(source: ImageSource.camera, prefix: prefix);

  /// Lets the user choose the camera or the gallery.
  static Future<String?> choose(BuildContext context, {required String prefix, double width = 1280}) async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (sheet) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(leading: const Icon(Icons.photo_camera_outlined), title: const Text('Take a photo'),
          onTap: () => Navigator.pop(sheet, ImageSource.camera)),
        ListTile(leading: const Icon(Icons.photo_library_outlined), title: const Text('Choose from gallery'),
          onTap: () => Navigator.pop(sheet, ImageSource.gallery)),
      ])),
    );
    if (source == null) return null;
    return pick(source: source, prefix: prefix, width: width);
  }
}

/// Small photo preview; tap to see it full screen.
class PhotoThumb extends StatelessWidget {
  const PhotoThumb({super.key, required this.path, this.height = 160});
  final String? path;
  final double height;

  @override
  Widget build(BuildContext context) {
    final value = path;
    if (value == null || value.isEmpty) return const SizedBox.shrink();
    final file = File(value);
    Widget missing(BuildContext context, Object error, StackTrace? stack) => Container(
      height: 48, alignment: Alignment.centerLeft,
      child: const Text('Photo not available on this phone.'),
    );
    return GestureDetector(
      onTap: () => showDialog<void>(context: context, builder: (dialogContext) => Dialog(
        insetPadding: const EdgeInsets.all(12),
        child: InteractiveViewer(child: Image.file(file, fit: BoxFit.contain, errorBuilder: missing)),
      )),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Image.file(file, height: height, width: double.infinity, fit: BoxFit.cover, errorBuilder: missing),
      ),
    );
  }
}
