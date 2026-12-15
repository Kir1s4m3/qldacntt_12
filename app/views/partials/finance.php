<?php
$issueTypes = [
    'invalid_signature' => 'Chữ ký không hợp lệ',
    'tmn_mismatch' => 'Sai mã đơn vị thanh toán',
    'unknown_reference' => 'Không tìm thấy mã giao dịch',
    'amount_mismatch' => 'Sai số tiền',
    'duplicate_paid_attempt' => 'Thanh toán trùng',
    'late_paid_after_expiry' => 'Thanh toán sau hạn',
    'failed_after_paid' => 'Báo lỗi sau khi đã thanh toán',
    'booth_unavailable_on_paid' => 'Máy không sẵn sàng khi thanh toán',
];
$localInput = static fn($date) => (new DateTimeImmutable($date))
    ->setTimezone(new DateTimeZone('Asia/Ho_Chi_Minh'))->format('Y-m-d\TH:i');
?>
<section class="panel">
    <h2><?= $allBranches ? 'Doanh thu toàn cửa hàng' : 'Doanh thu trong ca' ?></h2>
    <?php if (!empty($finance['my_shifts'])): ?>
        <details class="shift-links">
            <summary>Ca đã kết thúc của tôi</summary>
            <?php foreach ($finance['my_shifts'] as $shift):
                $query = http_build_query(['page'=>'finance', 'branch'=>$site,
                    'starts'=>$localInput($shift['starts_at']), 'ends'=>$localInput($shift['ends_at'])]); ?>
                <a class="button button-small button-outline" href="?<?= e($query) ?>">
                    <?= e($time($shift['starts_at']).' – '.$time($shift['ends_at'])) ?>
                </a>
            <?php endforeach ?>
        </details>
    <?php endif ?>
    <form method="get">
        <input type="hidden" name="page" value="finance">
        <input type="hidden" name="branch" value="<?= e($site) ?>">
        <?php if ($supervisor): ?>
            <label class="field">Phạm vi
                <select name="scope">
                    <option value="branch">Cơ sở đang chọn</option>
                    <option value="all" <?= $allBranches ? 'selected' : '' ?>>Toàn cửa hàng</option>
                </select>
            </label>
        <?php endif ?>
        <label class="field">Từ <input type="datetime-local" required name="starts" value="<?= e($from ?? '') ?>"></label>
        <label class="field">Đến <input type="datetime-local" required name="ends" value="<?= e($until ?? '') ?>"></label>
        <button class="button button-outline">Xem báo cáo</button>
    </form>
    <?php if ($finance): ?>
        <div class="revenue-summary">
            <strong><?= e($money($finance['total'])) ?></strong>
            <span><?= (int)$finance['count'] ?> giao dịch đã thanh toán</span>
            <?php if (!$allBranches): ?>
            <span class="badge <?= $finance['anomalies'] ? 'warning' : 'success' ?>">
                <?= (int)$finance['anomalies'] ?> bất thường chưa xử lý
            </span>
            <?php endif ?>
        </div>
        <?php if (!$finance['count']): ?>
            <p class="muted">Không có giao dịch đã thanh toán trong khoảng thời gian này.</p>
        <?php endif ?>
        <?php if ($allBranches): ?>
            <p class="muted">Tổng của các cơ sở bạn quản lý. Chọn một cơ sở để xem giao dịch và chốt ca.</p>
            <div class="table-scroll">
                <table>
                    <thead><tr><th>Cơ sở</th><th>Giao dịch đã thanh toán</th><th>Doanh thu</th></tr></thead>
                    <tbody>
                    <?php foreach ($finance['branches'] as $branch):
                        $query = http_build_query(['page'=>'finance','branch'=>$branch['id'],'starts'=>$from,'ends'=>$until]); ?>
                        <tr><td><a href="?<?= e($query) ?>"><?= e($branch['name']) ?></a></td>
                            <td><?= (int)$branch['count'] ?></td><td><?= e($money($branch['total'])) ?></td></tr>
                    <?php endforeach ?>
                    </tbody>
                </table>
            </div>
        <?php else: ?>
        <?php foreach ($finance['booths'] ?? [] as $b): ?>
            <p><?= e($b['booth'].' · '.$b['count'].' giao dịch · '.$money($b['total'])) ?></p>
        <?php endforeach ?>
        <?php if ($finance['anomalies']): ?>
            <h3>Giao dịch cần kiểm tra</h3>
            <div class="table-scroll">
                <table>
                    <thead><tr><th>Ghi nhận lúc</th><th>Mã giao dịch</th><th>Bất thường</th><th>Dự kiến</th><th>Thực nhận</th></tr></thead>
                    <tbody>
                    <?php foreach ($finance['issues'] ?? [] as $issue): ?>
                        <tr>
                            <td><?= e($time($issue['time'])) ?></td>
                            <td><?= e($issue['reference'] ?? '—') ?></td>
                            <td><?= e($issueTypes[$issue['type']] ?? $issue['type']) ?></td>
                            <td><?= isset($issue['expected']) ? e($money($issue['expected'])) : '—' ?></td>
                            <td><?= isset($issue['received']) ? e($money($issue['received'])) : '—' ?></td>
                        </tr>
                    <?php endforeach ?>
                    </tbody>
                </table>
            </div>
        <?php endif ?>
        <details class="paid-list">
            <summary>Giao dịch đã thanh toán (tối đa 100 giao dịch gần nhất)</summary>
            <div class="table-scroll">
                <table>
                    <thead><tr><th>Mã giao dịch</th><th>Máy</th><th>Thời điểm trả tiền</th><th>Số tiền</th></tr></thead>
                    <tbody>
                    <?php foreach ($finance['transactions'] ?? [] as $t): ?>
                        <tr><td><?= e($t['merchant_reference']) ?></td><td><?= e($t['booth']) ?></td>
                            <td><?= e($time($t['paid_at'])) ?></td><td><?= e($money($t['amount_vnd'])) ?></td></tr>
                    <?php endforeach ?>
                    </tbody>
                </table>
            </div>
        </details>
        <?php if (!empty($finance['closures'])): ?>
            <p class="muted">Khoảng thời gian này có ca đã chốt. Xem chi tiết bên dưới.</p>
        <?php elseif (!empty($finance['can_close'])): ?>
            <form method="post" data-close-shift>
                <?php $hidden('close_revenue'); ?>
                <input type="hidden" name="starts" value="<?= e($from) ?>">
                <input type="hidden" name="ends" value="<?= e($until) ?>">
                <input type="hidden" name="expected_total" value="<?= (int)$finance['total'] ?>">
                <input type="hidden" name="expected_count" value="<?= (int)$finance['count'] ?>">
                <button class="button button-primary">Xác nhận chốt ca</button>
            </form>
        <?php else: ?>
            <p class="muted"><?= $supervisor ? 'Chỉ có thể chốt khoảng thời gian đã kết thúc.' : 'Chọn đúng giờ bắt đầu và kết thúc của ca đã làm để chốt ca.' ?></p>
        <?php endif ?>
        <?php endif ?>
    <?php endif ?>
</section>
<?php if (!empty($finance['closures'])): ?>
<section class="panel">
    <h2>Ca đã chốt</h2>
    <?php foreach ($finance['closures'] as $c): ?>
        <article class="closed-shift">
            <h3><?= e($time($c['starts_at']).' – '.$time($c['ends_at'])) ?></h3>
            <p>Cơ sở · <?= e(array_column($branches, 'name', 'id')[$site] ?? $site) ?></p>
            <p>Người chốt · <?= e($c['closed_by_name'] ?? $c['closed_by']) ?>
                <?php if (!empty($c['closed_at'])): ?> · <?= e($time($c['closed_at'])) ?><?php endif ?>
                · <?= isset($c['transaction_count']) ? (int)$c['transaction_count'] : '—' ?> giao dịch thành công
            </p>
            <p>Doanh thu đã chốt <strong><?= e($money($c['paid_total_vnd'])) ?></strong>
                <?php if (isset($c['declared_vnd'])): ?> · Thực thu <?= e($money($c['declared_vnd'])) ?><?php endif ?>
            </p>
            <?php if (!empty($c['note'])): ?><p>Ghi chú ca · <?= e($c['note']) ?></p><?php endif ?>
            <?php if (!empty($c['unrecorded_vnd'])): ?>
                <p class="notice">Ghi nhận thêm sau chốt <?= e($money($c['unrecorded_vnd'])) ?>. Khoản này chưa nằm trong doanh thu đã chốt.</p>
            <?php endif ?>
            <?php if (isset($c['vnpay_total_vnd'])): ?>
                <p>VNPay <?= e($money($c['vnpay_total_vnd'])) ?> · Chênh lệch <?= e($money($c['vnpay_total_vnd'] - $c['paid_total_vnd'])) ?> · Đối soát lúc <?= e($time($c['reviewed_at'])) ?></p>
                <?php if ($c['review_reason']): ?><p>Giải trình · <?= e($c['review_reason']) ?></p><?php endif ?>
            <?php elseif ($supervisor): ?>
                <form method="post" data-reconcile="<?= (int)$c['paid_total_vnd'] ?>">
                    <?php $hidden('reconcile_revenue'); ?>
                    <input type="hidden" name="closure" value="<?= e($c['id']) ?>">
                    <label class="field">Tổng tiền trên báo cáo VNPay
                        <input required type="number" min="0" step="1" name="vnpay_total">
                    </label>
                    <label class="field" hidden><span>Giải trình chênh lệch</span>
                        <input name="reason" disabled>
                    </label>
                    <button class="button button-primary">Xác nhận đối soát</button>
                </form>
            <?php else: ?>
                <p class="muted">Chờ quản lý hoặc chủ cơ sở đối soát VNPay.</p>
            <?php endif ?>
        </article>
    <?php endforeach ?>
</section>
<?php if ($supervisor): ?>
<script>
document.querySelectorAll('[data-reconcile]').forEach(form => {
    const amount = form.elements.vnpay_total;
    const reason = form.elements.reason;
    const update = () => {
        const difference = amount.valueAsNumber - Number(form.dataset.reconcile);
        const show = amount.validity.valid && difference !== 0;
        reason.closest('label').hidden = reason.disabled = !show;
        reason.required = show;
        if (show) {
            reason.previousElementSibling.textContent = 'Giải trình chênh lệch ' + difference.toLocaleString('vi-VN') + ' ₫';
        }
    };
    amount.addEventListener('input', update);
    update();
});
</script>
<?php endif ?>
<?php endif ?>
