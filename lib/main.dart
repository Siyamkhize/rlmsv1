import 'package:flutter/material.dart';
import 'dart:io';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';
import 'package:intl/intl.dart';
import 'package:workmanager/workmanager.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:sqflite/sqflite.dart';
import 'dashboard_page.dart';
import 'sdp_projects_page.dart';
import 'database_helper.dart';
import 'sync_service.dart';
import 'config.dart';
import 'AssessorPage.dart';
import 'ArplAssessorPage.dart';
import 'ModeratorPage.dart';
import 'facilitator_fingerprint_page.dart';
import 'facilitator_face_enroll_page.dart';
import 'facilitator_face_clockin_page.dart';
import 'services/gendac_bridge.dart';
import 'finance_dashboard.dart';
import 'logistics_dashboard.dart';
import 'utils/global_error_handler.dart';
import 'utils/ultimate_scanner_crash_prevention.dart';
import 'services/random_prompt_service.dart';
import 'monitoring_prompt_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'repositories/facilitator_face_repository.dart';
import 'widgets/simple_face_capture.dart';
import 'services/face_embedding_service.dart';

// Define unique task names for Workmanager
const String syncTask = "com.example.rlmss.syncTask";
const String connectivityCheckTask = "com.example.rlmss.connectivityCheckTask";

// Initialize notifications
final FlutterLocalNotificationsPlugin flutterLocalNotificationsPlugin =
    FlutterLocalNotificationsPlugin();

// Request notification permission
Future<void> requestNotificationPermission() async {
  if (await Permission.notification.request().isGranted) {
    print("Notification permission granted");
  } else {
    print("Notification permission denied");
    // Optionally, guide user to enable notifications in settings
  }
}

// Request battery optimization exemption
Future<void> requestIgnoreBatteryOptimization() async {
  if (await Permission.ignoreBatteryOptimizations.request().isGranted) {
    print("Battery optimization disabled");
  } else {
    print("Battery optimization permission denied");
    // Optionally, guide user to disable battery optimization in settings
  }
}

// Workmanager callback dispatcher
@pragma('vm:entry-point') // Added to fix Dart entrypoint error
void callbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    try {
      // Initialize notifications in the background
      const AndroidInitializationSettings initializationSettingsAndroid =
          AndroidInitializationSettings('@mipmap/ic_launcher');
      const DarwinInitializationSettings initializationSettingsIOS =
          DarwinInitializationSettings();
      const InitializationSettings initializationSettings =
          InitializationSettings(
        android: initializationSettingsAndroid,
        iOS: initializationSettingsIOS,
      );
      await flutterLocalNotificationsPlugin.initialize(initializationSettings);

      if (task == syncTask) {
        // Sync task: Runs when network is available
        final dbHelper = DatabaseHelper();
        final syncService = SyncService();

        final connectivityResult = await Connectivity().checkConnectivity();
        final hasNetwork =
            connectivityResult.contains(ConnectivityResult.wifi) ||
                connectivityResult.contains(ConnectivityResult.mobile);

        if (hasNetwork) {
          print("Background sync: Network available, starting sync...");
          await syncService.syncDataToServer();
          await syncService.syncAllPOERecords();
          await syncService.syncLearnerDetails();
          await syncService.syncMaterialFormsWithServer();
          await syncService.syncAcknowledgmentOfReceiptToServer();
          await syncService.syncInductionClocking();
          print("Background sync completed successfully.");
          return Future.value(true);
        } else {
          print("Background sync: No network available, skipping sync.");
          return Future.value(false);
        }
      } else if (task == connectivityCheckTask) {
        print("Connectivity check task started at ${DateTime.now()}");
        final connectivityResult = await Connectivity().checkConnectivity();
        print("Connectivity result: $connectivityResult");
        final hasNetwork =
            connectivityResult.contains(ConnectivityResult.wifi) ||
                connectivityResult.contains(ConnectivityResult.mobile);
        print("Has network: $hasNetwork");

        if (!hasNetwork) {
          print("No network detected, attempting to trigger alert...");
          try {
            const AndroidNotificationDetails androidDetails =
                AndroidNotificationDetails(
              'connectivity_channel',
              'Connectivity Alerts',
              channelDescription:
                  'Notifications for network connectivity issues',
              importance: Importance.max,
              priority: Priority.high,
              ticker: 'ticker',
              playSound: false, // Changed from true to false
              enableVibration: true,
              fullScreenIntent: true, // Show notification prominently
            );
            const DarwinNotificationDetails iosDetails =
                DarwinNotificationDetails(badgeNumber: 1);
            const NotificationDetails platformDetails = NotificationDetails(
              android: androidDetails,
              iOS: iosDetails,
            );
            await flutterLocalNotificationsPlugin.show(
              0,
              'No Network Connection',
              'Please turn on Wi-Fi or mobile data to enable background syncing',
              platformDetails,
            );
            print("Notification shown successfully");
          } catch (e) {
            print("Notification failed: $e");
          }
        } else {
          print("Network available, no alert needed.");
        }

        // Reschedule the connectivity check task for 2 minutes later
        Workmanager().registerOneOffTask(
          "connectivity-check-${DateTime.now().millisecondsSinceEpoch}",
          connectivityCheckTask,
          initialDelay: const Duration(minutes: 2),
          constraints: Constraints(
            networkType: NetworkType.unmetered,
            requiresBatteryNotLow: false,
            requiresCharging: false,
          ),
        );
        print("Rescheduled connectivity check task for 2 minutes later");
        return Future.value(true);
      }
      return Future.value(false);
    } catch (e) {
      print("Task $task failed: $e");
      return Future.value(false);
    }
  });
}

void main() async {
  // Initialize global error handler FIRST to catch all errors
  GlobalErrorHandler.initialize();

  // Initialize ultimate scanner crash prevention system
  UltimateScannerCrashPrevention().initialize();

  // Ensure bindings are initialized
  WidgetsFlutterBinding.ensureInitialized();

  // DEBUG-ONLY: Allow connecting to hosts with certificate hostname mismatch (development servers)
  if (kDebugMode) {
    HttpOverrides.global = _DevHttpOverrides(
      allowedHosts: {
        AppConfig.serverHost,
        "192.168.0.65",
        "192.168.68.105",
        "192.168.68.112",
      },
    );
  }

  // Request permissions
  await requestNotificationPermission();
  await requestIgnoreBatteryOptimization();

  final supportsWorkmanager = !kIsWeb && (Platform.isAndroid || Platform.isIOS);
  if (supportsWorkmanager) {
    // Initialize Workmanager only on supported platforms.
    Workmanager().initialize(
      callbackDispatcher,
      isInDebugMode: false, // Set to false for production
    );
  }

  // Initialize notifications
  const AndroidInitializationSettings initializationSettingsAndroid =
      AndroidInitializationSettings('@mipmap/ic_launcher');
  const DarwinInitializationSettings initializationSettingsIOS =
      DarwinInitializationSettings();
  const WindowsInitializationSettings initializationSettingsWindows =
      WindowsInitializationSettings(
    appName: 'rlmss',
    appUserModelId: 'com.example.rlmss',
    guid: 'd49b0314-ee7c-4f34-95b1-3f01f9c4e9c3',
  );
  const InitializationSettings initializationSettings = InitializationSettings(
    android: initializationSettingsAndroid,
    iOS: initializationSettingsIOS,
    windows: initializationSettingsWindows,
  );
  await flutterLocalNotificationsPlugin.initialize(initializationSettings);

  // Schedule periodic sync task (every 15 minutes)
  if (supportsWorkmanager) {
    Workmanager().registerPeriodicTask(
      "sync-task-1",
      syncTask,
      frequency: const Duration(minutes: 15),
      constraints: Constraints(
        networkType: NetworkType.connected,
        requiresBatteryNotLow: true,
        requiresCharging: false,
      ),
      initialDelay: const Duration(seconds: 10),
    );

    // Schedule initial connectivity check task (runs after 2 minutes, then reschedules itself)
    Workmanager().registerOneOffTask(
      "connectivity-check-initial",
      connectivityCheckTask,
      initialDelay: const Duration(minutes: 2),
      constraints: Constraints(
        networkType: NetworkType.unmetered,
        requiresBatteryNotLow: false,
        requiresCharging: false,
      ),
    );
  }

  final dbHelper = DatabaseHelper();
  dbHelper.initConnectivityListener();

  // Clean up old clocking records (keep only current day)
  await dbHelper.cleanupOldClockingRecords();

  // Clean up duplicate clocking records
  await dbHelper.cleanupDuplicateClockingRecords();

  runApp(const MyApp());
}

// Debug HTTP overrides to relax certificate hostname checks for specific hosts only.
// This is applied ONLY in debug mode above. Do not enable for release.
class _DevHttpOverrides extends HttpOverrides {
  final Set<String> allowedHosts;
  _DevHttpOverrides({required this.allowedHosts});

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.badCertificateCallback =
        (X509Certificate cert, String host, int port) {
      return allowedHosts.contains(host);
    };
    return client;
  }
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'rlmss',
      theme: ThemeData(primarySwatch: Colors.blue),
      routes: {'/login': (context) => const LoginPage()},
      home: const LoginPage(),
    );
  }
}

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _formKey = GlobalKey<FormState>();
  final TextEditingController _usernameController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  bool _isOffline = false;
  bool _obscurePassword = true;
  bool _isLoading = false;

  final dbHelper = DatabaseHelper();
  final syncService = SyncService();
  String _connectivityStatus = 'Checking connectivity...';
  String _databaseStatus = 'Checking SQLite connection...';

  @override
  void initState() {
    super.initState();
    _checkConnectivity();
    _checkDatabase();
    _checkOfflineSession(); // Check for existing offline session
    syncService.initSync();
    _initializeRandomPromptService();
  }

  Future<void> _initializeRandomPromptService() async {
    try {
      debugPrint('[MAIN] Initializing random prompt service');
      await RandomPromptService().initialize();
      debugPrint('[MAIN] Random prompt service initialized');
    } catch (e) {
      debugPrint('[MAIN] Error initializing random prompt service: $e');
    }
  }

  Future<void> _checkConnectivity() async {
    try {
      final List<ConnectivityResult> result =
          await Connectivity().checkConnectivity();
      setState(() {
        _isOffline = !result.contains(ConnectivityResult.wifi) &&
            !result.contains(ConnectivityResult.mobile);
        _connectivityStatus = _getStatusMessage(
          result.isNotEmpty ? result.first : ConnectivityResult.none,
        );
      });
    } catch (e) {
      setState(() {
        _connectivityStatus = 'Error checking connectivity: $e';
      });
    }
  }

  String _getStatusMessage(ConnectivityResult result) {
    if (result == ConnectivityResult.none) return 'No Internet Connection';
    if (result == ConnectivityResult.wifi) {
      return 'Connected via Wi-Fi';
    } else if (result == ConnectivityResult.mobile) {
      return 'Connected via Mobile Data';
    } else {
      return 'No Internet Connection';
    }
  }

  Future<void> _checkDatabase() async {
    try {
      bool isConnected = await dbHelper.isDatabaseConnected();

      // Ensure essential data exists for offline functionality
      if (isConnected) {
        await dbHelper.ensureEssentialDataExists();
        debugPrint('[STARTUP] Essential data seeding completed');
      }

      setState(() {
        _databaseStatus = isConnected
            ? 'Connected to SQLite Database (with offline data)'
            : 'Not connected to SQLite Database';
      });
    } catch (e) {
      setState(() {
        _databaseStatus = 'Error checking SQLite connection: $e';
      });
    }
  }

  /// Check for existing offline session and auto-login if valid
  Future<void> _checkOfflineSession() async {
    try {
      debugPrint('[OFFLINE_TOKEN] Checking for existing offline session...');
      final prefs = await SharedPreferences.getInstance();
      final token = prefs.getString('offline_token');
      final email = prefs.getString('offline_user_email');

      if (token == null || email == null) {
        debugPrint('[OFFLINE_TOKEN] No offline session found');
        return;
      }

      debugPrint(
        '[OFFLINE_TOKEN] Found offline session for $email, validating...',
      );

      // Load session from database to check expiry
      final session = await dbHelper.loadOfflineSession(email);

      if (session == null) {
        debugPrint(
          '[OFFLINE_TOKEN] Session expired or not found, clearing SharedPreferences',
        );
        await prefs.remove('offline_token');
        await prefs.remove('offline_user_email');
        return;
      }

      // Validate the token
      final isValid = await dbHelper.validateOfflineToken(email, token);

      if (!isValid) {
        debugPrint('[OFFLINE_TOKEN] Token validation failed, clearing session');
        await prefs.remove('offline_token');
        await prefs.remove('offline_user_email');
        return;
      }

      debugPrint(
        '[OFFLINE_TOKEN] ✅ Valid session found, auto-logging in as $email',
      );

      // Fetch user details and navigate based on role
      // First check SDP
      final sdpEntry = await dbHelper.getSdpByEmail(email);
      if (sdpEntry != null) {
        String role = 'sdp';
        String siteID = sdpEntry['siteID']?.toString() ?? '';
        String classID = sdpEntry['classID']?.toString() ?? '';
        String sdp = sdpEntry['sdp_id']?.toString() ??
            sdpEntry['sdp_name']?.toString() ??
            sdpEntry['Reg_number']?.toString() ??
            '';
        String facilitatorId = sdpEntry['facilitator_id']?.toString() ?? '';
        List classes = sdpEntry['classes'] ?? [];
        int siteIDInt = int.tryParse(siteID) ?? 0;
        List classData = await dbHelper.getClassData(classID);
        List learners = await dbHelper.getLearnersForClass(siteIDInt);

        Map<String, dynamic> offlineData = {
          'sdp_name': sdpEntry['sdp_name']?.toString() ??
              sdpEntry['client_name']?.toString() ??
              '',
          'sdp_id': sdp,
        };

        _navigateBasedOnRole(
          role,
          classID,
          sdp,
          classData,
          learners,
          facilitatorId,
          classes,
          offlineData,
        );
        return;
      }

      // Then check facilitator
      final facilitator = await dbHelper.getFacilitatorByEmail(email);
      if (facilitator != null) {
        String role = facilitator['role'];
        final normalizedRole = role.toLowerCase().trim();
        if (normalizedRole.contains('arpl')) {
          role = 'arpl_assessor';
        } else if (normalizedRole == 'assessor') {
          role = 'assessor';
        } else if (role == 'Moderator') {
          role = 'Moderator';
        }
        String classID = facilitator['classID']?.toString() ?? '';
        String sdp = facilitator['sdp_name'] ?? '';
        String facilitatorId = facilitator['facilitator_id']?.toString() ?? '';
        List classes = facilitator['classes'] ?? [];

        _navigateBasedOnRole(
          role,
          classID,
          sdp,
          [],
          [],
          facilitatorId,
          classes,
          {},
        );
        return;
      }

      debugPrint(
        '[OFFLINE_TOKEN] ⚠️ Session valid but user not found in database',
      );
      await prefs.remove('offline_token');
      await prefs.remove('offline_user_email');
    } catch (e) {
      debugPrint('[OFFLINE_TOKEN] ❌ Error checking offline session: $e');
    }
  }

  Future<Map<String, dynamic>?> _attemptLogin(
    String username,
    String password,
  ) async {
    try {
      final response = await http.post(
        Uri.parse(AppConfig.loginUrl),
        body: {'email': username, 'password': password},
      ).timeout(const Duration(seconds: 15));

      print("Raw login response: ${response.body}"); // Log raw response

      if (response.statusCode == 200) {
        // Clean response by removing HTML tags and trimming extra characters
        String cleaned =
            response.body.replaceAll(RegExp(r'<[^>]+>'), '').trim();
        // Try to extract JSON object if extra content exists
        final start = cleaned.indexOf('{');
        final end = cleaned.lastIndexOf('}');
        if (start != -1 && end != -1 && end >= start) {
          cleaned = cleaned.substring(start, end + 1);
        }
        debugPrint("[LOGIN] Cleaned login response: $cleaned");
        try {
          final data = json.decode(cleaned) as Map<String, dynamic>;
          debugPrint("[LOGIN] Parsed JSON data: $data");
          return data;
        } catch (e) {
          debugPrint('[LOGIN] JSON parsing error: $e');
          return null;
        }
      }
      print('Login HTTP error: ${response.statusCode}');
      return null;
    } catch (e) {
      print('Error during login: $e');
      return null;
    }
  }

  Future<void> _performBackgroundSync() async {
    try {
      print("Initiating background sync");
      await syncService.syncDataToServer();
      await syncService.syncAllPOERecords();
      var result = await syncService.syncLearnerDetails();
      print(result);
      await syncService.syncMaterialFormsWithServer();
      await syncService.syncAcknowledgmentOfReceiptToServer();
      await syncService.syncInductionClocking();
      print("Background sync completed successfully.");

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Background sync completed successfully'),
          ),
        );
      }
    } catch (syncError) {
      print("Background sync failed: $syncError");
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Background sync failed: $syncError')),
        );
      }
    }
  }

  Future<void> _loginOnline() async {
    if (_formKey.currentState!.validate()) {
      setState(() {
        _isLoading = true;
      });

      String username = _usernameController.text;
      String password = _passwordController.text;

      final data = await _attemptLogin(username, password);
      debugPrint('[LOGIN] Raw parsed data: $data');
      if (data != null) {
        final success = data['success'] == true;
        debugPrint('[LOGIN] Login success: $success');
        if (success) {
          // Debug: Print the entire response
          debugPrint('[LOGIN] Full login response: $data');

          // Save auth token
          if (data.containsKey('auth_token') && data['auth_token'] != null) {
            final token = data['auth_token'].toString();
            final prefs = await SharedPreferences.getInstance();
            await prefs.setString('auth_token', token);
            // Also save user context so sync can be scoped correctly
            await prefs.setString(
                'class_id', data['classID']?.toString() ?? '');
            await prefs.setString(
                'facilitator_id', data['facilitator_id']?.toString() ?? '');
            await prefs.setString('user_role', data['role']?.toString() ?? '');
            debugPrint('[LOGIN] ✅ Auth token saved successfully');
            debugPrint('[LOGIN] Token length: ${token.length}');
            debugPrint(
              '[LOGIN] Token first 16 chars: ${token.substring(0, token.length >= 16 ? 16 : token.length)}...',
            );
            debugPrint(
              '[LOGIN] Token last 16 chars: ...${token.substring(token.length >= 16 ? token.length - 16 : 0)}',
            );
          } else {
            debugPrint('[LOGIN] ❌ WARNING: No auth_token in login response!');
          }

          final role = data['role']?.toString() ?? '';
          debugPrint('[LOGIN] Raw role from server: "$role"');
          final classID = data['classID']?.toString() ?? '';
          // Try multiple fields for SDP identifier
          final sdp = data['sdp_id']?.toString() ??
              data['sdp_name']?.toString() ??
              data['sdpId']?.toString() ??
              '';
          final classData = data['data'] ?? [];
          final learners = data['learners'] ?? [];
          final facilitatorId = data['facilitator_id']?.toString() ?? '';
          final classes = data['classes'] ?? [];

          // Debug: Show what we extracted
          debugPrint('[LOGIN] Extracted values:');
          debugPrint('[LOGIN]   - role: "$role"');
          debugPrint('[LOGIN]   - facilitator_id: "$facilitatorId"');
          debugPrint('[LOGIN]   - classID: "$classID"');
          debugPrint('[LOGIN]   - role.toLowerCase(): "${role.toLowerCase()}"');

          // Save facilitator data to local database (if not SDP role)
          if (role != 'sdp' && classID.isNotEmpty) {
            try {
              await dbHelper.saveFacilitatorDetailsOffline(classID, {
                'firstName': data['firstName'] ?? '',
                'lastName': data['lastName'] ?? '',
                'email': username,
                'phoneNumber': data['phoneNumber'] ?? '',
                'f_IDNumber': data['f_IDNumber'] ?? '',
                'assessorNo': data['assessorNo'] ?? '',
                'f_signature': data['f_signature'],
                'f_profile': data['f_profile'],
                'role': role,
                'facilitator_id': facilitatorId.isNotEmpty
                    ? int.tryParse(facilitatorId)
                    : null,
              });
              debugPrint(
                '[LOGIN] Saved facilitator data to local database for classID: $classID',
              );
            } catch (e) {
              debugPrint('[LOGIN] Error saving facilitator data: $e');
            }
          }

          // Start background sync without awaiting
          _performBackgroundSync();

          // Sync learners to local database if we have a classID
          if (classID.isNotEmpty) {
            try {
              // Ensure class data exists for offline functionality
              await dbHelper.ensureClassDataExists(
                classID,
                className: null, // Will use default
                facilitatorEmail: username,
                facilitatorName: null,
              );

              await dbHelper.syncLearnersFromServer(classID);
              print('Successfully synced learners for classID: $classID');
            } catch (e) {
              print('Failed to sync learners for classID $classID: $e');
              // Continue even if sync fails
            }
          }

          // Navigate immediately
          _navigateBasedOnRole(
            role,
            classID,
            sdp,
            classData,
            learners,
            facilitatorId,
            classes,
            data,
          );
        } else {
          final message =
              (data['message']?.toString().trim().isNotEmpty == true)
                  ? data['message'].toString()
                  : 'Invalid email or password';
          _showError(message);
        }
      } else {
        _showError(
          'Unable to reach server or parse response. Please try again.',
        );
      }

      setState(() {
        _isLoading = false;
      });
    }
  }

  Future<List<Map<String, dynamic>>> _getSDP() async {
    final db = await dbHelper.database;
    final results = await db.query('sdp');
    return results;
  }

  Future<List<Map<String, dynamic>>> _getAllFacilitators() async {
    final db = await dbHelper.database;
    final results = await db.query('facilitator');
    return results;
  }

  Future<void> _loginOffline() async {
    if (_formKey.currentState!.validate()) {
      setState(() {
        _isLoading = true;
      });

      String username = _usernameController.text;
      String password = _passwordController.text;

      try {
        // Check SDP FIRST before checking facilitators
        Map<String, dynamic>? sdpEntry = await dbHelper.getSdp(
          username,
          password,
        );

        if (sdpEntry != null) {
          // ✅ SDP offline login successful - create offline session token
          debugPrint('[OFFLINE_TOKEN] SDP login successful for $username');
          try {
            final token = await dbHelper.createOfflineToken(username);
            if (token != null) {
              final prefs = await SharedPreferences.getInstance();
              await prefs.setString('offline_token', token);
              await prefs.setString('offline_user_email', username);
              debugPrint(
                '[OFFLINE_TOKEN] ✅ Offline token created and stored for $username',
              );
            } else {
              debugPrint(
                '[OFFLINE_TOKEN] ⚠️ Failed to create offline token for $username',
              );
            }
          } catch (e) {
            debugPrint('[OFFLINE_TOKEN] ❌ Error creating offline token: $e');
          }

          String role = 'sdp';
          String siteID = sdpEntry['siteID']?.toString() ?? '';
          String classID = sdpEntry['classID']?.toString() ?? '';
          // Try multiple fields for SDP identifier
          String sdp = sdpEntry['sdp_id']?.toString() ??
              sdpEntry['sdp_name']?.toString() ??
              sdpEntry['Reg_number']?.toString() ??
              '';
          String facilitatorId = sdpEntry['facilitator_id']?.toString() ?? '';
          List classes = sdpEntry['classes'] ?? [];

          int siteIDInt = int.tryParse(siteID) ?? 0;
          List classData = await dbHelper.getClassData(classID);

          // Try to sync learners from server if we have a classID
          if (classID.isNotEmpty) {
            try {
              // Ensure class data exists for offline functionality
              await dbHelper.ensureClassDataExists(
                classID,
                className: null, // Will use default
                facilitatorEmail: username,
                facilitatorName: null,
              );

              await dbHelper.syncLearnersFromServer(classID);
              print('Successfully synced learners for classID: $classID');
            } catch (e) {
              print('Failed to sync learners for classID $classID: $e');
              // Continue with local data even if sync fails
            }
          }

          List learners = await dbHelper.getLearnersForClass(siteIDInt);

          // Create data map with sdp_name for offline login
          Map<String, dynamic> offlineData = {
            'sdp_name': sdpEntry['sdp_name']?.toString() ??
                sdpEntry['client_name']?.toString() ??
                '',
            'sdp_id': sdp,
          };

          _navigateBasedOnRole(
            role,
            classID,
            sdp,
            classData,
            learners,
            facilitatorId,
            classes,
            offlineData,
          );
        } else {
          // Check facilitator table only if not found in SDP
          Map<String, dynamic>? facilitator = await dbHelper.getFacilitator(
            username,
            password,
          );

          if (facilitator != null) {
            // ✅ Facilitator offline login successful - create offline session token
            debugPrint(
              '[OFFLINE_TOKEN] Facilitator login successful for $username',
            );
            try {
              final token = await dbHelper.createOfflineToken(username);
              if (token != null) {
                final prefs = await SharedPreferences.getInstance();
                await prefs.setString('offline_token', token);
                await prefs.setString('offline_user_email', username);
                debugPrint(
                  '[OFFLINE_TOKEN] ✅ Offline token created and stored for $username',
                );
              } else {
                debugPrint(
                  '[OFFLINE_TOKEN] ⚠️ Failed to create offline token for $username',
                );
              }
            } catch (e) {
              debugPrint('[OFFLINE_TOKEN] ❌ Error creating offline token: $e');
            }

            String role = facilitator['role'];
            // Normalize the role for consistent handling
            final normalizedRole = role.toLowerCase().trim();
            if (normalizedRole.contains('arpl')) {
              role = 'arpl_assessor';
            } else if (normalizedRole == 'assessor') {
              role = 'assessor';
            } else if (role == 'Moderator') {
              role = 'Moderator'; // Ensure case consistency with PHP
            }
            String classID = facilitator['classID']?.toString() ?? '';
            String sdp = facilitator['sdp_name'] ?? '';
            List classData = [];
            List learners = [];
            String facilitatorId =
                facilitator['facilitator_id']?.toString() ?? '';
            List classes = facilitator['classes'] ?? [];

            _navigateBasedOnRole(
              role,
              classID,
              sdp,
              classData,
              learners,
              facilitatorId,
              classes,
              {},
            );
          } else {
            _showError('Invalid email or password');
          }
        }
      } catch (e) {
        _showError('Error during offline login: $e');
        print('Error during offline login: $e');
      }

      setState(() {
        _isLoading = false;
      });
    }
  }

  Future<void> _handleLogin() async {
    if (_isOffline) {
      // Show alert dialog for no network
      bool? proceed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('No Network Connection'),
          content: const Text(
            'No internet connection detected. Would you like to proceed with offline login?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Proceed Offline'),
            ),
          ],
        ),
      );

      if (proceed == true) {
        await _loginOffline();
      }
    } else {
      await _loginOnline();
    }
  }

  void _navigateBasedOnRole(
    String role,
    String classID,
    String sdp,
    List classData,
    List learners,
    String facilitatorId,
    List classes,
    Map<String, dynamic> data,
  ) async {
    // Normalize role to lowercase for consistent comparison
    final normalizedRole = role.toLowerCase().trim();

    debugPrint('[NAVIGATION] ===== NAVIGATION DEBUG =====');
    debugPrint('[NAVIGATION] Role: "$role"');
    debugPrint('[NAVIGATION] Normalized role: "$normalizedRole"');
    debugPrint('[NAVIGATION] classID: "$classID"');
    debugPrint('[NAVIGATION] sdp: "$sdp"');
    debugPrint('[NAVIGATION] facilitator_id: "$facilitatorId"');
    debugPrint('[NAVIGATION] data keys: ${data.keys.toList()}');
    debugPrint('[NAVIGATION] =============================');

    if (normalizedRole == 'sdp') {
      // SDP users navigate to Projects page with full hierarchical data
      debugPrint('[NAVIGATION] Navigating SDP to Projects Page');
      final projects = data['projects'] ?? [];
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => SdpProjectsPage(
            sdpIdentifier: sdp,
            sdpDisplayName: data['sdp_name']?.toString(),
            projects: List<Map<String, dynamic>>.from(projects),
          ),
        ),
      );
    } else if (normalizedRole == 'finance') {
      // Finance role - navigate to finance dashboard
      debugPrint('[NAVIGATION] Navigating to Finance Dashboard');
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => FinanceDashboard(
            financeId: facilitatorId,
            financeName: _usernameController.text.split('@')[0],
          ),
        ),
      );
    } else if (normalizedRole == 'logistics') {
      // Logistics role - navigate to logistics dashboard
      debugPrint('[NAVIGATION] Navigating to Logistics Dashboard');
      // Use account_id for logistics users, fallback to facilitator_id if not available
      final logisticsId = data['account_id']?.toString() ?? facilitatorId;
      final logisticsName = data['account_name']?.toString() ??
          _usernameController.text.split('@')[0];

      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => LogisticsDashboard(
            logisticsId: logisticsId,
            logisticsName: logisticsName,
          ),
        ),
      );
    } else if (normalizedRole == 'assessor') {
      // Use classID to get facilitator (old reliable way)
      await _handleFacilitatorLoginByClassID(
        classID: classID,
        facilitatorId: facilitatorId,
        facilitatorName: 'Assessor',
        onSuccess: () {
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (context) => AssessorPage(facilitatorId: facilitatorId),
            ),
          );
        },
      );
    } else if (normalizedRole == 'arpl_assessor') {
      // Use classID to get facilitator (old reliable way)
      debugPrint('[NAVIGATION] ===== ARPL ASSESSOR NAVIGATION =====');
      debugPrint('[NAVIGATION] Detected ARPL Assessor role');
      debugPrint('[NAVIGATION] Facilitator ID: "$facilitatorId"');
      debugPrint('[NAVIGATION] ClassID: "$classID"');
      debugPrint('[NAVIGATION] About to navigate to ArplAssessorPage');
      debugPrint('[NAVIGATION] ======================================');

      await _handleFacilitatorLoginByClassID(
        classID: classID,
        facilitatorId: facilitatorId,
        facilitatorName: 'ARPL Assessor',
        onSuccess: () async {
          debugPrint(
            '[NAVIGATION] Successfully authenticated, checking fingerprint and clock-in status',
          );

          // CRITICAL FIX: Use the EXACT SAME workflow as facilitators
          // Step 1: Check if assessor has fingerprints enrolled (one-time setup)
          final facilitatorIdInt = int.tryParse(facilitatorId);
          if (facilitatorIdInt == null) {
            debugPrint('[LOGIN] Invalid facilitator ID: $facilitatorId');
            _showError('Invalid assessor ID');
            return;
          }

          final hasFingerprints = await dbHelper.facilitatorHasFingerprints(
            facilitatorIdInt,
          );
          debugPrint(
            '[LOGIN] ARPL Assessor $facilitatorIdInt has fingerprints: $hasFingerprints',
          );

          if (!hasFingerprints) {
            debugPrint(
              '[LOGIN] No fingerprints enrolled for assessor $facilitatorIdInt - requiring enrollment',
            );

            if (!context.mounted) return;

            // Show message that enrollment is required
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Please enroll your fingerprints to continue'),
                backgroundColor: Colors.orange,
                duration: Duration(seconds: 2),
              ),
            );

            // Navigate to fingerprint enrollment (first-time setup)
            final enrolled = await Navigator.push(
              context,
              MaterialPageRoute(
                builder: (context) => FacilitatorFingerprintPage(
                  facilitatorId: facilitatorIdInt,
                  facilitatorName: 'ARPL Assessor',
                  isFirstTimeSetup: true, // This is first-time setup
                ),
              ),
            );

            if (!mounted) return;

            if (enrolled != true) {
              // User didn't complete enrollment, stay on login page
              _showError('Fingerprint enrollment is required to continue');
              return;
            }

            debugPrint(
              '[LOGIN] ✅ Fingerprint enrollment completed for assessor $facilitatorIdInt',
            );
          }

          // Step 2: Check if assessor has clocked in today (daily requirement)
          final clockedInToday = await dbHelper.facilitatorClockedInToday(
            facilitatorIdInt,
          );

          if (!clockedInToday) {
            debugPrint(
              '[LOGIN] ARPL Assessor $facilitatorIdInt has NOT clocked in today - requiring clock-in',
            );

            if (!context.mounted) return;

            // Show message that clock-in is required
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Please clock in to start your day'),
                backgroundColor: Colors.orange,
                duration: Duration(seconds: 2),
              ),
            );

            // Navigate to fingerprint page for clock-in (required daily)
            final clockedIn = await Navigator.push(
              context,
              MaterialPageRoute(
                builder: (context) => FacilitatorFingerprintPage(
                  facilitatorId: facilitatorIdInt,
                  facilitatorName: 'ARPL Assessor',
                  isFirstTimeSetup: false,
                  requireClockIn: true, // Force clock-in mode
                ),
              ),
            );

            if (!mounted) return;

            if (clockedIn != true) {
              // User didn't clock in, stay on login page
              _showError('Clock-in is required to access the dashboard');
              return;
            }

            debugPrint(
              '[LOGIN] ✅ Clock-in completed for assessor $facilitatorIdInt',
            );
          } else {
            // Already clocked in today, show confirmation
            final clockInTime = await dbHelper.getFacilitatorTodayClockIn(
              facilitatorIdInt,
            );
            debugPrint(
              '[LOGIN] ARPL Assessor $facilitatorIdInt already clocked in at $clockInTime',
            );

            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    'Welcome back! Already clocked in at ${clockInTime ?? 'earlier'}',
                  ),
                  backgroundColor: Colors.green,
                  duration: const Duration(seconds: 2),
                ),
              );
            }
          }

          // Proceed to ARPL Assessor dashboard
          if (context.mounted) {
            debugPrint(
              '[LOGIN] Proceeding to ARPL Assessor dashboard for $facilitatorIdInt',
            );
            Navigator.push(
              context,
              MaterialPageRoute(
                builder: (context) =>
                    ArplAssessorPage(facilitatorId: facilitatorId),
              ),
            );
          }
        },
      );
    } else if (normalizedRole == 'moderator') {
      // Use classID to get facilitator (old reliable way)
      await _handleFacilitatorLoginByClassID(
        classID: classID,
        facilitatorId: facilitatorId,
        facilitatorName: 'Moderator',
        onSuccess: () {
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (context) => ModeratorPage(facilitatorId: facilitatorId),
            ),
          );
        },
      );
    } else {
      // Facilitator role - Use classID (old reliable way)
      debugPrint('[NAVIGATION] Navigating to Facilitator Dashboard');
      await _handleFacilitatorLoginByClassID(
        classID: classID,
        facilitatorId: facilitatorId,
        facilitatorName: 'Facilitator',
        onSuccess: () {
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (context) =>
                  DashboardPage(classID: classID, learners: learners),
            ),
          );
        },
      );
    }
  }

  /// Logout and clear offline session token
  Future<void> _logout() async {
    try {
      debugPrint('[OFFLINE_TOKEN] Logging out...');
      final prefs = await SharedPreferences.getInstance();
      final email = prefs.getString('offline_user_email');

      if (email != null) {
        await dbHelper.clearOfflineSession(email);
        debugPrint('[OFFLINE_TOKEN] ✅ Cleared offline session for $email');
      }

      await prefs.remove('offline_token');
      await prefs.remove('offline_user_email');
      await prefs.remove('auth_token');

      debugPrint('[OFFLINE_TOKEN] ✅ Logout complete, cleared all session data');

      // Navigate back to login page (replace the current route)
      if (mounted) {
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (context) => const LoginPage()),
          (route) => false,
        );
      }
    } catch (e) {
      debugPrint('[OFFLINE_TOKEN] ❌ Error during logout: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF8FBFF),
      body: Stack(
        children: [
          // Soft decorative background shapes matching the supplied design.
          Positioned(
            top: -90,
            right: -85,
            child: Container(
              width: 250,
              height: 250,
              decoration: BoxDecoration(
                color: const Color(0xFFEAF5FF),
                borderRadius: BorderRadius.circular(110),
              ),
            ),
          ),
          Positioned(
            top: 105,
            right: -55,
            child: Container(
              width: 145,
              height: 145,
              decoration: BoxDecoration(
                color: const Color(0xFFF1F8FF),
                borderRadius: BorderRadius.circular(75),
              ),
            ),
          ),
          Positioned(
            bottom: -75,
            left: -70,
            child: Container(
              width: 300,
              height: 300,
              decoration: BoxDecoration(
                color: const Color(0xFFEAF6FF),
                borderRadius: BorderRadius.circular(145),
              ),
            ),
          ),
          Positioned(
            bottom: 25,
            left: -35,
            child: Container(
              width: 170,
              height: 170,
              decoration: BoxDecoration(
                color: const Color(0xFFF2F9FF),
                borderRadius: BorderRadius.circular(90),
              ),
            ),
          ),

          // Decorative curved lines on top of circles
          Positioned(
            top: 20,
            right: 20,
            child: CustomPaint(
              size: const Size(120, 120),
              painter: _CurvedLinesPainter(
                color: const Color(0xFFD5EDFF).withOpacity(0.6),
              ),
            ),
          ),
          Positioned(
            bottom: 80,
            left: 30,
            child: CustomPaint(
              size: const Size(100, 100),
              painter: _CurvedLinesPainter(
                color: const Color(0xFFD5EDFF).withOpacity(0.5),
                reverse: true,
              ),
            ),
          ),

          SafeArea(
            child: SingleChildScrollView(
              physics: const NeverScrollableScrollPhysics(),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 40),
                child: Form(
                  key: _formKey,
                  child: Column(
                    children: [
                      const SizedBox(height: 24),

                      // Logo
                      SizedBox(
                        width: 100,
                        height: 100,
                        child: Center(
                          child: Image.asset(
                            "assets/images/logo.png",
                            width: 95,
                            height: 95,
                            fit: BoxFit.contain,
                          ),
                        ),
                      ),

                      const SizedBox(height: 8),

                      // App title
                      const FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          'REMOTE LEARNER',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF15284A),
                            letterSpacing: 0.7,
                            height: 1.0,
                          ),
                        ),
                      ),

                      const SizedBox(height: 6),

                      const FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          'MANAGEMENT SYSTEM',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                            color: Color(0xFF66B5E9),
                            letterSpacing: 2.5,
                            height: 1.0,
                          ),
                        ),
                      ),

                      const SizedBox(height: 30),

                      // Welcome text
                      const FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          'Welcome back',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 24,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF12284C),
                            height: 1.0,
                          ),
                        ),
                      ),

                      const SizedBox(height: 8),

                      Text(
                        'Sign in to continue to your account',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 13,
                          color: Colors.grey.shade600,
                          fontWeight: FontWeight.w400,
                          height: 1.1,
                        ),
                      ),

                      const SizedBox(height: 24),

                      // Email field
                      _buildLoginField(
                        controller: _usernameController,
                        hintText: 'Email',
                        prefixIcon: Icons.person_outline,
                        obscureText: false,
                      ),

                      const SizedBox(height: 16),

                      // Password field
                      _buildLoginField(
                        controller: _passwordController,
                        hintText: 'Password',
                        prefixIcon: Icons.lock_outline,
                        obscureText: _obscurePassword,
                        suffixIcon: IconButton(
                          splashRadius: 22,
                          icon: Icon(
                            _obscurePassword
                                ? Icons.visibility_off_outlined
                                : Icons.visibility_outlined,
                            color: const Color(0xFFB7BBC1),
                            size: 25,
                          ),
                          onPressed: () {
                            setState(() {
                              _obscurePassword = !_obscurePassword;
                            });
                          },
                        ),
                        validator: (value) =>
                            value!.isEmpty ? 'Enter password' : null,
                      ),

                      const SizedBox(height: 20),

                      // Login button
                      SizedBox(
                        width: double.infinity,
                        height: 52,
                        child: _isLoading
                            ? const Center(
                                child: CircularProgressIndicator(
                                  color: Color(0xFF5BA4DE),
                                ),
                              )
                            : DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: const LinearGradient(
                                    colors: [
                                      Color(0xFF5FA8DF),
                                      Color(0xFF58A0D8),
                                    ],
                                    begin: Alignment.centerLeft,
                                    end: Alignment.centerRight,
                                  ),
                                  borderRadius: BorderRadius.circular(26),
                                  boxShadow: [
                                    BoxShadow(
                                      color: const Color(
                                        0xFF5BA4DE,
                                      ).withOpacity(0.25),
                                      blurRadius: 16,
                                      offset: const Offset(0, 8),
                                    ),
                                  ],
                                ),
                                child: ElevatedButton(
                                  onPressed: _handleLogin,
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: Colors.transparent,
                                    foregroundColor: Colors.white,
                                    shadowColor: Colors.transparent,
                                    elevation: 0,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(26),
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: const [
                                      Text(
                                        'Login',
                                        style: TextStyle(
                                          fontSize: 16,
                                          fontWeight: FontWeight.w600,
                                          letterSpacing: 0.2,
                                        ),
                                      ),
                                      SizedBox(width: 12),
                                      Icon(Icons.arrow_forward, size: 24),
                                    ],
                                  ),
                                ),
                              ),
                      ),

                      const SizedBox(height: 20),

                      // Divider
                      Container(
                        height: 1,
                        width: double.infinity,
                        color: const Color(0xFFD8DCE2),
                      ),

                      const SizedBox(height: 16),

                      // Connection status heading
                      Text(
                        'Connected',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Colors.grey.shade700,
                        ),
                      ),

                      const SizedBox(height: 12),

                      // Wi-Fi status
                      _buildStatusPill(
                        backgroundColor: _isOffline
                            ? const Color(0xFFFDEDED)
                            : const Color(0xFFE9F8E9),
                        iconBackgroundColor: _isOffline
                            ? const Color(0xFFE45C5C)
                            : const Color(0xFF4CAF50),
                        icon: Icons.wifi,
                        text: _connectivityStatus,
                        textColor: _isOffline
                            ? const Color(0xFFD94A4A)
                            : const Color(0xFF3C8740),
                      ),

                      const SizedBox(height: 10),

                      // Database status
                      _buildStatusPill(
                        backgroundColor: const Color(0xFFE7F3FF),
                        iconBackgroundColor: const Color(0xFF2695E2),
                        icon: Icons.storage,
                        text: _databaseStatus,
                        textColor: const Color(0xFF236AA4),
                      ),

                      const SizedBox(height: 20),

                      // Version
                      Text(
                        'v1.0.0',
                        style: TextStyle(
                          fontSize: 11,
                          color: Colors.grey.shade400,
                          fontWeight: FontWeight.w500,
                        ),
                      ),

                      const SizedBox(height: 16),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLoginField({
    required TextEditingController controller,
    required String hintText,
    required IconData prefixIcon,
    required bool obscureText,
    Widget? suffixIcon,
    String? Function(String?)? validator,
  }) {
    return Container(
      height: 56,
      decoration: BoxDecoration(
        color: const Color(0xFFF7FAFE),
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.025),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: TextFormField(
        controller: controller,
        obscureText: obscureText,
        validator:
            validator ?? (value) => value!.isEmpty ? 'Enter email' : null,
        style: const TextStyle(fontSize: 14, color: Color(0xFF26364D)),
        decoration: InputDecoration(
          hintText: hintText,
          hintStyle: const TextStyle(
            color: Color(0xFFB8BBC0),
            fontSize: 14,
            fontWeight: FontWeight.w400,
          ),
          prefixIcon: Container(
            width: 56,
            margin: const EdgeInsets.only(
              left: 0,
              top: 0,
              bottom: 0,
              right: 12,
            ),
            decoration: BoxDecoration(
              color: const Color(0xFF5FA6DD),
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(18),
                bottomLeft: Radius.circular(18),
                topRight: Radius.circular(18),
                bottomRight: Radius.circular(18),
              ),
            ),
            child: Icon(prefixIcon, color: Colors.white, size: 22),
          ),
          prefixIconConstraints: const BoxConstraints(
            minWidth: 56,
            minHeight: 56,
          ),
          suffixIcon: suffixIcon,
          suffixIconConstraints: const BoxConstraints(
            minWidth: 48,
            minHeight: 56,
          ),
          border: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 0,
            vertical: 18,
          ),
          errorStyle: const TextStyle(height: 0, fontSize: 0),
        ),
      ),
    );
  }

  Widget _buildStatusPill({
    required Color backgroundColor,
    required Color iconBackgroundColor,
    required IconData icon,
    required String text,
    required Color textColor,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: iconBackgroundColor,
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: Colors.white, size: 14),
          ),
          const SizedBox(width: 10),
          Flexible(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: textColor,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // Handle facilitator login flow with fingerprint enrollment and daily clock-in
  // Uses classID to get facilitator (OLD RELIABLE WAY)
  Future<void> _handleFacilitatorLoginByClassID({
    required String classID,
    required String facilitatorId,
    required String facilitatorName,
    required VoidCallback onSuccess,
  }) async {
    try {
      // Use classID to get facilitator from database (the old way that works)
      debugPrint('[LOGIN] Getting facilitator by classID: $classID');

      final db = await dbHelper.database;
      final result = await db.query(
        'facilitator',
        where: 'classID = ?',
        whereArgs: [classID],
        limit: 1,
      );

      if (result.isEmpty) {
        debugPrint('[LOGIN] No facilitator found for classID: $classID');
        debugPrint(
          '[LOGIN] Bypassing fingerprint features, proceeding to dashboard',
        );
        // No facilitator in database - bypass fingerprint features
        onSuccess();
        return;
      }

      final facilitator = result.first;
      final facilitatorIdInt = facilitator['facilitator_id'] as int?;

      if (facilitatorIdInt == null) {
        debugPrint(
          '[LOGIN] facilitator_id is null in database for classID: $classID',
        );
        debugPrint(
          '[LOGIN] Bypassing fingerprint features, proceeding to dashboard',
        );
        // No valid ID - bypass fingerprint features
        onSuccess();
        return;
      }

      final firstName = facilitator['firstName']?.toString() ?? '';
      final lastName = facilitator['lastName']?.toString() ?? '';
      final fullName = '$firstName $lastName'.trim();

      debugPrint(
        '[LOGIN] Found facilitator: ID=$facilitatorIdInt, Name=$fullName',
      );

      // Step 0: Sync facilitator data from server (including fingerprints) if online
      if (!_isOffline) {
        try {
          debugPrint('[LOGIN] Syncing facilitator data from server...');
          final syncService = SyncService();
          await syncService.syncFacilitatorData();
          debugPrint('[LOGIN] Facilitator data synced successfully');
        } catch (e) {
          debugPrint('[LOGIN] Failed to sync facilitator data: $e');
          // Continue with local data
        }
      }

      // Step 1: Check if facilitator has fingerprints OR face enrolled (one-time setup)
      final hasFingerprints = await dbHelper.facilitatorHasFingerprints(
        facilitatorIdInt,
      );
      debugPrint(
        '[LOGIN] Facilitator $facilitatorIdInt has fingerprints: $hasFingerprints',
      );

      // Check if facilitator has face enrolled (alternative to fingerprints)
      bool hasFaceEnrolled = false;
      if (!hasFingerprints) {
        try {
          final faceRepo = FacilitatorFaceRepository();
          final checkResult = await faceRepo.checkFaceEnrolled(
            facilitatorIdInt,
          );
          hasFaceEnrolled = checkResult['enrolled'] == true;
          debugPrint(
            '[LOGIN] Facilitator $facilitatorIdInt has face enrolled: $hasFaceEnrolled',
          );
        } catch (e) {
          debugPrint('[LOGIN] Error checking face enrollment: $e');
        }
      }

      if (!hasFingerprints && !hasFaceEnrolled) {
        debugPrint(
          '[LOGIN] No fingerprints or face enrolled for facilitator $facilitatorIdInt',
        );
        // Navigate to fingerprint page which will handle scanner dialog
        // If no scanner, it will automatically use face enrollment flow
        final enrolled = await Navigator.push(
              context,
              MaterialPageRoute(
                builder: (context) => FacilitatorFingerprintPage(
                  facilitatorId: facilitatorIdInt,
                  facilitatorName:
                      fullName.isNotEmpty ? fullName : facilitatorName,
                  isFirstTimeSetup: true,
                ),
              ),
            ) ??
            false;

        if (!mounted) return;

        if (!enrolled) {
          _showError('Authentication enrollment is required to continue');
          return;
        }

        // Re-check what was enrolled (in a local scope, don't reassign final variable)
        final hasNewFingerprints = await dbHelper.facilitatorHasFingerprints(
          facilitatorIdInt,
        );
        if (!hasNewFingerprints) {
          try {
            final faceRepo = FacilitatorFaceRepository();
            final checkResult = await faceRepo.checkFaceEnrolled(
              facilitatorIdInt,
            );
            hasFaceEnrolled = checkResult['enrolled'] == true;
          } catch (e) {
            debugPrint('[LOGIN] Error re-checking face enrollment: $e');
          }
        } else {
          // Fingerprints were enrolled, update the local variable
          // Note: hasFingerprints is final, so we just know enrollment succeeded
          debugPrint('[LOGIN] Fingerprints were enrolled successfully');
        }
      }

      // Step 2: Check if facilitator has clocked in today (daily requirement)
      final clockedInToday = await dbHelper.facilitatorClockedInToday(
        facilitatorIdInt,
      );

      if (!clockedInToday) {
        debugPrint(
          '[LOGIN] Facilitator $facilitatorIdInt has NOT clocked in today',
        );
        // Show message that clock-in is required
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Please clock in to start your day'),
              backgroundColor: Colors.orange,
              duration: Duration(seconds: 2),
            ),
          );
        }

        bool clockedIn = false;

        // Check if Gendac is installed — use it first (biometric via Gendac)
        final gendacInstalled = await GendacBridge.isGendacInstalled();

        if (gendacInstalled) {
          // Fetch the facilitator's SA ID number for Gendac
          final facDetails = await dbHelper.getFacilitatorDetailsByClassID(
            classID,
          );
          final facIdNumber =
              (facDetails['f_IDNumber'] ?? '').toString().trim();

          if (facIdNumber.isEmpty || facIdNumber.toLowerCase() == 'unknown') {
            debugPrint(
              '[LOGIN] Facilitator has no ID number — falling back to face/fingerprint',
            );
            // Fall through to existing face/fingerprint flow below
          } else {
            debugPrint(
              '[LOGIN] Using Gendac biometric for facilitator clock-in',
            );
            clockedIn = await _facilitatorGendacClockIn(
              facilitatorIdInt: facilitatorIdInt,
              facilitatorName: fullName.isNotEmpty ? fullName : facilitatorName,
              facilitatorIdNumber: facIdNumber,
            );
            if (!mounted) return;
            if (!clockedIn) {
              _showError('Clock-in is required to access the dashboard');
              return;
            }
            onSuccess();
            return;
          }
        }

        // Fallback: use face verification or fingerprint (existing flow)
        // Use face verification if face is enrolled, otherwise use fingerprint
        if (hasFaceEnrolled) {
          debugPrint('[LOGIN] Using face verification for clock-in');
          clockedIn = await _facilitatorFaceClockIn(
            facilitatorIdInt: facilitatorIdInt,
            facilitatorName: fullName.isNotEmpty ? fullName : facilitatorName,
          );
        } else {
          debugPrint('[LOGIN] Using fingerprint for clock-in');
          // Navigate to fingerprint page for clock-in (required daily)
          clockedIn = await Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (context) => FacilitatorFingerprintPage(
                    facilitatorId: facilitatorIdInt,
                    facilitatorName:
                        fullName.isNotEmpty ? fullName : facilitatorName,
                    isFirstTimeSetup: false,
                    requireClockIn: true, // Force clock-in mode
                  ),
                ),
              ) ??
              false;
        }

        if (!mounted) return;

        if (!clockedIn) {
          // User didn't clock in, stay on login page
          _showError('Clock-in is required to access the dashboard');
          return;
        }
      } else {
        // Already clocked in today, show confirmation
        final clockInTime = await dbHelper.getFacilitatorTodayClockIn(
          facilitatorIdInt,
        );
        debugPrint(
          '[LOGIN] Facilitator $facilitatorIdInt already clocked in at $clockInTime',
        );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Welcome back! Already clocked in at ${clockInTime ?? 'earlier'}',
              ),
              backgroundColor: Colors.green,
              duration: const Duration(seconds: 2),
            ),
          );
        }
      }

      // Proceed to dashboard
      debugPrint(
        '[LOGIN] Proceeding to dashboard for facilitator $facilitatorIdInt',
      );
      onSuccess();
    } catch (e) {
      debugPrint('[LOGIN] Error in facilitator login flow: $e');
      // If any error occurs, bypass fingerprint and go to dashboard
      debugPrint('[LOGIN] Error occurred, bypassing fingerprint features');
      onSuccess();
    }
  }

  // ── Gendac biometric clock-in for facilitator ───────────────────────────
  // Sends a ClockInRequest to the Gendac app for the facilitator, waits for
  // the result, and saves the clocking record locally on success.
  Future<bool> _facilitatorGendacClockIn({
    required int facilitatorIdInt,
    required String facilitatorName,
    required String facilitatorIdNumber,
  }) async {
    try {
      debugPrint('[FAC_GENDAC] Sending ClockIn intent to Gendac');

      final nameParts = facilitatorName.trim().split(' ');
      final firstName =
          nameParts.isNotEmpty ? nameParts.first : facilitatorName;
      final surname =
          nameParts.length > 1 ? nameParts.sublist(1).join(' ') : '';

      final sessionId = await GendacBridge.currentSessionId();

      final result = await GendacBridge.sendClockIn(
        sessionId: sessionId,
        requestType: GendacRequestType.clockIn,
        person: GendacPerson(
          idNumber: facilitatorIdNumber,
          name: firstName,
          surname: surname,
          personType: 'Facilitator',
        ),
        screen: 'login',
      );

      if (!result.success) {
        final reason = result.reason?.isNotEmpty == true
            ? result.reason!
            : 'Biometric verification failed — face did not match.';
        debugPrint('[FAC_GENDAC] Clock-in failed: $reason');
        if (mounted) {
          showDialog(
            context: context,
            builder: (_) => AlertDialog(
              title: const Row(children: [
                Icon(Icons.fingerprint, color: Colors.red),
                SizedBox(width: 8),
                Text('Clock-In Failed', style: TextStyle(color: Colors.red)),
              ]),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(facilitatorName,
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  Text(reason),
                ],
              ),
              actions: [
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.red,
                      foregroundColor: Colors.white),
                  onPressed: () => Navigator.pop(context),
                  child: const Text('OK'),
                ),
              ],
            ),
          );
        }
        return false;
      }

      // ✅ Save facilitator clock-in locally
      final saTime = DateTime.now().toUtc().add(const Duration(hours: 2));
      final dateStr = DateFormat('yyyy-MM-dd').format(saTime);
      final timeStr = DateFormat('HH:mm:ss').format(saTime);

      await dbHelper.insertFacilitatorClocking({
        'facilitator_id': facilitatorIdInt,
        'clock_date': dateStr,
        'clock_in_time': timeStr,
        'clocking_type': 'gendac_biometric',
        'synced': 0,
      });

      debugPrint('[FAC_GENDAC] Facilitator clocked in via Gendac at $timeStr');
      return true;
    } on TimeoutException {
      debugPrint('[FAC_GENDAC] Scan timed out');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Biometric scan timed out. Please try again.'),
          backgroundColor: Colors.orange,
        ));
      }
      return false;
    } catch (e) {
      debugPrint('[FAC_GENDAC] Error: $e');
      return false;
    }
  }

  // Handle facilitator face verification for clock-in
  // Navigate to comprehensive clock-in page with face verification, signature, and geofencing
  Future<bool> _facilitatorFaceClockIn({
    required int facilitatorIdInt,
    required String facilitatorName,
  }) async {
    try {
      debugPrint('[FAC_FACE_LOGIN] Navigating to face clock-in page');

      // Navigate to comprehensive clock-in page
      final result = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (context) => FacilitatorFaceClockInPage(
            facilitatorId: facilitatorIdInt,
            facilitatorName: facilitatorName,
          ),
        ),
      );

      // Result is true if clock-in completed successfully, false/null otherwise
      return result ?? false;
    } catch (e) {
      debugPrint('[FAC_FACE_LOGIN] Navigation error: $e');

      // Show error
      if (mounted) {
        showDialog(
          context: context,
          builder: (context) => AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.error_outline, color: Colors.red),
                SizedBox(width: 12),
                Text('Verification Error'),
              ],
            ),
            content: Text(e.toString().replaceFirst('Exception: ', '')),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('OK'),
              ),
            ],
          ),
        );
      }

      return false;
    }
  }

  // Check if ARPL assessor is already clocked in today
  Future<bool> _checkAssessorClockInStatus(String facilitatorId) async {
    try {
      final db = await dbHelper.database;
      final today = DateFormat('yyyy-MM-dd').format(DateTime.now());

      final result = await db.query(
        'facilitator_clocking',
        where: 'facilitator_id = ? AND clock_date = ?',
        whereArgs: [facilitatorId, today],
        limit: 1,
      );

      if (result.isEmpty) {
        // No clock-in record for today, need to prompt
        return true;
      }

      final record = result.first;
      final clockOutTime = record['clock_out_time'];

      // If clocked out, need to clock in again
      if (clockOutTime != null && clockOutTime.toString().isNotEmpty) {
        return true;
      }

      // Already clocked in and not clocked out
      return false;
    } catch (e) {
      debugPrint('[CLOCK_IN_CHECK] Error checking clock-in status: $e');
      // On error, show prompt to be safe
      return true;
    }
  }

  // Show clock-in prompt dialog for ARPL assessor
  Future<void> _showArplAssessorClockInPrompt({
    required BuildContext context,
    required String facilitatorId,
    required VoidCallback onComplete,
  }) async {
    bool isClocking = false;

    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Row(
            children: [
              Icon(Icons.access_time, color: const Color(0xFF006341)),
              const SizedBox(width: 12),
              const Text('Clock In Required'),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'You need to clock in before accessing the ARPL Assessor dashboard.',
                style: TextStyle(fontSize: 16),
              ),
              const SizedBox(height: 16),
              Text(
                'Assessor ID: $facilitatorId',
                style: TextStyle(
                  fontSize: 14,
                  color: Colors.grey[700],
                  fontWeight: FontWeight.w500,
                ),
              ),
              if (isClocking) ...[
                const SizedBox(height: 16),
                const Center(child: CircularProgressIndicator()),
                const SizedBox(height: 8),
                const Center(child: Text('Clocking in...')),
              ],
            ],
          ),
          actions: [
            if (!isClocking)
              TextButton(
                onPressed: () {
                  // Close dialog and go to dashboard anyway
                  Navigator.of(dialogContext).pop();
                  onComplete();
                },
                child: const Text('Skip'),
              ),
            if (!isClocking)
              ElevatedButton(
                onPressed: () async {
                  setState(() {
                    isClocking = true;
                  });

                  try {
                    // Perform clock-in
                    final now = DateTime.now();
                    final clockInTime = DateFormat(
                      'yyyy-MM-dd HH:mm:ss',
                    ).format(now);
                    final clockDate = DateFormat('yyyy-MM-dd').format(now);

                    // Save to local database
                    final db = await dbHelper.database;
                    await db.insert('facilitator_clocking', {
                      'facilitator_id': facilitatorId,
                      'clock_date': clockDate,
                      'clock_in_time': clockInTime,
                      'clock_out_time': null,
                      'synced': 0,
                    });

                    // Try to sync to server
                    if (!_isOffline) {
                      try {
                        final response = await http.post(
                          Uri.parse(AppConfig.facilitatorClockinUrl),
                          headers: {'Content-Type': 'application/json'},
                          body: jsonEncode({
                            'facilitator_id': facilitatorId,
                            'clockin_time': clockInTime,
                          }),
                        );

                        if (response.statusCode == 200) {
                          final data = jsonDecode(response.body);
                          if (data['status'] == 'success') {
                            // Mark as synced
                            await db.update(
                              'facilitator_clocking',
                              {'synced': 1},
                              where:
                                  'facilitator_id = ? AND clock_in_time = ? AND clock_out_time IS NULL',
                              whereArgs: [facilitatorId, clockInTime],
                            );
                          }
                        }
                      } catch (e) {
                        debugPrint(
                          '[CLOCK_IN] Server sync failed, saved offline: $e',
                        );
                      }
                    }

                    // Success - close dialog and proceed
                    if (dialogContext.mounted) {
                      Navigator.of(dialogContext).pop();
                    }

                    // Show success message
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('✓ Clocked in successfully'),
                          backgroundColor: Colors.green,
                          duration: Duration(seconds: 2),
                        ),
                      );
                    }

                    onComplete();
                  } catch (e) {
                    setState(() {
                      isClocking = false;
                    });

                    if (dialogContext.mounted) {
                      ScaffoldMessenger.of(dialogContext).showSnackBar(
                        SnackBar(
                          content: Text('Error clocking in: $e'),
                          backgroundColor: Colors.red,
                        ),
                      );
                    }
                  }
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF006341),
                  foregroundColor: Colors.white,
                ),
                child: const Text('Clock In Now'),
              ),
          ],
        ),
      ),
    );
  }

  void _showError(String message) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  void _showFacilitatorsList(List<Map<String, dynamic>> facilitators) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Available Facilitators'),
        content: SingleChildScrollView(
          child: Column(
            children: facilitators.map((facilitator) {
              return ListTile(
                title: Text(
                  '${facilitator['firstName']} ${facilitator['lastName']}',
                ),
                subtitle: Text('Password: ${facilitator['password']}'),
              );
            }).toList(),
          ),
        ),
        actions: <Widget>[
          TextButton(
            child: const Text('Close'),
            onPressed: () {
              Navigator.of(context).pop();
            },
          ),
        ],
      ),
    );
  }
}

// Custom painter for decorative dot patterns
class _CurvedLinesPainter extends CustomPainter {
  final Color color;
  final bool reverse;

  _CurvedLinesPainter({required this.color, this.reverse = false});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;

    // Create scattered dot pattern
    final dots = <Offset>[];

    if (reverse) {
      // Bottom-left dot pattern
      dots.addAll([
        Offset(size.width * 0.15, size.height * 0.75),
        Offset(size.width * 0.25, size.height * 0.70),
        Offset(size.width * 0.35, size.height * 0.80),
        Offset(size.width * 0.10, size.height * 0.85),
        Offset(size.width * 0.45, size.height * 0.75),
        Offset(size.width * 0.20, size.height * 0.90),
        Offset(size.width * 0.40, size.height * 0.65),
        Offset(size.width * 0.30, size.height * 0.85),
        Offset(size.width * 0.50, size.height * 0.80),
        Offset(size.width * 0.15, size.height * 0.95),
        Offset(size.width * 0.55, size.height * 0.70),
        Offset(size.width * 0.60, size.height * 0.85),
      ]);
    } else {
      // Top-right dot pattern
      dots.addAll([
        Offset(size.width * 0.70, size.height * 0.15),
        Offset(size.width * 0.60, size.height * 0.20),
        Offset(size.width * 0.80, size.height * 0.25),
        Offset(size.width * 0.75, size.height * 0.10),
        Offset(size.width * 0.50, size.height * 0.25),
        Offset(size.width * 0.85, size.height * 0.15),
        Offset(size.width * 0.65, size.height * 0.30),
        Offset(size.width * 0.90, size.height * 0.20),
        Offset(size.width * 0.55, size.height * 0.15),
        Offset(size.width * 0.70, size.height * 0.35),
        Offset(size.width * 0.95, size.height * 0.30),
        Offset(size.width * 0.60, size.height * 0.10),
      ]);
    }

    // Draw small dots
    for (final dot in dots) {
      canvas.drawCircle(dot, 2.5, paint);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
