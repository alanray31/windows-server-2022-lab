<?php
// Shared code for the website and the moderation tool. This folder is outside the web root.
declare(strict_types=1);

const CHOICES = ['ad' => 'Active Directory', 'dns' => 'DNS and DHCP', 'gpo' => 'Group Policy', 'ps' => 'PowerShell'];
const NAME_MAX = 40;
const MESSAGE_MAX = 500;
const VISITOR_LIMIT = 6;     // Posts and votes per visitor every 10 minutes.
const SITE_LIMIT = 300;      // Posts and votes for the whole site every hour.
const PENDING_LIMIT = 200;   // New messages stop until some are reviewed.

function data_dir(): string
{
    return getenv('LAB_DATA_DIR') ?: dirname(__DIR__) . DIRECTORY_SEPARATOR . 'data';
}

function db(): PDO
{
    static $db = null;
    if ($db === null) {
        $db = new PDO('sqlite:' . data_dir() . DIRECTORY_SEPARATOR . 'site.db', null, null, [
            PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION,
            PDO::ATTR_DEFAULT_FETCH_MODE => PDO::FETCH_ASSOC,
        ]);
        $db->exec('PRAGMA busy_timeout = 5000');
        $db->exec("CREATE TABLE IF NOT EXISTS messages (
            id INTEGER PRIMARY KEY, name TEXT NOT NULL, body TEXT NOT NULL,
            status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected')),
            created_at INTEGER NOT NULL)");
        $db->exec('CREATE TABLE IF NOT EXISTS votes (voter TEXT PRIMARY KEY, choice TEXT NOT NULL)');
        $db->exec('CREATE TABLE IF NOT EXISTS limits (name TEXT PRIMARY KEY, total INTEGER NOT NULL, expires INTEGER NOT NULL)');
        $db->exec('CREATE TABLE IF NOT EXISTS settings (name TEXT PRIMARY KEY, value TEXT NOT NULL)');
    }
    return $db;
}

function query(string $sql, array $values = []): PDOStatement
{
    $statement = db()->prepare($sql);
    $statement->execute($values);
    return $statement;
}

// The server creates this random key once. It is never in Git or Terraform.
function sign(string $text): string
{
    static $key = null;
    if ($key === null) {
        query("INSERT OR IGNORE INTO settings VALUES ('key', ?)", [bin2hex(random_bytes(32))]);
        $key = (string) query("SELECT value FROM settings WHERE name = 'key'")->fetchColumn();
    }
    return hash_hmac('sha256', $text, $key);
}

// Remove hidden and control characters. Return null if the text is empty, too long, or not valid.
function clean(mixed $text, int $max, bool $lines = false): ?string
{
    if (!is_string($text) || !mb_check_encoding($text, 'UTF-8')) {
        return null;
    }
    $text = str_replace(["\r\n", "\r"], "\n", $text);
    $text = preg_replace($lines ? '/[^\P{C}\n]/u' : '/\p{C}+/u', '', $text);
    $text = trim((string) $text);
    return $text === '' || mb_strlen($text) > $max ? null : $text;
}

function add_to_limit(string $name, int $seconds): int
{
    $window = intdiv(time(), $seconds);
    return (int) query(
        'INSERT INTO limits VALUES (?, 1, ?) ON CONFLICT (name) DO UPDATE SET total = total + 1 RETURNING total',
        ["$name:$window", ($window + 1) * $seconds]
    )->fetchColumn();
}

// The database stores a keyed code that changes each day, not the visitor's address.
function within_limits(string $address): bool
{
    query('DELETE FROM limits WHERE expires < ?', [time()]);
    $visitor = add_to_limit('visitor:' . sign(gmdate('Y-m-d') . $address), 600);
    return $visitor <= VISITOR_LIMIT && add_to_limit('site', 3600) <= SITE_LIMIT;
}

function save_vote(string $voter, mixed $choice): bool
{
    if (!is_string($choice) || !isset(CHOICES[$choice])) {
        return false;
    }
    query('INSERT INTO votes VALUES (?, ?) ON CONFLICT (voter) DO UPDATE SET choice = excluded.choice', [$voter, $choice]);
    return true;
}

// New messages are always pending. Only moderate.php can approve them.
function save_message(mixed $name, mixed $body): string
{
    $name = clean($name, NAME_MAX);
    $body = clean($body, MESSAGE_MAX, true);
    if ($name === null || $body === null) {
        return 'invalid';
    }
    // PDO sends values as text. Without CAST, SQLite would treat every count as under the limit.
    $saved = query(
        "INSERT INTO messages (name, body, created_at) SELECT ?, ?, ?
         WHERE (SELECT COUNT(*) FROM messages WHERE status = 'pending') < CAST(? AS INTEGER)",
        [$name, $body, time(), PENDING_LIMIT]
    )->rowCount();
    return $saved ? 'thanks' : 'full';
}
