// =============================================================================
// SMS — inbox read in PDU mode, UCS-2 encoding for sending
// =============================================================================
// The inbox is listed in PDU mode (AT+CMGF=0, AT+CMGL=4), one PDU per entry:
//   +CMGL: 4,1,,128
//   07919323505953002414D0D6B23C0F6ABEC5...
// Text mode cannot be read reliably on this firmware. With AT+CSCS="UCS2",
// which send_sms leaves set, it prints the parts of a long message as the
// hex of their GSM septets, a message without a header as UCS-2 hex even
// when it was sent in the 7-bit alphabet, and an alphanumeric sender as
// UCS-2 hex of the decimal codes of its characters; and it drops the user
// data header, so the parts of a long message cannot be told apart. The
// PDU carries all of it: the alphabet (DCS), the sender (GSM 7-bit packed
// when alphanumeric) and the concatenation reference, through which the
// parts are merged into one message that keeps every storage index.
// Sending goes through cgi-bin/send_sms with UCS-2 hex number and text,
// 70 UTF-16 units per part.
// =============================================================================

import type { SmsMessage } from "@/types/sms";

/**
 * Lists every message of the current storage as PDUs, then puts the modem
 * back in text mode, which the classic pages and send_sms work in.
 */
export const SMS_LIST_COMMAND = "AT+CSMS=1;+CNMI=2,1,0,0,0;+CMGF=0;+CMGL=4;+CMGF=1";

/** UCS-2 characters per SMS part. */
export const SMS_PART_LENGTH = 70;

export interface SmsStorageInfo {
  memory: "ME" | "SM";
  used: number;
  total: number;
}

export function parseCpms(output: string): SmsStorageInfo | null {
  const match = output.match(/\+CPMS:\s*"([A-Z]{2})",(\d+),(\d+)/);
  if (!match) return null;
  return {
    memory: match[1] === "SM" ? "SM" : "ME",
    used: Number.parseInt(match[2], 10),
    total: Number.parseInt(match[3], 10),
  };
}

function hexBytes(hex: string): Uint8Array {
  return new Uint8Array((hex.match(/.{1,2}/g) ?? []).map((b) => Number.parseInt(b, 16)));
}

/** GSM 03.38 default alphabet, indexed by septet. */
const GSM_BASIC =
  "@£$¥èéùìòÇ\nØø\rÅåΔ_ΦΓΛΩΠΨΣΘΞ\u001bÆæßÉ !\"#¤%&'()*+,-./0123456789:;<=>?" +
  "¡ABCDEFGHIJKLMNOPQRSTUVWXYZÄÖÑÜ§¿abcdefghijklmnopqrstuvwxyzäöñüà";

/** Extension table, reached through the 0x1B escape. */
const GSM_EXTENSION: Record<number, string> = {
  0x0a: "\f", 0x14: "^", 0x28: "{", 0x29: "}", 0x2f: "\\",
  0x3c: "[", 0x3d: "~", 0x3e: "]", 0x40: "|", 0x65: "€",
};

/** The first `count` septets packed in `bytes`, least significant first. */
function unpackSeptets(bytes: Uint8Array, count: number): number[] {
  const septets: number[] = [];
  for (let i = 0; i < count; i++) {
    const bit = i * 7;
    const shift = bit & 7;
    let value = (bytes[bit >> 3] ?? 0) >> shift;
    if (shift > 1) value |= (bytes[(bit >> 3) + 1] ?? 0) << (8 - shift);
    septets.push(value & 0x7f);
  }
  return septets;
}

function gsmText(septets: number[]): string {
  let text = "";
  for (let i = 0; i < septets.length; i++) {
    if (septets[i] !== 0x1b) {
      text += GSM_BASIC[septets[i]];
    } else if (i + 1 < septets.length) {
      // An escape the table does not know falls back to the basic character.
      const next = septets[++i];
      text += GSM_EXTENSION[next] ?? GSM_BASIC[next];
    }
  }
  return text;
}

/** Two digits per octet, low nibble first, as in addresses and timestamps. */
function swappedBcd(octet: number): number {
  return (octet & 0x0f) * 10 + (octet >> 4);
}

/**
 * TP-OA / TP-DA: `digits` useful semi-octets; GSM 7-bit packed when the
 * type of number is alphanumeric ("Very Mobile"), semi-octets otherwise.
 */
function decodeAddress(digits: number, toa: number, bytes: Uint8Array): string {
  const type = toa & 0x70;
  if (type === 0x50) return gsmText(unpackSeptets(bytes, Math.floor((digits * 4) / 7))).trim();
  let number = "";
  for (const octet of bytes) {
    for (const nibble of [octet & 0x0f, octet >> 4]) {
      if (number.length < digits) number += "0123456789*#abc"[nibble] ?? "";
    }
  }
  return type === 0x10 ? `+${number}` : number;
}

/**
 * TP-SCTS as the "MM/DD/YY HH:MM:SS" the inbox expects, and in seconds to
 * compare the arrival of two parts (the time zone left out of both).
 */
function decodeTimestamp(bytes: Uint8Array): { text: string; seconds: number } {
  const [year, month, day, hour, minute, second] = Array.from(bytes.subarray(0, 6), swappedBcd);
  const two = (n: number) => String(n).padStart(2, "0");
  return {
    text: `${two(month)}/${two(day)}/${two(year)} ${two(hour)}:${two(minute)}:${two(second)}`,
    seconds: Date.UTC(2000 + year, month - 1, day, hour, minute, second) / 1000,
  };
}

/** Alphabet of the user data, from TP-DCS (3GPP TS 23.038, chapter 4). */
function alphabet(dcs: number): "gsm" | "8bit" | "ucs2" {
  if ((dcs & 0x80) === 0) {
    // General data coding and automatic deletion groups.
    const bits = (dcs >> 2) & 0x03;
    return bits === 2 ? "ucs2" : bits === 1 ? "8bit" : "gsm";
  }
  if ((dcs & 0xf0) === 0xf0) return dcs & 0x04 ? "8bit" : "gsm";
  if ((dcs & 0xf0) === 0xe0) return "ucs2";
  return "gsm";
}

interface SmsPart {
  index: number;
  sender: string;
  timestamp: string;
  /** Arrival in seconds, null for a stored outgoing message (no TP-SCTS). */
  seconds: number | null;
  text: string;
  /** Concatenation reference, part count and part number (1-based). */
  concat?: { reference: number; total: number; part: number };
}

/** An SMS-DELIVER (received) or SMS-SUBMIT (stored outgoing) TPDU. */
function decodePdu(index: number, hex: string): SmsPart | null {
  const pdu = hexBytes(hex);
  let p = 1 + pdu[0]; // SMSC address
  const first = pdu[p++];
  const type = first & 0x03;
  if (type === 1) p++; // TP-MR
  else if (type !== 0) return null;
  const digits = pdu[p++];
  const toa = pdu[p++];
  const addressLength = Math.ceil(digits / 2);
  const sender = decodeAddress(digits, toa, pdu.subarray(p, p + addressLength));
  p += addressLength + 1; // TP-PID
  const dcs = pdu[p++];
  let timestamp = "";
  let seconds: number | null = null;
  if (type === 0) {
    ({ text: timestamp, seconds } = decodeTimestamp(pdu.subarray(p, p + 7)));
    p += 7;
  } else {
    // TP-VP: absent, relative (one octet), or enhanced/absolute (seven).
    const vpf = (first >> 3) & 0x03;
    p += vpf === 0 ? 0 : vpf === 2 ? 1 : 7;
  }
  const udl = pdu[p++];
  if (udl === undefined || p > pdu.length) return null;
  const ud = pdu.subarray(p);
  const kind = alphabet(dcs);
  // UDL counts septets for the GSM alphabet, octets otherwise, the header
  // included: an entry shorter than it says is cut, not padded.
  if (ud.length < (kind === "gsm" ? Math.ceil((udl * 7) / 8) : udl)) return null;

  let headerLength = 0;
  let concat: SmsPart["concat"];
  if (first & 0x40) {
    headerLength = ud.length > 0 ? ud[0] + 1 : 0;
    const headerUnits = kind === "gsm" ? Math.ceil((headerLength * 8) / 7) : headerLength;
    if (headerLength === 0 || headerLength > ud.length || headerUnits > udl) return null;
    for (let i = 1; i + 1 < headerLength; i += 2 + ud[i + 1]) {
      const iei = ud[i];
      const data = ud.subarray(i + 2, i + 2 + ud[i + 1]);
      if (iei === 0x00 && data.length === 3) {
        concat = { reference: data[0], total: data[1], part: data[2] };
      } else if (iei === 0x08 && data.length === 4) {
        concat = { reference: (data[0] << 8) | data[1], total: data[2], part: data[3] };
      }
    }
  }

  let text: string;
  if (kind === "gsm") {
    // UDL counts septets, the header included and padded to a septet.
    const skip = Math.ceil((headerLength * 8) / 7);
    text = gsmText(unpackSeptets(ud, udl).slice(skip));
  } else {
    const body = ud.subarray(headerLength, udl);
    // 8-bit data has no defined text encoding: one character per octet, so
    // no byte is lost.
    text = kind === "ucs2" ? new TextDecoder("utf-16be").decode(body) : String.fromCharCode(...body);
  }
  if (concat && (concat.total < 2 || concat.part < 1 || concat.part > concat.total)) {
    concat = undefined;
  }
  return { index, sender, timestamp, seconds, text, concat };
}

/**
 * Parts of one received message arrive within seconds of each other; a part
 * with the same sender and reference further apart belongs to another
 * message (a reference reused while the storage kept a part of an older
 * one). Stored outgoing parts carry no time: theirs are consecutive slots.
 */
const PART_WINDOW_SECONDS = 3600;

interface PartGroup {
  parts: Map<number, SmsPart>;
  total: number;
}

/**
 * How far `part` is from the nearest part of `group`: in seconds for
 * received parts, in storage slots for outgoing ones; Infinity when it is
 * too far to belong to the same message.
 */
function distance(group: PartGroup, part: SmsPart): number {
  let nearest = Infinity;
  for (const other of group.parts.values()) {
    nearest = Math.min(
      nearest,
      part.seconds !== null && other.seconds !== null
        ? Math.abs(other.seconds - part.seconds)
        : Math.abs(other.index - part.index),
    );
  }
  const limit = part.seconds !== null ? PART_WINDOW_SECONDS : group.total - 1;
  return nearest <= limit ? nearest : Infinity;
}

/**
 * One message per entry, the parts of a long message merged in order (a
 * part missing from storage shows as "…"), each with all its indexes. A
 * part joins the nearest message in its direction with its sender,
 * reference and part count that lacks its number (see distance()).
 */
export function parseSmsList(output: string, storage: "ME" | "SM"): SmsMessage[] {
  const entry = /^\s*\+CMGL:\s*(\d+),\d+,(?:"[^"]*")?,\d+[ \t]*\r?\n\s*([0-9A-Fa-f]+)/gm;
  const messages: SmsMessage[] = [];
  const byKey = new Map<string, PartGroup[]>();
  const groups: PartGroup[] = [];
  let match: RegExpExecArray | null;
  while ((match = entry.exec(output)) !== null) {
    const part = decodePdu(Number.parseInt(match[1], 10), match[2]);
    if (!part) continue;
    if (!part.concat) {
      groups.push({ parts: new Map([[1, part]]), total: 1 });
      continue;
    }
    const { reference, total, part: number } = part.concat;
    const key = `${part.seconds === null ? "out" : "in"}|${part.sender}|${reference}|${total}`;
    const candidates = byKey.get(key) ?? [];
    let group: PartGroup | undefined;
    let best = Infinity;
    for (const candidate of candidates) {
      if (candidate.parts.has(number)) continue;
      const d = distance(candidate, part);
      if (d < best) {
        group = candidate;
        best = d;
      }
    }
    if (!group) {
      group = { parts: new Map(), total };
      candidates.push(group);
      byKey.set(key, candidates);
      groups.push(group);
    }
    group.parts.set(number, part);
  }
  for (const { parts, total } of groups) {
    const ordered: SmsPart[] = [];
    let content = "";
    let gap = false;
    for (let n = 1; n <= total; n++) {
      const part = parts.get(n);
      if (!part) {
        if (!gap) content += "…";
        gap = true;
        continue;
      }
      gap = false;
      ordered.push(part);
      content += part.text;
    }
    messages.push({
      indexes: ordered.map((part) => part.index),
      sender: ordered[0].sender,
      content,
      timestamp: ordered[0].timestamp,
      storage,
    });
  }
  return messages;
}

export function encodeUcs2(text: string): string {
  let out = "";
  for (let i = 0; i < text.length; i++) {
    out += text.charCodeAt(i).toString(16).toUpperCase().padStart(4, "0");
  }
  return out;
}

/** Spaces removed, leading "+" written as "00". */
export function normalizeNumber(number: string): string {
  const compact = number.replace(/\s+/g, "");
  return compact.startsWith("+") ? `00${compact.slice(1)}` : compact;
}

/**
 * Parts of at most `length` UTF-16 units. A character outside the BMP (an
 * emoji) takes two units and never straddles two parts.
 */
export function splitParts(text: string, length = SMS_PART_LENGTH): string[] {
  const parts: string[] = [];
  let current = "";
  for (const char of text) {
    if (current.length + char.length > length) {
      parts.push(current);
      current = "";
    }
    current += char;
  }
  if (current) parts.push(current);
  return parts;
}
