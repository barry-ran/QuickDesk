// Browser entry handles are read only. Store a regular ZIP (no expansion on
// the remote computer). Each path component must come from a single entry.
const table = Array.from({length: 256}, (_, n) => {
    for (let i = 0; i < 8; i++) n = n & 1 ? 0xedb88320 ^ (n >>> 1) : n >>> 1;
    return n;
});
const bytes = new TextEncoder();
const u16 = n => [n & 255, n >>> 8 & 255];
const u32 = n => [...u16(n), ...u16(n >>> 16)];

export async function archiveFolder(root, signal) {
    const local = [], central = [], seen = new Set();
    let offset = 0;
    async function visit(entry, parent, depth) {
        signal?.throwIfAborted();
        if (depth > 48 || seen.size >= 4096 || !entry?.name || /[\\/:\x00-\x1f]/.test(entry.name) ||
            /[. ]$/.test(entry.name) || entry.isSymbolicLink || !!entry.isFile === !!entry.isDirectory)
            throw new Error('Unsafe or unsupported folder entry');
        const path = parent + entry.name;
        if (seen.has(path.toLowerCase())) throw new Error('Duplicate folder entry');
        seen.add(path.toLowerCase());
        const name = bytes.encode(path + (entry.isDirectory ? '/' : ''));
        if (name.length > 4096) throw new Error('Path too long');
        const file = entry.isFile ? await new Promise((resolve, reject) => entry.file(resolve, reject)) : null;
        const size = file?.size || 0;
        if (size + offset > 0xf0000000) throw new Error('Folder exceeds ZIP32 limit');
        let crc = -1;
        if (file) {
            for (let start = 0; start < size; start += 262144) {
                signal?.throwIfAborted();
                const chunk = new Uint8Array(await file.slice(start, start + 262144).arrayBuffer());
                for (const b of chunk) crc = table[(crc ^ b) & 255] ^ (crc >>> 8);
            }
        }
        const common = [...u16(20), ...u16(0x800), 0, 0, 0, 0, ...u16(33), ...u32(~crc),
            ...u32(size), ...u32(size), ...u16(name.length), 0, 0];
        local.push(Uint8Array.of(...u32(0x04034b50), ...common), name);
        if (file) local.push(file);
        central.push(Uint8Array.of(...u32(0x02014b50), ...u16(20), ...common, 0, 0, 0, 0, 0, 0,
            ...u32(entry.isDirectory ? 16 : 0), ...u32(offset)), name);
        offset += 30 + name.length + size;
        if (entry.isDirectory) {
            const reader = entry.createReader();
            for (;;) {
                const batch = await new Promise((resolve, reject) => reader.readEntries(resolve, reject));
                if (!batch.length) break;
                for (const child of batch) await visit(child, path + '/', depth + 1);
            }
        }
    }
    await visit(root, '', 0);
    const directory = new Blob(central);
    const end = Uint8Array.of(...u32(0x06054b50), 0, 0, 0, 0, ...u16(seen.size), ...u16(seen.size),
        ...u32(directory.size), ...u32(offset), 0, 0);
    return new File([...local, directory, end], root.name + '.zip', { type: 'application/zip' });
}
