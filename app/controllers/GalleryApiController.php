<?php
declare(strict_types=1);

/** Re-validating download endpoint for customer Gallery signed URLs. */
final class GalleryApiController
{
    public static function socialConsent(?SupabaseServiceClient $service = null): void
    {
        header('Cache-Control: no-store');
        header('Content-Type: application/json; charset=utf-8');
        if (($_SERVER['REQUEST_METHOD'] ?? '') !== 'POST') {
            http_response_code(405);
            echo '{"ok":false}';
            return;
        }
        $body = json_decode((string) file_get_contents('php://input'), true);
        $token = $body['token'] ?? null;
        if (!is_string($token) || !KioskAuth::isValidRawToken($token)) {
            http_response_code(403);
            echo '{"ok":false}';
            return;
        }
        try {
            $service ??= SupabaseServiceClient::fromEnvironment(ServerSettings::load(dirname(__DIR__, 2) . '/.env'));
            $result = $service->rpc('gallery_social_consent', [
                'p_token_hash' => KioskAuth::hashToken($token),
                'p_withdraw' => ($body['withdraw'] ?? false) === true,
            ]);
            if (empty($result['ok'])) http_response_code(403);
            echo json_encode(['ok'=>!empty($result['ok']), 'active'=>!empty($result['active'])]);
        } catch (Throwable $error) {
            http_response_code(503);
            echo '{"ok":false}';
        }
    }

    public static function download(
        ?array $settings = null,
        ?SupabaseServiceClient $service = null,
        ?SupabaseStorageClient $storage = null
    ): void {
        header('Cache-Control: no-store');
        header('Referrer-Policy: no-referrer');

        if (($_SERVER['REQUEST_METHOD'] ?? 'GET') !== 'GET') {
            http_response_code(405);
            echo 'Method not allowed';
            return;
        }

        $rawToken = trim((string) ($_GET['token'] ?? ''));
        $slot = trim((string) ($_GET['slot'] ?? 'final'));
        $wantJson = (($_GET['format'] ?? '') === 'json');

        if (!KioskAuth::isValidRawToken($rawToken) || !preg_match('/^(final|shot_[1-9]\d*)$/D', $slot)) {
            self::fail(403, 'invalid_token', 'Liên kết tải ảnh không hợp lệ.', $wantJson);
            return;
        }

        try {
            $settings ??= ServerSettings::load(dirname(__DIR__, 2) . '/.env');
            $service ??= SupabaseServiceClient::fromEnvironment($settings);
            $storage ??= SupabaseStorageClient::fromEnvironment($settings);

            $resolved = $service->rpc('gallery_resolve_token', [
                'p_token_hash' => KioskAuth::hashToken($rawToken),
            ]);
            $state = (string) ($resolved['state'] ?? 'invalid');
            if ($state !== 'ready') {
                $status = match ($state) {
                    'revoked', 'expired' => 410,
                    'incomplete' => 409,
                    default => 404,
                };
                self::fail($status, $state, 'Liên kết không khả dụng để tải ảnh lúc này.', $wantJson);
                return;
            }

            $targetFile = null;
            foreach ((array) ($resolved['files'] ?? []) as $file) {
                if (($file['slot'] ?? '') === $slot) {
                    $targetFile = $file;
                    break;
                }
            }
            if ($targetFile === null) {
                self::fail(403, 'slot_not_entitled', 'Ảnh này không thuộc quyền nhận của bộ ảnh.', $wantJson);
                return;
            }

            $objectPath = (string) $targetFile['object_path'];
            $check = $objectPath !== ''
                ? $storage->verifyObjectIntegrity(
                    $objectPath,
                    isset($targetFile['mime_type']) ? (string) $targetFile['mime_type'] : null,
                    isset($targetFile['byte_size']) ? (int) $targetFile['byte_size'] : null,
                    isset($targetFile['sha256']) ? (string) $targetFile['sha256'] : null,
                    true
                )
                : ['ok' => false, 'reason' => 'not_found'];
            if (!$check['ok']) {
                $service->rpc('kiosk_mark_media_missing', [
                    'p_collection_id' => (string) $resolved['collection_id'],
                    'p_slot' => $slot,
                ]);
                self::fail(404, 'object_missing', 'Tệp ảnh hiện không còn hoặc không khớp dữ liệu gốc trên Storage. Vui lòng liên hệ nhân viên để khôi phục.', $wantJson);
                return;
            }

            $ext = match ($targetFile['mime_type'] ?? '') {
                'image/png' => '.png',
                'image/webp' => '.webp',
                default => '.jpg',
            };
            $fileName = ($resolved['order_code'] ?? 'photo-rain') . '-' . $slot . $ext;
            $signedUrl = $storage->createSignedUrl($objectPath, 120, $fileName);

            if ($wantJson) {
                header('Content-Type: application/json; charset=utf-8');
                echo json_encode(['ok' => true, 'url' => $signedUrl], JSON_UNESCAPED_UNICODE | JSON_THROW_ON_ERROR);
                return;
            }
            header('Location: ' . $signedUrl, true, 302);
        } catch (Throwable $error) {
            self::fail(503, 'service_unavailable', 'Không thể tạo liên kết tải ảnh lúc này.', $wantJson);
        }
    }

    private static function fail(int $status, string $code, string $message, bool $wantJson): void
    {
        http_response_code($status);
        if ($wantJson) {
            header('Content-Type: application/json; charset=utf-8');
            echo json_encode(['ok' => false, 'error' => $code, 'message' => $message], JSON_UNESCAPED_UNICODE | JSON_THROW_ON_ERROR);
            return;
        }
        echo htmlspecialchars($message, ENT_QUOTES, 'UTF-8');
    }
}
