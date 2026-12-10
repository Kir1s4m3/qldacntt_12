<?php
$title = 'Kết quả thanh toán';
$stylesheet = 'kiosk';
$bodyClass = 'kiosk-body';
$badgeMap = [
    'paid' => ['success', 'Thanh toán thành công'],
    'paid_reconcile' => ['warning', 'Cần kiểm tra tại quầy'],
    'pending' => ['warning', 'Đang chờ xác nhận máy chủ'],
    'failed' => ['danger', 'Thanh toán chưa thành công'],
    'expired' => ['warning', 'Phiên thanh toán hết hạn'],
    'unverified' => ['danger', 'Không xác minh được chữ ký'],
    'not_found' => ['danger', 'Không tìm thấy giao dịch'],
    'unavailable' => ['warning', 'Tạm thời không kiểm tra được'],
];
[$badgeClass, $heading] = $badgeMap[$status] ?? ['warning', 'Trạng thái thanh toán'];
require __DIR__ . '/partials/head.php';
?>
<header class="kiosk-header">
    <?php require __DIR__ . '/partials/brand.php'; ?>
    <div class="booth-location">
        <span>Cổng thông tin thanh toán VNPay Sandbox</span>
    </div>
</header>
<main class="kiosk-shell" style="max-width:40rem;margin:2rem auto;">
    <div class="step-heading">
        <span class="eyebrow">XÁC NHẬN THANH TOÁN</span>
        <h1><?= e($heading) ?></h1>
        <p><?= e($message) ?></p>
    </div>
    <div class="panel" style="padding:1.5rem;">
        <span class="badge <?= e($badgeClass) ?>"><?= e($heading) ?></span>
        <?php if (!empty($view['found'])): ?>
            <div class="price-row" style="margin-top:1rem;">
                <span>Mã đơn hàng</span>
                <strong><?= e((string) ($view['order_code'] ?? '')) ?></strong>
            </div>
            <div class="price-row">
                <span>Cơ sở / Máy chụp</span>
                <strong><?= e((string) ($view['branch_name'] ?? '')) ?> · <?= e((string) ($view['booth_name'] ?? '')) ?></strong>
            </div>
            <div class="price-row total">
                <span>Số tiền</span>
                <strong><?= number_format((int) ($view['amount_vnd'] ?? 0), 0, ',', '.') ?> ₫</strong>
            </div>
        <?php endif ?>
        <p class="muted" style="margin-top:1rem;">
            <?php if ($status === 'paid'): ?>
                Bạn có thể đóng trang này trên điện thoại và quay lại màn hình máy Photobooth để bắt đầu chụp ảnh.
            <?php else: ?>
                Trạng thái chính thức được xác nhận qua IPN máy chủ. Bạn có thể đóng trang này và tiếp tục trên màn hình máy chụp.
            <?php endif ?>
        </p>
        <?php if ($status === 'pending'): ?>
            <button type="button" class="button button-outline" onclick="location.reload()">Kiểm tra lại</button>
        <?php endif ?>
    </div>
</main>
</body>
</html>
