import 'package:go_router/go_router.dart';

import '../../../core/routes.dart';
import '../data/chat_repository.dart';
import 'conversation_screen.dart';
import 'inbox_screen.dart';

/// Tab branch for Inbox. Root must stay at Routes.inbox.
final inboxRoutes = <RouteBase>[
  GoRoute(
    path: Routes.inbox,
    builder: (_, _) => const InboxScreen(),
    routes: [
      // Routes.chatForRide(rideId)
      GoRoute(path: 'ride/:rideId', builder: (_, s) => ChatForRideScreen(rideId: s.pathParameters['rideId']!)),
      // Routes.conversation(id); `extra` may carry the Conversation from the inbox row.
      GoRoute(
        path: 'c/:id',
        builder: (_, s) => ConversationScreen(
          id: s.pathParameters['id']!,
          initial: s.extra is Conversation ? s.extra as Conversation : null,
        ),
      ),
    ],
  ),
];
