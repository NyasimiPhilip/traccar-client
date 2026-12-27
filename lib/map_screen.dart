import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';

import 'l10n/app_localizations.dart';
import 'preferences.dart';
import 'tracker_api_service.dart';

const _defaultApiUrl = 'https://maxguardmobility.online';

class MapScreen extends StatefulWidget {
  const MapScreen({super.key});

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> with WidgetsBindingObserver {
  TrackerApiService? _service;
  bool _loading = true;
  String? _error;

  List<TrackerDevice> _devices = const [];
  List<TrackerPosition> _positions = const [];

  WebSocket? _socket;
  StreamSubscription? _socketSubscription;
  Timer? _reconnectTimer;
  bool _reconnectPending = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _restoreSession();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _reconnectTimer?.cancel();
    _closeSocket();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final service = _service;
    if (service == null) return;
    if (state == AppLifecycleState.resumed) {
      if (_socket == null) _connectSocket(service);
    } else if (state == AppLifecycleState.paused) {
      // Don't hold the socket open (or keep retrying) while backgrounded.
      _reconnectTimer?.cancel();
      _reconnectPending = false;
      _closeSocket();
    }
  }

  Future<void> _restoreSession() async {
    final creds = await TrackerApiService.loadCredentials();
    if (creds == null) {
      setState(() => _loading = false);
      return;
    }
    final service = TrackerApiService(baseUrl: creds.url, email: creds.email, password: creds.password);
    await _startSession(service);
  }

  Future<void> _startSession(TrackerApiService service) async {
    setState(() {
      _service = service;
      _loading = true;
      _error = null;
    });
    try {
      final devices = await service.fetchDevices();
      if (!mounted) return;
      setState(() => _devices = devices);
      await _connectSocket(service);
    } on TrackerApiException catch (error) {
      await _handleAuthFailure(error);
    }
    if (mounted) setState(() => _loading = false);
  }

  void _closeSocket() {
    _socketSubscription?.cancel();
    _socketSubscription = null;
    _socket?.close();
    _socket = null;
  }

  Future<void> _connectSocket(TrackerApiService service) async {
    _closeSocket();
    try {
      final socket = await service.connectSocket();
      if (!mounted || _service != service) {
        unawaited(socket.close());
        return;
      }
      _socket = socket;
      setState(() => _error = null);
      _socketSubscription = socket.listen(
        _handleSocketMessage,
        onDone: () => _scheduleReconnect(service),
        onError: (_) => _scheduleReconnect(service),
        cancelOnError: true,
      );
    } on TrackerApiException catch (error) {
      if (error.unauthorized) {
        await _handleAuthFailure(error);
      } else {
        if (mounted) setState(() => _error = error.message);
        _scheduleReconnect(service);
      }
    }
  }

  void _scheduleReconnect(TrackerApiService service) {
    _socket = null;
    if (_reconnectPending || !mounted || _service != service) return;
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
    _reconnectPending = true;
    setState(() => _error ??= 'Reconnecting...');
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 5), () {
      _reconnectPending = false;
      if (mounted && _service == service) _connectSocket(service);
    });
  }

  void _handleSocketMessage(dynamic message) {
    if (message is! String) return;
    final data = jsonDecode(message) as Map<String, dynamic>;
    setState(() {
      final deviceUpdates = data['devices'];
      if (deviceUpdates is List) {
        final byId = {for (final d in _devices) d.id: d};
        for (final json in deviceUpdates) {
          final device = TrackerDevice.fromJson(json as Map<String, dynamic>);
          byId[device.id] = device;
        }
        _devices = byId.values.toList();
      }
      final positionUpdates = data['positions'];
      if (positionUpdates is List) {
        final byDeviceId = {for (final p in _positions) p.deviceId: p};
        for (final json in positionUpdates) {
          final position = TrackerPosition.fromJson(json as Map<String, dynamic>);
          byDeviceId[position.deviceId] = position;
        }
        _positions = byDeviceId.values.toList();
      }
    });
  }

  Future<void> _handleAuthFailure(TrackerApiException error) async {
    _reconnectTimer?.cancel();
    _reconnectPending = false;
    _closeSocket();
    await TrackerApiService.clearCredentials();
    if (!mounted) return;
    setState(() {
      _service = null;
      _error = error.message;
    });
  }

  Future<void> _logout() async {
    _reconnectTimer?.cancel();
    _reconnectPending = false;
    _closeSocket();
    await TrackerApiService.clearCredentials();
    if (!mounted) return;
    setState(() {
      _service = null;
      _devices = const [];
      _positions = const [];
    });
  }

  @override
  Widget build(BuildContext context) {
    final service = _service;
    return Scaffold(
      appBar: AppBar(
        title: Text(AppLocalizations.of(context)!.mapTitle),
        actions: [
          if (service != null)
            IconButton(
              icon: const Icon(Icons.logout),
              onPressed: _logout,
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : service == null
              ? _LoginForm(
                  error: _error,
                  onSubmit: (url, email, password) async {
                    final candidate = TrackerApiService(baseUrl: url, email: email, password: password);
                    setState(() => _loading = true);
                    try {
                      await candidate.fetchDevices();
                      await TrackerApiService.saveCredentials(url, email, password);
                      await _startSession(candidate);
                    } on TrackerApiException catch (error) {
                      if (!mounted) return;
                      setState(() {
                        _loading = false;
                        _error = error.message;
                      });
                    }
                  },
                )
              : _DeviceMap(devices: _devices, positions: _positions, error: _error),
    );
  }
}

class _LoginForm extends StatefulWidget {
  final String? error;
  final Future<void> Function(String url, String email, String password) onSubmit;

  const _LoginForm({required this.error, required this.onSubmit});

  @override
  State<_LoginForm> createState() => _LoginFormState();
}

class _LoginFormState extends State<_LoginForm> {
  late final _urlController = TextEditingController(text: _defaultApiUrl);
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();

  @override
  void dispose() {
    _urlController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.error != null) ...[
            Text(widget.error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            const SizedBox(height: 8),
          ],
          TextField(
            controller: _urlController,
            decoration: InputDecoration(labelText: l10n.mapServerUrlLabel),
            keyboardType: TextInputType.url,
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _emailController,
            decoration: InputDecoration(labelText: l10n.emailLabel),
            keyboardType: TextInputType.emailAddress,
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _passwordController,
            decoration: InputDecoration(labelText: l10n.passwordLabel),
            obscureText: true,
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () {
              final url = _urlController.text.trim();
              final email = _emailController.text.trim();
              final password = _passwordController.text;
              if (url.isNotEmpty && email.isNotEmpty && password.isNotEmpty) {
                widget.onSubmit(url, email, password);
              }
            },
            child: Text(l10n.loginButton),
          ),
        ],
      ),
    );
  }
}

class _DeviceMap extends StatelessWidget {
  final List<TrackerDevice> devices;
  final List<TrackerPosition> positions;
  final String? error;

  const _DeviceMap({required this.devices, required this.positions, required this.error});

  @override
  Widget build(BuildContext context) {
    final selfId = Preferences.instance.getString(Preferences.id);
    final devicesById = {for (final device in devices) device.id: device};

    LatLng? selfLocation;
    final markers = <Marker>[];
    for (final position in positions) {
      final device = devicesById[position.deviceId];
      final isSelf = device != null && device.uniqueId == selfId;
      final point = LatLng(position.latitude, position.longitude);
      if (isSelf) selfLocation = point;
      markers.add(
        Marker(
          point: point,
          width: 40,
          height: 40,
          child: Tooltip(
            message: device?.name ?? position.deviceId.toString(),
            child: Icon(
              isSelf ? Icons.my_location : Icons.location_on,
              color: isSelf ? Colors.blue : Colors.red,
              size: isSelf ? 32 : 36,
            ),
          ),
        ),
      );
    }

    final center = selfLocation ?? (markers.isNotEmpty ? markers.first.point : const LatLng(0, 0));

    return Stack(
      children: [
        FlutterMap(
          options: MapOptions(initialCenter: center, initialZoom: markers.isEmpty ? 2 : 14),
          children: [
            TileLayer(
              urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
              userAgentPackageName: 'com.maxguardmobility.client',
            ),
            MarkerLayer(markers: markers),
            ExpandableAttributionLayer(
              expandedBuilder: (context) => const Text('OpenStreetMap contributors'),
            ),
          ],
        ),
        if (error != null)
          Positioned(
            left: 8,
            right: 8,
            bottom: 8,
            child: Card(
              color: Theme.of(context).colorScheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.onErrorContainer)),
              ),
            ),
          ),
      ],
    );
  }
}
