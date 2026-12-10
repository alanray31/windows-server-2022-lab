<?php
declare(strict_types=1);

require dirname(__DIR__) . '/app/alerts.php';

const SESSION_COOKIE = '__Host-admin';
const FORM_COOKIE = '__Host-admin-form';

function cookie(string $name, string $value, int $seconds): void
{
    setcookie($name, $value, [
        'expires' => $seconds ? time() + $seconds : 1, 'path' => '/', 'secure' => true, 'httponly' => true, 'samesite' => 'Strict',
    ]);
}

function go(string $query = ''): never
{
    header('Location: /admin.php' . $query, true, 303);
    exit;
}

security_headers();
header('X-Frame-Options: DENY');

$error = '';
$admin = null;
try {
    alerts_db();
    $admin = current_admin($_COOKIE[SESSION_COOKIE] ?? null);

    // Forms shown before sign-in are tied to a random cookie, so other sites cannot submit them.
    $form = $_COOKIE[FORM_COOKIE] ?? '';
    if (!is_string($form) || preg_match('/^[0-9a-f]{64}$/', $form) !== 1) {
        $form = new_token();
        cookie(FORM_COOKIE, $form, 3600);
    }
    $formToken = sign("admin-form:$form");
    $sessionToken = $admin ? sign('admin-session:' . $_COOKIE[SESSION_COOKIE]) : '';

    if ($_SERVER['REQUEST_METHOD'] === 'POST') {
        $action = $_POST['action'] ?? '';
        $token = $_POST['token'] ?? '';
        $expected = $action === 'signout' ? $sessionToken : $formToken;
        if (!is_string($token) || $expected === '' || !hash_equals($expected, $token)) {
            go('?notice=expired');
        }
        if ($action === 'signout') {
            end_session($_COOKIE[SESSION_COOKIE] ?? null);
            cookie(SESSION_COOKIE, '', 0);
            go('?notice=signedout');
        }
        $result = $action === 'setup'
            ? finish_setup($_POST['setup'] ?? null, $_POST['password'] ?? null, $_POST['again'] ?? null)
            : sign_in($_POST['email'] ?? null, $_POST['password'] ?? null, visitor_address());
        if (isset($result['admin'])) {
            if ($admin) {
                end_session($_COOKIE[SESSION_COOKIE] ?? null);
            }
            cookie(SESSION_COOKIE, start_session($result['admin']), SESSION_SECONDS);
            cookie(FORM_COOKIE, '', 0);
            go();
        }
        $error = $result['error'];
        $setup = $action === 'setup' ? valid_token($_POST['setup'] ?? null) : null;
    } else {
        $setup = valid_token($_GET['setup'] ?? null);
    }

    if ($admin && $setup === null) {
        $counts = query('SELECT status, COUNT(*) FROM subscribers GROUP BY status')->fetchAll(PDO::FETCH_KEY_PAIR);
        $recent = query('SELECT email, status, created_at, confirmed_at, unsubscribed_at FROM subscribers ORDER BY id DESC LIMIT 100')->fetchAll();
        $queued = (int) query('SELECT COUNT(*) FROM outbox WHERE sent_at IS NULL AND tries < 5')->fetchColumn();
        $events = query('SELECT event, created_at FROM admin_log WHERE admin_id = ? ORDER BY id DESC LIMIT 10', [$admin['id']])->fetchAll();
    }
} catch (Throwable $e) {
    error_log('Admin error: ' . $e->getMessage());
    http_response_code(503);
    exit('The site is temporarily unavailable.');
}

$notices = ['expired' => 'The page expired. Please try again.', 'signedout' => 'You are signed out.'];
$code = $_GET['notice'] ?? '';
$notice = is_string($code) ? ($notices[$code] ?? '') : '';
$date = static fn (?int $t): string => $t ? gmdate('M j, Y', $t) : '';
header('Content-Type: text/html; charset=utf-8');
?>
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="robots" content="noindex">
<title>Alerts admin</title>
<link rel="stylesheet" href="/style.css">
<link rel="stylesheet" href="/alerts.css">
</head>
<body>
<main>
<header>
<p class="tag"><a href="/alerts.php">Email alerts</a> &middot; <a href="https://be-fierce.com/nfl/">NFL Predictor</a> &middot; <a href="https://be-fierce.com/">Be Fierce home</a></p>
<h1>Be Fierce alerts admin</h1>
</header>
<?php if ($notice !== ''): ?>
<p class="notice" role="status"><?= h($notice) ?></p>
<?php endif ?>
<?php if ($error !== ''): ?>
<p class="notice error" role="alert"><?= h($error) ?></p>
<?php endif ?>

<?php if ($setup !== null): ?>
<section aria-labelledby="setup">
<h2 id="setup">Choose your password</h2>
<form method="post" action="/admin.php">
<input type="hidden" name="token" value="<?= h($formToken) ?>">
<input type="hidden" name="action" value="setup">
<input type="hidden" name="setup" value="<?= h($setup) ?>">
<label>New password
<input type="password" name="password" minlength="<?= PASSWORD_MIN ?>" maxlength="<?= PASSWORD_MAX ?>" required autocomplete="new-password"></label>
<label>New password again
<input type="password" name="again" minlength="<?= PASSWORD_MIN ?>" maxlength="<?= PASSWORD_MAX ?>" required autocomplete="new-password"></label>
<button>Save password</button>
<p class="small">Use at least <?= PASSWORD_MIN ?> characters. A short phrase of unrelated words works well.</p>
</form>
</section>

<?php elseif ($admin): ?>
<section aria-labelledby="summary">
<h2 id="summary">Sign-ups</h2>
<p>Signed in as <?= h($admin['name']) ?>.</p>
<ul class="stats">
<li><strong><?= (int) ($counts['active'] ?? 0) ?></strong> confirmed</li>
<li><strong><?= (int) ($counts['pending'] ?? 0) ?></strong> waiting to confirm</li>
<li><strong><?= (int) ($counts['unsubscribed'] ?? 0) ?></strong> unsubscribed</li>
<li><strong><?= $queued ?></strong> emails waiting to send</li>
</ul>
<div class="scroll">
<table>
<caption class="small">Latest 100. Addresses are partly hidden to protect subscribers.</caption>
<thead><tr><th scope="col">Email</th><th scope="col">Status</th><th scope="col">Signed up</th><th scope="col">Confirmed</th><th scope="col">Unsubscribed</th></tr></thead>
<tbody>
<?php foreach ($recent as $row): ?>
<tr><td><?= h(mask_email($row['email'])) ?></td><td><?= h($row['status']) ?></td><td><?= $date((int) $row['created_at']) ?></td>
<td><?= $date($row['confirmed_at'] === null ? null : (int) $row['confirmed_at']) ?></td>
<td><?= $date($row['unsubscribed_at'] === null ? null : (int) $row['unsubscribed_at']) ?></td></tr>
<?php endforeach ?>
<?php if (!$recent): ?>
<tr><td colspan="5">No sign-ups yet.</td></tr>
<?php endif ?>
</tbody>
</table>
</div>
</section>
<section aria-labelledby="activity">
<h2 id="activity">Your recent account activity</h2>
<ul>
<?php foreach ($events as $event): ?>
<li><?= h($event['event']) ?> <time><?= gmdate('M j, Y H:i', (int) $event['created_at']) ?> UTC</time></li>
<?php endforeach ?>
</ul>
<form method="post" action="/admin.php">
<input type="hidden" name="token" value="<?= h($sessionToken) ?>">
<input type="hidden" name="action" value="signout">
<button>Sign out</button>
</form>
</section>

<?php else: ?>
<section aria-labelledby="signin">
<h2 id="signin">Sign in</h2>
<form method="post" action="/admin.php">
<input type="hidden" name="token" value="<?= h($formToken) ?>">
<input type="hidden" name="action" value="signin">
<label>Email address
<input type="email" name="email" maxlength="<?= EMAIL_MAX ?>" required autocomplete="username"></label>
<label>Password
<input type="password" name="password" maxlength="<?= PASSWORD_MAX ?>" required autocomplete="current-password"></label>
<button>Sign in</button>
<p class="small">The account locks for 15 minutes after <?= LOGIN_FAILURES ?> wrong passwords.
You are signed out after 30 minutes without activity.</p>
</form>
</section>
<?php endif ?>
</main>
</body>
</html>
