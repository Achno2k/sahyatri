import 'package:url_launcher/url_launcher.dart';

import 'geo.dart';

/// Google Maps search URL for a point; opens the Maps app when installed, else the browser.
Uri mapsUrl(GeoPoint p) => Uri.parse('https://www.google.com/maps/search/?api=1&query=${p.lat},${p.lng}');

/// "Open in Maps". False when nothing could open the link.
Future<bool> openInMaps(GeoPoint p) async {
  try {
    return await launchUrl(mapsUrl(p), mode: LaunchMode.externalApplication);
  } catch (_) {
    return false;
  }
}
