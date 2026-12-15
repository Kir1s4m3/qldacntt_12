        <table class="print-jobs" data-branch="<?= e($site) ?>">
            <thead><tr><th>Đơn / Lượt</th><th>Máy chụp</th><th>Trạng thái</th><th>Số bản</th><th>Thao tác</th></tr></thead>
            <tbody>
            <?php if ($printJobs && !array_key_exists('simulated', $printJobs[0])): ?>
                <tr><td colspan="5" class="print-error">Máy chủ chưa trả kết quả mô phỏng in. Quản trị viên cần kiểm tra các migration 010 và 012.</td></tr>
            <?php endif ?>
            <?php if (!$printJobs): ?>
                <tr><td colspan="5" class="muted">Chưa có lệnh in nào tại cơ sở.</td></tr>
            <?php endif ?>
            <?php foreach ($printJobs as $pj):
                $status = $pj['status'];
                [$badge, $label] = match ($status) {
                    'printed' => ['success', 'Đã in'],
                    'queued' => ['warning', 'Đang chờ in'],
                    'partial' => ['warning', 'In thiếu'],
                    'failed' => ['danger', 'Thất bại'],
                    default => ['neutral', $status],
                };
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
                            <?php if ($status === 'queued'): ?>
                                <button type="button" class="button button-primary button-small"
                                    data-print-dialog="resume-print" data-id="<?= e($pj['id']) ?>">Xử lý lệnh</button>
                            <?php else: ?>
                                <button type="button" class="button button-primary button-small"
                                    data-print-dialog="reprint" data-id="<?= e($pj['session_id']) ?>">In lại</button>
                            <?php endif ?>
                        </div>
                    </td>
                </tr>
            <?php endforeach ?>
            </tbody>
        </table>
