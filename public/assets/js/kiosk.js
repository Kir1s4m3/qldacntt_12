import { money, escapeHtml as e, toast, initDialogs, drawQr } from './shared.js';
import { drawFrame, framePattern, layouts, templates } from './kiosk-frame.js';
import * as idb from './kiosk-idb.js';

const config = JSON.parse(document.querySelector('#app-config').textContent);
const isAuthMode = config.mode === 'auth';
const content = document.querySelector('#kiosk-content');
const next = document.querySelector('#next-button');
const back = document.querySelector('#back-button');
const controls = document.querySelector('.kiosk-controls');
const stepper = document.querySelector('.stepper');
const summaryEl = document.querySelector('#selection-summary');
const sample = 'assets/images/sample-friends.jpg';

let stream = null;
let pollTimer = null;
let countdownTimer = null;
let autoAdvanceTimer = null;
let pollAttempts = 0;
let syncInProgress = false;
let handoffBusy = false;
let cameraDisconnected = false;

const defaultCameraId = () => config.cameras[0]?.id ?? '';
const defaultFrameId = () => config.frames[0]?.id ?? '';
const defaultCopies = () => Number(config.frames[0]?.included_copies ?? 2);

const state = {
    step: 0,
    camera: defaultCameraId(),
    frame: defaultFrameId(),
    frameStage: 0,
    printShots: [],
    layout: 'standard',
    template: 'stars',
    copies: defaultCopies(),
    paid: false,
    photos: [], // demo mode base64 OR auth mode ObjectURLs / data URLs for preview
    localBlobs: {}, // auth mode { [slot]: Blob }
    color: '#ffffff',
    caption: 'a little moment, a lot of joy.',
    socialConsent: false,
    busy: false,
    order: null,
    paymentState: 'idle', // idle | pending | failed | expired | paid
    paymentNote: '',
    sessionCode: null,
    sync: null, // server progress & gallery_url in auth mode
    syncError: '',
    missingLocalData: false,
    finalPreviewUrl: null,
    finalBlob: null,
};

const currentCamera = () =>
    config.cameras.find((item) => item.id === state.camera) || config.cameras[0];
const currentFrame = () =>
    config.frames.find((item) => item.id === state.frame) || config.frames[0];
const includedCopies = () => Number(currentFrame()?.included_copies ?? 2);
const maxCopies = () => Number(currentFrame()?.max_copies ?? 8);
const extraCopyPrice = () =>
    Number(currentFrame()?.extra_copy_price ?? config.extra_copy_price ?? 20000);
const captureCount = () =>
    Number(state.order?.capture_count ?? currentFrame()?.capture_count ?? 4);
const deliverShots = () =>
    Boolean(state.order?.deliver_shots ?? currentFrame()?.deliver_shots ?? true);

const total = () => {
    const frame = currentFrame();
    if (!frame) return 0;
    const extra = Math.max(0, state.copies - includedCopies());
    return Number(frame.price) + extra * extraCopyPrice();
};

const heading = (number, title, description) =>
    /* HTML */ `<div class="step-heading">
        <span class="eyebrow">${number} / YOUR LITTLE MOMENT</span>
        <h1>${title}</h1>
        <p>${description}</p>
    </div>`;

function stopTimers() {
    if (pollTimer) {
        clearTimeout(pollTimer);
        pollTimer = null;
    }
    if (countdownTimer) {
        clearInterval(countdownTimer);
        countdownTimer = null;
    }
    if (autoAdvanceTimer) {
        clearTimeout(autoAdvanceTimer);
        autoAdvanceTimer = null;
    }
}

function revokePreviewUrls() {
    for (const url of state.photos) {
        if (typeof url === 'string' && url.startsWith('blob:')) {
            URL.revokeObjectURL(url);
        }
    }
    if (typeof state.finalPreviewUrl === 'string' && state.finalPreviewUrl.startsWith('blob:')) {
        URL.revokeObjectURL(state.finalPreviewUrl);
    }
}

function enterCaptureStep() {
    if (state.step !== 3 || !state.paid || !state.sessionCode) return;
    stopTimers();
    state.step = 4;
    render();
}

function renderPairingScreen() {
    stopTimers();
    if (stepper) stepper.hidden = true;
    if (controls) controls.hidden = true;
    content.innerHTML =
        heading(
            'KIOSK',
            'Ghép đôi máy chụp với cơ sở',
            'Nhập mã kích hoạt một lần do Quản lý hoặc Chủ cửa hàng cấp để liên kết máy này.'
        ) +
        /* HTML */ `<div class="panel" style="max-width:34rem;margin:0 auto;padding:2rem;">
            ${config.error ? `<div class="notice" style="margin-bottom:1rem;">${e(config.error)}</div>` : ''}
            <form id="kiosk-pair-form">
                <label class="field"
                    >Mã kích hoạt Kiosk (64 ký tự)
                    <input
                        id="kiosk-token-input"
                        name="token"
                        required
                        autocomplete="off"
                        placeholder="Dán mã kích hoạt từ trang Quản trị..."
                    />
                </label>
                <div class="payment-actions" style="margin-top:1.2rem;justify-content:flex-start;">
                    <button id="pair-submit" type="submit" class="button button-primary">
                        Kích hoạt máy chụp
                    </button>
                </div>
            </form>
            <p class="muted" style="margin-top:1rem;font-size:0.85rem;">
                Mã được lưu bằng cookie HttpOnly phía máy chủ. Khách hàng sử dụng kiosk không cần đăng nhập.
            </p>
        </div>`;

    content.querySelector('#kiosk-pair-form').onsubmit = async (event) => {
        event.preventDefault();
        const button = content.querySelector('#pair-submit');
        const token = content.querySelector('#kiosk-token-input').value.trim();
        button.disabled = true;
        try {
            const response = await fetch('api/kiosk/pair.php', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({ token }),
            });
            const data = await response.json();
            if (!response.ok || !data.ok) {
                toast(data.message || 'Không thể kích hoạt Kiosk.');
                button.disabled = false;
                return;
            }
            toast('Đã ghép đôi Kiosk thành công.');
            location.reload();
        } catch {
            toast('Lỗi kết nối máy chủ khi ghép đôi Kiosk.');
            button.disabled = false;
        }
    };
}

function renderUnavailableScreen() {
    stopTimers();
    if (stepper) stepper.hidden = true;
    if (controls) controls.hidden = true;
    const boothInfo = config.booth_info || {};
    const isBusy = Boolean(boothInfo.has_active_session);
    const statusLabel = isBusy
        ? `Máy đang xử lý lượt chụp ${e(boothInfo.active_session_code || '')}`
        : boothInfo.operational_status === 'maintenance'
          ? 'Máy đang bảo trì'
          : 'Máy tạm ngưng phục vụ';
    content.innerHTML =
        heading(
            'TRẠNG THÁI MÁY',
            statusLabel,
            'Hiện chưa thể tạo lượt chụp mới trên máy này. Vui lòng thử kiểm tra lại hoặc liên hệ nhân viên.'
        ) +
        /* HTML */ `<div class="panel" style="max-width:34rem;margin:0 auto;padding:2rem;text-align:center;">
            <p>
                <strong>${e(config.branch)}</strong> · ${e(config.booth)}
            </p>
            ${config.error ? `<p class="muted">${e(config.error)}</p>` : ''}
            <div class="payment-actions" style="margin-top:1.25rem;">
                <button id="recheck-booth" type="button" class="button button-primary">
                    Kiểm tra lại
                </button>
                <button id="unpair-booth" type="button" class="button button-outline">
                    Đổi mã kích hoạt
                </button>
            </div>
        </div>`;

    content.querySelector('#recheck-booth').onclick = () => location.reload();
    content.querySelector('#unpair-booth').onclick = async () => {
        await fetch('api/kiosk/pair.php', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ action: 'unpair' }),
        });
        location.reload();
    };
}

function frameOptions() {
    return { frame: state.frame, layout: state.layout, template: state.template,
        count: captureCount(), printShots: state.printShots, color: state.color, caption: state.caption };
}

function loadFramePhotos(sources) {
    return Promise.all(sources.map(async src => {
        const image = new Image();
        image.src = src;
        await image.decode();
        return image;
    }));
}

async function framePreview(canvas) {
    const options = frameOptions();
    drawFrame(canvas, options);
    const sources = state.photos.length ? state.photos : isAuthMode ? [] : Array(options.count).fill(sample);
    const images = await loadFramePhotos(sources);
    if (!canvas.isConnected) return;
    const filter = state.photos.length ? 'none' : currentCamera().filter;
    const redraw = () => drawFrame(canvas, { ...options, caption: state.caption, images, filter });
    redraw();
    content.querySelector('#caption')?.addEventListener('input', redraw);
}

function preview() {
    return '<canvas class="print-preview" aria-label="Bản xem trước khung in"></canvas>';
}

function render() {
    if (isAuthMode && !config.paired) {
        renderPairingScreen();
        return;
    }
    const hasResumableSession = Boolean(state.paid && state.sessionCode);
    if (
        isAuthMode &&
        !hasResumableSession &&
        (!config.ready || !config.cameras.length || !config.frames.length)
    ) {
        renderUnavailableScreen();
        return;
    }
    if (stepper) stepper.hidden = false;
    if (controls) controls.hidden = false;
    if (state.step !== 3) {
        stopTimers();
    }

    document.querySelectorAll('.step').forEach((step, index) => {
        step.classList.toggle('active', index === state.step);
        step.classList.toggle('complete', index < state.step);
        if (index === state.step) step.setAttribute('aria-current', 'step');
        else step.removeAttribute('aria-current');
    });
    back.disabled =
        state.step === 0 ||
        state.step >= 4 ||
        state.busy ||
        (state.step === 3 && state.paymentState === 'paid');
    next.disabled = state.step === 3 || state.step === 4 || state.busy;
    next.hidden = state.step === 6;
    back.hidden = state.step === 6;
    next.textContent = state.step === 5 ? 'Hoàn tất & lưu ảnh' :
        state.step === 1 && state.frameStage === 0 ? 'Tiếp tục' : 'Tiếp theo';
    summaryEl.textContent = state.step
        ? `${currentCamera().name} · ${currentFrame().name} · ${state.copies} bản in · ${money(total())}`
        : 'Một chút tự nhiên. Một chút là chính bạn.';
    [
        cameraScreen,
        frameScreen,
        copiesScreen,
        paymentScreen,
        captureScreen,
        decorateScreen,
        finishScreen,
    ][state.step]();
    const canvas = content.querySelector('.print-preview');
    if (canvas) framePreview(canvas).catch(() => toast('Không tải được ảnh xem trước.'));
}

function cameraScreen() {
    content.innerHTML =
        heading(
            '01',
            'Hôm nay, bạn là phiên bản nào?',
            'Chọn sắc ảnh bạn thích. Những khoảnh khắc còn lại, cứ tự nhiên nhé.'
        ) +
        /* HTML */ `<div class="camera-options">
                ${config.cameras
                    .map(
                        (camera) =>
                            /* HTML */ `<button
                                class="choice-card ${camera.id === state.camera ? 'selected' : ''}"
                                data-camera="${e(camera.id)}"
                                aria-pressed="${camera.id === state.camera}"
                            >
                                <span class="choice-check">✓</span
                                ><img
                                    class="camera-image"
                                    src="${sample}"
                                    alt="Minh họa sắc ảnh ${e(camera.name)}"
                                    style="filter:${e(camera.filter)}"
                                /><span class="choice-meta"
                                    ><span class="choice-number">${e(camera.code)}</span
                                    ><span
                                        ><strong>${e(camera.name)}</strong
                                        ><small>${e(camera.description)}</small></span
                                    ></span
                                >
                            </button>`
                    )
                    .join('')}
            </div>
            <p class="selection-tip">Ảnh minh họa sắc ảnh · chọn camera, rồi nhấn Tiếp theo</p>`;
    content.querySelectorAll('[data-camera]').forEach(
        (button) =>
            (button.onclick = () => {
                state.camera = button.dataset.camera;
                render();
            })
    );
}

function frameScreen() {
    const stage = state.frameStage;
    const sizeName = frame => ({ strip: 'Khung nhỏ', grid: 'Khung lớn' }[frame.id] || frame.name);
    const size = currentFrame();
    const patterns = layouts(state.frame);
    const titles = ['Chọn khung', 'Chọn 1 khung', 'Chọn 1 frame'];
    const fields = ['frame', 'layout', 'template'];
    const field = fields[stage];
    let choices;
    if (stage === 0) {
        choices = config.frames.map(frame => ({ id: frame.id, name: sizeName(frame), note: money(frame.price) }));
    } else if (stage === 1) {
        choices = patterns.map((pattern, i) => ({
            id: pattern.id, name: '0' + (i + 1), label: pattern.slots / pattern.columns + ' hàng, ' + pattern.columns + ' cột',
        }));
    } else {
        const mosaic = state.frame === 'grid' && state.layout === 'mosaic';
        choices = templates
            .filter(item => !mosaic || item.id !== 'landscape')
            .map(item => framePattern(state.frame, state.layout, item.id).cover
                ? { ...item, name: '1 ảnh lớn + 4 ảnh nhỏ' } : item);
        if (!choices.some(item => item.id === state.template)) state.template = choices[0].id;
    }
    content.innerHTML = `<header class="frame-heading"><h1>${titles[stage]}</h1>
        ${stage ? `<p>${e(sizeName(size))} - <b>${money(size.price)}/khung</b></p>` : ''}</header>
        <div class="frame-options frame-${field}">` + choices.map(choice => {
            const selected = choice.id === state[field];
            return `<button type="button" class="choice-card frame-choice ${selected ? 'selected' : ''}"
                data-${field}="${e(choice.id)}" aria-pressed="${selected}"
                ${stage === 2 ? `aria-label="${e(choice.name)}"` : choice.label ? `aria-label="${choice.name}, ${choice.label}"` : ''}>
                <span class="choice-check" aria-hidden="true">✓</span>
                <span class="frame-paper"><canvas aria-hidden="true"></canvas></span>
                ${stage === 2 ? '' : `<strong>${e(choice.name)}</strong>`}
                ${choice.note ? '<small>' + e(choice.note) + '</small>' : ''}</button>`;
        }).join('') + '</div>';
    if (stage === 2) {
        const pattern = framePattern(state.frame, state.layout, state.template);
        if (pattern.slots > captureCount()) {
            content.insertAdjacentHTML('beforeend', `<p class="selection-tip">Lượt chụp gồm ${captureCount()} ảnh. Các ô cùng số dùng chung một ảnh.</p>`);
        } else if (pattern.slots < captureCount()) {
            content.insertAdjacentHTML('beforeend', `<p class="selection-tip">Sau khi chụp, bạn chọn ${pattern.slots} trong ${captureCount()} ảnh để in.</p>`);
        }
        const index = choices.findIndex(item => item.id === state.template);
        content.insertAdjacentHTML('beforeend', `<div class="template-pager">
            <button class="button button-outline" aria-label="Mẫu trước" data-offset="-1">‹</button>
            <span>${index + 1} / ${choices.length}</span>
            <button class="button button-outline" aria-label="Mẫu sau" data-offset="1">›</button></div>`);
        content.querySelectorAll('[data-offset]').forEach(button => {
            button.onclick = () => {
                state.template = choices[(index + Number(button.dataset.offset) + choices.length) % choices.length].id;
                render();
                content.querySelector(`[data-offset="${button.dataset.offset}"]`).focus();
            };
        });
    }
    content.querySelectorAll('[data-' + field + ']').forEach(button => {
        const id = button.dataset[field];
        drawFrame(button.querySelector('canvas'), { ...frameOptions(), [field]: id,
            ...(stage === 0 ? {layout: 'standard'} : {}), template: stage === 2 ? id : 'classic',
            mode: ['size', 'layout', 'sample'][stage], caption: '' });
        button.onclick = () => {
            if (stage === 0 && id !== state.frame) {
                state.layout = 'standard';
                state.template = 'stars';
            }
            if (stage < 2) state.printShots = [];
            state[field] = id;
            state.copies = Math.max(includedCopies(), Math.min(maxCopies(), state.copies));
            render();
        };
    });
}

function copiesScreen() {
    const baseCopies = includedCopies();
    const limitCopies = maxCopies();
    const extraCount = Math.max(0, state.copies - baseCopies);
    content.innerHTML =
        heading(
            '03',
            'Chia nhau một chút kỷ niệm.',
            'Chọn số bản in để mỗi người đều có một tấm mang về.'
        ) +
        /* HTML */ `<div class="split-step">
            <div class="preview-stage">${preview()}</div>
            <div>
                <span class="eyebrow">SỐ LƯỢNG BẢN IN</span>
                <h2>Bạn muốn in bao nhiêu bản?</h2>
                <div class="copy-controls">
                    <button
                        id="minus"
                        aria-label="Giảm bản in"
                        ${state.copies <= baseCopies ? 'disabled' : ''}
                    >
                        −</button
                    ><strong aria-live="polite">${state.copies}</strong
                    ><button
                        id="plus"
                        aria-label="Tăng bản in"
                        ${state.copies >= limitCopies ? 'disabled' : ''}
                    >
                        +
                    </button>
                </div>
                <p>Đã bao gồm ${baseCopies} bản. Thêm mỗi bản ${money(extraCopyPrice())}.</p>
                <div class="price-row">
                    <span>${e(currentFrame().name)} · ${baseCopies} bản</span
                    ><strong>${money(currentFrame().price)}</strong>
                </div>
                <div class="price-row">
                    <span>Bản in thêm (${extraCount})</span
                    ><strong>${money(extraCount * extraCopyPrice())}</strong>
                </div>
                <div class="price-row total">
                    <span>Tổng thanh toán</span><strong>${money(total())}</strong>
                </div>
            </div>
        </div>`;
    content.querySelector('#minus').onclick = () => {
        state.copies = Math.max(baseCopies, state.copies - 1);
        render();
    };
    content.querySelector('#plus').onclick = () => {
        state.copies = Math.min(limitCopies, state.copies + 1);
        render();
    };
}

async function createServerOrder() {
    if (state.busy) return;
    state.busy = true;
    next.disabled = true;
    back.disabled = true;
    try {
        const frame = currentFrame();
        const response = await fetch('api/kiosk/orders.php', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({
                filter_code: currentCamera().id,
                package_code: frame.package_code || frame.id,
                print_copies: state.copies,
            }),
        });
        const data = await response.json();
        if (!response.ok || !data.ok) {
            toast(data.message || 'Không thể tạo đơn hàng.');
            if (response.status === 401 || response.status === 409) {
                setTimeout(() => location.reload(), 1200);
            }
            return;
        }
        state.order = {
            ...data,
            capture_count: frame.capture_count ?? 4,
            deliver_shots: frame.deliver_shots ?? true,
        };
        state.paid = false;
        state.sessionCode = null;
        state.paymentState = 'pending';
        state.paymentNote = 'Đang chờ thanh toán qua VNPay Sandbox';
        state.step = 3;
    } catch {
        toast('Lỗi kết nối máy chủ khi tạo đơn thanh toán.');
    } finally {
        state.busy = false;
        render();
    }
}

async function retryServerPayment() {
    if (!state.order || state.busy) return;
    state.busy = true;
    render();
    try {
        const response = await fetch('api/kiosk/retry-payment.php', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ order_code: state.order.order_code }),
        });
        const data = await response.json();
        if (!response.ok || !data.ok) {
            toast(data.message || 'Không thể tạo lại mã thanh toán.');
            return;
        }
        if (data.already_paid && !data.session?.code) {
            markPaidForReview();
            return;
        }
        if (data.already_paid && data.session?.code) {
            stopTimers();
            state.paid = true;
            state.sessionCode = data.session.code;
            state.paymentState = 'paid';
            state.paymentNote = 'Thanh toán thành công';
            await persistLocalSessionMeta(4);
            toast('Đơn hàng đã thanh toán trước đó. Lượt chụp đã sẵn sàng.');
            return;
        }
        state.order = {
            ...state.order,
            merchant_reference: data.merchant_reference,
            amount_vnd: data.amount_vnd,
            expires_at: data.expires_at,
            payment_url: data.payment_url,
        };
        state.paymentState = 'pending';
        state.paymentNote = 'Đã tạo mã thanh toán mới. Vui lòng quét QR.';
        pollAttempts = 0;
    } catch {
        toast('Lỗi kết nối khi tạo lại mã thanh toán.');
    } finally {
        state.busy = false;
        render();
    }
}

async function persistLocalSessionMeta(stepOverride = state.step, backgroundRecovery = false) {
    if (!isAuthMode || !state.sessionCode) return;
    try {
        await idb.saveSessionMeta({
            session_code: state.sessionCode,
            order_code: state.order?.order_code || state.order?.code || '',
            camera: state.camera,
            frame: state.frame,
            layout: state.layout,
            printShots: state.printShots,
            template: state.template,
            copies: state.copies,
            color: state.color,
            caption: state.caption,
            capture_count: captureCount(),
            deliver_shots: deliverShots(),
            social_consent: stepOverride === 6 && state.socialConsent === true,
            step: stepOverride,
            background_recovery: backgroundRecovery,
        });
    } catch {
        // Best-effort metadata save; shot blobs enforce strict await.
    }
}

function markPaidForReview() {
    stopTimers();
    state.paymentState = 'paid';
    state.sessionCode = null;
    state.paid = false;
}

async function checkOrderStatusOnce() {
    if (!state.order || state.step !== 3 || state.paymentState === 'paid') return;
    const order = state.order;
    try {
        const url = `api/kiosk/order-status.php?order_code=${encodeURIComponent(state.order.order_code)}`;
        const response = await fetch(url, { cache: 'no-store' });
        if (!response.ok) return;
        const data = await response.json();
        if (!data.ok) return;

        if (state.order !== order || state.step !== 3 || state.paymentState === 'paid') return;
        if (data.order_status === 'paid' && !data.session?.code) {
            markPaidForReview();
            render();
            return;
        }
        if (data.order_status === 'paid' && data.session?.code) {
            stopTimers();
            state.paid = true;
            state.sessionCode = data.session.code;
            state.paymentState = 'paid';
            state.paymentNote = 'Thanh toán thành công';
            await persistLocalSessionMeta(4);
            render();
            toast('Thanh toán thành công! Chuẩn bị bắt đầu lượt chụp.');
            return;
        }

        const attemptStatus = data.attempt?.status || 'pending';
        if (attemptStatus === 'failed') {
            stopTimers();
            state.paymentState = 'failed';
            state.paymentNote =
                'Giao dịch chưa thành công hoặc đã hủy. Nhấn Thanh toán lại để tạo mã QR mới.';
            render();
            return;
        }
        if (attemptStatus === 'expired' || data.order_status === 'expired') {
            stopTimers();
            state.paymentState = 'expired';
            state.paymentNote = 'Mã QR thanh toán đã hết hạn. Nhấn Thanh toán lại để tiếp tục.';
            render();
        }
    } catch {
        // Ignore transient polling failure and retry within bounded limit.
    }
}

function startPaymentPolling() {
    stopTimers();
    pollAttempts = 0;

    const updateCountdown = () => {
        const el = content.querySelector('#payment-countdown');
        if (!el || !state.order?.expires_at) return;
        const remainSec = Math.max(
            0,
            Math.floor((Date.parse(state.order.expires_at) - Date.now()) / 1000)
        );
        const mins = String(Math.floor(remainSec / 60)).padStart(2, '0');
        const secs = String(remainSec % 60).padStart(2, '0');
        el.textContent = remainSec > 0 ? `Còn ${mins}:${secs}` : 'Đã hết hạn';
    };
    updateCountdown();
    countdownTimer = setInterval(updateCountdown, 1000);

    const tick = async () => {
        if (state.step !== 3 || state.paymentState !== 'pending') return;
        pollAttempts += 1;
        await checkOrderStatusOnce();
        if (state.step === 3 && state.paymentState === 'pending' && pollAttempts < 320) {
            pollTimer = setTimeout(tick, 3000);
        } else if (pollAttempts >= 320 && state.paymentState === 'pending') {
            state.paymentNote =
                'Hết thời gian chờ tự động. Nhấn Kiểm tra lại hoặc liên hệ nhân viên.';
            const statusEl = content.querySelector('#payment-status');
            if (statusEl) statusEl.textContent = state.paymentNote;
        }
    };
    pollTimer = setTimeout(tick, 3000);
}

function paymentScreen() {
    if (!isAuthMode) {
        content.innerHTML =
            heading(
                '04',
                'Sắp đến giờ tỏa sáng rồi.',
                'Hoàn tất thanh toán để bắt đầu lượt chụp của bạn.'
            ) +
            /* HTML */ `<div class="split-step">
                <div>
                    <span class="eyebrow">LƯỢT CHỤP CỦA BẠN</span>
                    <h2>${e(currentFrame().name)} · ${state.copies} bản in</h2>
                    <div class="price-row">
                        <span>Camera</span><strong>${e(currentCamera().name)}</strong>
                    </div>
                    <div class="price-row">
                        <span>Vị trí</span><strong>${e(config.booth)}</strong>
                    </div>
                    <div class="price-row total">
                        <span>Tổng thanh toán</span><strong>${money(total())}</strong>
                    </div>
                    <div class="notice">
                        QR minh họa, không dùng để chuyển tiền. Dùng nút mô phỏng để thử luồng thanh
                        toán.
                    </div>
                </div>
                <div class="payment-panel">
                    <div id="payment-qr" class="qr-box"></div>
                    <div id="payment-status" class="payment-status" role="status">
                        Đang chờ thanh toán
                    </div>
                    <div class="payment-actions">
                        <button id="pay-success" class="button button-primary button-small">
                            Mô phỏng thành công</button
                        ><button id="pay-failed" class="button button-outline button-small">
                            Thử lỗi
                        </button>
                    </div>
                    <span class="demo-chip">Không phát sinh giao dịch thật</span>
                </div>
            </div>`;
        drawQr(
            content.querySelector('#payment-qr'),
            `PHOTO RAIN DEMO - NOT A PAYMENT - ${total()} VND`
        );
        content.querySelector('#pay-success').onclick = () => {
            state.paid = true;
            state.step = 4;
            render();
            toast('Thanh toán mô phỏng thành công. Lượt chụp đã sẵn sàng.');
        };
        content.querySelector('#pay-failed').onclick = () =>
            (content.querySelector('#payment-status').textContent =
                'Chưa nhận được thanh toán. Thử lại hoặc gọi nhân viên.');
        return;
    }

    const order = state.order;
    if (state.paymentState === 'paid' && !state.sessionCode) {
        content.innerHTML = heading('04', 'Đã nhận thanh toán.', 'Chưa thể cấp lượt chụp. Vui lòng liên hệ nhân viên và không thanh toán lại.') +
            `<div class="payment-panel" role="status">
                <h2>${money(order.amount_vnd)}</h2>
                <p>Mã đơn <strong>${e(order.order_code)}</strong></p>
                <p>Mã giao dịch <strong>${e(order.merchant_reference)}</strong></p>
                <p>Hãy đưa mã đơn này cho nhân viên để kiểm tra.</p>
                <button class="button button-outline" id="finish-review">Về màn hình đầu</button>
            </div>`;
        content.querySelector('#finish-review').onclick = () => location.reload();
        return;
    }
    const isPaidSuccess = state.paymentState === 'paid' && Boolean(state.sessionCode);
    const canRetry = state.paymentState === 'failed' || state.paymentState === 'expired';
    content.innerHTML =
        heading(
            '04',
            isPaidSuccess ? 'Thanh toán thành công.' : 'Sắp đến giờ tỏa sáng rồi.',
            isPaidSuccess
                ? 'Lượt chụp của bạn đã được kích hoạt. Chúc bạn có những khoảnh khắc thật vui!'
                : 'Quét mã QR bằng điện thoại để mở cổng thanh toán VNPay Sandbox.'
        ) +
        /* HTML */ `<div class="split-step">
            <div>
                <span class="eyebrow">ĐƠN DỊCH VỤ ${e(order.order_code)}</span>
                <h2>
                    ${e(order.package_name || currentFrame().name)} · ${order.print_copies} bản in
                </h2>
                <div class="price-row">
                    <span>Camera</span
                    ><strong>${e(order.filter_name || currentCamera().name)}</strong>
                </div>
                <div class="price-row">
                    <span>Vị trí</span><strong>${e(order.booth_name || config.booth)}</strong>
                </div>
                <div class="price-row">
                    <span>Mã giao dịch</span><strong>${e(order.merchant_reference)}</strong>
                </div>
                <div class="price-row total">
                    <span>${isPaidSuccess ? 'Số tiền đã thanh toán' : 'Tổng thanh toán'}</span
                    ><strong>${money(order.amount_vnd)}</strong>
                </div>
                ${isPaidSuccess
                    ? `<div class="notice">Mã lượt chụp <strong>${e(state.sessionCode)}</strong> đã sẵn sàng. Hệ thống sẽ tự động mở bước chụp ảnh sau giây lát.</div>`
                    : `<div class="notice">Đây là mã QR dẫn tới trang thanh toán VNPay Sandbox (không phải VietQR chuyển khoản trực tiếp). Lượt chụp chỉ mở sau khi máy chủ xác nhận IPN.</div>`}
            </div>
            ${isPaidSuccess
                ? `<div class="payment-panel">
                    <span class="badge success">Thanh toán thành công</span>
                    <p style="font-size:1.5rem;font-weight:700;color:var(--brand);margin:14px 0 8px;">${money(order.amount_vnd)}</p>
                    <p class="muted" role="status" style="margin:0 0 18px;">
                        Lượt chụp đã được cấp. Tự động chuyển sang bước chụp ảnh sau giây lát.
                    </p>
                    <div class="payment-actions">
                        <button id="start-capture-now" type="button" class="button button-primary">
                            Bắt đầu chụp ảnh
                        </button>
                    </div>
                </div>`
                : `<div class="payment-panel">
                    <div id="payment-qr" class="qr-box"></div>
                    <div id="payment-status" class="payment-status" role="status">
                        ${e(state.paymentNote || 'Đang chờ thanh toán qua VNPay Sandbox')}
                    </div>
                    <div class="demo-chip" id="payment-countdown">Đang tính thời hạn...</div>
                    <div class="payment-actions" style="margin-top:12px;">
                        <button id="check-payment" type="button" class="button button-outline button-small">
                            Kiểm tra trạng thái
                        </button>
                        ${canRetry
                            ? `<button id="retry-payment" type="button" class="button button-primary button-small">Thanh toán lại</button>`
                            : `<a class="button button-outline button-small" href="${e(order.payment_url)}" target="_blank" rel="noopener">Mở trang VNPay</a>`}
                    </div>
                </div>`}
        </div>`;

    if (isPaidSuccess) {
        stopTimers();
        content.querySelector('#start-capture-now').onclick = () => enterCaptureStep();
        autoAdvanceTimer = setTimeout(enterCaptureStep, 5000);
        return;
    }

    drawQr(content.querySelector('#payment-qr'), order.payment_url);
    content.querySelector('#check-payment').onclick = () => checkOrderStatusOnce();
    const retryBtn = content.querySelector('#retry-payment');
    if (retryBtn) {
        retryBtn.onclick = () => retryServerPayment();
    }
    if (state.paymentState === 'pending') {
        startPaymentPolling();
    }
}

function captureScreen() {
    const totalShots = captureCount();
    const capturedCount = state.photos.length;
    if (!isAuthMode) {
        content.innerHTML =
            heading(
                '05',
                'Cứ cười theo cách của bạn.',
                `Chúng mình sẽ chụp ${totalShots} tấm. Mỗi tấm có 3 giây để bạn tạo dáng.`
            ) +
            /* HTML */ `<div class="capture-stage">
                    <img
                        id="sample-preview"
                        src="${sample}"
                        alt="Ảnh mẫu cho lượt chụp"
                        style="filter:${e(currentCamera().filter)}"
                    /><video
                        id="camera-preview"
                        autoplay
                        playsinline
                        muted
                        hidden
                        style="filter:${e(currentCamera().filter)}"
                    ></video
                    ><span class="capture-tag" id="capture-tag">Chế độ ảnh mẫu</span>
                    <div class="countdown" id="countdown" hidden></div>
                </div>
                <div class="capture-actions">
                    <button id="start-capture" class="button button-primary">
                        Bắt đầu chụp ${totalShots} tấm</button
                    ><button id="enable-camera" class="button button-outline">
                        Dùng webcam của tôi
                    </button>
                </div>
                <p class="shot-count" id="shot-count">
                    Ảnh chỉ được giữ trong phiên trình duyệt này.
                </p>`;
        content.querySelector('#enable-camera').onclick = enableCamera;
        content.querySelector('#start-capture').onclick = takePhotos;
        return;
    }

    // Auth mode: strictly real webcam + IndexedDB checkpoints, ZERO sample fallback.
    const resumeLabel =
        capturedCount > 0
            ? `Chụp tiếp tấm ${capturedCount + 1} / ${totalShots}`
            : `Bắt đầu chụp ${totalShots} tấm`;

    content.innerHTML =
        heading(
            '05',
            'Cứ cười theo cách của bạn.',
            `Chúng mình sẽ chụp ${totalShots} tấm. Mỗi tấm có 3 giây để bạn tạo dáng.`
        ) +
        /* HTML */ `<div class="capture-stage">
                <video
                    id="camera-preview"
                    autoplay
                    playsinline
                    muted
                    style="filter:${e(currentCamera().filter)}"
                ></video
                ><span class="capture-tag" id="capture-tag">Đang kết nối camera...</span>
                <div class="countdown" id="countdown" hidden></div>
            </div>
            ${cameraDisconnected
                ? `<div class="notice" style="max-width:670px;margin:14px auto 0;">Mất kết nối camera giữa chừng. ${capturedCount} ảnh đã chụp vẫn được lưu an toàn trên máy. Hãy cấp quyền hoặc kết nối lại camera để tiếp tục.</div>`
                : ''}
            <div class="capture-actions">
                <button id="start-capture" class="button button-primary" disabled>
                    ${e(resumeLabel)}</button
                ><button id="enable-camera" class="button button-outline">
                    Kết nối lại camera
                </button>
            </div>
            <p class="shot-count" id="shot-count">
                Mã lượt chụp: <strong>${e(state.sessionCode || '')}</strong> · Đã lưu tạm ${capturedCount}/${totalShots} ảnh trên máy chụp.
            </p>
            <div style="text-align:center;margin-top:8px;">
                <button id="skip-capture-test" type="button" class="button button-quiet button-small" style="font-size:0.8rem;opacity:0.75;">
                    Bỏ qua chụp (tạo ${totalShots} ảnh ngẫu nhiên)
                </button>
            </div>`;

    content.querySelector('#enable-camera').onclick = enableCamera;
    content.querySelector('#start-capture').onclick = takePhotos;
    content.querySelector('#skip-capture-test').onclick = skipCaptureWithRandomPhotos;
    enableCamera();
}

async function enableCamera() {
    const button = content.querySelector('#enable-camera');
    const captureButton = content.querySelector('#start-capture');
    const tag = content.querySelector('#capture-tag');
    if (button) button.disabled = true;
    if (captureButton) captureButton.disabled = true;
    try {
        if (!navigator.mediaDevices?.getUserMedia) throw new Error('unsupported');
        stopCamera();
        stream = await navigator.mediaDevices.getUserMedia({
            video: { facingMode: 'user' },
            audio: false,
        });
        cameraDisconnected = false;
        const track = stream.getVideoTracks()[0];
        if (track) {
            track.addEventListener('ended', () => {
                cameraDisconnected = true;
                stopCamera();
                if (!state.busy && state.step === 4) {
                    render();
                }
            });
        }
        const video = content.querySelector('#camera-preview');
        video.srcObject = stream;
        video.hidden = false;
        await video.play();
        const sampleImg = content.querySelector('#sample-preview');
        if (sampleImg) sampleImg.hidden = true;
        if (tag) tag.textContent = 'Camera đã sẵn sàng';
        if (captureButton) captureButton.disabled = false;
    } catch {
        stopCamera();
        cameraDisconnected = isAuthMode;
        if (tag) tag.textContent = isAuthMode ? 'Chưa có quyền camera' : 'Chế độ ảnh mẫu';
        if (button) button.disabled = false;
        if (!isAuthMode && captureButton) {
            captureButton.disabled = false;
        }
        toast(
            isAuthMode
                ? 'Không mở được camera. Vui lòng cấp quyền camera hoặc liên hệ nhân viên.'
                : 'Chưa mở được webcam. Cho phép camera trong trình duyệt hoặc tiếp tục bằng ảnh mẫu.'
        );
    } finally {
        if (button) button.disabled = false;
    }
}

const wait = (milliseconds) => new Promise((resolve) => setTimeout(resolve, milliseconds));
function stopCamera() {
    stream?.getTracks().forEach((track) => track.stop());
    stream = null;
}

function canvasToBlob(canvas, type, quality) {
    return new Promise((resolve, reject) => {
        canvas.toBlob(
            (blob) => (blob ? resolve(blob) : reject(new Error('Không tạo được tệp ảnh.'))),
            type,
            quality
        );
    });
}

async function generateRandomShotBlob(shotNumber, totalShots) {
    const palettes = [
        ['#8d2036', '#f2b8c6', '#fff5f7'],
        ['#2b4c7e', '#92b4ec', '#eef4ff'],
        ['#2d6a4f', '#95d5b2', '#f1faee'],
        ['#6b3e99', '#cdb4db', '#faf5ff'],
        ['#b5542b', '#f4a261', '#fff8f0'],
        ['#4a3f35', '#d5bdaf', '#faf7f2'],
    ];
    const [c1, c2, c3] = palettes[Math.floor(Math.random() * palettes.length)];
    const canvas = document.createElement('canvas');
    canvas.width = 800;
    canvas.height = 600;
    const ctx = canvas.getContext('2d');
    ctx.filter = currentCamera().filter;

    const grad = ctx.createLinearGradient(
        Math.random() * 250,
        Math.random() * 200,
        550 + Math.random() * 250,
        400 + Math.random() * 200
    );
    grad.addColorStop(0, c1);
    grad.addColorStop(0.55, c2);
    grad.addColorStop(1, c3);
    ctx.fillStyle = grad;
    ctx.fillRect(0, 0, 800, 600);

    for (let i = 0; i < 8; i++) {
        ctx.save();
        ctx.globalAlpha = 0.14 + Math.random() * 0.18;
        ctx.fillStyle = i % 2 === 0 ? '#ffffff' : c1;
        ctx.beginPath();
        ctx.arc(
            60 + Math.random() * 680,
            60 + Math.random() * 480,
            25 + Math.random() * 85,
            0,
            Math.PI * 2
        );
        ctx.fill();
        ctx.restore();
    }

    ctx.fillStyle = 'rgba(255, 255, 255, 0.88)';
    ctx.fillRect(48, 48, 704, 504);
    ctx.fillStyle = c1;
    ctx.fillRect(48, 48, 704, 88);

    ctx.fillStyle = '#ffffff';
    ctx.textAlign = 'center';
    ctx.font = 'bold 30px Arial';
    ctx.fillText('PHOTO RAIN · TEST SHOT', 400, 102);

    ctx.fillStyle = '#2d1c22';
    ctx.font = 'bold 52px Arial';
    ctx.fillText(`SHOT #0${shotNumber} / 0${totalShots}`, 400, 270);

    const hexTag = Math.random().toString(16).slice(2, 8).toUpperCase();
    ctx.font = '24px Arial';
    ctx.fillText(`Lượt chụp: ${state.sessionCode || ''}`, 400, 345);
    ctx.font = '18px Arial';
    ctx.fillStyle = '#6c5860';
    ctx.fillText(
        `${new Date().toLocaleTimeString('vi-VN')} · #${hexTag}`,
        400,
        410
    );

    return canvasToBlob(canvas, 'image/jpeg', 0.9);
}

async function takePhotos() {
    if (state.busy || !state.paid) return;
    if (isAuthMode && (!stream || !stream.active)) {
        toast('Camera chưa sẵn sàng. Hãy kết nối camera trước khi chụp.');
        return;
    }

    state.busy = true;
    if (!isAuthMode) {
        state.photos = [];
    }
    content.querySelectorAll('button').forEach((button) => (button.disabled = true));
    const totalShots = captureCount();

    try {
        if (isAuthMode && state.sessionCode) {
            const res = await fetch('api/kiosk/session-state.php', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({ session_code: state.sessionCode, action: 'start' }),
            });
            const data = await res.json();
            if (!res.ok || !data.ok) {
                state.busy = false;
                render();
                toast('Lượt chụp chưa hợp lệ hoặc đã kết thúc. Vui lòng liên hệ nhân viên.');
                return;
            }
        }

        const source = stream
            ? content.querySelector('video')
            : content.querySelector('#sample-preview');
        if (!source) throw new Error('missing_source');
        if (source instanceof HTMLImageElement) await source.decode();

        const counter = content.querySelector('#countdown');
        for (let index = state.photos.length; index < totalShots; index++) {
            content.querySelector('#shot-count').textContent =
                `Chuẩn bị chụp tấm ${index + 1} / ${totalShots}`;
            counter.hidden = false;
            for (let seconds = 3; seconds > 0; seconds--) {
                if (isAuthMode && (!stream || !stream.active || source.readyState < 2)) {
                    throw new Error('camera_disconnected');
                }
                counter.textContent = seconds;
                await wait(isAuthMode ? 650 : 1000);
            }
            if (isAuthMode && (!stream || !stream.active || source.readyState < 2)) {
                throw new Error('camera_disconnected');
            }

            const canvas = document.createElement('canvas');
            canvas.width = 800;
            canvas.height = 600;
            const context = canvas.getContext('2d');
            context.filter = currentCamera().filter;
            const width = source.videoWidth || source.naturalWidth;
            const height = source.videoHeight || source.naturalHeight;
            if (!width || !height) throw new Error('camera_disconnected');
            const cropHeight = Math.min(height, width * 0.75);
            const cropWidth = cropHeight / 0.75;
            if (stream) {
                context.translate(800, 0);
                context.scale(-1, 1);
            }
            context.drawImage(
                source,
                (width - cropWidth) / 2,
                (height - cropHeight) / 2,
                cropWidth,
                cropHeight,
                0,
                0,
                800,
                600
            );

            if (isAuthMode) {
                const slot = `shot_${index + 1}`;
                const blob = await canvasToBlob(canvas, 'image/jpeg', 0.9);
                await idb.saveShotBlob(state.sessionCode, slot, blob, 'image/jpeg');
                state.localBlobs[slot] = blob;
                state.photos.push(URL.createObjectURL(blob));
                await persistLocalSessionMeta(4);
            } else {
                state.photos.push(canvas.toDataURL('image/jpeg', 0.85));
            }
            counter.textContent = '✓';
            await wait(250);
        }

        stopCamera();
        state.step = 5;
        state.busy = false;
        await persistLocalSessionMeta(5);
        render();
    } catch (err) {
        state.busy = false;
        stopCamera();
        if (err && err.message === 'camera_disconnected') {
            cameraDisconnected = true;
            toast('Camera bị ngắt kết nối. Các ảnh đã chụp vẫn được giữ trong IndexedDB.');
        } else {
            toast(
                isAuthMode
                    ? 'Không ghi được ảnh vào bộ nhớ tạm hoặc camera gặp sự cố. Hãy kiểm tra lại.'
                    : 'Không tải được ảnh. Vui lòng thử chụp lại.'
            );
        }
        render();
    }
}

async function skipCaptureWithRandomPhotos() {
    if (state.busy || !state.paid || !state.sessionCode) return;
    state.busy = true;
    content.querySelectorAll('button').forEach((button) => (button.disabled = true));
    const totalShots = captureCount();

    try {
        const res = await fetch('api/kiosk/session-state.php', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ session_code: state.sessionCode, action: 'start' }),
        });
        const data = await res.json();
        if (!res.ok || !data.ok) {
            state.busy = false;
            render();
            toast('Lượt chụp chưa hợp lệ hoặc đã kết thúc. Vui lòng liên hệ nhân viên.');
            return;
        }

        for (let index = state.photos.length; index < totalShots; index++) {
            const slot = `shot_${index + 1}`;
            const blob = await generateRandomShotBlob(index + 1, totalShots);
            await idb.saveShotBlob(state.sessionCode, slot, blob, 'image/jpeg');
            state.localBlobs[slot] = blob;
            state.photos.push(URL.createObjectURL(blob));
            await persistLocalSessionMeta(4);
        }

        stopCamera();
        state.step = 5;
        state.busy = false;
        await persistLocalSessionMeta(5);
        render();
        toast(`Đã tạo ${totalShots} ảnh ngẫu nhiên để tiếp tục kiểm thử.`);
    } catch {
        state.busy = false;
        stopCamera();
        toast('Không tạo được ảnh ngẫu nhiên hoặc chưa lưu được vào IndexedDB.');
        render();
    }
}

function decorateScreen() {
    const { slots } = framePattern(state.frame, state.layout, state.template);
    const chooseShots = slots < captureCount();
    if (chooseShots && state.printShots?.length !== slots) {
        state.printShots = Array.from({ length: slots }, (_, i) => i);
    }
    content.innerHTML =
        heading(
            '06',
            'Thêm một chút dấu ấn riêng.',
            'Chọn màu khung và một lời nhắn cho bộ ảnh của bạn.'
        ) +
        /* HTML */ `<div class="split-step">
            <div class="preview-stage">${preview()}</div>
            <div>
                <h2>Chiếc khung của bạn</h2>
                ${chooseShots ? `<label>Chọn ${slots} ảnh để in</label><p class="muted">Chạm ảnh khác để thay ảnh đầu tiên trong khung.</p>
                    <div class="print-shots">${state.photos.map((src, i) =>
                        `<button type="button" data-shot="${i}" aria-label="Ảnh ${i+1}" aria-pressed="${state.printShots.includes(i)}">
                            <img src="${e(src)}" alt=""></button>`).join('')}</div>` : ''}
                <label>Màu khung</label>
                <div class="color-options">
                    ${[
                        ['#ffffff', 'Trắng'],
                        ['#f2d8df', 'Hồng'],
                        ['#e6e2f1', 'Tím'],
                        ['#dfe9e1', 'Xanh'],
                        ['#f3e5cf', 'Kem'],
                    ]
                        .map(
                            ([color, label]) =>
                                /* HTML */ `<button
                                    class="color-swatch ${state.color === color ? 'selected' : ''}"
                                    style="background:${color}"
                                    data-color="${color}"
                                    aria-label="${label}"
                                    aria-pressed="${state.color === color}"
                                ></button>`
                        )
                        .join('')}
                </div>
                <label class="field"
                    >Lời nhắn trên ảnh<input
                        id="caption"
                        maxlength="48"
                        value="${e(state.caption)}"
                        placeholder="Một lời nhắn nhỏ…"
                /></label>
                <p class="muted">Tối đa 48 ký tự.</p>
                ${isAuthMode ? `<label class="social-consent">
                    <input id="social-consent" type="checkbox" autocomplete="off" ${state.socialConsent ? 'checked' : ''}>
                    <span>Tôi đồng ý cho PhotoRain đăng ảnh ghép này lên mạng xã hội.
                        <small>Không bắt buộc. Chỉ tích khi mọi người trong ảnh đều đồng ý. Bạn có thể rút lại trên trang nhận ảnh.</small>
                    </span>
                </label>` : ''}
            </div>
        </div>`;
    content.querySelectorAll('[data-shot]').forEach(button => {
        button.onclick = () => {
            const index = Number(button.dataset.shot);
            if (state.printShots.includes(index)) return;
            state.printShots = [...state.printShots.slice(1), index];
            persistLocalSessionMeta(5);
            render();
        };
    });
    content.querySelectorAll('[data-color]').forEach(
        (button) =>
            (button.onclick = () => {
                state.color = button.dataset.color;
                persistLocalSessionMeta(5);
                render();
            })
    );
    content.querySelector('#social-consent')?.addEventListener('change', event => {
        state.socialConsent = event.target.checked;
    });
    content.querySelector('#caption').oninput = (event) => {
        state.caption = event.target.value.slice(0, 48);
        persistLocalSessionMeta(5);
    };
}

async function makeStrip() {
    const canvas = document.createElement('canvas');
    const images = await loadFramePhotos(state.photos);
    if (images.length !== captureCount()) throw new Error('Thiếu ảnh chụp để ghép khung.');
    drawFrame(canvas, { ...frameOptions(), images });
    return canvas;
}

async function syncSessionToCloud() {
    if (!isAuthMode || !state.sessionCode || syncInProgress) return;
    syncInProgress = true;
    state.syncError = '';
    state.missingLocalData = false;
    updateSyncStatusDom();

    try {
        await fetch('api/kiosk/session-state.php', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ session_code: state.sessionCode, action: 'syncing' }),
        });

        // Always inspect server progress first so retries skip already-stored objects
        // and packages with deliver_shots=false (1/1) only upload `final`.
        const progRes = await fetch(
            `api/kiosk/session-progress.php?session_code=${encodeURIComponent(state.sessionCode)}`,
            { cache: 'no-store' }
        );
        if (!progRes.ok) throw new Error('Không đọc được tiến độ đồng bộ từ máy chủ.');
        const prog = await progRes.json();
        if (!prog.ok) throw new Error(prog.error || 'Lỗi tiến độ');
        if (prog.expired_cleaned_at || (prog.expires_at && Date.parse(prog.expires_at) <= Date.now())) {
            await idb.deleteSession(state.sessionCode);
            state.missingLocalData = true;
            throw new Error('Bộ ảnh đã hết hạn lưu trữ 7 ngày hoặc đã được dọn dẹp.');
        }
        state.sync = { ...(state.sync || {}), ...prog };
        updateSyncStatusDom();

        const idbBlobs = await idb.getSessionBlobs(state.sessionCode);
        const filesToSync = (prog.files || []).filter((f) => f.state !== 'stored');

        for (const item of filesToSync) {
            const slot = item.slot;
            const localEntry = idbBlobs[slot];
            const blob = localEntry?.blob || (slot === 'final' ? state.finalBlob : state.localBlobs[slot]);
            if (!blob) {
                state.missingLocalData = true;
                throw new Error(`Không còn bản tạm trên máy chụp cho vị trí ${slot}.`);
            }

            const form = new FormData();
            form.append('session_code', state.sessionCode);
            form.append('slot', slot);
            form.append('file', blob, `${slot}.${slot === 'final' ? 'png' : 'jpg'}`);

            const upRes = await fetch('api/kiosk/upload-photo.php', {
                method: 'POST',
                body: form,
            });
            let upData = null;
            try {
                upData = await upRes.json();
            } catch {}
            if (!upRes.ok || !upData || !upData.ok) {
                if (upRes.status === 410 || upData?.error === 'collection_expired') {
                    await idb.deleteSession(state.sessionCode);
                    state.missingLocalData = true;
                }
                throw new Error(upData?.message || `Tải lên ${slot} thất bại.`);
            }
            await idb.markBlobUploaded(state.sessionCode, slot);
            state.sync = {
                ...(state.sync || {}),
                stored_files: upData.stored_files,
                required_files: upData.required_files,
                missing_slots: upData.missing_slots,
                progress_status: upData.progress_status,
                expires_at: upData.expires_at,
            };
            updateSyncStatusDom();
        }

        // All required deliverable slots are stored -> finalize print queue + Gallery QR link.
        const finRes = await fetch('api/kiosk/finalize-session.php', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({
                session_code: state.sessionCode,
                frame_color: state.color,
                caption: state.caption,
                social_consent: state.socialConsent === true,
                recover_lost_qr: !state.sync?.gallery_url,
            }),
        });
        let finData = null;
        try {
            finData = await finRes.json();
        } catch {}
        if (!finRes.ok || !finData || !finData.ok) {
            if (finRes.status === 410 || finData?.error === 'collection_expired') {
                await idb.deleteSession(state.sessionCode);
                state.missingLocalData = true;
            }
            throw new Error(finData?.message || finData?.error || 'Chưa hoàn tất được lượt chụp.');
        }

        state.sync = { ...(state.sync || {}), ...finData };
        if (finData.complete && (finData.gallery_url || finData.link_already_exists)) {
            if (finData.print_job?.status === 'queued') {
                watchQueuedPrint(state.sessionCode, content.querySelector('#print-notice'));
            }
            await idb.deleteSession(state.sessionCode);
            config.active_session = null;
            if (config.booth_info) {
                config.booth_info.has_active_session = false;
                config.booth_info.active_session_code = null;
            }
        }
    } catch (err) {
        state.syncError = err?.message || 'Mất kết nối khi đồng bộ ảnh lên Storage.';
    } finally {
        syncInProgress = false;
        if (state.step === 6) {
            updateSyncStatusDom();
        }
    }
}

async function watchQueuedPrint(code, notice) {
    const active = () => notice?.isConnected && state.sessionCode === code && state.sync?.print_job?.status === 'queued';
    while (active()) {
        await new Promise(resolve => setTimeout(resolve, 5000));
        if (!active()) return;
        if (document.hidden) continue;
        try {
            const response = await fetch(`api/kiosk/session-progress.php?session_code=${encodeURIComponent(code)}`, { cache: 'no-store' });
            if (response.status === 401 || response.status === 404) return;
            if (!response.ok) continue;
            const progress = await response.json();
            if (active() && progress.ok && progress.session_code === code && progress.print_job) {
                state.sync.print_job = progress.print_job;
                showPrintResult(notice, progress.print_job, true);
            }
        } catch {
            // Keep the existing QR available while the status request is offline.
        }
    }
}

function showPrintResult(notice, job, complete) {
    if (job?.status === 'printed') {
        notice.textContent = `Đã mô phỏng in ${job.printed_copies ?? job.requested_copies} bản. Chưa kết nối máy in vật lý.`;
    } else if (job?.status === 'failed' || job?.status === 'partial') {
        notice.textContent = 'Ảnh chưa in đủ. Vui lòng báo nhân viên và cung cấp mã đơn để được hỗ trợ.';
    } else if (complete) {
        notice.textContent = job?.status === 'queued'
            ? 'Lệnh in đang chờ. Vui lòng đưa mã đơn cho nhân viên để xử lý. Bạn vẫn có thể quét QR nhận ảnh.'
            : 'Chưa nhận được kết quả in. Vui lòng đưa mã đơn cho nhân viên kiểm tra.';
    } else {
        notice.textContent = 'Ảnh sẽ được in mô phỏng sau khi lưu đủ bộ ảnh.';
    }
}

function updateSyncStatusDom() {
    if (!isAuthMode || state.step !== 6) return;
    const sync = state.sync || {};
    const required = Number(sync.required_files ?? (deliverShots() ? captureCount() + 1 : 1));
    const stored = Number(sync.stored_files ?? 0);
    const complete = Boolean(
        !state.syncError
            && sync.complete
            && stored > 0
            && stored === required
            && (sync.gallery_url || sync.link_already_exists)
    );

    const badge = content.querySelector('#sync-badge');
    const stageText = content.querySelector('#sync-stage-text');
    const qrTarget = content.querySelector('#download-qr');
    const qrNote = content.querySelector('#qr-note');
    const retryBtn = content.querySelector('#retry-sync-btn');
    const handoffBtn = content.querySelector('#handoff-sync-btn');
    const printNotice = content.querySelector('#print-notice');
    const newBtn = content.querySelector('#new-session');

    if (badge) {
        badge.className = `badge ${complete ? 'success' : state.syncError ? 'danger' : 'warning'}`;
        badge.textContent = complete
            ? `Đã lưu đủ ${stored}/${required} ảnh`
            : state.syncError
              ? `Đang tạm dừng đồng bộ (${stored}/${required})`
              : `Đang đồng bộ ảnh (${stored}/${required})`;
    }

    if (stageText) {
        const shotsDone = state.photos.length >= captureCount();
        const finalDone = Boolean(state.finalPreviewUrl || state.finalBlob || sync.stored_files > 0);
        const parts = [
            shotsDone ? `Đã chụp ${captureCount()}/${captureCount()}` : 'Đang khôi phục',
            finalDone ? 'Đã ghép ảnh' : 'Đang ghép ảnh',
            complete ? `Đã bàn giao đủ ${stored}/${required} tệp` : `Đồng bộ Storage: ${stored}/${required}`,
        ];
        stageText.textContent = parts.join(' · ') + (state.syncError ? ` · Lỗi: ${state.syncError}` : '');
    }

    if (printNotice) showPrintResult(printNotice, sync.print_job, complete);

    if (qrTarget && qrNote) {
        if (complete && sync.gallery_url) {
            drawQr(qrTarget, sync.gallery_url);
            qrNote.innerHTML = `Quét mã QR bằng điện thoại để tải ảnh (hạn 7 ngày). <a href="${e(sync.gallery_url)}">Mở trang nhận ảnh</a>`;
        } else if (complete && sync.link_already_exists) {
            const refOrder = sync.order_code || state.order?.order_code || '';
            const refSession = sync.session_code || state.sessionCode || '';
            qrTarget.textContent = 'Bộ ảnh đã lưu đủ. Liên kết QR đã tạo trước đó.';
            qrNote.textContent = `Cung cấp mã đơn ${refOrder} (lượt ${refSession}) cho nhân viên để tra cứu và cấp lại QR.`;
        } else if (state.missingLocalData) {
            qrTarget.textContent = 'Không còn bản tạm để phục hồi';
            qrNote.textContent = 'Vui lòng liên hệ nhân viên kiểm tra trạng thái lưu trữ.';
        } else {
            qrTarget.textContent = state.syncError
                ? 'Chờ kết nối lại để tiếp tục đồng bộ...'
                : 'Đang đồng bộ đủ ảnh để tạo QR...';
            qrNote.textContent = 'Ảnh được giữ an toàn trong IndexedDB và tự động tải lên khi có mạng.';
        }
    }

    if (retryBtn) {
        retryBtn.hidden = complete || state.missingLocalData;
        retryBtn.disabled = syncInProgress;
    }
    if (handoffBtn) {
        handoffBtn.hidden = complete;
        handoffBtn.disabled = syncInProgress || handoffBusy;
    }
    if (newBtn) {
        newBtn.disabled = !complete && !state.missingLocalData;
    }
}

async function finishScreen() {
    if (!isAuthMode) {
        content.innerHTML =
            heading(
                '07',
                'Kỷ niệm đã sẵn sàng mang về.',
                'Giữ một bản cho mình, gửi một bản cho người bạn thương.'
            ) +
            /* HTML */ `<div class="finish-view">
                <div class="finish-grid">
                    <div id="finished-photo"></div>
                    <div>
                        <span class="badge success">Đã hoàn tất lượt chụp</span>
                        <h2 style="margin-top:20px">Nhận ảnh số của bạn</h2>
                        <div class="qr-box" id="download-qr"></div>
                        <p class="demo-label">Bản local: mở trang nhận ảnh trên cùng trình duyệt.</p>
                        <div class="payment-actions">
                            <a class="button button-primary" href="gallery" hidden>Mở trang nhận ảnh</a>
                        </div>
                    </div>
                </div>
                <div class="notice">
                    Đã mô phỏng in ${state.copies} bản. Chưa kết nối máy in hoặc lưu ảnh lên
                    máy chủ.
                </div>
                <button id="new-session" class="button button-quiet" style="margin-top:15px">
                    Bắt đầu lượt chụp mới
                </button>
            </div>`;
        try {
            const canvas = await makeStrip();
            content.querySelector('#finished-photo').append(canvas);
            const result = {
                strip: canvas.toDataURL('image/png'),
                photos: state.photos,
                camera: currentCamera().name,
                frame: currentFrame().name,
                copies: state.copies,
                createdAt: new Date().toISOString(),
            };
            try {
                sessionStorage.setItem('photorain.gallery', JSON.stringify(result));
                drawQr(content.querySelector('#download-qr'), new URL('gallery', location.href).href);
                content.querySelector('a[href="gallery"]').hidden = false;
            } catch {
                toast('Không thể lưu bộ ảnh trên trình duyệt để mở trang nhận ảnh.');
            }
        } catch {
            toast('Chưa ghép được ảnh. Vui lòng thử lại.');
        }
        content.querySelector('#new-session').onclick = resetKioskSession;
        return;
    }

    // Auth mode: save final composite in IndexedDB, sync slots to Storage, show real Gallery QR.
    content.innerHTML =
        heading(
            '07',
            'Kỷ niệm đang được lưu giữ.',
            'Giữ một bản cho mình, gửi một bản cho người bạn thương.'
        ) +
        /* HTML */ `<div class="finish-view">
            <div class="finish-grid">
                <div id="finished-photo"></div>
                <div>
                    <span id="sync-badge" class="badge warning">Đang chuẩn bị đồng bộ...</span>
                    <p id="sync-stage-text" class="demo-label" style="margin-top:10px;"></p>
                    <h2 style="margin-top:16px">Nhận ảnh số của bạn</h2>
                    <div class="qr-box" id="download-qr">Đang xử lý...</div>
                    <p id="qr-note" class="demo-label" style="margin-top:10px;"></p>
                    <div class="payment-actions" style="margin-top:12px;">
                        <button id="retry-sync-btn" class="button button-primary" type="button">
                            Thử đồng bộ lại
                        </button>
                        <button id="handoff-sync-btn" class="button button-quiet" type="button" hidden>
                            Chuyển đồng bộ nền &amp; giải phóng máy
                        </button>
                    </div>
                </div>
            </div>
            <div class="notice" id="print-notice" role="status" style="margin-top:18px;"></div>
            <button id="new-session" class="button button-primary" style="margin-top:16px" disabled>
                Bắt đầu lượt chụp mới
            </button>
        </div>`;

    try {
        const idbBlobs = await idb.getSessionBlobs(state.sessionCode);
        if (idbBlobs.final?.blob) {
            state.finalBlob = idbBlobs.final.blob;
            if (!state.finalPreviewUrl) {
                state.finalPreviewUrl = URL.createObjectURL(state.finalBlob);
            }
            const img = new Image();
            img.src = state.finalPreviewUrl;
            img.alt = 'Ảnh thành phẩm';
            img.style.maxWidth = '100%';
            content.querySelector('#finished-photo').append(img);
        } else if (state.photos.length >= captureCount()) {
            const canvas = await makeStrip();
            content.querySelector('#finished-photo').append(canvas);
            const finalBlob = await canvasToBlob(canvas, 'image/png', 1);
            await idb.saveShotBlob(state.sessionCode, 'final', finalBlob, 'image/png');
            state.finalBlob = finalBlob;
            state.finalPreviewUrl = URL.createObjectURL(finalBlob);
            await persistLocalSessionMeta(6);
        } else {
            state.missingLocalData = true;
            state.syncError = 'Không còn ảnh nguồn trên máy chụp để dựng lại ảnh ghép.';
        }
    } catch {
        state.syncError = 'Chưa ghép hoặc lưu tạm được ảnh thành phẩm.';
    }

    content.querySelector('#retry-sync-btn').onclick = () => syncSessionToCloud();
    content.querySelector('#handoff-sync-btn').onclick = async () => {
        if (handoffBusy || syncInProgress) return;
        handoffBusy = true;
        const btn = content.querySelector('#handoff-sync-btn');
        if (btn) btn.disabled = true;
        const issue = state.missingLocalData ? 'local_copy_lost' : 'awaiting_kiosk';
        try {
            const res = await fetch('api/kiosk/handoff-recovery.php', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({ session_code: state.sessionCode, issue }),
            });
            let data = null;
            try {
                data = await res.json();
            } catch {}
            if (!res.ok || !data || !data.ok) {
                toast(data?.message || 'Chưa giải phóng được máy chụp. Vui lòng thử lại hoặc báo nhân viên.');
                return;
            }
            if (!state.missingLocalData) {
                await persistLocalSessionMeta(6, true);
            }
            config.active_session = null;
            if (config.booth_info) {
                config.booth_info.has_active_session = false;
                config.booth_info.active_session_code = null;
            }
            toast('Đã chuyển lượt sang hàng đợi phục hồi và giải phóng máy chụp.');
            resetKioskSession();
        } catch {
            toast('Không kết nối được máy chủ để giải phóng máy.');
        } finally {
            handoffBusy = false;
            const currentBtn = content.querySelector('#handoff-sync-btn');
            if (currentBtn && state.step === 6) {
                currentBtn.disabled = syncInProgress;
            }
        }
    };
    content.querySelector('#new-session').onclick = resetKioskSession;

    updateSyncStatusDom();
    if (!state.missingLocalData) {
        await syncSessionToCloud();
    }
}

function resetKioskSession() {
    stopCamera();
    stopTimers();
    revokePreviewUrls();
    Object.assign(state, {
        step: 0,
        camera: defaultCameraId(),
        frame: defaultFrameId(),
        frameStage: 0,
        layout: 'standard',
        printShots: [],
        template: 'stars',
        copies: defaultCopies(),
        paid: false,
        photos: [],
        localBlobs: {},
        color: '#ffffff',
        caption: 'a little moment, a lot of joy.',
        socialConsent: false,
        busy: false,
        order: null,
        paymentState: 'idle',
        paymentNote: '',
        sessionCode: null,
        sync: null,
        syncError: '',
        missingLocalData: false,
        finalPreviewUrl: null,
        finalBlob: null,
    });
    if (!isAuthMode) {
        try {
            sessionStorage.removeItem('photorain.gallery');
        } catch {}
    }
    render();
}

async function resumeBackgroundRecoverySessions() {
    if (!isAuthMode || !navigator.onLine) return;
    try {
        const bgSessions = await idb.listBackgroundSessions();
        for (const meta of bgSessions) {
            const code = meta.session_code;
            const progRes = await fetch(`api/kiosk/session-progress.php?session_code=${encodeURIComponent(code)}`, {
                cache: 'no-store',
            });
            if (!progRes.ok) continue;
            const prog = await progRes.json();
            if (!prog.ok) continue;
            if (prog.expired_cleaned_at || (prog.expires_at && Date.parse(prog.expires_at) <= Date.now())) {
                await idb.deleteSession(code);
                continue;
            }
            const blobs = await idb.getSessionBlobs(code);
            let allUploaded = true;
            for (const file of prog.files || []) {
                if (file.state === 'stored') continue;
                const entry = blobs[file.slot];
                if (!entry?.blob) {
                    allUploaded = false;
                    continue;
                }
                const form = new FormData();
                form.append('session_code', code);
                form.append('slot', file.slot);
                form.append('file', entry.blob, `${file.slot}.jpg`);
                const upRes = await fetch('api/kiosk/upload-photo.php', { method: 'POST', body: form });
                if (upRes.ok) {
                    await idb.markBlobUploaded(code, file.slot);
                } else {
                    if (upRes.status === 410) {
                        await idb.deleteSession(code);
                    }
                    allUploaded = false;
                    if (upRes.status === 410) break;
                }
            }
            if (allUploaded) {
                const finRes = await fetch('api/kiosk/finalize-session.php', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify({
                        session_code: code,
                        frame_color: meta.color || '#ffffff',
                        caption: meta.caption || '',
                        social_consent: meta.social_consent === true,
                        recover_lost_qr: false,
                    }),
                });
                let finData = null;
                try {
                    finData = await finRes.json();
                } catch {}
                if (finRes.status === 410 || (finRes.ok && finData?.complete)) {
                    await idb.deleteSession(code);
                }
            }
        }
    } catch {
        // Silent background recovery; retry on next online or page load.
    }
}

async function boot() {
    if (isAuthMode && config.paired && config.active_session) {
        const active = config.active_session;
        const order = active.order || {};
        state.paid = true;
        state.paymentState = 'paid';
        state.sessionCode = active.session_code;
        state.order = {
            ...order,
            order_code: order.code,
        };
        state.camera = order.filter_code || defaultCameraId();
        state.frame = order.frame_code || defaultFrameId();
        state.copies = Number(order.print_copies || defaultCopies());
        state.sync = active;

        let localMeta = null;
        let localBlobs = {};
        try {
            localMeta = await idb.getSessionMeta(state.sessionCode);
            localBlobs = await idb.getSessionBlobs(state.sessionCode);
        } catch {}

        state.socialConsent = localMeta?.step === 6 && localMeta.social_consent === true;
        state.layout = localMeta?.layout || 'standard';
        state.printShots = localMeta?.printShots || [];
        state.template = localMeta?.template || 'classic';
        state.color = localMeta?.color || active.frame_color || '#ffffff';
        state.caption = localMeta?.caption || active.caption || 'a little moment, a lot of joy.';

        const neededShots = captureCount();
        for (let i = 1; i <= neededShots; i++) {
            const slot = `shot_${i}`;
            if (localBlobs[slot]?.blob) {
                state.localBlobs[slot] = localBlobs[slot].blob;
                state.photos.push(URL.createObjectURL(localBlobs[slot].blob));
            } else {
                break;
            }
        }

        if (active.session_status === 'syncing' || localMeta?.step === 6 || Boolean(localBlobs.final?.blob)) {
            state.step = 6;
        } else if (state.photos.length >= neededShots) {
            state.step = 5;
        } else {
            state.step = 4;
        }
        toast(`Đã khôi phục lượt chụp ${state.sessionCode}.`);
    } else if (isAuthMode && config.paired) {
        let recoveredForeground = false;
        try {
            const allLocal = await idb.listSessions();
            const pendingFg = allLocal.find((m) => !m.background_recovery && m.step === 6 && m.session_code);
            if (pendingFg) {
                const progRes = await fetch(
                    `api/kiosk/session-progress.php?session_code=${encodeURIComponent(pendingFg.session_code)}`,
                    { cache: 'no-store' }
                );
                if (progRes.status === 404) {
                    await idb.deleteSession(pendingFg.session_code);
                } else if (progRes.ok) {
                    const prog = await progRes.json();
                    const expired = prog.expired_cleaned_at || (prog.expires_at && Date.parse(prog.expires_at) <= Date.now());
                    if (!prog.ok || expired) {
                        await idb.deleteSession(pendingFg.session_code);
                    } else if (prog.progress_status === 'complete') {
                        const order = prog.order || {};
                        state.paid = true;
                        state.paymentState = 'paid';
                        state.sessionCode = prog.session_code;
                        state.order = { ...order, order_code: order.code || pendingFg.order_code || '' };
                        state.camera = order.filter_code || pendingFg.camera || defaultCameraId();
                        state.frame = order.frame_code || pendingFg.frame || defaultFrameId();
                        state.copies = Number(order.print_copies || pendingFg.copies || defaultCopies());
                        state.socialConsent = pendingFg.step === 6 && pendingFg.social_consent === true;
                        state.layout = pendingFg.layout || 'standard';
                        state.printShots = pendingFg.printShots || [];
                        state.template = pendingFg.template || 'classic';
                        state.color = pendingFg.color || prog.frame_color || '#ffffff';
                        state.caption = pendingFg.caption || prog.caption || '';
                        state.sync = prog;
                        state.step = 6;
                        try {
                            const blobs = await idb.getSessionBlobs(state.sessionCode);
                            for (let i = 1; i <= captureCount(); i++) {
                                const slot = `shot_${i}`;
                                if (blobs[slot]?.blob) {
                                    state.localBlobs[slot] = blobs[slot].blob;
                                    state.photos.push(URL.createObjectURL(blobs[slot].blob));
                                }
                            }
                        } catch {}
                        recoveredForeground = true;
                        toast(`Đang khôi phục mã QR cho lượt ${state.sessionCode}.`);
                    }
                }
            }
        } catch {}
        if (!recoveredForeground) {
            resumeBackgroundRecoverySessions();
        }
    }

    render();
}

back.onclick = () => {
    if (state.step === 1 && state.frameStage > 0) {
        state.frameStage--;
        render();
        return;
    }
    if (state.step > 0 && state.step < 4 && !state.busy) {
        if (state.step === 3 && state.paymentState !== 'paid') {
            stopTimers();
            state.order = null;
            state.paymentState = 'idle';
            state.step--;
            render();
        } else if (state.step < 3) {
            state.step--;
            render();
        }
    }
};
next.onclick = () => {
    if (state.step === 3 || state.step === 4 || state.busy) return;
    if (state.step === 1 && state.frameStage < 2) {
        state.frameStage++;
        render();
        return;
    }
    if (isAuthMode && state.step === 2) {
        createServerOrder();
        return;
    }
    state.step++;
    if (isAuthMode && state.step === 6) {
        persistLocalSessionMeta(6);
    }
    render();
};

window.addEventListener('online', () => {
    if (isAuthMode && state.step === 6 && state.sessionCode) {
        syncSessionToCloud();
    } else if (isAuthMode && config.paired && !state.sessionCode) {
        resumeBackgroundRecoverySessions();
    }
});

document.querySelector('#help-button').onclick = () =>
    document.querySelector('#help-dialog').showModal();
window.addEventListener('pagehide', () => {
    stopCamera();
    stopTimers();
});
initDialogs();
boot();
