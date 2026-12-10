<?php
declare(strict_types=1);

require dirname(__DIR__) . '/app/bootstrap.php';

// 1. SupabaseServiceClient validation (offline)
$serviceClient = new SupabaseServiceClient('https://test.invalid', 'sb_secret_fixture_key_123');
$invalidServiceCases = [
    fn() => new SupabaseServiceClient('http://test.invalid', 'sb_secret_fixture'),
    fn() => new SupabaseServiceClient('https://test.invalid/path', 'sb_secret_fixture'),
    fn() => new SupabaseServiceClient('https://test.invalid', 'sb_publishable_fixture'),
    fn() => new SupabaseServiceClient('https://test.invalid', ''),
    fn() => $serviceClient->rpc('manage_branch_account', []),
    fn() => $serviceClient->rpc('../kiosk_get_catalog', []),
];
foreach ($invalidServiceCases as $case) {
    try {
        $case();
    } catch (InvalidArgumentException $expected) {
        continue;
    }
    throw new RuntimeException('Expected SupabaseServiceClient to reject invalid config or RPC.');
}

// 2. VnpayService configuration and URL signing (Asia/Ho_Chi_Minh GMT+7, HMAC-SHA512)
$unconfigured = VnpayService::fromSettings([
    'VNPAY_TMN_CODE' => '',
    'VNPAY_HASH_SECRET' => '',
    'VNPAY_PAY_URL' => 'https://sandbox.vnpayment.vn/paymentv2/vpcpay.html',
    'VNPAY_RETURN_URL' => 'http://localhost/photobooth/public/payment-return.php',
]);
if ($unconfigured->isConfigured()) {
    throw new RuntimeException('Expected unconfigured VnpayService to report false.');
}

$secret = 'TESTVNPAYSECRETKEY1234567890';
$tmn = 'PHOTORAIN';
$vnpay = new VnpayService(
    $tmn,
    $secret,
    'https://sandbox.vnpayment.vn/paymentv2/vpcpay.html',
    'https://example.invalid/payment-return.php',
    15
);
if (!$vnpay->isConfigured()) {
    throw new RuntimeException('Expected configured VnpayService to report true.');
}

// 2026-12-11T03:00:00Z is 2026-12-11 10:00:00 in Asia/Ho_Chi_Minh (GMT+7)
$utcNow = new DateTimeImmutable('2026-12-11T03:00:00Z', new DateTimeZone('UTC'));
$built = $vnpay->buildPaymentUrl('PR1733886000ABCD', 90000, 'PhotoRain PR1 K02', '127.0.0.1', $utcNow, 15);
if ($built['create_date'] !== '20261211100000' || $built['expire_date'] !== '20261211101500') {
    throw new RuntimeException('Expected GMT+7 timestamps for VNPay.');
}

$parts = parse_url($built['payment_url']);
parse_str($parts['query'] ?? '', $queryParams);
if (($queryParams['vnp_Amount'] ?? '') !== '9000000' || ($queryParams['vnp_TxnRef'] ?? '') !== 'PR1733886000ABCD') {
    throw new RuntimeException('Unexpected VNPay query parameters.');
}

// Verify callback helper with valid signature
$callbackParams = [
    'vnp_TmnCode' => $tmn,
    'vnp_Amount' => '9000000',
    'vnp_TxnRef' => 'PR1733886000ABCD',
    'vnp_TransactionNo' => '14567890',
    'vnp_ResponseCode' => '00',
    'vnp_TransactionStatus' => '00',
    'vnp_BankCode' => 'NCB',
    'vnp_PayDate' => '20261211100200',
];
ksort($callbackParams);
$hashData = implode('&', array_map(
    static fn(string $k, string $v): string => urlencode($k) . '=' . urlencode($v),
    array_keys($callbackParams),
    array_values($callbackParams)
));
$callbackParams['vnp_SecureHash'] = strtoupper(hash_hmac('sha512', $hashData, $secret));

$verified = $vnpay->verifyCallback($callbackParams);
if (!$verified['valid_signature'] || !$verified['valid_tmn'] || !$verified['valid_amount'] || $verified['amount_vnd'] !== 90000) {
    throw new RuntimeException('Expected valid VNPay callback verification.');
}

// Tampered amount must fail signature
$tamperedAmount = $callbackParams;
$tamperedAmount['vnp_Amount'] = '100000';
if ($vnpay->verifyCallback($tamperedAmount)['valid_signature']) {
    throw new RuntimeException('Expected tampered amount to fail signature check.');
}

// Wrong TMN with valid signature must report valid_tmn = false
$wrongTmn = $callbackParams;
$wrongTmn['vnp_TmnCode'] = 'OTHERMERCHANT';
unset($wrongTmn['vnp_SecureHash']);
ksort($wrongTmn);
$wrongTmnHash = implode('&', array_map(
    static fn(string $k, string $v): string => urlencode($k) . '=' . urlencode($v),
    array_keys($wrongTmn),
    array_values($wrongTmn)
));
$wrongTmn['vnp_SecureHash'] = hash_hmac('sha512', $wrongTmnHash, $secret);
$wrongTmnCheck = $vnpay->verifyCallback($wrongTmn);
if (!$wrongTmnCheck['valid_signature'] || $wrongTmnCheck['valid_tmn']) {
    throw new RuntimeException('Expected wrong TMN check to fail valid_tmn.');
}

// Invalid non-divisible-by-100 amount must report valid_amount = false
$badAmount = $callbackParams;
$badAmount['vnp_Amount'] = '9000050';
if ($vnpay->verifyCallback($badAmount)['valid_amount']) {
    throw new RuntimeException('Expected non-100-multiple amount to be rejected.');
}

// 3. KioskAuth & ServerSettings
$rawToken = KioskAuth::generateToken();
if (!KioskAuth::isValidRawToken($rawToken) || KioskAuth::isValidRawToken('short-token')) {
    throw new RuntimeException('Unexpected KioskAuth token validation result.');
}
if (strlen(KioskAuth::hashToken($rawToken)) !== 64) {
    throw new RuntimeException('Expected SHA-256 hex digest from KioskAuth::hashToken.');
}
$_SERVER['REMOTE_ADDR'] = '127.0.0.1';
$_SERVER['HTTPS'] = 'off';
$_SERVER['HTTP_X_FORWARDED_PROTO'] = 'https';
if (!ServerSettings::isHttpsRequest()) {
    throw new RuntimeException('Expected loopback X-Forwarded-Proto=https to be recognized as HTTPS.');
}
$_SERVER['REMOTE_ADDR'] = '203.0.113.10';
if (ServerSettings::isHttpsRequest()) {
    throw new RuntimeException('Expected untrusted remote X-Forwarded-Proto=https to be ignored.');
}

echo "PASS Phase 3 unit tests: SupabaseServiceClient, VnpayService HMAC-SHA512/GMT+7, KioskAuth, ServerSettings\n";
