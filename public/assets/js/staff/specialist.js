import { store, profile, now, guard, working, scope, panel } from './context.js';
import { newId } from '../admin/store.js';
import { root, e, heading, table, action, onAction, openForm, statusBadge } from '../admin/ui.js';
import { renderRequests } from '../admin/requests.js';
export function renderTechnical(render) {
    const rows = store.data.equipment.filter((x) => x.branch === scope());
    root.innerHTML =
        heading(
            'Máy chụp và bảo trì',
            'Kiểm tra máy, ghi nhận giấy/mực và cập nhật kết quả bảo trì tại cơ sở được phân công.'
        ) +
        panel(
            'Tình trạng thiết bị',
            table(
                ['Máy chụp', 'Trạng thái', 'Giấy còn', 'Mực còn', 'Thao tác'],
                rows.map((x) => [
                    e(x.name),
                    statusBadge(x.status),
                    x.paper + ' tờ',
                    x.ink + '%',
                    action('Cập nhật kiểm tra', 'inspect', `data-id="${e(x.id)}"`),
                ])
            )
        ) +
        panel(
            'Nhật ký kiểm tra',
            table(
                ['Thời điểm', 'Máy', 'Người ghi nhận', 'Nội dung'],
                store.data.maintenanceLog
                    .filter((x) => x.branch === scope())
                    .map((x) => [e(x.time.replace('T', ' ')), e(x.booth), e(x.name), e(x.note)])
            )
        );
    onAction('inspect', (id) => {
        const row = rows.find((x) => x.id === id);
        openForm(
            'Kiểm tra ' + row.name,
            [
                {
                    name: 'status',
                    label: 'Trạng thái máy',
                    type: 'select',
                    value: row.status,
                    options: ['Sẵn sàng', 'Đang chụp', 'Bảo trì'],
                },
                { name: 'paper', label: 'Giấy còn thực tế (tờ)', type: 'number', value: row.paper },
                { name: 'ink', label: 'Mực còn (%)', type: 'number', max: 100, value: row.ink },
                { name: 'note', label: 'Kết quả kiểm tra / xử lý' },
            ],
            (values) => {
                const shift = working('Kỹ thuật viên');
                if (row.branch !== shift.branch)
                    throw new Error('Máy không thuộc cơ sở được phân công.');
                if (row.status === 'Đang chụp' && values.status === 'Sẵn sàng')
                    throw new Error(
                        'Không kết thúc lượt chụp đang diễn ra bằng thao tác kiểm tra.'
                    );
                if (values.status === 'Sẵn sàng' && (!values.paper || !values.ink))
                    throw new Error('Máy cần đủ giấy và mực trước khi sẵn sàng.');
                Object.assign(row, { status: values.status, paper: values.paper, ink: values.ink });
                store.data.maintenanceLog.unshift({
                    id: newId('KT'),
                    branch: row.branch,
                    booth: row.name,
                    name: profile().name,
                    time: now(),
                    note: values.note,
                });
                render();
            }
        );
    });
    renderRequests({
        branch: scope(),
        owner: 'Kỹ thuật viên',
        validate: () => working('Kỹ thuật viên'),
        render,
    });
}
export function renderMaterials() {
    guard('Media');
    const ids = store.data.mediaAccess
        .filter((x) => x.accountId === profile().id)
        .map((x) => x.mediaId);
    const rows = store.data.media.filter((x) => ids.includes(x.id));
    root.innerHTML =
        heading(
            'Kho tư liệu được cấp quyền',
            'Xem và tải tư liệu được giao phục vụ công việc Media.'
        ) +
        `<div class="staff-materials">${rows.length ? rows.map((x) => `<article class="panel staff-material"><img src="assets/images/sample-friends.jpg" alt="Ảnh mẫu minh họa tư liệu"><div><span class="eyebrow">${e(x.type)}</span><h2>${e(x.name)}</h2><p>${e(x.date)} · ${e(x.id)}</p>${action('Xem tư liệu', 'material', `data-id="${e(x.id)}"`)}</div></article>`).join('') : '<div class="empty-state">Bạn chưa được cấp tư liệu.</div>'}</div><p class="staff-note">Bản mẫu sử dụng ảnh minh họa. Khi kết nối kho ảnh thật, quyền xem và tải cần được kiểm tra tại máy chủ.</p>`;
    onAction('material', (id) => {
        guard('Media');
        if (!ids.includes(id)) return;
        document.querySelector('#staff-media-title').textContent = rows.find(
            (x) => x.id === id
        ).name;
        document.querySelector('#staff-media-dialog').showModal();
    });
}
