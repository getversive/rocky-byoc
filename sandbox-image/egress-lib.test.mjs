// Tests for the outbound filter's decisions (egress-lib.mjs). Run with: node --test sandbox-image/
import assert from 'node:assert/strict';
import { describe, it } from 'node:test';
import { canonicalIp, decide, dnsReply, dnsVerdict, DNS_NXDOMAIN, findClientSocket, isPrivateAddress, loadPolicy, MAX_PEEK_BYTES, normalizeHost, parseDnsQuery, parseHttpHost, parsePasswd, parseProcNetTcp, parseResolvConf, parseTlsSni } from './egress-lib.mjs';

const u16 = (n) => [(n >> 8) & 255, n & 255];
const u24 = (n) => [(n >> 16) & 255, (n >> 8) & 255, n & 255];

/** A ClientHello as a browser sends it, with `serverName` in the server_name extension (none when null). */
function clientHello(serverName, { nameType = 0, extraExtensionBytes = 0 } = {}) {
  const exts = [];
  // A grease-like unknown extension first, so the parser has to walk past it.
  exts.push(...u16(0x0a0a), ...u16(1), 0);
  if (serverName !== null) {
    const name = [...Buffer.from(serverName, 'latin1')];
    const entry = [nameType, ...u16(name.length), ...name];
    exts.push(...u16(0x0000), ...u16(entry.length + 2), ...u16(entry.length), ...entry);
  }
  if (extraExtensionBytes) exts.push(...u16(0x0029), ...u16(extraExtensionBytes), ...new Array(extraExtensionBytes).fill(7));
  const body = [3, 3, ...new Array(32).fill(1), 32, ...new Array(32).fill(2), ...u16(4), 0x13, 0x01, 0x13, 0x02, 1, 0, ...u16(exts.length), ...exts];
  return Buffer.from([1, ...u24(body.length), ...body]);
}

/** The handshake bytes in TLS records of at most `max` bytes each. */
function records(handshake, max = 16384) {
  const out = [];
  for (let i = 0; i < handshake.length; i += max) {
    const part = handshake.subarray(i, i + max);
    out.push(Buffer.from([0x16, 3, 1, ...u16(part.length)]), part);
  }
  return Buffer.concat(out);
}

describe('the TLS server name', () => {
  it('reads it from a ClientHello, lowercased, past other extensions', () => {
    assert.equal(parseTlsSni(records(clientHello('Api.GitHub.com'))), 'api.github.com');
    assert.equal(parseTlsSni(records(clientHello('registry.npmjs.org.'))), 'registry.npmjs.org');
  });

  it('asks for more bytes until the ClientHello is whole, and reads one split over records', () => {
    const whole = records(clientHello('pypi.org'));
    for (const n of [0, 1, 4, 5, 6, 20, whole.length - 1]) assert.equal(parseTlsSni(whole.subarray(0, n)), 'incomplete', `prefix ${n}`);
    assert.equal(parseTlsSni(records(clientHello('files.pythonhosted.org', { extraExtensionBytes: 3000 }), 1000)), 'files.pythonhosted.org');
  });

  it('has no host for a ClientHello without a server name, an address as a name, or bytes that are not TLS', () => {
    assert.equal(parseTlsSni(records(clientHello(null))), null);
    assert.equal(parseTlsSni(records(clientHello('140.82.112.3'))), null);
    assert.equal(parseTlsSni(records(clientHello('example.com', { nameType: 1 }))), null);
    assert.equal(parseTlsSni(Buffer.from('GET / HTTP/1.1\r\n')), null);
    assert.equal(parseTlsSni(Buffer.from([0x16, 3, 1, 0, 0])), null);
    assert.equal(parseTlsSni(Buffer.from([0x16, 3, 1, 0, 8, 2, 0, 0, 4, 3, 3, 0, 0])), null); // a ServerHello
  });

  it('gives up on a client that sends too much without a server name', () => {
    const big = Buffer.concat([Buffer.from([0x16, 3, 1, 0x40, 0x00]), Buffer.alloc(MAX_PEEK_BYTES)]);
    assert.equal(parseTlsSni(big), null);
  });
});

describe('the HTTP Host', () => {
  it('reads it without the port, and an IPv6 literal without brackets', () => {
    assert.equal(parseHttpHost(Buffer.from('GET /simple/ HTTP/1.1\r\nUser-Agent: pip\r\nHost: PyPI.org:80\r\nAccept: */*\r\n\r\n')), 'pypi.org');
    assert.equal(parseHttpHost(Buffer.from('GET / HTTP/1.0\r\nhost: [::1]:80\r\n\r\n')), '::1');
  });

  it('decides as soon as the Host line is whole, and waits for more before', () => {
    assert.equal(parseHttpHost(Buffer.from('GET / HT')), 'incomplete');
    assert.equal(parseHttpHost(Buffer.from('GET / HTTP/1.1\r\nUser-Agent: x\r\n')), 'incomplete');
    assert.equal(parseHttpHost(Buffer.from('GET / HTTP/1.1\r\nHost: nodejs.or')), 'incomplete');
    assert.equal(parseHttpHost(Buffer.from('GET / HTTP/1.1\r\nHost: nodejs.org\r\nX')), 'nodejs.org');
  });

  it('refuses a request without a Host, with two, or bytes that are not HTTP/1', () => {
    assert.equal(parseHttpHost(Buffer.from('GET / HTTP/1.1\r\nAccept: */*\r\n\r\n')), null);
    assert.equal(parseHttpHost(Buffer.from('GET / HTTP/1.1\r\nHost: pypi.org\r\nHost: evil.example\r\n\r\n')), null);
    assert.equal(parseHttpHost(Buffer.from([0x16, 3, 1, 2, 0])), null);
    assert.equal(parseHttpHost(Buffer.from('SSH-2.0-OpenSSH_9.6\r\n')), null);
    assert.equal(parseHttpHost(Buffer.from('GET / HTTP/1.1\r\nHost: not a host\r\n\r\n')), null);
  });
});

describe('the allowlist', () => {
  const rules = loadPolicy(
    JSON.stringify({
      version: 1,
      rules: [
        { domain: 'secret.github.com', action: 'deny' },
        { domain: '*.github.com', action: 'allow' },
        { domain: 'pypi.org', action: 'allow' },
        { domain: '*.githubusercontent.com', action: 'allow' },
        { domain: '203.0.113.7', action: 'allow' },
      ],
    }),
  ).rules;

  it('matches exact hosts and every subdomain of a wildcard, not its apex, whatever the case', () => {
    assert.equal(decide('pypi.org', rules).allow, true);
    assert.equal(decide('PyPI.ORG.', rules).allow, true);
    assert.equal(decide('pypi.org:443', rules).allow, true);
    assert.equal(decide('www.pypi.org', rules).allow, false);
    assert.equal(decide('api.github.com', rules).allow, true);
    assert.equal(decide('a.b.github.com', rules).allow, true);
    assert.equal(decide('github.com', rules).allow, false);
    assert.equal(decide('evilgithub.com', rules).allow, false);
    assert.equal(decide('github.com.evil.example', rules).allow, false);
    assert.equal(decide('objects.githubusercontent.com', rules).allow, true);
  });

  it('lets the first matching rule decide, and refuses what no rule matches', () => {
    assert.deepEqual(decide('secret.github.com', rules), { allow: false, rule: 'secret.github.com', reason: 'denied by secret.github.com' });
    assert.equal(decide('example.com', rules).reason, 'not on the allowlist');
    assert.equal(decide(null, rules).reason, 'no host name');
  });

  it('refuses an address unless a rule names it exactly; a wildcard never matches one', () => {
    assert.equal(decide('140.82.112.3', rules).allow, false);
    assert.equal(decide('203.0.113.7', rules).allow, true);
    assert.equal(decide('1.github.com', rules).allow, true);
    assert.equal(decide('::1', rules).allow, false);
  });

  it('loads only a policy it can enforce exactly', () => {
    assert.throws(() => loadPolicy('{"version":1,"rules":[{"include":"defaults"}]}'), /not \{ domain, action \}/);
    assert.throws(() => loadPolicy('{"version":1,"rules":[{"domain":"pypi.org","action":"maybe"}]}'), /not \{ domain, action \}/);
    assert.throws(() => loadPolicy('{"version":1,"rules":[{"domain":"*.10.0.0.1","action":"allow"}]}'), /cannot match/);
    assert.throws(() => loadPolicy('{"version":2,"rules":[]}'), /version 1/);
    assert.throws(() => loadPolicy('not json'));
    assert.deepEqual(loadPolicy('{"version":1,"rules":[{"domain":"*.Example.ORG.","action":"allow"}]}').rules, [{ domain: '*.example.org', action: 'allow' }]);
  });

  it('normalizes hosts and refuses malformed ones', () => {
    assert.equal(normalizeHost(' GitHub.com. '), 'github.com');
    assert.equal(normalizeHost('[2606:4700::1]:443'), '2606:4700::1');
    assert.equal(normalizeHost('pypi.org:99999x'), null);
    assert.equal(normalizeHost('a..b'), null);
    assert.equal(normalizeHost('-bad.example'), null);
  });
});

describe('private addresses', () => {
  it('are never the upstream of an allowed name', () => {
    for (const ip of ['10.1.2.3', '172.16.0.1', '172.31.255.255', '192.168.1.1', '127.0.0.1', '169.254.169.254', '100.64.0.1', '0.0.0.0', '::1', '::', 'fdaa::3', 'fdaa:0:1:a7b::2', 'fe80::1', '::ffff:10.0.0.1', '::ffff:127.0.0.1', 'ff02::1']) assert.equal(isPrivateAddress(ip), true, ip);
    for (const ip of ['140.82.112.3', '172.32.0.1', '151.101.0.223', '2606:4700::6810:84e5', '::ffff:140.82.112.3']) assert.equal(isPrivateAddress(ip), false, ip);
    assert.equal(isPrivateAddress('not an ip'), true);
  });
});

describe('who connected', () => {
  const tcp = [
    '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode',
    '   0: 0100007F:3C6B 00000000:0000 0A 00000000:00000000 00:00000000 00000000   999        0 1 1 0000000000000000 100 0 0 10 0',
    '   1: 0213A8C0:D431 22708C8C:01BB 02 00000001:00000000 01:00000064 00000000  1001        0 2 1 0000000000000000 100 0 0 10 0',
  ].join('\n');
  const tcp6 = [
    '  sl  local_address                         remote_address                        st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode',
    '   0: 00000000000000000000000001000000:9A7C 0000000000000000FFFF0000032000C0:01BB 01 00000000:00000000 00:00000000 00000000  1002        0 3 1 0000000000000000 20 4 30 10 -1',
  ].join('\n');

  it('reads the kernel socket tables, IPv4 and IPv6, with their owners', () => {
    const s = parseProcNetTcp(tcp);
    assert.deepEqual(s[1], { localIp: '192.168.19.2', localPort: 0xd431, remoteIp: '140.140.112.34', remotePort: 443, state: '02', uid: 1001 });
    const s6 = parseProcNetTcp(tcp6);
    assert.deepEqual(s6[0], { localIp: canonicalIp('::1'), localPort: 0x9a7c, remoteIp: '192.0.32.3', remotePort: 443, state: '01', uid: 1002 });
  });

  it('finds the client of a redirected connection by the address and port the proxy sees', () => {
    const sockets = [...parseProcNetTcp(tcp), ...parseProcNetTcp(tcp6)];
    assert.equal(findClientSocket(sockets, '192.168.19.2', 0xd431)?.uid, 1001);
    assert.equal(findClientSocket(sockets, '::ffff:192.168.19.2', 0xd431)?.remotePort, 443);
    assert.equal(findClientSocket(sockets, '::1', 0x9a7c)?.uid, 1002);
    assert.equal(findClientSocket(sockets, '10.0.0.9', 1), null);
    // A client that already closed leaves an entry the kernel reports as root's (FIN_WAIT2, TIME_WAIT): not blamed.
    const closed = parseProcNetTcp(`${tcp.split('\n')[0]}\n   2: 0213A8C0:D432 22708C8C:01BB 06 00000000:00000000 03:00001770 00000000     0        0 0 3 0000000000000000\n   3: 0213A8C0:D433 22708C8C:01BB 05 00000000:00000000 00:00000000 00000000     0        0 0 1 0000000000000000`);
    assert.equal(findClientSocket(closed, '192.168.19.2', 0xd432), null);
    assert.equal(findClientSocket(closed, '192.168.19.2', 0xd433), null);
  });

  it('names users from /etc/passwd', () => {
    const users = parsePasswd('root:x:0:0:root:/root:/bin/bash\nsprite:x:1000:1000::/home/sprite:/bin/bash\nrocky-session:x:1001:1001::/home/rocky-session:/bin/bash\n');
    assert.equal(users.get(1001), 'rocky-session');
    assert.equal(users.get(0), 'root');
  });
});

/** A DNS query for `name` (type A unless given), recursion desired, as a stub resolver sends it. */
function dnsQuery(name, { id = 0x1234, type = 1, flags = 0x0100, questions = 1, extra = [] } = {}) {
  const labels = name ? name.split('.').flatMap((l) => [l.length, ...Buffer.from(l, 'latin1')]) : [];
  return Buffer.from([...u16(id), ...u16(flags), ...u16(questions), 0, 0, 0, 0, ...u16(extra.length ? 1 : 0), ...labels, 0, ...u16(type), 0, 1, ...extra]);
}

describe('the resolver', () => {
  const rules = loadPolicy(JSON.stringify({ version: 1, rules: [{ domain: 'api.github.com', action: 'allow' }, { domain: '*.githubusercontent.com', action: 'allow' }] })).rules;

  it("reads the machine's nameservers, Fly's IPv6 one included", () => {
    assert.deepEqual(parseResolvConf('# fly\nnameserver fdaa::3\nnameserver 10.0.0.2\noptions ndots:0\nnameserver fe80::1%eth0\nnameserver not-an-ip\n'), ['fdaa::3', '10.0.0.2', 'fe80::1']);
    assert.deepEqual(parseResolvConf(''), []);
  });

  it('reads the one question of a query, lowercased, whatever follows it (an EDNS record)', () => {
    const q = parseDnsQuery(dnsQuery('API.GitHub.com', { type: 28, extra: [0, 0, 41, 16, 0, 0, 0, 0, 0, 0, 0] }));
    assert.deepEqual({ ...q, questionEnd: undefined }, { id: 0x1234, rd: true, name: 'api.github.com', type: 28, questionEnd: undefined });
    assert.equal(q.questionEnd, 12 + 16 + 4);
  });

  it('refuses to read what is not a standard query with one question', () => {
    assert.equal(parseDnsQuery(dnsQuery('api.github.com', { flags: 0x8180 })), null); // a response
    assert.equal(parseDnsQuery(dnsQuery('api.github.com', { flags: 0x2800 })), null); // an UPDATE
    assert.equal(parseDnsQuery(dnsQuery('api.github.com', { questions: 2 })), null);
    assert.equal(parseDnsQuery(Buffer.from([0x12, 0x34, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0xc0, 12, 0, 1, 0, 1])), null); // a pointer
    assert.equal(parseDnsQuery(dnsQuery('api.github.com').subarray(0, 20)), null); // cut short
    assert.equal(parseDnsQuery(Buffer.from('not dns at all')), null);
    assert.equal(parseDnsQuery(dnsQuery(`${'a'.repeat(63)}.${'b'.repeat(63)}.${'c'.repeat(63)}.${'d'.repeat(63)}`)), null); // over 253
  });

  it('answers only names the allowlist allows; every other name, internal ones included, never leaves the machine', () => {
    assert.equal(dnsVerdict('api.github.com', rules).allow, true);
    assert.equal(dnsVerdict('objects.githubusercontent.com', rules).allow, true);
    for (const name of ['github.com', 'githubusercontent.com', '_api.internal', 'rocky-sandboxes.internal', 'exfil-c2VjcmV0.attacker.example', 'localhost', '']) assert.equal(dnsVerdict(name, rules).allow, false, name);
  });

  it('refuses with a reply of its own: the same id and question, NXDOMAIN, recursion as asked, no records', () => {
    const query = dnsQuery('example.com', { id: 0xbeef });
    const reply = dnsReply(query, parseDnsQuery(query), DNS_NXDOMAIN);
    assert.equal(reply.readUInt16BE(0), 0xbeef);
    assert.equal(reply.readUInt16BE(2), 0x8183);
    assert.deepEqual([reply.readUInt16BE(4), reply.readUInt16BE(6), reply.readUInt16BE(8), reply.readUInt16BE(10)], [1, 0, 0, 0]);
    assert.deepEqual(reply.subarray(12), query.subarray(12));
  });
});
