(() => {
    const upload = document.querySelector('#media-upload');
    const opener = upload.querySelector('button');
    const picker = document.querySelector('#media-picker');
    const form = picker.querySelector('form');
    const choices = form.querySelectorAll('input[type=checkbox]');
    const confirm = form.querySelector('[value=add_media_photos]');
    const folder = upload.elements.folder_id;

    // Keep the original design-file form available when a local file is supplied.
    upload.elements.media_file.addEventListener('change', () => {
        const local = upload.elements.media_file.files.length > 0;
        opener.type = local ? 'submit' : 'button';
        opener.textContent = local ? 'Upload tệp thiết kế' : 'Upload lên Media Library';
        opener.setAttribute('aria-haspopup', local ? 'false' : 'dialog');
    });

    function updateCount() {
        const count = form.querySelectorAll('input:checked').length;
        form.querySelector('output').textContent = 'Đã chọn ' + count + ' ảnh';
        confirm.disabled = !count;
    }

    opener.addEventListener('click', () => {
        if (opener.type === 'submit') return;
        form.reset();
        form.elements.folder_id.value = folder.value;
        picker.querySelector('#picker-folder').textContent = folder.selectedOptions[0].text;
        for (const box of choices) {
            box.disabled = JSON.parse(box.dataset.folders).includes(folder.value);
            const img = box.nextElementSibling;
            img.src = img.dataset.src;
        }
        updateCount();
        picker.showModal();
    });
    form.addEventListener('change', updateCount);
    form.querySelector('button[type=button]').addEventListener('click', () => picker.close());
})();
