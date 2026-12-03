import assert from 'node:assert/strict';
import test from 'node:test';

import { RemoteFileManager } from '../js/files/remote-file-manager.js';

function fakeFile(name, bytes) {
    return {
        name,
        size: bytes.length,
        slice(start, end) {
            return {
                async arrayBuffer() {
                    return Uint8Array.from(bytes.slice(start, end)).buffer;
                },
            };
        },
    };
}

test('upload writes bounded chunks and truncates only the first chunk', async () => {
    const requests = [];
    const progress = [];
    const bridge = {
        async request(tool, args) {
            requests.push({ tool, args });
            return { bytes_written: args.offset === 0 ? 3 : 2 };
        },
    };
    const manager = new RemoteFileManager(bridge, {
        chunkBytes: 3,
        refreshAfterUpload: false,
    });
    manager.currentPath = '/tmp';
    manager.addEventListener('uploadProgress', (event) => progress.push(event.detail));

    await manager.upload(fakeFile('sample.bin', [1, 2, 3, 4, 5]), '/incoming');

    assert.deepEqual(requests.map(item => item.tool), [
        'write_file_chunk',
        'write_file_chunk',
    ]);
    assert.equal(requests[0].args.path, '/incoming/sample.bin');
    assert.equal(requests[0].args.offset, 0);
    assert.equal(requests[0].args.truncate, true);
    assert.equal(requests[1].args.offset, 3);
    assert.equal(requests[1].args.truncate, false);
    assert.deepEqual(progress.map(item => item.written), [3, 5]);
});

test('download assembles base64 chunks in server order', async () => {
    const bridge = {
        async request(tool, args) {
            assert.equal(tool, 'read_file_chunk');
            if (args.offset === 0) {
                return {
                    offset: 0,
                    next_offset: 2,
                    size: 3,
                    eof: false,
                    data_base64: 'AQI=',
                };
            }
            return {
                offset: 2,
                next_offset: 3,
                size: 3,
                eof: true,
                data_base64: 'Aw==',
            };
        },
    };
    const manager = new RemoteFileManager(bridge);

    const result = await manager.download({ name: 'sample.bin', isDirectory: false });

    assert.equal(result.filename, 'sample.bin');
    assert.deepEqual([...result.bytes], [1, 2, 3]);
});

test('rename validates the target and moves within the same directory', async () => {
    const requests = [];
    const bridge = {
        async request(tool, args) {
            requests.push({ tool, args });
            return {};
        },
    };
    const manager = new RemoteFileManager(bridge, { refreshAfterMutation: false });
    manager.currentPath = 'C:\\Users\\tim';

    await manager.rename({ name: 'old.txt' }, 'new.txt');
    assert.deepEqual(requests[0], {
        tool: 'move_file',
        args: {
            source: 'C:\\Users\\tim\\old.txt',
            destination: 'C:\\Users\\tim\\new.txt',
        },
    });
    await assert.rejects(manager.rename({ name: 'old.txt' }, 'bad/name'), /separator/);
});

test('streamed download writes one validated chunk before reading the next', async () => {
    const steps = [];
    const bridge = {
        async request(tool, args) {
            assert.equal(tool, 'read_file_chunk');
            assert.equal(args.path, '/pinned/img.bin');
            steps.push(`read:${args.offset}`);
            return args.offset === 0
                ? { next_offset: 1, eof: false, data_base64: 'AQ==' }
                : { next_offset: 2, eof: true, data_base64: 'Ag==' };
        },
    };
    const manager = new RemoteFileManager(bridge);
    manager.currentPath = '/current';
    await manager.downloadTo({ name: 'img.bin' }, {
        async write(bytes) { steps.push(`write:${bytes[0]}`); },
        async close() { steps.push('close'); },
        async abort() { assert.fail('Unexpected abort'); },
    }, '/pinned');
    assert.deepEqual(steps, ['read:0', 'write:1', 'read:1', 'write:2', 'close']);
});

test('streamed download aborts on malformed offset without committing', async () => {
    const manager = new RemoteFileManager({
        async request() { return { next_offset: 10, eof: false, data_base64: 'AQ==' }; },
    });
    let aborted = false;
    await assert.rejects(manager.downloadTo({ name: 'img.bin' }, {
        async write() { assert.fail('Unexpected write'); },
        async close() { assert.fail('Unexpected close'); },
        async abort() { aborted = true; },
    }), /invalid file offset/);
    assert.equal(aborted, true);
});
