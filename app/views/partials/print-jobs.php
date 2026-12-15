<div class="page-heading">
    <div>
        <span class="eyebrow">ĐƠN HÀNG &amp; THANH TOÁN</span>
        <h1>Đơn dịch vụ và lịch sử in</h1>
        <p>Hệ thống mô phỏng in tự động sau khi lưu đủ ảnh. Chưa kết nối máy in vật lý.</p>
    </div>
</div>
<div class="panel">
    <div class="panel-heading"><h2>Lịch sử in ảnh</h2><small role="status" id="print-refresh"></small></div>
    <div class="table-scroll">
        <?php require __DIR__ . '/print-table.php'; ?>
    </div>
</div>
<?php foreach (['print-issue' => 'Báo lỗi in', 'reprint' => 'In lại ảnh', 'resume-print' => 'Xử lý lệnh đang chờ'] as $dialogId => $dialogTitle):
    $issue = $dialogId === 'print-issue';
    $resume = $dialogId === 'resume-print';
?>
<dialog class="print-dialog" id="<?= $dialogId ?>" aria-labelledby="<?= $dialogId ?>-title">
    <form method="post" class="dialog-body">
        <h2 id="<?= $dialogId ?>-title"><?= $dialogTitle ?></h2>
        <p class="muted" data-print-order></p>
        <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
        <input type="hidden" name="branch" value="<?= e($site) ?>">
        <input type="hidden" name="page" value="orders">
        <input type="hidden" name="<?= $dialogId === 'reprint' ? 'session_id' : 'print_job_id' ?>" data-print-id>
        <?php if ($resume): ?>
            <p>Chỉ xử lý nếu đơn chưa in. Mô phỏng thành công sẽ trừ giấy và mực theo số bản yêu cầu.</p>
        <?php elseif ($issue): ?>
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
            <button class="button button-primary" name="action" value="<?= $resume ? 'resume_print_job' : ($issue ? 'report_print_issue' : 'create_reprint_job') ?>"><?= $resume ? 'Mô phỏng in' : ($issue ? 'Ghi nhận lỗi' : 'In lại') ?></button>
        </div>
    </form>
</dialog>
<?php endforeach ?>
<script>
(() => {
    const table = document.querySelector('.print-jobs');
    table.addEventListener('click', event => {
        const button = event.target.closest('[data-print-dialog]');
        if (!button) return;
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
    });

    const url = new URL(location.href);
    url.searchParams.set('page', 'orders');
    url.searchParams.set('branch', table.dataset.branch);
    url.searchParams.set('print_table', '1');
    const busy = () => document.hidden || document.querySelector('.print-dialog[open]');
    async function refresh() {
        const notice = document.getElementById('print-refresh');
        try {
            if (busy()) return;
            const response = await fetch(url, { cache: 'no-store' });
            if (!response.ok) throw new Error();
            const doc = new DOMParser().parseFromString(await response.text(), 'text/html');
            const next = doc.querySelector('.print-jobs');
            if (!next || next.dataset.branch !== table.dataset.branch) throw new Error();
            if (!busy() && !table.tBodies[0].isEqualNode(next.tBodies[0])) {
                table.tBodies[0].replaceWith(next.tBodies[0]);
            }
            notice.textContent = '';
        } catch {
            notice.textContent = 'Chưa cập nhật được lịch sử in. Đang thử lại.';
        } finally {
            setTimeout(refresh, 10000);
        }
    }
    setTimeout(refresh, 10000);
})();
</script>
