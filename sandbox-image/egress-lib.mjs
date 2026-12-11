// The parts of Rocky's outbound filter (egress-proxy.mjs) that decide, with no I/O: the host a client asks for (the
// TLS server name, the HTTP Host header, or the name in a DNS query), whether the machine's allowlist lets it through,
// which addresses are private, and which local user a redirected connection came from (from the sandbox namespace's
// /proc/net/tcp). No dependencies beyond Node.
import { isIP } from 'node:net';

/** How much a client may send before its host name, at most; a client that sends more without one is refused. */
export const MAX_PEEK_BYTES = 16 * 1024;

const HOST_NAME = /^(?=.{1,253}$)(?:[a-z0-9_](?:[a-z0-9_-]{0,61}[a-z0-9])?\.)*[a-z0-9_](?:[a-z0-9_-]{0,61}[a-z0-9])?$/;

/** A host as the allowlist compares it: lowercase, no trailing dot, no port, no IPv6 brackets; null when malformed. */
export function normalizeHost(raw) {
  if (typeof raw !== 'string') return null;
  let h = raw.trim().toLowerCase();
  if (h.startsWith('[')) {
    const end = h.indexOf(']');
    if (end < 0) return null;
    h = h.slice(1, end);
    return isIP(h) === 6 ? h : null;
  }
  if (isIP(h) === 6) return h;
  const colon = h.lastIndexOf(':');
  if (colon >= 0) {
    if (!/^\d{1,5}$/.test(h.slice(colon + 1))) return null;
    h = h.slice(0, colon);
  }
  h = h.replace(/\.$/, '');
  if (isIP(h) === 4) return h;
  return HOST_NAME.test(h) ? h : null;
}

/**
 * The server name in a TLS ClientHello: the host, `null` when the bytes are not a ClientHello or carry no server
 * name, or `'incomplete'` when more bytes are needed. Handshake records are reassembled, so a ClientHello split over
 * several records (large post-quantum key shares) is read whole.
 */
export function parseTlsSni(buf) {
  const parts = [];
  let have = 0;
  let off = 0;
  for (;;) {
    if (buf.length < off + 5) return buf.length >= MAX_PEEK_BYTES ? null : 'incomplete';
    if (buf[off] !== 0x16 || buf[off + 1] !== 0x03) return null;
    const len = buf.readUInt16BE(off + 3);
    if (len === 0 || len > 18432) return null;
    if (buf.length < off + 5 + len) return buf.length >= MAX_PEEK_BYTES ? null : 'incomplete';
    parts.push(buf.subarray(off + 5, off + 5 + len));
    have += len;
    off += 5 + len;
    const hs = Buffer.concat(parts, have);
    if (hs.length < 4) continue;
    if (hs[0] !== 0x01) return null;
    const msgLen = hs.readUIntBE(1, 3);
    if (hs.length < 4 + msgLen) {
      if (off >= MAX_PEEK_BYTES) return null;
      continue;
    }
    return sniOf(hs.subarray(4, 4 + msgLen));
  }
}

function sniOf(b) {
  let p = 34; // client_version (2) + random (32)
  if (b.length < p + 1) return null;
  p += 1 + b[p]; // session id
  if (b.length < p + 2) return null;
  p += 2 + b.readUInt16BE(p); // cipher suites
  if (b.length < p + 1) return null;
  p += 1 + b[p]; // compression methods
  if (b.length < p + 2) return null; // no extensions: no server name
  const end = Math.min(b.length, p + 2 + b.readUInt16BE(p));
  p += 2;
  while (p + 4 <= end) {
    const type = b.readUInt16BE(p);
    const len = b.readUInt16BE(p + 2);
    p += 4;
    if (p + len > end) return null;
    if (type === 0x0000) {
      if (len < 2) return null;
      const listEnd = Math.min(p + 2 + b.readUInt16BE(p), p + len);
      let q = p + 2;
      while (q + 3 <= listEnd) {
        const nameType = b[q];
        const nameLen = b.readUInt16BE(q + 1);
        q += 3;
        if (q + nameLen > listEnd) return null;
        if (nameType === 0) {
          const host = normalizeHost(b.subarray(q, q + nameLen).toString('latin1'));
          // A server name is a DNS name, never an address (RFC 6066).
          return host && !isIP(host) ? host : null;
        }
        q += nameLen;
      }
      return null;
    }
    p += len;
  }
  return null;
}

const REQUEST_LINE = /^[A-Z]{3,12} \S+ HTTP\/1\.[01]$/;

/**
 * The Host header of an HTTP/1 request: the host, `null` when the bytes are not an HTTP/1 request or the header is
 * missing, repeated, or malformed, or `'incomplete'` when more bytes are needed.
 */
export function parseHttpHost(buf) {
  const text = buf.subarray(0, MAX_PEEK_BYTES).toString('latin1');
  const firstEnd = text.indexOf('\r\n');
  if (firstEnd < 0) {
    if (buf.length >= MAX_PEEK_BYTES) return null;
    // Refuse early what can never become a request line.
    return /^[A-Z]{0,12}( \S*( (H(T(T(P(\/(1(\.[01]?)?)?)?)?)?)?)?)?)?$/.test(text) ? 'incomplete' : null;
  }
  if (!REQUEST_LINE.test(text.slice(0, firstEnd))) return null;
  const headEnd = text.indexOf('\r\n\r\n');
  const head = headEnd >= 0 ? text.slice(firstEnd + 2, headEnd) : text.slice(firstEnd + 2);
  const lines = head.split('\r\n');
  if (headEnd < 0) lines.pop(); // the last line may still be arriving
  let host = null;
  for (const line of lines) {
    const m = /^host:[ \t]*(.*?)[ \t]*$/i.exec(line);
    if (!m) continue;
    if (host !== null) return null; // two Host headers: refuse rather than guess
    host = normalizeHost(m[1]);
    if (!host) return null;
  }
  if (host !== null) return host;
  if (headEnd >= 0 || buf.length >= MAX_PEEK_BYTES) return null;
  return 'incomplete';
}

/**
 * The allowlist's answer for a host: the first rule whose domain matches decides; no match is a refusal. `*.d`
 * matches every subdomain of `d` at any depth, not `d` itself. An address matches only a rule naming that address.
 */
export function decide(host, rules) {
  const h = host ? normalizeHost(host) : null;
  if (!h) return { allow: false, reason: 'no host name' };
  const ip = isIP(h) !== 0;
  for (const rule of rules) {
    const d = rule.domain;
    const hit = d.startsWith('*.') ? !ip && h.length > d.length - 1 && h.endsWith(d.slice(1)) : d === h;
    if (hit) return rule.action === 'allow' ? { allow: true, rule: d, reason: 'allowed' } : { allow: false, rule: d, reason: `denied by ${d}` };
  }
  return { allow: false, reason: ip ? 'an address, not a host name on the allowlist' : 'not on the allowlist' };
}

/** The machine's allowlist file, checked: it throws on anything the proxy could not enforce exactly. */
export function loadPolicy(text) {
  const p = JSON.parse(text);
  if (!p || p.version !== 1 || !Array.isArray(p.rules)) throw new Error('the allowlist is not a version 1 policy');
  const rules = p.rules.map((r, i) => {
    if (!r || (r.action !== 'allow' && r.action !== 'deny') || typeof r.domain !== 'string') throw new Error(`rule ${i} is not { domain, action }`);
    const wild = r.domain.startsWith('*.');
    const host = normalizeHost(wild ? r.domain.slice(2) : r.domain);
    if (!host || (wild && isIP(host))) throw new Error(`rule ${i} has a domain the proxy cannot match: ${r.domain}`);
    return { domain: wild ? `*.${host}` : host, action: r.action };
  });
  return { version: 1, rules };
}

function v4Number(ip) {
  return ip.split('.').reduce((n, part) => n * 256 + Number(part), 0);
}

const V4_PRIVATE = [
  ['0.0.0.0', 8],
  ['10.0.0.0', 8],
  ['100.64.0.0', 10],
  ['127.0.0.0', 8],
  ['169.254.0.0', 16],
  ['172.16.0.0', 12],
  ['192.0.0.0', 24],
  ['192.168.0.0', 16],
  ['198.18.0.0', 15],
  ['224.0.0.0', 4],
  ['240.0.0.0', 4],
].map(([base, bits]) => [v4Number(base), bits]);

/** Whether an address is not on the public internet (loopback, private, link-local, Fly's private fdaa::/16, ...). */
export function isPrivateAddress(ip) {
  const family = isIP(ip);
  if (family === 4) {
    const n = v4Number(ip);
    return V4_PRIVATE.some(([base, bits]) => Math.floor(n / 2 ** (32 - bits)) === Math.floor(base / 2 ** (32 - bits)));
  }
  if (family !== 6) return true;
  const full = expandIpv6(ip);
  if (full.startsWith('0000:0000:0000:0000:0000:ffff:')) {
    const tail = full.slice(30).replace(':', '');
    return isPrivateAddress([0, 2, 4, 6].map((i) => parseInt(tail.slice(i, i + 2), 16)).join('.'));
  }
  const first = parseInt(full.slice(0, 4), 16);
  if (full === '0000:0000:0000:0000:0000:0000:0000:0000' || full === '0000:0000:0000:0000:0000:0000:0000:0001') return true;
  if ((first & 0xfe00) === 0xfc00) return true; // fc00::/7, unique local (Fly's 6PN is fdaa::/16)
  if ((first & 0xffc0) === 0xfe80) return true; // fe80::/10, link-local
  if ((first & 0xff00) === 0xff00) return true; // multicast
  return false;
}

/** An IPv6 address written out in full (8 groups of 4 hex digits), or with a v4 tail converted to hex. */
export function expandIpv6(ip) {
  let s = ip.toLowerCase();
  const v4 = /(\d+\.\d+\.\d+\.\d+)$/.exec(s);
  if (v4) {
    const n = v4[1].split('.').map(Number);
    s = s.slice(0, -v4[1].length) + `${((n[0] << 8) | n[1]).toString(16)}:${((n[2] << 8) | n[3]).toString(16)}`;
  }
  const [head, tail] = s.split('::');
  const a = head ? head.split(':') : [];
  const b = tail !== undefined ? (tail ? tail.split(':') : []) : [];
  const fill = tail !== undefined ? new Array(8 - a.length - b.length).fill('0') : [];
  return [...a, ...fill, ...b].map((g) => g.padStart(4, '0')).join(':');
}

/** An address in one comparable form: IPv4 dotted, IPv6 expanded, and an IPv4-mapped IPv6 address as its IPv4. */
export function canonicalIp(ip) {
  if (isIP(ip) === 4) return ip;
  const full = expandIpv6(ip);
  if (full.startsWith('0000:0000:0000:0000:0000:ffff:')) {
    const tail = full.slice(30).replace(':', '');
    return [0, 2, 4, 6].map((i) => parseInt(tail.slice(i, i + 2), 16)).join('.');
  }
  return full;
}

function hexV4(h) {
  const n = parseInt(h, 16);
  return [n & 255, (n >>> 8) & 255, (n >>> 16) & 255, (n >>> 24) & 255].join('.');
}

function hexV6(h) {
  const words = [];
  for (let i = 0; i < 32; i += 8) words.push(h.slice(i, i + 8).match(/../g).reverse().join(''));
  return canonicalIp(words.join('').match(/..../g).join(':'));
}

/** The sockets in /proc/net/tcp or /proc/net/tcp6, with their owners' uids. */
export function parseProcNetTcp(text) {
  const out = [];
  for (const line of text.split('\n').slice(1)) {
    const f = line.trim().split(/\s+/);
    if (f.length < 8) continue;
    const [lip, lport] = f[1].split(':');
    const [rip, rport] = f[2].split(':');
    if (!lip || !lport || !rip || !rport) continue;
    const v6 = lip.length === 32;
    out.push({ localIp: v6 ? hexV6(lip) : hexV4(lip), localPort: parseInt(lport, 16), remoteIp: v6 ? hexV6(rip) : hexV4(rip), remotePort: parseInt(rport, 16), state: f[3].toUpperCase(), uid: Number(f[7]) });
  }
  return out;
}

/**
 * The states of a client socket whose process still holds it. Once the process lets go (FIN_WAIT, TIME_WAIT, ...)
 * the kernel reports the socket as root's, which would blame the wrong user.
 */
const LIVE_CLIENT = new Set(['01', '02', '08']); // ESTABLISHED, SYN_SENT, CLOSE_WAIT

/**
 * The client side of a redirected connection: the socket whose local end is the address the proxy sees connecting
 * (its remote end is where the client meant to go, before the redirect). A client that already closed is not found.
 */
export function findClientSocket(sockets, clientIp, clientPort) {
  const ip = canonicalIp(clientIp);
  const live = sockets.filter((s) => s.localPort === clientPort && LIVE_CLIENT.has(s.state));
  return live.find((s) => s.localIp === ip) ?? null;
}

/** uid → user name, from /etc/passwd. */
export function parsePasswd(text) {
  const users = new Map();
  for (const line of text.split('\n')) {
    const f = line.split(':');
    if (f.length >= 3 && /^\d+$/.test(f[2])) users.set(Number(f[2]), f[0]);
  }
  return users;
}

/** The nameservers a resolv.conf names, in order (a zone index such as `%eth0` dropped). */
export function parseResolvConf(text) {
  const out = [];
  for (const line of text.split('\n')) {
    const m = /^\s*nameserver\s+(\S+)/.exec(line);
    if (!m) continue;
    const address = m[1].replace(/%.*$/, '');
    if (isIP(address)) out.push(address);
  }
  return out;
}

/** The DNS header's size, and the largest message the resolver relays. */
const DNS_HEADER = 12;
export const MAX_DNS_MESSAGE = 4096;

/**
 * The one question of a standard DNS query: `{ id, rd, name, type, questionEnd }`, the name lowercased without its
 * trailing dot (`''` for the root). Null when the bytes are not a query (a response, another opcode), carry other than
 * exactly one question, or the name is malformed or compressed (a query never needs a pointer).
 */
export function parseDnsQuery(buf) {
  if (!Buffer.isBuffer(buf) || buf.length < DNS_HEADER + 5 || buf.length > MAX_DNS_MESSAGE) return null;
  const flags = buf.readUInt16BE(2);
  if (flags & 0x8000) return null; // a response
  if ((flags >> 11) & 0xf) return null; // not a standard query
  if (buf.readUInt16BE(4) !== 1) return null;
  const labels = [];
  let p = DNS_HEADER;
  let length = 0;
  for (;;) {
    if (p >= buf.length) return null;
    const n = buf[p];
    if (n === 0) {
      p += 1;
      break;
    }
    if (n & 0xc0) return null;
    if (p + 1 + n > buf.length) return null;
    length += n + 1;
    if (length > 254) return null;
    labels.push(buf.subarray(p + 1, p + 1 + n).toString('latin1').toLowerCase());
    p += 1 + n;
  }
  if (p + 4 > buf.length) return null;
  return { id: buf.readUInt16BE(0), rd: Boolean(flags & 0x0100), name: labels.join('.'), type: buf.readUInt16BE(p), questionEnd: p + 4 };
}

/** RCODEs the resolver answers with itself. */
export const DNS_FORMERR = 1;
export const DNS_SERVFAIL = 2;
export const DNS_NXDOMAIN = 3;

/** A reply to a query with `rcode` and no records: the query's id, its question, recursion desired as asked. */
export function dnsReply(query, parsed, rcode) {
  const header = Buffer.alloc(DNS_HEADER);
  header.writeUInt16BE(parsed.id, 0);
  header.writeUInt16BE(0x8000 | (parsed.rd ? 0x0100 : 0) | 0x0080 | (rcode & 0xf), 2);
  header.writeUInt16BE(1, 4);
  return Buffer.concat([header, query.subarray(DNS_HEADER, parsed.questionEnd)]);
}

/**
 * Whether the resolver passes a query on, by the same allowlist the proxy connects by: only names a rule allows get an
 * answer, so a name nobody allowed is never looked up, and no data leaves in the names a process asks for (beyond the
 * allowed domains' own servers). Everything else is answered NXDOMAIN on the machine.
 */
export function dnsVerdict(name, rules) {
  if (!name) return { allow: false, reason: 'the root' };
  const verdict = decide(name, rules);
  return verdict.allow ? verdict : { allow: false, reason: verdict.reason };
}
