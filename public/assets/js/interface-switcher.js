// Disclosure navigation: hỗ trợ chuột, bàn phím và đóng khi bấm ra ngoài.
(() => {
    const switcher = document.querySelector('#interface-switcher');
    if (!switcher) return;
    const toggle = switcher.querySelector('#interface-toggle');
    const panel = switcher.querySelector('#interface-panel');

    function setOpen(open) {
        panel.hidden = !open;
        toggle.setAttribute('aria-expanded', String(open));
    }

    toggle.addEventListener('click', () => setOpen(panel.hidden));
    toggle.addEventListener('keydown', event => {
        if (event.key === 'ArrowUp' || event.key === 'ArrowDown') {
            event.preventDefault();
            setOpen(true);
            panel.querySelector('a').focus();
        }
    });
    document.addEventListener('click', event => {
        if (!switcher.contains(event.target)) setOpen(false);
    });
    document.addEventListener('keydown', event => {
        if (event.key === 'Escape' && !panel.hidden) {
            setOpen(false);
            toggle.focus();
        }
    });
    switcher.addEventListener('focusout', event => {
        if (!switcher.contains(event.relatedTarget)) setOpen(false);
    });
})();
