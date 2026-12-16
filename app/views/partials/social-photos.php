<?php
$base = ['page'=>'media','branch'=>$site,'view'=>'social'];
$listUrl = static fn(bool $selected, int $pg=1) => '?' . http_build_query($base + ['selected'=>(int)$selected,'pg'=>$pg]);
$localTime = static fn(string $value) => (new DateTimeImmutable($value))
    ->setTimezone(new DateTimeZone('Asia/Ho_Chi_Minh'))->format('d/m/Y H:i');
?>
<section class="panel">
    <h2>Ảnh khách đã đồng ý</h2>
    <p>Chỉ dùng ảnh ghép để đăng trên mạng xã hội của PhotoRain. Chọn ảnh để lưu vào danh sách chung của cơ sở. Thao tác này không tự đăng ảnh.</p>
    <p class="muted">Ảnh sẽ ẩn khi khách rút lại đồng ý hoặc hết hạn 7 ngày. Hãy kiểm tra lại quyền trước khi đăng.</p>
    <nav class="social-tabs" aria-label="Lọc ảnh">
        <a class="button button-small <?= $socialSelected ? 'button-outline' : 'button-primary' ?>" href="<?= e($listUrl(false)) ?>">Tất cả ảnh</a>
        <a class="button button-small <?= $socialSelected ? 'button-primary' : 'button-outline' ?>" href="<?= e($listUrl(true)) ?>">Đã chọn</a>
    </nav>
    <?php if (!$socialPhotos): ?>
        <p><?= $socialSelected ? 'Không có ảnh đã chọn trên trang này.' : 'Chưa có ảnh được phép sử dụng trên trang này.' ?></p>
    <?php endif ?>
    <div class="social-grid">
        <?php foreach (array_slice($socialPhotos, 0, 12) as $index=>$photo):
            $src = '?' . http_build_query($base + ['social_photo'=>$photo['id']]);
            $picked = !empty($photo['selected_at']);
            $label = 'Ảnh ghép ' . (($socialPage-1)*12 + $index + 1);
        ?>
            <article>
                <a href="<?= e($src) ?>" target="_blank" rel="noopener noreferrer">
                    <img loading="lazy" src="<?= e($src) ?>" alt="<?= e($label) ?> · Xem ảnh lớn">
                </a>
                <p>Đồng ý lúc <?= e($localTime($photo['agreed_at'])) ?><br>
                    <span class="muted">Hết hạn <?= e($localTime($photo['expires_at'])) ?></span></p>
                <form method="post" class="social-tabs">
                    <input type="hidden" name="page" value="media">
                    <input type="hidden" name="branch" value="<?= e($site) ?>">
                    <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
                    <input type="hidden" name="photo" value="<?= e($photo['id']) ?>">
                    <input type="hidden" name="selected" value="<?= $picked ? '0' : '1' ?>">
                    <button class="button button-small <?= $picked ? 'button-outline' : 'button-primary' ?>" name="action" value="select_social_photo"><?= $picked ? 'Bỏ chọn' : 'Chọn ảnh' ?></button>
                    <a class="button button-outline button-small" href="<?= e($src) ?>&amp;download=1">Tải ảnh ghép</a>
                </form>
            </article>
        <?php endforeach ?>
    </div>
    <nav class="social-tabs" aria-label="Trang ảnh">
        <?php if ($socialPage > 1): ?><a href="<?= e($listUrl($socialSelected,$socialPage-1)) ?>">Trang trước</a><?php endif ?>
        <?php if (count($socialPhotos)>12): ?><a href="<?= e($listUrl($socialSelected,$socialPage+1)) ?>">Trang sau</a><?php endif ?>
    </nav>
</section>
