<?php
declare(strict_types=1);

/**
 * Authenticated RBAC-protected download endpoint for private `media-library` assets.
 * Strictly isolated from `customer-photos`.
 */
final class MediaAssetController
{
    public static function download(
        ?array $settings = null,
        ?SupabaseClient $client = null,
        ?SupabaseStorageClient $storage = null
    ): void {
        header('Cache-Control: no-store');
        header('Referrer-Policy: no-referrer');

        if (($_SERVER['REQUEST_METHOD'] ?? 'GET') !== 'GET') {
            self::fail(405, 'method_not_allowed', 'Method not allowed');
            return;
        }

        try {
            $settings ??= $client ? [] : ServerSettings::load(dirname(__DIR__, 2) . '/.env');
            $secure = ServerSettings::isHttpsRequest();
            if (!$secure && !ServerSettings::isLocalLoopback()) {
                self::fail(403, 'https_required', 'HTTPS required');
                return;
            }

            if (session_status() === PHP_SESSION_NONE) {
                ini_set('session.use_strict_mode', '1');
                session_name('photorain_staff');
                session_set_cookie_params([
                    'path' => '/',
                    'httponly' => true,
                    'secure' => $secure,
                    'samesite' => 'Lax',
                ]);
                session_start();
            }

            if (empty($_SESSION['auth']['access_token'])) {
                self::fail(401, 'unauthenticated', 'Cần đăng nhập tài khoản nhân sự để tải tư liệu.');
                return;
            }

            $client ??= new SupabaseClient($settings['SUPABASE_URL'] ?? '', $settings['SUPABASE_PUBLISHABLE_KEY'] ?? '');
            $auth = $_SESSION['auth'];
            if (($auth['expires_at'] ?? 0) <= time() + 30) {
                $refreshed = $client->refresh((string) ($auth['refresh_token'] ?? ''));
                if (!empty($refreshed['access_token'])) {
                    $_SESSION['auth'] = [
                        'access_token' => $refreshed['access_token'],
                        'refresh_token' => $refreshed['refresh_token'] ?? $auth['refresh_token'],
                        'expires_at' => time() + (int) ($refreshed['expires_in'] ?? 3600),
                    ];
                }
            }
            $token = (string) $_SESSION['auth']['access_token'];

            $site = trim((string) ($_GET['branch'] ?? ''));
            $assetId = trim((string) ($_GET['asset_id'] ?? ''));
            if (!preg_match('/^[0-9a-f-]{36}$/iD', $site) || !preg_match('/^[0-9a-f-]{36}$/iD', $assetId)) {
                self::fail(422, 'invalid_params', 'Thiếu mã cơ sở hoặc mã tư liệu hợp lệ.');
                return;
            }

            $asset = $client->rpc('get_media_asset_download', $token, [
                'site' => $site,
                'p_asset_id' => $assetId,
            ]);
            if (empty($asset['ok']) || ($asset['bucket'] ?? '') !== SupabaseStorageClient::MEDIA_BUCKET) {
                self::fail(403, 'forbidden', 'Không có quyền truy cập tư liệu này.');
                return;
            }

            if (($asset['status'] ?? '') === 'deleting') {
                self::fail(409, 'asset_deleting', 'Tư liệu này đang được xử lý xóa khỏi hệ thống.');
                return;
            }

            $storage ??= SupabaseStorageClient::forMediaLibrary($settings);
            $objectPath = (string) ($asset['object_path'] ?? '');
            $integrity = $storage->verifyObjectIntegrity(
                $objectPath,
                isset($asset['mime_type']) ? (string) $asset['mime_type'] : null,
                isset($asset['byte_size']) ? (int) $asset['byte_size'] : null,
                isset($asset['sha256']) ? (string) $asset['sha256'] : null,
                true
            );
            if (empty($integrity['ok'])) {
                self::fail(404, 'object_missing', 'Tệp tư liệu chưa tồn tại hoặc không khớp trên Storage.');
                return;
            }

            $signedUrl = $storage->createSignedUrl(
                $objectPath,
                120,
                (string) ($asset['file_name'] ?? 'asset')
            );

            if (($_GET['format'] ?? '') === 'json') {
                header('Content-Type: application/json; charset=utf-8');
                echo json_encode(['ok' => true, 'url' => $signedUrl, 'file_name' => $asset['file_name']], JSON_UNESCAPED_UNICODE | JSON_THROW_ON_ERROR);
                return;
            }
            header('Location: ' . $signedUrl, true, 302);
        } catch (Throwable $error) {
            $status = str_contains($error->getMessage(), 'HTTP 403') || str_contains($error->getMessage(), 'Access denied') ? 403 : 403;
            self::fail($status, 'access_denied', 'Không thể truy cập tư liệu này.');
        }
    }

    private static function fail(int $status, string $code, string $message): void
    {
        http_response_code($status);
        if (($_GET['format'] ?? '') === 'json') {
            header('Content-Type: application/json; charset=utf-8');
            echo json_encode(['ok' => false, 'error' => $code, 'message' => $message], JSON_UNESCAPED_UNICODE | JSON_THROW_ON_ERROR);
            return;
        }
        echo htmlspecialchars($message, ENT_QUOTES, 'UTF-8');
    }
}
