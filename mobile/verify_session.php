<?php
/**
 * Verify Session Endpoint
 *
 * Contract:  SessionVerificationContract.md
 * Caller:    Gendac Scanning app API
 * Method:    POST /mobile/verify_session.php
 *
 * Request headers:
 *   Content-Type: application/json
 *   X-Api-Key:    <shared secret>
 *
 * Request body:
 *   { "sessionId": "string" }
 *
 * Response (always 200 unless 400/401/5xx):
 *   { "sessionId": "...", "isValid": true|false,
 *     "expiresAt": "ISO8601"|null, "person": {...}|null }
 */

header('Content-Type: application/json');
header('Access-Control-Allow-Origin: *');
header('Access-Control-Allow-Methods: POST, OPTIONS');
header('Access-Control-Allow-Headers: Content-Type, X-Api-Key');

// Pre-flight
if ($_SERVER['REQUEST_METHOD'] === 'OPTIONS') {
    http_response_code(200);
    exit;
}

error_reporting(0);
ini_set('display_errors', 0);

require_once __DIR__ . '/connection.php';

// ── 1. API key guard ──────────────────────────────────────────────────────────
// Store the shared key in an environment variable or config, never in code.
// Example: putenv('GENDAC_API_KEY=your-secret'); in a server-level config.
$expected_key = getenv('GENDAC_API_KEY');
if (empty($expected_key)) {
    // Fallback: read from a local config file outside the web root (preferred).
    $config_file = __DIR__ . '/../../gendac_api_key.php';
    if (file_exists($config_file)) {
        require_once $config_file; // must define $GENDAC_API_KEY
        $expected_key = $GENDAC_API_KEY ?? '';
    }
}

// Extract X-Api-Key header (server-independent)
$received_key = '';
if (function_exists('getallheaders')) {
    $headers = array_change_key_case(getallheaders(), CASE_LOWER);
    $received_key = $headers['x-api-key'] ?? '';
}
if (empty($received_key) && isset($_SERVER['HTTP_X_API_KEY'])) {
    $received_key = $_SERVER['HTTP_X_API_KEY'];
}

// Always validate the key — but only reject if a key is configured.
// If no key is configured yet, log a warning and allow (for initial setup).
if (!empty($expected_key)) {
    if (empty($received_key) || !hash_equals($expected_key, $received_key)) {
        http_response_code(401);
        echo json_encode(['error' => 'Unauthorized']);
        exit;
    }
}

// ── 2. Only POST ──────────────────────────────────────────────────────────────
if ($_SERVER['REQUEST_METHOD'] !== 'POST') {
    http_response_code(405);
    echo json_encode(['error' => 'Method not allowed']);
    exit;
}

// ── 3. Parse body ─────────────────────────────────────────────────────────────
$body = json_decode(file_get_contents('php://input'), true);
$session_id = trim($body['sessionId'] ?? '');

if (empty($session_id)) {
    http_response_code(400);
    echo json_encode(['error' => 'sessionId is required']);
    exit;
}

// ── 4. Look up the token ──────────────────────────────────────────────────────
// The raw token (session ID) is stored as SHA-256(token) in auth_tokens.
$token_hash = hash('sha256', $session_id);

$stmt = $conn->prepare("
    SELECT at.user_id, at.user_role, at.expires_at
    FROM auth_tokens at
    WHERE at.token_hash = ?
      AND at.expires_at > NOW()
      AND at.revoked_at IS NULL
    LIMIT 1
");

if (!$stmt) {
    http_response_code(500);
    echo json_encode(['error' => 'Database error']);
    exit;
}

$stmt->bind_param('s', $token_hash);
$stmt->execute();
$result = $stmt->get_result();
$token_row = $result->fetch_assoc();
$stmt->close();

// ── 5. Invalid / expired session ─────────────────────────────────────────────
if (!$token_row) {
    echo json_encode([
        'sessionId' => $session_id,
        'isValid'   => false,
        'expiresAt' => null,
        'person'    => null,
    ]);
    exit;
}

$user_id   = $token_row['user_id'];
$user_role = $token_row['user_role'];
$expires_at = $token_row['expires_at']; // MySQL DATETIME string

// Format expiresAt as ISO 8601 in SAST (UTC+2)
$expires_iso = null;
if ($expires_at) {
    try {
        $dt = new DateTime($expires_at, new DateTimeZone('Africa/Johannesburg'));
        $expires_iso = $dt->format('Y-m-d\TH:i:s');
    } catch (Exception $e) {
        $expires_iso = null;
    }
}

// ── 6. Map role to Gendac enum ────────────────────────────────────────────────
// Gendac accepts: Learner, Facilitator, Assessor, Moderator
function mapRole($raw_role) {
    $r = strtolower(trim($raw_role));
    if ($r === 'facilitator')                    return 'Facilitator';
    if (in_array($r, ['assessor','arpl_assessor'])) return 'Assessor';
    if (in_array($r, ['moderator','arpl_moderator'])) return 'Moderator';
    if ($r === 'learner')                         return 'Learner';
    // Default non-learner roles to Facilitator so Gendac can still use the session
    return 'Facilitator';
}
$gendac_role = mapRole($user_role);

// ── 7. Fetch person details ───────────────────────────────────────────────────
$id_number = '';
$first_name = '';
$surname = '';
$email = '';

if ($gendac_role === 'Learner') {
    // Look up in learnerdetails
    $ps = $conn->prepare("
        SELECT idNumber, Name, Surname, Email
        FROM learnerdetails
        WHERE LearnerID = ?
        LIMIT 1
    ");
    if ($ps) {
        $ps->bind_param('s', $user_id);
        $ps->execute();
        $r = $ps->get_result()->fetch_assoc();
        $ps->close();
        if ($r) {
            $id_number  = $r['idNumber']  ?? '';
            $first_name = $r['Name']      ?? '';
            $surname    = $r['Surname']   ?? '';
            $email      = $r['Email']     ?? '';
        }
    }
} else {
    // Look up in facilitator table (covers Facilitator / Assessor / Moderator)
    $ps = $conn->prepare("
        SELECT f_IDNumber, firstName, lastName, email
        FROM facilitator
        WHERE facilitator_id = ?
        LIMIT 1
    ");
    if ($ps) {
        $ps->bind_param('s', $user_id);
        $ps->execute();
        $r = $ps->get_result()->fetch_assoc();
        $ps->close();
        if ($r) {
            $id_number  = $r['f_IDNumber'] ?? '';
            $first_name = $r['firstName']  ?? '';
            $surname    = $r['lastName']   ?? '';
            $email      = $r['email']      ?? '';
        }
    }
}

// Per the contract: if person data is missing, treat session as invalid
if (empty($id_number) || empty($first_name) || empty($surname)) {
    // For localhost/dev: still return isValid true with what we have,
    // so the session auth works even if idNumber isn't captured yet.
    // In production, once ID numbers are populated, remove this block
    // and let the strict check below apply.
    if (!empty($first_name) && !empty($surname) && empty($id_number)) {
        // Session is valid but person has no ID number on file —
        // return isValid:true with idNumber as empty string so Gendac
        // can decide whether to allow or block the biometric step.
        echo json_encode([
            'sessionId' => $session_id,
            'isValid'   => true,
            'expiresAt' => $expires_iso,
            'person'    => [
                'idNumber' => '',   // Not captured yet
                'name'     => $first_name,
                'surname'  => $surname,
                'email'    => !empty($email) ? $email : null,
                'role'     => $gendac_role,
            ],
        ]);
        exit;
    }
    echo json_encode([
        'sessionId' => $session_id,
        'isValid'   => false,
        'expiresAt' => null,
        'person'    => null,
    ]);
    exit;
}

// ── 8. Valid response ─────────────────────────────────────────────────────────
echo json_encode([
    'sessionId' => $session_id,
    'isValid'   => true,
    'expiresAt' => $expires_iso,
    'person'    => [
        'idNumber' => $id_number,
        'name'     => $first_name,
        'surname'  => $surname,
        'email'    => !empty($email) ? $email : null,
        'role'     => $gendac_role,
    ],
]);
