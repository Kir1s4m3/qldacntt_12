<?php
$title = 'Nhận ảnh của bạn';
$stylesheet = 'kiosk';
$isAuthGallery = ($galleryData['mode'] ?? 'demo') === 'auth';
require __DIR__ . '/partials/head.php';
?>
<header class="kiosk-header">
    <?php require __DIR__ . '/partials/brand.php'; ?>
    <span class="badge">YOUR LITTLE MOMENTS</span>
</header>
<main class="gallery-shell">
    <div id="gallery-content"></div>
    <?php if (!$isAuthGallery): ?>
        <div class="gallery-state-controls">
            <label for="gallery-state" class="demo-label">Xem thử trạng thái UI</label>
            <select class="control" id="gallery-state">
                <option value="ready">Ảnh sẵn sàng</option>
                <option value="loading">Ảnh đang đồng bộ</option>
                <option value="expired">Liên kết hết hạn</option>
            </select>
        </div>
    <?php endif ?>
</main>
<dialog id="gallery-zoom-dialog">
    <div class="dialog-body" style="text-align:center;">
        <h2 id="gallery-zoom-title" style="margin-bottom:12px;">Xem ảnh</h2>
        <img id="gallery-zoom-img" src="" alt="Ảnh phóng to" style="max-width:100%;max-height:72vh;border-radius:12px;">
        <div class="dialog-actions" style="justify-content:center;margin-top:16px;">
            <button type="button" class="button button-outline" data-close-dialog>Đóng</button>
            <a id="gallery-zoom-download" class="button button-primary" href="#">Tải ảnh này</a>
        </div>
    </div>
</dialog>
<footer class="site-footer">
    <span>Photo Rain · Giữ lại một chút vui.</span>
    <?php if (!$isAuthGallery): ?>
        <a href="./">Về máy Photobooth</a>
        <a href="admin">Quản lý</a>
    <?php endif ?>
</footer>
<div id="toast" class="toast" role="status" hidden></div>
<script id="gallery-data" type="application/json"><?= json_data($galleryData ?? ['mode' => 'demo']) ?></script>
<script type="module" src="assets/js/gallery.js?v=<?= filemtime(__DIR__ . '/../../public/assets/js/gallery.js') ?>"></script>
<?php if (!$isAuthGallery): ?>
    <?php require __DIR__ . '/partials/interface-switcher.php'; ?>
<?php endif ?>
</body>
</html>
