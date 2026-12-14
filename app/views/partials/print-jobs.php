<div class="page-heading">
    <div>
        <span class="eyebrow">ĐƠN HÀNG &amp; THANH TOÁN</span>
        <h1>Đơn dịch vụ và lịch sử in</h1>
        <p>Hệ thống mô phỏng in tự động sau khi lưu đủ ảnh. Chưa kết nối máy in vật lý.</p>
    </div>
</div>
<div class="panel">
    <div class="panel-heading"><h2>Lịch sử in ảnh</h2></div>
    <div class="table-scroll">
        <table class="print-jobs">
            <thead><tr><th>Đơn / Lượt</th><th>Máy chụp</th><th>Trạng thái</th><th>Số bản</th><th>Thao tác</th></tr></thead>
            <tbody>
            <?php if (!$printJobs): ?>
                <tr><td colspan="5" class="muted">Chưa có lệnh in nào tại cơ sở.</td></tr>
            <?php endif ?>
            <?php foreach ($printJobs as $pj):
                $status = $pj['status'];
                [$badge, $label] = $statusLabels[$status] ?? ['neutral', $status];
                $requested = (int) $pj['requested_copies'];
                $canReport = ($status === 'printed' && !empty($pj['simulated'])) || $status === 'queued';
            ?>
                <tr>
                    <td><strong><?= e($pj['order_code']) ?></strong><small><?= e($pj['session_code']) ?></small></td>
                    <td><?= e($pj['booth_name']) ?></td>
                    <td>
                        <span class="badge <?= e($badge) ?>"><?= e($label) ?></span>
                        <small><?= $pj['kind'] === 'reprint' ? 'In lại' : 'In lần đầu' ?><?= !empty($pj['simulated']) ? ' · Mô phỏng' : '' ?></small>
                        <?php if ($pj['kind'] === 'reprint'): ?><small><?= e($pj['note'] ?? '') ?></small><?php endif ?>
                        <?php if (!empty($pj['error_description'])): ?>
                            <small class="print-error"><?= e($pj['error_description']) ?></small>
                            <?php if (!empty($pj['confirmed_by_email'])): ?><small><?= e($pj['confirmed_by_email']) ?></small><?php endif ?>
                        <?php endif ?>
                    </td>
                    <td>Đạt <?= (int) $pj['printed_copies'] ?>/<?= $requested ?> · Hỏng <?= (int) $pj['wasted_copies'] ?></td>
                    <td>
                        <div class="print-actions" data-order="<?= e($pj['order_code']) ?>" data-count="<?= $requested ?>">
                            <?php if ($canReport): ?>
                                <button type="button" class="button button-outline button-small"
                                    data-print-dialog="print-issue" data-id="<?= e($pj['id']) ?>">Báo lỗi</button>
                            <?php endif ?>
                            <?php if ($status !== 'queued'): ?>
                                <button type="button" class="button button-primary button-small"
                                    data-print-dialog="reprint" data-id="<?= e($pj['session_id']) ?>">In lại</button>
                            <?php endif ?>
                        </div>
                    </td>
                </tr>
            <?php endforeach ?>
            </tbody>
        </table>
    </div>
</div>
<?php foreach (['print-issue' => 'Báo lỗi in', 'reprint' => 'In lại ảnh'] as $dialogId => $dialogTitle):
    $issue = $dialogId === 'print-issue';
?>
<dialog class="print-dialog" id="<?= $dialogId ?>" aria-labelledby="<?= $dialogId ?>-title">
    <form method="post" class="dialog-body">
        <h2 id="<?= $dialogId ?>-title"><?= $dialogTitle ?></h2>
        <p class="muted" data-print-order></p>
        <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
        <input type="hidden" name="branch" value="<?= e($site) ?>">
        <input type="hidden" name="page" value="orders">
        <input type="hidden" name="<?= $issue ? 'print_job_id' : 'session_id' ?>" data-print-id>
        <?php if ($issue): ?>
            <div class="print-counts">
                <label class="field">Số bản đạt<input type="number" name="printed_copies" min="0" required></label>
                <label class="field">Số tờ hỏng<input type="number" name="wasted_copies" min="0" value="0" required></label>
            </div>
            <p class="muted">Tờ hỏng vẫn tính là đã dùng. Bản chưa in không tính vào vật tư.</p>
            <label class="field">Mô tả lỗi<textarea name="error_description" required maxlength="500" placeholder="Ví dụ: Kẹt giấy, chỉ ra một bản"></textarea></label>
        <?php else: ?>
            <input type="hidden" name="request_key" value="<?= bin2hex(random_bytes(16)) ?>">
            <label class="field">Số bản in lại<input type="number" name="copies" min="1" max="8" value="1" required></label>
            <label class="field">Lý do in lại<textarea name="note" required maxlength="500"></textarea></label>
            <p class="muted">Mỗi lần in lại thành công sẽ trừ thêm vật tư theo số bản in.</p>
        <?php endif ?>
        <div class="dialog-actions">
            <button class="button button-outline" type="button" data-cancel>Hủy</button>
            <button class="button button-primary" name="action" value="<?= $issue ? 'report_print_issue' : 'create_reprint_job' ?>"><?= $issue ? 'Ghi nhận lỗi' : 'In lại' ?></button>
        </div>
    </form>
</dialog>
<?php endforeach ?>
<script>
document.querySelectorAll('[data-print-dialog]').forEach(button => {
    button.onclick = () => {
        const dialog = document.getElementById(button.dataset.printDialog);
        const form = dialog.querySelector('form');
        const { order, count } = button.closest('.print-actions').dataset;
        form.reset();
        form.querySelector('[data-print-order]').textContent = 'Đơn ' + order + ' · Yêu cầu ' + count + ' bản';
        form.querySelector('[data-print-id]').value = button.dataset.id;
        const { printed_copies: good, wasted_copies: waste } = form.elements;
        if (good) {
            good.max = count - 1;
            good.oninput = () => { waste.max = count - Number(good.value); };
            good.oninput();
        }
        form.querySelector('[data-cancel]').onclick = () => dialog.close();
        dialog.showModal();
    };
});
</script>
