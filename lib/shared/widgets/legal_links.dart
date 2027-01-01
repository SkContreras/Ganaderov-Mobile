import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

class LegalLinks extends StatelessWidget {
  const LegalLinks({super.key});
  static const pages = {
    'Privacidad': 'privacidad.html',
    'Términos del servicio': 'terminos.html',
    'Eliminación de datos': 'eliminar-datos.html',
  };

  Future<void> _open(BuildContext context, String page) async {
    try {
      final opened = await launchUrl(
        Uri.https('ganaderov.vercel.app', '/$page'),
        mode: LaunchMode.externalApplication,
      );
      if (opened) return;
    } catch (_) {
      // The device may not have a web browser.
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Puedes consultar esta página en ganaderov.vercel.app/$page',
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) => Wrap(
    alignment: WrapAlignment.center,
    children: [
      for (final entry in pages.entries)
        TextButton(
          onPressed: () => _open(context, entry.value),
          child: Text(entry.key),
        ),
    ],
  );
}
