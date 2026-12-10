<?php
declare(strict_types=1);

require dirname(__DIR__) . '/app/alerts.php';

const COOKIE = '__Host-visitor';
const NOTICES = [
    'check' => 'Thanks! Check your inbox for a confirmation link. Alerts start only after you confirm.',
    'confirmed' => 'You are signed up. Be Fierce NFL Predictor alerts will come to your inbox.',
    'removed' => 'You are unsubscribed. You will not get any more alerts.',
    'badlink' => 'That link is no longer valid. You can sign up again below.',
    'invalid' => 'Please enter a valid email address and tick the box.',
    'expired' => 'The page expired. Please try again. Cookies must be turned on.',
    'limit' => 'Too many entries. Please wait a few minutes and try again.',
    'full' => 'Sign-ups are paused right now. Please try again later.',
];

function finish(string $notice): never
{
    header('Location: /alerts.php?notice=' . $notice, true, 303);
    exit;
}

security_headers();

try {
    alerts_db();
    $visitor = $_COOKIE[COOKIE] ?? '';
    $known = is_string($visitor) && preg_match('/^[0-9a-f]{32}$/', $visitor) === 1;

    if ($_SERVER['REQUEST_METHOD'] === 'POST') {
        $action = $_POST['action'] ?? '';
        if ($action === 'stop') {
            $code = $_POST['code'] ?? '';
            $token = $_POST['token'] ?? '';
            if (!is_string($code) || !is_string($token) || !hash_equals(sign("stop-form:$code"), $token)) {
                finish('badlink');
            }
            finish(stop_alerts($code));
        }
        // Confirm and unsubscribe links come from email, so they are checked against the link itself.
        if ($action === 'confirm' || $action === 'unsubscribe') {
            $link = valid_token($_POST['link'] ?? null);
            $token = $_POST['token'] ?? '';
            if ($link === null || !is_string($token) || !hash_equals(sign("$action:$link"), $token)) {
                finish('badlink');
            }
            finish($action === 'confirm' ? confirm_subscriber($link) : unsubscribe($link));
        }
        $token = $_POST['token'] ?? '';
        if (!$known || !is_string($token) || !hash_equals(sign("alerts:$visitor"), $token)) {
            finish('expired');
        }
        // People cannot see this field, but many spam bots fill it in.
        if (($_POST['website'] ?? '') !== '') {
            finish('check');
        }
        finish(subscribe($_POST['email'] ?? null, $_POST['consent'] ?? null, visitor_address()));
    }

    if (!$known) {
        $visitor = bin2hex(random_bytes(16));
        setcookie(COOKIE, $visitor, [
            'expires' => time() + 2592000, 'path' => '/', 'secure' => true, 'httponly' => true, 'samesite' => 'Strict',
        ]);
    }

    // A link from email shows a button first, so mail scanners that open links do not act on them.
    $step = null;
    foreach (['confirm', 'unsubscribe'] as $action) {
        $link = valid_token($_GET[$action] ?? null);
        if ($link !== null) {
            $step = find_subscriber($link) ? ['action' => $action, 'link' => $link, 'token' => sign("$action:$link")] : 'badlink';
            break;
        }
    }
    if ($step === null && isset($_GET['stop'])) {
        $code = $_GET['stop'];
        $step = find_by_stop_code($code) ? ['action' => 'stop', 'code' => $code, 'token' => sign("stop-form:$code")] : 'badlink';
    }
    $token = sign("alerts:$visitor");
} catch (Throwable $e) {
    error_log('Alerts error: ' . $e->getMessage());
    http_response_code(503);
    exit('The site is temporarily unavailable.');
}

$code = $step === 'badlink' ? 'badlink' : ($_GET['notice'] ?? '');
$notice = is_string($code) ? (NOTICES[$code] ?? '') : '';
header('Content-Type: text/html; charset=utf-8');
?>
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="robots" content="noindex">
<title>Be Fierce NFL Predictor alerts</title>
<link rel="stylesheet" href="/style.css">
<link rel="stylesheet" href="/alerts.css">
</head>
<body>
<main>
<header>
<p class="tag"><a href="https://be-fierce.com/">Be Fierce home</a> &middot; <a href="https://be-fierce.com/nfl/">NFL Predictor</a> &middot; <a href="https://be-fierce.com/nfl/method.html">How it works</a></p>
<h1>Be Fierce NFL Predictor alerts</h1>
<p>Get the final Be Fierce NFL picks by email one hour before each kickoff.</p>
</header>
<?php if ($notice !== ''): ?>
<p class="notice" role="status"><?= h($notice) ?></p>
<?php endif ?>

<?php if (is_array($step)): ?>
<section aria-labelledby="step">
<h2 id="step"><?= $step['action'] === 'confirm' ? 'Confirm your sign-up' : 'Unsubscribe' ?></h2>
<form method="post" action="/alerts.php">
<input type="hidden" name="action" value="<?= h($step['action']) ?>">
<?php if ($step['action'] === 'stop'): ?>
<input type="hidden" name="code" value="<?= h($step['code']) ?>">
<?php else: ?>
<input type="hidden" name="link" value="<?= h($step['link']) ?>">
<?php endif ?>
<input type="hidden" name="token" value="<?= h($step['token']) ?>">
<button><?= $step['action'] === 'confirm' ? 'Confirm' : 'Unsubscribe' ?></button>
</form>
</section>
<?php else: ?>
<section aria-labelledby="signup">
<h2 id="signup">Sign up</h2>
<form method="post" action="/alerts.php">
<input type="hidden" name="token" value="<?= h($token) ?>">
<label>Email address
<input type="email" name="email" maxlength="<?= EMAIL_MAX ?>" required autocomplete="email"></label>
<label class="choice consent"><input type="checkbox" name="consent" value="yes" required>
<span>Send me Be Fierce NFL Predictor alerts. I can unsubscribe at any time.</span></label>
<label class="extra" aria-hidden="true">Leave this blank
<input name="website" tabindex="-1" autocomplete="off"></label>
<button>Sign up</button>
<p class="small">We email you a link to confirm first. After that, emails come only one hour before kickoff,
one per kickoff time. Every alert has an unsubscribe link.
Predictions are for entertainment only.</p>
</form>
</section>
<?php endif ?>

<footer class="small"><a href="https://be-fierce.com/nfl/">Back to the NFL Predictor</a> &middot; <a href="/admin.php">Admin sign-in</a><br>Your email address is used only for these alerts and is never sold or shared.
Unconfirmed sign-ups are deleted after <?= PENDING_DAYS ?> days.</footer>
</main>
</body>
</html>
