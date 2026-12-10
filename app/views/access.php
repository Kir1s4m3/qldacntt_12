<?php
$title = $admin ? 'Quản trị' : 'Nhân viên';
if ($admin && empty($_SESSION['auth'])) {
    require __DIR__ . '/admin-login.php';
    return;
}
$stylesheet = 'admin';
require __DIR__ . '/partials/head.php';
?>
<main class="panel" style="max-width:42rem;margin:3rem auto;padding:2rem">
<h1><?= e($title) ?> PhotoRain</h1>
<?php if ($message): ?><p role="status"><?= e($message) ?></p><?php endif ?>
<?php if (empty($_SESSION['auth'])): ?>
<form method="post">
<input type="hidden" name="csrf" value="<?= e($_SESSION['csrf'] ?? '') ?>">
<label>Email <input required name="email" type="email" autocomplete="username"></label>
<label>Mật khẩu <input required name="password" type="password" autocomplete="current-password"></label>
<button class="button button-primary" name="action" value="login">Đăng nhập</button>
</form>
<?php else: ?>
<form method="get"><label>Cơ sở <select name="branch">
<?php foreach ($branches as $branch): ?><option value="<?= e($branch['id']) ?>" <?= ($site ?? '') === $branch['id'] ? 'selected' : '' ?>><?= e($branch['name']) ?></option><?php endforeach ?>
</select></label><button class="button">Chọn cơ sở</button></form>
<?php if ($membership): ?><p>Vai trò tại cơ sở này · <?= e($roles[$membership['role']]) ?></p><?php endif ?>
<?php foreach ($sections as $heading=>$items): ?>
<section><h2><?= e($heading) ?></h2>
<?php if ($items): ?><ul><?php foreach ($items as $item): ?><li><?= e($item) ?></li><?php endforeach ?></ul>
<?php else: ?><p>Chưa có dữ liệu.</p><?php endif ?></section>
<?php endforeach ?>
<?php if ($admin && ($membership['role'] ?? '') === 'owner'): ?>
<h2>Quản lý tài khoản nhân viên</h2>
<table><thead><tr><th>Email</th><th>Vai trò</th><th>Trạng thái</th></tr></thead><tbody>
<?php foreach ($accounts as $account): ?><tr><td><?= e($account['email'] ?? '') ?></td><td><?= e($roles[$account['role']]) ?></td><td><?= $account['locked'] ? 'Đã khóa' : 'Hoạt động' ?></td></tr><?php endforeach ?>
</tbody></table>
<form method="post">
<input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
<input type="hidden" name="branch" value="<?= e($site) ?>">
<label>Email đã đăng ký <input required name="email" type="email"></label>
<label>Vai trò <select name="role"><?php foreach ($roles as $code=>$label): if ($code === 'owner') continue; ?><option value="<?= e($code) ?>"><?= e($label) ?></option><?php endforeach ?></select></label>
<label><input type="checkbox" name="locked"> Khóa quyền tại cơ sở</label>
<button class="button" name="action" value="account">Lưu phân quyền</button></form>
<form method="post">
<input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
<input type="hidden" name="branch" value="<?= e($site) ?>">
<label>Email nhân viên <input required name="email" type="email"></label>
<button class="button" name="action" value="lock">Khóa toàn hệ thống</button>
<button class="button" name="action" value="unlock">Mở khóa toàn hệ thống</button></form>
<?php endif ?>
<form method="post"><input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>"><button class="button" name="action" value="logout">Đăng xuất</button></form>
<?php endif ?>
</main></body></html>
