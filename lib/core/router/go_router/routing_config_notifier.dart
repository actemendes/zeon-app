import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:zeon/core/device/android_watch_provider.dart';
import 'package:zeon/core/preferences/general_preferences.dart';
import 'package:zeon/core/router/adaptive_layout/animated_branch_container.dart';
import 'package:zeon/core/router/adaptive_layout/my_adaptive_layout.dart';
import 'package:zeon/core/router/go_router/helper/active_breakpoint_notifier.dart';
import 'package:zeon/core/router/go_router/helper/custom_transition.dart';
import 'package:zeon/core/router/go_router/refresh_listenable.dart';
import 'package:zeon/features/about/widget/about_page.dart';
import 'package:zeon/features/home/widget/home_page.dart';
import 'package:zeon/features/intro/widget/intro_page.dart';
import 'package:zeon/features/log/overview/logs_page.dart';
import 'package:zeon/features/per_app_proxy/overview/per_app_proxy_page.dart';
import 'package:zeon/features/profile/details/profile_details_page.dart';
import 'package:zeon/features/profile/notifier/active_profile_notifier.dart';
import 'package:zeon/features/profile/overview/profile_link_account_page.dart';
import 'package:zeon/features/profile/overview/profile_menu_page.dart';
import 'package:zeon/features/profile/overview/profiles_page.dart';
import 'package:zeon/features/profile/personal/personal_servers_page.dart';
import 'package:zeon/features/proxy/overview/proxies_overview_page.dart';
import 'package:zeon/features/route_rules/overview/rules_page.dart';
import 'package:zeon/features/settings/overview/sections/dns_options_page.dart';
import 'package:zeon/features/settings/overview/sections/general_page.dart';
import 'package:zeon/features/settings/overview/sections/inbound_options_page.dart';
import 'package:zeon/features/settings/overview/sections/route_options_page.dart';
import 'package:zeon/features/settings/overview/sections/tls_tricks_page.dart';
import 'package:zeon/features/settings/overview/sections/warp_options_page.dart';
import 'package:zeon/features/settings/overview/settings_page.dart';
import 'package:zeon/features/site_routing/overview/site_routing_page.dart';
import 'package:zeon/features/watch/watch_proxy_page.dart';
import 'package:zeon/utils/utils.dart';

part 'routing_config_notifier.g.dart';

// Each branch navigator, including its pushed pages, shares a focus scope.
final branchesScope = <String, FocusScopeNode>{
  'home': FocusScopeNode(),
  'profiles': FocusScopeNode(),
  'settings': FocusScopeNode(),
  'logs': FocusScopeNode(),
  'about': FocusScopeNode(),
  'profileMenu': FocusScopeNode(),
};

// when the routing config is not yet initialized, this config is used
final loadingConfig = RoutingConfig(
  routes: <RouteBase>[GoRoute(path: '/home', builder: (context, state) => const Material())],
);

String getNameOfBranch(bool isMobileBreakpoint, bool showProfilesAction, int index) => isMobileBreakpoint
    ? ['home', 'settings', 'profileMenu'][index]
    : ['home', if (showProfilesAction) 'profiles', 'settings', 'logs', 'about', 'profileMenu'][index];

int getIndexOfBranch(bool isMobileBreakpoint, bool showProfilesAction, String name) => isMobileBreakpoint
    ? ['home', 'settings', 'profileMenu'].indexOf(name)
    : ['home', if (showProfilesAction) 'profiles', 'settings', 'logs', 'about', 'profileMenu'].indexOf(name);

@Riverpod(keepAlive: true)
class RoutingConfigNotifier extends _$RoutingConfigNotifier {
  @override
  RoutingConfig build() {
    if (ref.watch(androidWatchProvider).valueOrNull == true) {
      return RoutingConfig(
        routes: [
          GoRoute(name: "home", path: "/home", builder: (_, _) => const WatchProxyPage()),
          GoRoute(path: "/intro", redirect: (_, _) => "/home"),
        ],
      );
    }
    final isMobileBreakpoint = ref.watch(isMobileBreakpointProvider);
    final bool showProfilesAction;
    if (isMobileBreakpoint == true) {
      showProfilesAction = false;
    } else {
      showProfilesAction = ref.watch(hasAnyProfileProvider).value ?? false;
    }
    if (isMobileBreakpoint == null) return loadingConfig;
    return RoutingConfig(
      redirect: (context, state) {
        final introCompleted = ref.read(Preferences.introCompleted);
        final isIntro = state.matchedLocation == '/intro';
        // fix path-parameters for deep link
        String? url;
        if (LinkParser.protocols.contains(state.uri.scheme)) {
          url = state.uri.toString();
        } else if (newUrlFromAppLink.isNotEmpty) {
          url = newUrlFromAppLink;
          newUrlFromAppLink = '';
        } else if (state.uri.queryParameters['url'] != null) {
          url = state.uri.queryParameters['url'];
        }
        if (!introCompleted) {
          return url != null ? '/intro?url=$url' : '/intro';
        } else if (isIntro) {
          return '/home';
        } else if (url != null) {
          return '/home';
        }
        return null;
      },
      routes: <RouteBase>[
        StatefulShellRoute(
          navigatorContainerBuilder: (_, navigationShell, children) => AnimatedBranchContainer(
            currentIndex: navigationShell.currentIndex,
            // Navigator pages are siblings: the rail must also reach pushed pages.
            children: [
              for (var index = 0; index < children.length; index++)
                FocusScope(
                  node: branchesScope[getNameOfBranch(isMobileBreakpoint, showProfilesAction, index)],
                  child: children[index],
                ),
            ],
          ),
          builder: (_, _, navigationShell) => MyAdaptiveLayout(
            navigationShell: navigationShell,
            isMobileBreakpoint: isMobileBreakpoint,
            showProfilesAction: showProfilesAction,
          ),
          branches: <StatefulShellBranch>[
            StatefulShellBranch(
              routes: <GoRoute>[
                GoRoute(
                  name: 'home',
                  path: '/home',
                  builder: (_, _) => const HomePage(),
                  routes: <GoRoute>[
                    GoRoute(
                      name: 'proxies',
                      path: '/proxies',
                      pageBuilder: (context, state) => customTransition(
                        TransitionType.fade,
                        state.pageKey,
                        const ProxiesOverviewPage(),
                        reduceMotion: MediaQuery.disableAnimationsOf(context),
                      ),
                    ),
                    if (isMobileBreakpoint)
                      GoRoute(
                        name: 'profileDetails',
                        path: '/profile-details/:id',
                        pageBuilder: (context, state) => customTransition(
                          TransitionType.fade,
                          state.pageKey,
                          ProfileDetailsPage(id: state.pathParameters['id']!),
                          reduceMotion: MediaQuery.disableAnimationsOf(context),
                        ),
                      ),
                  ],
                ),
              ],
            ),
            if (showProfilesAction)
              StatefulShellBranch(
                routes: <GoRoute>[
                  GoRoute(
                    name: 'profiles',
                    path: '/profiles',
                    builder: (_, _) => const ProfilesPage(),
                    routes: <GoRoute>[
                      GoRoute(
                        name: 'profileDetails',
                        path: '/profiles/:id',
                        pageBuilder: (context, state) => customTransition(
                          TransitionType.fade,
                          state.pageKey,
                          ProfileDetailsPage(id: state.pathParameters['id']!),
                          reduceMotion: MediaQuery.disableAnimationsOf(context),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            StatefulShellBranch(
              routes: <GoRoute>[
                GoRoute(
                  name: 'settings',
                  path: '/settings',
                  builder: (context, _) => PopScope(
                    canPop: false,
                    onPopInvokedWithResult: (_, _) => context.goNamed('home'),
                    child: SettingsPage(),
                  ),
                  routes: <GoRoute>[
                    GoRoute(
                      name: 'general',
                      path: '/general',
                      pageBuilder: (context, state) => customTransition(
                        TransitionType.slide,
                        state.pageKey,
                        const GeneralPage(),
                        reduceMotion: MediaQuery.disableAnimationsOf(context),
                      ),
                    ),
                    GoRoute(
                      name: 'routeOptions',
                      path: '/route-options',
                      pageBuilder: (context, state) => customTransition(
                        TransitionType.slide,
                        state.pageKey,
                        const RouteOptionsPage(),
                        reduceMotion: MediaQuery.disableAnimationsOf(context),
                      ),
                      routes: <GoRoute>[
                        GoRoute(
                          name: 'perAppProxy',
                          path: '/per-app-proxy',
                          pageBuilder: (context, state) => customTransition(
                            TransitionType.slide,
                            state.pageKey,
                            const PerAppProxyPage(),
                            reduceMotion: MediaQuery.disableAnimationsOf(context),
                          ),
                        ),
                        GoRoute(
                          name: 'siteRouting',
                          path: '/site-routing',
                          pageBuilder: (context, state) => customTransition(
                            TransitionType.slide,
                            state.pageKey,
                            const SiteRoutingPage(),
                            reduceMotion: MediaQuery.disableAnimationsOf(context),
                          ),
                        ),
                        GoRoute(
                          name: 'routeRules',
                          path: '/route-rules',
                          pageBuilder: (context, state) => customTransition(
                            TransitionType.slide,
                            state.pageKey,
                            const RulesPage(),
                            reduceMotion: MediaQuery.disableAnimationsOf(context),
                          ),
                        ),
                      ],
                    ),
                    GoRoute(
                      name: 'dnsOptions',
                      path: '/dns-options',
                      pageBuilder: (context, state) => customTransition(
                        TransitionType.slide,
                        state.pageKey,
                        const DnsOptionsPage(),
                        reduceMotion: MediaQuery.disableAnimationsOf(context),
                      ),
                    ),
                    GoRoute(
                      name: 'inboundOptions',
                      path: '/inbound-options',
                      pageBuilder: (context, state) => customTransition(
                        TransitionType.slide,
                        state.pageKey,
                        const InboundOptionsPage(),
                        reduceMotion: MediaQuery.disableAnimationsOf(context),
                      ),
                    ),
                    GoRoute(
                      name: 'tlsTricks',
                      path: '/tls-tricks',
                      pageBuilder: (context, state) => customTransition(
                        TransitionType.slide,
                        state.pageKey,
                        const TlsTricksPage(),
                        reduceMotion: MediaQuery.disableAnimationsOf(context),
                      ),
                    ),
                    GoRoute(
                      name: 'warpOptions',
                      path: '/warp-options',
                      pageBuilder: (context, state) => customTransition(
                        TransitionType.slide,
                        state.pageKey,
                        const WarpOptionsPage(),
                        reduceMotion: MediaQuery.disableAnimationsOf(context),
                      ),
                    ),
                    if (isMobileBreakpoint) ...[
                      GoRoute(
                        name: 'logs',
                        path: '/logs',
                        pageBuilder: (context, state) => customTransition(
                          TransitionType.slide,
                          state.pageKey,
                          const LogsPage(),
                          reduceMotion: MediaQuery.disableAnimationsOf(context),
                        ),
                      ),
                      GoRoute(
                        name: 'about',
                        path: '/about',
                        pageBuilder: (context, state) => customTransition(
                          TransitionType.slide,
                          state.pageKey,
                          const AboutPage(),
                          reduceMotion: MediaQuery.disableAnimationsOf(context),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
            if (!isMobileBreakpoint) ...[
              StatefulShellBranch(
                routes: <GoRoute>[GoRoute(name: 'logs', path: '/logs', builder: (_, _) => const LogsPage())],
              ),
              StatefulShellBranch(
                routes: <GoRoute>[GoRoute(name: 'about', path: '/about', builder: (_, _) => const AboutPage())],
              ),
            ],
            StatefulShellBranch(
              routes: <GoRoute>[
                GoRoute(
                  name: 'profileMenu',
                  path: '/profile-menu',
                  builder: (_, _) => const ProfileMenuPage(),
                  routes: <GoRoute>[
                    GoRoute(
                      name: 'personalServers',
                      path: '/personal-servers',
                      pageBuilder: (context, state) => customTransition(
                        TransitionType.slide,
                        state.pageKey,
                        const PersonalServersPage(),
                        reduceMotion: MediaQuery.disableAnimationsOf(context),
                      ),
                    ),
                    GoRoute(
                      name: 'profileLinkAccount',
                      path: '/link-account',
                      pageBuilder: (context, state) => customTransition(
                        TransitionType.slide,
                        state.pageKey,
                        const ProfileLinkAccountPage(),
                        reduceMotion: MediaQuery.disableAnimationsOf(context),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
        GoRoute(name: 'intro', path: '/intro', builder: (_, _) => const IntroPage()),
      ],
    );
  }
}
