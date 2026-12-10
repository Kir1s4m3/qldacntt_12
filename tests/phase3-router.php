<?php
declare(strict_types=1);

if (PHP_SAPI !== 'cli-server') {
    http_response_code(404);
    exit;
}

require dirname(__DIR__) . '/app/bootstrap.php';

final class FixtureServiceClient extends SupabaseServiceClient
{
    private string $stateFile;

    public function __construct(string $stateFile)
    {
        parent::__construct('https://fixture.invalid', 'sb_secret_fixture_only');
        $this->stateFile = $stateFile;
    }

    protected function request(string $path, array $payload): array
    {
        $fn = basename($path);
        $state = $this->loadState();
        $res = $this->dispatch($fn, $payload, $state);
        $this->saveState($state);
        return $res;
    }

    private function loadState(): array
    {
        if (!is_file($this->stateFile)) {
            $init = [
                'tokens' => [
                    hash('sha256', str_repeat('a', 64)) => ['booth_id' => 'booth-a', 'booth_code' => 'K02', 'booth_name' => 'Máy chụp K02', 'branch_name' => 'Cơ sở thử nghiệm', 'operational_status' => 'ready'],
                    hash('sha256', str_repeat('b', 64)) => ['booth_id' => 'booth-b', 'booth_code' => 'K03', 'booth_name' => 'Máy chụp K03', 'branch_name' => 'Cơ sở thử nghiệm', 'operational_status' => 'ready'],
                ],
                'orders' => [],
                'attempts' => [],
                'sessions' => [],
                'anomalies' => [],
            ];
            file_put_contents($this->stateFile, json_encode($init, JSON_THROW_ON_ERROR));
        }
        return json_decode((string) file_get_contents($this->stateFile), true, 512, JSON_THROW_ON_ERROR);
    }

    private function saveState(array $state): void
    {
        file_put_contents($this->stateFile, json_encode($state, JSON_THROW_ON_ERROR));
    }

    private function dispatch(string $fn, array $p, array &$state): array
    {
        $tokenHash = (string) ($p['p_token_hash'] ?? '');
        $booth = $state['tokens'][$tokenHash] ?? null;

        if ($fn === 'kiosk_resolve_context') {
            if (!$booth) {
                return ['ok' => false, 'error' => 'kiosk_unpaired'];
            }
            return ['ok' => true] + $booth + ['has_active_session' => false];
        }

        if ($fn === 'kiosk_get_catalog') {
            if (!$booth) {
                return ['ok' => false, 'error' => 'kiosk_unpaired'];
            }
            return [
                'ok' => true,
                'booth' => $booth + ['has_active_session' => false],
                'filters' => [
                    ['id' => 'classic', 'code' => '01', 'name' => 'Classic', 'description' => 'Tự nhiên', 'filter' => 'none'],
                ],
                'packages' => [
                    ['id' => 'strip', 'package_code' => 'STRIP_4', 'frame_code' => 'strip', 'name' => 'Dải ảnh', 'description' => '4 khoảnh khắc', 'price' => 70000, 'included_copies' => 2, 'max_copies' => 8, 'extra_copy_price' => 20000, 'capture_count' => 4, 'deliver_shots' => true],
                    ['id' => 'grid', 'package_code' => 'GRID_4', 'frame_code' => 'grid', 'name' => 'Khung lớn', 'description' => '4 khoảnh khắc', 'price' => 100000, 'included_copies' => 2, 'max_copies' => 8, 'extra_copy_price' => 20000, 'capture_count' => 4, 'deliver_shots' => true],
                ],
            ];
        }

        if ($fn === 'kiosk_create_order') {
            if (!$booth) {
                return ['ok' => false, 'error' => 'kiosk_unpaired'];
            }
            $prices = ['STRIP_4' => 70000, 'strip' => 70000, 'GRID_4' => 100000, 'grid' => 100000];
            $pkg = (string) ($p['p_package_code'] ?? '');
            $copies = (int) ($p['p_print_copies'] ?? 0);
            if (!isset($prices[$pkg])) {
                return ['ok' => false, 'error' => 'invalid_package'];
            }
            if ($copies < 2 || $copies > 8) {
                return ['ok' => false, 'error' => 'invalid_print_copies', 'min' => 2, 'max' => 8];
            }
            $amount = $prices[$pkg] + max(0, $copies - 2) * 20000;
            $orderCode = (string) $p['p_order_code'];
            $merchantRef = (string) $p['p_merchant_ref'];
            $expiresAt = gmdate(DateTimeInterface::ATOM, time() + 900);

            $state['orders'][$orderCode] = [
                'order_code' => $orderCode,
                'booth_id' => $booth['booth_id'],
                'booth_code' => $booth['booth_code'],
                'booth_name' => $booth['booth_name'],
                'branch_name' => $booth['branch_name'],
                'amount_vnd' => $amount,
                'print_copies' => $copies,
                'status' => 'pending_payment',
                'package_name' => $pkg === 'GRID_4' ? 'Khung lớn' : 'Dải ảnh',
                'filter_name' => 'Classic',
                'expires_at' => $expiresAt,
            ];
            $state['attempts'][$merchantRef] = [
                'order_code' => $orderCode,
                'merchant_reference' => $merchantRef,
                'amount_vnd' => $amount,
                'status' => 'pending',
                'expires_at' => $expiresAt,
                'provider_response_code' => null,
            ];
            return [
                'ok' => true,
                'order_code' => $orderCode,
                'merchant_reference' => $merchantRef,
                'amount_vnd' => $amount,
                'print_copies' => $copies,
                'expires_at' => $expiresAt,
                'package_code' => $pkg,
                'package_name' => $state['orders'][$orderCode]['package_name'],
                'frame_code' => 'grid',
                'filter_code' => (string) $p['p_filter_code'],
                'filter_name' => 'Classic',
                'booth_code' => $booth['booth_code'],
                'booth_name' => $booth['booth_name'],
                'branch_name' => $booth['branch_name'],
            ];
        }

        if ($fn === 'kiosk_retry_payment') {
            if (!$booth) {
                return ['ok' => false, 'error' => 'kiosk_unpaired'];
            }
            $orderCode = (string) $p['p_order_code'];
            $order = $state['orders'][$orderCode] ?? null;
            if (!$order || $order['booth_id'] !== $booth['booth_id']) {
                return ['ok' => false, 'error' => 'order_not_found'];
            }
            if ($order['status'] === 'paid') {
                $sess = $state['sessions'][$orderCode];
                return ['ok' => true, 'already_paid' => true, 'order_code' => $orderCode, 'amount_vnd' => $order['amount_vnd'], 'session_code' => $sess['code'], 'session_status' => $sess['status'], 'collection_id' => 'col-1', 'required_files' => 5];
            }
            $merchantRef = (string) $p['p_merchant_ref'];
            $expiresAt = gmdate(DateTimeInterface::ATOM, time() + 900);
            $state['attempts'][$merchantRef] = [
                'order_code' => $orderCode,
                'merchant_reference' => $merchantRef,
                'amount_vnd' => $order['amount_vnd'],
                'status' => 'pending',
                'expires_at' => $expiresAt,
                'provider_response_code' => null,
            ];
            return [
                'ok' => true,
                'already_paid' => false,
                'order_code' => $orderCode,
                'merchant_reference' => $merchantRef,
                'amount_vnd' => $order['amount_vnd'],
                'expires_at' => $expiresAt,
            ];
        }

        if ($fn === 'kiosk_get_order_status') {
            if (!$booth) {
                return ['ok' => false, 'error' => 'kiosk_unpaired'];
            }
            $orderCode = (string) $p['p_order_code'];
            $order = $state['orders'][$orderCode] ?? null;
            if (!$order || $order['booth_id'] !== $booth['booth_id']) {
                return ['ok' => false, 'error' => 'order_not_found'];
            }
            $latestAtt = null;
            foreach ($state['attempts'] as $att) {
                if ($att['order_code'] === $orderCode) {
                    $latestAtt = $att;
                }
            }
            $sess = $state['sessions'][$orderCode] ?? null;
            return [
                'ok' => true,
                'order_code' => $orderCode,
                'order_status' => $order['status'],
                'amount_vnd' => $order['amount_vnd'],
                'print_copies' => $order['print_copies'],
                'reconciliation_required' => false,
                'attempt' => $latestAtt,
                'session' => $sess,
            ];
        }

        if ($fn === 'kiosk_update_session_state') {
            if (!$booth) {
                return ['ok' => false, 'error' => 'kiosk_unpaired'];
            }
            $sessCode = (string) $p['p_session_code'];
            $action = (string) $p['p_action'];
            foreach ($state['sessions'] as $orderCode => &$sess) {
                if ($sess['code'] === $sessCode && $sess['booth_id'] === $booth['booth_id']) {
                    $sess['status'] = $action === 'start' ? 'capturing' : 'completed';
                    return ['ok' => true, 'session_code' => $sessCode, 'status' => $sess['status']];
                }
            }
            return ['ok' => false, 'error' => 'session_not_found'];
        }

        if ($fn === 'process_vnpay_ipn') {
            $ref = (string) $p['p_merchant_ref'];
            if (!isset($state['attempts'][$ref])) {
                return ['rsp_code' => '01', 'message' => 'Order not found'];
            }
            $att = &$state['attempts'][$ref];
            $orderCode = $att['order_code'];
            $order = &$state['orders'][$orderCode];
            if ((int) $p['p_amount_vnd'] !== (int) $att['amount_vnd']) {
                return ['rsp_code' => '04', 'message' => 'Invalid amount'];
            }
            if ($att['status'] !== 'pending') {
                return ['rsp_code' => '02', 'message' => 'Order already confirmed'];
            }
            $isPaid = ($p['p_response_code'] === '00' && $p['p_txn_status'] === '00');
            if ($isPaid) {
                $att['status'] = 'paid';
                $att['provider_response_code'] = '00';
                $order['status'] = 'paid';
                if (!isset($state['sessions'][$orderCode])) {
                    $state['sessions'][$orderCode] = [
                        'code' => 'SS-FIXTURE-' . count($state['sessions']),
                        'booth_id' => $order['booth_id'],
                        'status' => 'granted',
                        'collection_id' => 'col-fixture-1',
                        'required_files' => 5,
                    ];
                }
                return ['rsp_code' => '00', 'message' => 'Confirm Success', 'session_code' => $state['sessions'][$orderCode]['code']];
            }
            $att['status'] = 'failed';
            $att['provider_response_code'] = (string) $p['p_response_code'];
            return ['rsp_code' => '00', 'message' => 'Confirm Success'];
        }

        if ($fn === 'record_payment_anomaly') {
            $state['anomalies'][] = $p;
            return [];
        }

        if ($fn === 'get_payment_return_view') {
            $ref = (string) $p['p_merchant_ref'];
            $att = $state['attempts'][$ref] ?? null;
            if (!$att) {
                return ['found' => false];
            }
            $order = $state['orders'][$att['order_code']];
            return [
                'found' => true,
                'order_code' => $order['order_code'],
                'order_status' => $order['status'],
                'attempt_status' => $att['status'],
                'amount_vnd' => $att['amount_vnd'],
                'booth_name' => $order['booth_name'],
                'branch_name' => $order['branch_name'],
                'session_issued' => isset($state['sessions'][$order['order_code']]),
            ];
        }

        throw new RuntimeException('Unexpected fixture RPC: ' . $fn);
    }
}

$settings = [
    'PHOTORAIN_MODE' => 'auth',
    'VNPAY_TMN_CODE' => 'PHOTORAIN',
    'VNPAY_HASH_SECRET' => 'TESTVNPAYSECRETKEY1234567890',
    'VNPAY_PAY_URL' => 'https://sandbox.vnpayment.vn/paymentv2/vpcpay.html',
    'VNPAY_RETURN_URL' => 'http://127.0.0.1/payment-return.php',
    'VNPAY_EXPIRE_MINUTES' => '15',
];
$service = new FixtureServiceClient((string) getenv('PHASE3_TEST_STATE'));
$vnpay = VnpayService::fromSettings($settings);
$path = parse_url($_SERVER['REQUEST_URI'], PHP_URL_PATH);

if (str_starts_with($path, '/assets/')) {
    $file = dirname(__DIR__) . '/public' . $path;
    if (is_file($file)) {
        $ext = pathinfo($file, PATHINFO_EXTENSION);
        $mime = match ($ext) {
            'css' => 'text/css; charset=utf-8',
            'js' => 'application/javascript; charset=utf-8',
            'jpg', 'jpeg' => 'image/jpeg',
            'png' => 'image/png',
            'svg' => 'image/svg+xml',
            default => 'application/octet-stream',
        };
        header('Content-Type: ' . $mime);
        readfile($file);
        exit;
    }
}

if ($path === '/' || $path === '/index.php') {
    $kioskSettings = [
        'mode' => 'auth',
        'paired' => true,
        'ready' => true,
        'error' => '',
        'booth_info' => ['booth_id' => 'booth-a', 'booth_code' => 'K02', 'booth_name' => 'Máy chụp K02', 'branch_name' => 'Cơ sở thử nghiệm', 'operational_status' => 'ready'],
        'booth' => 'Máy chụp K02',
        'branch' => 'Cơ sở thử nghiệm',
        'cameras' => [
            ['id' => 'classic', 'code' => '01', 'name' => 'Classic', 'description' => 'Tự nhiên', 'filter' => 'none'],
        ],
        'frames' => [
            ['id' => 'strip', 'package_code' => 'STRIP_4', 'frame_code' => 'strip', 'name' => 'Dải ảnh', 'description' => '4 khoảnh khắc', 'price' => 70000, 'included_copies' => 2, 'max_copies' => 8, 'extra_copy_price' => 20000, 'capture_count' => 4, 'deliver_shots' => true],
            ['id' => 'grid', 'package_code' => 'GRID_4', 'frame_code' => 'grid', 'name' => 'Khung lớn', 'description' => '4 khoảnh khắc', 'price' => 100000, 'included_copies' => 2, 'max_copies' => 8, 'extra_copy_price' => 20000, 'capture_count' => 4, 'deliver_shots' => true],
        ],
        'extra_copy_price' => 20000,
        'vnpay_configured' => true,
    ];
    $branchLabel = 'Cơ sở thử nghiệm';
    $boothLabel = 'Máy chụp K02';
    require dirname(__DIR__) . '/app/views/kiosk.php';
    exit;
}

match ($path) {
    '/api/kiosk/pair.php' => KioskApiController::pair($settings, $service),
    '/api/kiosk/catalog.php' => KioskApiController::catalog($settings, $service),
    '/api/kiosk/orders.php' => KioskApiController::createOrder($settings, $service, $vnpay),
    '/api/kiosk/retry-payment.php' => KioskApiController::retryPayment($settings, $service, $vnpay),
    '/api/kiosk/order-status.php' => KioskApiController::orderStatus($settings, $service),
    '/api/kiosk/session-state.php' => KioskApiController::sessionState($settings, $service),
    '/api/payment/vnpay-ipn.php' => PaymentController::handleIpn($settings, $service, $vnpay),
    '/payment-return.php' => PaymentController::handleReturn($settings, $service, $vnpay),
    default => http_response_code(404),
};
