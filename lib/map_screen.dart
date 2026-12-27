import 'dart:async';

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

class _MapScreenState extends State<MapScreen> {
  TrackerApiService? _service;
  bool _loading = true;
  String? _error;

  List<TrackerDevice> _devices = const [];
  List<TrackerPosition> _positions = const [];
  Timer? _refreshTimer;

  @override
  void initState() {
    super.initState();
    _restoreSession();
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    super.dispose();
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
    final ok = await _refresh(service);
    if (!mounted) return;
    setState(() => _loading = false);
    if (ok) {
      _refreshTimer?.cancel();
      _refreshTimer = Timer.periodic(const Duration(seconds: 15), (_) => _refresh(service));
    }
  }

  Future<bool> _refresh(TrackerApiService service) async {
    try {
      final devices = await service.fetchDevices();
      final positions = await service.fetchPositions();
      if (!mounted) return false;
      setState(() {
        _devices = devices;
        _positions = positions;
        _error = null;
      });
      return true;
    } on TrackerApiException catch (error) {
      if (!mounted) return false;
      if (error.unauthorized) {
        _refreshTimer?.cancel();
        await TrackerApiService.clearCredentials();
        if (!mounted) return false;
        setState(() {
          _service = null;
          _error = error.message;
        });
      } else {
        setState(() => _error = error.message);
      }
      return false;
    }
  }

  Future<void> _logout() async {
    _refreshTimer?.cancel();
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
