<?php
// Be Fierce predictor email alerts: sign-ups, the outgoing mail queue, and the admin sign-in.
// This folder is outside the web root.
declare(strict_types=1);

require_once __DIR__ . '/lib.php';

const SITE_URL = 'https://alerts.be-fierce.com';
const EMAIL_MAX = 254;
const SUBSCRIBER_TOTAL = 20000;   // Keeps the database well under its disk.
const PENDING_TOTAL = 2000;       // New sign-ups stop until people confirm or old requests expire.
const PENDING_DAYS = 7;           // Unconfirmed sign-ups are deleted after this.
const RESEND_SECONDS = 900;       // One confirmation email per address every 15 minutes.
const MAIL_PER_RUN = 100;         // Emails per 2-minute run of send-mail.ps1.
const MAIL_PER_DAY = 200;         // Match the mail account's daily quota. Raise it when AWS raises the quota.
const PREGAME_EARLIEST = 3660;    // Alerts are queued once kickoff is about 1 hour away...
const PREGAME_LATEST = 1800;      // ...and not at all if the server missed that time by more than 30 minutes.
const PREDICTOR_URL = 'https://be-fierce.com/nfl/';
const SESSION_SECONDS = 1800;     // Admins are signed out after 30 idle minutes.
const LOGIN_FAILURES = 5;         // Wrong passwords before the account is locked.
const LOCK_SECONDS = 900;
const SETUP_SECONDS = 259200;     // Setup links work for 72 hours, once.
const PASSWORD_MIN = 12;
const PASSWORD_MAX = 128;

function alerts_db(): void
{
    static $ready = false;
    if ($ready) {
        return;
    }
    $ready = true;
    $db = db();
    $db->exec("CREATE TABLE IF NOT EXISTS subscribers (
        id INTEGER PRIMARY KEY, email TEXT NOT NULL UNIQUE COLLATE NOCASE,
        status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'active', 'unsubscribed')),
        token TEXT NOT NULL UNIQUE, created_at INTEGER NOT NULL, requested_at INTEGER NOT NULL,
        confirmed_at INTEGER, unsubscribed_at INTEGER)");
    $db->exec('CREATE TABLE IF NOT EXISTS outbox (
        id INTEGER PRIMARY KEY, to_addr TEXT NOT NULL, subject TEXT NOT NULL, body TEXT NOT NULL,
        created_at INTEGER NOT NULL, sent_at INTEGER, tries INTEGER NOT NULL DEFAULT 0, error TEXT)');
    $db->exec('CREATE TABLE IF NOT EXISTS admins (
        id INTEGER PRIMARY KEY, email TEXT NOT NULL UNIQUE COLLATE NOCASE, name TEXT NOT NULL,
        pass_hash TEXT, setup_hash TEXT UNIQUE, setup_expires INTEGER,
        failures INTEGER NOT NULL DEFAULT 0, locked_until INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL, last_login INTEGER)');
    $db->exec('CREATE TABLE IF NOT EXISTS admin_sessions (id TEXT PRIMARY KEY, admin_id INTEGER NOT NULL, expires INTEGER NOT NULL)');
    $db->exec('CREATE TABLE IF NOT EXISTS admin_log (id INTEGER PRIMARY KEY, admin_id INTEGER, event TEXT NOT NULL, created_at INTEGER NOT NULL)');
    $db->exec('CREATE TABLE IF NOT EXISTS pregame_alerts (game_id TEXT PRIMARY KEY, kickoff INTEGER NOT NULL, queued_at INTEGER NOT NULL, recipients INTEGER NOT NULL)');
    // Added after the first release: emails that are useless after a time (kickoff) expire then.
    $columns = array_column($db->query('PRAGMA table_info(outbox)')->fetchAll(), 'name');
    if (!in_array('expires_at', $columns, true)) {
        $db->exec('ALTER TABLE outbox ADD COLUMN expires_at INTEGER');
    }
}

function h(string $text): string
{
    return htmlspecialchars($text, ENT_QUOTES | ENT_SUBSTITUTE, 'UTF-8');
}

function security_headers(): void
{
    header("Content-Security-Policy: default-src 'none'; style-src 'self'; img-src https://be-fierce.com; form-action 'self'; base-uri 'none'; frame-ancestors 'none'");
    header('X-Content-Type-Options: nosniff');
    header('Referrer-Policy: no-referrer');
    header('Cache-Control: no-store');
}

// CloudFront sets this to the visitor's address and port.
function visitor_address(): string
{
    $value = $_SERVER['HTTP_CLOUDFRONT_VIEWER_ADDRESS'] ?? '';
    $port = strrpos($value, ':');
    return $port ? substr($value, 0, $port) : ($_SERVER['REMOTE_ADDR'] ?? 'unknown');
}

function new_token(): string
{
    return bin2hex(random_bytes(32));
}

function valid_token(mixed $token): ?string
{
    return is_string($token) && preg_match('/^[0-9a-f]{64}$/', $token) === 1 ? $token : null;
}

function valid_email(mixed $email): ?string
{
    $email = clean($email, EMAIL_MAX);
    if ($email === null || filter_var($email, FILTER_VALIDATE_EMAIL) === false) {
        return null;
    }
    return strtolower($email);
}

// Show a@example.com as a***@example.com.
function mask_email(string $email): string
{
    [$user, $domain] = explode('@', $email, 2) + [1 => ''];
    return mb_substr($user, 0, 1) . '***@' . $domain;
}

function queue_mail(string $to, string $subject, string $body, ?int $expires = null): void
{
    query('INSERT INTO outbox (to_addr, subject, body, created_at, expires_at) VALUES (?, ?, ?, ?, ?)', [$to, $subject, $body, time(), $expires]);
}

// Each alert carries a personal unsubscribe link. It is the subscriber number plus a keyed code,
// so the database never needs to keep a usable link.
function stop_code(int $id): string
{
    return $id . '-' . substr(sign("stop:$id"), 0, 32);
}

function find_by_stop_code(mixed $code): ?array
{
    if (!is_string($code) || preg_match('/^([1-9][0-9]{0,9})-([0-9a-f]{32})$/', $code, $m) !== 1
        || !hash_equals(substr(sign("stop:{$m[1]}"), 0, 32), $m[2])) {
        return null;
    }
    alerts_db();
    $row = query('SELECT id, email, status FROM subscribers WHERE id = ?', [(int) $m[1]])->fetch();
    return $row ?: null;
}

function stop_alerts(mixed $code): string
{
    $row = find_by_stop_code($code);
    if (!$row) {
        return 'badlink';
    }
    query("UPDATE subscribers SET status = 'unsubscribed', unsubscribed_at = COALESCE(unsubscribed_at, ?) WHERE id = ?", [time(), $row['id']]);
    return 'removed';
}

// ---------- Pregame alerts ----------

// $games is the "upcoming" list from https://be-fierce.com/nfl/data.json. Games that kick off in
// about an hour get one email per kickoff time, sent to every confirmed subscriber, once.
function queue_pregame(array $games, ?int $now = null): array
{
    alerts_db();
    $now ??= time();
    $due = [];
    foreach ($games as $game) {
        $kickoff = is_array($game) ? strtotime((string) ($game['kickoff'] ?? '')) : false;
        $id = $game['game_id'] ?? null;
        $pick = $game['prediction'] ?? null;
        if (!$kickoff || !is_string($id) || preg_match('/^[0-9A-Za-z_]{5,40}$/', $id) !== 1 || !is_array($pick)) {
            continue;
        }
        $left = $kickoff - $now;
        if ($left > PREGAME_EARLIEST || $left < PREGAME_LATEST) {
            continue;
        }
        if (query('SELECT 1 FROM pregame_alerts WHERE game_id = ?', [$id])->fetchColumn()) {
            continue;
        }
        $due[$kickoff][] = $game;
    }
    $report = [];
    foreach ($due as $kickoff => $slot) {
        $subscribers = query("SELECT id, email FROM subscribers WHERE status = 'active' ORDER BY id")->fetchAll();
        [$subject, $text] = pregame_text($slot, $kickoff);
        db()->beginTransaction();
        foreach ($subscribers as $s) {
            queue_mail($s['email'], $subject, $text . "\n\nTo stop these emails: " . SITE_URL . '/alerts.php?stop=' . stop_code((int) $s['id']), $kickoff);
        }
        foreach ($slot as $game) {
            query('INSERT INTO pregame_alerts VALUES (?, ?, ?, ?)', [$game['game_id'], $kickoff, $now, count($subscribers)]);
        }
        db()->commit();
        $report[] = gmdate('Y-m-d H:i', $kickoff) . ' UTC: ' . count($slot) . ' game(s), ' . count($subscribers) . ' email(s)';
    }
    return $report;
}

function pregame_text(array $slot, int $kickoff): array
{
    $time = (new DateTimeImmutable("@$kickoff"))->setTimezone(new DateTimeZone('America/New_York'))->format('g:i A') . ' ET';
    $name = static fn (array $g, string $side): string => clean($g[$side . '_name'] ?? '', 60) ?? (clean($g[$side . '_team'] ?? '', 5) ?? '?');
    $lines = [];
    foreach ($slot as $g) {
        $p = $g['prediction'];
        $winnerCode = (string) ($p['predicted_winner'] ?? '');
        $winner = $winnerCode === ($g['home_team'] ?? null) ? $name($g, 'home') : ($winnerCode === ($g['away_team'] ?? null) ? $name($g, 'away') : null);
        $lines[] = $name($g, 'away') . ' at ' . $name($g, 'home');
        if ($winner !== null && is_numeric($p['win_probability'] ?? null)) {
            $chance = (int) round(100 * (float) $p['win_probability']);
            $label = clean($p['confidence'] ?? '', 20);
            $lines[] = "  Pick: $winner, $chance% chance to win" . ($label ? " ($label)" : '');
        } else {
            $lines[] = '  Pick: not available';
        }
        $score = $p['projected_score'] ?? null;
        if (is_array($score) && is_numeric($score['away'] ?? null) && is_numeric($score['home'] ?? null)) {
            $lines[] = '  Projected score: ' . (clean($g['away_team'] ?? '', 5) ?? 'Away') . ' ' . (int) round((float) $score['away'])
                . ', ' . (clean($g['home_team'] ?? '', 5) ?? 'Home') . ' ' . (int) round((float) $score['home']);
        }
        if (!empty($p['uncertain'])) {
            $lines[] = '  Note: this pick depends on who starts at quarterback.';
        }
        $lines[] = '';
    }
    $first = $slot[0];
    $subject = count($slot) === 1
        ? 'Kickoff in 1 hour: ' . (clean($first['away_team'] ?? '', 5) ?? 'Away') . ' at ' . (clean($first['home_team'] ?? '', 5) ?? 'Home')
        : 'Kickoff in 1 hour: ' . count($slot) . ' games';
    $text = implode("\n", array_merge(
        ["Be Fierce NFL Predictor final picks. Kickoff at $time.", ''],
        $lines,
        ['Full breakdown: ' . PREDICTOR_URL, '', 'Predictions are for entertainment only and are not betting advice.']
    ));
    return [$subject, $text];
}

// ---------- Sign-ups ----------

// Always returns 'check', so the page never shows whether an address is already on the list.
function subscribe(mixed $email, mixed $consent, string $address): string
{
    alerts_db();
    $email = valid_email($email);
    if ($email === null || $consent !== 'yes') {
        return 'invalid';
    }
    if (!within_limits('alert', $address)) {
        return 'limit';
    }
    $now = time();
    query("DELETE FROM subscribers WHERE status = 'pending' AND requested_at < CAST(? AS INTEGER)", [$now - PENDING_DAYS * 86400]);
    $row = query('SELECT id, status, requested_at FROM subscribers WHERE email = ?', [$email])->fetch();
    if ($row && ($row['status'] === 'active' || $now - (int) $row['requested_at'] < RESEND_SECONDS)) {
        return 'check';
    }
    $token = new_token();
    if ($row) {
        query("UPDATE subscribers SET status = 'pending', token = ?, requested_at = ? WHERE id = ?", [sign("alert:$token"), $now, $row['id']]);
    } else {
        $saved = query(
            "INSERT INTO subscribers (email, token, created_at, requested_at) SELECT ?, ?, ?, ?
             WHERE (SELECT COUNT(*) FROM subscribers WHERE status = 'pending') < CAST(? AS INTEGER)
             AND (SELECT COUNT(*) FROM subscribers) < CAST(? AS INTEGER)",
            [$email, sign("alert:$token"), $now, $now, PENDING_TOTAL, SUBSCRIBER_TOTAL]
        )->rowCount();
        if (!$saved) {
            return 'full';
        }
    }
    queue_mail($email, 'Confirm your Be Fierce NFL Predictor alerts', implode("\n", [
        'Someone asked to send Be Fierce NFL Predictor alerts to this address.',
        '',
        'To start them, open this link and press Confirm:',
        SITE_URL . '/alerts.php?confirm=' . $token,
        '',
        'If this was not you, ignore this email. Nothing will be sent unless you confirm.',
        '',
        'Be Fierce - be-fierce.com',
    ]));
    return 'check';
}

function find_subscriber(string $token): ?array
{
    alerts_db();
    $row = query('SELECT id, email, status FROM subscribers WHERE token = ?', [sign("alert:$token")])->fetch();
    return $row ?: null;
}

function confirm_subscriber(string $token): string
{
    $row = find_subscriber($token);
    if (!$row || $row['status'] === 'unsubscribed') {
        return 'badlink';
    }
    if ($row['status'] === 'pending') {
        query("UPDATE subscribers SET status = 'active', confirmed_at = ? WHERE id = ?", [time(), $row['id']]);
    }
    return 'confirmed';
}

function unsubscribe(string $token): string
{
    $row = find_subscriber($token);
    if (!$row) {
        return 'badlink';
    }
    query("UPDATE subscribers SET status = 'unsubscribed', unsubscribed_at = ? WHERE id = ?", [time(), $row['id']]);
    return 'removed';
}

// ---------- Admin accounts ----------

function admin_log(?int $admin, string $event): void
{
    query('INSERT INTO admin_log (admin_id, event, created_at) VALUES (?, ?, ?)', [$admin, $event, time()]);
}

// Creates the account, or sends a new setup link. The link is emailed, never printed.
function invite_admin(string $email, string $name): void
{
    alerts_db();
    $email = valid_email($email) ?? throw new InvalidArgumentException('Not a valid email address.');
    $name = clean($name, NAME_MAX) ?? throw new InvalidArgumentException('Not a valid name.');
    $token = new_token();
    query(
        'INSERT INTO admins (email, name, setup_hash, setup_expires, created_at) VALUES (?, ?, ?, ?, ?)
         ON CONFLICT (email) DO UPDATE SET name = excluded.name, setup_hash = excluded.setup_hash, setup_expires = excluded.setup_expires',
        [$email, $name, sign("setup:$token"), time() + SETUP_SECONDS, time()]
    );
    $id = (int) query('SELECT id FROM admins WHERE email = ?', [$email])->fetchColumn();
    admin_log($id, 'setup link sent');
    queue_mail($email, 'Set up your Be Fierce alerts admin account', implode("\n", [
        "Hello $name,",
        '',
        'An account was created for you on the Windows Server 2022 lab site so you can review',
        'sign-ups for the Be Fierce NFL Predictor email alerts.',
        '',
        'Choose your password here. The link works once and expires in 72 hours:',
        SITE_URL . '/admin.php?setup=' . $token,
        '',
        'After that, sign in at ' . SITE_URL . '/admin.php',
        '',
        'If you did not expect this email, you can ignore it.',
    ]));
}

function check_password(mixed $password, mixed $again, string $email): ?string
{
    if (!is_string($password) || !is_string($again) || !mb_check_encoding($password, 'UTF-8')) {
        return 'Enter your new password twice.';
    }
    if ($password !== $again) {
        return 'The two passwords do not match.';
    }
    $length = mb_strlen($password);
    if ($length < PASSWORD_MIN || $length > PASSWORD_MAX) {
        return 'Use ' . PASSWORD_MIN . ' to ' . PASSWORD_MAX . ' characters.';
    }
    $plain = strtolower(preg_replace('/[^a-z0-9]/i', '', $password));
    $user = strtolower(strstr($email, '@', true) ?: $email);
    if (str_contains($plain, $user) || preg_match('/password|shasta|befierce|qwerty|123456|letmein|welcome/', $plain)) {
        return 'Choose a password that does not contain your name, the site name or a common word.';
    }
    return null;
}

function finish_setup(mixed $token, mixed $password, mixed $again): array
{
    alerts_db();
    $token = valid_token($token);
    $admin = $token ? query('SELECT id, email FROM admins WHERE setup_hash = ? AND setup_expires > CAST(? AS INTEGER)', [sign("setup:$token"), time()])->fetch() : false;
    if (!$admin) {
        return ['error' => 'This setup link has expired or was already used. Ask the site owner for a new one.'];
    }
    $problem = check_password($password, $again, $admin['email']);
    if ($problem !== null) {
        return ['error' => $problem];
    }
    query('UPDATE admins SET pass_hash = ?, setup_hash = NULL, setup_expires = NULL, failures = 0, locked_until = 0 WHERE id = ?',
        [password_hash($password, PASSWORD_DEFAULT), $admin['id']]);
    admin_log((int) $admin['id'], 'password set');
    return ['admin' => (int) $admin['id']];
}

// Same message for every failure, so the form never shows which part was wrong.
function sign_in(mixed $email, mixed $password, string $address): array
{
    alerts_db();
    $fail = ['error' => 'That email and password did not match, or the account is locked. Try again in 15 minutes.'];
    $email = valid_email($email);
    if ($email === null || !is_string($password) || $password === '' || strlen($password) > 1024) {
        return $fail;
    }
    if (!within_limits('login', $address)) {
        return ['error' => 'Too many attempts. Please wait a few minutes and try again.'];
    }
    $admin = query('SELECT id, pass_hash, failures, locked_until FROM admins WHERE email = ?', [$email])->fetch();
    // Check a password even when there is no account, so both take the same time.
    $hash = $admin['pass_hash'] ?? password_hash(bin2hex(random_bytes(16)), PASSWORD_DEFAULT);
    $ok = password_verify($password, $hash);
    if (!$admin || $admin['pass_hash'] === null || (int) $admin['locked_until'] > time()) {
        return $fail;
    }
    if (!$ok) {
        $failures = (int) $admin['failures'] + 1;
        $locked = $failures >= LOGIN_FAILURES;
        query('UPDATE admins SET failures = ?, locked_until = ? WHERE id = ?',
            [$locked ? 0 : $failures, $locked ? time() + LOCK_SECONDS : 0, $admin['id']]);
        admin_log((int) $admin['id'], $locked ? 'locked after wrong passwords' : 'wrong password');
        return $fail;
    }
    if (password_needs_rehash($admin['pass_hash'], PASSWORD_DEFAULT)) {
        query('UPDATE admins SET pass_hash = ? WHERE id = ?', [password_hash($password, PASSWORD_DEFAULT), $admin['id']]);
    }
    query('UPDATE admins SET failures = 0, last_login = ? WHERE id = ?', [time(), $admin['id']]);
    admin_log((int) $admin['id'], 'signed in');
    return ['admin' => (int) $admin['id']];
}

function start_session(int $admin): string
{
    $session = new_token();
    query('DELETE FROM admin_sessions WHERE expires < CAST(? AS INTEGER) OR admin_id = ?', [time(), $admin]);
    query('INSERT INTO admin_sessions VALUES (?, ?, ?)', [sign("session:$session"), $admin, time() + SESSION_SECONDS]);
    return $session;
}

function current_admin(mixed $session): ?array
{
    alerts_db();
    $session = valid_token($session);
    if ($session === null) {
        return null;
    }
    $id = sign("session:$session");
    $admin = query('SELECT a.id, a.name, a.email, a.last_login FROM admin_sessions s JOIN admins a ON a.id = s.admin_id
                    WHERE s.id = ? AND s.expires > CAST(? AS INTEGER) AND a.pass_hash IS NOT NULL', [$id, time()])->fetch();
    if (!$admin) {
        return null;
    }
    query('UPDATE admin_sessions SET expires = ? WHERE id = ?', [time() + SESSION_SECONDS, $id]);
    return $admin;
}

function end_session(mixed $session): void
{
    if (($session = valid_token($session)) !== null) {
        query('DELETE FROM admin_sessions WHERE id = ?', [sign("session:$session")]);
    }
}
