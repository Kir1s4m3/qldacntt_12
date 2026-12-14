const slotColors = ['#ca5259', '#52b978', '#4083c1', '#d9a62f', '#9068b1'];

export const templates = [
    { id: 'stars', name: 'Ánh sao' },
    { id: 'classic', name: 'Tối giản' },
    { id: 'landscape', name: 'Khung ngang' },
];

export function layouts(frame) {
    if (frame === 'grid') {
        return [
            { id: 'mosaic', columns: 3, slots: 9 },
            { id: 'standard', columns: 2, slots: 4 },
        ];
    }
    return [
        { id: 'standard', columns: 1, slots: 2 },
        { id: 'triple', columns: 1, slots: 3 },
    ];
}

// The picker, print preview and exported PNG all use these same slot coordinates.
export function drawFrame(canvas, { frame, layout, template, count, color = '#ffffff',
    caption = '', images = [], printShots = [], mode = 'photos', filter = 'none' }) {
    const options = layouts(frame);
    const pattern = options.find(item => item.id === layout) || options.find(item => item.id === 'standard');
    const wide = template === 'landscape';
    const shortEdge = frame === 'grid' ? 960 : 480;
    canvas.width = wide ? 1440 : shortEdge;
    canvas.height = wide ? shortEdge : 1440;
    const { width, height } = canvas;
    const ctx = canvas.getContext('2d');
    ctx.fillStyle = mode === 'photos' ? color : '#fff';
    ctx.fillRect(0, 0, width, height);
    ctx.strokeStyle = '#493b42';
    ctx.lineWidth = 5;
    ctx.strokeRect(7, 7, width - 14, height - 14);
    if (mode === 'size') return;

    const columns = wide ? pattern.slots / pattern.columns : pattern.columns;
    const rows = pattern.slots / columns;
    if (mode === 'layout') {
        ctx.beginPath();
        for (let col = 1; col < columns; col++) {
            const x = width * col / columns;
            ctx.moveTo(x, 7);
            ctx.lineTo(x, height - 7);
        }
        for (let row = 1; row < rows; row++) {
            const y = height * row / rows;
            ctx.moveTo(7, y);
            ctx.lineTo(width - 7, y);
        }
        ctx.stroke();
        return;
    }

    const margin = 24;
    const gap = 10;
    const cellW = (width - 2 * margin - (columns - 1) * gap) / columns;
    const cellH = (height - 118 - margin - (rows - 1) * gap) / rows;
    ctx.textAlign = 'center';
    for (let i = 0; i < pattern.slots; i++) {
        const x = margin + (i % columns) * (cellW + gap);
        const y = margin + Math.floor(i / columns) * (cellH + gap);
        const shot = printShots[i] ?? i % count;
        const img = images[shot];
        if (img) {
            const scale = Math.max(cellW / img.naturalWidth, cellH / img.naturalHeight);
            const sw = cellW / scale;
            const sh = cellH / scale;
            ctx.filter = filter;
            ctx.drawImage(img, (img.naturalWidth - sw) / 2, (img.naturalHeight - sh) / 2,
                sw, sh, x, y, cellW, cellH);
            ctx.filter = 'none';
        } else {
            ctx.fillStyle = slotColors[shot % slotColors.length];
            ctx.fillRect(x, y, cellW, cellH);
            ctx.fillStyle = '#fff';
            ctx.font = 'bold ' + Math.round(Math.min(cellW, cellH) * 0.32) + 'px sans-serif';
            ctx.fillText(String(shot + 1), x + cellW / 2, y + cellH * 0.60);
        }
        if (template === 'stars') {
            ctx.font = Math.round(Math.min(cellW, cellH) * 0.14) + 'px sans-serif';
            ctx.fillStyle = '#ffe5a8';
            ctx.fillText('★', x + cellW * 0.10, y + cellH * 0.18);
            ctx.fillStyle = '#f6c4dd';
            ctx.fillText('✦', x + cellW * 0.89, y + cellH * 0.92);
        }
    }
    ctx.fillStyle = '#3e2830';
    ctx.font = 'bold 30px sans-serif';
    ctx.fillText('PHOTO RAIN', width / 2, height - 63);
    ctx.font = '22px sans-serif';
    ctx.fillText(caption, width / 2, height - 28, width - 48);
}
