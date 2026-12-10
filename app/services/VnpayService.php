<?php
declare(strict_types=1);

/** VNPay API 2.1.0 Sandbox URL builder and HMAC-SHA512 signature verifier. */
final class VnpayService
{
    private string $tmnCode;
    private string $hashSecret;
    private string $payUrl;
    private string $returnUrl;
    private int $expireMinutes;

    public function __construct(
        string $tmnCode,
        string $hashSecret,
        string $payUrl,
        string $returnUrl,
        int $expireMinutes = 15
    ) {
        $this->tmnCode = trim($tmnCode);
        $this->hashSecret = trim($hashSecret);
        $this->payUrl = trim($payUrl);
        $this->returnUrl = trim($returnUrl);
        $this->expireMinutes = max(1, min($expireMinutes, 60));
    }

    public static function fromSettings(array $settings): self
    {
        $appUrl = rtrim((string) ($settings['APP_URL'] ?? ''), '/');
        $returnUrl = trim((string) ($settings['VNPAY_RETURN_URL'] ?? ''));
        if ($returnUrl === '' && $appUrl !== '') {
            $returnUrl = $appUrl . '/payment-return.php';
        }
        $expire = (int) ($settings['VNPAY_EXPIRE_MINUTES'] ?? 15);
        return new self(
            (string) ($settings['VNPAY_TMN_CODE'] ?? ''),
            (string) ($settings['VNPAY_HASH_SECRET'] ?? ''),
            (string) ($settings['VNPAY_PAY_URL'] ?? 'https://sandbox.vnpayment.vn/paymentv2/vpcpay.html'),
            $returnUrl,
            $expire > 0 ? $expire : 15
        );
    }

    public function isConfigured(): bool
    {
        if ($this->tmnCode === '' || $this->hashSecret === '' || $this->returnUrl === '') {
            return false;
        }
        if (!preg_match('~^https://~i', $this->payUrl)) {
            return false;
        }
        return (bool) preg_match('~^https?://~i', $this->returnUrl);
    }

    public function getExpireMinutes(): int
    {
        return $this->expireMinutes;
    }

    public function buildPaymentUrl(
        string $merchantRef,
        int $amountVnd,
        string $orderInfo,
        string $clientIp,
        ?DateTimeImmutable $now = null,
        ?int $expireMinutes = null
    ): array {
        if (!$this->isConfigured()) {
            throw new RuntimeException('VNPay Sandbox chưa được cấu hình đầy đủ.');
        }
        if ($merchantRef === '' || strlen($merchantRef) > 64) {
            throw new InvalidArgumentException('Invalid merchant reference.');
        }
        if ($amountVnd <= 0) {
            throw new InvalidArgumentException('Invalid amount.');
        }

        $tz = new DateTimeZone('Asia/Ho_Chi_Minh');
        $created = ($now ?? new DateTimeImmutable('now', $tz))->setTimezone($tz);
        $mins = max(1, min($expireMinutes ?? $this->expireMinutes, 60));
        $expires = $created->modify('+' . $mins . ' minutes');

        $safeIp = filter_var($clientIp, FILTER_VALIDATE_IP) ? $clientIp : '127.0.0.1';
        $safeOrderInfo = self::sanitizeOrderInfo($orderInfo);

        $inputData = [
            'vnp_Version' => '2.1.0',
            'vnp_Command' => 'pay',
            'vnp_TmnCode' => $this->tmnCode,
            'vnp_Amount' => (string) ($amountVnd * 100),
            'vnp_CurrCode' => 'VND',
            'vnp_TxnRef' => $merchantRef,
            'vnp_OrderInfo' => $safeOrderInfo,
            'vnp_OrderType' => 'other',
            'vnp_Locale' => 'vn',
            'vnp_ReturnUrl' => $this->returnUrl,
            'vnp_IpAddr' => $safeIp,
            'vnp_CreateDate' => $created->format('YmdHis'),
            'vnp_ExpireDate' => $expires->format('YmdHis'),
        ];

        $encodedQuery = self::encodeSortedParams($inputData);
        $secureHash = hash_hmac('sha512', $encodedQuery, $this->hashSecret);
        $separator = str_contains($this->payUrl, '?') ? '&' : '?';

        return [
            'payment_url' => $this->payUrl . $separator . $encodedQuery . '&vnp_SecureHash=' . $secureHash,
            'create_date' => $inputData['vnp_CreateDate'],
            'expire_date' => $inputData['vnp_ExpireDate'],
            'expires_at' => $expires->format(DateTimeInterface::ATOM),
        ];
    }

    public function verifyCallback(array $query): array
    {
        $vnpParams = [];
        foreach ($query as $key => $value) {
            if (!is_string($key) || !str_starts_with($key, 'vnp_')) {
                continue;
            }
            if ($key === 'vnp_SecureHash' || $key === 'vnp_SecureHashType') {
                continue;
            }
            if (is_scalar($value)) {
                $vnpParams[$key] = (string) $value;
            }
        }

        $receivedHash = is_string($query['vnp_SecureHash'] ?? null) ? trim($query['vnp_SecureHash']) : '';
        $expectedHash = $this->hashSecret !== '' ? hash_hmac('sha512', self::encodeSortedParams($vnpParams), $this->hashSecret) : '';

        $validSignature = $this->hashSecret !== ''
            && preg_match('/^[0-9a-f]{128}$/i', $receivedHash) === 1
            && hash_equals(strtolower($expectedHash), strtolower($receivedHash));

        $tmnCode = $vnpParams['vnp_TmnCode'] ?? '';
        $validTmn = $this->tmnCode !== '' && $tmnCode !== '' && hash_equals($this->tmnCode, $tmnCode);

        $amountRaw = $vnpParams['vnp_Amount'] ?? '';
        $amountVnd = null;
        $validAmount = false;
        if ($amountRaw !== '' && ctype_digit($amountRaw)) {
            $rawInt = (int) $amountRaw;
            if ($rawInt > 0 && $rawInt % 100 === 0) {
                $amountVnd = intdiv($rawInt, 100);
                $validAmount = true;
            }
        }

        return [
            'valid_signature' => $validSignature,
            'valid_tmn' => $validTmn,
            'valid_amount' => $validAmount,
            'amount_vnd' => $amountVnd,
            'merchant_ref' => trim($vnpParams['vnp_TxnRef'] ?? ''),
            'provider_ref' => trim($vnpParams['vnp_TransactionNo'] ?? ''),
            'tmn_code' => $tmnCode,
            'response_code' => trim($vnpParams['vnp_ResponseCode'] ?? ''),
            'transaction_status' => trim($vnpParams['vnp_TransactionStatus'] ?? ''),
            'bank_code' => trim($vnpParams['vnp_BankCode'] ?? ''),
            'pay_date' => trim($vnpParams['vnp_PayDate'] ?? ''),
        ];
    }

    private static function encodeSortedParams(array $params): string
    {
        ksort($params);
        $parts = [];
        foreach ($params as $key => $value) {
            if ($value === null || $value === '') {
                continue;
            }
            $parts[] = urlencode((string) $key) . '=' . urlencode((string) $value);
        }
        return implode('&', $parts);
    }

    private static function sanitizeOrderInfo(string $text): string
    {
        $clean = preg_replace('/[^A-Za-z0-9 ._-]+/', ' ', $text) ?? 'PhotoRain payment';
        $clean = trim(preg_replace('/\s+/', ' ', $clean) ?? '');
        if ($clean === '') {
            $clean = 'PhotoRain photobooth order';
        }
        return substr($clean, 0, 200);
    }
}
