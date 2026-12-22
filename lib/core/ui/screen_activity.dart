import 'package:flutter/material.dart';

/// Shared observer for screens that refresh only while their route is visible.
final screenRouteObserver = RouteObserver<ModalRoute<dynamic>>();

mixin ScreenActivity<T extends StatefulWidget>
    on State<T>, WidgetsBindingObserver
    implements RouteAware {
  ModalRoute<dynamic>? _observedRoute;
  bool _routeVisible = false;
  bool _foreground = false;
  bool? _lastActivity;

  bool get screenIsActive => _routeVisible && _foreground;

  void onScreenActivityChanged(bool active);

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (_observedRoute != route) {
      screenRouteObserver.unsubscribe(this);
      _observedRoute = route;
      _routeVisible = route?.isCurrent ?? true;
      if (route != null) screenRouteObserver.subscribe(this, route);
    }
    _routeVisible = route?.isCurrent ?? true;
    _reportActivity();
  }

  void _reportActivity() {
    final active = screenIsActive;
    if (_lastActivity == active || !mounted) return;
    _lastActivity = active;
    onScreenActivityChanged(active);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _reportActivity();
  }

  @override
  void didPush() {
    _routeVisible = _observedRoute?.isCurrent ?? true;
    _reportActivity();
  }

  @override
  void didPopNext() {
    _routeVisible = true;
    _reportActivity();
  }

  @override
  void didPushNext() {
    _routeVisible = false;
    _reportActivity();
  }

  @override
  void didPop() {
    _routeVisible = false;
    _reportActivity();
  }

  @override
  void dispose() {
    screenRouteObserver.unsubscribe(this);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
