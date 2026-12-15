<?php
$supervisor = in_array($role, ['owner','manager'], true);
$money = static fn($n) => number_format((float)$n, 0, ',', '.') . ' ₫';
$time = static fn($v) => $v ? (new DateTimeImmutable($v))->setTimezone(new DateTimeZone('Asia/Ho_Chi_Minh'))->format('d/m/Y H:i') : '—';
$employees = array_column($workforce['employees'] ?? [], 'email', 'id');
$hidden = static function (string $action) use ($site,$page): void { ?>
    <input type="hidden" name="branch" value="<?= e($site) ?>"><input type="hidden" name="page" value="<?= e($page) ?>">
    <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>"><input type="hidden" name="action" value="<?= e($action) ?>">
<?php };
$employeeField = static function () use ($employees): void { ?>
    <label class="field">Nhân viên<select required name="employee"><?php foreach ($employees as $id=>$email): ?>
    <option value="<?= e($id) ?>"><?= e($email) ?></option><?php endforeach ?></select></label>
<?php };
?>
<?php if ($page === 'operations' && $workforce): ?>
<section class="panel"><h2>Hồ sơ và phân công cơ sở</h2>
<ul><?php foreach ($workforce['employees'] ?? [] as $person): ?><li><?= e(trim(($person['code'] ?? '').' '.($person['name'] ?? '').' '.$person['email'])) ?></li><?php endforeach ?></ul>
<?php if ($role==='owner'): ?><form method="post"><?php $hidden('save_staff_profile'); $employeeField(); ?>
<label class="field">Mã nhân viên<input name="code" required maxlength="50"></label><label class="field">Họ tên<input name="full_name" required maxlength="200"></label>
<button class="button">Lưu hồ sơ</button></form><?php endif ?>
<details><summary>Lịch sử phân công tại cơ sở</summary><ul><?php foreach ($workforce['assignments'] ?? [] as $a): ?>
<li><?= e($time($a['recorded_at']).' · '.$a['email'].' · '.$roles[$a['role']].' · '.($a['active']?'Có hiệu lực':'Ngừng hiệu lực')) ?></li><?php endforeach ?></ul></details></section>
<section class="panel"><h2>Lịch làm và chấm công</h2>
<?php if ($supervisor): ?><form method="post"><?php $hidden('schedule_shift'); $employeeField(); ?>
<label class="field">Ngày làm <input required type="date" name="work_date"></label>
<label class="field">Ca làm
    <select required name="shift_slot">
        <option value="">Chọn ca làm</option>
        <?php foreach ($shiftSlots as $key => $slot): ?>
            <option value="<?= e($key) ?>"><?= e($slot['label'].' · '.$slot['start'].' – '.$slot['end']) ?></option>
        <?php endforeach ?>
    </select>
</label>
<button class="button button-primary">Phân ca</button></form><?php endif ?>
<div class="table-scroll"><table><thead><tr><th>Nhân viên</th><th>Bắt đầu</th><th>Kết thúc</th><th>Giờ vào</th><th>Giờ ra</th><th>Chấm công</th></tr></thead><tbody>
<?php foreach ($workforce['shifts'] ?? [] as $s): ?>
<tr><td><?= e($s['email']) ?></td><td><?= e($time($s['starts_at'])) ?></td><td><?= e($time($s['ends_at'])) ?></td><td><?= e($time($s['clock_in'])) ?></td><td><?= e($time($s['clock_out'])) ?></td><td>
<?php if ($s['mine'] && !$s['clock_out']): ?><form method="post"><?php $hidden('clock_shift'); ?>
<input type="hidden" name="shift" value="<?= e($s['id']) ?>"><button class="button" name="leaving" value="<?= $s['clock_in']?'1':'0' ?>"><?= $s['clock_in']?'Ra ca':'Vào ca' ?></button></form><?php endif ?></td></tr>
<?php endforeach ?></tbody></table></div></section>
<section class="panel"><h2>Chính sách lương và KPI</h2>
<?php if ($supervisor): ?><form method="post"><?php $hidden('assign_salary_policy'); $employeeField(); ?>
<label class="field">Hiệu lực từ <input type="date" name="effective" required></label>
<?php foreach (['base'=>'Lương cố định mỗi kỳ','hourly'=>'Đơn giá giờ','bonus'=>'Thưởng khi đạt KPI'] as $key=>$label): ?>
<label class="field"><?= e($label) ?> (₫)<input type="number" min="0" step="1" required name="<?= e($key) ?>"></label><?php endforeach ?>
<label class="field">Tiêu chí KPI<input required maxlength="300" name="criterion"></label><button class="button">Lưu chính sách</button></form><?php endif ?>
<ul><?php foreach ($workforce['policies'] ?? [] as $p): ?><li><?= e(($employees[$p['user_id']] ?? $p['user_id']).' · '.$p['effective_from'].' · '.$money($p['base_vnd']).' + '.$money($p['hourly_vnd']).'/giờ · '.$p['criterion'].' ('.$money($p['kpi_vnd']).')') ?></li><?php endforeach ?></ul></section>
<section class="panel"><h2>Bảng lương</h2>
<?php if ($supervisor && $admin): ?>
    <form method="post">
        <?php $hidden('export_payroll'); ?>
        <label class="field">Tháng kết thúc kỳ lương
            <input type="month" name="payroll_month" required
                value="<?= e((new DateTimeImmutable('first day of last month', new DateTimeZone('Asia/Ho_Chi_Minh')))->format('Y-m')) ?>">
        </label>
        <button class="button button-outline">Xuất bảng lương đã duyệt (CSV)</button>
    </form>
<?php endif ?>
<?php if ($supervisor): ?><form method="post"><?php $hidden('prepare_payroll'); $employeeField(); ?>
<label class="field">Từ ngày <input type="date" required name="first_day"></label><label class="field">Đến hết ngày <input type="date" required name="last_day"></label>
<label><input type="checkbox" name="kpi_met" value="1"> Đạt KPI theo chính sách của kỳ</label>
<button class="button button-primary">Tính và gửi duyệt</button></form><?php endif ?>
<div class="table-scroll"><table><thead><tr><th>Nhân viên</th><th>Kỳ lương</th><th>Giờ công</th><th>Tổng lương</th><th>Trạng thái</th><th>Ý kiến duyệt</th></tr></thead><tbody>
<?php foreach ($workforce['payroll'] ?? [] as $p): ?><tr><td><?= e($employees[$p['user_id']] ?? $p['user_id']) ?></td><td><?= e($p['period_start'].' – '.$p['period_end']) ?></td><td><?= e((string)$p['hours']) ?></td><td><?= e($money($p['base_vnd']+$p['hours']*$p['hourly_vnd']+$p['bonus_vnd'])) ?></td><td><?= e(['submitted'=>'Chờ duyệt','approved'=>'Đã duyệt','returned'=>'Cần điều chỉnh','draft'=>'Nháp'][$p['status']]) ?></td><td><?= e($p['review_note'] ?? '') ?>
<?php if ($role==='owner' && $p['status']==='submitted'): ?><form method="post"><?php $hidden('review_payroll'); ?><input type="hidden" name="entry" value="<?= e($p['id']) ?>"><label>Lý do trả lại<input name="note"></label>
<button class="button" name="approve" value="1">Duyệt</button><button class="button" name="approve" value="0">Trả lại</button></form><?php endif ?></td></tr><?php endforeach ?>
</tbody></table></div></section>
<?php elseif ($page === 'finance'): ?>
    <?php require __DIR__ . '/finance.php'; ?>
<?php endif ?>
