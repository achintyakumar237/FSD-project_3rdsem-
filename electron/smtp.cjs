// BACKEND - a small SMTP client for sending plain-text emails (the 6-digit codes).
// Supports the two secure ways mail servers such as Gmail accept:
//   port 465 with "secure": true   -> TLS from the first byte
//   port 587 with "secure": false  -> starts plain, then upgrades with STARTTLS
// The password is never sent over an unencrypted connection (except to localhost).
const net = require('net');
const tls = require('tls');
const os = require('os');
const crypto = require('crypto');

const TIMEOUT_MS = 20000;

// Reads SMTP replies. A reply can span lines: "250-..." continues, "250 ..." ends it.
function replyReader(getSocket) {
  let buffer = '';
  let waiting = null;
  const queue = [];
  let lines = [];
  const onData = (chunk) => {
    buffer += chunk.toString('utf8');
    let i;
    while ((i = buffer.indexOf('\n')) >= 0) {
      const line = buffer.slice(0, i).replace(/\r$/, '');
      buffer = buffer.slice(i + 1);
      lines.push(line);
      if (/^\d{3} /.test(line) || /^\d{3}$/.test(line)) {
        const reply = { code: Number(line.slice(0, 3)), lines: lines.map((l) => l.slice(4)) };
        lines = [];
        if (waiting) { const w = waiting; waiting = null; w.resolve(reply); } else queue.push(reply);
      }
    }
  };
  return {
    attach(socket) { socket.on('data', onData); },
    detach(socket) { socket.removeListener('data', onData); },
    fail(err) { if (waiting) { const w = waiting; waiting = null; w.reject(err); } },
    next() {
      if (queue.length) return Promise.resolve(queue.shift());
      return new Promise((resolve, reject) => { waiting = { resolve, reject }; });
    },
    socket: getSocket,
  };
}

function addressOnly(value) {
  const m = /<([^>]+)>/.exec(value || '');
  return (m ? m[1] : String(value || '')).trim();
}

function encodeHeader(text) {
  return /^[\x20-\x7e]*$/.test(text) ? text : `=?UTF-8?B?${Buffer.from(text, 'utf8').toString('base64')}?=`;
}

function buildMessage({ from, to, subject, text }) {
  const domain = (addressOnly(from).split('@')[1] || 'localhost').replace(/[^a-zA-Z0-9.-]/g, '');
  const body = String(text).replace(/\r?\n/g, '\r\n');
  const headers = [
    `From: ${from}`,
    `To: ${to}`,
    `Subject: ${encodeHeader(subject)}`,
    `Date: ${new Date().toUTCString().replace('GMT', '+0000')}`,
    `Message-ID: <${crypto.randomUUID()}@${domain}>`,
    'MIME-Version: 1.0',
    'Content-Type: text/plain; charset=utf-8',
    'Content-Transfer-Encoding: base64',
  ];
  const encoded = Buffer.from(body, 'utf8').toString('base64').replace(/.{1,76}/g, '$&\r\n');
  return `${headers.join('\r\n')}\r\n\r\n${encoded}`;
}

/**
 * Sends one email. settings: { host, port, secure, user, pass }.
 * message: { from, to, subject, text }. Resolves when the server accepts it.
 */
async function sendMail(settings, message) {
  const host = settings.host;
  const port = Number(settings.port) || (settings.secure ? 465 : 587);
  const isLocal = host === 'localhost' || host === '127.0.0.1' || host === '::1';
  let socket;
  let encrypted = Boolean(settings.secure);
  const reader = replyReader(() => socket);

  const open = () => new Promise((resolve, reject) => {
    const onError = (err) => reject(err);
    socket = encrypted
      ? tls.connect({ host, port, servername: host }, () => resolve())
      : net.connect({ host, port }, () => resolve());
    socket.once('error', onError);
    socket.setTimeout(TIMEOUT_MS, () => socket.destroy(new Error(`The email server ${host} did not answer in time.`)));
    reader.attach(socket);
  });
  const send = (line) => socket.write(`${line}\r\n`);
  const expect = async (codes, what) => {
    const reply = await reader.next();
    if (!codes.includes(reply.code)) {
      const err = new Error(`The email server refused ${what}: ${reply.code} ${reply.lines.join(' ')}`);
      err.smtpCode = reply.code;
      throw err;
    }
    return reply;
  };
  const command = async (line, codes, what) => { send(line); return expect(codes, what); };

  try {
    await open();
    socket.on('error', (err) => reader.fail(err));
    socket.on('close', () => reader.fail(new Error('The email server closed the connection.')));
    await expect([220], 'the connection');
    const hello = `EHLO ${os.hostname().replace(/[^a-zA-Z0-9.-]/g, '') || 'localhost'}`;
    let ehlo = await command(hello, [250], 'the greeting');

    if (!encrypted) {
      const canStartTls = ehlo.lines.some((l) => /^STARTTLS\b/i.test(l));
      if (canStartTls) {
        await command('STARTTLS', [220], 'STARTTLS');
        reader.detach(socket);
        socket = await new Promise((resolve, reject) => {
          const secure = tls.connect({ socket, servername: host }, () => resolve(secure));
          secure.once('error', reject);
        });
        socket.on('error', (err) => reader.fail(err));
        reader.attach(socket);
        encrypted = true;
        ehlo = await command(hello, [250], 'the greeting');
      } else if (!isLocal) {
        throw new Error(`The email server ${host} does not offer an encrypted connection. Use port 465 with "secure": true.`);
      }
    }

    if (settings.user) {
      const auth = ehlo.lines.find((l) => /^AUTH\b/i.test(l)) || '';
      if (/\bPLAIN\b/i.test(auth)) {
        const token = Buffer.from(`\u0000${settings.user}\u0000${settings.pass}`, 'utf8').toString('base64');
        await command(`AUTH PLAIN ${token}`, [235], 'the email login (check smtp user and pass)');
      } else {
        await command('AUTH LOGIN', [334], 'the email login');
        await command(Buffer.from(settings.user).toString('base64'), [334], 'the email login');
        await command(Buffer.from(String(settings.pass)).toString('base64'), [235], 'the email login (check smtp user and pass)');
      }
    }

    await command(`MAIL FROM:<${addressOnly(message.from)}>`, [250], 'the sender address');
    await command(`RCPT TO:<${addressOnly(message.to)}>`, [250, 251], 'the recipient address');
    await command('DATA', [354], 'the message');
    const data = buildMessage(message).replace(/^\./gm, '..'); // dot-stuffing
    socket.write(`${data}\r\n.\r\n`);
    await expect([250], 'the message');
    send('QUIT');
  } finally {
    if (socket) setTimeout(() => socket.destroy(), 200);
  }
}

module.exports = { sendMail };
