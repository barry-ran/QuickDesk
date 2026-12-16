const chunk = 49152, limit = 4 * 1024 * 1024;
const png = data => data?.length <= limit && [137,80,78,71,13,10,26,10].every((b,i) => data[i] === b);
export function pngParts(data) {
    if (!png(data)) return [];
    const total = Math.ceil(data.length / chunk);
    return Array.from({length: total}, (_, i) => ({
        mimeType: total === 1 ? 'image/png' : 'image/png;qd-part=' + (i+1) + '/' + total,
        data: data.subarray(i * chunk, (i + 1) * chunk),
    }));
}
export class PngAssembly {
    push({mimeType, data}) {
        const match = /^image\/png;qd-part=(\d+)\/(\d+)$/.exec(mimeType);
        if (!match) {
            this.parts = null;
            return mimeType === 'image/png' && png(data) ? data : null;
        }
        const index = +match[1], total = +match[2];
        if (index === 1) { this.parts = []; this.total = total; this.start = Date.now(); }
        if (!data?.length || data.length > chunk || (index < total && data.length !== chunk) ||
            total < 2 || total > Math.ceil(limit/chunk) || Date.now() - this.start > 30000 ||
            total !== this.total || index !== this.parts?.length + 1 || index > total) {
            this.parts = null;
            return null;
        }
        this.parts.push(data);
        if (index !== total) return null;
        const value = new Uint8Array((total - 1) * chunk + data.length);
        this.parts.forEach((bytes,i) => value.set(bytes, i * chunk));
        this.parts = null;
        return png(value) ? value : null;
    }
}
