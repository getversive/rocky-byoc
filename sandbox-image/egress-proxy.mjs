#!/usr/bin/env node
// Rocky's outbound filter on a Fly machine. Everything Rocky runs that is not root lives in the sandbox network
// namespace (egress-netns.sh), whose only way out is this proxy on the host end of its veth pair: TCP to port 443 or 80
// from the namespace is redirected here, and so is DNS. For TCP the proxy reads the host the client asks for (the TLS
// server name, or the HTTP Host header) and connects to it only when the machine's allowlist (/etc/rocky/egress.json,
// the rules a sprite's network policy gets) allows it. It never decrypts anything: the client's bytes, ClientHello
// included, go to the upstream unchanged. A name that resolves only to private addresses is refused too, so an allowed
// name cannot be turned into a way into Fly's private network. For DNS it answers NXDOMAIN itself for every name the
// allowlist does not allow, and passes the rest to the machine's resolver, so a name nobody allowed is never looked up.
// Every refusal is a JSON line in the log, with the user whose process connected and where it meant to go.
//
// Runs as its own unprivileged user (rocky-egress), in the machine's own namespace, from egress-start.sh:
//   node egress-proxy.mjs --policy FILE --log FILE --ready FILE --listen ADDR [--peer-net DIR] [--resolv FILE]
//                         [--tls-port 15443] [--http-port 15080] [--dns-port 15053]
// --peer-net is /proc/<pid>/net of a process in the sandbox namespace, where the clients' sockets are listed.
import dgram from 'node:dgram';
import dns from 'node:dns';
import fs from 'node:fs';
import net from 'node:net';
import { decide, dnsReply, dnsVerdict, DNS_FORMERR, DNS_NXDOMAIN, DNS_SERVFAIL, findClientSocket, isPrivateAddress, loadPolicy, MAX_DNS_MESSAGE, MAX_PEEK_BYTES, parseDnsQuery, parseHttpHost, parsePasswd, parseProcNetTcp, parseResolvConf, parseTlsSni } from './egress-lib.mjs';

const args = new Map();
for (let i = 2; i < process.argv.length; i += 2) args.set(process.argv[i], process.argv[i + 1]);
const policyPath = args.get('--policy') ?? '/etc/rocky/egress.json';
const logPath = args.get('--log') ?? '/var/log/rocky-egress.log';
const readyPath = args.get('--ready') ?? '/run/rocky-egress/ready';
const listenAddress = args.get('--listen') ?? '';
const peerNet = args.get('--peer-net') ?? '/proc/self/net';
const resolvPath = args.get('--resolv') ?? '/etc/resolv.conf';
const tlsPort = Number(args.get('--tls-port') ?? 15443);
const httpPort = Number(args.get('--http-port') ?? 15080);
const dnsPort = Number(args.get('--dns-port') ?? 15053);
/** How long a client has to send its host name. */
const HELLO_TIMEOUT_MS = 10_000;
const CONNECT_TIMEOUT_MS = 15_000;
/** How long the machine's resolver has to answer a query passed on. */
const DNS_TIMEOUT_MS = 5_000;

const line = (fields) => `${JSON.stringify({ ts: new Date().toISOString(), ...fields })}\n`;
const log = fs.createWriteStream(logPath, { flags: 'a' });
const write = (fields) => log.write(line(fields));
/** Written before the process exits: the reason the machine starts nothing must reach the log. */
const fatal = (error) => {
  fs.appendFileSync(logPath, line({ kind: 'fatal', error }));
  process.exit(1);
};

let policy;
try {
  policy = loadPolicy(fs.readFileSync(policyPath, 'utf8'));
} catch (e) {
  fatal(`the allowlist at ${policyPath} cannot be enforced: ${e instanceof Error ? e.message : String(e)}`);
}

if (!net.isIPv4(listenAddress)) fatal(`--listen must be the IPv4 address of the sandbox namespace's host end, not ${JSON.stringify(listenAddress)}`);

let resolvers = [];
try {
  resolvers = parseResolvConf(fs.readFileSync(resolvPath, 'utf8'));
} catch (e) {
  fatal(`cannot read the machine's resolvers from ${resolvPath}: ${e instanceof Error ? e.message : String(e)}`);
}
if (!resolvers.length) fatal(`${resolvPath} names no resolver`);

let users = new Map();
try {
  users = parsePasswd(fs.readFileSync('/etc/passwd', 'utf8'));
} catch {
  // Refusals then name the uid only.
}

/** Who opened a connection and where it was going before the redirect, from the kernel's socket tables. */
function originOf(client) {
  try {
    const read = (path) => {
      try {
        return fs.readFileSync(path, 'utf8');
      } catch {
        return '';
      }
    };
    const sockets = [...parseProcNetTcp(read(`${peerNet}/tcp`)), ...parseProcNetTcp(read(`${peerNet}/tcp6`))];
    const s = findClientSocket(sockets, client.remoteAddress ?? '', client.remotePort ?? -1);
    if (!s) return {};
    return { uid: s.uid, user: users.get(s.uid) ?? null, dst: `${s.remoteIp}:${s.remotePort}` };
  } catch {
    return {};
  }
}

function refuse(client, port, host, reason) {
  write({ kind: 'refused', port, host: typeof host === 'string' ? host : null, reason, ...originOf(client) });
  client.destroy();
}

function splice(client, upstream) {
  upstream.setNoDelay(true);
  client.pipe(upstream);
  upstream.pipe(client);
  upstream.on('error', () => client.destroy());
  client.on('error', () => upstream.destroy());
  upstream.on('close', () => client.destroy());
  client.on('close', () => upstream.destroy());
}

function connectUpstream(client, port, host, first) {
  const go = (addresses) => {
    let i = 0;
    const attempt = () => {
      const address = addresses[i++];
      let connected = false;
      const upstream = net.connect({ host: address, port, allowHalfOpen: true });
      const timer = setTimeout(() => upstream.destroy(new Error('connect timed out')), CONNECT_TIMEOUT_MS);
      upstream.once('connect', () => {
        connected = true;
        clearTimeout(timer);
        upstream.write(first);
        splice(client, upstream);
      });
      upstream.once('error', (e) => {
        if (connected) return;
        clearTimeout(timer);
        if (i < addresses.length) return attempt();
        write({ kind: 'upstream_failed', port, host, error: e.message });
        client.destroy();
      });
    };
    attempt();
  };
  if (net.isIP(host)) return go([host]); // an address the allowlist names exactly
  dns.lookup(host, { all: true, verbatim: true }, (err, found) => {
    if (err) return refuse(client, port, host, `could not resolve: ${err.code ?? err.message}`);
    const usable = found.map((a) => a.address).filter((a) => !isPrivateAddress(a));
    if (!usable.length) return refuse(client, port, host, `resolves only to private addresses (${found.map((a) => a.address).join(', ')})`);
    go(usable);
  });
}

function handle(client, port, kind) {
  const chunks = [];
  let size = 0;
  client.on('error', () => client.destroy());
  const timer = setTimeout(() => {
    client.removeListener('data', onData);
    refuse(client, port, null, 'sent no host name in time');
  }, HELLO_TIMEOUT_MS);
  function onData(chunk) {
    chunks.push(chunk);
    size += chunk.length;
    const buf = Buffer.concat(chunks, size);
    const host = kind === 'tls' ? parseTlsSni(buf) : parseHttpHost(buf);
    if (host === 'incomplete' && size < MAX_PEEK_BYTES) return;
    clearTimeout(timer);
    client.removeListener('data', onData);
    client.pause();
    const asked = host === 'incomplete' ? null : host;
    const verdict = decide(asked, policy.rules);
    if (!verdict.allow) return refuse(client, port, asked, verdict.reason);
    connectUpstream(client, port, asked, buf);
  }
  client.on('data', onData);
}

// ---- DNS ---------------------------------------------------------------------------------------------------------

/** One query passed on to the machine's resolvers over UDP, the next one tried when one does not answer. */
function resolveUdp(query, id, done) {
  let i = 0;
  const attempt = () => {
    const server = resolvers[i++];
    if (!server) return done(null);
    const socket = dgram.createSocket(net.isIPv6(server) ? 'udp6' : 'udp4');
    let settled = false;
    const finish = (reply) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      socket.close();
      if (reply) done(reply);
      else attempt();
    };
    const timer = setTimeout(() => finish(null), DNS_TIMEOUT_MS);
    socket.on('error', () => finish(null));
    socket.on('message', (reply) => {
      if (reply.length >= 2 && reply.readUInt16BE(0) === id) finish(reply);
    });
    socket.send(query, 53, server);
  };
  attempt();
}

/** One query passed on over TCP (a client that got a truncated answer asks again this way). */
function resolveTcp(query, done) {
  let i = 0;
  const attempt = () => {
    const server = resolvers[i++];
    if (!server) return done(null);
    const upstream = net.connect({ host: server, port: 53 });
    const chunks = [];
    let size = 0;
    let settled = false;
    const finish = (reply) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      upstream.destroy();
      if (reply) done(reply);
      else attempt();
    };
    const timer = setTimeout(() => finish(null), DNS_TIMEOUT_MS);
    upstream.on('error', () => finish(null));
    upstream.on('connect', () => upstream.write(Buffer.concat([Buffer.from([query.length >> 8, query.length & 255]), query])));
    upstream.on('data', (chunk) => {
      chunks.push(chunk);
      size += chunk.length;
      const buf = Buffer.concat(chunks, size);
      if (buf.length >= 2 && buf.length >= 2 + buf.readUInt16BE(0)) finish(buf.subarray(2, 2 + buf.readUInt16BE(0)));
    });
    upstream.on('end', () => finish(null));
  };
  attempt();
}

/** The answer to one query from the namespace: NXDOMAIN for a name the allowlist does not allow, else the resolver's. */
function answerDns(query, transport, client, reply) {
  const parsed = parseDnsQuery(query);
  if (!parsed) {
    if (query.length >= 12) reply(dnsReply(query, { id: query.readUInt16BE(0), rd: false, questionEnd: 12 }, DNS_FORMERR).subarray(0, 12));
    return;
  }
  const verdict = dnsVerdict(parsed.name, policy.rules);
  if (!verdict.allow) {
    write({ kind: 'dns_refused', host: parsed.name, reason: verdict.reason, transport, ...client });
    return reply(dnsReply(query, parsed, DNS_NXDOMAIN));
  }
  const relay = (answer) => reply(answer ?? dnsReply(query, parsed, DNS_SERVFAIL));
  if (transport === 'udp') resolveUdp(query, parsed.id, relay);
  else resolveTcp(query, relay);
}

function dnsOverTcp(client) {
  client.on('error', () => client.destroy());
  client.setTimeout(HELLO_TIMEOUT_MS, () => client.destroy());
  let buf = Buffer.alloc(0);
  let busy = false;
  // Queries on one connection are answered one at a time, in order; none is passed on unread.
  const next = () => {
    if (busy || buf.length < 2) return;
    const length = buf.readUInt16BE(0);
    if (length > MAX_DNS_MESSAGE) return client.destroy();
    if (buf.length < 2 + length) return;
    const query = buf.subarray(2, 2 + length);
    buf = buf.subarray(2 + length);
    busy = true;
    answerDns(query, 'tcp', {}, (answer) => {
      busy = false;
      if (!client.destroyed) client.write(Buffer.concat([Buffer.from([answer.length >> 8, answer.length & 255]), answer]));
      next();
    });
  };
  client.on('data', (chunk) => {
    buf = Buffer.concat([buf, chunk]);
    if (buf.length > 2 + MAX_DNS_MESSAGE * 4) return client.destroy();
    next();
  });
}

// ---- listening ---------------------------------------------------------------------------------------------------

let pending = 4;
const settled = () => {
  if (--pending > 0) return;
  fs.writeFileSync(readyPath, `${process.pid}\n`);
  write({ kind: 'started', rules: policy.rules.length, listen: listenAddress, tlsPort, httpPort, dnsPort, resolvers });
};
for (const l of [
  { port: tlsPort, upstream: 443, kind: 'tls' },
  { port: httpPort, upstream: 80, kind: 'http' },
]) {
  const server = net.createServer({ allowHalfOpen: true }, (client) => handle(client, l.upstream, l.kind));
  server.on('error', (e) => fatal(`cannot listen on ${listenAddress}:${l.port}: ${e.message}`));
  server.listen({ host: listenAddress, port: l.port }, settled);
}
const udp = dgram.createSocket('udp4');
udp.on('error', (e) => fatal(`cannot listen for DNS on ${listenAddress}:${dnsPort}/udp: ${e.message}`));
udp.on('message', (query, from) => answerDns(query, 'udp', {}, (answer) => udp.send(answer, from.port, from.address)));
udp.bind({ address: listenAddress, port: dnsPort }, settled);
const dnsTcp = net.createServer(dnsOverTcp);
dnsTcp.on('error', (e) => fatal(`cannot listen for DNS on ${listenAddress}:${dnsPort}/tcp: ${e.message}`));
dnsTcp.listen({ host: listenAddress, port: dnsPort }, settled);

process.on('SIGTERM', () => log.end(() => process.exit(0)));
