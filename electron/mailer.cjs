// BACKEND - emails the 6-digit codes (password reset, manager sign-in).
// Uses the "smtp" settings in db-config.json. A manager can set them in the app
// (Email settings tab); the password is then stored encrypted with Windows secure storage.
const { safeStorage } = require('electron');
const { sendMail } = require('./smtp.cjs');
const gmail = require('./google-mail.cjs');

const SUBJECTS = {
  password_reset: 'Your Restaurant IMS password reset code',
  login_2fa: 'Your Restaurant IMS sign-in code',
  test: 'Restaurant IMS test email',
};
const INTROS = {
  password_reset: 'Use this code to set a new password. It expires in 15 minutes.',
  login_2fa: 'Use this code to finish signing in. It expires in 10 minutes.',
};

// The smtp password: typed into the file as "pass", or saved from the app as "passEncrypted"
function smtpPassword(smtp) {
  let pass = smtp.pass || '';
  if (!pass && smtp.passEncrypted && safeStorage.isEncryptionAvailable()) {
    try { pass = safeStorage.decryptString(Buffer.from(smtp.passEncrypted, 'base64')); } catch { pass = ''; }
  }
  // Google shows app passwords as "abcd efgh ijkl mnop"; the spaces aren't part of it
  if (/^([a-z]{4}\s+){3}[a-z]{4}$/i.test(pass.trim())) pass = pass.replace(/\s+/g, '');
  return pass;
}

function smtpConfigured(smtp) {
  return Boolean(smtp && smtp.host && smtp.user && smtpPassword(smtp));
}

// The connected Gmail account's refresh token (stored encrypted)
function gmailToken(config) {
  const g = config.gmail || {};
  if (g.refreshTokenEncrypted && safeStorage.isEncryptionAvailable()) {
    try { return safeStorage.decryptString(Buffer.from(g.refreshTokenEncrypted, 'base64')); } catch { return ''; }
  }
  return g.refreshToken || '';
}

// Codes can be sent: either a Gmail account is connected, or an SMTP service is filled in
function isConfigured(config) {
  return Boolean((config.gmail?.email && gmailToken(config)) || smtpConfigured(config.smtp));
}

// One way to send, used for codes and the test email
async function deliver(config, message) {
  if (config.gmail?.email && gmailToken(config)) {
    await gmail.send(config, gmailToken(config), { ...message, from: `Restaurant IMS <${config.gmail.email}>` });
  } else {
    await sendMail(serverSettings(config.smtp), { ...message, from: config.smtp.from || config.smtp.user });
  }
}

function serverSettings(smtp) {
  return { ...smtp, user: String(smtp.user).trim(), pass: smtpPassword(smtp) };
}

async function sendCode(config, { to, name, code, purpose }) {
  if (!isConfigured(config)) {
    if (config.showCodesWithoutEmail) {
      // Demo mode: no email is sent. The code is handed back so the app shows it in its own dialog.
      return { demoCode: code };
    }
    throw new Error('Email is not set up yet, so the code could not be sent. An inventory manager can set it up under Email settings.');
  }
  await deliver(config, {
    to,
    subject: SUBJECTS[purpose],
    text: `Hello ${name},\n\n${INTROS[purpose]}\n\n    ${code}\n\nIf you didn't ask for this, you can ignore this email.\n\nRestaurant IMS`,
  });
  return {};
}

async function sendTest(config, to) {
  if (!isConfigured(config)) throw new Error('Connect Gmail (or fill in an email service) first.');
  await deliver(config, {
    to,
    subject: SUBJECTS.test,
    text: 'This is a test from Restaurant IMS. Email is working: sign-in and password reset codes will be sent from this address.\n\nRestaurant IMS',
  });
}

module.exports = { sendCode, sendTest, isConfigured, smtpConfigured };
