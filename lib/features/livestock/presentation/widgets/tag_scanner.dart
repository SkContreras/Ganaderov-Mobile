import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

Future<String?> scanTag(BuildContext context) => Navigator.of(
  context,
  rootNavigator: true,
).push<String>(MaterialPageRoute(builder: (_) => const _Scanner()));

List<String> tagCandidates(Iterable<String?> codes) {
  final valid = <String>{};
  for (final raw in codes) {
    final tag = raw?.trim() ?? '';
    if (tag.isEmpty ||
        tag.length > 120 ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(tag)) {
      continue;
    }
    valid.add(tag);
  }
  return valid.toList();
}

class _Scanner extends StatefulWidget {
  const _Scanner();
  @override
  State<_Scanner> createState() => _ScannerState();
}

class _ScannerState extends State<_Scanner> {
  bool returned = false, busy = false;
  String? notice;
  bool get active =>
      mounted && !returned && ModalRoute.of(context)?.isCurrent == true;

  Future<void> _resolve(
    BarcodeCapture? capture, {
    required bool gallery,
  }) async {
    if (!active) return;
    final tags = tagCandidates(
      capture?.barcodes.map((code) => code.rawValue) ?? const [],
    );
    if (tags.isEmpty) {
      if (gallery) notice = 'No se encontró un código legible. Elige otra foto o escribe el arete.';
      return;
    }
    // A photo can contain more than one ear tag. Never assign an arbitrary
    // animal when several distinct codes are visible in the same frame.
    final tag = tags.length == 1
        ? tags.first
        : await showModalBottomSheet<String>(
            context: context,
            useSafeArea: true,
            builder: (sheet) => ListView.builder(
              shrinkWrap: true,
              itemCount: tags.length + 1,
              itemBuilder: (_, i) => i == 0
                  ? const ListTile(
                      title: Text('Elige el arete que corresponde'),
                    )
                  : ListTile(
                      leading: const Icon(Icons.qr_code),
                      title: Text(tags[i - 1]),
                      onTap: () => Navigator.pop(sheet, tags[i - 1]),
                    ),
            ),
          );
    if (!mounted || !active || tag == null) return;
    returned = true;
    Navigator.pop(context, tag);
  }

  Future<void> _camera(BarcodeCapture capture) async {
    if (busy || !active) return;
    busy = true;
    try {
      await _resolve(capture, gallery: false);
    } finally {
      busy = false;
    }
  }

  Future<void> _gallery() async {
    if (busy || !active) return;
    setState(() {
      busy = true;
      notice = null;
    });
    try {
      final file = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        maxWidth: 2048,
        maxHeight: 2048,
        requestFullMetadata: false,
      );
      if (file == null || !active) return;
      final capture = await MobileScannerPlatform.instance
          .analyzeImage(file.path)
          .timeout(const Duration(seconds: 25));
      await _resolve(capture, gallery: true);
    } catch (_) {
      notice =
          'No se pudo leer la foto. Inténtalo de nuevo o escribe el arete.';
    } finally {
      if (mounted && !returned) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Escanear arete')),
    body: SafeArea(
      child: Column(
        children: [
          Expanded(
            child: MobileScanner(
              tapToFocus: true,
              placeholderBuilder: (_) =>
                  const Center(child: CircularProgressIndicator()),
              errorBuilder: (_, error) => const Center(
                child: SingleChildScrollView(
                  padding: EdgeInsets.all(20),
                  child: Text(
                    'No se pudo acceder a la cámara. Revisa el permiso en Android, elige una foto o vuelve para escribir el arete.',
                  ),
                ),
              ),
              onDetect: _camera,
            ),
          ),
          if (busy) const LinearProgressIndicator(),
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * .36,
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
              child: Column(
                children: [
                  Text(
                    notice ?? 'Comprueba el número del código de barras o QR antes de guardar.',
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      OutlinedButton.icon(
                        icon: const Icon(Icons.photo_library_outlined),
                        onPressed: busy ? null : _gallery,
                        label: const Text('Leer foto'),
                      ),
                      TextButton(
                        onPressed: busy ? null : () => Navigator.pop(context),
                        child: const Text('Escribir a mano'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
