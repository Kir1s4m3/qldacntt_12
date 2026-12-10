<?php
declare(strict_types=1);

/** HttpOnly cookie-based Kiosk device identity helper. */
final class KioskAuth
{
    public const COOKIE_NAME = 'photorain_kiosk';

    public static function generateToken(): string
    {
        return bin2hex(random_bytes(32));
    }

    public static function hashToken(string $rawToken): string
    {
        return hash('sha256', trim($rawToken));
    }

    public static function isValidRawToken(string $rawToken): bool
    {
        return preg_match('/^[0-9a-f]{64}$/iD', trim($rawToken)) === 1;
    }

    public static function readToken(): ?string
    {
        $token = $_COOKIE[self::COOKIE_NAME] ?? null;
        if (!is_string($token)) {
            return null;
        }
        $trimmed = trim($token);
        return self::isValidRawToken($trimmed) ? strtolower($trimmed) : null;
    }

    public static function cookiePath(): string
    {
        $script = str_replace('\\', '/', (string) ($_SERVER['SCRIPT_NAME'] ?? '/'));
        $apiPos = strpos($script, '/api/');
        if ($apiPos !== false) {
            return substr($script, 0, $apiPos + 1);
        }
        $dir = rtrim(dirname($script), '/');
        return $dir === '' ? '/' : $dir . '/';
    }

    public static function setCookie(string $rawToken): void
    {
        setcookie(self::COOKIE_NAME, strtolower(trim($rawToken)), [
            'expires' => time() + 86400 * 180,
            'path' => self::cookiePath(),
            'secure' => ServerSettings::isHttpsRequest(),
            'httponly' => true,
            'samesite' => 'Lax',
        ]);
    }

    public static function clearCookie(): void
    {
        setcookie(self::COOKIE_NAME, '', [
            'expires' => time() - 3600,
            'path' => self::cookiePath(),
            'secure' => ServerSettings::isHttpsRequest(),
            'httponly' => true,
            'samesite' => 'Lax',
        ]);
    }
}
