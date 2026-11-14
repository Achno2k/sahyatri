import 'package:go_router/go_router.dart';

import '../../../core/routes.dart';
import 'publish_screen.dart';

/// Tab branch for Publish. Root must stay at Routes.publish.
final publishRoutes = <RouteBase>[
  GoRoute(path: Routes.publish, builder: (_, _) => const PublishScreen()),
];
