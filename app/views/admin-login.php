<?php
$title = 'Đăng nhập quản trị';
$stylesheet = 'admin-login';
$bodyClass = 'admin-login';
require __DIR__ . '/partials/head.php';
?>
<main class="login-layout">
    <div class="studio-wall" aria-hidden="true">
        <div class="studio-print">
            <img src="assets/images/sample-friends.jpg" alt="">
            <span>PhotoRain</span>
        </div>
    </div>
    <section class="login-card" aria-labelledby="login-title">
        <?php require __DIR__ . '/partials/brand.php'; ?>
        <h1 id="login-title">Đăng nhập quản trị</h1>
        <?php if ($message): ?>
            <p class="login-alert" role="alert"><?= e($message) ?></p>
        <?php endif ?>
        <form method="post">
            <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf'] ?? '') ?>">
            <label for="login-email">Địa chỉ email</label>
            <input id="login-email" name="email" type="email" required autocomplete="username"
                   value="<?= e(is_string($_POST['email'] ?? null) ? $_POST['email'] : '') ?>">
            <label for="login-password">Mật khẩu</label>
            <input id="login-password" name="password" type="password" required autocomplete="current-password">
            <button class="button button-primary" name="action" value="login">Đăng nhập</button>
        </form>
        <a class="login-staff" href="staff.php">Đăng nhập dành cho nhân viên <span aria-hidden="true">→</span></a>
    </section>
</main>
</body>
</html>
