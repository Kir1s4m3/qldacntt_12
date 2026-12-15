<?php
declare(strict_types=1);

/** JSON API controller for paired Photobooth kiosks (Phase 3). */
final class KioskApiController
{
    public static function pair(?array $settings = null, ?SupabaseServiceClient $service = null): void
    {
        if (($_SERVER['REQUEST_METHOD'] ?? 'GET') !== 'POST') {
            self::sendJson(405, ['ok' => false, 'error' => 'method_not_allowed']);
            return;
        }
        $body = self::readBody();
        if (($body['action'] ?? '') === 'unpair') {
            KioskAuth::clearCookie();
            self::sendJson(200, ['ok' => true, 'unpaired' => true]);
            return;
        }

        $rawToken = trim((string) ($body['token'] ?? ''));
        if (!KioskAuth::isValidRawToken($rawToken)) {
            self::sendJson(400, [
                'ok' => false,
                'error' => 'invalid_kiosk_token',
                'message' => 'Mã kích hoạt Kiosk không đúng định dạng (64 ký tự hex).',
            ]);
            return;
        }

        try {
            $service ??= SupabaseServiceClient::fromEnvironment($settings);
            $ctx = $service->rpc('kiosk_resolve_context', [
                'p_token_hash' => KioskAuth::hashToken($rawToken),
            ]);
            if (empty($ctx['ok'])) {
                self::sendJson(401, [
                    'ok' => false,
                    'error' => (string) ($ctx['error'] ?? 'kiosk_unpaired'),
                    'message' => 'Mã kích hoạt không hợp lệ hoặc đã bị thu hồi.',
                ]);
                return;
            }
            KioskAuth::setCookie($rawToken);
            self::sendJson(200, ['ok' => true, 'booth' => $ctx]);
        } catch (Throwable $error) {
            self::sendJson(503, [
                'ok' => false,
                'error' => 'service_unavailable',
                'message' => 'Không thể xác thực Kiosk với máy chủ.',
            ]);
        }
    }

    public static function catalog(?array $settings = null, ?SupabaseServiceClient $service = null): void
    {
        if (($_SERVER['REQUEST_METHOD'] ?? 'GET') !== 'GET') {
            self::sendJson(405, ['ok' => false, 'error' => 'method_not_allowed']);
            return;
        }
        $rawToken = KioskAuth::readToken();
        if ($rawToken === null) {
            self::sendJson(401, ['ok' => false, 'error' => 'kiosk_unpaired', 'message' => 'Máy chụp chưa được ghép đôi.']);
            return;
        }

        try {
            $service ??= SupabaseServiceClient::fromEnvironment($settings);
            $result = $service->rpc('kiosk_get_catalog', [
                'p_token_hash' => KioskAuth::hashToken($rawToken),
            ]);
            if (empty($result['ok'])) {
                self::sendJson(401, [
                    'ok' => false,
                    'error' => (string) ($result['error'] ?? 'kiosk_unpaired'),
                    'message' => 'Phiên ghép đôi Kiosk không còn hiệu lực.',
                ]);
                return;
            }
            self::sendJson(200, $result);
        } catch (Throwable $error) {
            self::sendJson(503, ['ok' => false, 'error' => 'service_unavailable', 'message' => 'Không tải được danh mục dịch vụ.']);
        }
    }

    public static function createOrder(
        ?array $settings = null,
        ?SupabaseServiceClient $service = null,
        ?VnpayService $vnpay = null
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

        $settings ??= ServerSettings::load(dirname(__DIR__, 2) . '/.env');
        $vnpay ??= VnpayService::fromSettings($settings);
        if (!$vnpay->isConfigured()) {
            self::sendJson(503, [
                'ok' => false,
                'error' => 'vnpay_not_configured',
                'message' => 'VNPay Sandbox chưa được cấu hình trên máy chủ.',
            ]);
            return;
        }

        $body = self::readBody();
        $filterCode = trim((string) ($body['filter_code'] ?? ''));
        $packageCode = trim((string) ($body['package_code'] ?? ''));
        $printCopies = filter_var($body['print_copies'] ?? null, FILTER_VALIDATE_INT);

        if ($filterCode === '' || $packageCode === '' || $printCopies === false) {
            self::sendJson(422, [
                'ok' => false,
                'error' => 'invalid_payload',
                'message' => 'Vui lòng chọn đầy đủ sắc ảnh, khung ảnh và số bản in hợp lệ.',
            ]);
            return;
        }

        $orderCode = self::generateOrderCode();
        $merchantRef = self::generateMerchantRef();

        try {
            $service ??= SupabaseServiceClient::fromEnvironment($settings);
            $res = $service->rpc('kiosk_create_order', [
                'p_token_hash' => KioskAuth::hashToken($rawToken),
                'p_filter_code' => $filterCode,
                'p_package_code' => $packageCode,
                'p_print_copies' => (int) $printCopies,
                'p_order_code' => $orderCode,
                'p_merchant_ref' => $merchantRef,
                'p_expire_minutes' => $vnpay->getExpireMinutes(),
            ]);

            if (empty($res['ok'])) {
                $err = (string) ($res['error'] ?? 'create_order_failed');
                $status = match ($err) {
                    'kiosk_unpaired', 'invalid_kiosk_token' => 401,
                    'branch_unavailable', 'booth_unavailable', 'booth_busy', 'booth_supplies_low', 'booth_device_unavailable', 'booth_has_blocking_incident' => 409,
                    default => 422,
                };
                self::sendJson($status, [
                    'ok' => false,
                    'error' => $err,
                    'message' => self::errorMessage($err, $res),
                ]);
                return;
            }

            $payment = $vnpay->buildPaymentUrl(
                (string) $res['merchant_reference'],
                (int) $res['amount_vnd'],
                'PhotoRain ' . $res['order_code'] . ' ' . ($res['booth_code'] ?? ''),
                self::clientIp(),
                null,
                $vnpay->getExpireMinutes()
            );

            self::sendJson(201, [
                'ok' => true,
                'order_code' => $res['order_code'],
                'merchant_reference' => $res['merchant_reference'],
                'amount_vnd' => (int) $res['amount_vnd'],
                'print_copies' => (int) $res['print_copies'],
                'expires_at' => $res['expires_at'] ?? $payment['expires_at'],
                'package_code' => $res['package_code'] ?? $packageCode,
                'package_name' => $res['package_name'] ?? '',
                'frame_code' => $res['frame_code'] ?? '',
                'filter_code' => $res['filter_code'] ?? $filterCode,
                'filter_name' => $res['filter_name'] ?? '',
                'booth_code' => $res['booth_code'] ?? '',
                'booth_name' => $res['booth_name'] ?? '',
                'branch_name' => $res['branch_name'] ?? '',
                'payment_url' => $payment['payment_url'],
                'vnpay_sandbox' => true,
            ]);
        } catch (Throwable $error) {
            self::sendJson(503, [
                'ok' => false,
                'error' => 'service_unavailable',
                'message' => 'Không thể tạo đơn thanh toán lúc này. Vui lòng thử lại hoặc báo nhân viên.',
            ]);
        }
    }

    public static function retryPayment(
        ?array $settings = null,
        ?SupabaseServiceClient $service = null,
        ?VnpayService $vnpay = null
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

        $settings ??= ServerSettings::load(dirname(__DIR__, 2) . '/.env');
        $vnpay ??= VnpayService::fromSettings($settings);
        if (!$vnpay->isConfigured()) {
            self::sendJson(503, ['ok' => false, 'error' => 'vnpay_not_configured', 'message' => 'VNPay Sandbox chưa được cấu hình.']);
            return;
        }

        $body = self::readBody();
        $orderCode = trim((string) ($body['order_code'] ?? ''));
        if ($orderCode === '') {
            self::sendJson(422, ['ok' => false, 'error' => 'missing_order_code', 'message' => 'Thiếu mã đơn hàng.']);
            return;
        }

        try {
            $service ??= SupabaseServiceClient::fromEnvironment($settings);
            $res = $service->rpc('kiosk_retry_payment', [
                'p_token_hash' => KioskAuth::hashToken($rawToken),
                'p_order_code' => $orderCode,
                'p_merchant_ref' => self::generateMerchantRef(),
                'p_expire_minutes' => $vnpay->getExpireMinutes(),
            ]);

            if (!empty($res['already_paid'])) {
                self::sendJson(200, [
                    'ok' => true,
                    'already_paid' => true,
                    'order_code' => $res['order_code'],
                    'amount_vnd' => (int) ($res['amount_vnd'] ?? 0),
                    'session' => empty($res['session_code']) ? null : [
                        'code' => $res['session_code'] ?? '',
                        'status' => $res['session_status'] ?? 'granted',
                        'collection_id' => $res['collection_id'] ?? null,
                        'required_files' => (int) ($res['required_files'] ?? 0),
                    ],
                ]);
                return;
            }

            if (empty($res['ok']) && ($res['error'] ?? '') === 'active_attempt_pending') {
                $expiresTs = strtotime((string) ($res['expires_at'] ?? '')) ?: (time() + 60);
                $remainingMins = max(1, min(15, (int) ceil(($expiresTs - time()) / 60)));
                $payment = $vnpay->buildPaymentUrl(
                    (string) $res['merchant_reference'],
                    (int) $res['amount_vnd'],
                    'PhotoRain ' . $orderCode,
                    self::clientIp(),
                    null,
                    $remainingMins
                );
                self::sendJson(200, [
                    'ok' => true,
                    'reused_pending' => true,
                    'order_code' => $res['order_code'],
                    'merchant_reference' => $res['merchant_reference'],
                    'amount_vnd' => (int) $res['amount_vnd'],
                    'expires_at' => $res['expires_at'],
                    'payment_url' => $payment['payment_url'],
                    'vnpay_sandbox' => true,
                ]);
                return;
            }

            if (empty($res['ok'])) {
                $err = (string) ($res['error'] ?? 'retry_failed');
                $status = match ($err) {
                    'kiosk_unpaired', 'invalid_kiosk_token' => 401,
                    'order_not_found' => 404,
                    'branch_unavailable', 'booth_unavailable', 'booth_busy', 'booth_supplies_low', 'booth_device_unavailable', 'booth_has_blocking_incident', 'order_cancelled' => 409,
                    default => 422,
                };
                self::sendJson($status, [
                    'ok' => false,
                    'error' => $err,
                    'message' => self::errorMessage($err, $res),
                ]);
                return;
            }

            $payment = $vnpay->buildPaymentUrl(
                (string) $res['merchant_reference'],
                (int) $res['amount_vnd'],
                'PhotoRain ' . $res['order_code'],
                self::clientIp(),
                null,
                $vnpay->getExpireMinutes()
            );

            self::sendJson(200, [
                'ok' => true,
                'already_paid' => false,
                'order_code' => $res['order_code'],
                'merchant_reference' => $res['merchant_reference'],
                'amount_vnd' => (int) $res['amount_vnd'],
                'expires_at' => $res['expires_at'] ?? $payment['expires_at'],
                'payment_url' => $payment['payment_url'],
                'vnpay_sandbox' => true,
            ]);
        } catch (Throwable $error) {
            self::sendJson(503, ['ok' => false, 'error' => 'service_unavailable', 'message' => 'Không thể tạo lại mã thanh toán.']);
        }
    }

    public static function orderStatus(?array $settings = null, ?SupabaseServiceClient $service = null): void
    {
        if (($_SERVER['REQUEST_METHOD'] ?? 'GET') !== 'GET') {
            self::sendJson(405, ['ok' => false, 'error' => 'method_not_allowed']);
            return;
        }
        $rawToken = KioskAuth::readToken();
        if ($rawToken === null) {
            self::sendJson(401, ['ok' => false, 'error' => 'kiosk_unpaired', 'message' => 'Máy chụp chưa được ghép đôi.']);
            return;
        }
        $orderCode = trim((string) ($_GET['order_code'] ?? ''));
        if ($orderCode === '') {
            self::sendJson(422, ['ok' => false, 'error' => 'missing_order_code', 'message' => 'Thiếu mã đơn hàng.']);
            return;
        }

        try {
            $service ??= SupabaseServiceClient::fromEnvironment($settings);
            $res = $service->rpc('kiosk_get_order_status', [
                'p_token_hash' => KioskAuth::hashToken($rawToken),
                'p_order_code' => $orderCode,
            ]);
            if (empty($res['ok'])) {
                $err = (string) ($res['error'] ?? 'order_not_found');
                $status = ($err === 'kiosk_unpaired' || $err === 'invalid_kiosk_token') ? 401 : 404;
                self::sendJson($status, ['ok' => false, 'error' => $err]);
                return;
            }
            self::sendJson(200, $res);
        } catch (Throwable $error) {
            self::sendJson(503, ['ok' => false, 'error' => 'service_unavailable']);
        }
    }

    public static function sessionState(?array $settings = null, ?SupabaseServiceClient $service = null): void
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
        $action = trim((string) ($body['action'] ?? ''));
        if ($sessionCode === '' || !in_array($action, ['start', 'syncing', 'complete'], true)) {
            self::sendJson(422, ['ok' => false, 'error' => 'invalid_payload']);
            return;
        }

        try {
            $service ??= SupabaseServiceClient::fromEnvironment($settings);
            $res = $service->rpc('kiosk_update_session_state', [
                'p_token_hash' => KioskAuth::hashToken($rawToken),
                'p_session_code' => $sessionCode,
                'p_action' => $action,
            ]);
            if (empty($res['ok'])) {
                $err = (string) ($res['error'] ?? 'session_error');
                $status = match ($err) {
                    'kiosk_unpaired', 'invalid_kiosk_token' => 401,
                    'order_not_paid' => 403,
                    'session_not_found' => 404,
                    default => 409,
                };
                self::sendJson($status, ['ok' => false, 'error' => $err]);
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

    private static function generateOrderCode(): string
    {
        return 'PR' . date('ymdHis') . strtoupper(bin2hex(random_bytes(2)));
    }

    private static function generateMerchantRef(): string
    {
        return 'PR' . time() . strtoupper(bin2hex(random_bytes(4)));
    }

    private static function clientIp(): string
    {
        $ip = (string) ($_SERVER['REMOTE_ADDR'] ?? '127.0.0.1');
        return filter_var($ip, FILTER_VALIDATE_IP) ? $ip : '127.0.0.1';
    }

    private static function errorMessage(string $code, array $res): string
    {
        return match ($code) {
            'branch_unavailable' => 'Cơ sở hiện đang tạm ngưng hoạt động.',
            'booth_unavailable' => 'Máy chụp hiện đang tạm ngưng hoặc bảo trì. Vui lòng liên hệ nhân viên.',
            'booth_busy' => 'Máy chụp đang có lượt chụp chưa hoàn tất. Vui lòng đợi hoặc báo nhân viên.',
            'booth_supplies_low' => 'Máy chụp hiện không đủ giấy hoặc mực in để phục vụ lượt mới. Vui lòng báo nhân viên.',
            'booth_device_unavailable' => 'Thiết bị máy ảnh hoặc máy in của buồng chụp đang bảo trì hoặc chưa sẵn sàng. Vui lòng báo nhân viên.',
            'booth_has_blocking_incident' => 'Máy chụp đang có sự cố nghiêm trọng chưa xử lý xong. Vui lòng báo nhân viên.',
            'invalid_filter' => 'Sắc ảnh bạn chọn hiện không khả dụng.',
            'invalid_package', 'price_not_configured' => 'Gói khung ảnh hiện chưa sẵn sàng.',
            'invalid_print_copies' => sprintf(
                'Số bản in phải từ %d đến %d bản.',
                (int) ($res['min'] ?? 2),
                (int) ($res['max'] ?? 8)
            ),
            'order_not_found' => 'Không tìm thấy đơn hàng trên máy chụp này.',
            'order_cancelled' => 'Đơn hàng đã bị hủy.',
            default => 'Không thể xử lý yêu cầu. Vui lòng thử lại.',
        };
    }
}
