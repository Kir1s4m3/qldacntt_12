<?php
$title = 'Không gian nhân viên';
$stylesheet = 'admin';
$extraStylesheets = ['staff'];
$bodyClass = 'admin-body staff-body';
require __DIR__ . '/partials/head.php';
?>
<aside class="sidebar" id="sidebar">
    <?php require __DIR__ . '/partials/brand.php'; ?>
    <div class="workspace-label">KHÔNG GIAN NHÂN VIÊN</div>
    <nav id="staff-navigation" aria-label="Công việc của tôi"></nav>
    <div class="sidebar-bottom">
        <div class="staff-person" id="staff-person"></div>
        <div class="sidebar-note">Đúng vai trò.<br>Đúng công việc được giao.</div>
    </div>
</aside>
<div class="admin-workspace">
    <header class="admin-topbar">
        <div class="topbar-title">
            <button id="menu-toggle" class="button button-quiet button-small" aria-label="Mở menu" aria-expanded="false"><?= icon('menu') ?></button>
            <span>Photo Rain / Nhân viên</span>
        </div>
        <span class="badge" id="staff-branch"></span>
    </header>
    <main class="admin-main">
        <div class="demo-banner"><span><strong>Bản UI theo vai trò</strong> · dữ liệu dùng chung với quản lý trong cùng phiên trình duyệt. Chưa có đăng nhập thật.</span></div>
        <details class="staff-demo-controls">
            <summary>Thiết lập xem thử nhân viên và thời gian</summary>
            <div class="staff-demo-fields">
                <label class="field">Nhân viên xem thử<select id="staff-profile"></select></label>
                <label class="field">Thời điểm mô phỏng<input id="staff-clock" type="datetime-local" value="2026-10-07T22:00"></label>
            </div>
            <p>Thời điểm mẫu giúp kiểm tra vào ca, kết thúc ca và chốt ca với dữ liệu ngày 07–08/10/2026. Khi có backend, hệ thống sẽ dùng thời gian máy chủ.</p>
        </details>
        <div id="admin-content"></div>
    </main>
    <footer class="admin-footer">Photo Rain Studio <span>Công việc và thông tin cá nhân</span></footer>
</div>
<dialog id="edit-dialog">
    <form id="edit-form" class="dialog-body">
        <span class="eyebrow">PHOTO RAIN / NHÂN VIÊN</span>
        <h2 id="dialog-title"></h2><div id="dialog-fields"></div>
        <p id="form-error" class="error-text" role="alert"></p>
        <div class="dialog-actions">
            <button type="button" class="button button-outline" data-close-dialog>Hủy</button>
            <button type="submit" class="button button-primary" id="save-button">Xác nhận</button>
        </div>
    </form>
</dialog>
<dialog id="staff-media-dialog">
    <div class="dialog-body"><h2 id="staff-media-title"></h2>
        <img src="assets/images/sample-friends.jpg" alt="Tư liệu minh họa được cấp quyền" class="media-full">
        <p class="muted">Ảnh mẫu để kiểm tra giao diện, không phải ảnh khách hàng.</p>
        <div class="dialog-actions"><button class="button button-outline" data-close-dialog>Đóng</button>
            <a class="button button-primary" id="staff-download" href="assets/images/sample-friends.jpg" download="photo-rain-tu-lieu.jpg">Tải tư liệu mẫu</a>
        </div>
    </div>
</dialog>
<div id="toast" class="toast" role="status" hidden></div>
<script id="admin-data" type="application/json"><?= json_data(['page'=>'staff', 'data'=>$demo]) ?></script>
<script type="module" src="assets/js/staff.js"></script>
<?php require __DIR__ . '/partials/interface-switcher.php'; ?>
</body></html>
