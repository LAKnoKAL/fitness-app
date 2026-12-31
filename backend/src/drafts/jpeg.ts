/**
 * Reads what the limits and the privacy check need from a JPEG without decoding it: the size, whether it carries
 * a location, and whether anything is appended after the picture.
 */
export interface JpegInfo {
  width: number;
  height: number;
  hasLocation: boolean;
}

export class JpegError extends Error {
  readonly reason: "not_a_jpeg" | "damaged_image" | "unreadable_image_metadata" | "data_after_image";

  constructor(reason: JpegError["reason"]) {
    super(reason);
    this.name = "JpegError";
    this.reason = reason;
  }
}

const MARKER = { startOfImage: 0xd8, endOfImage: 0xd9, startOfScan: 0xda, app1: 0xe1 };
const EXIF_HEADER = Buffer.from("Exif\0\0", "latin1");

export function inspectJpeg(bytes: Buffer): JpegInfo {
  if (bytes.length < 4 || bytes[0] !== 0xff || bytes[1] !== MARKER.startOfImage) throw new JpegError("not_a_jpeg");
  const info: JpegInfo = { width: 0, height: 0, hasLocation: false };
  let hasScan = false;
  let at = 2;
  for (;;) {
    if (bytes[at] !== 0xff) throw new JpegError("damaged_image");
    while (bytes[at] === 0xff) at++; // Any number of fill bytes may precede a marker.
    const marker = bytes[at++];
    if (marker === MARKER.endOfImage) break;
    if (marker === undefined || marker < 0xc0 || (marker >= 0xd0 && marker <= MARKER.startOfImage)) {
      throw new JpegError("damaged_image");
    }
    if (at + 2 > bytes.length) throw new JpegError("damaged_image");
    const end = at + bytes.readUInt16BE(at);
    if (end < at + 2 || end > bytes.length) throw new JpegError("damaged_image");
    const segment = bytes.subarray(at + 2, end);
    if (isStartOfFrame(marker)) {
      if (segment.length < 6 || info.width > 0) throw new JpegError("damaged_image");
      info.height = segment.readUInt16BE(1);
      info.width = segment.readUInt16BE(3);
    } else if (marker === MARKER.app1 && describesLocation(segment)) {
      info.hasLocation = true;
    }
    at = end;
    if (marker === MARKER.startOfScan) {
      hasScan = true;
      at = endOfScan(bytes, at);
    }
  }
  if (info.width === 0 || info.height === 0 || !hasScan) throw new JpegError("damaged_image");
  // Phones append a second picture here (depth, HDR), and that one has its own metadata.
  if (at !== bytes.length) throw new JpegError("data_after_image");
  return info;
}

/** SOF0 to SOF15. C4, C8 and CC share the range but are other segments. */
function isStartOfFrame(marker: number): boolean {
  return marker >= 0xc0 && marker <= 0xcf && marker !== 0xc4 && marker !== 0xc8 && marker !== 0xcc;
}

function endOfScan(bytes: Buffer, from: number): number {
  let at = from;
  for (;;) {
    at = bytes.indexOf(0xff, at);
    const next = at === -1 ? undefined : bytes[at + 1];
    if (next === undefined) throw new JpegError("damaged_image");
    // FF 00 is a data byte, D0 to D7 are restart markers, FF FF is padding. All of them belong to the scan.
    if (next === 0x00 || (next >= 0xd0 && next <= 0xd7)) at += 2;
    else if (next === 0xff) at += 1;
    else return at;
  }
}

function describesLocation(app1: Buffer): boolean {
  if (app1.subarray(0, EXIF_HEADER.length).equals(EXIF_HEADER)) {
    return exifHasGpsDirectory(app1.subarray(EXIF_HEADER.length));
  }
  // XMP is text and repeats the same coordinates.
  return app1.includes("GPSLatitude") || app1.includes("GPSLongitude");
}

const TAG_EXIF_DIRECTORY = 0x8769;
const TAG_GPS_DIRECTORY = 0x8825;

/** Unreadable metadata is an error and never "no location", because the picture is about to leave the house. */
function exifHasGpsDirectory(tiff: Buffer): boolean {
  const byteOrder = tiff.toString("latin1", 0, 2);
  if (byteOrder !== "II" && byteOrder !== "MM") throw new JpegError("unreadable_image_metadata");
  const read = (offset: number, size: 2 | 4): number => {
    if (offset + size > tiff.length) throw new JpegError("unreadable_image_metadata");
    return byteOrder === "II" ? tiff.readUIntLE(offset, size) : tiff.readUIntBE(offset, size);
  };
  if (read(2, 2) !== 42) throw new JpegError("unreadable_image_metadata");

  const visited = new Set<number>();
  const pending = [{ offset: read(4, 4), isMain: true }];
  for (let directory = pending.pop(); directory; directory = pending.pop()) {
    if (directory.offset === 0 || visited.has(directory.offset)) continue;
    visited.add(directory.offset);
    const count = read(directory.offset, 2);
    for (let index = 0; index < count; index++) {
      const entry = directory.offset + 2 + index * 12;
      const tag = read(entry, 2);
      if (tag === TAG_GPS_DIRECTORY) return true;
      if (tag === TAG_EXIF_DIRECTORY) pending.push({ offset: read(entry + 8, 4), isMain: false });
    }
    if (directory.isMain) pending.push({ offset: read(directory.offset + 2 + count * 12, 4), isMain: true });
  }
  return false;
}
