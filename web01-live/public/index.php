<?php
declare(strict_types=1);

require dirname(__DIR__) . '/app/lib.php';

const COOKIE = '__Host-visitor';
const NOTICES = [
    'thanks' => 'Thank you! Your message will appear after it is reviewed.',
    'voted' => 'Your vote was counted.',
    'invalid' => 'Please check your entry and try again.',
    'expired' => 'The page expired. Please try again. Cookies must be turned on.',
    'limit' => 'Too many entries. Please wait a few minutes and try again.',
    'full' => 'The guestbook is not accepting new messages right now.',
    'closed' => 'The poll is full, so it cannot accept new voters.',
];

function h(string $text): string
{
    return htmlspecialchars($text, ENT_QUOTES | ENT_SUBSTITUTE, 'UTF-8');
}

function finish(string $notice): never
{
    header('Location: /?notice=' . $notice, true, 303);
    exit;
}

// CloudFront sets this to the visitor's address and port.
function visitor_address(): string
{
    $value = $_SERVER['HTTP_CLOUDFRONT_VIEWER_ADDRESS'] ?? '';
    $port = strrpos($value, ':');
    return $port ? substr($value, 0, $port) : ($_SERVER['REMOTE_ADDR'] ?? 'unknown');
}

header("Content-Security-Policy: default-src 'none'; style-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'");
header('X-Content-Type-Options: nosniff');
header('Referrer-Policy: no-referrer');
header('Cache-Control: no-store');

try {
    if (isset($_GET['health'])) {
        query('SELECT COUNT(*) FROM messages');
        header('Content-Type: text/plain; charset=utf-8');
        exit('ok');
    }

    $visitor = $_COOKIE[COOKIE] ?? '';
    $known = is_string($visitor) && preg_match('/^[0-9a-f]{32}$/', $visitor) === 1;

    if ($_SERVER['REQUEST_METHOD'] === 'POST') {
        $token = $_POST['token'] ?? '';
        if (!$known || !is_string($token) || !hash_equals(sign("form:$visitor"), $token)) {
            finish('expired');
        }
        // People cannot see this field, but many spam bots fill it in.
        if (($_POST['website'] ?? '') !== '') {
            finish('thanks');
        }
        if (($_POST['action'] ?? '') === 'vote') {
            finish(save_vote($visitor, $_POST['choice'] ?? null, visitor_address()));
        }
        finish(save_message($visitor, $_POST['name'] ?? null, $_POST['message'] ?? null, visitor_address()));
    }

    if (!$known) {
        $visitor = bin2hex(random_bytes(16));
        setcookie(COOKIE, $visitor, [
            'expires' => time() + 2592000, 'path' => '/', 'secure' => true, 'httponly' => true, 'samesite' => 'Strict',
        ]);
    }

    $token = sign("form:$visitor");
    $votes = query('SELECT choice, COUNT(*) FROM votes GROUP BY choice')->fetchAll(PDO::FETCH_KEY_PAIR);
    $messages = query("SELECT name, body, created_at FROM messages WHERE status = 'approved' ORDER BY id DESC LIMIT 50")->fetchAll();
} catch (Throwable $e) {
    error_log('Site error: ' . $e->getMessage());
    http_response_code(503);
    exit('The site is temporarily unavailable.');
}

$total = array_sum($votes);
$code = $_GET['notice'] ?? '';
$notice = is_string($code) ? (NOTICES[$code] ?? '') : '';
header('Content-Type: text/html; charset=utf-8');
?>
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="robots" content="noindex">
<title>Windows Server 2022 Lab</title>
<link rel="stylesheet" href="/style.css">
</head>
<body>
<main>
<header>
<p class="tag">PHP on IIS</p>
<h1>Windows Server 2022 Lab</h1>
<p>This is a student project. Vote in the poll or sign the guestbook.</p>
<p><a href="/alerts.php">Get Be Fierce NFL Predictor email alerts</a></p>
</header>
<?php if ($notice !== ''): ?>
<p class="notice" role="status"><?= h($notice) ?></p>
<?php endif ?>

<section aria-labelledby="poll">
<h2 id="poll">Which topic is most useful?</h2>
<form method="post" action="/">
<input type="hidden" name="token" value="<?= h($token) ?>">
<input type="hidden" name="action" value="vote">
<?php foreach (CHOICES as $key => $label): $count = (int) ($votes[$key] ?? 0); ?>
<label class="choice">
<input type="radio" name="choice" value="<?= h($key) ?>" required>
<span><?= h($label) ?></span>
<meter min="0" max="<?= max(1, $total) ?>" value="<?= $count ?>" aria-label="<?= h($label) ?> votes"></meter>
<span><?= $count ?></span>
</label>
<?php endforeach ?>
<button>Vote</button>
<p class="small"><?= $total ?> total. One vote per browser. You can change your vote.</p>
</form>
</section>

<section aria-labelledby="guestbook">
<h2 id="guestbook">Guestbook</h2>
<form method="post" action="/">
<input type="hidden" name="token" value="<?= h($token) ?>">
<input type="hidden" name="action" value="message">
<label>First name or nickname
<input name="name" maxlength="<?= NAME_MAX ?>" required autocomplete="off"></label>
<label>Message
<textarea name="message" maxlength="<?= MESSAGE_MAX ?>" rows="4" required></textarea></label>
<label class="extra" aria-hidden="true">Leave this blank
<input name="website" tabindex="-1" autocomplete="off"></label>
<button>Send for review</button>
<p class="small">Every message is reviewed before it appears. Do not include private information.</p>
</form>
<?php foreach ($messages as $message): ?>
<article>
<h3><?= h($message['name']) ?></h3>
<p><?= nl2br(h($message['body'])) ?></p>
<time datetime="<?= gmdate('Y-m-d', (int) $message['created_at']) ?>"><?= gmdate('F j, Y', (int) $message['created_at']) ?></time>
</article>
<?php endforeach ?>
<?php if (!$messages): ?>
<p>No messages yet.</p>
<?php endif ?>
</section>

<footer class="small">The site uses one cookie for voting and form security. Its database does not store IP
addresses. Votes and messages are kept when the lab is rebuilt.</footer>
</main>
</body>
</html>
