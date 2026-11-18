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

  /// Chat with the driver of a ride (inbox feature resolves or creates the conversation).
  static String chatForRide(String rideId) => '$inbox/ride/$rideId';

  /// A conversation by id.
  static String conversation(String id) => '$inbox/c/$id';

  /// Passenger's booking detail (rides feature).
  static String booking(String id) => '$rides/booking/$id';

  /// Driver's view of one published ride with its requests (rides feature).
  static String myRide(String id) => '$rides/ride/$id';

  /// Owner's trip screen for a ride: heading, start, end (trip feature).
  static String ownerTrip(String rideId) => '${myRide(rideId)}/trip';
}
