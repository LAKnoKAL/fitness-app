import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { JpegError, inspectJpeg } from "../src/drafts/jpeg.ts";
import { makeJpeg, segment } from "./helpers.ts";

const file = (name: string) => readFileSync(new URL(name, import.meta.url));
const app1 = (content: Buffer) => segment(0xe1, content);

interface Entry {
  tag: number;
  /** A number is stored in place. A list of entries becomes a directory of its own. */
  value: number | Entry[];
}

/** Writes an Exif segment with the given directories, chained like image and thumbnail. */
function exif(order: "II" | "MM", ...directories: Entry[][]): Buffer {
  const isLittle = order === "II";
  const chunks: { at: number; bytes: Buffer }[] = [];
  let end = 8;
  const u16 = (value: number) => {
    const bytes = Buffer.alloc(2);
    if (isLittle) bytes.writeUInt16LE(value);
    else bytes.writeUInt16BE(value);
    return bytes;
  };
  const u32 = (value: number) => {
    const bytes = Buffer.alloc(4);
    if (isLittle) bytes.writeUInt32LE(value);
    else bytes.writeUInt32BE(value);
    return bytes;
  };
  const place = (entries: Entry[], following: Entry[][]): number => {
    const at = end;
    end += 2 + entries.length * 12 + 4;
    const rows = entries.map(({ tag, value }) =>
      Buffer.concat([u16(tag), u16(4), u32(1), u32(typeof value === "number" ? value : place(value, []))]),
    );
    const [next, ...rest] = following;
    const link = u32(next ? place(next, rest) : 0);
    chunks.push({ at, bytes: Buffer.concat([u16(entries.length), ...rows, link]) });
    return at;
  };
  const [first = [], ...rest] = directories;
  const start = place(first, rest);
  const tiff = Buffer.alloc(end);
  Buffer.concat([Buffer.from(order, "latin1"), u16(42), u32(start)]).copy(tiff);
  for (const { at, bytes } of chunks) bytes.copy(tiff, at);
  return app1(Buffer.concat([Buffer.from("Exif\0\0", "latin1"), tiff]));
}

const ORIENTATION = { tag: 0x0112, value: 1 };
const GPS = { tag: 0x8825, value: [{ tag: 1, value: 0x4e000000 }] };

function failure(bytes: Buffer): string {
  try {
    inspectJpeg(bytes);
  } catch (error) {
    if (error instanceof JpegError) return error.reason;
    throw error;
  }
  return "accepted";
}

test("reads the size from baseline and progressive pictures", () => {
  assert.deepEqual(inspectJpeg(makeJpeg({ width: 1290, height: 2796 })), {
    width: 1290, height: 2796, hasLocation: false,
  });
  assert.equal(inspectJpeg(makeJpeg({ width: 33, height: 7, frameMarker: 0xc2 })).height, 7);
});

test("accepts pictures written by ImageIO and finds the location in one that has it", () => {
  assert.deepEqual(inspectJpeg(file("fixtures/imageio-clean.jpg")), { width: 48, height: 32, hasLocation: false });
  assert.deepEqual(inspectJpeg(file("fixtures/imageio-with-location.jpg")), { width: 48, height: 32, hasLocation: true });
  assert.deepEqual(inspectJpeg(file("../assets/synthetic-label.jpg")), { width: 900, height: 760, hasLocation: false });
});

test("finds a location in both byte orders, in a later directory and in XMP text", () => {
  const xmp = (name: string) => app1(Buffer.from(`http://ns.adobe.com/xap/1.0/\0<x exif:${name}="0,30N"/>`, "latin1"));
  const carriers = [
    exif("II", [ORIENTATION, GPS]),
    exif("MM", [ORIENTATION, GPS]),
    exif("MM", [ORIENTATION], [GPS]),
    exif("II", [{ tag: 0x8769, value: [GPS] }]),
    xmp("GPSLatitude"),
    xmp("GPSLongitude"),
  ];
  for (const carrier of carriers) {
    assert.equal(inspectJpeg(makeJpeg({ segments: [carrier] })).hasLocation, true);
  }
});

test("metadata without a location is fine", () => {
  const harmless = [exif("II", [ORIENTATION, { tag: 0x8769, value: [ORIENTATION] }], [ORIENTATION]), segment(0xfe, Buffer.from("made up"))];
  assert.equal(inspectJpeg(makeJpeg({ segments: harmless })).hasLocation, false);
});

test("metadata that cannot be read is refused, because it might hide a location", () => {
  const whole = exif("II", [ORIENTATION], [ORIENTATION]);
  const content = whole.subarray(4);
  for (const length of [7, 10, 14, 20, content.length - 1]) {
    assert.equal(failure(makeJpeg({ segments: [app1(content.subarray(0, length))] })), "unreadable_image_metadata");
  }
  for (const [offset, text] of [[6, "XX"], [8, "??"]] as const) {
    const wrongHeader = Buffer.from(content);
    wrongHeader.write(text, offset);
    assert.equal(failure(makeJpeg({ segments: [app1(wrongHeader)] })), "unreadable_image_metadata");
  }
});

test("directories that point at each other do not loop for ever", () => {
  const tiff = Buffer.from("49492a0008000000" + "0000" + "08000000", "hex");
  const looping = app1(Buffer.concat([Buffer.from("Exif\0\0", "latin1"), tiff]));
  assert.equal(inspectJpeg(makeJpeg({ segments: [looping] })).hasLocation, false);
});

test("a second picture behind the first one is refused", () => {
  const second = makeJpeg({ segments: [exif("II", [GPS])] });
  assert.equal(failure(makeJpeg({ trailing: second })), "data_after_image");
  assert.equal(failure(makeJpeg({ trailing: Buffer.from([0]) })), "data_after_image");
});

test("a second size in the same file is refused, because only one of them was checked", () => {
  const tiny = segment(0xc0, Buffer.from([8, 0, 1, 0, 1, 1, 1, 0x11, 0]));
  assert.equal(failure(makeJpeg({ width: 9000, height: 9000, segments: [tiny] })), "damaged_image");
});

test("padding in front of a marker is allowed", () => {
  const padded = Buffer.concat([Buffer.from([0xff, 0xff]), segment(0xfe, Buffer.from("made up"))]);
  assert.equal(inspectJpeg(makeJpeg({ width: 20, height: 10, segments: [padded] })).width, 20);
});

test("a file without a picture in it is refused", () => {
  const whole = makeJpeg();
  const scan = whole.indexOf(Buffer.from([0xff, 0xda]));
  assert.equal(failure(Buffer.concat([whole.subarray(0, scan), Buffer.from([0xff, 0xd9])])), "damaged_image");
});

test("other formats and empty input are not JPEGs", () => {
  assert.equal(failure(Buffer.alloc(0)), "not_a_jpeg");
  assert.equal(failure(Buffer.from("89504e470d0a1a0a", "hex")), "not_a_jpeg");
});

test("a picture cut off at any byte is refused", () => {
  const whole = makeJpeg({ segments: [exif("MM", [ORIENTATION])] });
  for (let length = 0; length < whole.length; length++) {
    assert.notEqual(failure(whole.subarray(0, length)), "accepted", `cut at ${length}`);
  }
});

test("random damage never crashes the reader", () => {
  const whole = makeJpeg({ segments: [exif("II", [ORIENTATION, GPS], [ORIENTATION])] });
  let seed = 7;
  const random = (limit: number) => (seed = (seed * 48271) % 2147483647) % limit;
  for (let round = 0; round < 5000; round++) {
    const damaged = Buffer.from(whole);
    for (let change = 0; change <= random(4); change++) damaged[random(damaged.length)] = random(256);
    failure(damaged); // Throws only for anything other than a JpegError.
  }
});
