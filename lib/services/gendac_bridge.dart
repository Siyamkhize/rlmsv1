import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Person payload shared by SyncRequest and ClockInRequest.
class GendacPerson {
  final String idNumber;
  final String name;
  final String surname;
  final String personType; // "Learner" | "Facilitator"

  const GendacPerson({
    required this.idNumber,
    required this.name,
    required this.surname,
    this.personType = 'Learner',
  });

  Map<String, dynamic> toJson() => {
        'idNumber': idNumber,
        'name': name,
        'surname': surname,
        'personType': personType,
      };
}

/// Request types understood by the Gendac scanning app.
class GendacRequestType {
  static const clockIn = 'ClockIn';
  static const clockOut = 'ClockOut';
  static const randomClock = 'RandomClock';
  static const equipmentAcknowledgement = 'EquipmentAcknowledgement';
}

class GendacSyncResult {
  final bool success;
  final String? reason;

  const GendacSyncResult({required this.success, this.reason});

  factory GendacSyncResult.fromJson(Map<String, dynamic> json) =>
      GendacSyncResult(
        success: json['success'] == true,
        reason: json['reason']?.toString(),
      );
}

class GendacClockInResult {
  final String requestType;
  final String idNumber;
  final bool success;
  final String? reason;
  final String? screen;

  const GendacClockInResult({
    required this.requestType,
    required this.idNumber,
    required this.success,
    this.reason,
    this.screen,
  });

  factory GendacClockInResult.fromJson(Map<String, dynamic> json) =>
      GendacClockInResult(
        requestType: json['requestType']?.toString() ?? '',
        idNumber: json['idNumber']?.toString() ?? '',
        success: json['success'] == true,
        reason: json['reason']?.toString(),
        screen: json['screen']?.toString(),
      );
}

/// Talks to the Gendac biometric app (za.co.mtl.rlms) through the
/// com.example.rlmss/gendac platform channel.
///
/// All payloads follow the integration spec: camelCase JSON, enums as text,
/// the whole request serialised into the "payload" intent extra.
class GendacBridge {
  static const MethodChannel _channel =
      MethodChannel('com.example.rlmss/gendac');

  /// How long we wait for the scanning app to finish a face scan.
  static const Duration clockInTimeout = Duration(minutes: 5);

  /// How long we wait for the biometric sync to complete.
  static const Duration syncTimeout = Duration(minutes: 4);

  static Future<bool> isGendacInstalled() async {
    try {
      return await _channel.invokeMethod<bool>('isGendacInstalled') ?? false;
    } on PlatformException {
      return false;
    }
  }

  /// Sends a SyncRequest. [sessionId] should be the RLMSS auth_token.
  ///
  /// Returns when the Gendac app broadcasts its SyncResult, or throws a
  /// [TimeoutException].
  static Future<GendacSyncResult> sendSync({
    required String sessionId,
    required List<GendacPerson> people,
  }) async {
    final payload = jsonEncode({
      'sessionId': sessionId,
      'people': people.map((p) => p.toJson()).toList(),
    });
    try {
      final raw = await _channel
          .invokeMethod<String>('sendSync', payload)
          .timeout(syncTimeout);
      return GendacSyncResult.fromJson(
          (jsonDecode(raw as String) as Map).cast<String, dynamic>());
    } on PlatformException catch (e) {
      if (e.code == 'NOT_INSTALLED') {
        throw const GendacNotInstalledException();
      }
      rethrow;
    }
  }

  /// Sends a ClockInRequest and waits for the Gendac app to return the result
  /// (which arrives as a CLOCK_IN_RESULT activity intent).
  static Future<GendacClockInResult> sendClockIn({
    String? sessionId,
    required String requestType,
    required GendacPerson person,
    String? screen,
  }) async {
    final payload = jsonEncode({
      if (sessionId != null && sessionId.isNotEmpty) 'sessionId': sessionId,
      'requestType': requestType,
      'person': person.toJson(),
      if (screen != null && screen.isNotEmpty) 'screen': screen,
    });
    try {
      final raw = await _channel
          .invokeMethod<String>('sendClockIn', payload)
          .timeout(clockInTimeout);
      return GendacClockInResult.fromJson(
          (jsonDecode(raw as String) as Map).cast<String, dynamic>());
    } on PlatformException catch (e) {
      if (e.code == 'NOT_INSTALLED') {
        throw const GendacNotInstalledException();
      }
      rethrow;
    }
  }

  /// If the app process was killed while a scan was in flight, the result is
  /// retrievable on the next launch.
  static Future<GendacClockInResult?> consumePendingClockInResult() async {
    try {
      final raw =
          await _channel.invokeMethod<String>('consumePendingClockInResult');
      if (raw == null || raw.isEmpty) return null;
      return GendacClockInResult.fromJson(
          (jsonDecode(raw) as Map).cast<String, dynamic>());
    } on PlatformException {
      return null;
    }
  }

  /// Reads the stored RLMSS auth token to use as sessionId.
  static Future<String?> currentSessionId() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString('auth_token');
  }

  /// Reads the class ID saved at login.
  static Future<String?> currentClassId() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString('class_id');
  }

  /// Reads the facilitator ID saved at login.
  static Future<String?> currentFacilitatorId() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString('facilitator_id');
  }
}

class GendacNotInstalledException implements Exception {
  const GendacNotInstalledException();

  @override
  String toString() =>
      'The Gendac biometric app (za.co.mtl.rlms) is not installed on this device.';
}
