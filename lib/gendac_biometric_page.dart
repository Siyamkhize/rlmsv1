import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:geolocator/geolocator.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart' show ConflictAlgorithm;

import 'database_helper.dart';
import 'services/gendac_bridge.dart';
import 'sync_service.dart'
    show syncSingleClockIn, syncSingleClockOut, SyncService;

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

class _GendacBiometricPageState extends State<GendacBiometricPage>
    with WidgetsBindingObserver {
  /// learnerId → clock-in time string (HH:mm:ss)
  final Map<String, String> _clockInTimes = {};

  /// learnerId → clock-out time string
  final Map<String, String> _clockOutTimes = {};

  /// learnerId → true while a scan is in-flight
  final Map<String, bool> _scanning = {};

  /// learnerId → failure reason from last failed scan (cleared on retry)
  final Map<String, String> _scanFailures = {};

  /// Set to the learnerId currently being scanned so we can cancel on resume.
  String? _pendingScanLearnerId;

  bool _isConnected = false;

  @override
  void initState() {
    super.initState();
    _isConnected = widget.isConnected;
    _loadTodayClocking();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Called when the app comes back to the foreground (e.g. user pressed back
  /// in the Gendac app or Gendac crashed). If a scan was in-flight but no
  /// result arrived via the intent, cancel it so the spinner doesn't hang.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _pendingScanLearnerId != null) {
      _log('App resumed from Gendac — waiting for result...', _LogLevel.info);
      // Give the intent handler 1 second to deliver a result before giving up.
      Future.delayed(const Duration(seconds: 1), () {
        final lid = _pendingScanLearnerId;
        if (lid != null && mounted && (_scanning[lid] == true)) {
          final msg =
              'Scan cancelled — the Gendac app closed before sending a result.';
          _log(msg, _LogLevel.warning);
          setState(() {
            _scanning.remove(lid);
            _scanFailures[lid] = msg;
            _pendingScanLearnerId = null;
          });
        } else {
          _log('Result received from Gendac.', _LogLevel.success);
        }
      });
    }
  }

  void _log(String message, _LogLevel level) {
    debugPrint('[GENDAC] $message');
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

  /// Pulls fresh learner data for this class from the server.
  /// Updates the learner list in-place so IDs, names and biometric
  /// templates are current without leaving this page.
  Future<void> _syncLearners() async {
    if (!_isConnected) {
      _snack('Cannot sync learners — no internet connection.', Colors.orange);
      return;
    }
    _snack('Syncing learners from server...', Colors.blue);
    try {
      await DatabaseHelper().syncLearnersFromServer(widget.classID);
      // Reload the learner list from the local DB into widget.learners
      final fresh =
          await DatabaseHelper().getLearnersWithClockingData(widget.classID);
      if (mounted) {
        setState(() {
          widget.learners
            ..clear()
            ..addAll(fresh);
        });
        _snack('Learners synced — ${fresh.length} learners updated.',
            Colors.green);
      }
    } catch (e) {
      _snack('Learner sync failed: $e', Colors.red);
    }
  }

  /// Pushes all unsynced clock-in/out records to the server, then
  /// pulls today's server records back so both devices are aligned.
  Future<void> _syncClocking() async {
    if (!_isConnected) {
      _snack('Cannot sync clocking — no internet connection.', Colors.orange);
      return;
    }
    _snack('Syncing clocking data...', Colors.blue);
    int pushed = 0;
    int failed = 0;
    try {
      // ── 1. Push unsynced records ─────────────────────────────────────────
      final saTime = DateTime.now().toUtc().add(const Duration(hours: 2));
      final today = DateFormat('yyyy-MM-dd').format(saTime);
      final db = await DatabaseHelper().database;

      final unsynced = await db.query(
        'learner_clocking',
        where: 'synced = 0 AND ClassID = ?',
        whereArgs: [widget.classID],
      );

      for (final row in unsynced) {
        try {
          final lid = row['LearnerID']?.toString() ?? '';
          if (lid.isEmpty) continue;
          final synced = await syncSingleClockIn({
            'learnerId': lid,
            'clock_in_time': row['clock_in_time']?.toString() ?? '',
            'clock_out_time': row['clock_out_time']?.toString() ?? '',
            'contact_time': '',
            'clock_date': row['clock_date']?.toString() ?? today,
            'classID': widget.classID,
            'synced': 0,
            'user_latitude': row['user_latitude']?.toString() ?? '0',
            'user_longitude': row['user_longitude']?.toString() ?? '0',
            'user_accuracy': row['user_accuracy']?.toString() ?? '0',
          });
          if (synced) {
            await db.update(
              'learner_clocking',
              {'synced': 1},
              where: 'LearnerID = ? AND clock_date = ?',
              whereArgs: [lid, row['clock_date']?.toString() ?? today],
            );
            pushed++;
          } else {
            failed++;
          }
        } catch (_) {
          failed++;
        }
      }

      // ── 2. Pull today's server records ──────────────────────────────────
      await SyncService().syncClassClockingFromServer(widget.classID);

      // ── 3. Refresh UI from local DB ─────────────────────────────────────
      await _loadTodayClocking();

      if (mounted) {
        final msg = failed == 0
            ? 'Clocking synced — $pushed record${pushed == 1 ? '' : 's'} uploaded.'
            : 'Clocking synced — $pushed uploaded, $failed failed.';
        _snack(msg, failed == 0 ? Colors.green : Colors.orange);
      }
    } catch (e) {
      _snack('Clocking sync failed: $e', Colors.red);
    }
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
      _pendingScanLearnerId = lid;
    });
    _log(
        'Sending $requestType request for ${_fullName(learner)} (${idNumber.substring(0, idNumber.length.clamp(0, 6))}****) to Gendac...',
        _LogLevel.info);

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
        _log('❌ $requestType FAILED for ${_fullName(learner)}: $reason',
            _LogLevel.error);
        setState(() => _scanFailures[lid] = reason);
        _showFailureDialog(_fullName(learner), reason);
        return;
      }

      _log('✅ $requestType SUCCEEDED for ${_fullName(learner)}.',
          _LogLevel.success);
      // ✅ Success — record attendance
      if (requestType == GendacRequestType.clockIn) {
        await _saveClockIn(learner, lid);
      } else if (requestType == GendacRequestType.clockOut) {
        await _saveClockOut(learner, lid);
      }
    } on GendacNotInstalledException {
      final msg = 'Gendac app is not installed.';
      _log('❌ $msg', _LogLevel.error);
      setState(() => _scanFailures[lid] = msg);
      _snack(msg, Colors.red);
    } on TimeoutException {
      final msg = 'Scan timed out — the Gendac app did not respond.';
      _log('⏱ $msg', _LogLevel.warning);
      setState(() => _scanFailures[lid] = msg);
      _snack(msg, Colors.orange);
    } on PlatformException catch (e) {
      final msg = 'Scan error: ${e.message}';
      _log('❌ $msg (code: ${e.code})', _LogLevel.error);
      setState(() => _scanFailures[lid] = msg);
      _snack(msg, Colors.red);
    } catch (e) {
      final msg = 'Scan error: $e';
      _log('❌ $msg', _LogLevel.error);
      setState(() => _scanFailures[lid] = msg);
      _snack(msg, Colors.red);
    } finally {
      if (mounted) {
        setState(() {
          _scanning.remove(lid);
          _pendingScanLearnerId = null;
        });
      }
    }
  }

  Future<void> _saveClockIn(dynamic learner, String learnerId) async {
    final now = DateTime.now().toUtc().add(const Duration(hours: 2));
    final timeStr = DateFormat('HH:mm:ss').format(now);
    final dateStr = DateFormat('yyyy-MM-dd').format(now);
    final pos = await _getPosition();

    _log('Saving clock-in for ${_fullName(learner)} at $timeStr...',
        _LogLevel.info);

    // ── 1. Save to local SQLite ──────────────────────────────────────────────
    try {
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
          'user_latitude': pos?.latitude.toString() ?? '0',
          'user_longitude': pos?.longitude.toString() ?? '0',
          'user_accuracy': pos?.accuracy.toString() ?? '0',
          'clocking_type': 'gendac_biometric',
          'synced': 0,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      _log('Local clock-in saved.', _LogLevel.info);
    } catch (e) {
      _log('Local save failed: $e', _LogLevel.error);
    }

    // ── 2. Update UI immediately ─────────────────────────────────────────────
    if (mounted) setState(() => _clockInTimes[learnerId] = timeStr);

    // ── 3. Sync to server if online ──────────────────────────────────────────
    if (_isConnected) {
      try {
        // syncSingleClockIn expects 'learnerId' (camelCase)
        final synced = await syncSingleClockIn({
          'learnerId': learnerId,
          'clock_in_time': timeStr,
          'clock_out_time': '',
          'contact_time': '',
          'clock_date': dateStr,
          'classID': widget.classID,
          'synced': 0,
          'user_latitude': pos?.latitude.toString() ?? '0',
          'user_longitude': pos?.longitude.toString() ?? '0',
          'user_accuracy': pos?.accuracy.toString() ?? '0',
        });
        if (synced) {
          _log('Clock-in synced to server ✓', _LogLevel.success);
          // Mark as synced in local DB
          final db = await DatabaseHelper().database;
          await db.update(
            'learner_clocking',
            {'synced': 1},
            where: 'LearnerID = ? AND clock_date = ?',
            whereArgs: [learnerId, dateStr],
          );
        } else {
          _log('Server sync returned false — will retry later.',
              _LogLevel.warning);
        }
      } catch (e) {
        _log('Server sync failed: $e — saved locally.', _LogLevel.warning);
      }
    } else {
      _log('Offline — clock-in queued for sync.', _LogLevel.warning);
    }

    _snack('${_fullName(learner)} clocked in at $timeStr ✓', Colors.green);
  }

  Future<void> _saveClockOut(dynamic learner, String learnerId) async {
    final now = DateTime.now().toUtc().add(const Duration(hours: 2));
    final timeStr = DateFormat('HH:mm:ss').format(now);
    final dateStr = DateFormat('yyyy-MM-dd').format(now);
    final pos = await _getPosition();

    _log('Saving clock-out for ${_fullName(learner)} at $timeStr...',
        _LogLevel.info);

    // ── 1. Update local SQLite ───────────────────────────────────────────────
    try {
      final db = await DatabaseHelper().database;
      final updated = await db.update(
        'learner_clocking',
        {
          'clock_out_time': timeStr,
          'user_latitude': pos?.latitude.toString() ?? '0',
          'user_longitude': pos?.longitude.toString() ?? '0',
          'user_accuracy': pos?.accuracy.toString() ?? '0',
          'synced': 0,
        },
        where: 'LearnerID = ? AND clock_date = ?',
        whereArgs: [learnerId, dateStr],
      );
      if (updated == 0) {
        // No clock-in row found — insert a combined record
        await db.insert(
          'learner_clocking',
          {
            'LearnerID': learnerId,
            'ClassID': widget.classID,
            'clock_in_time': _clockInTimes[learnerId] ?? timeStr,
            'clock_out_time': timeStr,
            'clock_date': dateStr,
            'latitude': pos?.latitude ?? 0,
            'longitude': pos?.longitude ?? 0,
            'gps_accuracy': pos?.accuracy ?? 0,
            'clocking_type': 'gendac_biometric',
            'synced': 0,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        _log('No existing record — inserted combined clock-in/out.',
            _LogLevel.warning);
      } else {
        _log('Local clock-out saved.', _LogLevel.info);
      }
    } catch (e) {
      _log('Local save failed: $e', _LogLevel.error);
    }

    // ── 2. Update UI immediately ─────────────────────────────────────────────
    if (mounted) setState(() => _clockOutTimes[learnerId] = timeStr);

    // ── 3. Sync to server if online ──────────────────────────────────────────
    if (_isConnected) {
      try {
        final synced = await syncSingleClockOut({
          'learnerId': learnerId,
          'clock_in_time': _clockInTimes[learnerId] ?? '',
          'clock_out_time': timeStr,
          'clock_date': dateStr,
          'classID': widget.classID,
          'synced': 0,
          'user_latitude': pos?.latitude.toString() ?? '0',
          'user_longitude': pos?.longitude.toString() ?? '0',
          'user_accuracy': pos?.accuracy.toString() ?? '0',
        });
        if (synced) {
          _log('Clock-out synced to server ✓', _LogLevel.success);
          final db = await DatabaseHelper().database;
          await db.update(
            'learner_clocking',
            {'synced': 1},
            where: 'LearnerID = ? AND clock_date = ?',
            whereArgs: [learnerId, dateStr],
          );
        } else {
          _log('Server sync returned false — will retry later.',
              _LogLevel.warning);
        }
      } catch (e) {
        _log('Server sync failed: $e — saved locally.', _LogLevel.warning);
      }
    } else {
      _log('Offline — clock-out queued for sync.', _LogLevel.warning);
    }

    _snack('${_fullName(learner)} clocked out at $timeStr ✓', Colors.blue);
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
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert),
            tooltip: 'Sync options',
            onSelected: (value) async {
              switch (value) {
                case 'sync_learners':
                  await _syncLearners();
                  break;
                case 'sync_clocking':
                  await _syncClocking();
                  break;
                case 'refresh':
                  await _loadTodayClocking();
                  break;
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: 'sync_learners',
                child: ListTile(
                  dense: true,
                  leading: Icon(Icons.people, color: Colors.deepPurple),
                  title: Text('Sync Learners'),
                  subtitle: Text('Pull latest learner data from server'),
                ),
              ),
              PopupMenuItem(
                value: 'sync_clocking',
                child: ListTile(
                  dense: true,
                  leading: Icon(Icons.sync, color: Colors.orange),
                  title: Text('Sync Clocking'),
                  subtitle: Text('Push unsent records & pull today\'s data'),
                ),
              ),
              PopupMenuDivider(),
              PopupMenuItem(
                value: 'refresh',
                child: ListTile(
                  dense: true,
                  leading: Icon(Icons.refresh),
                  title: Text('Refresh'),
                  subtitle: Text('Reload from local database'),
                ),
              ),
            ],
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
          const SizedBox(height: 2),
          ElevatedButton.icon(
            onPressed: () => _startScan(learner, GendacRequestType.clockOut),
            icon: const Icon(Icons.logout, size: 12),
            label: const Text('Clock Out', style: TextStyle(fontSize: 10)),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.blue,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              visualDensity: VisualDensity.compact,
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

enum _LogLevel { info, success, warning, error }
