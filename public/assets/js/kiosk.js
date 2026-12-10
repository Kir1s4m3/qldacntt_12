import { money, escapeHtml as e, toast, initDialogs, drawQr, download } from './shared.js';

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

const defaultCameraId = () => config.cameras[0]?.id ?? '';
const defaultFrameId = () => config.frames[0]?.id ?? '';
const defaultCopies = () => Number(config.frames[0]?.included_copies ?? 2);

const state = {
    step: 0,
    camera: defaultCameraId(),
    frame: defaultFrameId(),
    copies: defaultCopies(),
    paid: false,
    photos: [],
    color: '#ffffff',
    caption: 'a little moment, a lot of joy.',
    busy: false,
    order: null,
    paymentState: 'idle', // idle | pending | failed | expired | paid
    paymentNote: '',
    sessionCode: null,
};

const currentCamera = () => config.cameras.find((item) => item.id === state.camera) || config.cameras[0];
const currentFrame = () => config.frames.find((item) => item.id === state.frame) || config.frames[0];
const includedCopies = () => Number(currentFrame()?.included_copies ?? 2);
const maxCopies = () => Number(currentFrame()?.max_copies ?? 8);
const extraCopyPrice = () => Number(currentFrame()?.extra_copy_price ?? config.extra_copy_price ?? 20000);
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

function preview() {
    return /* HTML */ `<div
        class="frame-preview ${state.frame === 'grid' ? 'grid' : ''}"
        style="background:${state.color}"
    >
        ${Array.from({ length: 4 }, (_, i) => /* HTML */ `<img src="${state.photos[i] || sample}" style="filter:${state.photos.length ? 'none' : currentCamera().filter}" alt="Ảnh vị trí ${i + 1}" />`).join('')}<span
            class="frame-brand"
            >PHOTO RAIN</span
        >
    </div>`;
}

function render() {
    if (isAuthMode && !config.paired) {
        renderPairingScreen();
        return;
    }
    if (isAuthMode && (!config.ready || !config.cameras.length || !config.frames.length)) {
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
    back.disabled = state.step === 0 || state.step >= 4 || state.busy || (state.step === 3 && state.paymentState === 'paid');
    next.disabled = state.step === 3 || state.step === 4 || state.busy;
    next.hidden = state.step === 6;
    back.hidden = state.step === 6;
    next.textContent = state.step === 5 ? 'Hoàn tất & in ảnh' : 'Tiếp theo';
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
            <p class="selection-tip">Ảnh minh họa · chọn camera, rồi nhấn Tiếp theo</p>`;
    content.querySelectorAll('[data-camera]').forEach(
        (button) =>
            (button.onclick = () => {
                state.camera = button.dataset.camera;
                render();
            })
    );
}

function frameScreen() {
    content.innerHTML =
        heading(
            '02',
            'Một chiếc khung cho kỷ niệm.',
            `Chọn bố cục yêu thích. Mỗi lượt bao gồm ${includedCopies()} bản in.`
        ) +
        /* HTML */ `<div class="frame-options">
            ${config.frames
                .map(
                    (frame) =>
                        /* HTML */ `<button
                            class="choice-card frame-choice ${frame.id === state.frame ? 'selected' : ''}"
                            data-frame="${e(frame.id)}"
                            aria-pressed="${frame.id === state.frame}"
                        >
                            <div class="frame-preview ${frame.id === 'grid' ? 'grid' : ''}">
                                ${Array.from({ length: 4 }, () => /* HTML */ `<img src="${sample}" style="filter:${e(currentCamera().filter)}" alt="Vị trí ảnh minh họa" />`).join('')}<span
                                    class="frame-brand"
                                    >PHOTO RAIN</span
                                >
                            </div>
                            <strong>${e(frame.name)}</strong>
                            <p>${e(frame.description)}</p>
                            <span class="badge">${money(frame.price)} / lượt</span>
                        </button>`
                )
                .join('')}
        </div>`;
    content.querySelectorAll('[data-frame]').forEach(
        (button) =>
            (button.onclick = () => {
                state.frame = button.dataset.frame;
                state.copies = Math.max(includedCopies(), Math.min(maxCopies(), state.copies));
                render();
            })
    );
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
        state.order = data;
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
        if (data.already_paid && data.session?.code) {
            stopTimers();
            state.paid = true;
            state.sessionCode = data.session.code;
            state.paymentState = 'paid';
            state.paymentNote = 'Thanh toán thành công';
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

async function checkOrderStatusOnce() {
    if (!state.order || state.step !== 3 || state.paymentState === 'paid') return;
    try {
        const url = `api/kiosk/order-status.php?order_code=${encodeURIComponent(state.order.order_code)}`;
        const response = await fetch(url, { cache: 'no-store' });
        if (!response.ok) return;
        const data = await response.json();
        if (!data.ok) return;

        if (data.order_status === 'paid' && data.session?.code) {
            stopTimers();
            state.paid = true;
            state.sessionCode = data.session.code;
            state.paymentState = 'paid';
            state.paymentNote = 'Thanh toán thành công';
            render();
            toast('Thanh toán thành công! Chuẩn bị bắt đầu lượt chụp.');
            return;
        }

        const attemptStatus = data.attempt?.status || 'pending';
        if (attemptStatus === 'failed') {
            stopTimers();
            state.paymentState = 'failed';
            state.paymentNote = 'Giao dịch chưa thành công hoặc đã hủy. Nhấn Thanh toán lại để tạo mã QR mới.';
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
        const remainSec = Math.max(0, Math.floor((Date.parse(state.order.expires_at) - Date.now()) / 1000));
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
            state.paymentNote = 'Hết thời gian chờ tự động. Nhấn Kiểm tra lại hoặc liên hệ nhân viên.';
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
                    <div class="price-row"><span>Vị trí</span><strong>${e(config.booth)}</strong></div>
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
                <h2>${e(order.package_name || currentFrame().name)} · ${order.print_copies} bản in</h2>
                <div class="price-row">
                    <span>Camera</span><strong>${e(order.filter_name || currentCamera().name)}</strong>
                </div>
                <div class="price-row">
                    <span>Vị trí</span><strong>${e(order.booth_name || config.booth)}</strong>
                </div>
                <div class="price-row">
                    <span>Mã giao dịch</span><strong>${e(order.merchant_reference)}</strong>
                </div>
                <div class="price-row total">
                    <span>${isPaidSuccess ? 'Số tiền đã thanh toán' : 'Tổng thanh toán'}</span><strong>${money(order.amount_vnd)}</strong>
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
    content.innerHTML =
        heading(
            '05',
            'Cứ cười theo cách của bạn.',
            'Chúng mình sẽ chụp 4 tấm. Mỗi tấm có 3 giây để bạn tạo dáng.'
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
                <button id="start-capture" class="button button-primary">Bắt đầu chụp 4 tấm</button
                ><button id="enable-camera" class="button button-outline">
                    Dùng webcam của tôi
                </button>
            </div>
            <p class="shot-count" id="shot-count">
                ${isAuthMode
                    ? `Mã lượt chụp: ${e(state.sessionCode || '')} · Đồng bộ Storage sẽ triển khai ở Phase 4.`
                    : 'Ảnh chỉ được giữ trong phiên trình duyệt này.'}
            </p>`;
    content.querySelector('#enable-camera').onclick = enableCamera;
    content.querySelector('#start-capture').onclick = takePhotos;
}

async function enableCamera() {
    const button = content.querySelector('#enable-camera');
    button.disabled = true;
    const captureButton = content.querySelector('#start-capture');
    captureButton.disabled = true;
    try {
        if (!navigator.mediaDevices?.getUserMedia) throw new Error('unsupported');
        stream = await navigator.mediaDevices.getUserMedia({
            video: { facingMode: 'user' },
            audio: false,
        });
        const video = content.querySelector('#camera-preview');
        video.srcObject = stream;
        video.hidden = false;
        await video.play();
        content.querySelector('#sample-preview').hidden = true;
        content.querySelector('#capture-tag').textContent = 'Webcam của bạn';
    } catch {
        stopCamera();
        button.disabled = false;
        toast('Chưa mở được webcam. Cho phép camera trong trình duyệt hoặc tiếp tục bằng ảnh mẫu.');
    } finally {
        captureButton.disabled = false;
    }
}

const wait = (milliseconds) => new Promise((resolve) => setTimeout(resolve, milliseconds));
function stopCamera() {
    stream?.getTracks().forEach((track) => track.stop());
    stream = null;
}

async function takePhotos() {
    if (state.busy || !state.paid) return;
    state.busy = true;
    state.photos = [];
    content.querySelectorAll('button').forEach((button) => (button.disabled = true));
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
        if (source instanceof HTMLImageElement) await source.decode();
        const counter = content.querySelector('#countdown');
        for (let index = 0; index < 4; index++) {
            content.querySelector('#shot-count').textContent = `Chuẩn bị chụp tấm ${index + 1} / 4`;
            counter.hidden = false;
            for (let seconds = 3; seconds > 0; seconds--) {
                counter.textContent = seconds;
                await wait(1000);
            }
            const canvas = document.createElement('canvas');
            canvas.width = 800;
            canvas.height = 600;
            const context = canvas.getContext('2d');
            context.filter = currentCamera().filter;
            const width = source.videoWidth || source.naturalWidth;
            const height = source.videoHeight || source.naturalHeight;
            const cropHeight = Math.min(height, width * 0.75),
                cropWidth = cropHeight / 0.75;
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
            state.photos.push(canvas.toDataURL('image/jpeg', 0.85));
            counter.textContent = '✓';
            await wait(250);
        }
        stopCamera();
        state.step = 5;
        state.busy = false;
        render();
    } catch {
        state.busy = false;
        stopCamera();
        render();
        toast('Không tải được ảnh. Vui lòng thử chụp lại.');
    }
}

function decorateScreen() {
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
                <p class="muted">Tối đa 48 ký tự. Cả 4 ảnh sẽ được ghép vào khung đã chọn.</p>
            </div>
        </div>`;
    content.querySelectorAll('[data-color]').forEach(
        (button) =>
            (button.onclick = () => {
                state.color = button.dataset.color;
                render();
            })
    );
    content.querySelector('#caption').oninput = (event) => (state.caption = event.target.value);
}

async function makeStrip() {
    const canvas = document.createElement('canvas'),
        grid = state.frame === 'grid';
    canvas.width = grid ? 920 : 480;
    canvas.height = grid ? 830 : 1500;
    const ctx = canvas.getContext('2d');
    ctx.fillStyle = state.color;
    ctx.fillRect(0, 0, canvas.width, canvas.height);
    for (let index = 0; index < 4; index++) {
        const img = new Image();
        img.src = state.photos[index];
        await img.decode();
        const width = grid ? 420 : 432,
            height = grid ? 315 : 324;
        ctx.drawImage(
            img,
            grid ? 28 + (index % 2) * 444 : 24,
            grid ? 28 + Math.floor(index / 2) * 339 : 24 + index * 348,
            width,
            height
        );
    }
    ctx.fillStyle = '#3e2830';
    ctx.textAlign = 'center';
    ctx.font = 'bold 25px Arial';
    ctx.fillText('PHOTO RAIN', canvas.width / 2, canvas.height - 55);
    ctx.font = '16px Arial';
    ctx.fillText(state.caption, canvas.width / 2, canvas.height - 25, canvas.width - 35);
    return canvas;
}

async function finishScreen() {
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
                    <p class="demo-label">
                        ${isAuthMode
                            ? 'Lượt chụp đã hoàn tất. Tải lên Storage và QR nhận ảnh đa thiết bị sẽ mở ở Phase 4.'
                            : 'Bản local: mở trang nhận ảnh trên cùng trình duyệt.'}
                    </p>
                    <div class="payment-actions">
                        <button id="download-strip" class="button button-primary" disabled>
                            Tải ảnh PNG</button
                        ><a class="button button-outline" href="gallery.php">Mở trang nhận ảnh</a>
                    </div>
                </div>
            </div>
            <div class="notice">
                ${isAuthMode
                    ? `Đã ghi nhận hoàn tất lượt ${e(state.sessionCode || '')} (${state.copies} bản in). Lưu ảnh lên Supabase Storage thuộc Phase 4.`
                    : `Đã mô phỏng yêu cầu in ${state.copies} bản. Chưa kết nối máy in hoặc lưu ảnh lên máy chủ.`}
            </div>
            <button id="new-session" class="button button-quiet" style="margin-top:15px">
                Bắt đầu lượt chụp mới
            </button>
        </div>`;

    if (isAuthMode && state.sessionCode) {
        fetch('api/kiosk/session-state.php', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ session_code: state.sessionCode, action: 'complete' }),
        }).catch(() => {});
    }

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
        } catch {
            toast('Bộ nhớ trình duyệt đã đầy. Bạn vẫn có thể tải ảnh trực tiếp tại đây.');
        }
        drawQr(content.querySelector('#download-qr'), new URL('gallery.php', location.href).href);
        const button = content.querySelector('#download-strip');
        button.disabled = false;
        button.onclick = () => download(result.strip, 'photo-rain.png');
    } catch {
        toast('Chưa ghép được ảnh. Vui lòng thử lại.');
    }
    content.querySelector('#new-session').onclick = () => {
        Object.assign(state, {
            step: 0,
            camera: defaultCameraId(),
            frame: defaultFrameId(),
            copies: defaultCopies(),
            paid: false,
            photos: [],
            color: '#ffffff',
            caption: 'a little moment, a lot of joy.',
            busy: false,
            order: null,
            paymentState: 'idle',
            paymentNote: '',
            sessionCode: null,
        });
        try {
            sessionStorage.removeItem('photorain.gallery');
        } catch {}
        render();
    };
}

back.onclick = () => {
    if (state.step > 0 && state.step < 4 && !state.busy) {
        if (state.step === 3) {
            stopTimers();
            state.order = null;
            state.paymentState = 'idle';
        }
        state.step--;
        render();
    }
};
next.onclick = () => {
    if (state.step === 3 || state.step === 4 || state.busy) return;
    if (isAuthMode && state.step === 2) {
        createServerOrder();
        return;
    }
    state.step++;
    render();
};
document.querySelector('#help-button').onclick = () =>
    document.querySelector('#help-dialog').showModal();
window.addEventListener('pagehide', () => {
    stopCamera();
    stopTimers();
});
initDialogs();
render();
