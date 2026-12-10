<?php
declare(strict_types=1);

/** Kiosk photo capture, IndexedDB sync, Storage verification, and session recovery API. */
final class PhotoSyncController
{
    public static function activeSession(?array $settings = null, ?SupabaseServiceClient $service = null): void
    {
        if (($_SERVER['REQUEST_METHOD'] ?? 'GET') !== 'GET') {
            self::sendJson(405, ['ok' => false, 'error' => 'method_not_allowed']);
            return;
        }
        $rawToken = KioskAuth::readToken();
        if ($rawToken === null) {
            self::sendJson(401, ['ok' => false, 'error' => 'kiosk_unpaired']);
            return;
        }

        try {
            $service ??= SupabaseServiceClient::fromEnvironment($settings);
            $res = $service->rpc('kiosk_get_active_session', [
                'p_token_hash' => KioskAuth::hashToken($rawToken),
            ]);
            if (empty($res['ok'])) {
                self::sendJson(401, ['ok' => false, 'error' => (string) ($res['error'] ?? 'kiosk_unpaired')]);
                return;
            }
            self::sendJson(200, $res);
        } catch (Throwable $error) {
            self::sendJson(503, ['ok' => false, 'error' => 'service_unavailable']);
        }
    }

    public static function sessionProgress(?array $settings = null, ?SupabaseServiceClient $service = null): void
    {
        if (($_SERVER['REQUEST_METHOD'] ?? 'GET') !== 'GET') {
            self::sendJson(405, ['ok' => false, 'error' => 'method_not_allowed']);
            return;
        }
        $rawToken = KioskAuth::readToken();
        if ($rawToken === null) {
            self::sendJson(401, ['ok' => false, 'error' => 'kiosk_unpaired']);
            return;
        }
        $sessionCode = trim((string) ($_GET['session_code'] ?? ''));
        if ($sessionCode === '') {
            self::sendJson(422, ['ok' => false, 'error' => 'missing_session_code']);
            return;
        }

        try {
            $service ??= SupabaseServiceClient::fromEnvironment($settings);
            $res = $service->rpc('kiosk_get_session_progress', [
                'p_token_hash' => KioskAuth::hashToken($rawToken),
                'p_session_code' => $sessionCode,
            ]);
            if (empty($res['ok'])) {
                $err = (string) ($res['error'] ?? 'session_not_found');
                self::sendJson($err === 'kiosk_unpaired' ? 401 : 404, ['ok' => false, 'error' => $err]);
                return;
            }
            self::sendJson(200, $res);
        } catch (Throwable $error) {
            self::sendJson(503, ['ok' => false, 'error' => 'service_unavailable']);
        }
    }

    public static function uploadPhoto(
        ?array $settings = null,
        ?SupabaseServiceClient $service = null,
        ?SupabaseStorageClient $storage = null
    ): void {
        if (($_SERVER['REQUEST_METHOD'] ?? 'GET') !== 'POST') {
            self::sendJson(405, ['ok' => false, 'error' => 'method_not_allowed']);
            return;
        }
        $rawToken = KioskAuth::readToken();
        if ($rawToken === null) {
            self::sendJson(401, ['ok' => false, 'error' => 'kiosk_unpaired', 'message' => 'Máy chụp chưa được ghép đôi.']);
            return;
        }

        $sessionCode = trim((string) ($_POST['session_code'] ?? ''));
        $slot = trim((string) ($_POST['slot'] ?? ''));
        if ($sessionCode === '' || !preg_match('/^(final|shot_[1-9]\d*)$/D', $slot)) {
            self::sendJson(422, ['ok' => false, 'error' => 'invalid_upload_params', 'message' => 'Thiếu mã lượt hoặc vị trí ảnh hợp lệ.']);
            return;
        }

        $file = $_FILES['file'] ?? null;
        if (!is_array($file) || ($file['error'] ?? UPLOAD_ERR_NO_FILE) !== UPLOAD_ERR_OK || !is_string($file['tmp_name'] ?? null)) {
            self::sendJson(422, ['ok' => false, 'error' => 'missing_file', 'message' => 'Không nhận được tệp ảnh tải lên.']);
            return;
        }
        $binary = @file_get_contents($file['tmp_name']);
        if (!is_string($binary)) {
            self::sendJson(422, ['ok' => false, 'error' => 'unreadable_file', 'message' => 'Không đọc được dữ liệu ảnh.']);
            return;
        }

        try {
            $meta = PhotoValidator::validate($binary);
        } catch (InvalidArgumentException $error) {
            self::sendJson(422, ['ok' => false, 'error' => 'invalid_image', 'message' => $error->getMessage()]);
            return;
        }

        try {
            $settings ??= ServerSettings::load(dirname(__DIR__, 2) . '/.env');
            $service ??= SupabaseServiceClient::fromEnvironment($settings);
            $storage ??= SupabaseStorageClient::fromEnvironment($settings);
            $tokenHash = KioskAuth::hashToken($rawToken);

            $prepared = $service->rpc('kiosk_prepare_upload_slot', [
                'p_token_hash' => $tokenHash,
                'p_session_code' => $sessionCode,
                'p_slot' => $slot,
            ]);
            if (empty($prepared['ok'])) {
                $err = (string) ($prepared['error'] ?? 'upload_rejected');
                $status = match ($err) {
                    'kiosk_unpaired', 'invalid_kiosk_token' => 401,
                    'order_not_paid', 'slot_not_entitled' => 403,
                    'session_not_found' => 404,
                    default => 409,
                };
                self::sendJson($status, ['ok' => false, 'error' => $err, 'message' => self::errorMessage($err)]);
                return;
            }

            $objectPath = (string) $prepared['object_path'];
            $alreadyStoredSameHash = (($prepared['current_state'] ?? '') === 'stored')
                && (($prepared['current_sha256'] ?? '') === $meta['sha256']);

            $verified = $alreadyStoredSameHash ? $storage->verifyObject($objectPath) : null;
            if ($verified === null) {
                $storage->uploadObject($objectPath, $binary, $meta['mime_type']);
                $verified = $storage->verifyObject($objectPath);
                if ($verified === null) {
                    self::sendJson(502, [
                        'ok' => false,
                        'error' => 'storage_verification_failed',
                        'message' => 'Không xác minh được tệp trên Storage sau khi tải lên.',
                    ]);
                    return;
                }
            }

            $confirmed = $service->rpc('kiosk_confirm_media_upload', [
                'p_token_hash' => $tokenHash,
                'p_session_code' => $sessionCode,
                'p_slot' => $slot,
                'p_mime_type' => $meta['mime_type'],
                'p_byte_size' => $meta['byte_size'],
                'p_sha256' => $meta['sha256'],
            ]);
            if (empty($confirmed['ok'])) {
                self::sendJson(409, ['ok' => false, 'error' => (string) ($confirmed['error'] ?? 'confirm_failed')]);
                return;
            }
            self::sendJson(200, $confirmed);
        } catch (Throwable $error) {
            self::sendJson(503, [
                'ok' => false,
                'error' => 'storage_unavailable',
                'message' => 'Không thể đồng bộ ảnh lên máy chủ lúc này.',
            ]);
        }
    }

    public static function finalizeSession(?array $settings = null, ?SupabaseServiceClient $service = null): void
    {
        if (($_SERVER['REQUEST_METHOD'] ?? 'GET') !== 'POST') {
            self::sendJson(405, ['ok' => false, 'error' => 'method_not_allowed']);
            return;
        }
        $rawToken = KioskAuth::readToken();
        if ($rawToken === null) {
            self::sendJson(401, ['ok' => false, 'error' => 'kiosk_unpaired']);
            return;
        }

        $body = self::readBody();
        $sessionCode = trim((string) ($body['session_code'] ?? ''));
        if ($sessionCode === '') {
            self::sendJson(422, ['ok' => false, 'error' => 'missing_session_code']);
            return;
        }
        $frameColor = trim((string) ($body['frame_color'] ?? '#ffffff'));
        $caption = (string) ($body['caption'] ?? '');
        $queuePrint = array_key_exists('queue_print', $body) ? (bool) $body['queue_print'] : true;

        $downloadToken = KioskAuth::generateToken();
        $downloadTokenHash = KioskAuth::hashToken($downloadToken);

        try {
            $settings ??= ServerSettings::load(dirname(__DIR__, 2) . '/.env');
            $service ??= SupabaseServiceClient::fromEnvironment($settings);
            $res = $service->rpc('kiosk_finalize_session', [
                'p_token_hash' => KioskAuth::hashToken($rawToken),
                'p_session_code' => $sessionCode,
                'p_frame_color' => $frameColor,
                'p_caption' => $caption,
                'p_download_token_hash' => $downloadTokenHash,
                'p_queue_print' => $queuePrint,
            ]);
            if (empty($res['ok'])) {
                $err = (string) ($res['error'] ?? 'finalize_failed');
                $status = match ($err) {
                    'kiosk_unpaired', 'invalid_kiosk_token' => 401,
                    'order_not_paid' => 403,
                    'session_not_found' => 404,
                    default => 409,
                };
                self::sendJson($status, ['ok' => false, 'error' => $err]);
                return;
            }
            if (!empty($res['complete']) && !empty($res['link_issued'])) {
                $res['gallery_url'] = ServerSettings::publicBaseUrl($settings) . '/gallery.php?token=' . $downloadToken;
            }
            self::sendJson(200, $res);
        } catch (Throwable $error) {
            self::sendJson(503, ['ok' => false, 'error' => 'service_unavailable']);
        }
    }

    public static function handoffRecovery(?array $settings = null, ?SupabaseServiceClient $service = null): void
    {
        if (($_SERVER['REQUEST_METHOD'] ?? 'GET') !== 'POST') {
            self::sendJson(405, ['ok' => false, 'error' => 'method_not_allowed']);
            return;
        }
        $rawToken = KioskAuth::readToken();
        if ($rawToken === null) {
            self::sendJson(401, ['ok' => false, 'error' => 'kiosk_unpaired']);
            return;
        }
        $body = self::readBody();
        $sessionCode = trim((string) ($body['session_code'] ?? ''));
        $issue = trim((string) ($body['issue'] ?? 'awaiting_kiosk'));
        if ($sessionCode === '' || !in_array($issue, ['awaiting_kiosk', 'local_copy_lost'], true)) {
            self::sendJson(422, ['ok' => false, 'error' => 'invalid_payload']);
            return;
        }

        try {
            $service ??= SupabaseServiceClient::fromEnvironment($settings);
            $res = $service->rpc('kiosk_handoff_recovery', [
                'p_token_hash' => KioskAuth::hashToken($rawToken),
                'p_session_code' => $sessionCode,
                'p_issue' => $issue,
            ]);
            if (empty($res['ok'])) {
                $err = (string) ($res['error'] ?? 'handoff_failed');
                self::sendJson($err === 'kiosk_unpaired' ? 401 : 404, ['ok' => false, 'error' => $err]);
                return;
            }
            self::sendJson(200, $res);
        } catch (Throwable $error) {
            self::sendJson(503, ['ok' => false, 'error' => 'service_unavailable']);
        }
    }

    private static function readBody(): array
    {
        $raw = file_get_contents('php://input');
        if (is_string($raw) && trim($raw) !== '') {
            $decoded = json_decode($raw, true);
            if (is_array($decoded)) {
                return $decoded;
            }
        }
        return is_array($_POST) ? $_POST : [];
    }

    private static function sendJson(int $status, array $payload): void
    {
        http_response_code($status);
        header('Content-Type: application/json; charset=utf-8');
        header('Cache-Control: no-store');
        echo json_encode($payload, JSON_UNESCAPED_UNICODE | JSON_THROW_ON_ERROR);
    }

    private static function errorMessage(string $code): string
    {
        return match ($code) {
            'slot_not_entitled' => 'Vị trí ảnh này không thuộc gói dịch vụ đã mua.',
            'order_not_paid' => 'Đơn hàng chưa được xác nhận thanh toán.',
            'session_cancelled' => 'Lượt chụp đã bị hủy.',
            'session_not_found' => 'Không tìm thấy lượt chụp trên máy này.',
            default => 'Không thể đồng bộ ảnh. Vui lòng thử lại.',
        };
    }
}
