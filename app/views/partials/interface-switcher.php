<?php
// Chuyển trang để xem thử UI. Không dùng thành phần này để kiểm soát quyền.
$currentInterface = !empty($employeeInterface) ? 'staff' : (isset($page) ? ($page === 'accounts' ? 'admin' : 'management') : 'customer');
$interfaces = [
    'customer' => ['Người dùng', 'Chụp ảnh tại máy Photobooth', 'index.php', 'camera'],
    'staff' => ['Nhân viên', 'Trực ca, kỹ thuật viên và Media', 'staff.php', 'users'],
    'management' => ['Quản lý', 'Vận hành cửa hàng và doanh thu', 'admin.php?page=overview', 'chart'],
    'admin' => ['Admin', 'Tài khoản và phân quyền', 'admin.php?page=accounts', 'shield'],
];
?>
<div class="interface-switcher" id="interface-switcher">
    <nav id="interface-panel" class="interface-panel" aria-label="Chuyển giao diện xem thử" hidden>
        <div class="interface-panel-heading">
            <strong>Chọn giao diện</strong>
            <small>Điều hướng bản UI · chưa phân quyền đăng nhập</small>
        </div>
        <?php foreach ($interfaces as $key => [$label, $description, $href, $symbol]): ?>
            <a class="interface-option <?= $currentInterface === $key ? 'selected' : '' ?>"
               href="<?= e($href) ?>" <?= $currentInterface === $key ? 'aria-current="true"' : '' ?>>
                <span class="interface-option-icon"><?= icon($symbol) ?></span>
                <span class="interface-option-text">
                    <strong><?= e($label) ?></strong>
                    <small><?= e($description) ?></small>
                </span>
                <?php if ($currentInterface === $key): ?>
                    <span class="interface-current" aria-label="Đang xem">✓</span>
                <?php endif; ?>
            </a>
        <?php endforeach; ?>
    </nav>
    <button id="interface-toggle" class="interface-toggle"
            aria-controls="interface-panel" aria-expanded="false">
        <?= icon('copies') ?>
        <span>Chuyển giao diện</span>
        <span class="interface-chevron" aria-hidden="true">⌃</span>
    </button>
</div>
<script src="assets/js/interface-switcher.js" defer></script>
