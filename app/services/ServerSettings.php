<?php
declare(strict_types=1);

final class ServerSettings
{
    private const KEYS = [
        'SUPABASE_URL',
        'SUPABASE_PUBLISHABLE_KEY',
        'SUPABASE_SECRET_KEY',
        'PHOTORAIN_MODE',
        'APP_URL',
        'VNPAY_TMN_CODE',
        'VNPAY_HASH_SECRET',
        'VNPAY_PAY_URL',
        'VNPAY_RETURN_URL',
        'VNPAY_IPN_URL',
        'VNPAY_EXPIRE_MINUTES',
    ];

    private const DEFAULTS = [
        'PHOTORAIN_MODE' => 'auth',
        'VNPAY_PAY_URL' => 'https://sandbox.vnpayment.vn/paymentv2/vpcpay.html',
        'VNPAY_EXPIRE_MINUTES' => '15',
    ];

    public static function load(string $path): array
    {
        $values = [];
        if (is_file($path)) {
            $values = @parse_ini_file($path, false, INI_SCANNER_RAW);
            if (!is_array($values)) {
                throw new RuntimeException('Cấu hình máy chủ không hợp lệ.');
            }
        }
        $settings = [];
        foreach (self::KEYS as $name) {
            $value = getenv($name);
            $raw = $value === false ? ($values[$name] ?? '') : $value;
            $trimmed = is_string($raw) ? trim($raw) : (string) $raw;
            $settings[$name] = $trimmed !== '' ? $trimmed : (self::DEFAULTS[$name] ?? '');
        }
        return $settings;
    }

    public static function isLocalLoopback(): bool
    {
        return in_array($_SERVER['REMOTE_ADDR'] ?? '', ['127.0.0.1', '::1'], true);
    }

    /**
     * Only true for direct local access on localhost without reverse-proxy / Ngrok headers.
     * Prevents PHOTORAIN_MODE=demo from ever leaking over a tunnel.
     */
    public static function isDirectLocalRequest(): bool
    {
        if (!self::isLocalLoopback()) {
            return false;
        }
        foreach (['HTTP_X_FORWARDED_FOR', 'HTTP_X_FORWARDED_HOST', 'HTTP_X_FORWARDED_PROTO', 'HTTP_FORWARDED'] as $header) {
            if (trim((string) ($_SERVER[$header] ?? '')) !== '') {
                return false;
            }
        }
        $host = trim((string) ($_SERVER['HTTP_HOST'] ?? ''));
        if ($host !== '' && !preg_match('/^(localhost|127\.0\.0\.1|\[::1\])(?::\d+)?$/iD', $host)) {
            return false;
        }
        return true;
    }

    public static function isHttpsRequest(): bool
    {
        if (isset($_SERVER['HTTPS']) && $_SERVER['HTTPS'] !== '' && $_SERVER['HTTPS'] !== 'off') {
            return true;
        }
        if ((self::isLocalLoopback() || getenv('RENDER') === 'true')
            && strtolower((string) ($_SERVER['HTTP_X_FORWARDED_PROTO'] ?? '')) === 'https') {
            return true;
        }
        return false;
    }

    public static function publicBaseUrl(array $settings): string
    {
        $configured = rtrim(trim((string) ($settings['APP_URL'] ?? '')), '/');
        if ($configured !== '' && preg_match('~^https?://~i', $configured)) {
            return $configured;
        }
        $scheme = self::isHttpsRequest() ? 'https' : 'http';
        $host = trim((string) ($_SERVER['HTTP_HOST'] ?? 'localhost'));
        $script = str_replace('\\', '/', (string) ($_SERVER['SCRIPT_NAME'] ?? '/'));
        $apiPos = strpos($script, '/api/');
        if ($apiPos !== false) {
            $basePath = rtrim(substr($script, 0, $apiPos), '/');
        } else {
            $basePath = rtrim(dirname($script), '/');
        }
        if ($basePath === '.' || $basePath === '/') {
            $basePath = '';
        }
        return $scheme . '://' . $host . $basePath;
    }
}
