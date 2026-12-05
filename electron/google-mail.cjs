// BACKEND - sends codes from the restaurant's own Gmail / Google Workspace account.
// The manager clicks "Connect Gmail", signs in to Google in their browser and allows
// "Send email on your behalf". No app password and no other email service is needed.
//
// How it works (OAuth 2.0 for desktop apps, with PKCE):
//   1. Start a small web server on 127.0.0.1 that only waits for Google's reply.
//   2. Open Google's sign-in page in the browser.
//   3. Google sends the browser back to 127.0.0.1 with a one-time code.
//   4. Swap the code for a refresh token (kept encrypted on this computer).
//   5. To send a code, get a short-lived access token and call the Gmail API.
// The app only asks for gmail.send: it can send mail, but can't read the mailbox.
const http = require('http');
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');

const ENDPOINTS = {
  auth: 'https://accounts.google.com/o/oauth2/v2/auth',
  token: 'https://oauth2.googleapis.com/token',
  revoke: 'https://oauth2.googleapis.com/revoke',
  send: 'https://gmail.googleapis.com/gmail/v1/users/me/messages/send',
  ...(process.env.RIMS_GOOGLE_ENDPOINTS ? JSON.parse(process.env.RIMS_GOOGLE_ENDPOINTS) : {}),
};
const SCOPES = 'openid email https://www.googleapis.com/auth/gmail.send';
const SIGN_IN_TIMEOUT_MS = 5 * 60 * 1000;

// The app's Google client ID comes with the app (electron/google-client.json, filled in by
// the developers before building). db-config.json "google" can override it.
function clientSettings(config) {
  let bundled = {};
  try { bundled = JSON.parse(fs.readFileSync(path.join(__dirname, 'google-client.json'), 'utf8')); } catch { /* none */ }
  const own = config.google || {};
  return {
    clientId: own.clientId || bundled.clientId || '',
    clientSecret: own.clientSecret || bundled.clientSecret || '',
  };
}

const base64url = (buf) => Buffer.from(buf).toString('base64').replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');

async function postForm(url, fields) {
  const response = await fetch(url, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams(Object.entries(fields).filter(([, v]) => v)).toString(),
  });
  const body = await response.json().catch(() => ({}));
  if (!response.ok) {
    const error = new Error(body.error_description || body.error || `Google answered ${response.status}`);
    error.code = body.error;
    throw error;
  }
  return body;
}

const PAGE = (title, text) => `<!doctype html><meta charset="utf-8"><title>${title}</title>
<body style="font-family:system-ui,sans-serif;max-width:480px;margin:80px auto;color:#17233c">
<h1 style="font-size:22px">${title}</h1><p>${text}</p></body>`;

// Opens Google's sign-in in the browser and waits for the person to allow sending.
// Returns { email, refreshToken }.
function connect(config, openBrowser) {
  const { clientId, clientSecret } = clientSettings(config);
  if (!clientId) {
    return Promise.reject(new Error('This copy of the app has no Google sign-in set up yet. The developers need to add a Google client ID (see the README).'));
  }
  const verifier = base64url(crypto.randomBytes(48));
  const challenge = base64url(crypto.createHash('sha256').update(verifier).digest());
  const state = base64url(crypto.randomBytes(16));

  return new Promise((resolve, reject) => {
    let finished = false;
    const server = http.createServer();
    const finish = (error, result) => {
      if (finished) return;
      finished = true;
      clearTimeout(timer);
      server.close();
      if (error) reject(error); else resolve(result);
    };
    const timer = setTimeout(() => finish(new Error('Google sign-in was not finished within 5 minutes. Click Connect Gmail to try again.')), SIGN_IN_TIMEOUT_MS);

    server.on('request', async (req, res) => {
      const url = new URL(req.url, 'http://127.0.0.1');
      if (url.pathname !== '/oauth2callback') { res.writeHead(404).end(); return; }
      const send = (status, title, text) => { res.writeHead(status, { 'Content-Type': 'text/html; charset=utf-8' }); res.end(PAGE(title, text)); };
      if (url.searchParams.get('state') !== state) {
        send(400, 'Something went wrong', 'This sign-in link is out of date. Go back to Restaurant IMS and click Connect Gmail again.');
        return;
      }
      if (url.searchParams.get('error')) {
        send(200, 'Gmail not connected', 'You can close this tab and go back to Restaurant IMS.');
        finish(new Error(url.searchParams.get('error') === 'access_denied'
          ? 'Gmail was not connected: permission to send email was not given.'
          : `Google sign-in failed: ${url.searchParams.get('error')}`));
        return;
      }
      try {
        const tokens = await postForm(ENDPOINTS.token, {
          client_id: clientId,
          client_secret: clientSecret,
          code: url.searchParams.get('code'),
          code_verifier: verifier,
          grant_type: 'authorization_code',
          redirect_uri: redirectUri,
        });
        if (!String(tokens.scope || '').includes('gmail.send')) {
          throw new Error('Permission to send email was not ticked. Click Connect Gmail again and allow "Send email on your behalf".');
        }
        if (!tokens.refresh_token) throw new Error('Google did not return a sign-in that lasts. Click Connect Gmail again.');
        const claims = JSON.parse(Buffer.from(String(tokens.id_token).split('.')[1] || '', 'base64url').toString() || '{}');
        if (!claims.email) throw new Error('Google did not say which email address was connected.');
        send(200, 'Gmail connected', `Restaurant IMS will send sign-in and password reset codes from ${claims.email}. You can close this tab.`);
        finish(null, { email: claims.email, refreshToken: tokens.refresh_token });
      } catch (error) {
        send(500, 'Gmail not connected', `${error.message} You can close this tab.`);
        finish(error);
      }
    });

    let redirectUri = '';
    server.listen(0, '127.0.0.1', () => {
      redirectUri = `http://127.0.0.1:${server.address().port}/oauth2callback`;
      const url = new URL(ENDPOINTS.auth);
      Object.entries({
        client_id: clientId,
        redirect_uri: redirectUri,
        response_type: 'code',
        scope: SCOPES,
        access_type: 'offline',
        prompt: 'consent',
        code_challenge: challenge,
        code_challenge_method: 'S256',
        state,
      }).forEach(([k, v]) => url.searchParams.set(k, v));
      Promise.resolve(openBrowser(url.toString())).catch((error) => finish(error));
    });
    server.on('error', (error) => finish(error));
  });
}

let cachedToken = null; // { refreshToken, accessToken, expiresAt }

async function accessToken(config, refreshToken) {
  if (cachedToken && cachedToken.refreshToken === refreshToken && cachedToken.expiresAt > Date.now() + 60000) {
    return cachedToken.accessToken;
  }
  const { clientId, clientSecret } = clientSettings(config);
  try {
    const tokens = await postForm(ENDPOINTS.token, {
      client_id: clientId, client_secret: clientSecret, refresh_token: refreshToken, grant_type: 'refresh_token',
    });
    cachedToken = { refreshToken, accessToken: tokens.access_token, expiresAt: Date.now() + (tokens.expires_in || 3600) * 1000 };
    return tokens.access_token;
  } catch (error) {
    if (error.code === 'invalid_grant') {
      throw new Error('The Gmail connection has expired or was removed. An inventory manager needs to click Connect Gmail again in Email settings.');
    }
    throw new Error(`Could not reach Google to send the email: ${error.message}`);
  }
}

// Encodes a header value that may contain non-ASCII characters (RFC 2047)
const encodeHeader = (value) => (/^[\x20-\x7e]*$/.test(value) ? value : `=?UTF-8?B?${Buffer.from(value).toString('base64')}?=`);

async function send(config, refreshToken, { from, to, subject, text }) {
  if (/[\r\n]/.test(`${from}${to}${subject}`)) throw new Error('Invalid email header');
  const token = await accessToken(config, refreshToken);
  const message = [
    `From: ${encodeHeader(from)}`,
    `To: ${to}`,
    `Subject: ${encodeHeader(subject)}`,
    'MIME-Version: 1.0',
    'Content-Type: text/plain; charset=UTF-8',
    'Content-Transfer-Encoding: base64',
    '',
    Buffer.from(text.replace(/\r?\n/g, '\r\n')).toString('base64').replace(/.{76}/g, '$&\r\n'),
  ].join('\r\n');
  const response = await fetch(ENDPOINTS.send, {
    method: 'POST',
    headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ raw: base64url(message) }),
  });
  if (!response.ok) {
    const body = await response.json().catch(() => ({}));
    const reason = body.error?.message || `status ${response.status}`;
    if (response.status === 401 || response.status === 403) {
      cachedToken = null;
      throw new Error(`Gmail refused to send the email (${reason}). Click Connect Gmail again in Email settings.`);
    }
    throw new Error(`Gmail could not send the email: ${reason}`);
  }
}

// Best effort: tell Google to forget the connection
async function revoke(refreshToken) {
  cachedToken = null;
  try { await postForm(ENDPOINTS.revoke, { token: refreshToken }); } catch { /* already gone */ }
}

module.exports = { connect, send, revoke, clientSettings };
