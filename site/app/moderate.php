<?php
// Review guestbook messages. This works only from a command line on the server.
declare(strict_types=1);

if (PHP_SAPI !== 'cli') {
    http_response_code(404);
    exit;
}

require __DIR__ . '/lib.php';

$action = $argv[1] ?? 'list';
$id = filter_var($argv[2] ?? null, FILTER_VALIDATE_INT, ['options' => ['min_range' => 1]]);

if ($action === 'list') {
    $rows = query("SELECT id, name, body FROM messages WHERE status = 'pending' ORDER BY id LIMIT 50")->fetchAll();
    foreach ($rows as $row) {
        echo "[{$row['id']}] {$row['name']}: " . str_replace("\n", ' / ', $row['body']) . PHP_EOL;
    }
    echo count($rows) . ' waiting' . PHP_EOL;
} elseif (in_array($action, ['approve', 'reject'], true) && $id) {
    $status = $action === 'approve' ? 'approved' : 'rejected';
    $changed = query('UPDATE messages SET status = ? WHERE id = ?', [$status, $id])->rowCount();
    echo $changed ? "Message $id: $status" . PHP_EOL : "Message $id was not found" . PHP_EOL;
    exit($changed ? 0 : 1);
} else {
    echo 'Usage: php moderate.php list | approve ID | reject ID' . PHP_EOL;
    exit(2);
}
