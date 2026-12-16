import { escapeHtml as e, download, initDialogs } from './shared.js';

const content = document.querySelector('#gallery-content');
const payloadEl = document.querySelector('#gallery-data');
const serverData = payloadEl ? JSON.parse(payloadEl.textContent) : { mode: 'demo' };

initDialogs();

function formatTime(iso) {
    if (!iso) return '-';
    const d = new Date(iso);
    if (Number.isNaN(d.getTime())) return String(iso);
    return d.toLocaleString('vi-VN', { hour12: false });
}

async function showSocialConsent(panel) {
    const token = new URLSearchParams(location.search).get('token');
    if (!token) return;
    const request = async withdraw => {
        const response = await fetch('api/gallery/consent.php', {
            method: 'POST', cache: 'no-store', headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ token, withdraw }),
        });
        const data = await response.json();
        if (!response.ok || !data.ok) throw new Error();
        return data.active;
    };
    try {
        if (!await request(false)) return;
        panel.innerHTML = `<p>Bạn đã đồng ý cho PhotoRain đăng ảnh ghép lên mạng xã hội.</p>
            <p class="muted">Rút lại sẽ chặn Media xem và tải thêm. Nếu ảnh đã đăng, hãy liên hệ cơ sở để yêu cầu gỡ.</p>
            <button class="button button-outline button-small" type="button" id="withdraw-consent">Rút lại đồng ý</button>
            <p role="status"></p>`;
        const button = panel.querySelector('button');
        button.onclick = async () => {
            button.disabled = true;
            try {
                if (await request(true)) throw new Error();
                panel.textContent = 'Đã rút lại đồng ý. Bạn vẫn có thể tải ảnh như bình thường.';
            } catch {
                panel.querySelector('[role=status]').textContent = 'Chưa thể xác nhận. Vui lòng thử lại.';
                button.disabled = false;
            }
        };
    } catch {
        panel.textContent = 'Chưa kiểm tra được quyền sử dụng ảnh. Hãy tải lại trang hoặc liên hệ cơ sở để rút lại đồng ý.';
    }
}

function renderAuthGallery(data) {
    const state = data.state || 'invalid';

    if (state !== 'ready') {
        const titles = {
            incomplete: 'Ảnh của bạn đang trên đường đến.',
            missing_storage: 'Không tìm thấy đầy đủ tệp ảnh.',
            expired: 'Liên kết này đã hết hạn.',
            revoked: 'Liên kết này đã được thu hồi.',
            unavailable: 'Tạm thời chưa tải được bộ ảnh.',
            invalid: 'Đường dẫn nhận ảnh không hợp lệ.',
        };
        const descriptions = {
            incomplete: `Máy chụp đang đồng bộ bộ ảnh (${Number(data.stored_files || 0)}/${Number(data.required_files || 0)} tệp). Vui lòng tải lại trang sau ít phút.`,
            missing_storage:
                data.message ||
                'Một số ảnh hiện không có trên máy chủ lưu trữ. Vui lòng báo nhân viên tại quầy để kiểm tra khôi phục.',
            expired:
                'Thời hạn lưu trữ ảnh 7 ngày đã kết thúc. Vui lòng liên hệ cơ sở đã chụp nếu cần hỗ trợ.',
            revoked:
                'Mã QR cũ đã bị thu hồi để bảo mật (thường do đã cấp lại mã mới). Hãy dùng mã QR mới nhất hoặc liên hệ nhân viên.',
            unavailable:
                data.message || 'Không kết nối được dịch vụ lưu trữ lúc này. Vui lòng thử lại sau.',
            invalid:
                data.message || 'Liên kết bị thiếu hoặc sai mã truy cập. Vui lòng kiểm tra lại QR hoặc liên hệ nhân viên.',
        };

        content.innerHTML = /* HTML */ `<div class="gallery-state">
            <span class="eyebrow">PHOTO RAIN</span>
            <h1>${e(titles[state] || titles.invalid)}</h1>
            <p>${e(descriptions[state] || descriptions.invalid)}</p>
            ${data.order_code || data.session_code
                ? `<div class="notice" style="max-width:28rem;margin:0 auto 1.25rem;text-align:left;">
                    ${data.order_code ? `<div>Mã đơn: <strong>${e(data.order_code)}</strong></div>` : ''}
                    ${data.session_code ? `<div>Mã lượt chụp: <strong>${e(data.session_code)}</strong></div>` : ''}
                    ${data.branch_name ? `<div>Cơ sở: <strong>${e(data.branch_name)}</strong></div>` : ''}
                  </div>`
                : ''}
            ${state === 'incomplete' || state === 'unavailable'
                ? `<button class="button button-primary" id="retry-gallery" type="button">Kiểm tra lại</button>`
                : ''}
        </div>`;
        const retryBtn = content.querySelector('#retry-gallery');
        if (retryBtn) retryBtn.onclick = () => location.reload();
        return;
    }

    const files = Array.isArray(data.files) ? data.files : [];
    const composite = files.find((f) => f.slot === 'final') || files[0];
    const individualShots = files.filter((f) => f.slot !== 'final');

    if (!composite) {
        renderAuthGallery({ ...data, state: 'missing_storage' });
        return;
    }

    content.innerHTML = /* HTML */ `<div class="gallery-hero">
            <span class="eyebrow">MADE OF LITTLE MOMENTS</span>
            <h1>Một ngày vui, giữ lại mãi.</h1>
            <p>Bộ ảnh của bạn đã sẵn sàng. Chạm vào ảnh để phóng to hoặc tải về thiết bị.</p>
        </div>
        <div class="gallery-layout">
            <div class="gallery-photo">
                <img
                    id="main-gallery-photo"
                    src="${e(composite.preview_url)}"
                    alt="Ảnh thành phẩm PhotoRain"
                    style="cursor:zoom-in;"
                />
            </div>
            <div class="gallery-detail">
                <span class="badge success">Đã lưu đủ ${files.length}/${Number(data.required_files || files.length)} ảnh</span>
                <h2 style="margin-top:20px">Khoảnh khắc của bạn</h2>
                <div class="price-row">
                    <span>Đơn / Lượt chụp</span><strong>${e(data.order_code)} · ${e(data.session_code)}</strong>
                </div>
                <div class="price-row">
                    <span>Cơ sở / Máy</span><strong>${e(data.branch_name)} · ${e(data.booth_name)}</strong>
                </div>
                <div class="price-row">
                    <span>Camera / Gói</span><strong>${e(data.camera_name)} · ${e(data.frame_name)}</strong>
                </div>
                <div class="price-row">
                    <span>Chụp lúc</span><strong>${e(formatTime(data.capture_started_at))}</strong>
                </div>
                <div class="price-row">
                    <span>Hạn tải (7 ngày)</span><strong>${e(formatTime(data.expires_at))}</strong>
                </div>
                <a
                    id="download-gallery"
                    class="button button-primary"
                    href="${e(composite.download_url)}"
                >
                    Tải ảnh ghép
                </a>
                <div id="social-permission" aria-live="polite"></div>
                ${individualShots.length
                    ? `<div class="gallery-thumbnails">
                        ${individualShots
                            .map(
                                (shot, idx) => /* HTML */ `
                                <a
                                    href="${e(shot.download_url)}"
                                    data-zoom-src="${e(shot.preview_url)}"
                                    data-zoom-download="${e(shot.download_url)}"
                                    data-zoom-title="Ảnh lẻ ${idx + 1}"
                                    aria-label="Xem và tải ảnh ${idx + 1}"
                                >
                                    <img src="${e(shot.preview_url)}" alt="Ảnh lẻ ${idx + 1}" />
                                </a>`
                            )
                            .join('')}
                      </div>`
                    : ''}
                <p class="demo-label" style="margin-top:20px">
                    ${individualShots.length
                        ? 'Chạm ảnh nhỏ để xem lớn hoặc tải từng ảnh riêng.'
                        : 'Gói hiện tại bao gồm 1 ảnh ghép hoàn chỉnh.'}
                </p>
            </div>
        </div>`;

    showSocialConsent(content.querySelector('#social-permission'));
    const zoomDialog = document.querySelector('#gallery-zoom-dialog');
    const zoomImg = document.querySelector('#gallery-zoom-img');
    const zoomTitle = document.querySelector('#gallery-zoom-title');
    const zoomDownload = document.querySelector('#gallery-zoom-download');

    const openZoom = (src, dlUrl, titleText) => {
        if (!zoomDialog || !zoomImg) return;
        zoomImg.src = src;
        zoomTitle.textContent = titleText;
        zoomDownload.href = dlUrl;
        zoomDialog.showModal();
    };

    content.querySelector('#main-gallery-photo').onclick = () =>
        openZoom(composite.preview_url, composite.download_url, 'Ảnh ghép hoàn chỉnh');

    content.querySelectorAll('[data-zoom-src]').forEach((anchor) => {
        anchor.onclick = (event) => {
            event.preventDefault();
            openZoom(
                anchor.dataset.zoomSrc,
                anchor.dataset.zoomDownload,
                anchor.dataset.zoomTitle || 'Xem ảnh'
            );
        };
    });
}

if (serverData.mode === 'auth') {
    renderAuthGallery(serverData);
} else {
    // Phase 1 demo mode (preserved for local UI smoke tests).
    let result = null;
    try {
        result = JSON.parse(sessionStorage.getItem('photorain.gallery'));
    } catch {}
    const isPhoto = (value) =>
        typeof value === 'string' && /^data:image\/(png|jpeg);base64,[A-Za-z0-9+/=]+$/.test(value);
    const hasCapture = Boolean(
        isPhoto(result?.strip) &&
            Array.isArray(result.photos) &&
            [4, 5].includes(result.photos.length) &&
            result.photos.every(isPhoto)
    );
    const sample = 'assets/images/sample-friends.jpg';

    function renderDemo(state = 'ready') {
        if (state !== 'ready') {
            const loading = state === 'loading';
            content.innerHTML = /* HTML */ `<div class="gallery-state">
                <span class="eyebrow">PHOTO RAIN</span>
                <h1>
                    ${loading ? 'Ảnh của bạn đang trên đường đến.' : 'Liên kết này không còn hiệu lực.'}
                </h1>
                <p>
                    ${loading ? 'Vui lòng chờ ảnh đồng bộ. Bạn có thể kiểm tra lại sau ít phút.' : 'Vui lòng liên hệ nhân viên tại cơ sở đã chụp để được hỗ trợ.'}
                </p>
                <button class="button button-primary" id="retry-gallery">
                    ${loading ? 'Kiểm tra lại' : 'Xem lại giao diện mẫu'}
                </button>
                <p class="demo-label" style="margin-top:20px">
                    Trạng thái mô phỏng để kiểm tra giao diện.
                </p>
            </div>`;
            content.querySelector('#retry-gallery').onclick = () => {
                document.querySelector('#gallery-state').value = 'ready';
                renderDemo();
            };
            return;
        }
        content.innerHTML = /* HTML */ `<div class="gallery-hero">
                <span class="eyebrow">MADE OF LITTLE MOMENTS</span>
                <h1>Một ngày vui, giữ lại mãi.</h1>
                <p>Bộ ảnh của bạn đã sẵn sàng. Tải về và chia sẻ niềm vui nhé.</p>
            </div>
            <div class="gallery-layout">
                <div class="gallery-photo">
                    <img
                        src="${hasCapture ? result.strip : sample}"
                        alt="${hasCapture ? 'Bộ ảnh vừa chụp' : 'Bộ ảnh minh họa'}"
                    />
                </div>
                <div class="gallery-detail">
                    <span class="badge success">Ảnh sẵn sàng</span>
                    <h2 style="margin-top:20px">Khoảnh khắc của bạn</h2>
                    <div class="price-row">
                        <span>Camera</span><strong>${hasCapture ? e(result.camera) : 'Classic'}</strong>
                    </div>
                    <div class="price-row">
                        <span>Khung ảnh</span
                        ><strong>${hasCapture ? e(result.frame) : 'Khung minh họa'}</strong>
                    </div>
                    <div class="price-row">
                        <span>Số ảnh</span><strong>${hasCapture ? result.photos.length : 1} ảnh</strong>
                    </div>
                    <button id="download-gallery" class="button button-primary">
                        ${hasCapture ? 'Tải bộ ảnh PNG' : 'Tải ảnh mẫu'}
                    </button>
                    <div class="gallery-thumbnails">
                        ${(hasCapture ? result.photos : [sample]).map((src, index) => /* HTML */ `<a href="${src}" download="photo-rain-${index + 1}.jpg" aria-label="Tải ảnh ${index + 1}"><img src="${src}" alt="Ảnh ${index + 1}" /></a>`).join('')}
                    </div>
                    <p class="demo-label" style="margin-top:20px">
                        ${hasCapture ? 'Ảnh được giữ trong phiên trình duyệt này, chưa tải lên máy chủ. Bấm từng ảnh nhỏ để tải ảnh riêng.' : 'Bạn đang xem ảnh mẫu. Hoàn thành một lượt chụp để xem bộ ảnh của mình.'}
                    </p>
                </div>
            </div>`;
        content.querySelector('#download-gallery').onclick = () =>
            download(
                hasCapture ? result.strip : sample,
                hasCapture ? 'photo-rain.png' : 'photo-rain-mau.jpg'
            );
    }

    const select = document.querySelector('#gallery-state');
    if (select) {
        select.onchange = (event) => renderDemo(event.target.value);
    }
    renderDemo();
}
