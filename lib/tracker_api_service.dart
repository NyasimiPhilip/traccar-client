import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class TrackerDevice {
  final int id;
  final String name;
  final String uniqueId;

  TrackerDevice({required this.id, required this.name, required this.uniqueId});

  factory TrackerDevice.fromJson(Map<String, dynamic> json) => TrackerDevice(
        id: json['id'] as int,
        name: json['name'] as String? ?? '',
        uniqueId: json['uniqueId'] as String? ?? '',
      );
}

class TrackerPosition {
  final int deviceId;
  final double latitude;
  final double longitude;

  TrackerPosition({required this.deviceId, required this.latitude, required this.longitude});

  factory TrackerPosition.fromJson(Map<String, dynamic> json) => TrackerPosition(
        deviceId: json['deviceId'] as int,
        latitude: (json['latitude'] as num).toDouble(),
        longitude: (json['longitude'] as num).toDouble(),
      );
}

class TrackerApiException implements Exception {
  final String message;
  final bool unauthorized;

  TrackerApiException(this.message, {this.unauthorized = false});

  @override
  String toString() => message;
}

class TrackerApiService {
  static const _storage = FlutterSecureStorage();
  static const _keyUrl = 'map_api_url';
  static const _keyEmail = 'map_api_email';
  static const _keyPassword = 'map_api_password';

  static Future<({String url, String email, String password})?> loadCredentials() async {
    final url = await _storage.read(key: _keyUrl);
    final email = await _storage.read(key: _keyEmail);
    final password = await _storage.read(key: _keyPassword);
    if (url == null || email == null || password == null) return null;
    return (url: url, email: email, password: password);
  }

  static Future<void> saveCredentials(String url, String email, String password) async {
    await _storage.write(key: _keyUrl, value: url);
    await _storage.write(key: _keyEmail, value: email);
    await _storage.write(key: _keyPassword, value: password);
  }

  static Future<void> clearCredentials() async {
    await _storage.delete(key: _keyUrl);
    await _storage.delete(key: _keyEmail);
    await _storage.delete(key: _keyPassword);
  }

  final String baseUrl;
  final String email;
  final String password;

  TrackerApiService({required this.baseUrl, required this.email, required this.password});

  String get _authHeader => 'Basic ${base64Encode(utf8.encode('$email:$password'))}';

  Future<dynamic> _get(String path) async {
    final client = HttpClient();
    try {
      final uri = Uri.parse('$baseUrl$path');
      final request = await client.getUrl(uri);
      request.headers.set(HttpHeaders.authorizationHeader, _authHeader);
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode == HttpStatus.unauthorized || response.statusCode == HttpStatus.forbidden) {
        throw TrackerApiException('Invalid email or password', unauthorized: true);
      }
      if (response.statusCode != HttpStatus.ok) {
        throw TrackerApiException('Server error (${response.statusCode})');
      }
      return jsonDecode(body);
    } on TrackerApiException {
      rethrow;
    } catch (error) {
      throw TrackerApiException('Failed to reach server: $error');
    } finally {
      client.close();
    }
  }

  Future<List<TrackerDevice>> fetchDevices() async {
    final data = await _get('/api/devices') as List<dynamic>;
    return data.map((e) => TrackerDevice.fromJson(e as Map<String, dynamic>)).toList();
  }

  Future<List<TrackerPosition>> fetchPositions() async {
    final data = await _get('/api/positions') as List<dynamic>;
    return data.map((e) => TrackerPosition.fromJson(e as Map<String, dynamic>)).toList();
  }

  /// Logs in with email/password to get a session cookie, the only way the
  /// server's websocket endpoint accepts authentication (it relies on
  /// HttpSession, not the Basic auth used by the plain REST calls above).
  Future<String> _createSessionCookie() async {
    final client = HttpClient();
    try {
      final request = await client.postUrl(Uri.parse('$baseUrl/api/session'));
      request.headers.contentType = ContentType.parse('application/x-www-form-urlencoded');
      request.write('email=${Uri.encodeQueryComponent(email)}&password=${Uri.encodeQueryComponent(password)}');
      final response = await request.close();
      await response.drain<void>();
      if (response.statusCode != HttpStatus.ok) {
        throw TrackerApiException('Invalid email or password', unauthorized: true);
      }
      for (final cookie in response.cookies) {
        if (cookie.name == 'JSESSIONID') {
          return '${cookie.name}=${cookie.value}';
        }
      }
      throw TrackerApiException('Server did not return a session');
    } on TrackerApiException {
      rethrow;
    } catch (error) {
      throw TrackerApiException('Failed to reach server: $error');
    } finally {
      client.close();
    }
  }

  /// Opens the live-updates websocket (devices/positions pushed by the
  /// server as they change, no polling needed).
  Future<WebSocket> connectSocket() async {
    final cookie = await _createSessionCookie();
    final httpUri = Uri.parse(baseUrl);
    final wsUri = httpUri.replace(
      scheme: httpUri.scheme == 'https' ? 'wss' : 'ws',
      path: '/api/socket',
    );
    try {
      return await WebSocket.connect(wsUri.toString(), headers: {HttpHeaders.cookieHeader: cookie});
    } catch (error) {
      throw TrackerApiException('Failed to connect: $error');
    }
  }
}
