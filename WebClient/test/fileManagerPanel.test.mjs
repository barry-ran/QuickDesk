import assert from 'node:assert/strict';
import test from 'node:test';
import { JSDOM } from 'jsdom';
import { FileManagerPanel } from '../js/files/file-manager-panel.js';

test('file selection is scoped to the listing and downloads into an explicitly selected folder', async () => {
    const dom = new JSDOM('<main></main>', { url: 'https://localhost' });
    globalThis.window = dom.window;
    globalThis.document = dom.window.document;
    globalThis.localStorage = dom.window.localStorage;
    localStorage.setItem("quickdesk_lang", "en-US");
    const files = new Map([['exists.txt', [99]]]);
    let pickerCalls = 0;
    let cancelPicker = true;
    let targetAccesses = 0;
    const downloads = [];
    window.showDirectoryPicker = async options => {
        pickerCalls++;
        assert.deepEqual(options, { mode: 'readwrite' });
        if (cancelPicker) throw new DOMException('Cancelled', 'AbortError');
        return {
            name: 'test-local',
            async getFileHandle(name, { create = false } = {}) {
                targetAccesses++;
                if (!create && !files.has(name)) throw new DOMException('Missing', 'NotFoundError');
                return {
                    async createWritable() {
                        const chunks = [];
                        return {
                            async write(chunk) { chunks.push(...chunk); },
                            async close() { files.set(name, chunks); },
                        };
                    },
                };
            },
        };
    };
    class TestManager extends EventTarget {
        currentPath = '/test';
        entries = [
            { name: 'folder', isDirectory: true },
            { name: 'new.txt', isDirectory: false },
            { name: 'exists.txt', isDirectory: false },
        ];
        async initialize() {}
        async downloadTo(entry, writable, directory) {
            downloads.push(entry.name);
            assert.equal(directory, '/test');
            assert.equal(entry.name, 'new.txt');
            await writable.write([1, 2]);
            await writable.close();
        }
    }
    try {
        const manager = new TestManager();
        const panel = new FileManagerPanel(document.querySelector('main'), manager);
        await panel.open();
        const checks = [...document.querySelectorAll('input[type=checkbox]')];
        assert.equal(checks.length, 2);
        for (const check of checks) check.click();
        assert.equal(pickerCalls, 0);
        panel._batchDownload.click();
        // Opening the picker cannot wait for a remote response or even a microtask.
        assert.equal(pickerCalls, 1);
        for (let i = 0; panel._transferBusy && i < 20; i++) {
            await new Promise(resolve => setTimeout(resolve, 5));
        }
        assert.equal(panel._transferBusy, false);
        assert.equal(panel._batchDownload.disabled, false);
        assert.equal(panel._status.classList.contains('error'), false);
        assert.equal(panel._selected.size, 2);
        assert.equal(targetAccesses, 0);
        assert.deepEqual(downloads, []);
        assert.deepEqual([...files], [['exists.txt', [99]]]);
        cancelPicker = false;
        panel._batchDownload.click();
        assert.equal(pickerCalls, 2);
        for (let i = 0; panel._transferBusy && i < 20; i++) {
            await new Promise(resolve => setTimeout(resolve, 5));
        }
        assert.equal(panel._transferBusy, false);
        assert.equal(pickerCalls, 2);
        assert.deepEqual(downloads, ['new.txt']);
        assert.equal(panel._status.classList.contains('error'), false);
        assert.deepEqual([...files], [['exists.txt', [99]], ['new.txt', [1, 2]]]);
        assert.equal(panel._selected.size, 1);
        manager.dispatchEvent(new CustomEvent('listingChanged', {
            detail: { path: '/new', entries: [] },
        }));
        assert.equal(panel._selected.size, 0);
        assert.equal(panel._batchDownload.disabled, true);
    } finally {
        dom.window.close();
        delete globalThis.window;
        delete globalThis.document;
        delete globalThis.localStorage;
    }
});
