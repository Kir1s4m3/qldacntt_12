<?php
$title = $admin ? 'Quản trị' : 'Nhân viên';
if ($admin && empty($_SESSION['auth'])) {
    require __DIR__ . '/admin-login.php';
    return;
}

if (empty($_SESSION['auth'])) {
    $stylesheet = 'admin';
    $extraStylesheets = ['staff'];
    require __DIR__ . '/partials/head.php';
    ?>
    <main class="panel" style="max-width:34rem;margin:4rem auto;padding:2rem">
        <?php require __DIR__ . '/partials/brand.php'; ?>
        <h1 style="margin-top:1.25rem;"><?= e($title) ?> PhotoRain</h1>
        <?php if ($message): ?><p role="status" class="badge danger"><?= e($message) ?></p><?php endif ?>
        <form method="post" style="display:grid;gap:1rem;margin-top:1rem;">
            <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf'] ?? '') ?>">
            <label class="field">Email <input required name="email" type="email" autocomplete="username"></label>
            <label class="field">Mật khẩu <input required name="password" type="password" autocomplete="current-password"></label>
            <button class="button button-primary" name="action" value="login">Đăng nhập</button>
        </form>
        <p style="margin-top:1rem;"><a href="admin">Chuyển sang đăng nhập Quản trị →</a></p>
    </main>
    </body>
    </html>
    <?php
    return;
}

$role = $membership['role'] ?? '';
$canOps = in_array($role, ['owner', 'manager', 'staff'], true);
$canEquipment = in_array($role, ['owner', 'manager', 'staff', 'technician'], true);
$canIncidents = $canEquipment;
$canInventory = $canEquipment;
$canTechOrManager = in_array($role, ['owner', 'manager', 'technician'], true);
$canMedia = in_array($role, ['owner', 'manager', 'media'], true);
$canPhotoSupport = in_array($role, ['owner', 'manager'], true)
    || ($role === 'staff' && !empty($membership['photo_support']));
$canManageBooths = $admin && in_array($role, ['owner', 'manager'], true);
$isOwner = $admin && $role === 'owner';
$entryFile = $admin ? 'admin' : 'staff';

$navItems = [
    'overview' => ['Tổng quan', 'home'],
];
if ($canOps) {
    $navItems['orders'] = ['Đơn, thanh toán & in', 'chart'];
}
if ($canPhotoSupport) {
    $navItems['photos'] = ['Tra cứu ảnh khách', 'download'];
}
if ($canEquipment) {
    $navItems['equipment'] = ['Phòng & máy chụp', 'camera'];
}
if ($canIncidents) {
    $navItems['incidents'] = ['Sự cố & bảo trì', 'help'];
}
if ($canInventory) {
    $navItems['inventory'] = ['Vật tư & phụ kiện', 'box'];
}
if ($canMedia) {
    $navItems['media'] = ['Kho tư liệu Media', 'spark'];
}
if ($canOps) {
    $navItems['catalogue'] = ['Dịch vụ & bảng giá', 'frame'];
}
if ($isOwner) {
    $navItems['accounts'] = ['Tài khoản & phân quyền', 'shield'];
}
$navItems['operations'] = ['Ca làm & tiền lương', 'clock'];
if ($canOps) $navItems['finance'] = ['Đối soát & chốt ca', 'chart'];

if (!isset($navItems[$page])) {
    $page = 'overview';
}

$stylesheet = 'admin';
$extraStylesheets = $admin ? ['work-finance'] : ['staff', 'work-finance'];
$bodyClass = $admin ? 'admin-body' : 'admin-body staff-body';
require __DIR__ . '/partials/head.php';

$currentBranch = ['id' => $site, 'code' => '', 'name' => 'Cơ sở', 'address' => '', 'phone' => '', 'operating_status' => 'active'];
foreach ($branches as $b) {
    if (($b['id'] ?? '') === $site) {
        $currentBranch = array_merge($currentBranch, $b);
        break;
    }
}

$boothNames = [];
foreach ($opsBooths ?: $kiosks as $k) {
    $boothNames[$k['booth_id']] = $k['display_name'] ?? ('Máy chụp ' . ($k['booth_code'] ?? ''));
}
$attemptsByOrder = [];
foreach ($attempts as $att) {
    $attemptsByOrder[$att['order_id']][] = $att;
}
$sessionsByOrder = [];
foreach ($sessions as $sess) {
    $sessionsByOrder[$sess['order_id']] = $sess;
}
$paidOrdersCount = 0;
$paidRevenueVnd = 0;
foreach ($orders as $ord) {
    if (($ord['status'] ?? '') === 'paid') {
        $paidOrdersCount++;
        $paidRevenueVnd += (int) ($ord['amount_vnd'] ?? 0);
    }
}
$boothsForCount = $opsBooths ?: $kiosks;
$readyBoothsCount = count(array_filter($boothsForCount, static fn(array $k): bool => ($k['operational_status'] ?? '') === 'ready'));
$openIncidentsCount = count(array_filter($incidentsList, static fn(array $i): bool => ($i['status'] ?? '') !== 'resolved'));
$invItems = (array) ($inventoryData['items'] ?? []);
$lowStockCount = count(array_filter($invItems, static fn(array $i): bool => !empty($i['is_low'])));
$openAnomaliesCount = count(array_filter($anomalies, static fn(array $a): bool => empty($a['resolved'])));

$statusLabels = [
    'active' => ['success', 'Đang hoạt động'],
    'closed' => ['danger', 'Đóng cửa'],
    'ready' => ['success', 'Sẵn sàng'],
    'maintenance' => ['warning', 'Bảo trì'],
    'disabled' => ['danger', 'Tạm khóa'],
    'faulty' => ['danger', 'Hỏng thiết bị'],
    'retired' => ['neutral', 'Ngừng dùng'],
    'open' => ['danger', 'Chờ xử lý'],
    'in_progress' => ['warning', 'Đang xử lý'],
    'escalated' => ['danger', 'Cần quản lý hỗ trợ'],
    'resolved' => ['success', 'Đã xử lý'],
    'queued' => ['warning', 'Chờ xác nhận in'],
    'printed' => ['success', 'Đã in'],
    'partial' => ['warning', 'In thiếu'],
    'pending_payment' => ['warning', 'Chờ thanh toán'],
    'paid' => ['success', 'Đã thanh toán'],
    'expired' => ['neutral', 'Hết hạn'],
    'cancelled' => ['danger', 'Đã hủy'],
    'pending' => ['warning', 'Đang chờ'],
    'failed' => ['danger', 'Thất bại'],
    'granted' => ['success', 'Đã cấp lượt'],
    'capturing' => ['warning', 'Đang chụp'],
    'syncing' => ['warning', 'Đang đồng bộ'],
    'completed' => ['neutral', 'Hoàn tất'],
    'stored' => ['success', 'Đã lưu Storage'],
    'missing' => ['danger', 'Mất object'],
    'archived' => ['neutral', 'Đã lưu trữ'],
    'available' => ['success', 'Sẵn sàng'],
    'in_use' => ['warning', 'Đang sử dụng'],
    'damaged' => ['danger', 'Hư hỏng'],
];

$formatCollectionStatus = static function (array $col): array {
    $stored = (int) ($col['stored_files'] ?? 0);
    $req = (int) ($col['required_files'] ?? 0);
    $missing = is_array($col['missing_slots'] ?? null) ? $col['missing_slots'] : [];
    $issue = (string) ($col['recovery_issue'] ?? '');
    $boothCode = (string) ($col['booth_code'] ?? '');
    $clean = !empty($col['expired_cleaned_at']);
    $expiresAt = (string) ($col['expires_at'] ?? '');

    if ($clean || ($expiresAt !== '' && strtotime($expiresAt) <= time())) {
        return ['neutral', "Đã hết hạn ({$stored}/{$req} ảnh)"];
    }
    if ($stored === $req && $req > 0 && $missing === []) {
        return ['success', "Đã lưu đủ {$stored}/{$req} ảnh"];
    }
    $missingText = $missing ? 'thiếu ' . implode(', ', $missing) : 'chưa đủ ảnh';
    if ($issue === 'local_copy_lost') {
        return ['danger', "Đã lưu {$stored}/{$req} ảnh · {$missingText} · không còn bản tạm để phục hồi"];
    }
    $wait = $boothCode !== '' ? "chờ máy {$boothCode} đồng bộ" : 'chờ đồng bộ';
    return ['warning', "Đã lưu {$stored}/{$req} ảnh · {$missingText} · {$wait}"];
};
?>
<aside class="sidebar" id="sidebar">
    <?php require __DIR__ . '/partials/brand.php'; ?>
    <div class="workspace-label"><?= $admin ? 'KHÔNG GIAN QUẢN LÝ' : 'KHÔNG GIAN NHÂN VIÊN' ?></div>
    <nav aria-label="Chức năng hệ thống">
        <?php foreach ($navItems as $key => [$label, $symbol]): ?>
            <a href="<?= e($entryFile) ?>?branch=<?= e($site) ?>&amp;page=<?= e($key) ?>"
               class="nav-item <?= $page === $key ? 'active' : '' ?>"
               <?= $page === $key ? 'aria-current="page"' : '' ?>>
                <?= icon($symbol) ?><span><?= e($label) ?></span>
            </a>
        <?php endforeach ?>
    </nav>
    <div class="sidebar-bottom">
        <a class="nav-item" href="./"><?= icon('camera') ?> Giao diện Photobooth</a>
        <a class="nav-item" href="gallery"><?= icon('download') ?> Trang nhận ảnh</a>
        <form method="post" style="margin:0.5rem 0 0 0;">
            <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
            <button class="button button-outline button-small" style="width:100%;" name="action" value="logout">Đăng xuất</button>
        </form>
        <div class="sidebar-note">Chế độ Auth thực tế.<br>Phân quyền theo cơ sở.</div>
    </div>
</aside>

<div class="admin-workspace">
    <header class="admin-topbar">
        <div class="topbar-title">
            <button id="menu-toggle" type="button" class="button button-quiet button-small" aria-label="Mở menu" aria-expanded="false">
                <?= icon('menu') ?>
            </button>
            <span>Photo Rain <span class="muted">/</span> <?= e($navItems[$page][0]) ?></span>
        </div>
        <div class="topbar-right">
            <form method="get" style="display:flex;gap:8px;align-items:center;">
                <input type="hidden" name="page" value="<?= e($page) ?>">
                <label class="sr-only" for="branch-select">Cơ sở</label>
                <select id="branch-select" class="control" name="branch">
                    <?php foreach ($branches as $branch): ?>
                        <option value="<?= e((string) $branch['id']) ?>" <?= $site === $branch['id'] ? 'selected' : '' ?>>
                            <?= e((string) $branch['name']) ?>
                        </option>
                    <?php endforeach ?>
                </select>
                <button class="button button-outline button-small">Chọn cơ sở</button>
            </form>
            <?php if ($membership): ?>
                <span class="badge">Vai trò tại cơ sở này · <?= e($roles[$role]) ?></span>
            <?php endif ?>
        </div>
    </header>

    <main class="admin-main <?= in_array($page, ['operations','finance'], true) ? 'work-finance-page' : '' ?>">
        <div class="demo-banner">
            <span><strong>Cơ sở đang chọn</strong> · <?= e($currentBranch['name']) ?></span>
        </div>

        <?php if ($message): ?>
            <div class="panel" style="padding:1rem 1.25rem;border-color:<?= $errorMessage ? 'var(--danger)' : 'var(--success)' ?>;">
                <p role="status" style="margin:0;color:var(--ink);"><?= e($message) ?></p>
            </div>
        <?php endif ?>

        <?php if ($issuedKioskToken !== ''): ?>
            <div class="panel" style="padding:1.25rem;border:2px solid var(--brand);background:var(--brand-soft);">
                <strong>Mã kích hoạt một lần cho <?= e($issuedBoothName ?: 'máy chụp') ?></strong>
                <p style="margin:0.5rem 0;color:var(--ink);">Sao chép mã này và dán vào màn hình ghép đôi Kiosk. Hệ thống chỉ lưu bản băm SHA-256 và không hiển thị lại mã này.</p>
                <code style="display:block;padding:0.75rem;background:#fff;border-radius:8px;word-break:break-all;font-size:0.9rem;"><?= e($issuedKioskToken) ?></code>
            </div>
        <?php endif ?>

        <?php if ($reissuedGalleryUrl !== ''): ?>
            <div class="panel" style="padding:1.25rem;border:2px solid var(--success);background:#f3fbf7;">
                <strong>Mã QR Gallery mới đã được cấp (giữ nguyên hạn <?= e($reissuedExpiresAt) ?>)</strong>
                <p style="margin:0.5rem 0;color:var(--ink);">Cho khách quét mã QR dưới đây trên điện thoại. Liên kết cũ đã bị thu hồi và không lưu token gốc trong audit log.</p>
                <div style="display:flex;gap:1.5rem;align-items:center;flex-wrap:wrap;margin-top:0.75rem;">
                    <div id="reissued-qr-box" data-qr-url="<?= e($reissuedGalleryUrl) ?>" style="background:#fff;padding:12px;border-radius:10px;border:1px solid var(--line);width:170px;height:170px;display:grid;place-items:center;"></div>
                    <div style="flex:1;min-width:220px;">
                        <code style="display:block;padding:0.75rem;background:#fff;border-radius:8px;word-break:break-all;font-size:0.85rem;"><?= e($reissuedGalleryUrl) ?></code>
                        <a class="button button-outline button-small" style="margin-top:0.75rem;" href="<?= e($reissuedGalleryUrl) ?>" target="_blank" rel="noopener">Mở kiểm tra liên kết mới</a>
                    </div>
                </div>
            </div>
        <?php endif ?>

        <?php if ($page === 'overview'): ?>
            <div class="page-heading">
                <div>
                    <span class="eyebrow">PHASE 3–5 · VẬN HÀNH CƠ SỞ</span>
                    <h1>Tổng quan · <?= e((string) $currentBranch['name']) ?></h1>
                    <p>Số liệu trực tiếp từ Supabase theo phạm vi cơ sở và vai trò được phân công.</p>
                </div>
            </div>
            <div class="stats-grid">
                <?php if ($canOps): ?>
                    <div class="stat-card">
                        <span>Doanh thu đã xác nhận (30 đơn gần nhất)</span>
                        <strong><?= number_format($paidRevenueVnd, 0, ',', '.') ?> ₫</strong>
                        <small><?= $paidOrdersCount ?> đơn đã thanh toán</small>
                    </div>
                <?php endif ?>
                <?php if ($canEquipment): ?>
                    <div class="stat-card">
                        <span>Máy chụp sẵn sàng</span>
                        <strong><?= $readyBoothsCount ?> / <?= count($boothsForCount) ?></strong>
                        <small>Cập nhật từ Kiosk &amp; kỹ thuật</small>
                    </div>
                    <div class="stat-card">
                        <span>Sự cố đang mở (UC04)</span>
                        <strong><?= $openIncidentsCount ?></strong>
                        <small>Phiếu chưa đóng tại cơ sở</small>
                    </div>
                    <div class="stat-card">
                        <span>Vật tư chạm định mức</span>
                        <strong><?= $lowStockCount ?></strong>
                        <small><?= count($invItems) ?> mặt hàng đang theo dõi</small>
                    </div>
                <?php endif ?>
                <?php if ($canOps): ?>
                    <div class="stat-card">
                        <span>Bất thường thanh toán</span>
                        <strong><?= $openAnomaliesCount ?></strong>
                        <small>Cảnh báo đối soát VNPay</small>
                    </div>
                <?php endif ?>
            </div>
            <div class="panel" style="padding:1.25rem 1.5rem;">
                <h2 style="margin-bottom:0.75rem;">Tình trạng kết nối phân hệ</h2>
                <ul style="margin:0;padding-left:1.2rem;line-height:1.8;">
                    <li><strong>Phase 2 (Auth &amp; RBAC):</strong> Đã kết nối Supabase Auth, PHP Session &amp; RLS.</li>
                    <li><strong>Phase 3 (Danh mục, Kiosk, VNPay Sandbox &amp; cấp lượt):</strong> Đã kết nối backend &amp; kiểm tra điều kiện máy/vật tư.</li>
                    <li><strong>Phase 4 (Storage private, IndexedDB &amp; Gallery QR):</strong> Đã tích hợp <code>customer-photos</code> &amp; khóa chống ghi đè đồng thời.</li>
                    <li><strong>Phase 5 (Cơ sở/Phòng/Thiết bị, UC04, Kho vật tư/Phụ kiện, In ấn &amp; Media Library):</strong> Đã kết nối PostgreSQL RPC &amp; bucket private <code>media-library</code>.</li>
                    <li>Phân ca, chấm công và duyệt lương tại mục Ca làm &amp; tiền lương.</li>
                </ul>
            </div>
        <?php endif ?>

        <?php if ($page === 'equipment' && $canEquipment): ?>
            <div class="page-heading">
                <div>
                    <span class="eyebrow">CƠ SỞ, PHÒNG CHỤP &amp; THIẾT BỊ</span>
                    <h1>Phòng, máy chụp &amp; định danh Kiosk</h1>
                    <p>Giám sát trạng thái máy, giấy/mực đang lắp, thiết bị con và lịch sử kiểm tra kỹ thuật.</p>
                </div>
            </div>

            <?php if ($isOwner): ?>
                <div class="dashboard-grid">
                    <div class="panel" style="padding:1.25rem 1.5rem;">
                        <h2>Cập nhật cơ sở đang chọn</h2>
                        <form method="post" style="display:grid;gap:0.7rem;margin-top:0.75rem;">
                            <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                            <input type="hidden" name="branch" value="<?= e($site) ?>">
                            <input type="hidden" name="page" value="equipment">
                            <input type="hidden" name="edit_branch_id" value="<?= e($site) ?>">
                            <label class="field">Mã cơ sở <input required name="code" value="<?= e((string) ($currentBranch['code'] ?? '')) ?>"></label>
                            <label class="field">Tên cơ sở <input required name="name" value="<?= e((string) ($currentBranch['name'] ?? '')) ?>"></label>
                            <label class="field">Địa chỉ <input name="address" value="<?= e((string) ($currentBranch['address'] ?? '')) ?>"></label>
                            <label class="field">Điện thoại <input name="phone" value="<?= e((string) ($currentBranch['phone'] ?? '')) ?>"></label>
                            <label class="field">Trạng thái cơ sở
                                <select name="operating_status">
                                    <option value="active" <?= ($currentBranch['operating_status'] ?? 'active') === 'active' ? 'selected' : '' ?>>Đang hoạt động</option>
                                    <option value="maintenance" <?= ($currentBranch['operating_status'] ?? '') === 'maintenance' ? 'selected' : '' ?>>Bảo trì</option>
                                    <option value="closed" <?= ($currentBranch['operating_status'] ?? '') === 'closed' ? 'selected' : '' ?>>Đóng cửa</option>
                                </select>
                            </label>
                            <button class="button button-outline" name="action" value="upsert_branch">Lưu thông tin cơ sở</button>
                        </form>
                    </div>
                    <div class="panel" style="padding:1.25rem 1.5rem;">
                        <h2>Thêm cơ sở mới (Owner)</h2>
                        <form method="post" style="display:grid;gap:0.7rem;margin-top:0.75rem;">
                            <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                            <input type="hidden" name="branch" value="<?= e($site) ?>">
                            <input type="hidden" name="page" value="equipment">
                            <label class="field">Mã cơ sở (VD: CS03) <input required name="code" placeholder="CS03"></label>
                            <label class="field">Tên cơ sở <input required name="name" placeholder="Cơ sở 03 · Tây Hồ"></label>
                            <label class="field">Địa chỉ <input name="address"></label>
                            <label class="field">Điện thoại <input name="phone"></label>
                            <input type="hidden" name="operating_status" value="active">
                            <button class="button button-primary" name="action" value="upsert_branch">Tạo cơ sở mới</button>
                        </form>
                    </div>
                </div>
            <?php endif ?>

            <div class="panel" style="padding:1.25rem 1.5rem;">
                <form method="get" style="display:flex;gap:10px;flex-wrap:wrap;align-items:end;">
                    <input type="hidden" name="branch" value="<?= e($site) ?>">
                    <input type="hidden" name="page" value="equipment">
                    <label class="field">Tìm phòng / concept <input name="bq" value="<?= e((string) ($_GET['bq'] ?? '')) ?>" placeholder="K02, Classic..."></label>
                    <label class="field">Trạng thái máy
                        <select name="bstatus">
                            <option value="">Tất cả</option>
                            <option value="ready" <?= ($_GET['bstatus'] ?? '') === 'ready' ? 'selected' : '' ?>>Sẵn sàng</option>
                            <option value="maintenance" <?= ($_GET['bstatus'] ?? '') === 'maintenance' ? 'selected' : '' ?>>Bảo trì</option>
                            <option value="disabled" <?= ($_GET['bstatus'] ?? '') === 'disabled' ? 'selected' : '' ?>>Tạm khóa</option>
                        </select>
                    </label>
                    <button class="button button-primary" type="submit">Lọc máy</button>
                </form>
            </div>

            <div class="equipment-grid">
                <?php if (!$opsBooths): ?>
                    <p class="empty-state">Chưa có phòng hoặc máy chụp nào khớp điều kiện.</p>
                <?php else: foreach ($opsBooths as $b):
                    [$bBadge, $bText] = $statusLabels[$b['operational_status'] ?? 'ready'] ?? ['neutral', $b['operational_status']];
                    $paper = (int) ($b['paper_remaining'] ?? 0);
                    $ink = (int) ($b['ink_remaining_percent'] ?? 0);
                ?>
                    <article class="panel equipment-card">
                        <div class="equipment-top">
                            <span class="booth-number"><?= e((string) $b['booth_code']) ?></span>
                            <span class="badge <?= e($bBadge) ?>"><?= e($bText) ?></span>
                        </div>
                        <h2><?= e((string) $b['display_name']) ?></h2>
                        <p><?= e((string) ($b['concept'] ?: 'Chưa gắn concept')) ?> · Sự cố mở: <?= (int) ($b['open_incidents'] ?? 0) ?></p>
                        <div class="resource-row">
                            <span>Giấy trong máy</span><strong><?= $paper ?> tờ (tối thiểu <?= (int) ($b['min_paper_required'] ?? 8) ?>)</strong>
                        </div>
                        <div class="meter">
                            <span style="width:<?= min(100, (int) round(($paper / 300) * 100)) ?>%;background:<?= $paper < (int) ($b['min_paper_required'] ?? 8) ? '#be8237' : '#8d2036' ?>"></span>
                        </div>
                        <div class="resource-row">
                            <span>Mực in</span><strong><?= $ink ?>% (tối thiểu <?= (int) ($b['min_ink_required'] ?? 5) ?>%)</strong>
                        </div>
                        <div class="meter">
                            <span style="width:<?= max(0, min(100, $ink)) ?>%;background:<?= $ink < (int) ($b['min_ink_required'] ?? 5) ? '#be8237' : '#8d2036' ?>"></span>
                        </div>
                        <p class="muted" style="font-size:0.8rem;margin:0.5rem 0;">
                            Kiosk: <?= !empty($b['has_active_token']) ? 'Đã cấp mã' : 'Chưa ghép đôi' ?> ·
                            Lượt hiện tại: <?= !empty($b['active_session_code']) ? e((string) $b['active_session_code']) . ' (' . e((string) $b['active_session_status']) . ')' : 'Trống' ?>
                        </p>

                        <?php if ($canTechOrManager): ?>
                            <form method="post" style="display:grid;gap:6px;margin-top:0.75rem;padding-top:0.75rem;border-top:1px solid var(--line);">
                                <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                                <input type="hidden" name="branch" value="<?= e($site) ?>">
                                <input type="hidden" name="page" value="equipment">
                                <input type="hidden" name="booth_id" value="<?= e((string) $b['booth_id']) ?>">
                                <strong style="font-size:0.85rem;">Kiểm tra &amp; cập nhật trạng thái</strong>
                                <?php if ($errorMessage !== '' && $action === 'record_booth_inspection' && ($_POST['booth_id'] ?? '') === $b['booth_id']): ?>
                                    <p class="notice" role="alert"><?= e($errorMessage) ?></p>
                                <?php endif ?>
                                <div style="display:grid;grid-template-columns:1fr 1fr;gap:6px;">
                                    <label class="field">Giấy thực tế <input type="number" min="0" name="paper_remaining" value="<?= $paper ?>"></label>
                                    <label class="field">Mực (%) <input type="number" min="0" max="100" name="ink_remaining_percent" value="<?= $ink ?>"></label>
                                </div>
                                <select name="next_status">
                                    <option value="ready" <?= $b['operational_status'] === 'ready' ? 'selected' : '' ?>>Sẵn sàng</option>
                                    <option value="maintenance" <?= $b['operational_status'] === 'maintenance' ? 'selected' : '' ?>>Bảo trì</option>
                                    <option value="disabled" <?= $b['operational_status'] === 'disabled' ? 'selected' : '' ?>>Tạm khóa</option>
                                </select>
                                <input required name="note" placeholder="Nội dung kiểm tra kỹ thuật...">
                                <button class="button button-outline button-small" name="action" value="record_booth_inspection">Lưu kiểm tra</button>
                            </form>

                            <?php if ($invItems):
                                $consumables = array_values(array_filter($invItems, static fn($x) => ($x['item_type'] ?? '') === 'consumable' && in_array($x['supply_kind'] ?? 'other', ['paper', 'ink'], true)));
                                if ($consumables):
                                    $loadIdempKey = bin2hex(random_bytes(16));
                            ?>
                                <form method="post" style="display:grid;gap:6px;margin-top:0.75rem;padding-top:0.75rem;border-top:1px solid var(--line);">
                                    <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                                    <input type="hidden" name="branch" value="<?= e($site) ?>">
                                    <input type="hidden" name="page" value="equipment">
                                    <input type="hidden" name="booth_id" value="<?= e((string) $b['booth_id']) ?>">
                                    <input type="hidden" name="idempotency_key" value="<?= e($loadIdempKey) ?>">
                                    <strong style="font-size:0.85rem;">Nạp giấy / mực từ kho vào máy</strong>
                                    <select name="item_id">
                                        <?php foreach ($consumables as $it): ?>
                                            <option value="<?= e((string) $it['item_id']) ?>">
                                                <?= e((string) $it['name']) ?> [<?= e((string) ($it['supply_kind'] ?? 'other')) ?>] (tồn: <?= (int) $it['quantity_on_hand'] ?> <?= e((string) $it['unit']) ?><?= !empty($it['booth_units_per_stock_unit']) ? ' · 1=' . (int) $it['booth_units_per_stock_unit'] : '' ?>)
                                            </option>
                                        <?php endforeach ?>
                                    </select>
                                    <div style="display:grid;grid-template-columns:1fr 1fr 1fr;gap:6px;">
                                        <input type="number" min="1" max="100" name="warehouse_qty" value="1" title="SL xuất kho">
                                        <select name="target_kind">
                                            <option value="paper">+ Giấy (tờ)</option>
                                            <option value="ink">+ Mực (%)</option>
                                        </select>
                                        <input type="number" min="1" name="units_added" value="100" title="Số tờ / % nạp vào máy">
                                    </div>
                                    <button class="button button-outline button-small" name="action" value="load_booth_supplies">Xuất kho &amp; nạp vào máy</button>
                                </form>
                            <?php endif; endif ?>
                        <?php endif ?>

                        <?php if ($canManageBooths): ?>
                            <form method="post" style="display:flex;gap:6px;flex-wrap:wrap;margin-top:0.75rem;padding-top:0.75rem;border-top:1px solid var(--line);">
                                <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                                <input type="hidden" name="branch" value="<?= e($site) ?>">
                                <input type="hidden" name="page" value="equipment">
                                <input type="hidden" name="booth_id" value="<?= e((string) $b['booth_id']) ?>">
                                <input type="hidden" name="booth_label" value="<?= e((string) $b['display_name']) ?>">
                                <input type="hidden" name="token_label" value="<?= e((string) $b['booth_code']) ?>">
                                <button class="button button-primary button-small" name="action" value="issue_kiosk_token">Cấp mã Kiosk</button>
                                <?php if (!empty($b['has_active_token'])): ?>
                                    <button class="button button-outline button-small" name="action" value="revoke_kiosk_token">Thu hồi mã</button>
                                <?php endif ?>
                                <?php if (!empty($b['active_session_code'])): ?>
                                    <button class="button button-outline button-small" name="action" value="release_booth_session">Giải phóng lượt</button>
                                <?php endif ?>
                            </form>
                        <?php endif ?>
                    </article>
                <?php endforeach; endif ?>
            </div>

            <?php if ($canManageBooths): ?>
                <div class="panel" style="padding:1.25rem 1.5rem;">
                    <h2>Thêm phòng &amp; máy chụp mới</h2>
                    <form method="post" style="display:grid;grid-template-columns:repeat(auto-fit,minmax(160px,1fr));gap:10px;align-items:end;margin-top:0.75rem;">
                        <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                        <input type="hidden" name="branch" value="<?= e($site) ?>">
                        <input type="hidden" name="page" value="equipment">
                        <label class="field">Mã phòng/máy <input required name="code" placeholder="K03"></label>
                        <label class="field">Tên hiển thị <input required name="display_name" placeholder="Máy chụp K03"></label>
                        <label class="field">Concept <input name="concept" placeholder="Pink / Mirror"></label>
                        <label class="field">Giấy tối thiểu <input type="number" min="0" name="min_paper_required" value="8"></label>
                        <label class="field">Mực tối thiểu (%) <input type="number" min="0" max="100" name="min_ink_required" value="5"></label>
                        <button class="button button-primary" name="action" value="upsert_booth">Thêm phòng / máy</button>
                    </form>
                </div>
            <?php endif ?>

            <div class="panel">
                <div class="panel-heading"><h2>Danh sách thiết bị theo phòng</h2></div>
                <form method="get" style="display:flex;gap:8px;flex-wrap:wrap;padding:0 1.25rem 1rem;">
                    <input type="hidden" name="branch" value="<?= e($site) ?>">
                    <input type="hidden" name="page" value="equipment">
                    <select name="dtype">
                        <option value="">Mọi loại thiết bị</option>
                        <option value="camera" <?= ($_GET['dtype'] ?? '') === 'camera' ? 'selected' : '' ?>>Máy ảnh (Camera)</option>
                        <option value="printer" <?= ($_GET['dtype'] ?? '') === 'printer' ? 'selected' : '' ?>>Máy in (Printer)</option>
                        <option value="lighting" <?= ($_GET['dtype'] ?? '') === 'lighting' ? 'selected' : '' ?>>Đèn</option>
                        <option value="screen" <?= ($_GET['dtype'] ?? '') === 'screen' ? 'selected' : '' ?>>Màn hình</option>
                    </select>
                    <select name="dstatus">
                        <option value="">Mọi trạng thái</option>
                        <option value="ready" <?= ($_GET['dstatus'] ?? '') === 'ready' ? 'selected' : '' ?>>Sẵn sàng</option>
                        <option value="maintenance" <?= ($_GET['dstatus'] ?? '') === 'maintenance' ? 'selected' : '' ?>>Bảo trì</option>
                        <option value="faulty" <?= ($_GET['dstatus'] ?? '') === 'faulty' ? 'selected' : '' ?>>Hỏng thiết bị</option>
                    </select>
                    <button class="button button-outline button-small">Lọc thiết bị</button>
                </form>
                <div class="table-scroll">
                    <table>
                        <thead>
                            <tr><th>Mã / Tên</th><th>Loại</th><th>Phòng</th><th>Số sê-ri</th><th>Trạng thái</th><?php if ($canTechOrManager): ?><th>Cập nhật</th><?php endif ?></tr>
                        </thead>
                        <tbody>
                            <?php if (!$opsDevices): ?>
                                <tr><td colspan="6" class="muted">Chưa có thiết bị con nào được khai báo.</td></tr>
                            <?php else: foreach ($opsDevices as $dev):
                                [$dBadge, $dText] = $statusLabels[$dev['status'] ?? 'ready'] ?? ['neutral', $dev['status']];
                            ?>
                                <tr>
                                    <td><strong><?= e((string) $dev['name']) ?></strong><small><?= e((string) $dev['code']) ?></small></td>
                                    <td><?= e((string) $dev['device_type']) ?></td>
                                    <td><?= e((string) $dev['booth_name']) ?></td>
                                    <td><code><?= e((string) ($dev['serial_number'] ?: '-')) ?></code></td>
                                    <td><span class="badge <?= e($dBadge) ?>"><?= e($dText) ?></span></td>
                                    <?php if ($canTechOrManager): ?>
                                        <td>
                                            <form method="post" style="display:flex;gap:6px;flex-wrap:wrap;align-items:center;">
                                                <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                                                <input type="hidden" name="branch" value="<?= e($site) ?>">
                                                <input type="hidden" name="page" value="equipment">
                                                <input type="hidden" name="device_id" value="<?= e((string) $dev['id']) ?>">
                                                <input type="hidden" name="booth_id" value="<?= e((string) ($dev['booth_id'] ?? '')) ?>">
                                                <input type="hidden" name="device_type" value="<?= e((string) $dev['device_type']) ?>">
                                                <select name="status">
                                                    <option value="ready" <?= $dev['status'] === 'ready' ? 'selected' : '' ?>>Sẵn sàng</option>
                                                    <option value="maintenance" <?= $dev['status'] === 'maintenance' ? 'selected' : '' ?>>Bảo trì</option>
                                                    <option value="faulty" <?= $dev['status'] === 'faulty' ? 'selected' : '' ?>>Hỏng</option>
                                                    <option value="retired" <?= $dev['status'] === 'retired' ? 'selected' : '' ?>>Ngừng dùng</option>
                                                </select>
                                                <input name="technical_note" value="<?= e((string) ($dev['technical_note'] ?? '')) ?>" placeholder="Ghi chú kỹ thuật" style="width:150px;">
                                                <button class="button button-outline button-small" name="action" value="upsert_booth_device">Lưu</button>
                                            </form>
                                        </td>
                                    <?php endif ?>
                                </tr>
                            <?php endforeach; endif ?>
                        </tbody>
                    </table>
                </div>
                <?php if ($canManageBooths): ?>
                    <form method="post" style="display:grid;grid-template-columns:repeat(auto-fit,minmax(145px,1fr));gap:8px;align-items:end;padding:1rem 1.25rem;border-top:1px solid var(--line);">
                        <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                        <input type="hidden" name="branch" value="<?= e($site) ?>">
                        <input type="hidden" name="page" value="equipment">
                        <label class="field">Mã thiết bị <input required name="code" placeholder="CAM-01"></label>
                        <label class="field">Tên thiết bị <input required name="name" placeholder="Canon R50"></label>
                        <label class="field">Loại
                            <select name="device_type">
                                <option value="camera">Máy ảnh</option>
                                <option value="printer">Máy in</option>
                                <option value="lighting">Đèn</option>
                                <option value="screen">Màn hình</option>
                                <option value="other">Khác</option>
                            </select>
                        </label>
                        <label class="field">Thuộc phòng
                            <select name="booth_id">
                                <option value="">Kho dự phòng</option>
                                <?php foreach ($opsBooths as $b): ?>
                                    <option value="<?= e((string) $b['booth_id']) ?>"><?= e((string) $b['display_name']) ?></option>
                                <?php endforeach ?>
                            </select>
                        </label>
                        <label class="field">Serial <input name="serial_number"></label>
                        <button class="button button-primary" name="action" value="upsert_booth_device">Thêm thiết bị</button>
                    </form>
                <?php endif ?>
            </div>
        <?php endif ?>

        <?php if ($page === 'incidents' && $canIncidents): ?>
            <div class="page-heading">
                <div>
                    <span class="eyebrow">UC04 · QUY TRÌNH SỰ CỐ &amp; BẢO TRÌ</span>
                    <h1>Báo cáo và xử lý sự cố thiết bị</h1>
                    <p>Ghi nhận sự cố bảo toàn nguyên vẹn đơn/ảnh khách hàng, tiếp nhận phân công kỹ thuật, cập nhật xử lý và kiểm tra điều kiện đưa máy về Sẵn sàng.</p>
                </div>
            </div>

            <div class="panel" style="padding:1.25rem 1.5rem;">
                <h2>Ghi nhận sự cố mới (UC04)</h2>
                <form method="post" style="display:grid;grid-template-columns:repeat(auto-fit,minmax(170px,1fr));gap:10px;align-items:end;margin-top:0.75rem;">
                    <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                    <input type="hidden" name="branch" value="<?= e($site) ?>">
                    <input type="hidden" name="page" value="incidents">
                    <label class="field">Máy chụp
                        <select name="booth_id" required>
                            <?php foreach ($opsBooths as $b): ?>
                                <option value="<?= e((string) $b['booth_id']) ?>"><?= e((string) $b['display_name']) ?> (<?= e((string) $b['booth_code']) ?>)</option>
                            <?php endforeach ?>
                        </select>
                    </label>
                    <label class="field">Thiết bị (nếu rõ)
                        <select name="device_id">
                            <option value="">Toàn buồng / chưa rõ</option>
                            <?php foreach ($opsDevices as $d): ?>
                                <option value="<?= e((string) $d['id']) ?>"><?= e((string) $d['name']) ?> (<?= e((string) $d['booth_name']) ?>)</option>
                            <?php endforeach ?>
                        </select>
                    </label>
                    <label class="field">Mã đơn ảnh hưởng (nếu có) <input name="order_code" placeholder="VD: PR2612..."></label>
                    <label class="field">Mức độ
                        <select name="severity">
                            <option value="low">Thấp</option>
                            <option value="medium" selected>Trung bình</option>
                            <option value="high">Cao (chuyển Bảo trì)</option>
                            <option value="critical">Nghiêm trọng (dừng máy)</option>
                        </select>
                    </label>
                    <label class="field" style="grid-column:span 2;">Mô tả sự cố * <input required name="summary" placeholder="VD: Kẹt giấy máy in giữa ca, không ảnh hưởng ảnh số"></label>
                    <label><input type="checkbox" name="pause_booth"> Tạm chuyển máy sang Bảo trì</label>
                    <button class="button button-primary" name="action" value="open_incident">Gửi phiếu sự cố</button>
                </form>
            </div>

            <div class="panel">
                <div class="panel-heading"><h2>Danh sách phiếu sự cố</h2></div>
                <div class="table-scroll">
                    <table>
                        <thead>
                            <tr><th>Máy / Thiết bị</th><th>Mức độ &amp; Mô tả</th><th>Nhân sự</th><th>Trạng thái</th><th>Xử lý UC04</th></tr>
                        </thead>
                        <tbody>
                            <?php if (!$incidentsList): ?>
                                <tr><td colspan="5" class="muted">Chưa có phiếu sự cố nào tại cơ sở.</td></tr>
                            <?php else: foreach ($incidentsList as $inc):
                                [$iBadge, $iText] = $statusLabels[$inc['status'] ?? 'open'] ?? ['neutral', $inc['status']];
                            ?>
                                <tr>
                                    <td>
                                        <strong><?= e((string) $inc['booth_name']) ?></strong>
                                        <small><?= e((string) ($inc['device_name'] ?: 'Toàn buồng chụp')) ?><?= !empty($inc['order_code']) ? ' · Đơn ' . e((string) $inc['order_code']) : '' ?></small>
                                    </td>
                                    <td>
                                        <span class="badge neutral"><?= e((string) $inc['severity']) ?></span>
                                        <p style="margin:4px 0 0;"><?= e((string) $inc['summary']) ?></p>
                                        <?php if (!empty($inc['resolution_note'])): ?>
                                            <small class="muted">Kết quả: <?= e((string) $inc['resolution_note']) ?></small>
                                        <?php endif ?>
                                    </td>
                                    <td>
                                        <small>Báo: <?= e((string) $inc['opened_by_email']) ?></small>
                                        <small>Nhận: <?= e((string) ($inc['assigned_to_email'] ?: '-')) ?></small>
                                        <small>Đóng: <?= e((string) ($inc['resolved_by_email'] ?: '-')) ?></small>
                                    </td>
                                    <td><span class="badge <?= e($iBadge) ?>"><?= e($iText) ?></span></td>
                                    <td>
                                        <?php if ($canTechOrManager && ($inc['status'] ?? '') === 'open'): ?>
                                            <form method="post" style="display:flex;gap:6px;flex-wrap:wrap;">
                                                <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                                                <input type="hidden" name="branch" value="<?= e($site) ?>">
                                                <input type="hidden" name="page" value="incidents">
                                                <input type="hidden" name="incident_id" value="<?= e((string) $inc['id']) ?>">
                                                <input name="note" placeholder="Ghi chú tiếp nhận" style="width:140px;">
                                                <button class="button button-primary button-small" name="action" value="claim_incident">Tiếp nhận</button>
                                            </form>
                                        <?php elseif ($canTechOrManager && in_array($inc['status'] ?? '', ['in_progress', 'escalated'], true)): ?>
                                            <form method="post" style="display:grid;gap:6px;min-width:240px;">
                                                <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                                                <input type="hidden" name="branch" value="<?= e($site) ?>">
                                                <input type="hidden" name="page" value="incidents">
                                                <input type="hidden" name="incident_id" value="<?= e((string) $inc['id']) ?>">
                                                <div style="display:flex;gap:6px;">
                                                    <select name="next_status">
                                                        <option value="in_progress">Đang xử lý</option>
                                                        <option value="escalated">Chuyển Quản lý</option>
                                                    </select>
                                                    <input name="note" placeholder="Cập nhật tiến độ...">
                                                    <button class="button button-outline button-small" name="action" value="update_incident">Cập nhật</button>
                                                </div>
                                                <div style="display:flex;gap:6px;flex-wrap:wrap;">
                                                    <input type="number" min="0" name="paper_remaining" placeholder="Giấy" style="width:70px;">
                                                    <input type="number" min="0" max="100" name="ink_remaining_percent" placeholder="Mực %" style="width:75px;">
                                                    <input name="resolution_note" placeholder="Kết quả khắc phục (khi đóng)..." style="flex:1;">
                                                </div>
                                                <label style="font-size:0.8rem;"><input type="checkbox" name="return_booth_ready"> Xác nhận đạt điều kiện &amp; đưa máy về Sẵn sàng</label>
                                                <button class="button button-primary button-small" name="action" value="resolve_incident">Hoàn tất xử lý &amp; Đóng phiếu</button>
                                            </form>
                                        <?php else: ?>
                                            <span class="muted">Đã xử lý</span>
                                        <?php endif ?>
                                    </td>
                                </tr>
                            <?php endforeach; endif ?>
                        </tbody>
                    </table>
                </div>
            </div>

            <div class="panel">
                <div class="panel-heading"><h2>Nhật ký kiểm tra &amp; bảo trì thiết bị</h2></div>
                <div class="table-scroll">
                    <table>
                        <thead><tr><th>Thời điểm</th><th>Máy / Thiết bị</th><th>Thao tác</th><th>Người thực hiện</th><th>Nội dung</th></tr></thead>
                        <tbody>
                            <?php if (!$maintenanceLogs): ?>
                                <tr><td colspan="5" class="muted">Chưa có nhật ký kiểm tra bảo trì nào.</td></tr>
                            <?php else: foreach ($maintenanceLogs as $log): ?>
                                <tr>
                                    <td><?= e((string) $log['recorded_at']) ?></td>
                                    <td><strong><?= e((string) $log['booth_name']) ?></strong><small><?= e((string) ($log['device_name'] ?: '')) ?></small></td>
                                    <td><code><?= e((string) $log['action_type']) ?></code></td>
                                    <td><?= e((string) $log['actor_email']) ?></td>
                                    <td><?= e((string) $log['note']) ?></td>
                                </tr>
                            <?php endforeach; endif ?>
                        </tbody>
                    </table>
                </div>
            </div>
        <?php endif ?>

        <?php if ($page === 'inventory' && $canInventory): ?>
            <div class="page-heading">
                <div>
                    <span class="eyebrow">KHO VẬT TƯ &amp; PHỤ KIỆN CƠ SỞ</span>
                    <h1>Quản lý tồn kho, biến động &amp; phụ kiện</h1>
                    <p>Tách biệt kho cơ sở với giấy/mực trong máy. Mọi biến động dùng PostgreSQL transaction nguyên tử, không cho xuất vượt tồn và không thể sửa/xóa lịch sử.</p>
                </div>
            </div>

            <div class="stats-grid">
                <div class="stat-card"><span>Mặt hàng theo dõi</span><strong><?= count($invItems) ?></strong><small>Tại cơ sở đang chọn</small></div>
                <div class="stat-card"><span>Cảnh báo tồn thấp</span><strong><?= $lowStockCount ?></strong><small>Chạm hoặc dưới định mức</small></div>
                <div class="stat-card"><span>Tổng phụ kiện hỏng/mất</span><strong><?= array_sum(array_column($invItems, 'damaged_quantity')) ?></strong><small>Ghi nhận khi kiểm kê</small></div>
                <div class="stat-card"><span>Giao dịch kho gần đây</span><strong><?= count((array) ($inventoryData['movements'] ?? [])) ?></strong><small>Lịch sử bất biến</small></div>
            </div>

            <div class="panel" style="padding:1.25rem 1.5rem;">
                <form method="get" style="display:flex;gap:10px;flex-wrap:wrap;align-items:end;">
                    <input type="hidden" name="branch" value="<?= e($site) ?>">
                    <input type="hidden" name="page" value="inventory">
                    <label class="field">Tìm SKU / Tên <input name="iq" value="<?= e((string) ($_GET['iq'] ?? '')) ?>" placeholder="Giấy in, Kính..."></label>
                    <label class="field">Loại
                        <select name="itype">
                            <option value="">Tất cả</option>
                            <option value="consumable" <?= ($_GET['itype'] ?? '') === 'consumable' ? 'selected' : '' ?>>Vật tư tiêu hao</option>
                            <option value="accessory" <?= ($_GET['itype'] ?? '') === 'accessory' ? 'selected' : '' ?>>Phụ kiện chụp ảnh</option>
                        </select>
                    </label>
                    <label><input type="checkbox" name="low_only" value="1" <?= !empty($_GET['low_only']) ? 'checked' : '' ?>> Chỉ hiện sắp hết</label>
                    <button class="button button-primary" type="submit">Lọc kho</button>
                </form>
            </div>

            <div class="panel">
                <div class="panel-heading"><h2>Tồn kho vật tư &amp; phụ kiện tại cơ sở</h2></div>
                <div class="table-scroll">
                    <table>
                        <thead><tr><th>SKU / Mặt hàng</th><th>Loại</th><th>Tồn dùng được / Định mức</th><th>Hỏng</th><th>Tình trạng</th><?php if ($canOps): ?><th>Nhập / Xuất / Kiểm kê</th><?php endif ?></tr></thead>
                        <tbody>
                            <?php if (!$invItems): ?>
                                <tr><td colspan="6" class="muted">Chưa có mặt hàng nào tại cơ sở này.</td></tr>
                            <?php else: foreach ($invItems as $it): ?>
                                <tr>
                                    <td><strong><?= e((string) $it['name']) ?></strong><small><?= e((string) $it['sku']) ?> · <?= e((string) $it['unit']) ?></small></td>
                                    <td><?= ($it['item_type'] ?? '') === 'accessory' ? 'Phụ kiện' : 'Vật tư' ?></td>
                                    <td><strong><?= (int) $it['quantity_on_hand'] ?></strong> / <?= (int) $it['minimum_quantity'] ?> <?= e((string) $it['unit']) ?></td>
                                    <td><?= (int) $it['damaged_quantity'] ?></td>
                                    <td>
                                        <?php if (!empty($it['is_low'])): ?>
                                            <span class="badge warning">Cần bổ sung</span>
                                        <?php else: ?>
                                            <span class="badge success">Đủ dùng</span>
                                        <?php endif ?>
                                    </td>
                                    <?php if ($canOps):
                                        $moveIdempKey = bin2hex(random_bytes(16));
                                    ?>
                                        <td>
                                            <form method="post" style="display:flex;gap:6px;flex-wrap:wrap;align-items:center;">
                                                <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                                                <input type="hidden" name="branch" value="<?= e($site) ?>">
                                                <input type="hidden" name="page" value="inventory">
                                                <input type="hidden" name="item_id" value="<?= e((string) $it['item_id']) ?>">
                                                <input type="hidden" name="idempotency_key" value="<?= e($moveIdempKey) ?>">
                                                <select name="reason">
                                                    <?php if (in_array($role, ['owner', 'manager'], true)): ?>
                                                        <option value="receipt">Nhập kho (+)</option>
                                                    <?php endif ?>
                                                    <option value="usage">Xuất kho (-)</option>
                                                    <?php if (in_array($role, ['owner', 'manager'], true)): ?>
                                                        <option value="stocktake">Kiểm kê</option>
                                                    <?php endif ?>
                                                    <option value="damaged">Báo hỏng (-)</option>
                                                    <?php if (in_array($role, ['owner', 'manager'], true)): ?>
                                                        <option value="adjustment">Điều chỉnh chênh lệch</option>
                                                    <?php endif ?>
                                                </select>
                                                <?php if (in_array($role, ['owner', 'manager'], true)): ?>
                                                    <select name="direction">
                                                        <option value="out">Giảm (-)</option>
                                                        <option value="in">Tăng (+)</option>
                                                    </select>
                                                <?php else: ?>
                                                    <input type="hidden" name="direction" value="out">
                                                <?php endif ?>
                                                <input type="number" min="1" name="quantity" value="1" style="width:70px;">
                                                <input name="note" placeholder="Lý do / ghi chú..." style="width:140px;">
                                                <button class="button button-outline button-small" name="action" value="record_stock_movement">Ghi nhận</button>
                                            </form>
                                        </td>
                                    <?php endif ?>
                                </tr>
                            <?php endforeach; endif ?>
                        </tbody>
                    </table>
                </div>
                <?php if ($isOwner): ?>
                    <form method="post" style="display:grid;grid-template-columns:repeat(auto-fit,minmax(140px,1fr));gap:8px;align-items:end;padding:1rem 1.25rem;border-top:1px solid var(--line);">
                        <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                        <input type="hidden" name="branch" value="<?= e($site) ?>">
                        <input type="hidden" name="page" value="inventory">
                        <label class="field">SKU (Owner) <input required name="sku" placeholder="VT-PAPER"></label>
                        <label class="field">Tên mặt hàng <input required name="name" placeholder="Giấy in 10x15"></label>
                        <label class="field">Loại
                            <select name="item_type">
                                <option value="consumable">Vật tư</option>
                                <option value="accessory">Phụ kiện</option>
                            </select>
                        </label>
                        <label class="field">Nhóm nạp máy
                            <select name="supply_kind">
                                <option value="">Tự nhận diện</option>
                                <option value="paper">Giấy in (paper)</option>
                                <option value="ink">Mực in (ink)</option>
                                <option value="accessory">Phụ kiện</option>
                                <option value="other">Khác</option>
                            </select>
                        </label>
                        <label class="field">Đơn vị <input required name="unit" value="tờ"></label>
                        <label class="field">Quy đổi / đơn vị <input type="number" min="1" max="1000" name="booth_units_per_stock_unit" placeholder="VD: 200"></label>
                        <label class="field">Định mức thấp <input type="number" min="0" name="minimum_quantity" value="50"></label>
                        <label class="field">Tồn đầu kỳ <input type="number" min="0" name="opening_qty" value="0"></label>
                        <button class="button button-primary" name="action" value="upsert_inventory_item">Thêm / Cập nhật danh mục (Owner)</button>
                    </form>
                <?php endif ?>
                <?php if ($canManageBooths && !empty($globalInventoryCatalog)): ?>
                    <form method="post" style="display:grid;grid-template-columns:repeat(auto-fit,minmax(150px,1fr));gap:8px;align-items:end;padding:1rem 1.25rem;border-top:1px solid var(--line);">
                        <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                        <input type="hidden" name="branch" value="<?= e($site) ?>">
                        <input type="hidden" name="page" value="inventory">
                        <label class="field">Mặt hàng dùng chung
                            <select name="item_id" required>
                                <?php foreach ($globalInventoryCatalog as $gc): ?>
                                    <option value="<?= e((string) $gc['id']) ?>"><?= e((string) $gc['sku']) ?> · <?= e((string) $gc['name']) ?></option>
                                <?php endforeach ?>
                            </select>
                        </label>
                        <label class="field">Định mức tại cơ sở <input type="number" min="0" name="minimum_quantity" value="5"></label>
                        <label class="field">Tồn đầu kỳ (nếu mới) <input type="number" min="0" name="opening_qty" value="0"></label>
                        <button class="button button-outline" name="action" value="upsert_branch_inventory_config">Gắn vào cơ sở / Lưu định mức</button>
                    </form>
                <?php endif ?>
            </div>

            <div class="dashboard-grid">
                <div class="panel">
                    <div class="panel-heading"><h2>Phụ kiện định danh từng chiếc</h2></div>
                    <div class="table-scroll">
                        <table>
                            <thead><tr><th>Mã</th><th>Tên phụ kiện</th><th>Trạng thái</th><th>Ghi chú</th></tr></thead>
                            <tbody>
                                <?php $accUnits = (array) ($inventoryData['accessory_units'] ?? []);
                                if (!$accUnits): ?>
                                    <tr><td colspan="4" class="muted">Chưa có mã phụ kiện riêng nào.</td></tr>
                                <?php else: foreach ($accUnits as $au):
                                    [$aBadge, $aText] = $statusLabels[$au['status'] ?? 'available'] ?? ['neutral', $au['status']];
                                ?>
                                    <tr>
                                        <td><code><?= e((string) $au['accessory_code']) ?></code></td>
                                        <td><?= e((string) $au['item_name']) ?></td>
                                        <td><span class="badge <?= e($aBadge) ?>"><?= e($aText) ?></span></td>
                                        <td><?= e((string) ($au['condition_note'] ?? '')) ?></td>
                                    </tr>
                                <?php endforeach; endif ?>
                            </tbody>
                        </table>
                    </div>
                    <?php if ($canOps && array_filter($invItems, static fn($x) => ($x['item_type'] ?? '') === 'accessory')): ?>
                        <form method="post" style="display:flex;gap:8px;flex-wrap:wrap;padding:1rem 1.25rem;border-top:1px solid var(--line);">
                            <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                            <input type="hidden" name="branch" value="<?= e($site) ?>">
                            <input type="hidden" name="page" value="inventory">
                            <select name="item_id">
                                <?php foreach ($invItems as $it): if (($it['item_type'] ?? '') !== 'accessory') continue; ?>
                                    <option value="<?= e((string) $it['item_id']) ?>"><?= e((string) $it['name']) ?></option>
                                <?php endforeach ?>
                            </select>
                            <input required name="accessory_code" placeholder="PK-001" style="width:110px;">
                            <select name="status">
                                <option value="available">Sẵn sàng</option>
                                <option value="in_use">Đang dùng</option>
                                <option value="damaged">Hư hỏng</option>
                                <option value="retired">Ngừng dùng</option>
                            </select>
                            <input name="condition_note" placeholder="Tình trạng..." style="flex:1;">
                            <button class="button button-outline button-small" name="action" value="upsert_accessory_unit">Lưu phụ kiện</button>
                        </form>
                    <?php endif ?>
                </div>

                <div class="panel">
                    <div class="panel-heading"><h2>Lịch sử nhập / xuất / kiểm kê (Bất biến)</h2></div>
                    <div class="table-scroll">
                        <table>
                            <thead><tr><th>Thời điểm</th><th>Mặt hàng</th><th>Loại</th><th>Biến động</th><th>Người ghi</th></tr></thead>
                            <tbody>
                                <?php $movs = (array) ($inventoryData['movements'] ?? []);
                                if (!$movs): ?>
                                    <tr><td colspan="5" class="muted">Chưa có biến động kho nào.</td></tr>
                                <?php else: foreach ($movs as $mv): ?>
                                    <tr>
                                        <td><?= e((string) $mv['recorded_at']) ?></td>
                                        <td><strong><?= e((string) $mv['item_name']) ?></strong><small><?= e((string) ($mv['note'] ?? '')) ?></small></td>
                                        <td><code><?= e((string) $mv['reason']) ?></code></td>
                                        <td><?= (int) $mv['delta'] >= 0 ? '+' . (int) $mv['delta'] : (int) $mv['delta'] ?> (sau: <?= (int) ($mv['quantity_after'] ?? 0) ?>)</td>
                                        <td><?= e((string) $mv['actor_email']) ?></td>
                                    </tr>
                                <?php endforeach; endif ?>
                            </tbody>
                        </table>
                    </div>
                </div>
            </div>
        <?php endif ?>

        <?php if ($page === 'media' && $canMedia):
            $mFolders = (array) ($mediaLibrary['folders'] ?? []);
            $mAssets = (array) ($mediaLibrary['assets'] ?? []);
        ?>
            <div class="page-heading">
                <div>
                    <span class="eyebrow">KHO TƯ LIỆU MEDIA PRIVATE · BUCKET MEDIA-LIBRARY</span>
                    <h1>Quản lý thư mục và tư liệu Media</h1>
                    <p>Tư liệu được lưu tách biệt tại bucket private <code>media-library</code>, không trộn với ảnh khách hàng (<code>customer-photos</code>).</p>
                </div>
            </div>

            <div class="dashboard-grid">
                <div class="panel" style="padding:1.25rem 1.5rem;">
                    <h2>Tạo thư mục tư liệu</h2>
                    <form method="post" style="display:grid;gap:0.75rem;margin-top:0.75rem;">
                        <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                        <input type="hidden" name="branch" value="<?= e($site) ?>">
                        <input type="hidden" name="page" value="media">
                        <label class="field">Thư mục cha
                            <select name="parent_folder_id">
                                <option value="">Thư mục gốc</option>
                                <?php foreach ($mFolders as $mf): ?>
                                    <option value="<?= e((string) $mf['id']) ?>"><?= e((string) $mf['name']) ?></option>
                                <?php endforeach ?>
                            </select>
                        </label>
                        <label class="field">Tên thư mục * <input required name="name" placeholder="VD: Khung Noel 2026"></label>
                        <label class="field">Mô tả <input name="description" placeholder="Ghi chú ngắn..."></label>
                        <button class="button button-outline" name="action" value="upsert_media_folder">Tạo thư mục</button>
                    </form>
                </div>

                <div class="panel" style="padding:1.25rem 1.5rem;">
                    <h2>Upload tệp tư liệu mới</h2>
                    <form method="post" enctype="multipart/form-data" style="display:grid;gap:0.75rem;margin-top:0.75rem;">
                        <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                        <input type="hidden" name="branch" value="<?= e($site) ?>">
                        <input type="hidden" name="page" value="media">
                        <label class="field">Thư mục
                            <select name="folder_id">
                                <option value="">Chưa phân thư mục</option>
                                <?php foreach ($mFolders as $mf): ?>
                                    <option value="<?= e((string) $mf['id']) ?>"><?= e((string) $mf['name']) ?></option>
                                <?php endforeach ?>
                            </select>
                        </label>
                        <label class="field">Tên tư liệu * <input required name="name" placeholder="VD: Overlay Giáng Sinh PNG"></label>
                        <div style="display:grid;grid-template-columns:1fr 1fr;gap:8px;">
                            <label class="field">Phân loại
                                <select name="asset_kind">
                                    <option value="frame">Khung ảnh (frame)</option>
                                    <option value="background">Phông nền (background)</option>
                                    <option value="decoration">Sticker / trang trí</option>
                                </select>
                            </label>
                            <label class="field">Tệp (JPG/PNG/WebP/PDF/MP4, &le;25MB) *
                                <input required type="file" name="media_file" accept=".jpg,.jpeg,.png,.webp,.pdf,.mp4">
                            </label>
                        </div>
                        <label class="field">Mô tả <input name="description" placeholder="Thông tin sử dụng..."></label>
                        <button class="button button-primary" name="action" value="upload_media_asset">Upload lên Media Library</button>
                    </form>
                </div>
            </div>

            <div class="panel" style="padding:1.25rem 1.5rem;">
                <form method="get" style="display:flex;gap:10px;flex-wrap:wrap;align-items:end;">
                    <input type="hidden" name="branch" value="<?= e($site) ?>">
                    <input type="hidden" name="page" value="media">
                    <label class="field">Thư mục
                        <select name="folder">
                            <option value="">Tất cả</option>
                            <?php foreach ($mFolders as $mf): ?>
                                <option value="<?= e((string) $mf['id']) ?>" <?= ($_GET['folder'] ?? '') === $mf['id'] ? 'selected' : '' ?>><?= e((string) $mf['name']) ?></option>
                            <?php endforeach ?>
                        </select>
                    </label>
                    <label class="field">Loại
                        <select name="kind">
                            <option value="">Tất cả</option>
                            <option value="frame" <?= ($_GET['kind'] ?? '') === 'frame' ? 'selected' : '' ?>>Frame</option>
                            <option value="background" <?= ($_GET['kind'] ?? '') === 'background' ? 'selected' : '' ?>>Background</option>
                            <option value="decoration" <?= ($_GET['kind'] ?? '') === 'decoration' ? 'selected' : '' ?>>Decoration</option>
                        </select>
                    </label>
                    <label class="field">Trạng thái
                        <select name="mstatus">
                            <option value="active" <?= ($_GET['mstatus'] ?? 'active') === 'active' ? 'selected' : '' ?>>Đang dùng</option>
                            <option value="archived" <?= ($_GET['mstatus'] ?? '') === 'archived' ? 'selected' : '' ?>>Đã lưu trữ</option>
                            <option value="deleting" <?= ($_GET['mstatus'] ?? '') === 'deleting' ? 'selected' : '' ?>>Chờ xóa Storage</option>
                            <option value="all" <?= ($_GET['mstatus'] ?? '') === 'all' ? 'selected' : '' ?>>Tất cả</option>
                        </select>
                    </label>
                    <label class="field">Từ khóa <input name="mq" value="<?= e((string) ($_GET['mq'] ?? '')) ?>" placeholder="Tên tệp..."></label>
                    <button class="button button-primary" type="submit">Tìm tư liệu</button>
                </form>
            </div>

            <?php if ($canManageBooths && !empty($mediaCleanupJobs)): ?>
                <div class="panel" style="padding:1rem 1.25rem;border-color:var(--danger);">
                    <strong>Tác vụ dọn dẹp Storage đang chờ xử lý (<?= count($mediaCleanupJobs) ?>)</strong>
                    <ul style="margin:0.5rem 0 0;padding-left:1.2rem;font-size:0.85rem;">
                        <?php foreach ($mediaCleanupJobs as $cj): ?>
                            <li>
                                <code><?= e((string) $cj['object_path']) ?></code> · <?= e((string) $cj['reason']) ?> (thử: <?= (int) $cj['retry_count'] ?>)
                                <?php if (!empty($cj['last_error'])): ?> — <?= e((string) $cj['last_error']) ?><?php endif ?>
                                <?php if (!empty($cj['asset_id'])): ?>
                                    <form method="post" style="display:inline-block;margin-left:8px;">
                                        <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                                        <input type="hidden" name="branch" value="<?= e($site) ?>">
                                        <input type="hidden" name="page" value="media">
                                        <input type="hidden" name="asset_id" value="<?= e((string) $cj['asset_id']) ?>">
                                        <button class="button button-outline button-small" name="action" value="delete_media_asset">Thử xóa lại</button>
                                    </form>
                                <?php endif ?>
                            </li>
                        <?php endforeach ?>
                    </ul>
                </div>
            <?php endif ?>

            <div class="panel">
                <div class="panel-heading"><h2>Danh sách tư liệu (<?= count($mAssets) ?>)</h2></div>
                <div class="table-scroll">
                    <table>
                        <thead><tr><th>Tư liệu</th><th>Thư mục / Loại</th><th>Tệp / Dung lượng</th><th>Người tạo &amp; Cập nhật</th><th>Thao tác</th></tr></thead>
                        <tbody>
                            <?php if (!$mAssets): ?>
                                <tr><td colspan="5" class="muted">Chưa có tư liệu nào trong phạm vi lọc.</td></tr>
                            <?php else: foreach ($mAssets as $ma):
                                [$mBadge, $mText] = $statusLabels[$ma['status'] ?? 'active'] ?? ['neutral', $ma['status']];
                            ?>
                                <tr>
                                    <td><strong><?= e((string) $ma['name']) ?></strong><small><?= e((string) ($ma['description'] ?? '')) ?></small></td>
                                    <td><?= e((string) ($ma['folder_name'] ?: 'Thư mục gốc')) ?> · <code><?= e((string) $ma['asset_kind']) ?></code> <span class="badge <?= e($mBadge) ?>"><?= e($mText) ?></span></td>
                                    <td><code><?= e((string) $ma['file_name']) ?></code><small><?= e((string) $ma['mime_type']) ?> · <?= number_format((int) $ma['byte_size']) ?> B</small></td>
                                    <td><small><?= e((string) ($ma['created_by_email'] ?? '-')) ?></small><small><?= e((string) ($ma['updated_at'] ?? '')) ?></small></td>
                                    <td>
                                        <div style="display:flex;gap:6px;flex-wrap:wrap;align-items:center;">
                                            <a class="button button-outline button-small" href="api/media/download?branch=<?= e($site) ?>&amp;asset_id=<?= e((string) $ma['id']) ?>" target="_blank" rel="noopener">Tải xuống</a>
                                            <form method="post" style="display:inline-flex;gap:6px;align-items:center;">
                                                <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                                                <input type="hidden" name="branch" value="<?= e($site) ?>">
                                                <input type="hidden" name="page" value="media">
                                                <input type="hidden" name="asset_id" value="<?= e((string) $ma['id']) ?>">
                                                <input type="hidden" name="folder_id" value="<?= e((string) ($ma['folder_id'] ?? '')) ?>">
                                                <input type="hidden" name="asset_kind" value="<?= e((string) $ma['asset_kind']) ?>">
                                                <input type="hidden" name="description" value="<?= e((string) ($ma['description'] ?? '')) ?>">
                                                <input name="name" value="<?= e((string) $ma['name']) ?>" style="width:130px;">
                                                <select name="status">
                                                    <option value="active" <?= $ma['status'] === 'active' ? 'selected' : '' ?>>Active</option>
                                                    <option value="archived" <?= $ma['status'] === 'archived' ? 'selected' : '' ?>>Lưu trữ</option>
                                                </select>
                                                <button class="button button-outline button-small" name="action" value="update_media_asset">Lưu</button>
                                                <?php if ($canManageBooths): ?>
                                                    <button class="button button-outline button-small" name="action" value="delete_media_asset">Xóa</button>
                                                <?php endif ?>
                                            </form>
                                        </div>
                                    </td>
                                </tr>
                            <?php endforeach; endif ?>
                        </tbody>
                    </table>
                </div>
            </div>
        <?php endif ?>

        <?php if ($page === 'photos' && $canPhotoSupport): ?>
            <div class="page-heading">
                <div>
                    <span class="eyebrow">UC02 &amp; UC03 · HỖ TRỢ ẢNH KHÁCH HÀNG</span>
                    <h1>Tra cứu bộ ảnh khách &amp; Cấp lại QR</h1>
                    <p>Tìm theo mã đơn, mã giao dịch, mã lượt chụp hoặc thời gian chụp tại cơ sở. Đối chiếu chứng từ trước khi cấp lại QR.</p>
                </div>
            </div>

            <div class="panel" style="padding:1.25rem 1.5rem;">
                <form method="get" style="display:grid;grid-template-columns:repeat(auto-fit,minmax(170px,1fr));gap:10px;align-items:end;">
                    <input type="hidden" name="branch" value="<?= e($site) ?>">
                    <input type="hidden" name="page" value="photos">
                    <label class="field">Mã đơn / giao dịch / lượt chụp
                        <input name="q" value="<?= e((string) ($_GET['q'] ?? '')) ?>" placeholder="VD: PR..., SS-...">
                    </label>
                    <label class="field">Máy chụp
                        <select name="booth">
                            <option value="">Tất cả máy</option>
                            <?php foreach ($kiosks as $k): ?>
                                <option value="<?= e((string) $k['booth_id']) ?>" <?= ($_GET['booth'] ?? '') === $k['booth_id'] ? 'selected' : '' ?>>
                                    <?= e((string) $k['display_name']) ?>
                                </option>
                            <?php endforeach ?>
                        </select>
                    </label>
                    <label class="field">Chụp từ lúc
                        <input type="datetime-local" name="date_from" value="<?= e((string) ($_GET['date_from'] ?? '')) ?>">
                    </label>
                    <label class="field">Đến lúc
                        <input type="datetime-local" name="date_to" value="<?= e((string) ($_GET['date_to'] ?? '')) ?>">
                    </label>
                    <button class="button button-primary" type="submit">Tra cứu</button>
                </form>
            </div>

            <div class="panel">
                <div class="panel-heading"><h2>Kết quả tra cứu (<?= (int) ($collectionsSearch['total'] ?? 0) ?> bộ ảnh)</h2></div>
                <div class="table-scroll">
                    <table>
                        <thead>
                            <tr><th>Mã đơn / Lượt</th><th>Máy chụp</th><th>Thời điểm chụp</th><th>Trạng thái đồng bộ</th><th>Hạn 7 ngày</th><th>Thao tác</th></tr>
                        </thead>
                        <tbody>
                            <?php $colItems = (array) ($collectionsSearch['items'] ?? []);
                            if (!$colItems): ?>
                                <tr><td colspan="6" class="muted">Không tìm thấy bộ ảnh phù hợp.</td></tr>
                            <?php else: foreach ($colItems as $col):
                                [$cBadge, $cText] = $formatCollectionStatus($col);
                            ?>
                                <tr>
                                    <td><strong><?= e((string) $col['order_code']) ?></strong><small><?= e((string) $col['session_code']) ?></small></td>
                                    <td><?= e((string) $col['booth_name']) ?></td>
                                    <td><?= e((string) ($col['capture_started_at'] ?: $col['issued_at'])) ?></td>
                                    <td><span class="badge <?= e($cBadge) ?>"><?= e($cText) ?></span></td>
                                    <td><?= e((string) ($col['expires_at'] ?: 'Chưa chốt hạn')) ?></td>
                                    <td>
                                        <a class="button button-outline button-small"
                                           href="<?= e($entryFile) ?>?branch=<?= e($site) ?>&amp;page=photos&amp;collection=<?= e((string) $col['collection_id']) ?>&amp;q=<?= e(rawurlencode((string) ($_GET['q'] ?? ''))) ?>">
                                            Xem &amp; xử lý
                                        </a>
                                    </td>
                                </tr>
                            <?php endforeach; endif ?>
                        </tbody>
                    </table>
                </div>
            </div>

            <?php if (!empty($collectionDetail['found'])):
                [$dBadge, $dText] = $formatCollectionStatus($collectionDetail);
            ?>
                <div class="panel" style="padding:1.5rem;">
                    <div style="display:flex;justify-content:space-between;align-items:center;flex-wrap:wrap;gap:12px;">
                        <div>
                            <span class="eyebrow">CHI TIẾT BỘ ẢNH · <?= e((string) $collectionDetail['order_code']) ?></span>
                            <h2 style="margin:0;">Lượt <?= e((string) $collectionDetail['session_code']) ?> · <?= e((string) $collectionDetail['booth_name']) ?></h2>
                        </div>
                        <span class="badge <?= e($dBadge) ?>"><?= e($dText) ?></span>
                    </div>

                    <div class="dashboard-grid" style="margin-top:1.25rem;">
                        <div>
                            <h3>1. Đối chiếu giao dịch &amp; chứng từ khách</h3>
                            <div class="table-scroll">
                                <table>
                                    <thead><tr><th>Mã tham chiếu</th><th>Mã VNPay</th><th>Số tiền</th><th>Trạng thái</th><th>Thời điểm</th></tr></thead>
                                    <tbody>
                                        <?php foreach ((array) ($collectionDetail['payment_attempts'] ?? []) as $pa): ?>
                                            <tr>
                                                <td><code><?= e((string) $pa['merchant_reference']) ?></code></td>
                                                <td><?= e((string) ($pa['provider_reference'] ?? '-')) ?></td>
                                                <td><?= number_format((int) $pa['amount_vnd'], 0, ',', '.') ?> ₫</td>
                                                <td><?= e((string) $pa['status']) ?></td>
                                                <td><?= e((string) ($pa['paid_at'] ?? '-')) ?></td>
                                            </tr>
                                        <?php endforeach ?>
                                    </tbody>
                                </table>
                            </div>

                            <h3 style="margin-top:1.25rem;">2. Trạng thái từng vị trí tệp (Storage)</h3>
                            <div class="table-scroll">
                                <table>
                                    <thead><tr><th>Vị trí</th><th>Trạng thái</th><th>Định dạng / Dung lượng</th><th>Xác minh</th></tr></thead>
                                    <tbody>
                                        <?php foreach ((array) ($collectionDetail['files'] ?? []) as $mf):
                                            [$fBadge, $fText] = $statusLabels[$mf['state'] ?? 'pending'] ?? ['neutral', $mf['state']];
                                        ?>
                                            <tr>
                                                <td><code><?= e((string) $mf['slot']) ?></code></td>
                                                <td><span class="badge <?= e($fBadge) ?>"><?= e($fText) ?></span></td>
                                                <td><?= e((string) ($mf['mime_type'] ?? '-')) ?> · <?= $mf['byte_size'] ? number_format((int) $mf['byte_size']) . ' B' : '-' ?></td>
                                                <td><?= e((string) ($mf['verified_at'] ?? '-')) ?></td>
                                            </tr>
                                        <?php endforeach ?>
                                    </tbody>
                                </table>
                            </div>
                            <form method="post" style="display:flex;gap:8px;flex-wrap:wrap;margin-top:0.75rem;">
                                <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                                <input type="hidden" name="branch" value="<?= e($site) ?>">
                                <input type="hidden" name="page" value="photos">
                                <input type="hidden" name="collection_id" value="<?= e((string) $collectionDetail['collection_id']) ?>">
                                <button class="button button-outline button-small" name="action" value="verify_collection_storage">Kiểm tra object trên Storage</button>
                                <input type="hidden" name="recovery_issue" value="local_copy_lost">
                                <button class="button button-outline button-small" name="action" value="mark_recovery_issue">Đánh dấu mất bản tạm</button>
                            </form>
                        </div>

                        <div>
                            <h3>3. Cấp lại QR / Liên kết Gallery</h3>
                            <p class="muted">Thu hồi liên kết cũ, tạo token mới (giữ nguyên hạn 7 ngày gốc) và ghi nhật ký audit trong cùng transaction.</p>
                            <form method="post" style="display:grid;gap:0.75rem;margin-top:0.75rem;">
                                <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                                <input type="hidden" name="branch" value="<?= e($site) ?>">
                                <input type="hidden" name="page" value="photos">
                                <input type="hidden" name="collection_id" value="<?= e((string) $collectionDetail['collection_id']) ?>">
                                <label class="field">Lý do cấp lại
                                    <select name="reason">
                                        <option value="unreadable_qr">Khách không quét được QR</option>
                                        <option value="lost_link">Khách làm mất đường dẫn</option>
                                        <option value="other">Lý do khác</option>
                                    </select>
                                </label>
                                <label class="field">Phương thức xác minh khách
                                    <select name="verification_method">
                                        <option value="payment_proof">Đối chiếu chứng từ thanh toán</option>
                                        <option value="manager_verified">Quản lý xác minh trực tiếp</option>
                                    </select>
                                </label>
                                <label class="field">Ghi chú đối soát (không nhập token/ảnh nhạy cảm)
                                    <input name="verification_note" maxlength="200" placeholder="VD: Khớp mã giao dịch VNPay và giờ chụp">
                                </label>
                                <button class="button button-primary" name="action" value="reissue_qr">Thu hồi link cũ &amp; Cấp lại QR</button>
                            </form>

                            <h3 style="margin-top:1.25rem;">4. Nhật ký cấp lại (Audit Logs)</h3>
                            <?php if (empty($collectionDetail['audit_logs'])): ?>
                                <p class="muted">Chưa có lần cấp lại QR nào.</p>
                            <?php else: ?>
                                <ul style="padding-left:1.1rem;font-size:0.85rem;">
                                    <?php foreach ($collectionDetail['audit_logs'] as $log): ?>
                                        <li>
                                            <strong><?= e((string) $log['recorded_at']) ?></strong> · <?= e((string) $log['actor_email']) ?> ·
                                            <?= e((string) $log['reason']) ?> / <?= e((string) $log['verification_method']) ?>
                                            <?php if (!empty($log['verification_note'])): ?> — <?= e((string) $log['verification_note']) ?><?php endif ?>
                                        </li>
                                    <?php endforeach ?>
                                </ul>
                            <?php endif ?>
                        </div>
                    </div>
                </div>
            <?php endif ?>
        <?php endif ?>

        <?php if ($page === 'orders' && $canOps): ?>
            <div class="page-heading">
                <div>
                    <span class="eyebrow">ĐƠN HÀNG, VNPAY SANDBOX &amp; LỆNH IN</span>
                    <h1>Theo dõi đơn dịch vụ, lượt chụp &amp; xác nhận in</h1>
                    <p>Thanh toán thành công chỉ tạo yêu cầu in chờ xác nhận. Vật tư giấy trên máy chỉ trừ một lần khi xác nhận kết quả in thực tế.</p>
                </div>
            </div>

            <div class="panel">
                <div class="panel-heading"><h2>Lệnh in ảnh (Print Jobs)</h2></div>
                <div class="table-scroll">
                    <table>
                        <thead><tr><th>Đơn / Lượt</th><th>Máy chụp</th><th>Loại &amp; Trạng thái</th><th>Số bản</th><th>Xác nhận thực tế / In lại</th></tr></thead>
                        <tbody>
                            <?php if (!$printJobs): ?>
                                <tr><td colspan="5" class="muted">Chưa có lệnh in nào tại cơ sở.</td></tr>
                            <?php else: foreach ($printJobs as $pj):
                                [$pBadge, $pText] = $statusLabels[$pj['status'] ?? 'queued'] ?? ['neutral', $pj['status']];
                            ?>
                                <tr>
                                    <td><strong><?= e((string) $pj['order_code']) ?></strong><small><?= e((string) $pj['session_code']) ?></small></td>
                                    <td><?= e((string) $pj['booth_name']) ?></td>
                                    <td><code><?= e((string) $pj['kind']) ?></code> <span class="badge <?= e($pBadge) ?>"><?= e($pText) ?></span></td>
                                    <td>Yêu cầu: <?= (int) $pj['requested_copies'] ?> · Đã in: <?= (int) $pj['printed_copies'] ?> · Hỏng: <?= (int) $pj['wasted_copies'] ?></td>
                                    <td>
                                        <?php if (empty($pj['supplies_deducted'])): ?>
                                            <form method="post" style="display:flex;gap:6px;flex-wrap:wrap;align-items:center;">
                                                <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                                                <input type="hidden" name="branch" value="<?= e($site) ?>">
                                                <input type="hidden" name="page" value="orders">
                                                <input type="hidden" name="print_job_id" value="<?= e((string) $pj['id']) ?>">
                                                <select name="status">
                                                    <option value="printed">Đã in xong</option>
                                                    <option value="partial">In thiếu (một phần)</option>
                                                    <option value="failed">Lỗi in</option>
                                                </select>
                                                <input type="number" min="0" max="<?= (int) $pj['requested_copies'] ?>" name="printed_copies" value="<?= (int) $pj['requested_copies'] ?>" style="width:60px;" title="Số bản đạt">
                                                <input type="number" min="0" name="wasted_copies" value="0" style="width:60px;" title="Số tờ hỏng">
                                                <input name="error_description" placeholder="Ghi chú in..." style="width:120px;">
                                                <button class="button button-primary button-small" name="action" value="confirm_print_job">Xác nhận in</button>
                                            </form>
                                        <?php else: ?>
                                            <small>Đã đối chiếu bởi <?= e((string) ($pj['confirmed_by_email'] ?? '-')) ?></small>
                                            <form method="post" style="display:inline-flex;gap:6px;margin-top:4px;">
                                                <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                                                <input type="hidden" name="branch" value="<?= e($site) ?>">
                                                <input type="hidden" name="page" value="orders">
                                                <input type="hidden" name="session_id" value="<?= e((string) $pj['session_id']) ?>">
                                                <input type="number" min="1" max="8" name="copies" value="1" style="width:55px;">
                                                <input name="note" placeholder="Lý do in lại" style="width:110px;">
                                                <button class="button button-outline button-small" name="action" value="create_reprint_job">In lại</button>
                                            </form>
                                        <?php endif ?>
                                    </td>
                                </tr>
                            <?php endforeach; endif ?>
                        </tbody>
                    </table>
                </div>
            </div>

            <div class="panel">
                <div class="panel-heading"><h2>Đơn dịch vụ gần nhất</h2></div>
                <div class="table-scroll">
                    <table>
                        <thead>
                            <tr><th>Mã đơn</th><th>Máy chụp</th><th>Dịch vụ</th><th>Bản in</th><th>Tổng tiền</th><th>Trạng thái đơn</th><th>Lần thử gần nhất</th><th>Lượt chụp</th></tr>
                        </thead>
                        <tbody>
                            <?php if (!$orders): ?>
                                <tr><td colspan="8" class="muted">Chưa có đơn hàng nào tại cơ sở này.</td></tr>
                            <?php else: foreach ($orders as $ord):
                                [$oBadge, $oText] = $statusLabels[$ord['status'] ?? ''] ?? ['neutral', $ord['status'] ?? ''];
                                $attList = $attemptsByOrder[$ord['id']] ?? [];
                                $latestAtt = $attList[0] ?? null;
                                $sess = $sessionsByOrder[$ord['id']] ?? null;
                            ?>
                                <tr>
                                    <td>
                                        <strong><?= e((string) $ord['code']) ?></strong>
                                        <?php if (!empty($ord['reconciliation_required'])): ?><span class="badge danger">Cần đối soát</span><?php endif ?>
                                    </td>
                                    <td><?= e($boothNames[$ord['booth_id']] ?? $ord['booth_id']) ?></td>
                                    <td><?= e((string) ($ord['package_name_snapshot'] ?? '-')) ?> · <?= e((string) ($ord['filter_name_snapshot'] ?? '-')) ?></td>
                                    <td><?= (int) $ord['print_copies'] ?></td>
                                    <td><strong><?= number_format((int) $ord['amount_vnd'], 0, ',', '.') ?> ₫</strong></td>
                                    <td><span class="badge <?= e($oBadge) ?>"><?= e($oText) ?></span></td>
                                    <td>
                                        <?php if ($latestAtt):
                                            [$aBadge, $aText] = $statusLabels[$latestAtt['status'] ?? ''] ?? ['neutral', $latestAtt['status'] ?? ''];
                                        ?>
                                            <span class="badge <?= e($aBadge) ?>"><?= e($aText) ?></span>
                                            <small><?= e((string) $latestAtt['merchant_reference']) ?> (<?= count($attList) ?> lần)</small>
                                        <?php else: ?>
                                            <span class="muted">-</span>
                                        <?php endif ?>
                                    </td>
                                    <td>
                                        <?php if ($sess):
                                            [$sBadge, $sText] = $statusLabels[$sess['status'] ?? ''] ?? ['neutral', $sess['status'] ?? ''];
                                        ?>
                                            <span class="badge <?= e($sBadge) ?>"><?= e($sText) ?></span>
                                            <small><?= e((string) $sess['code']) ?></small>
                                        <?php else: ?>
                                            <span class="muted">Chưa cấp</span>
                                        <?php endif ?>
                                    </td>
                                </tr>
                            <?php endforeach; endif ?>
                        </tbody>
                    </table>
                </div>
            </div>

            <div class="panel">
                <div class="panel-heading"><h2>Cảnh báo bất thường thanh toán (Đối soát)</h2></div>
                <div class="table-scroll">
                    <table>
                        <thead><tr><th>Thời điểm</th><th>Loại bất thường</th><th>Mã tham chiếu</th><th>Kỳ vọng / Thực nhận</th><th>Chi tiết</th></tr></thead>
                        <tbody>
                            <?php if (!$anomalies): ?>
                                <tr><td colspan="5" class="muted">Chưa ghi nhận bất thường thanh toán nào.</td></tr>
                            <?php else: foreach ($anomalies as $anom): ?>
                                <tr>
                                    <td><?= e((string) $anom['recorded_at']) ?></td>
                                    <td><span class="badge danger"><?= e((string) $anom['anomaly_type']) ?></span></td>
                                    <td><?= e((string) ($anom['merchant_reference'] ?? '-')) ?></td>
                                    <td>
                                        <?= $anom['expected_amount_vnd'] !== null ? number_format((int) $anom['expected_amount_vnd'], 0, ',', '.') . ' ₫' : '-' ?>
                                        /
                                        <?= $anom['received_amount_vnd'] !== null ? number_format((int) $anom['received_amount_vnd'], 0, ',', '.') . ' ₫' : '-' ?>
                                    </td>
                                    <td><?= e((string) ($anom['detail'] ?? '')) ?></td>
                                </tr>
                            <?php endforeach; endif ?>
                        </tbody>
                    </table>
                </div>
            </div>
        <?php endif ?>

        <?php if ($page === 'catalogue' && $canOps): ?>
            <div class="page-heading">
                <div>
                    <span class="eyebrow">DANH MỤC DỊCH VỤ &amp; BẢNG GIÁ</span>
                    <h1>Gói dịch vụ, khung ảnh và sắc ảnh</h1>
                    <p>Giá áp dụng lấy từ máy chủ; việc thay đổi giá mới không làm sai lệch snapshot đơn đã tạo.</p>
                </div>
            </div>
            <div class="panel">
                <div class="panel-heading"><h2>Gói khung ảnh</h2></div>
                <div class="table-scroll">
                    <table>
                        <thead><tr><th>Mã gói</th><th>Tên hiển thị</th><th>Số bản in</th><th>Giá gốc</th><th>Bản in thêm</th><th>Trạng thái</th><?php if ($isOwner): ?><th>Cập nhật giá (Owner)</th><?php endif ?></tr></thead>
                        <tbody>
                            <?php foreach ($packages as $pkg): ?>
                                <tr>
                                    <td><code><?= e((string) $pkg['code']) ?></code></td>
                                    <td><strong><?= e((string) $pkg['name']) ?></strong><small><?= e((string) ($pkg['description'] ?? '')) ?></small></td>
                                    <td><?= (int) ($pkg['included_copies'] ?? 2) ?> – <?= (int) ($pkg['max_copies'] ?? 8) ?> bản</td>
                                    <td><strong><?= number_format((int) $pkg['price_vnd'], 0, ',', '.') ?> ₫</strong></td>
                                    <td><?= number_format((int) ($pkg['extra_copy_price_vnd'] ?? 20000), 0, ',', '.') ?> ₫</td>
                                    <td><span class="badge <?= !empty($pkg['is_active']) ? 'success' : 'neutral' ?>"><?= !empty($pkg['is_active']) ? 'Đang mở' : 'Tạm ẩn' ?></span></td>
                                    <?php if ($isOwner): ?>
                                        <td>
                                            <form method="post" style="display:flex;gap:6px;align-items:center;">
                                                <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                                                <input type="hidden" name="branch" value="<?= e($site) ?>">
                                                <input type="hidden" name="page" value="catalogue">
                                                <input type="hidden" name="package_code" value="<?= e((string) $pkg['code']) ?>">
                                                <input type="number" min="0" step="1000" name="base_price_vnd" value="<?= (int) $pkg['price_vnd'] ?>" style="width:110px;">
                                                <input type="number" min="0" step="1000" name="extra_copy_price_vnd" value="<?= (int) ($pkg['extra_copy_price_vnd'] ?? 20000) ?>" style="width:95px;">
                                                <label style="font-size:0.75rem;"><input type="checkbox" name="is_active" <?= !empty($pkg['is_active']) ? 'checked' : '' ?>> Mở</label>
                                                <button class="button button-outline button-small" name="action" value="update_package_price">Áp dụng giá</button>
                                            </form>
                                        </td>
                                    <?php endif ?>
                                </tr>
                            <?php endforeach ?>
                        </tbody>
                    </table>
                </div>
            </div>
            <div class="panel">
                <div class="panel-heading"><h2>Sắc ảnh (Camera Filters)</h2></div>
                <div class="table-scroll">
                    <table>
                        <thead><tr><th>Mã</th><th>Số</th><th>Tên</th><th>Mô tả</th><th>Trạng thái</th></tr></thead>
                        <tbody>
                            <?php foreach ($filters as $flt): ?>
                                <tr>
                                    <td><code><?= e((string) $flt['code']) ?></code></td>
                                    <td><?= e((string) $flt['badge_code']) ?></td>
                                    <td><strong><?= e((string) $flt['name']) ?></strong></td>
                                    <td><?= e((string) $flt['description']) ?></td>
                                    <td><span class="badge <?= !empty($flt['is_active']) ? 'success' : 'neutral' ?>"><?= !empty($flt['is_active']) ? 'Hoạt động' : 'Tạm ẩn' ?></span></td>
                                </tr>
                            <?php endforeach ?>
                        </tbody>
                    </table>
                </div>
            </div>
        <?php endif ?>

        <?php if ($page === 'accounts' && $isOwner): ?>
            <div class="page-heading">
                <div>
                    <span class="eyebrow">PHASE 2 &amp; 4 · QUẢN TRỊ QUYỀN</span>
                    <h1>Quản lý tài khoản nhân viên</h1>
                    <p>Gán vai trò theo cơ sở, cấp quyền hỗ trợ ảnh khách (UC03) cho nhân viên trực ca và khóa quyền khi nhân sự nghỉ việc.</p>
                </div>
            </div>
            <div class="panel">
                <div class="table-scroll">
                    <table>
                        <thead><tr><th>Email</th><th>Vai trò</th><th>Trạng thái</th><th>Hỗ trợ ảnh (UC03)</th></tr></thead>
                        <tbody>
                            <?php foreach ($accounts as $account): ?>
                                <tr>
                                    <td><?= e((string) ($account['email'] ?? '')) ?></td>
                                    <td><?= e($roles[$account['role']] ?? $account['role']) ?></td>
                                    <td><span class="badge <?= !empty($account['locked']) ? 'danger' : 'success' ?>"><?= !empty($account['locked']) ? 'Đã khóa' : 'Hoạt động' ?></span></td>
                                    <td>
                                        <?php if ($account['role'] === 'owner' || $account['role'] === 'manager'): ?>
                                            <span class="badge success">Mặc định theo vai trò</span>
                                        <?php elseif ($account['role'] === 'staff'): ?>
                                            <form method="post" style="display:inline-flex;gap:6px;align-items:center;">
                                                <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                                                <input type="hidden" name="branch" value="<?= e($site) ?>">
                                                <input type="hidden" name="page" value="accounts">
                                                <input type="hidden" name="email" value="<?= e((string) ($account['email'] ?? '')) ?>">
                                                <input type="hidden" name="enabled" value="<?= !empty($account['photo_support']) ? '0' : '1' ?>">
                                                <button class="button button-outline button-small" name="action" value="set_photo_support">
                                                    <?= !empty($account['photo_support']) ? 'Đang bật · Tắt' : 'Đang tắt · Bật' ?>
                                                </button>
                                            </form>
                                        <?php else: ?>
                                            <span class="muted">Không áp dụng</span>
                                        <?php endif ?>
                                    </td>
                                </tr>
                            <?php endforeach ?>
                        </tbody>
                    </table>
                </div>
            </div>
            <div class="dashboard-grid">
                <div class="panel" style="padding:1.5rem;">
                    <h2>Gán vai trò tại cơ sở</h2>
                    <form method="post" style="display:grid;gap:0.9rem;margin-top:1rem;">
                        <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                        <input type="hidden" name="branch" value="<?= e($site) ?>">
                        <input type="hidden" name="page" value="accounts">
                        <label class="field">Email đã đăng ký <input required name="email" type="email"></label>
                        <label class="field">Vai trò <select name="role">
                            <?php foreach ($roles as $code => $label): if ($code === 'owner') continue; ?>
                                <option value="<?= e($code) ?>"><?= e($label) ?></option>
                            <?php endforeach ?>
                        </select></label>
                        <label><input type="checkbox" name="locked"> Khóa quyền tại cơ sở</label>
                        <button class="button button-primary" name="action" value="account">Lưu phân quyền</button>
                    </form>
                </div>
                <div class="panel" style="padding:1.5rem;">
                    <h2>Khóa / mở khóa toàn hệ thống</h2>
                    <form method="post" style="display:grid;gap:0.9rem;margin-top:1rem;">
                        <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                        <input type="hidden" name="branch" value="<?= e($site) ?>">
                        <input type="hidden" name="page" value="accounts">
                        <label class="field">Email nhân viên <input required name="email" type="email"></label>
                        <div style="display:flex;gap:10px;flex-wrap:wrap;">
                            <button class="button button-primary" name="action" value="lock">Khóa toàn hệ thống</button>
                            <button class="button button-outline" name="action" value="unlock">Mở khóa toàn hệ thống</button>
                        </div>
                    </form>
                </div>
            </div>
        <?php endif ?>

        <?php if ($membership && in_array($page, ['operations','finance'], true)) require __DIR__ . '/partials/work-finance.php'; ?>
        <?php if ($page === 'overview'): ?>
            <?php foreach ($sections as $heading => $items): ?>
                <section class="panel" style="padding:1.25rem 1.5rem;">
                    <div style="display:flex;justify-content:space-between;align-items:center;gap:12px;">
                        <h2 style="margin:0;"><?= e($heading) ?></h2>
                    </div>
                    <?php if ($items): ?>
                        <ul style="margin:0.75rem 0 0;padding-left:1.2rem;">
                            <?php foreach ($items as $item): ?><li><?= e((string) $item) ?></li><?php endforeach ?>
                        </ul>
                    <?php else: ?>
                        <p class="muted" style="margin:0.75rem 0 0;">Chưa có dữ liệu.</p>
                    <?php endif ?>
                </section>
            <?php endforeach ?>
        <?php endif ?>
    </main>
    <footer class="admin-footer">
        Photo Rain Studio <span>Phase 5 · Vận hành, UC04, Kho vật tư &amp; Media Library</span>
    </footer>
</div>
<script>
(() => {
    const toggle = document.getElementById('menu-toggle');
    const sidebar = document.getElementById('sidebar');
    if (toggle && sidebar) {
        toggle.onclick = () => {
            const open = sidebar.classList.toggle('open');
            toggle.setAttribute('aria-expanded', String(open));
        };
    }
})();
</script>
<?php if ($reissuedGalleryUrl !== ''): ?>
<script src="assets/vendor/qrcode.js"></script>
<script>
(() => {
    const box = document.getElementById('reissued-qr-box');
    if (box && typeof window.qrcode === 'function') {
        const qr = window.qrcode(0, 'M');
        qr.addData(box.dataset.qrUrl);
        qr.make();
        box.innerHTML = qr.createSvgTag({ cellSize: 4, margin: 8, scalable: true });
    }
})();
</script>
<?php endif ?>
</body>
</html>
