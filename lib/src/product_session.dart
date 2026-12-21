// Product activity only. Screen and action keys must come from application
// constants, never from navigation parameters, input or rendered widgets.
enum ProductEvent {
  opened('app.opened'),
  backgrounded('app.backgrounded'),
  screen('screen.viewed'),
  click('element.clicked');

  const ProductEvent(this.name);
  final String name;
}

class ProductSession {
  static final _slug = RegExp(r'^[a-z][a-z0-9_.-]{0,63}$');
  static final _digits = RegExp(r'[0-9]{6}');
  int? _lastActivity;
  String? _lastScreen;
  bool _foreground = false;

  Future<void> record(
    ProductEvent event,
    String? key,
    int now,
    Future<void> Function(String, Map<String, Object?>?) emit,
  ) async {
    if (event == ProductEvent.backgrounded) {
      if (!_foreground) return;
      _foreground = false;
      _lastScreen = null;
      return emit(event.name, null);
    }
    final last = _lastActivity;
    final expired = last == null || now < last || now - last >= 1800000;
    Map<String, Object?>? properties;
    if (event == ProductEvent.opened) {
      if (_foreground && !expired) return;
      _lastScreen = null;
    } else {
      if (key == null || !_slug.hasMatch(key) || _digits.hasMatch(key)) return;
      if (event == ProductEvent.screen) {
        if (!expired && key == _lastScreen) return;
        _lastScreen = key;
        properties = {'screen_key': key};
      } else {
        if (expired) _lastScreen = null;
        properties = {'element_key': key};
      }
    }
    _foreground = true;
    _lastActivity = now;
    if (expired) await emit('session.started', null);
    await emit(event.name, properties);
  }
}
