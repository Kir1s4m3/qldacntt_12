const slotColors = ['#ca5259', '#52b978', '#4083c1', '#d9a62f', '#9068b1'];

export const templates = [
    { id: 'stars', name: 'Ánh sao' },
    { id: 'classic', name: 'Tối giản' },
    { id: 'landscape', name: 'Khung ngang' },
];

export function layouts(frame, count) {
    if (frame === 'grid') {
        return [
            { id: 'mosaic', columns: 3, slots: Math.max(9, count) },
            { id: 'standard', columns: 2, slots: count },
        ];
    }
    return [
        { id: 'standard', columns: 1, slots: count },
        { id: 'double', columns: 2, slots: count * 2 },
    ];
}

// The picker, print preview and exported PNG all use these same slot coordinates.
export function drawFrame(canvas, { frame, layout, template, count, color = '#ffffff',
    caption = '', images = [], mode = 'photos', filter = 'none' }) {
    const options = layouts(frame, count);
    const pattern = options.find(item => item.id === layout) || options.find(item => item.id === 'standard');
    const wide = template === 'landscape';
    const shortEdge = frame === 'grid' ? 960 : 480;
    canvas.width = wide ? 1440 : shortEdge;
    canvas.height = wide ? shortEdge : 1440;
    const { width, height } = canvas;
    const ctx = canvas.getContext('2d');
    ctx.fillStyle = color;
    ctx.fillRect(0, 0, width, height);
    ctx.strokeStyle = '#493b42';
    ctx.lineWidth = 5;
    ctx.strokeRect(7, 7, width - 14, height - 14);
    if (mode === 'size') return;

    const margin = 24;
    const gap = 10;
    const hasCover = wide && pattern.slots > 1;
    const coverWidth = hasCover ? Math.round(width * 0.39) : 0;
    const gridLeft = hasCover ? margin + coverWidth + gap : margin;
    const columns = hasCover ? Math.ceil(Math.sqrt(pattern.slots - 1)) : pattern.columns;
    const rows = Math.ceil((pattern.slots - Number(hasCover)) / columns);
    const gridHeight = height - 118 - margin;
    const gridCellW = (width - margin - gridLeft - (columns - 1) * gap) / columns;
    const gridCellH = (gridHeight - (rows - 1) * gap) / rows;
    ctx.textAlign = 'center';
    for (let i = 0; i < pattern.slots; i++) {
        const cover = hasCover && i === 0;
        const index = hasCover ? i - 1 : i;
        const cellW = cover ? coverWidth : gridCellW;
        const cellH = cover ? gridHeight : gridCellH;
        const x = cover ? margin : gridLeft + (index % columns) * (cellW + gap);
        const y = cover ? margin : margin + Math.floor(index / columns) * (cellH + gap);
        const shot = pattern.id === 'double' && !wide ? Math.floor(i / 2) : i % count;
        const img = images[shot];
        if (mode === 'layout') {
            ctx.lineWidth = 3;
            ctx.strokeRect(x, y, cellW, cellH);
        } else if (img) {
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
        if (template === 'stars' && mode !== 'layout') {
            ctx.font = Math.round(Math.min(cellW, cellH) * 0.14) + 'px sans-serif';
            ctx.fillStyle = '#ffe5a8';
            ctx.fillText('★', x + cellW * 0.10, y + cellH * 0.18);
            ctx.fillStyle = '#f6c4dd';
            ctx.fillText('✦', x + cellW * 0.89, y + cellH * 0.92);
        }
    }
    if (mode === 'layout') return;
    ctx.fillStyle = '#3e2830';
    ctx.font = 'bold 30px sans-serif';
    ctx.fillText('PHOTO RAIN', width / 2, height - 63);
    ctx.font = '22px sans-serif';
    ctx.fillText(caption, width / 2, height - 28, width - 48);
}
