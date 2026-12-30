/**
 * book_worker.js — Web Worker for EPUB processing, PDF import and OPFS file storage.
 *
 * Runs off the main thread so the Flutter UI stays responsive.
 *
 * BookImportService sends a unique requestId with each operation. Echo it on
 * success and failure, even for overlapping requests for the same bookId.
 * The dictionary decoder runs in a separate, single-use worker.
 */

'use strict';

// ---------------------------------------------------------------------------
// Entry point
// ---------------------------------------------------------------------------

const handlers = new Map([
  ['backupCrc32', handleBackupCrc32],
  ['backupHash', handleBackupHash],
  ['unpackDictionary', msg => unpackDictionary(msg.fileData)],
  ['process', handleProcess],
  ['delete', handleDelete],
  ['getFile', handleGetFile],
  ['hasFile', handleHasFile],
  ['storeFile', handleStoreFile],
  ['localBookFileBytes', handleLocalBookFileBytes],
  ['clearCachedBookFiles', handleClearCachedBookFiles],
  ['getCover', handleGetCover],
  ['storeCover', handleStoreCover],
  ['deleteCover', handleDeleteCover],
  ['promoteCover', handlePromoteCover],
  ['clearCovers', handleClearCovers],
  ['clearCachedCovers', handleClearCovers],
]);

// Standard ZIP CRC-32. Each request carries its own running checksum so
// concurrent archives can share this worker without sharing state.
const crcTable = Uint32Array.from({length: 256}, (_, value) => {
  for (let bit = 0; bit < 8; bit++) {
    value = (value >>> 1) ^ ((value & 1) ? 0xedb88320 : 0);
  }
  return value;
});

function handleBackupCrc32({requestId, fileData, crc}) {
  const bytes = new Uint8Array(fileData);
  let value = ~crc;
  for (let i = 0; i < bytes.length; i++) {
    value = crcTable[(value ^ bytes[i]) & 255] ^ (value >>> 8);
  }
  postMessage({type: 'success', action: 'backupCrc32', requestId, crc: ~value >>> 0});
}

async function handleBackupHash({requestId, fileData}) {
  const fileHash = bufferToHex(await crypto.subtle.digest('SHA-256', fileData));
  postMessage({type: 'success', action: 'backupHash', requestId, fileHash});
}

self.onmessage = async ({ data: msg }) => {
  try {
    const handle = handlers.get(msg.type);
    if (!handle) throw new Error(`Unknown message type: ${msg.type}`);
    await handle(msg);
  } catch (err) {
    postMessage({
      type: 'error',
      action: msg.type,
      bookId: msg.bookId,
      requestId: msg.requestId,
      message: err.message || String(err),
    });
  }
};

async function unpackDictionary(bytes) {
  const archive = openZip(bytes);
  const decoder = new TextDecoder();
  const files = {};
  const transfers = [];

  for (const path of archive.paths) {
    if (!/^wordnet\/((?:data|index)\.(?:noun|verb|adj|adv)|(?:noun|verb|adj|adv)\.exc)$/.test(path)) continue;
    const name = path.slice('wordnet/'.length);
    const content = await archive.read(path);
    if (name.startsWith('data.')) {
      // Stored entries share the archive buffer. Each transfer needs its own buffer.
      files[name] = content.buffer === bytes.buffer ? content.slice() : content;
      transfers.push(files[name].buffer);
    } else {
      files[name] = decoder.decode(content);
    }
  }

  postMessage({type: 'success', action: 'unpackDictionary', files}, transfers);
}

// ---------------------------------------------------------------------------
// Book imports
// ---------------------------------------------------------------------------

async function handleProcess(msg) {
  if (msg.format === 'epub') return processEpub(msg);

  if (!['pdf', 'mobi', 'azw3', 'txt', 'cbr', 'cbz'].includes(msg.format)) {
    throw new Error(`Unsupported format: ${msg.format}`);
  }
  return processStoredBook(msg);
}

// ---------------------------------------------------------------------------
// Book storage
// ---------------------------------------------------------------------------

async function handleLocalBookFileBytes({requestId, bookIds}) {
  const bytes = await localBookFileBytes(new Set(bookIds));
  postMessage({type: 'success', action: 'localBookFileBytes', requestId, bytes});
}

async function handleClearCachedBookFiles({requestId, bookIds}) {
  await clearCachedBookFiles(new Set(bookIds));
  postMessage({type: 'success', action: 'clearCachedBookFiles', requestId});
}

async function handleDelete(msg) {
  const { bookId } = msg;
  await opfsDelete(bookId);
  postMessage({ type: 'success', action: 'delete', requestId: msg.requestId, bookId });
}

async function handleGetFile(msg) {
  const { bookId } = msg;
  const bytes = await opfsRead(bookId);
  const fileData = bytes ? bytes.buffer : null;
  postMessage(
    { type: 'success', action: 'getFile', requestId: msg.requestId, bookId, fileData },
    fileData ? [fileData] : [],
  );
}

async function handleHasFile(msg) {
  const { bookId } = msg;
  const exists = await opfsExists(bookId);
  postMessage({ type: 'success', action: 'hasFile', requestId: msg.requestId, bookId, exists });
}

async function handleStoreFile(msg) {
  const { bookId, format, fileData } = msg;
  await opfsDelete(bookId);
  await opfsWrite(bookId, format, new Uint8Array(fileData));
  postMessage({ type: 'success', action: 'storeFile', requestId: msg.requestId, bookId });
}

async function handleGetCover(msg) {
  const { requestId, scopeKey, bucket, mediaId } = msg;
  const bytes = await opfsReadCover(scopeKey, bucket, mediaId);
  const fileData = bytes ? bytes.buffer : null;
  postMessage(
    { type: 'success', action: 'getCover', requestId, fileData },
    fileData ? [fileData] : [],
  );
}

async function handleStoreCover(msg) {
  const { requestId, scopeKey, bucket, mediaId, fileData } = msg;
  await withCoverLocks([[scopeKey, bucket, mediaId]], () =>
    opfsWriteCover(scopeKey, bucket, mediaId, new Uint8Array(fileData)),
  );
  postMessage({ type: 'success', action: 'storeCover', requestId });
}

async function handleDeleteCover(msg) {
  const { requestId, scopeKey, bucket, mediaId } = msg;
  await withCoverLocks([[scopeKey, bucket, mediaId]], () =>
    opfsDeleteCover(scopeKey, bucket, mediaId),
  );
  postMessage({ type: 'success', action: 'deleteCover', requestId });
}

async function handlePromoteCover(msg) {
  const { requestId, scopeKey, bucket, mediaId, targetMediaId } = msg;
  if (bucket !== 'pending') {
    throw new Error('promoteCover requires the pending bucket');
  }
  validateFilePart(targetMediaId, 'targetMediaId');
  const promoted = await withCoverLocks(
    [
      [scopeKey, bucket, mediaId],
      [scopeKey, 'cached', targetMediaId],
    ],
    async () => {
      const bytes = await opfsReadCover(scopeKey, bucket, mediaId);
      if (!bytes) return false;
      await opfsWriteCover(scopeKey, 'cached', targetMediaId, bytes);
      await opfsDeleteCover(scopeKey, bucket, mediaId);
      return true;
    },
  );
  postMessage({ type: 'success', action: 'promoteCover', requestId, promoted });
}

async function handleClearCovers(msg) {
  const { requestId, scopeKey, bucket } = msg;
  validateCoverBucket(bucket);
  await opfsClearCovers(scopeKey, msg.type === 'clearCachedCovers');
  postMessage({ type: 'success', action: msg.type, requestId });
}

// ---------------------------------------------------------------------------
// Book processing
// ---------------------------------------------------------------------------

async function processStoredBook({ requestId, bookId, fileData, format, metadata }) {
  if (format === 'pdf') {
    // The Dart PDF parser supplies the page count before transferring bytes.
    const pageCount = metadata?.pageCount;
    if (!Number.isInteger(pageCount) || pageCount < 1) {
      throw new Error('PDF contains no readable pages');
    }
  }

  const bytes = new Uint8Array(fileData);
  if (bytes.byteLength === 0) throw new Error('The book file is empty');
  const fileHash = bufferToHex(await crypto.subtle.digest('SHA-256', fileData));
  await opfsWrite(bookId, format, bytes);
  postMessage({
    type: 'success',
    action: 'process',
    requestId,
    bookId,
    metadata,
    coverData: null,
    coverMimeType: null,
    fileSize: bytes.byteLength,
    fileHash,
  });
}

async function processEpub({ requestId, bookId, fileData }) {
  const bytes = new Uint8Array(fileData);

  const {metadata, coverData, coverMimeType} = await readEpubPackage(openZip(bytes), bookId);
  const fileHash = bufferToHex(await crypto.subtle.digest('SHA-256', fileData));

  await opfsWrite(bookId, 'epub', bytes);

  const transferables = [];
  if (coverData) transferables.push(coverData);

  postMessage(
    {
      type: 'success',
      action: 'process',
      requestId,
      bookId,
      metadata,
      coverData,
      coverMimeType,
      fileSize: bytes.byteLength,
      fileHash,
    },
    transferables,
  );
}

// ---------------------------------------------------------------------------
// ZIP parsing — central directory only (no seeking from end of local headers)
// ---------------------------------------------------------------------------

const maxEntryBytes = 32 * 1024 * 1024;
const maxExtractionBytes = 96 * 1024 * 1024;
const invalidEpub = "This file doesn't appear to be a valid EPUB";

function zipDirectory(view) {
  // A ZIP comment can contain the signature. Only accept a record ending at EOF.
  const last = view.byteLength - 22;
  const first = Math.max(0, last - 65535);
  for (let offset = last; offset >= first; offset--) {
    if (view.getUint32(offset, true) !== 0x06054b50) continue;
    if (offset + view.getUint16(offset + 20, true) !== last) continue;

    const count = view.getUint16(offset + 10, true);
    const size = view.getUint32(offset + 12, true);
    const start = view.getUint32(offset + 16, true);
    if (start === 0xffffffff || start + size > offset) throw new Error(invalidEpub);
    return {start, end: start + size, count};
  }
  throw new Error(invalidEpub);
}

function zipDirectoryEntry(view, offset, end, decoder) {
  const nameStart = offset + 46;
  if (nameStart > end || view.getUint32(offset, true) !== 0x02014b50) {
    throw new Error(invalidEpub);
  }

  const nameLength = view.getUint16(offset + 28, true);
  const extraLength = view.getUint16(offset + 30, true);
  const commentLength = view.getUint16(offset + 32, true);
  const next = nameStart + nameLength + extraLength + commentLength;
  if (next > end) throw new Error(invalidEpub);

  const name = new Uint8Array(view.buffer, view.byteOffset + nameStart, nameLength);
  const entry = {
    fileName: decoder.decode(name),
    compressionMethod: view.getUint16(offset + 10, true),
    compressedSize: view.getUint32(offset + 20, true),
    uncompressedSize: view.getUint32(offset + 24, true),
    localHeaderOffset: view.getUint32(offset + 42, true),
  };
  return {entry, next};
}

// Both dictionary and EPUB reads share one extraction budget per archive.
function openZip(bytes) {
  const entries = parseZipDirectory(bytes);
  return {
    paths: entries.keys(),
    async read(path) {
      const entry = entries.get(path);
      return entry ? inflateEntry(bytes, entry) : null;
    },
  };
}

function parseZipDirectory(bytes) {
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const {start, end, count} = zipDirectory(view);
  const entries = new Map();
  const budget = {remaining: maxExtractionBytes};
  const decoder = new TextDecoder('utf-8');
  let offset = start;
  for (let i = 0; i < count; i++) {
    const {entry, next} = zipDirectoryEntry(view, offset, end, decoder);
    entries.set(entry.fileName, {...entry, budget});
    offset = next;
  }
  return entries;
}

function getEntryData(bytes, entry) {
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const offset = entry.localHeaderOffset;
  if (offset + 30 > bytes.length || view.getUint32(offset, true) !== 0x04034b50) {
    throw new Error(invalidEpub);
  }

  const nameLength = view.getUint16(offset + 26, true);
  const extraLength = view.getUint16(offset + 28, true);
  const start = offset + 30 + nameLength + extraLength;
  const end = start + entry.compressedSize;
  if (end > bytes.length) throw new Error(invalidEpub);
  return bytes.subarray(start, end);
}

function reserveEntry(entry) {
  const {uncompressedSize: size, compressedSize, budget} = entry;
  if (compressedSize > maxEntryBytes || size > Math.min(maxEntryBytes, budget.remaining)) {
    throw new Error('Archive content exceeds the import limit.');
  }
  budget.remaining -= size;
}

/**
 * Inflates (decompresses) a ZIP entry and returns a Uint8Array of the raw bytes.
 * Supports compression methods 0 (stored) and 8 (deflate).
 */
async function inflateEntry(bytes, entry) {
  reserveEntry(entry);
  const {uncompressedSize: size, compressionMethod} = entry;
  const raw = getEntryData(bytes, entry);
  if (compressionMethod === 0) {
    if (raw.length !== size) throw new Error(invalidEpub);
    return raw;
  }
  if (compressionMethod !== 8) throw new Error('Unsupported ZIP compression method.');
  return inflateDeflate(raw, size);
}

async function inflateDeflate(raw, size) {
  // Feed small slices so the decoder cannot expand the entire input before the first read.
  let position = 0;
  const compressed = new ReadableStream({
    pull(controller) {
      if (position === raw.length) return controller.close();
      const chunk = raw.subarray(position, position + 4096);
      position += chunk.length;
      controller.enqueue(chunk);
    },
  });
  const reader = compressed.pipeThrough(new DecompressionStream('deflate-raw')).getReader();
  const result = new Uint8Array(size);
  let offset = 0;
  while (true) {
    const {done, value} = await reader.read();
    if (done) break;
    if (offset + value.length > size) {
      await reader.cancel();
      throw new Error(invalidEpub);
    }
    result.set(value, offset);
    offset += value.length;
  }
  if (offset !== size) throw new Error(invalidEpub);
  return result;
}

// ---------------------------------------------------------------------------
// EPUB / OPF helpers
// ---------------------------------------------------------------------------

async function readEpubXml(archive, path) {
  const data = path && await archive.read(path);
  if (!data) throw new Error('Could not read EPUB metadata');
  return new TextDecoder('utf-8').decode(data);
}

async function readEpubPackage(archive, bookId) {
  const container = await readEpubXml(archive, 'META-INF/container.xml');
  const opfPath = parseContainerXml(container);
  const opfXml = await readEpubXml(archive, opfPath);
  const {coverPath, coverMimeType} = findCoverPath(opfXml);
  const directory = opfPath.slice(0, opfPath.lastIndexOf('/') + 1);
  const cover = coverPath && await archive.read(resolvePath(directory, coverPath));
  return {
    metadata: extractMetadata(opfXml, bookId),
    coverData: cover ? cover.slice().buffer : null,
    coverMimeType,
  };
}

/**
 * Parses META-INF/container.xml and returns the rootfile full-path attribute.
 * Uses regex since DOMParser is not available in Web Workers.
 */
function parseContainerXml(xml) {
  for (const tag of xml.match(/<rootfile\s[^>]*>/g) ?? []) {
    const path = xmlGetAttr(tag, 'full-path');
    if (path) return path;
  }
  return null;
}

/**
 * Returns the text content of the first XML element matching the given tag name.
 * Handles namespace prefixes (e.g. "dc:title" matches both <dc:title> and <title>).
 */
function xmlGetText(xml, tagName) {
  // Match with or without namespace prefix
  const pattern = new RegExp(`<(?:[a-zA-Z0-9_-]+:)?${tagName}[^>]*>([\\s\\S]*?)</(?:[a-zA-Z0-9_-]+:)?${tagName}>`, 'i');
  const match = xml.match(pattern);
  return match ? match[1].replace(/<[^>]*>/g, '').trim() : null;
}

/**
 * Returns the text content of all XML elements matching the given tag name.
 */
function xmlGetAllText(xml, tagName) {
  const pattern = new RegExp(`<(?:[a-zA-Z0-9_-]+:)?${tagName}[^>]*>([\\s\\S]*?)</(?:[a-zA-Z0-9_-]+:)?${tagName}>`, 'gi');
  const results = [];
  let match;
  while ((match = pattern.exec(xml)) !== null) {
    const text = match[1].replace(/<[^>]*>/g, '').trim();
    if (text) results.push(text);
  }
  return results;
}

/**
 * Returns the value of a named attribute from an XML tag string.
 */
function xmlGetAttr(tag, attrName) {
  const attributes = /\s([^\s=]+)\s*=\s*(?:"([^"]*)"|'([^']*)')/g;
  for (const [, name, doubleQuoted, singleQuoted] of tag.matchAll(attributes)) {
    if (name.toLowerCase() === attrName) return doubleQuoted ?? singleQuoted;
  }
  return null;
}

function firstIsbn(identifiers) {
  for (const id of identifiers) {
    const digits = id.replace(/[-\s]/g, '');
    if (/^\d{10}(?:\d{3})?$/.test(digits)) return digits;
  }
  return null;
}

/**
 * Extracts Dublin Core metadata from OPF XML string.
 */
function extractMetadata(opfXml, bookId) {
  const [author = null, ...coAuthors] = xmlGetAllText(opfXml, 'creator');
  return {
    title: xmlGetText(opfXml, 'title') || bookId,
    subtitle: null,
    author,
    coAuthors,
    publisher: xmlGetText(opfXml, 'publisher') || null,
    description: xmlGetText(opfXml, 'description') || null,
    language: xmlGetText(opfXml, 'language') || null,
    isbn: firstIsbn(xmlGetAllText(opfXml, 'identifier')),
  };
}

function findCoverPath(opfXml) {
  const items = opfXml.match(/<item\s[^>]*>/gi) ?? [];
  const meta = (opfXml.match(/<meta\s[^>]*>/gi) ?? [])
    .find(tag => xmlGetAttr(tag, 'name')?.toLowerCase() === 'cover');
  const coverId = meta && xmlGetAttr(meta, 'content');
  const referenced = coverId && items.find(tag => xmlGetAttr(tag, 'id') === coverId);
  const cover = referenced || items.find(tag =>
    xmlGetAttr(tag, 'properties')?.split(/\s+/).includes('cover-image')
  );

  if (!cover) return {coverPath: null, coverMimeType: null};
  return {coverPath: xmlGetAttr(cover, 'href'), coverMimeType: xmlGetAttr(cover, 'media-type')};
}

/**
 * Resolves a relative path against a base directory.
 * e.g. resolvePath('OEBPS/', 'images/cover.jpg') → 'OEBPS/images/cover.jpg'
 * e.g. resolvePath('OEBPS/', '../cover.jpg') → 'cover.jpg'
 */
function resolvePath(base, relative) {
  if (!base) return relative;
  const parts = (base + relative).split('/');
  const resolved = [];
  for (const part of parts) {
    if (part === '..') {
      resolved.pop();
    } else if (part !== '.') {
      resolved.push(part);
    }
  }
  return resolved.join('/');
}

// ---------------------------------------------------------------------------
// OPFS helpers
// ---------------------------------------------------------------------------

// Storage also holds native imports with an AZW alias or no recorded format.
const KNOWN_EXTENSIONS = ['epub', 'pdf', 'mobi', 'azw3', 'txt', 'cbr', 'cbz', 'azw', 'bin'];

function matchesBookFile(name, bookIds) {
  const dot = name.lastIndexOf('.');
  if (dot <= 0 || !KNOWN_EXTENSIONS.includes(name.slice(dot + 1))) return false;
  return bookIds.has(name.slice(0, dot));
}

async function* localBookFiles(bookIds) {
  const root = await navigator.storage.getDirectory();
  let directory;
  try {
    directory = await root.getDirectoryHandle('books', {create: false});
  } catch (error) {
    if (isNotFoundError(error)) return;
    throw error;
  }

  for await (const [name, handle] of directory.entries()) {
    if (handle.kind !== 'file' || !matchesBookFile(name, bookIds)) continue;
    yield {directory, name, handle};
  }
}

async function localBookFileBytes(bookIds) {
  let bytes = 0;
  for await (const {handle} of localBookFiles(bookIds)) {
    try {
      bytes += (await handle.getFile()).size;
    } catch (error) {
      // The book may have been removed during the scan.
      if (!isNotFoundError(error)) throw error;
    }
  }
  return bytes;
}

async function clearCachedBookFiles(bookIds) {
  // Finish enumerating the shared directory before removing entries.
  const files = [];
  for await (const file of localBookFiles(bookIds)) files.push(file);
  for (const {directory, name} of files) {
    try {
      await directory.removeEntry(name);
    } catch (error) {
      if (!isNotFoundError(error)) throw error;
    }
  }
}

/**
 * Writes bytes to OPFS at books/<bookId>.<format>.
 */
async function opfsWrite(bookId, format, uint8Array) {
  const root = await navigator.storage.getDirectory();
  const booksDir = await root.getDirectoryHandle('books', { create: true });
  const fileName = `${bookId}.${format}`;
  const fileHandle = await booksDir.getFileHandle(fileName, { create: true });
  const writable = await fileHandle.createWritable();
  await writable.write(uint8Array);
  await writable.close();
}

async function existingBooksDirectory() {
  const root = await navigator.storage.getDirectory();
  try {
    return await root.getDirectoryHandle('books', {create: false});
  } catch (error) {
    if (isNotFoundError(error)) return null;
    throw error;
  }
}

// A read failure must never authorize overwriting an existing file.
async function findBookFile(bookId) {
  const directory = await existingBooksDirectory();
  if (!directory) return null;
  for (const ext of KNOWN_EXTENSIONS) {
    try {
      return await directory.getFileHandle(`${bookId}.${ext}`, {create: false});
    } catch (error) {
      if (!isNotFoundError(error)) throw error;
    }
  }
  return null;
}

async function opfsRead(bookId) {
  const handle = await findBookFile(bookId);
  if (!handle) return null;
  const file = await handle.getFile();
  return new Uint8Array(await file.arrayBuffer());
}

async function opfsExists(bookId) {
  return (await findBookFile(bookId)) !== null;
}

async function opfsDelete(bookId) {
  const directory = await existingBooksDirectory();
  if (!directory) return;
  for (const ext of KNOWN_EXTENSIONS) {
    try {
      await directory.removeEntry(`${bookId}.${ext}`);
    } catch (error) {
      if (!isNotFoundError(error)) throw error;
    }
  }
}

function validateFilePart(value, fieldName) {
  if (typeof value !== 'string' || !/^[a-zA-Z0-9_.-]+$/.test(value)) {
    throw new Error(`${fieldName} contains unsafe characters`);
  }
}

const COVER_BUCKETS = new Set(['cached', 'pending', 'books']);
const inWorkerCoverOperations = new Map();

function validateCoverBucket(bucket) {
  if (!COVER_BUCKETS.has(bucket)) {
    throw new Error('bucket is not supported');
  }
}

function coverLockName(scopeKey, bucket, mediaId) {
  validateFilePart(scopeKey, 'scopeKey');
  validateCoverBucket(bucket);
  validateFilePart(mediaId, 'mediaId');
  return `papyrus:cover:${scopeKey}:${bucket}:${mediaId}`;
}

async function withCoverLocks(coverKeys, operation) {
  const lockNames = [...new Set(coverKeys.map((key) => coverLockName(...key)))].sort();
  if (navigator.locks && typeof navigator.locks.request === 'function') {
    return requestWebCoverLocks(lockNames, 0, operation);
  }
  return requestInWorkerCoverLocks(lockNames, 0, operation);
}

async function requestWebCoverLocks(lockNames, index, operation) {
  if (index === lockNames.length) return operation();
  return navigator.locks.request(lockNames[index], () =>
    requestWebCoverLocks(lockNames, index + 1, operation),
  );
}

async function requestInWorkerCoverLocks(lockNames, index, operation) {
  if (index === lockNames.length) return operation();
  const lockName = lockNames[index];
  const previous = inWorkerCoverOperations.get(lockName) || Promise.resolve();
  const current = previous
    .catch(() => {})
    .then(() => requestInWorkerCoverLocks(lockNames, index + 1, operation));
  inWorkerCoverOperations.set(lockName, current);
  try {
    return await current;
  } finally {
    if (inWorkerCoverOperations.get(lockName) === current) {
      inWorkerCoverOperations.delete(lockName);
    }
  }
}

function isNotFoundError(error) {
  return error != null && error.name === 'NotFoundError';
}

async function opfsCoverDirectory(scopeKey, bucket, create) {
  validateFilePart(scopeKey, 'scopeKey');
  validateCoverBucket(bucket);
  const root = await navigator.storage.getDirectory();
  let coversRoot;
  try {
    coversRoot = await root.getDirectoryHandle('media-covers', { create });
    const scopeDirectory = await coversRoot.getDirectoryHandle(scopeKey, { create });
    return await scopeDirectory.getDirectoryHandle(bucket, { create });
  } catch (error) {
    if (!create && isNotFoundError(error)) return null;
    throw error;
  }
}

async function opfsWriteCover(scopeKey, bucket, mediaId, uint8Array) {
  validateFilePart(mediaId, 'mediaId');
  const directory = await opfsCoverDirectory(scopeKey, bucket, true);
  const fileHandle = await directory.getFileHandle(`${mediaId}.bin`, { create: true });
  const writable = await fileHandle.createWritable();
  await writable.write(uint8Array);
  await writable.close();
}

async function opfsReadCover(scopeKey, bucket, mediaId) {
  validateFilePart(mediaId, 'mediaId');
  const directory = await opfsCoverDirectory(scopeKey, bucket, false);
  if (!directory) return null;
  try {
    const fileHandle = await directory.getFileHandle(`${mediaId}.bin`, { create: false });
    const file = await fileHandle.getFile();
    return new Uint8Array(await file.arrayBuffer());
  } catch (error) {
    if (isNotFoundError(error)) return null;
    throw error;
  }
}

async function opfsDeleteCover(scopeKey, bucket, mediaId) {
  validateFilePart(mediaId, 'mediaId');
  const directory = await opfsCoverDirectory(scopeKey, bucket, false);
  if (!directory) return;
  try {
    await directory.removeEntry(`${mediaId}.bin`);
  } catch (error) {
    if (!isNotFoundError(error)) throw error;
  }
}

async function opfsClearCovers(scopeKey, cachedOnly) {
  validateFilePart(scopeKey, 'scopeKey');
  const root = await navigator.storage.getDirectory();
  try {
    const covers = await root.getDirectoryHandle('media-covers', { create: false });
    if (cachedOnly) {
      const scope = await covers.getDirectoryHandle(scopeKey, { create: false });
      await scope.removeEntry('cached', { recursive: true });
    } else {
      await covers.removeEntry(scopeKey, { recursive: true });
    }
  } catch (error) {
    if (!isNotFoundError(error)) throw error;
  }
}

// ---------------------------------------------------------------------------
// Utility helpers
// ---------------------------------------------------------------------------

function bufferToHex(buffer) {
  return Array.from(new Uint8Array(buffer))
    .map((b) => b.toString(16).padStart(2, '0'))
    .join('');
}
