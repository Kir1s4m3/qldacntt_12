<dialog id="media-picker" aria-labelledby="picker-title">
    <form method="post">
        <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
        <input type="hidden" name="branch" value="<?= e($site) ?>">
        <input type="hidden" name="page" value="media">
        <input type="hidden" name="folder_id">
        <header>
            <h2 id="picker-title">Chọn ảnh khách đã đồng ý</h2>
            <div class="muted">Thêm vào <strong id="picker-folder"></strong></div>
        </header>
        <div class="picker-grid">
            <?php if (!$socialPhotos): ?>
                <p class="muted">Cơ sở này chưa có ảnh ghép được khách đồng ý sử dụng.</p>
            <?php endif ?>
            <?php foreach ($socialPhotos as $photo): ?>
                <label>
                    <input type="checkbox" name="photos[]" value="<?= e($photo['id']) ?>"
                           data-folders="<?= e(json_encode(array_column($photo['placements'], 'folder'))) ?>">
                    <img loading="lazy" alt="" data-src="?page=media&amp;branch=<?= e($site) ?>&amp;social_photo=<?= e($photo['id']) ?>">
                    Ảnh ghép <?= e(substr($photo['id'], -8)) ?>
                    <small>Đã có trong thư mục</small>
                </label>
            <?php endforeach ?>
        </div>
        <footer>
            <output aria-live="polite"></output>
            <button type="button" class="button button-outline">Hủy</button>
            <button class="button button-primary" name="action" value="add_media_photos" disabled>Chọn</button>
        </footer>
    </form>
</dialog>
<script src="assets/js/media-picker.js" defer></script>
