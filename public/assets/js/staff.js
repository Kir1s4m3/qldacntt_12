import { initDialogs } from './shared.js';
import { store, roles, profile, guard, scope, branchName } from './staff/context.js';
import { root, e } from './admin/ui.js';
import { renderWorkday } from './staff/workday.js';
import { renderService, renderClosing } from './staff/service.js';
import { renderTechnical, renderMaterials } from './staff/specialist.js';
const selector = document.querySelector('#staff-profile');
selector.innerHTML = store.data.accounts
    .filter((x) => roles.includes(x.role))
    .map(
        (x) =>
            `<option value="${e(x.id)}">${e(x.name)} · ${e(x.role)}${x.status === 'Đã khóa' ? ' (đã khóa)' : ''}</option>`
    )
    .join('');
selector.value = sessionStorage.getItem('photorain.staff.profile') || 'TK02';
if (!selector.value) selector.selectedIndex = 0;
let page = 'workday';
const registry = {
    workday: ['Ca làm & lương của tôi', renderWorkday],
    service: ['Phục vụ trong ca', renderService],
    closing: ['Đối chiếu & chốt ca', renderClosing],
    technical: ['Máy chụp & bảo trì', renderTechnical],
    materials: ['Kho tư liệu', renderMaterials],
};
function render() {
    const person = profile();
    document.querySelector('#staff-person').innerHTML =
        `<strong>${e(person.name)}</strong><small>${e(person.role)}</small>`;
    document.querySelector('#staff-branch').textContent = branchName(scope());
    const keys = [
        'workday',
        ...(person.role === 'Nhân viên trực ca'
            ? ['service', 'closing']
            : person.role === 'Kỹ thuật viên'
              ? ['technical']
              : ['materials']),
    ];
    if (!keys.includes(page)) page = 'workday';
    document.querySelector('#staff-navigation').innerHTML = keys
        .map(
            (key) =>
                `<a class="nav-item ${page === key ? 'active' : ''}" href="#${key}" data-page="${key}" ${page === key ? 'aria-current="page"' : ''}>${registry[key][0]}</a>`
        )
        .join('');
    document.querySelectorAll('[data-page]').forEach(
        (link) =>
            (link.onclick = (event) => {
                event.preventDefault();
                page = link.dataset.page;
                closeMenu();
                render();
            })
    );
    try {
        guard();
        registry[page][1](render, (nextPage) => {
            page = nextPage;
            closeMenu();
            render();
            root.querySelector('h1')?.scrollIntoView({ block: 'start' });
        });
    } catch (error) {
        root.innerHTML = `<section class="panel"><div class="empty-state"><h1>Không thể mở không gian làm việc</h1><p>${e(error.message)}</p></div></section>`;
    }
}
selector.onchange = () => {
    sessionStorage.setItem('photorain.staff.profile', selector.value);
    page = 'workday';
    render();
};
document.querySelector('#staff-clock').onchange = render;
const toggle = document.querySelector('#menu-toggle'),
    sidebar = document.querySelector('#sidebar');
function closeMenu() {
    sidebar.classList.remove('open');
    toggle.setAttribute('aria-expanded', 'false');
}
toggle.onclick = () =>
    toggle.setAttribute('aria-expanded', String(sidebar.classList.toggle('open')));
document.addEventListener('keydown', (event) => {
    if (event.key === 'Escape') closeMenu();
});
initDialogs();
render();
