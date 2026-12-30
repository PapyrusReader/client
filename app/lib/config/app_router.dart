import 'package:papyrus/config/page_history.dart';
import 'package:papyrus/pages/reading_timer_page.dart';
import 'package:papyrus/pages/watched_folders_page.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/pages/auth/factor_login_page.dart';
import 'package:papyrus/pages/auth/oauth_callback_page.dart';
import 'package:papyrus/pages/auth/verification_page.dart';
import 'package:papyrus/platform/web_redirect.dart';
import 'package:papyrus/pages/book_details_page.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/pages/bookmarks_page.dart';
import 'package:papyrus/pages/book_edit_page.dart';
import 'package:papyrus/pages/dashboard_page.dart';
import 'package:papyrus/pages/dictionaries_page.dart';
import 'package:papyrus/pages/developer_options_page.dart';
import 'package:papyrus/pages/goals_page.dart';
import 'package:papyrus/pages/library_page.dart';
import 'package:papyrus/pages/catalogs_page.dart';
import 'package:papyrus/pages/catalog_book_page.dart';
import 'package:papyrus/pages/forgot_password_page.dart';
import 'package:papyrus/pages/login_page.dart';
import 'package:papyrus/admin/admin_navigation.dart';
import 'package:papyrus/pages/admin_storage_page.dart';
import 'package:papyrus/pages/admin_users_page.dart';
import 'package:papyrus/pages/profile_page.dart';
import 'package:papyrus/pages/account_security_page.dart';
import 'package:papyrus/auth/account_security.dart';
import 'package:papyrus/pages/licenses_page.dart';
import 'package:papyrus/pages/support_page.dart';
import 'package:papyrus/services/support_api_client.dart';
import 'package:papyrus/services/license_packages.dart';
import 'package:papyrus/pages/register_page.dart';
import 'package:papyrus/pages/reader_page.dart';
import 'package:papyrus/pages/search_options_page.dart';
import 'package:papyrus/pages/shelf_contents_page.dart';
import 'package:papyrus/pages/shelves_page.dart';
import 'package:papyrus/pages/statistics_page.dart';
import 'package:papyrus/pages/annotations_page.dart';
import 'package:papyrus/pages/acquisition_page.dart';
import 'package:papyrus/pages/notes_page.dart';
import 'package:papyrus/pages/welcome_page.dart';
import 'package:papyrus/providers/acquisition_availability_provider.dart';
import 'package:papyrus/widgets/shell/adaptive_app_shell.dart';
import 'package:papyrus/providers/preferences_provider.dart';
import 'package:papyrus/providers/sync_settings_provider.dart';
import 'package:papyrus/widgets/auth/app_loading_screen.dart';
import 'package:papyrus/updates/update_controller.dart';
import 'package:papyrus/updates/update_settings.dart';

class AppRouter {
  final AuthProvider authProvider;
  final UpdateController updateController;
  final PreferencesProvider preferencesProvider;
  final SyncSettingsProvider syncSettingsProvider;
  final AcquisitionAvailabilityProvider acquisitionAvailabilityProvider;
  final rootNavigatorKey = GlobalKey<NavigatorState>();
  final shellNavigatorKey = GlobalKey<NavigatorState>();
  final _updateNavigatorKey = GlobalKey<NavigatorState>();

  AppRouter({
    required this.authProvider,
    required this.updateController,
    required this.preferencesProvider,
    required this.syncSettingsProvider,
    required this.acquisitionAvailabilityProvider,
  }) {
    // Catalog browsing pushes visited pages to preserve their state on Back.
    // Reflect those destinations in web URLs for refresh, sharing and history.
    GoRouter.optionURLReflectsImperativeAPIs = true;
  }

  late final GoRouter router = GoRouter(
    debugLogDiagnostics: false,
    navigatorKey: rootNavigatorKey,
    refreshListenable: Listenable.merge([
      authProvider,
      preferencesProvider,
      syncSettingsProvider,
      acquisitionAvailabilityProvider,
    ]),
    routes: _withUpdateNotice([
      GoRoute(
        path: '/verify-email',
        pageBuilder: (context, state) => NoTransitionPage(
          key: state.pageKey,
          child: VerificationPage(token: takeVerificationToken(state.uri.queryParameters['token']), isLink: true),
        ),
      ),
      GoRoute(
        path: '/verification',
        pageBuilder: (context, state) => NoTransitionPage(key: state.pageKey, child: const VerificationPage()),
      ),
      GoRoute(
        path: '/startup',
        pageBuilder: (context, state) => NoTransitionPage(key: state.pageKey, child: const AppLoadingScreen()),
      ),
      GoRoute(
        path: '/',
        pageBuilder: (context, state) => NoTransitionPage(key: state.pageKey, child: const WelcomePage()),
        routes: [
          GoRoute(
            name: 'LOGIN',
            path: 'login',
            pageBuilder: (context, state) => NoTransitionPage(key: state.pageKey, child: const LoginPage()),
            routes: [
              GoRoute(
                path: 'two-factor',
                pageBuilder: (context, state) => NoTransitionPage(key: state.pageKey, child: const FactorLoginPage()),
              ),
            ],
          ),
          GoRoute(
            name: 'REGISTER',
            path: 'register',
            pageBuilder: (context, state) => NoTransitionPage(key: state.pageKey, child: const RegisterPage()),
          ),
          GoRoute(
            name: 'FORGOT_PASSWORD',
            path: 'forgot-password',
            pageBuilder: (context, state) => NoTransitionPage(key: state.pageKey, child: const ForgotPasswordPage()),
          ),
          GoRoute(
            name: 'RESET_PASSWORD',
            path: 'reset-password',
            pageBuilder: (context, state) => NoTransitionPage(
              key: state.pageKey,
              child: ForgotPasswordPage(resetToken: state.uri.queryParameters['token'], isResetLink: true),
            ),
          ),
          GoRoute(
            name: 'AUTH_CALLBACK',
            path: 'auth/callback',
            pageBuilder: (context, state) => NoTransitionPage(
              key: state.pageKey,
              child: OAuthCallbackPage(callbackUri: state.uri),
            ),
          ),
        ],
      ),
      // Main app routes (with adaptive shell)
      ShellRoute(
        navigatorKey: shellNavigatorKey,
        pageBuilder: (context, state, child) => NoTransitionPage(
          key: state.pageKey,
          child: NavigatorPopHandler<Object?>(
            onPopWithResult: (_) => shellNavigatorKey.currentState?.maybePop(),
            child: AdaptiveAppShell(child: child),
          ),
        ),
        routes: [
          // Dashboard
          GoRoute(
            name: 'DASHBOARD',
            path: '/dashboard',
            pageBuilder: (context, state) => NoTransitionPage(key: state.pageKey, child: const DashboardPage()),
          ),
          // Books is a landing page. Other direct library links use /library as their parent.
          GoRoute(
            name: 'BOOKS',
            path: '/library/books',
            pageBuilder: (context, state) => NoTransitionPage(key: state.pageKey, child: const LibraryPage()),
          ),
          GoRoute(
            name: 'LIBRARY',
            path: '/library',
            redirect: (context, state) {
              return state.uri.path == '/library' ? state.uri.replace(path: '/library/books').toString() : null;
            },
            pageBuilder: (context, state) => NoTransitionPage(key: state.pageKey, child: const LibraryPage()),
            routes: [
              GoRoute(
                path: 'folders',
                pageBuilder: (context, state) =>
                    NoTransitionPage(key: state.pageKey, child: const WatchedFoldersPage()),
              ),
              GoRoute(
                name: 'CATALOGS',
                path: 'catalogs',
                pageBuilder: (context, state) => NoTransitionPage(key: state.pageKey, child: const CatalogsPage()),
                routes: [
                  GoRoute(
                    name: 'CATALOG',
                    path: ':catalogId',
                    routes: [catalogBookRoute()],
                    pageBuilder: (context, state) => NoTransitionPage(
                      key: state.pageKey,
                      child: CatalogsPage.fromRoute(state),
                    ),
                  ),
                ],
              ),
              GoRoute(
                name: 'SHELVES',
                path: 'shelves',
                pageBuilder: (context, state) => NoTransitionPage(key: state.pageKey, child: const ShelvesPage()),
                routes: [
                  GoRoute(
                    name: 'SHELF_CONTENTS',
                    path: ':shelfId',
                    routes: [
                      GoRoute(
                        name: 'SHELF_ADD_BOOKS',
                        path: 'add-books',
                        pageBuilder: (context, state) => NoTransitionPage(
                          key: state.pageKey,
                          child: ShelfContentsPage(shelfId: state.pathParameters['shelfId'], selectBooks: true),
                        ),
                      ),
                    ],
                    pageBuilder: (context, state) {
                      final shelfId = state.pathParameters['shelfId'];

                      return NoTransitionPage(
                        key: state.pageKey,
                        child: ShelfContentsPage(shelfId: shelfId),
                      );
                    },
                  ),
                ],
              ),
              GoRoute(
                name: 'BOOKMARKS',
                path: 'bookmarks',
                pageBuilder: (context, state) => NoTransitionPage(key: state.pageKey, child: const BookmarksPage()),
              ),
              GoRoute(
                name: 'ANNOTATIONS',
                path: 'annotations',
                pageBuilder: (context, state) => NoTransitionPage(key: state.pageKey, child: const AnnotationsPage()),
              ),
              GoRoute(
                name: 'NOTES',
                path: 'notes',
                pageBuilder: (context, state) => NoTransitionPage(key: state.pageKey, child: const NotesPage()),
              ),
              GoRoute(
                name: 'READING_TIMER',
                path: 'timer',
                pageBuilder: (context, state) => NoTransitionPage(key: state.pageKey, child: const ReadingTimerPage()),
              ),
              GoRoute(
                name: 'SEARCH_OPTIONS',
                path: 'search/options',
                pageBuilder: (context, state) => NoTransitionPage(key: state.pageKey, child: const SearchOptionsPage()),
              ),
              GoRoute(
                name: 'BOOK_DETAILS',
                path: 'details/:bookId',
                pageBuilder: (context, state) {
                  var bookId = state.pathParameters['bookId'];

                  return bookNavigationPage(
                    context,
                    key: state.pageKey,
                    child: BookDetailsPage(key: ValueKey(bookId), id: bookId),
                  );
                },
              ),
              GoRoute(
                name: 'BOOK_READER',
                path: 'read/:bookId',
                parentNavigatorKey: rootNavigatorKey,
                pageBuilder: (context, state) {
                  final bookId = state.pathParameters['bookId']!;

                  return NoTransitionPage(
                    key: state.pageKey,
                    child: ReaderPage(
                      key: ValueKey(state.uri.toString()),
                      bookId: bookId,
                      location: state.uri.queryParameters['location'],
                    ),
                  );
                },
              ),
              bookEditRoute(canStay: (destination) => redirectForPath(destination) == null),
            ],
          ),
          // Goals
          GoRoute(
            name: 'GOALS',
            path: '/goals',
            pageBuilder: (context, state) => NoTransitionPage(key: state.pageKey, child: const GoalsPage()),
            routes: [
              GoRoute(
                name: 'GOAL_HISTORY',
                path: 'history',
                pageBuilder: (context, state) => NoTransitionPage(
                  key: state.pageKey,
                  child: GoalsPage.history(goalId: state.uri.queryParameters['goal']),
                ),
              ),
            ],
          ),
          // Statistics
          GoRoute(
            name: 'STATISTICS',
            path: '/statistics',
            pageBuilder: (context, state) => NoTransitionPage(key: state.pageKey, child: const StatisticsPage()),
          ),
          GoRoute(
            name: 'ACQUISITION',
            path: '/acquisition',
            pageBuilder: (context, state) => NoTransitionPage(key: state.pageKey, child: const AcquisitionPage()),
          ),
          GoRoute(
            path: adminUsersPath,
            pageBuilder: (context, state) => NoTransitionPage(key: state.pageKey, child: const AdminUsersPage()),
          ),
          GoRoute(
            path: adminStoragePath,
            pageBuilder: (context, state) => NoTransitionPage(key: state.pageKey, child: const AdminStoragePage()),
          ),
          // Profile
          GoRoute(
            name: 'PROFILE',
            path: '/profile',
            pageBuilder: (context, state) => NoTransitionPage(key: state.pageKey, child: const ProfilePage()),
            routes: [
              for (final section in ProfileSection.values)
                GoRoute(
                  path: section.path,
                  pageBuilder: (context, state) => NoTransitionPage(
                    key: state.pageKey,
                    child: ProfilePage(section: section),
                  ),
                  routes: [
                    if (section == ProfileSection.account)
                      for (final page in SecurityPage.values)
                        GoRoute(
                          path: page.path,
                          pageBuilder: (context, state) => NoTransitionPage(
                            key: state.pageKey,
                            child: AccountSecurityPage(page: page, uri: state.uri),
                          ),
                        ),
                    if (section == ProfileSection.reading)
                      GoRoute(
                        path: 'dictionaries',
                        pageBuilder: (context, state) => NoTransitionPage(
                          key: state.pageKey,
                          child: const DictionariesPage(),
                        ),
                      ),
                  ],
                ),
              GoRoute(
                path: 'licenses',
                pageBuilder: (context, state) => NoTransitionPage(
                  key: state.pageKey,
                  child: LicensesPage(initialLicenses: state.extra as LicensePackages?),
                ),
              ),
              GoRoute(
                path: 'support',
                pageBuilder: (context, state) => NoTransitionPage(
                  key: state.pageKey,
                  child: authProvider.needsServerRecovery
                      ? Scaffold(
                          appBar: AppBar(title: const Text('Support')),
                          body: const Center(child: Text('Reconnect your server to send a support request.')),
                        )
                      : SupportPage(client: SupportApiClient(config: syncSettingsProvider.activeApiConfig)),
                ),
              ),
            ],
          ),
          // Developer Options (debug only)
          if (kDebugMode)
            GoRoute(
              name: 'DEVELOPER_OPTIONS',
              path: '/developer-options',
              pageBuilder: (context, state) =>
                  NoTransitionPage(key: state.pageKey, child: const DeveloperOptionsPage()),
            ),
        ],
      ),
    ]),
    redirect: (BuildContext context, GoRouterState state) {
      return redirectForPath(state.uri.toString());
    },
  );

  List<RouteBase> _withUpdateNotice(List<RouteBase> routes) => [
    ShellRoute(
      navigatorKey: _updateNavigatorKey,
      pageBuilder: (context, state, child) => NoTransitionPage(
        key: state.pageKey,
        child: NavigatorPopHandler<Object?>(
          onPopWithResult: (_) => _updateNavigatorKey.currentState?.maybePop(),
          child: UpdateNotice(controller: updateController, router: router, child: child),
        ),
      ),
      routes: routes,
    ),
  ];

  bool get _acquisitionAvailable =>
      preferencesProvider.acquisitionEnabled &&
      acquisitionAvailabilityProvider.isAvailableFor(syncSettingsProvider.activeApiConfig.serverBaseUri);

  bool _requiresServer(String path) => const {
    '/acquisition',
    '/verify-email',
    '/verification',
    '/auth/callback',
    '/login/two-factor',
    '/forgot-password',
  }.contains(path);

  String? redirectForPath(String destination) {
    var uri = Uri.parse(destination);

    if (!authProvider.needsServerRecovery && (uri.path == '/verify-email' || uri.path == '/verification')) {
      return null;
    }

    if (authProvider.pendingVerification != null) {
      return '/verification';
    }

    if (authProvider.isBootstrapping) {
      return uri.path == '/startup' ? null : Uri(path: '/startup', queryParameters: {'from': destination}).toString();
    }

    if (uri.path == '/startup') {
      final from = Uri.tryParse(uri.queryParameters['from'] ?? '/');

      if (from == null ||
          from.hasScheme ||
          from.hasAuthority ||
          !from.path.startsWith('/') ||
          from.path == '/startup') {
        uri = Uri(path: '/');
      } else {
        uri = from;
      }
    }

    final location = uri.path;
    if (authProvider.needsServerRecovery && _requiresServer(location)) {
      return authProvider.isOfflineMode ? '/library/books' : '/';
    }

    final restoredDestination = uri.toString() == destination ? null : uri.toString();
    if (location == '/login/two-factor') {
      if (authProvider.isSignedIn) return '/library/books';
      return authProvider.needsFactor ? restoredDestination : '/login';
    }

    final isAuthRoute =
        location == '/' ||
        location == '/login' ||
        location == '/register' ||
        location == '/forgot-password' ||
        location == '/reset-password' ||
        location == '/auth/callback';

    if (!authProvider.isSignedIn && !authProvider.isOfflineMode && !authProvider.hasOfflineAccount) {
      if (isAuthRoute) {
        return restoredDestination;
      }

      return '/';
    }

    if (!authProvider.hasOfflineAccount &&
        (location == '/' ||
            location == '/login' ||
            location == '/register' ||
            (location == '/reset-password' && (uri.queryParameters['token'] ?? '').isEmpty))) {
      return '/library/books';
    }

    if (isAdminPath(location) && !authProvider.canAdminister(syncSettingsProvider)) {
      return '/profile';
    }

    if (location == adminStoragePath && !syncSettingsProvider.isOfficialServer) {
      return '/profile';
    }

    if (location == '/acquisition' && !_acquisitionAvailable) {
      return '/profile';
    }

    return restoredDestination;
  }
}
