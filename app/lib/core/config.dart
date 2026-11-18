/// Build-time config: `flutter run --dart-define=API_BASE_URL=https://…/v1`.
const apiBaseUrl = String.fromEnvironment('API_BASE_URL', defaultValue: 'http://localhost:8081/v1');
const googleClientId = String.fromEnvironment('GOOGLE_CLIENT_ID');
const googleServerClientId = String.fromEnvironment('GOOGLE_SERVER_CLIENT_ID');

/// Real Google map only when the native Maps keys are configured (Android `MAPS_API_KEY` gradle
/// property / local.properties, iOS `ios/Flutter/Maps.xcconfig`). Off: every map is a placeholder.
/// iOS: set it only together with Maps.xcconfig; without the key the first map view crashes.
const mapsEnabled = bool.fromEnvironment('MAPS_ENABLED');
