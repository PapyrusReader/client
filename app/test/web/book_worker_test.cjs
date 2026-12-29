const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {resolve} = require('node:path');
const {test} = require('node:test');
const vm = require('node:vm');

test('backup worker continues the ZIP checksum across transferred chunks', async () => {
  const responses = [];
  const worker = vm.createContext({self: {}, postMessage: reply => responses.push(reply)});
  vm.runInContext(readFileSync(resolve(__dirname, '../../web/book_worker.js'), 'utf8'), worker);

  async function checksum(requestId, text, crc = 0) {
    const fileData = new TextEncoder().encode(text).buffer;
    await worker.self.onmessage({data: {type: 'backupCrc32', requestId, fileData, crc}});
    const reply = responses.pop();
    assert.equal(reply.requestId, requestId);
    return reply.crc;
  }

  const first = await checksum(1, '1234');
  assert.equal(await checksum(2, ''), 0);
  assert.equal(await checksum(3, '56789', first), 0xcbf43926);
});

function directory() {
  const entries = new Map();
  const missing = () => Object.assign(new Error('missing'), {name: 'NotFoundError'});
  return {
    entries: () => entries.entries(),
    async getDirectoryHandle(name, {create}) {
      if (!entries.has(name)) {
        if (!create) throw missing();
        entries.set(name, directory());
      }
      return entries.get(name);
    },
    async getFileHandle(name, {create}) {
      if (!entries.has(name)) {
        if (!create) throw missing();
        let contents = new Uint8Array();
        entries.set(name, {
          kind: 'file',
          async createWritable() {
            let pending;
            return {async write(bytes) {pending = new Uint8Array(bytes);}, async close() {contents = pending;}};
          },
          async getFile() {return {size: contents.byteLength, async arrayBuffer() {return contents.slice().buffer;}};},
        });
      }
      return entries.get(name);
    },
    async removeEntry(name) {
      if (!entries.delete(name)) throw missing();
    },
  };
}

test('book storage distinguishes missing files from failures and reads restored fallback formats', async () => {
  const root = directory();
  const worker = vm.createContext({self: {}, navigator: {storage: {getDirectory: async () => root}}});
  vm.runInContext(readFileSync(resolve(__dirname, '../../web/book_worker.js'), 'utf8'), worker);
  assert.equal(await worker.opfsRead('missing'), null);
  assert.equal(await worker.opfsExists('missing'), false);

  for (const format of ['bin', 'azw']) {
    await worker.opfsWrite('restored', format, new Uint8Array([5, 6]));
    assert.equal(await worker.opfsExists('restored'), true);
    assert.deepEqual([...await worker.opfsRead('restored')], [5, 6]);
    await worker.opfsDelete('restored');
    assert.equal(await worker.opfsExists('restored'), false);
  }

  const books = await root.getDirectoryHandle('books', {create: false});
  const fail = async () => { throw new Error('storage unavailable'); };
  books.getFileHandle = async () => ({getFile: async () => ({arrayBuffer: fail})});
  await assert.rejects(worker.opfsRead('existing'), /storage unavailable/);
  books.getFileHandle = fail;
  books.removeEntry = fail;
  await assert.rejects(worker.opfsExists('existing'), /storage unavailable/);
  await assert.rejects(worker.opfsDelete('existing'), /storage unavailable/);
  root.getDirectoryHandle = fail;
  await assert.rejects(worker.opfsRead('existing'), /storage unavailable/);
});

test('cover worker dispatches scoped storage, promotion, deletion and rejects unsafe buckets', async () => {
  const root = directory();
  const responses = [];
  const locks = [];
  const context = vm.createContext({
    self: {}, Uint8Array,
    postMessage: message => responses.push(message),
    navigator: {
      storage: {getDirectory: async () => root},
      locks: {async request(name, callback) {locks.push(name); return callback();}},
    },
  });
  vm.runInContext(readFileSync(resolve(__dirname, '../../web/book_worker.js'), 'utf8'), context);
  const send = async (type, fields = {}) => {
    await context.self.onmessage({data: {
      type, requestId: String(responses.length), scopeKey: 'alice', bucket: 'pending', mediaId: 'book', ...fields,
    }});
    return responses.at(-1);
  };
  const bytes = new Uint8Array([1, 2, 3]);
  assert.equal((await send('storeCover', {fileData: bytes.buffer})).type, 'success');
  assert.deepEqual(new Uint8Array((await send('getCover')).fileData), bytes);
  assert.equal((await send('getCover', {scopeKey: 'bob'})).fileData, null);
  assert.equal((await send('getCover', {bucket: 'cached'})).fileData, null);
  assert.equal((await send('promoteCover', {targetMediaId: 'asset'})).promoted, true);
  assert.equal((await send('getCover')).fileData, null);
  assert.deepEqual(new Uint8Array((await send('getCover', {bucket: 'cached', mediaId: 'asset'})).fileData), bytes);
  assert.equal((await send('deleteCover', {bucket: 'cached', mediaId: 'asset'})).type, 'success');
  assert.equal((await send('getCover', {bucket: 'cached', mediaId: 'asset'})).fileData, null);
  for (const bucket of ['pending', 'cached', 'books']) {
    assert.equal((await send('storeCover', {bucket, fileData: bytes.buffer})).type, 'success');
  }
  await send('storeCover', {scopeKey: 'bob', fileData: bytes.buffer});
  assert.equal((await send('clearCachedCovers', {bucket: 'cached'})).type, 'success');
  assert.equal((await send('getCover', {bucket: 'cached'})).fileData, null);
  assert.deepEqual(new Uint8Array((await send('getCover')).fileData), bytes);
  assert.equal((await send('clearCovers')).type, 'success');
  assert.deepEqual(new Uint8Array((await send('getCover', {scopeKey: 'bob'})).fileData), bytes);
  for (const bucket of ['pending', 'cached', 'books']) {
    assert.equal((await send('getCover', {bucket})).fileData, null);
  }
  assert.equal((await send('storeCover', {bucket: '../other', fileData: bytes.buffer})).type, 'error');
  assert.equal((await send('getCover', {scopeKey: '../bob'})).type, 'error');
  assert.ok(locks.length > 0);
});

test('EPUB container and cover attributes accept either XML quote style', () => {
  const worker = vm.createContext({self: {}});
  vm.runInContext(readFileSync(resolve(__dirname, '../../web/book_worker.js'), 'utf8'), worker);

  for (const quote of ["'", '"']) {
    const container = `<rootfiles><rootfile full-path=${quote}OEBPS/book.opf${quote}/></rootfiles>`;
    assert.equal(worker.parseContainerXml(container), 'OEBPS/book.opf');

    const cover = `<item id="front" href=${quote}art/cover.jpg${quote} media-type='image/jpeg'/>`;
    const fallback = "<item properties='illustration cover-image' href='fallback.png' media-type='image/png'/>";
    const meta = `<meta content='front' name=${quote}cover${quote}/>`;
    const selected = worker.findCoverPath(meta + fallback + cover);
    assert.equal(selected.coverPath, 'art/cover.jpg');
    assert.equal(selected.coverMimeType, 'image/jpeg');
    assert.equal(worker.findCoverPath(meta.replace('name=', 'NAME=') + cover).coverPath, 'art/cover.jpg');
    assert.equal(worker.findCoverPath(fallback).coverPath, 'fallback.png');
  }
});

test('remaining book formats retain their bytes, extension and checksum in OPFS', async () => {
  const root = directory();
  const responses = [];
  const context = vm.createContext({
    self: {}, Uint8Array, crypto: require('node:crypto').webcrypto,
    postMessage: message => responses.push(message),
    navigator: {storage: {getDirectory: async () => root}},
  });
  vm.runInContext(readFileSync(resolve(__dirname, '../../web/book_worker.js'), 'utf8'), context);
  const usage = async () => {
    await context.self.onmessage({data: {
      type: 'localBookFileBytes', requestId: 'usage', bookIds: ['mobi', 'txt', 'missing'],
    }});
    assert.equal(responses.at(-1).requestId, 'usage');
    return responses.at(-1).bytes;
  };
  assert.equal(await usage(), 0);
  for (const format of ['mobi', 'azw3', 'txt', 'cbz', 'cbr']) {
    const bytes = new Uint8Array([1, 2, 3, 4]);
    await context.self.onmessage({data: {
      type: 'process', requestId: 'import-' + format, bookId: format, format, fileData: bytes.buffer, metadata: {title: 'Book'},
    }});
    const result = responses.at(-1);
    assert.equal(result.type, 'success');
    assert.equal(result.requestId, 'import-' + format);
    assert.equal(result.fileHash, require('node:crypto').createHash('sha256').update(bytes).digest('hex'));
    const books = await root.getDirectoryHandle('books', {create: false});
    const stored = await books.getFileHandle(`${format}.${format}`, {create: false});
    assert.deepEqual(new Uint8Array(await (await stored.getFile()).arrayBuffer()), bytes);
  }
  assert.equal(await usage(), 8);
  const clear = async () => {
    await context.self.onmessage({data: {
      type: 'clearCachedBookFiles', requestId: 'clear', bookIds: ['mobi', 'txt', 'missing'],
    }});
    assert.equal(responses.at(-1).requestId, 'clear');
    return responses.at(-1);
  };
  const books = await root.getDirectoryHandle('books', {create: false});
  const removeEntry = books.removeEntry;
  books.removeEntry = async () => {throw new Error('Storage unavailable');};
  assert.equal((await clear()).type, 'error');
  assert.equal(await usage(), 8);
  books.removeEntry = removeEntry;
  assert.equal((await clear()).type, 'success');
  assert.equal(await usage(), 0);
  assert.ok(await books.getFileHandle('azw3.azw3', {create: false}));
});

test('ZIP reads enforce declared sizes for stored and deflated entries', async () => {
  const worker = vm.createContext({self: {}, Uint8Array, DecompressionStream, ReadableStream});
  vm.runInContext(readFileSync(resolve(__dirname, '../../web/book_worker.js'), 'utf8'), worker);

  const data = Buffer.from('metadata');
  for (const compressionMethod of [0, 8]) {
    const payload = compressionMethod ? require('node:zlib').deflateRawSync(data) : data;
    const bytes = Buffer.concat([Buffer.alloc(30), payload]);
    bytes.writeUInt32LE(0x04034b50);
    const entry = {budget: {remaining: 1024}, localHeaderOffset: 0, compressionMethod, compressedSize: payload.length, uncompressedSize: data.length};
    assert.deepEqual(Buffer.from(await worker.inflateEntry(bytes, entry)), data);
    await assert.rejects(worker.inflateEntry(bytes, {...entry, budget: {remaining: 2}}), /limit/);
    for (const uncompressedSize of [1, data.length + 1, 0xffffffff]) {
      await assert.rejects(worker.inflateEntry(bytes, {...entry, uncompressedSize}));
    }
  }
});
