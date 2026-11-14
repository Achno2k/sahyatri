/// Route paths shared by the router and every feature.
abstract final class Routes {
  static const splash = '/splash';
  static const welcome = '/welcome';
  static const login = '/login'; // everything under /login is reachable signed out
  static const onboarding = '/onboarding'; // everything under /onboarding is the onboarding flow

  // Tab roots. Each feature's routes.dart nests its screens under its root.
  static const search = '/search';
  static const publish = '/publish';
  static const rides = '/rides';
  static const inbox = '/inbox';
  static const profile = '/profile';
}
