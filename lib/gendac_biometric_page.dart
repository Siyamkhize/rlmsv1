import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:geolocator/geolocator.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart' show ConflictAlgorithm;

import 'database_helper.dart';
import 'services/gendac_bridge.dart';
import 'sync_service.dart' show syncSingleClockIn, syncSingleClockOut;

/// Full-page biometric clock-in/out using the Gendac scanning app.
///
/// Each learner row shows:
///   - Name + ID number
///   - A [Clock In] button   — visible when the learner has NOT clocked in yet
///   - A [Clock Out] button  — visible only after the learner has clocked in
///   - An [Enroll] badge     — shown when the learner has no biometric template;
///                             tapping it runs a ClockIn which the Gendac app
///                             uses to trigger enrolment, then clocks them in.
class GendacBiometricPage extends StatefulWidget {
  final String classID;
  final List<dynamic> learners;
  final bool isConnected;

  const GendacBiometricPage({
    super.key,
    required this.classID,
    required this.learners,
    required this.isConnected,
  });

  @override
  State<GendacBiometricPage> createState() => _GendacBiometricPageState();
}

class _GendacBiometricPageState extends State<GendacBiometricPage> {
  /// learnerId → clock-in time string (HH:mm:ss)
  final Map<String, String> _clockInTimes = {};

  /// learnerId → clock-out time string
  final Map<String, String> _clockOutTimes = {};

  /// learnerId → true while a scan is in-flight
  final Map<String, bool> _scanning = {};

  /// learnerId → failure reason from last failed scan (cleared on retry)
  final Map<String, String> _scanFailures = {};

  bool _isConnected = false;

  @override
  void initState() {
    super.initState();
    _isConnected = widget.isConnected;
    _loadTodayClocking();
  }

  // ── helpers ───────────────────────────────────────────────────────────────

  String _id(dynamic l) =>
      (l['LearnerID'] ?? l['learner_id'] ?? l['learnerId'] ?? '').toString();

  String _idNumber(dynamic l) {
    final v = (l['idNumber'] ??
            l['id_number'] ??
            l['IdNumber'] ??
            l['IDNumber'] ??
            '')
        .toString()
        .trim();
    // 'Unknown' and 'UNKNOWN' are sanitizer fallbacks — treat as absent.
    if (v.isEmpty || v.toLowerCase() == 'unknown') return '';
    return v;
  }

  String _name(dynamic l) => (l['Name'] ?? l['name'] ?? '').toString();
  String _surname(dynamic l) => (l['Surname'] ?? l['surname'] ?? '').toString();
  String _fullName(dynamic l) => '${_name(l)} ${_surname(l)}'.trim();

  /// A learner is considered enrolled when any biometric template column is
  /// non-null and non-empty in their local record.
  bool _isEnrolled(dynamic l) {
    for (final key in [
      'futronic_left_template',
      'futronic_right_template',
      'sourceafis_template',
      'zkteco_left_template',
      'zkteco_right_template',
    ]) {
      final v = l[key]?.toString() ?? '';
      if (v.isNotEmpty) return true;
    }
    return false;
  }

  // ── data ──────────────────────────────────────────────────────────────────

  Future<void> _loadTodayClocking() async {
    final saTime = DateTime.now().toUtc().add(const Duration(hours: 2));
    final today = DateFormat('yyyy-MM-dd').format(saTime);
    final db = await DatabaseHelper().database;
    final rows = await db.rawQuery(
      '''SELECT LearnerID, clock_in_time, clock_out_time
         FROM learner_clocking
         WHERE clock_date = ?''',
      [today],
    );
    if (!mounted) return;
    setState(() {
      for (final r in rows) {
        final lid = r['LearnerID'].toString();
        final ci = r['clock_in_time']?.toString() ?? '';
        final co = r['clock_out_time']?.toString() ?? '';
        if (ci.isNotEmpty) _clockInTimes[lid] = ci;
        if (co.isNotEmpty) _clockOutTimes[lid] = co;
      }
    });
  }

  Future<Position?> _getPosition() async {
    try {
      return await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 20),
        ),
      );
    } catch (_) {
      try {
        return await Geolocator.getLastKnownPosition();
      } catch (_) {
        return null;
      }
    }
  }

  Future<String?> _sessionId() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString('auth_token');
  }

  // ── scanning ──────────────────────────────────────────────────────────────

  Future<void> _startScan(dynamic learner, String requestType) async {
    final lid = _id(learner);
    final idNumber = _idNumber(learner);

    if (idNumber.isEmpty) {
      _snack('${_fullName(learner)} has no ID number on record.', Colors.red);
      return;
    }

    // Clear any previous failure so the tile shows the spinner
    setState(() {
      _scanning[lid] = true;
      _scanFailures.remove(lid);
    });

    try {
      final session = await _sessionId();
      final result = await GendacBridge.sendClockIn(
        sessionId: session,
        requestType: requestType,
        person: GendacPerson(
          idNumber: idNumber,
          name: _name(learner),
          surname: _surname(learner),
          personType: 'Learner',
        ),
        screen: 'clock_in:${widget.classID}',
      );

      if (!result.success) {
        // Biometric mismatch or other failure from Gendac
        final reason = result.reason?.isNotEmpty == true
            ? result.reason!
            : 'Biometric verification failed — the scan did not match the registered template.';
        setState(() => _scanFailures[lid] = reason);
        _showFailureDialog(_fullName(learner), reason);
        return;
      }

      // ✅ Success — record attendance
      if (requestType == GendacRequestType.clockIn) {
        await _saveClockIn(learner, lid);
      } else if (requestType == GendacRequestType.clockOut) {
        await _saveClockOut(learner, lid);
      }
    } on GendacNotInstalledException {
      final msg = 'Gendac app is not installed.';
      setState(() => _scanFailures[lid] = msg);
      _snack(msg, Colors.red);
    } on TimeoutException {
      final msg = 'Scan timed out — the Gendac app did not respond.';
      setState(() => _scanFailures[lid] = msg);
      _snack(msg, Colors.orange);
    } on PlatformException catch (e) {
      final msg = 'Scan error: ${e.message}';
      setState(() => _scanFailures[lid] = msg);
      _snack(msg, Colors.red);
    } catch (e) {
      final msg = 'Scan error: $e';
      setState(() => _scanFailures[lid] = msg);
      _snack(msg, Colors.red);
    } finally {
      if (mounted) setState(() => _scanning.remove(lid));
    }
  }

  Future<void> _saveClockIn(dynamic learner, String learnerId) async {
    final now = DateTime.now().toUtc().add(const Duration(hours: 2));
    final timeStr = DateFormat('HH:mm:ss').format(now);
    final dateStr = DateFormat('yyyy-MM-dd').format(now);
    final pos = await _getPosition();

    final db = await DatabaseHelper().database;
    await db.insert(
      'learner_clocking',
      {
        'LearnerID': learnerId,
        'ClassID': widget.classID,
        'clock_in_time': timeStr,
        'clock_date': dateStr,
        'latitude': pos?.latitude ?? 0,
        'longitude': pos?.longitude ?? 0,
        'gps_accuracy': pos?.accuracy ?? 0,
        'clocking_type': 'gendac_biometric',
        'synced': 0,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );

    if (_isConnected) {
      try {
        final attendance = {
          'LearnerID': learnerId,
          'clock_in_time': timeStr,
          'clock_out_time': '',
          'contact_time': '',
          'clock_date': dateStr,
          'classID': widget.classID,
          'synced': 0,
          'user_latitude': pos?.latitude.toString() ?? '0',
          'user_longitude': pos?.longitude.toString() ?? '0',
          'user_accuracy': pos?.accuracy.toString() ?? '0',
        };
        await syncSingleClockIn(attendance);
      } catch (_) {}
    }

    if (mounted) {
      setState(() => _clockInTimes[learnerId] = timeStr);
      _snack('${_fullName(learner)} clocked in at $timeStr', Colors.green);
    }
  }

  Future<void> _saveClockOut(dynamic learner, String learnerId) async {
    final now = DateTime.now().toUtc().add(const Duration(hours: 2));
    final timeStr = DateFormat('HH:mm:ss').format(now);
    final dateStr = DateFormat('yyyy-MM-dd').format(now);
    final pos = await _getPosition();

    final db = await DatabaseHelper().database;
    await db.update(
      'learner_clocking',
      {'clock_out_time': timeStr},
      where: 'LearnerID = ? AND clock_date = ?',
      whereArgs: [learnerId, dateStr],
    );

    if (_isConnected) {
      try {
        final attendance = {
          'LearnerID': learnerId,
          'clock_in_time': _clockInTimes[learnerId] ?? '',
          'clock_out_time': timeStr,
          'clock_date': dateStr,
          'classID': widget.classID,
          'synced': 0,
          'user_latitude': pos?.latitude.toString() ?? '0',
          'user_longitude': pos?.longitude.toString() ?? '0',
          'user_accuracy': pos?.accuracy.toString() ?? '0',
        };
        await syncSingleClockOut(attendance);
      } catch (_) {}
    }

    if (mounted) {
      setState(() => _clockOutTimes[learnerId] = timeStr);
      _snack('${_fullName(learner)} clocked out at $timeStr', Colors.blue);
    }
  }

  // ── UI helpers ────────────────────────────────────────────────────────────

  void _snack(String msg, Color color) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: color,
        duration: const Duration(seconds: 4),
      ),
    );
  }

  void _showFailureDialog(String name, String reason) {
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: const [
            Icon(Icons.fingerprint, color: Colors.red, size: 28),
            SizedBox(width: 10),
            Text('Clocking Failed',
                style:
                    TextStyle(color: Colors.red, fontWeight: FontWeight.bold)),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(name,
                style:
                    const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.red.shade50,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.red.shade200),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.cancel_outlined,
                      color: Colors.red, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(reason,
                        style: TextStyle(
                            color: Colors.red.shade800, fontSize: 13)),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(context),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  // ── build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Biometric Clock-In',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            Text('Class ${widget.classID}',
                style: const TextStyle(
                    fontSize: 12, fontWeight: FontWeight.normal)),
          ],
        ),
        backgroundColor: Colors.deepPurple,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh clocking data',
            onPressed: _loadTodayClocking,
          ),
        ],
      ),
      body: Column(
        children: [
          // Summary banner
          Container(
            width: double.infinity,
            color: Colors.deepPurple.shade50,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                _summaryChip(
                  Icons.login,
                  '${_clockInTimes.length} clocked in',
                  Colors.green,
                ),
                const SizedBox(width: 12),
                _summaryChip(
                  Icons.logout,
                  '${_clockOutTimes.length} clocked out',
                  Colors.blue,
                ),
                const Spacer(),
                _summaryChip(
                  _isConnected ? Icons.wifi : Icons.wifi_off,
                  _isConnected ? 'Online' : 'Offline',
                  _isConnected ? Colors.green : Colors.red,
                ),
              ],
            ),
          ),
          // Learner list
          Expanded(
            child: ListView.separated(
              itemCount: widget.learners.length,
              separatorBuilder: (_, __) =>
                  const Divider(height: 1, indent: 16, endIndent: 16),
              itemBuilder: (context, index) =>
                  _learnerTile(widget.learners[index]),
            ),
          ),
        ],
      ),
    );
  }

  Widget _summaryChip(IconData icon, String label, Color color) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 4),
          Text(label,
              style: TextStyle(
                  fontSize: 12, color: color, fontWeight: FontWeight.w600)),
        ],
      );

  Widget _learnerTile(dynamic learner) {
    final lid = _id(learner);
    final idNumber = _idNumber(learner);
    final enrolled = _isEnrolled(learner);
    final clockedIn = _clockInTimes.containsKey(lid);
    final clockedOut = _clockOutTimes.containsKey(lid);
    final busy = _scanning[lid] == true;

    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      leading: CircleAvatar(
        backgroundColor: clockedIn
            ? (clockedOut ? Colors.blue.shade100 : Colors.green.shade100)
            : Colors.grey.shade200,
        child: Icon(
          clockedIn
              ? (clockedOut ? Icons.logout : Icons.check)
              : Icons.person_outline,
          color: clockedIn
              ? (clockedOut ? Colors.blue : Colors.green)
              : Colors.grey,
          size: 20,
        ),
      ),
      title: Text(
        _fullName(learner),
        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            idNumber.isEmpty ? 'No ID on record' : idNumber,
            style: TextStyle(
              fontSize: 12,
              color: idNumber.isEmpty ? Colors.red : Colors.grey.shade600,
            ),
          ),
          if (clockedIn)
            Text(
              clockedOut
                  ? 'In: ${_clockInTimes[lid]}  |  Out: ${_clockOutTimes[lid]}'
                  : 'Clocked in: ${_clockInTimes[lid]}',
              style: TextStyle(
                fontSize: 11,
                color: clockedOut ? Colors.blue : Colors.green,
                fontWeight: FontWeight.w500,
              ),
            ),
          // Show inline failure reason if last scan failed
          if (!clockedIn && _scanFailures.containsKey(lid))
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Row(
                children: [
                  const Icon(Icons.cancel_outlined,
                      size: 12, color: Colors.red),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      _scanFailures[lid]!,
                      style: const TextStyle(
                          fontSize: 11,
                          color: Colors.red,
                          fontWeight: FontWeight.w500),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
      trailing: busy
          ? const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : _actionButton(learner, lid, enrolled, clockedIn, clockedOut),
    );
  }

  Widget _actionButton(dynamic learner, String lid, bool enrolled,
      bool clockedIn, bool clockedOut) {
    // Learner has no ID number — cannot do anything
    if (_idNumber(learner).isEmpty) {
      return const Tooltip(
        message: 'No ID number on record',
        child: Icon(Icons.warning_amber_rounded, color: Colors.orange),
      );
    }

    // Already clocked out — show time chips, nothing more to do
    if (clockedOut) {
      return _timeChip(
        '✓ Out ${_clockOutTimes[lid]}',
        Colors.blue.shade700,
        Colors.blue.shade50,
      );
    }

    // Clocked in but not out — show time chip + Clock Out button
    if (clockedIn) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          _timeChip(
            '✓ In ${_clockInTimes[lid]}',
            Colors.green.shade700,
            Colors.green.shade50,
          ),
          const SizedBox(height: 4),
          ElevatedButton.icon(
            onPressed: () => _startScan(learner, GendacRequestType.clockOut),
            icon: const Icon(Icons.logout, size: 13),
            label: const Text('Clock Out', style: TextStyle(fontSize: 11)),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.blue,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              visualDensity: VisualDensity.compact,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
        ],
      );
    }

    // Last scan failed — show Retry button
    if (_scanFailures.containsKey(lid)) {
      return ElevatedButton.icon(
        onPressed: () => _startScan(learner, GendacRequestType.clockIn),
        icon: const Icon(Icons.refresh, size: 14),
        label: const Text('Retry', style: TextStyle(fontSize: 12)),
        style: ElevatedButton.styleFrom(
          backgroundColor: Colors.red.shade600,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          visualDensity: VisualDensity.compact,
        ),
      );
    }

    // Not enrolled — show Enroll & Clock In button
    if (!enrolled) {
      return ElevatedButton.icon(
        onPressed: () => _startScan(learner, GendacRequestType.clockIn),
        icon: const Icon(Icons.fingerprint, size: 14),
        label: const Text('Enroll & Clock In', style: TextStyle(fontSize: 11)),
        style: ElevatedButton.styleFrom(
          backgroundColor: Colors.deepOrange,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          visualDensity: VisualDensity.compact,
        ),
      );
    }

    // Enrolled, not yet clocked in — show Clock In button
    return ElevatedButton.icon(
      onPressed: () => _startScan(learner, GendacRequestType.clockIn),
      icon: const Icon(Icons.login, size: 14),
      label: const Text('Clock In', style: TextStyle(fontSize: 12)),
      style: ElevatedButton.styleFrom(
        backgroundColor: Colors.green,
        foregroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        visualDensity: VisualDensity.compact,
      ),
    );
  }

  Widget _timeChip(String label, Color textColor, Color bgColor) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: textColor.withOpacity(0.4)),
        ),
        child: Text(
          label,
          style: TextStyle(
              fontSize: 11, color: textColor, fontWeight: FontWeight.w600),
        ),
      );
}
