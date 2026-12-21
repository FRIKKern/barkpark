// The blank-image check behind compose-smoke's Studio screenshot step
// (scripts/studio-guide-screenshot.mjs). No browser, no network:
//
//   node --test scripts/studio-guide-screenshot.test.mjs
//
// The step runs this file before it opens Chrome, so a check that can no longer
// tell a blank page from a real one reds the same step.
import test from "node:test";
import assert from "node:assert/strict";
import { crc32, deflateSync } from "node:zlib";
import { judgePng, decodePng } from "./studio-guide-screenshot.mjs";

function chunk(type, data) {
  const len = Buffer.alloc(4);
  len.writeUInt32BE(data.length);
  const body = Buffer.concat([Buffer.from(type, "latin1"), data]);
  const crc = Buffer.alloc(4);
  crc.writeUInt32BE(crc32(body));
  return Buffer.concat([len, body, crc]);
}

// pixel(x, y) -> [r, g, b, a]; filter: the PNG row filter to write (0-4), so
// the decoder is held to every filter Chrome may pick.
function png(width, height, pixel, { filter = 0, colourType = 6 } = {}) {
  const ch = colourType === 6 ? 4 : 3;
  const stride = width * ch;
  const px = Buffer.alloc(height * stride);
  for (let y = 0; y < height; y++) for (let x = 0; x < width; x++) {
    const p = pixel(x, y);
    for (let k = 0; k < ch; k++) px[y * stride + x * ch + k] = p[k];
  }
  const raw = Buffer.alloc(height * (stride + 1));
  for (let y = 0; y < height; y++) {
    raw[y * (stride + 1)] = filter;
    for (let i = 0; i < stride; i++) {
      const cur = px[y * stride + i];
      const a = i >= ch ? px[y * stride + i - ch] : 0;
      const b = y ? px[(y - 1) * stride + i] : 0;
      const c = y && i >= ch ? px[(y - 1) * stride + i - ch] : 0;
      const pred = [0, a, b, (a + b) >> 1, (() => {
        const p = a + b - c, pa = Math.abs(p - a), pb = Math.abs(p - b), pc = Math.abs(p - c);
        return pa <= pb && pa <= pc ? a : pb <= pc ? b : c;
      })()][filter];
      raw[y * (stride + 1) + 1 + i] = (cur - pred) & 0xff;
    }
  }
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(width, 0);
  ihdr.writeUInt32BE(height, 4);
  ihdr[8] = 8; ihdr[9] = colourType;
  return Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    chunk("IHDR", ihdr), chunk("IDAT", deflateSync(raw)), chunk("IEND", Buffer.alloc(0)),
  ]);
}

const white = () => [255, 255, 255, 255];
// A white page with a small dark mark, the way a mostly empty page with one heading looks.
const marked = (x, y) => (x > 10 && x < 20 && y > 5 && y < 8 ? [20, 20, 30, 255] : [255, 255, 255, 255]);

test("an empty file is refused", () => {
  const v = judgePng(Buffer.alloc(0));
  assert.equal(v.ok, false);
  assert.match(v.reason, /empty \(0 bytes\)/);
});

test("bytes that are not a PNG are refused", () => {
  assert.equal(judgePng(Buffer.from("<html>not an image</html>")).ok, false);
});

test("an all-white PNG is blank", () => {
  const v = judgePng(png(40, 12, white));
  assert.equal(v.ok, false);
  assert.match(v.reason, /blank/);
});

test("an all-black RGB PNG is blank", () => {
  assert.equal(judgePng(png(40, 12, () => [0, 0, 0], { colourType: 2 })).ok, false);
});

test("a page with one mark passes, under every row filter", () => {
  for (const filter of [0, 1, 2, 3, 4]) {
    const v = judgePng(png(40, 12, marked, { filter }));
    assert.equal(v.ok, true, `filter ${filter}: ${v.reason}`);
  }
});

test("a single pixel that differs is enough", () => {
  assert.equal(judgePng(png(40, 12, (x, y) => (x === 39 && y === 11 ? [254, 255, 255, 255] : [255, 255, 255, 255]))).ok, true);
});

test("the decoder round-trips pixels under every filter", () => {
  for (const filter of [0, 1, 2, 3, 4]) {
    const img = decodePng(png(7, 5, (x, y) => [x * 30, y * 40, (x * y) % 256, 255], { filter }));
    assert.equal(img.width, 7);
    assert.equal(img.height, 5);
    assert.deepEqual([...img.pixels.subarray((4 * 7 + 6) * 4, (4 * 7 + 6) * 4 + 4)], [180, 160, 24, 255]);
  }
});

test("the wrong width is refused", () => {
  const v = judgePng(png(40, 12, marked), { width: 1440 });
  assert.equal(v.ok, false);
  assert.match(v.reason, /40 wide, not 1440/);
});

test("a truncated PNG is refused, not judged", () => {
  const good = png(40, 12, marked);
  assert.equal(judgePng(good.subarray(0, good.length - 30)).ok, false);
});
