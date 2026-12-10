<?php
// Command-line tool used by send-mail.ps1 and by the site owner. It cannot be opened from the web.
//   php outbox.php pregame <file>  Queue 1-hour pregame alerts from the predictor's "upcoming" games (JSON file).
//   php outbox.php export [daily]  Print waiting emails as JSON (up to the per-run limit and the daily quota).
//   php outbox.php done <id>       Mark an email as sent.
//   php outbox.php fail <id> <msg> Record a failed try. After 5 tries the email is skipped.
//   php outbox.php invite <email> <name>  Create an admin account and email its setup link.
declare(strict_types=1);

if (PHP_SAPI !== 'cli') {
    http_response_code(404);
    exit;
}
require __DIR__ . '/alerts.php';
alerts_db();

$command = $argv[1] ?? '';
$id = (int) ($argv[2] ?? 0);

switch ($command) {
    case 'export':
        $now = time();
        // Housekeeping: old sent mail, expired sessions and old sign-up requests.
        query('DELETE FROM outbox WHERE sent_at < CAST(? AS INTEGER)', [$now - 30 * 86400]);
        query('DELETE FROM admin_sessions WHERE expires < CAST(? AS INTEGER)', [$now]);
        query("DELETE FROM subscribers WHERE status = 'pending' AND requested_at < CAST(? AS INTEGER)", [$now - PENDING_DAYS * 86400]);
        // An alert that did not go out before kickoff is dropped, not sent late.
        query("UPDATE outbox SET tries = 5, error = 'expired' WHERE sent_at IS NULL AND tries < 5 AND expires_at < CAST(? AS INTEGER)", [$now]);
        $sent = (int) query('SELECT COUNT(*) FROM outbox WHERE sent_at > CAST(? AS INTEGER)', [$now - 86400])->fetchColumn();
        $rows = query('SELECT id, to_addr AS "to", subject, body FROM outbox WHERE sent_at IS NULL AND tries < 5 ORDER BY id LIMIT ?',
            [max(0, min(MAIL_PER_RUN, (int) ($argv[2] ?? MAIL_PER_DAY) - $sent))])->fetchAll();
        echo json_encode($rows, JSON_THROW_ON_ERROR | JSON_UNESCAPED_SLASHES);
        break;
    case 'pregame':
        // Windows PowerShell 5 writes UTF-8 with a byte-order mark, which JSON does not allow.
        $raw = preg_replace('/^\xEF\xBB\xBF/', '', (string) file_get_contents((string) ($argv[2] ?? '')));
        $data = json_decode($raw, true, 64, JSON_THROW_ON_ERROR);
        foreach (queue_pregame(is_array($data) ? $data : []) as $line) {
            echo "$line\n";
        }
        break;
    case 'done':
        query('UPDATE outbox SET sent_at = ?, error = NULL WHERE id = ?', [time(), $id]);
        break;
    case 'fail':
        query('UPDATE outbox SET tries = tries + 1, error = ? WHERE id = ?', [mb_substr((string) ($argv[3] ?? ''), 0, 300), $id]);
        break;
    case 'invite':
        invite_admin((string) ($argv[2] ?? ''), (string) ($argv[3] ?? ''));
        echo "Setup email queued.\n";
        break;
    default:
        fwrite(STDERR, "Usage: php outbox.php pregame <file>|export|done <id>|fail <id> <message>|invite <email> <name>\n");
        exit(2);
}
