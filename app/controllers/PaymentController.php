<?php
declare(strict_types=1);

/** VNPay Sandbox server-to-server IPN and read-only customer Return URL handler. */
final class PaymentController
{
    public static function handleIpn(
        ?array $settings = null,
        ?SupabaseServiceClient $service = null,
        ?VnpayService $vnpay = null
    ): void {
        header('Content-Type: application/json; charset=utf-8');
        header('Cache-Control: no-store');

        if (($_SERVER['REQUEST_METHOD'] ?? 'GET') !== 'GET') {
            self::echoJson(405, ['RspCode' => '99', 'Message' => 'Method not allowed']);
            return;
        }

        try {
            $settings ??= ServerSettings::load(dirname(__DIR__, 2) . '/.env');
            $vnpay ??= VnpayService::fromSettings($settings);
            if (!$vnpay->isConfigured()) {
                self::echoJson(503, ['RspCode' => '99', 'Message' => 'Payment gateway not configured']);
                return;
            }
            $service ??= SupabaseServiceClient::fromEnvironment($settings);
        } catch (Throwable $error) {
            self::echoJson(503, ['RspCode' => '99', 'Message' => 'Service unavailable']);
            return;
        }

        $check = $vnpay->verifyCallback($_GET);

        if (!$check['valid_signature']) {
            self::logAnomaly($service, $check, 'invalid_signature', null, 'Chữ ký VNPay IPN không hợp lệ.');
            self::echoJson(200, ['RspCode' => '97', 'Message' => 'Invalid Signature']);
            return;
        }

        if (!$check['valid_tmn']) {
            self::logAnomaly($service, $check, 'tmn_mismatch', null, 'vnp_TmnCode không khớp với cấu hình cửa hàng.');
            self::echoJson(200, ['RspCode' => '97', 'Message' => 'Invalid Merchant']);
            return;
        }

        if ($check['merchant_ref'] === '') {
            self::echoJson(200, ['RspCode' => '01', 'Message' => 'Order not found']);
            return;
        }

        if (!$check['valid_amount']) {
            self::logAnomaly($service, $check, 'amount_mismatch', null, 'vnp_Amount không hợp lệ.');
            self::echoJson(200, ['RspCode' => '04', 'Message' => 'Invalid amount']);
            return;
        }

        try {
            $res = $service->rpc('process_vnpay_ipn', [
                'p_merchant_ref' => $check['merchant_ref'],
                'p_provider_ref' => $check['provider_ref'],
                'p_amount_vnd' => $check['amount_vnd'],
                'p_tmn_code' => $check['tmn_code'],
                'p_response_code' => $check['response_code'],
                'p_txn_status' => $check['transaction_status'],
                'p_bank_code' => $check['bank_code'],
                'p_pay_date' => $check['pay_date'],
            ]);
            self::echoJson(200, [
                'RspCode' => (string) ($res['rsp_code'] ?? '99'),
                'Message' => (string) ($res['message'] ?? 'Unknown error'),
            ]);
        } catch (Throwable $error) {
            self::echoJson(500, ['RspCode' => '99', 'Message' => 'Unknown error']);
        }
    }

    /**
     * Read-only return page for the customer's mobile browser after VNPay checkout.
     * Never updates payment status or issues photo sessions.
     */
    public static function handleReturn(
        ?array $settings = null,
        ?SupabaseServiceClient $service = null,
        ?VnpayService $vnpay = null,
        ?array $config = null
    ): void {
        header('Cache-Control: no-store');
        header('Referrer-Policy: no-referrer');
        $config ??= require dirname(__DIR__, 2) . '/config/config.php';

        $status = 'unverified';
        $message = 'Không xác minh được chữ ký phản hồi từ cổng thanh toán.';
        $view = [];

        try {
            $settings ??= ServerSettings::load(dirname(__DIR__, 2) . '/.env');
            $vnpay ??= VnpayService::fromSettings($settings);
            if (!$vnpay->isConfigured()) {
                $status = 'unavailable';
                $message = 'Cổng thanh toán chưa được cấu hình.';
            } else {
                $check = $vnpay->verifyCallback($_GET);
                if ($check['valid_signature'] && $check['valid_tmn'] && $check['merchant_ref'] !== '') {
                    $service ??= SupabaseServiceClient::fromEnvironment($settings);
                    $view = $service->rpc('get_payment_return_view', [
                        'p_merchant_ref' => $check['merchant_ref'],
                    ]);
                    if (empty($view['found'])) {
                        $status = 'not_found';
                        $message = 'Không tìm thấy giao dịch tương ứng trong hệ thống.';
                    } else {
                        $attemptStatus = (string) ($view['attempt_status'] ?? 'pending');
                        if ($attemptStatus === 'paid' && !empty($view['session_issued'])) {
                            $status = 'paid';
                            $message = 'Thanh toán thành công! Vui lòng quay lại máy Photobooth để bắt đầu chụp ảnh.';
                        } elseif ($attemptStatus === 'paid') {
                            $status = 'paid_reconcile';
                            $message = 'Giao dịch đã được ghi nhận. Vui lòng kiểm tra trên màn hình máy chụp hoặc liên hệ nhân viên.';
                        } elseif ($attemptStatus === 'failed') {
                            $status = 'failed';
                            $message = 'Giao dịch chưa thành công hoặc đã bị hủy. Bạn có thể chọn thanh toán lại trên màn hình máy chụp.';
                        } elseif ($attemptStatus === 'expired') {
                            $status = 'expired';
                            $message = 'Mã QR thanh toán đã hết hạn. Vui lòng tạo lại mã thanh toán trên máy chụp.';
                        } else {
                            $status = 'pending';
                            $message = 'Hệ thống đang chờ xác nhận IPN từ VNPay. Vui lòng giữ màn hình máy chụp trong vài giây.';
                        }
                    }
                }
            }
        } catch (Throwable $error) {
            $status = 'unavailable';
            $message = 'Chưa kiểm tra được trạng thái giao dịch lúc này. Vui lòng xem trên màn hình máy chụp.';
        }

        require dirname(__DIR__) . '/views/payment-return.php';
    }

    private static function logAnomaly(
        SupabaseServiceClient $service,
        array $check,
        string $type,
        ?int $expectedAmount,
        string $detail
    ): void {
        try {
            $service->rpc('record_payment_anomaly', [
                'p_merchant_ref' => $check['merchant_ref'],
                'p_provider_ref' => $check['provider_ref'],
                'p_anomaly_type' => $type,
                'p_expected_amount_vnd' => $expectedAmount,
                'p_received_amount_vnd' => $check['amount_vnd'],
                'p_provider_response_code' => $check['response_code'],
                'p_detail' => $detail,
            ]);
        } catch (Throwable $ignored) {
            // Best-effort logging must not crash the IPN response contract.
        }
    }

    private static function echoJson(int $httpCode, array $payload): void
    {
        http_response_code($httpCode);
        echo json_encode($payload, JSON_UNESCAPED_UNICODE | JSON_THROW_ON_ERROR);
    }
}
