<?php
$title = 'Máy chụp ảnh';
$stylesheet = 'kiosk';
$bodyClass = 'kiosk-body';
$steps = [
    ['camera', 'Camera'], ['frame', 'Khung ảnh'], ['copies', 'Bản in'],
    ['qr', 'Thanh toán'], ['camera', 'Chụp ảnh'], ['spark', 'Trang trí'], ['print', 'Nhận ảnh'],
];
$isAuthMode = ($kioskSettings['mode'] ?? 'demo') === 'auth';
$displayBranch = $branchLabel ?? $config['branch'];
$displayBooth = $boothLabel ?? $config['booth'];
require __DIR__ . '/partials/head.php';
?>
<header class="kiosk-header">
    <?php require __DIR__ . '/partials/brand.php'; ?>
    <div class="booth-location">
        <span class="status-dot"></span><?= e($displayBranch) ?>
        <span class="separator">/</span><?= e($displayBooth) ?>
    </div>
    <button class="button button-quiet" id="help-button">
        <?= icon('help') ?> Cần hỗ trợ?
    </button>
</header>
<main class="kiosk-shell">
    <nav class="stepper" aria-label="Các bước chụp ảnh">
        <?php foreach ($steps as $index => [$key, $label]): ?>
            <div class="step" data-step-index="<?= $index ?>">
                <span class="step-icon"><?= icon($key) ?></span>
                <span><?= e($label) ?></span>
            </div>
        <?php endforeach; ?>
    </nav>
    <!-- kiosk.js hiển thị nội dung của bước hiện tại tại đây. -->
    <div id="kiosk-content" class="kiosk-content" aria-live="polite"></div>
    <footer class="kiosk-controls">
        <button id="back-button" class="button button-outline">Quay lại</button>
        <div class="selection-summary" id="selection-summary"></div>
        <button id="next-button" class="button button-primary">Tiếp theo</button>
    </footer>
</main>
<footer class="site-footer">
    <span><?= e($config['tagline']) ?></span>
    <?php if ($isAuthMode): ?>
        <span class="demo-label">VNPay Sandbox · Lưu trữ Supabase Storage (private)</span>
    <?php else: ?>
        <span class="demo-label">Bản trải nghiệm · thanh toán & in ảnh mô phỏng</span>
    <?php endif ?>
    <a href="admin">Khu vực quản lý</a>
</footer>
<dialog id="help-dialog">
    <div class="dialog-body">
        <span class="eyebrow">CHÚNG MÌNH Ở ĐÂY</span>
        <h2>Bạn cần một chút hỗ trợ?</h2>
        <p>Vui lòng liên hệ nhân viên trực ca tại quầy.
            Cho nhân viên biết bạn đang dùng <?= e($displayBooth) ?> (<?= e($displayBranch) ?>).</p>
        <?php if ($isAuthMode): ?>
            <p class="muted">Nếu bạn đã thanh toán hoặc chưa nhận được ảnh, hãy cung cấp mã đơn hàng hoặc mã giao dịch VNPay cho nhân viên kiểm tra.</p>
        <?php else: ?>
            <p class="muted">Đây là bản UI thử nghiệm. Mã thanh toán chưa kết nối ngân hàng.</p>
        <?php endif ?>
        <button class="button button-primary" data-close-dialog>Đã hiểu</button>
    </div>
</dialog>
<div id="toast" class="toast" role="status" hidden></div>
<!-- Truyền cấu hình PHP sang JS qua JSON đã escape, không ghép mã JavaScript. -->
<script id="app-config" type="application/json"><?= json_data($kioskSettings) ?></script>
<script src="assets/vendor/qrcode.js" defer></script>
<script type="module" src="assets/js/kiosk.js?v=<?= filemtime(__DIR__ . '/../../public/assets/js/kiosk.js') ?>"></script>
<?php if (!$isAuthMode): ?>
    <?php require __DIR__ . '/partials/interface-switcher.php'; ?>
<?php endif ?>
</body>
</html>
