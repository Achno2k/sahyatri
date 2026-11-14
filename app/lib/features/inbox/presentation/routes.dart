import 'package:go_router/go_router.dart';

import '../../../core/routes.dart';
import '../../shell/presentation/placeholder_tab.dart';

/// Tab branch for Inbox. Root must stay at Routes.inbox.
final inboxRoutes = <RouteBase>[
  GoRoute(path: Routes.inbox, builder: (_, _) => const PlaceholderTab(title: 'Inbox', note: 'Messages with co-travellers.')),
];
