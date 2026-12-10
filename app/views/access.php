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
        <p style="margin-top:1rem;"><a href="admin.php">Chuyển sang đăng nhập Quản trị →</a></p>
    </main>
    </body>
    </html>
    <?php
    return;
}

$role = $membership['role'] ?? '';
$canOps = in_array($role, ['owner', 'manager', 'staff'], true);
$canManageBooths = $admin && in_array($role, ['owner', 'manager'], true);
$isOwner = $admin && $role === 'owner';
$entryFile = $admin ? 'admin.php' : 'staff.php';

$navItems = [
    'overview' => ['Tổng quan', 'home'],
];
if ($canOps) {
    $navItems['orders'] = ['Đơn & thanh toán', 'chart'];
    $navItems['equipment'] = ['Phòng & máy chụp', 'camera'];
    $navItems['catalogue'] = ['Dịch vụ & bảng giá', 'frame'];
}
if ($isOwner) {
    $navItems['accounts'] = ['Tài khoản & phân quyền', 'shield'];
}
$navItems['operations'] = ['Vận hành (Phase 2/4–7)', 'box'];

if (!isset($navItems[$page])) {
    $page = 'overview';
}

$stylesheet = 'admin';
$extraStylesheets = $admin ? [] : ['staff'];
$bodyClass = $admin ? 'admin-body' : 'admin-body staff-body';
require __DIR__ . '/partials/head.php';

$boothNames = [];
foreach ($kiosks as $k) {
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
$readyBoothsCount = count(array_filter($kiosks, static fn(array $k): bool => ($k['operational_status'] ?? '') === 'ready'));
$openAnomaliesCount = count(array_filter($anomalies, static fn(array $a): bool => empty($a['resolved'])));

$statusLabels = [
    'ready' => ['success', 'Sẵn sàng'],
    'maintenance' => ['warning', 'Bảo trì'],
    'disabled' => ['danger', 'Tạm khóa'],
    'pending_payment' => ['warning', 'Chờ thanh toán'],
    'paid' => ['success', 'Đã thanh toán'],
    'expired' => ['neutral', 'Hết hạn'],
    'cancelled' => ['danger', 'Đã hủy'],
    'pending' => ['warning', 'Đang chờ'],
    'failed' => ['danger', 'Thất bại'],
    'granted' => ['success', 'Đã cấp lượt'],
    'capturing' => ['warning', 'Đang chụp'],
    'completed' => ['neutral', 'Hoàn tất'],
];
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
        <a class="nav-item" href="index.php"><?= icon('camera') ?> Giao diện Photobooth</a>
        <a class="nav-item" href="gallery.php"><?= icon('download') ?> Trang nhận ảnh</a>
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
            <span>Photo Rain <span class="muted">/</span> <?= e($navItems[$page][0]) ?></span>
        </div>
        <div class="topbar-right">
            <form method="get" style="display:flex;gap:8px;align-items:center;">
                <input type="hidden" name="page" value="<?= e($page) ?>">
                <label class="sr-only" for="branch-select">Cơ sở</label>
                <select id="branch-select" class="control" name="branch">
                    <?php foreach ($branches as $branch): ?>
                        <option value="<?= e($branch['id']) ?>" <?= $site === $branch['id'] ? 'selected' : '' ?>>
                            <?= e($branch['name']) ?>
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

    <main class="admin-main">
        <div class="demo-banner">
            <span><strong>Kết nối Supabase thực tế</strong> · Dữ liệu đơn hàng, máy chụp và phân quyền được kiểm soát bằng RBAC &amp; RLS. Các phân hệ Phase 4–7 được đánh dấu riêng.</span>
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

        <?php if ($page === 'overview'): ?>
            <div class="page-heading">
                <div>
                    <span class="eyebrow">PHASE 3 · DỊCH VỤ &amp; THANH TOÁN</span>
                    <h1>Tổng quan vận hành cơ sở</h1>
                    <p>Số liệu trực tiếp từ Supabase trong phạm vi quyền của bạn.</p>
                </div>
            </div>
            <?php if ($canOps): ?>
                <div class="stats-grid">
                    <div class="stat-card">
                        <span>Doanh thu đã xác nhận (30 đơn gần nhất)</span>
                        <strong><?= number_format($paidRevenueVnd, 0, ',', '.') ?> ₫</strong>
                        <small><?= $paidOrdersCount ?> đơn đã thanh toán</small>
                    </div>
                    <div class="stat-card">
                        <span>Đơn dịch vụ gần đây</span>
                        <strong><?= count($orders) ?></strong>
                        <small>Theo dõi IPN VNPay Sandbox</small>
                    </div>
                    <div class="stat-card">
                        <span>Máy chụp sẵn sàng</span>
                        <strong><?= $readyBoothsCount ?> / <?= count($kiosks) ?></strong>
                        <small>Cập nhật từ kiosk &amp; quản trị</small>
                    </div>
                    <div class="stat-card">
                        <span>Bất thường thanh toán</span>
                        <strong><?= $openAnomaliesCount ?></strong>
                        <small>Cảnh báo đối soát</small>
                    </div>
                </div>
            <?php endif ?>
            <div class="panel" style="padding:1.25rem 1.5rem;">
                <h2 style="margin-bottom:0.75rem;">Tình trạng kết nối phân hệ</h2>
                <ul style="margin:0;padding-left:1.2rem;line-height:1.8;">
                    <li><strong>Phase 2 (Auth, RBAC &amp; phân quyền cơ sở):</strong> Đã kết nối Supabase Auth &amp; RLS.</li>
                    <li><strong>Phase 3 (Danh mục, Kiosk, đơn hàng, VNPay Sandbox &amp; cấp lượt):</strong> Đã kết nối backend &amp; RPC nguyên tử.</li>
                    <li><strong>Phase 4 (Upload ảnh lên Supabase Storage, IndexedDB &amp; cấp lại QR Gallery):</strong> Chưa kết nối backend (triển khai ở Phase 4).</li>
                    <li><strong>Phase 5–7 (Kho vật tư, ca làm/chấm công/lương đầy đủ, chốt ca):</strong> Chưa kết nối đầy đủ backend; chỉ hiển thị dữ liệu đọc hiện có tại mục <em>Vận hành</em>.</li>
                </ul>
            </div>
        <?php endif ?>

        <?php if ($page === 'orders' && $canOps): ?>
            <div class="page-heading">
                <div>
                    <span class="eyebrow">ĐƠN HÀNG &amp; VNPAY SANDBOX</span>
                    <h1>Theo dõi đơn dịch vụ và lượt chụp</h1>
                    <p>Trạng thái đơn chỉ chuyển sang Đã thanh toán và cấp lượt khi IPN hợp lệ được xác nhận.</p>
                </div>
            </div>
            <div class="panel">
                <div class="panel-heading"><h2>Đơn dịch vụ gần nhất</h2></div>
                <div class="table-scroll">
                    <table>
                        <thead>
                            <tr>
                                <th>Mã đơn</th>
                                <th>Máy chụp</th>
                                <th>Dịch vụ</th>
                                <th>Bản in</th>
                                <th>Tổng tiền</th>
                                <th>Trạng thái đơn</th>
                                <th>Lần thử gần nhất</th>
                                <th>Lượt chụp</th>
                            </tr>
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
                                        <?php if (!empty($ord['reconciliation_required'])): ?>
                                            <span class="badge danger">Cần đối soát</span>
                                        <?php endif ?>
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
                        <thead>
                            <tr><th>Thời điểm</th><th>Loại bất thường</th><th>Mã tham chiếu</th><th>Kỳ vọng / Thực nhận</th><th>Chi tiết</th></tr>
                        </thead>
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

        <?php if ($page === 'equipment' && $canOps): ?>
            <div class="page-heading">
                <div>
                    <span class="eyebrow">ĐỊNH DANH KIOSK &amp; TRẠNG THÁI MÁY</span>
                    <h1>Quản lý máy chụp tại cơ sở</h1>
                    <p>Mỗi máy chụp được định danh bằng mã kích hoạt một lần lưu dạng cookie HttpOnly và băm SHA-256 trên máy chủ.</p>
                </div>
            </div>
            <div class="panel">
                <div class="table-scroll">
                    <table>
                        <thead>
                            <tr>
                                <th>Máy chụp</th>
                                <th>Trạng thái hoạt động</th>
                                <th>Ghép đôi Kiosk</th>
                                <th>Lượt đang giữ máy</th>
                                <?php if ($canManageBooths): ?><th>Thao tác quản trị</th><?php endif ?>
                            </tr>
                        </thead>
                        <tbody>
                            <?php if (!$kiosks): ?>
                                <tr><td colspan="5" class="muted">Chưa có máy chụp nào tại cơ sở này.</td></tr>
                            <?php else: foreach ($kiosks as $k):
                                [$bBadge, $bText] = $statusLabels[$k['operational_status'] ?? 'ready'] ?? ['neutral', $k['operational_status']];
                            ?>
                                <tr>
                                    <td><strong><?= e((string) $k['display_name']) ?></strong><small>Mã máy: <?= e((string) $k['booth_code']) ?></small></td>
                                    <td><span class="badge <?= e($bBadge) ?>"><?= e($bText) ?></span></td>
                                    <td>
                                        <?php if (!empty($k['has_active_token'])): ?>
                                            <span class="badge success">Đã cấp mã</span>
                                            <small><?= e((string) ($k['token_label'] ?: 'Kiosk')) ?> · Hoạt động cuối: <?= e((string) ($k['last_seen_at'] ?? 'chưa kết nối')) ?></small>
                                        <?php else: ?>
                                            <span class="badge neutral">Chưa ghép đôi</span>
                                        <?php endif ?>
                                    </td>
                                    <td>
                                        <?php if (!empty($k['active_session_code'])): ?>
                                            <span class="badge warning"><?= e((string) $k['active_session_code']) ?> (<?= e((string) $k['active_session_status']) ?>)</span>
                                        <?php else: ?>
                                            <span class="muted">Trống</span>
                                        <?php endif ?>
                                    </td>
                                    <?php if ($canManageBooths): ?>
                                        <td>
                                            <div style="display:flex;gap:8px;flex-wrap:wrap;align-items:center;">
                                                <form method="post" style="display:flex;gap:6px;align-items:center;">
                                                    <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                                                    <input type="hidden" name="branch" value="<?= e($site) ?>">
                                                    <input type="hidden" name="page" value="equipment">
                                                    <input type="hidden" name="booth_id" value="<?= e((string) $k['booth_id']) ?>">
                                                    <select name="operational_status" class="control">
                                                        <option value="ready" <?= $k['operational_status'] === 'ready' ? 'selected' : '' ?>>Sẵn sàng</option>
                                                        <option value="maintenance" <?= $k['operational_status'] === 'maintenance' ? 'selected' : '' ?>>Bảo trì</option>
                                                        <option value="disabled" <?= $k['operational_status'] === 'disabled' ? 'selected' : '' ?>>Tạm khóa</option>
                                                    </select>
                                                    <button class="button button-outline button-small" name="action" value="booth_status">Lưu trạng thái</button>
                                                </form>
                                                <form method="post" style="display:inline-flex;gap:6px;">
                                                    <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                                                    <input type="hidden" name="branch" value="<?= e($site) ?>">
                                                    <input type="hidden" name="page" value="equipment">
                                                    <input type="hidden" name="booth_id" value="<?= e((string) $k['booth_id']) ?>">
                                                    <input type="hidden" name="booth_label" value="<?= e((string) $k['display_name']) ?>">
                                                    <input type="hidden" name="token_label" value="<?= e((string) $k['booth_code']) ?>">
                                                    <button class="button button-primary button-small" name="action" value="issue_kiosk_token">Cấp mã Kiosk</button>
                                                    <?php if (!empty($k['has_active_token'])): ?>
                                                        <button class="button button-outline button-small" name="action" value="revoke_kiosk_token">Thu hồi mã</button>
                                                    <?php endif ?>
                                                    <?php if (!empty($k['active_session_code'])): ?>
                                                        <button class="button button-outline button-small" name="action" value="release_booth_session">Giải phóng lượt</button>
                                                    <?php endif ?>
                                                </form>
                                            </div>
                                        </td>
                                    <?php endif ?>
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
                        <thead>
                            <tr><th>Mã gói</th><th>Tên hiển thị</th><th>Số bản in</th><th>Giá gốc</th><th>Bản in thêm</th><th>Trạng thái</th><?php if ($isOwner): ?><th>Cập nhật giá (Owner)</th><?php endif ?></tr>
                        </thead>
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
                    <span class="eyebrow">PHASE 2 · QUẢN TRỊ QUYỀN</span>
                    <h1>Quản lý tài khoản nhân viên</h1>
                    <p>Gán vai trò theo cơ sở và khóa quyền khi nhân sự nghỉ việc.</p>
                </div>
            </div>
            <div class="panel">
                <div class="table-scroll">
                    <table>
                        <thead><tr><th>Email</th><th>Vai trò</th><th>Trạng thái</th></tr></thead>
                        <tbody>
                            <?php foreach ($accounts as $account): ?>
                                <tr>
                                    <td><?= e((string) ($account['email'] ?? '')) ?></td>
                                    <td><?= e($roles[$account['role']] ?? $account['role']) ?></td>
                                    <td><span class="badge <?= !empty($account['locked']) ? 'danger' : 'success' ?>"><?= !empty($account['locked']) ? 'Đã khóa' : 'Hoạt động' ?></span></td>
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

        <?php if ($page === 'operations' || $page === 'overview'): ?>
            <?php foreach ($sections as $heading => $items): ?>
                <section class="panel" style="padding:1.25rem 1.5rem;">
                    <div style="display:flex;justify-content:space-between;align-items:center;gap:12px;">
                        <h2 style="margin:0;"><?= e($heading) ?></h2>
                        <span class="badge neutral">Đọc trực tiếp Supabase · CRUD đầy đủ thuộc Phase 5–6</span>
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
        Photo Rain Studio <span>Phase 3 · Dịch vụ &amp; Thanh toán VNPay Sandbox</span>
    </footer>
</div>
</body>
</html>
