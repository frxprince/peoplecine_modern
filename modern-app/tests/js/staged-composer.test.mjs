import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const source = readFileSync(new URL('../../public/js/staged-composer.js', import.meta.url), 'utf8');
const flush = () => new Promise(setImmediate);

const setup = ({ uploadUrl = 'http://www.peoplecine.com/composer/uploads', removeUrl = uploadUrl, openThrows = false } = {}) => {
    class Element {
        constructor() {
            this.children = [];
            this.dataset = {};
            this.style = {};
            this.listeners = new Map();
            this.textContent = '';
            this.classList = { add() {}, remove() {} };
        }
        addEventListener(name, callback) { this.listeners.set(name, callback); }
        append(...children) { this.children.push(...children); }
        set innerHTML(value) { this.children = []; }
        get innerHTML() { return ''; }
    }
    class FormData {
        constructor() { this.values = new Map(); }
        append(key, value) { this.values.set(key, value); }
        get(key) { return this.values.get(key); }
    }
    const input = new Element();
    const target = new Element();
    const trigger = new Element();
    const list = new Element();
    const summary = new Element();
    const hiddenInputs = new Element();
    const submit = { disabled: false };
    const form = new Element();
    form.querySelector = () => ({ value: 'csrf-token' });
    form.querySelectorAll = () => [submit];
    const uploader = new Element();
    uploader.dataset = { stagedUploadUrl: uploadUrl, stagedRemoveUrlBase: removeUrl };
    uploader.closest = () => form;
    uploader.querySelector = (selector) => new Map([
        ['[data-staged-input]', input], ['[data-staged-dropzone-target]', target],
        ['[data-staged-trigger]', trigger], ['[data-staged-list]', list],
        ['[data-staged-summary]', summary], ['[data-staged-hidden-inputs]', hiddenInputs],
    ]).get(selector);
    const requests = [];
    const cleanupRequests = [];
    class XMLHttpRequest extends Element {
        constructor() {
            super();
            this.upload = new Element();
            this.headers = {};
            requests.push(this);
        }
        open(method, url) {
            if (openThrows) throw new Error('Blocked request');
            this.method = method;
            this.url = url;
        }
        setRequestHeader(key, value) { this.headers[key] = value; }
        send(body) { this.body = body; }
        abort() { this.listeners.get('abort')?.(); }
    }
    const document = new Element();
    document.querySelectorAll = () => [uploader];
    document.createElement = () => new Element();
    const window = { location: { href: 'https://www.peoplecine.com/rooms/test-room' } };
    const fetch = async (url, options) => { cleanupRequests.push({ url, options }); return { status: 204 }; };
    vm.runInNewContext(source, {
        document, window, URL, File, Blob, FormData, XMLHttpRequest, HTMLElement: Element, fetch,
    });
    document.listeners.get('DOMContentLoaded')();

    const add = async (file = new File(['original bytes'], '2017-05-20 12.57.33.jpg', { type: 'image/jpeg' })) => {
        uploader.peoplecineAddStagedFiles([file]);
        await flush();
        return file;
    };
    const respond = async (status, payload = null) => {
        const xhr = requests.at(-1);
        xhr.status = status;
        xhr.response = payload;
        xhr.listeners.get('load')();
        await flush();
    };
    const fail = async (event = 'error') => { requests.at(-1).listeners.get(event)(); await flush(); };
    const status = () => list.children[0].children[0].children[2].textContent;
    const action = (label) => list.children[0].children[1].children.find((child) => child.textContent === label);
    return { uploader, requests, cleanupRequests, submit, list, summary, hiddenInputs, add, respond, fail, status, action };
};

for (const origin of ['http://www.peoplecine.com', 'http://127.0.0.1:7000', 'https://peoplecine.com']) {
    test(`cached ${origin} upload URLs stay on the current HTTPS site`, async () => {
        const state = setup({ uploadUrl: `${origin}/composer/uploads` });
        await state.add();
        assert.equal(state.requests[0].url, '/composer/uploads');
        assert.equal(state.requests[0].method, 'POST');
    });
}

test('relative endpoints keep reverse-proxy path prefixes', async () => {
    const state = setup({ uploadUrl: '/community/composer/uploads' });
    await state.add();
    assert.equal(state.requests[0].url, '/community/composer/uploads');
});

test('camera JPEG bytes, name, and EXIF are submitted unchanged with CSRF protection', async () => {
    const state = setup();
    const bytes = Buffer.alloc(3 * 1024 * 1024);
    bytes.write('Exif\0\0', 8);
    const original = new File([bytes], '2017-05-20 12.57.33.jpg', { type: 'image/jpeg' });
    await state.add(original);
    assert.equal(state.requests[0].body.get('image'), original);
    assert.equal(state.requests[0].body.get('image').name, original.name);
    assert.equal(state.requests[0].headers['X-CSRF-TOKEN'], 'csrf-token');
    assert.equal(state.requests[0].body.get('_token'), 'csrf-token');
    assert.equal(state.requests[0].headers.Accept, 'application/json');
    assert.equal(state.submit.disabled, true);
    assert.equal(state.requests[0].timeout, 120000);
});

test('PNG uploads yield exactly one hidden token ready for posting', async () => {
    const state = setup();
    const png = new File(['png bytes'], 'upload.png', { type: 'image/png' });
    await state.add(png);
    await state.respond(201, { token: 'upload-token', width: 800, height: 600 });
    assert.equal(state.requests[0].body.get('image'), png);
    assert.equal(state.status(), 'Uploaded and ready to post.');
    assert.equal(state.hiddenInputs.children.length, 1);
    assert.equal(state.hiddenInputs.children[0].value, 'upload-token');
    assert.equal(state.submit.disabled, false);
});

test('removing a staged image also uses the current origin and keeps CSRF protection', async () => {
    const state = setup();
    await state.add();
    await state.respond(201, { token: 'upload-token' });
    state.action('Remove').listeners.get('click')();
    await flush();
    assert.equal(state.cleanupRequests[0].url, '/composer/uploads/upload-token');
    assert.equal(state.cleanupRequests[0].options.method, 'DELETE');
    assert.equal(state.cleanupRequests[0].options.headers['X-CSRF-TOKEN'], 'csrf-token');
    assert.equal(state.hiddenInputs.children.length, 0);
    assert.equal(state.list.hidden, true);
});

for (const [status, expected] of [[401, 'session has expired'], [419, 'session has expired'], [403, 'was blocked'], [413, 'server upload limit'], [429, 'Too many'], [500, 'HTTP 500'], [502, 'HTTP 502']]) {
    test(`HTTP ${status} shows an actionable error, even with a non-JSON proxy response`, async () => {
        const state = setup();
        await state.add();
        await state.respond(status);
        assert.ok(state.status().includes(expected), state.status());
        assert.equal(state.submit.disabled, false);
        assert.equal(state.hiddenInputs.children.length, 0);
        assert.ok(state.action('Retry upload'));
    });
}

test('validation responses retain the server-provided image error', async () => {
    const state = setup();
    await state.add();
    await state.respond(422, { errors: { image: ['The selected image is invalid.'] } });
    assert.equal(state.status(), 'The selected image is invalid.');
});

test('timeouts release the uploader rather than leaving it busy forever', async () => {
    const state = setup();
    await state.add();
    await state.fail('timeout');
    assert.ok(state.status().includes('timed out'));
    assert.equal(state.submit.disabled, false);
    assert.equal(state.requests.length, 1);
});

test('network failures allow one deliberate retry without automatically repeating requests', async () => {
    const state = setup();
    await state.add();
    await state.fail();
    assert.equal(state.requests.length, 1);
    const retry = state.action('Retry upload');
    retry.listeners.get('click')();
    retry.listeners.get('click')();
    await flush();
    assert.equal(state.requests.length, 2);
    await state.respond(201, { token: 'retried-upload' });
    assert.equal(state.hiddenInputs.children.length, 1);
    assert.equal(state.hiddenInputs.children[0].value, 'retried-upload');
});

test('HTML login pages or malformed success responses are not treated as uploaded images', async () => {
    const state = setup();
    await state.add();
    await state.respond(200, null);
    assert.ok(state.status().includes('invalid upload response'));
    assert.equal(state.hiddenInputs.children.length, 0);
});

test('synchronous browser failures do not leave preparing/uploading states stuck', async () => {
    const state = setup({ openThrows: true });
    await state.add();
    assert.equal(state.status(), 'Upload failed.');
    assert.equal(state.submit.disabled, false);
});

test('non-HTTP endpoint schemes are rejected before sending image data', () => {
    const state = setup({ uploadUrl: 'javascript:alert(1)' });
    assert.equal(state.uploader.peoplecineAddStagedFiles, undefined);
    assert.equal(state.requests.length, 0);
});
