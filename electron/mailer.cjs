// BACKEND - emails the 6-digit codes (password reset, manager sign-in).
// Uses the "smtp" settings in db-config.json. A manager can set them in the app
// (Email settings tab); the password is then stored encrypted with Windows secure storage.
const { dialog, safeStorage } = require('electron');
const { sendMail } = require('./smtp.cjs');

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

function isConfigured(smtp) {
  return Boolean(smtp && smtp.host && smtp.user && smtpPassword(smtp));
}

function serverSettings(smtp) {
  return { ...smtp, user: String(smtp.user).trim(), pass: smtpPassword(smtp) };
}

async function sendCode(config, { to, name, code, purpose }) {
  if (!isConfigured(config.smtp)) {
    if (config.showCodesWithoutEmail) {
      // Demo mode: no email server, so show the code on this computer instead. No email is sent.
      await dialog.showMessageBox({
        type: 'info',
        title: 'Restaurant IMS (demo mode: no email sent)',
        message: `Code for ${to}: ${code}`,
        detail: 'Email is not set up, so no email was sent and the code is shown here instead. ' +
          'To send real emails, sign in as an inventory manager and open Email settings.',
      });
      return;
    }
    throw new Error('Email is not set up yet, so the code could not be sent. An inventory manager can set it up under Email settings.');
  }
  await sendMail(serverSettings(config.smtp), {
    from: config.smtp.from || config.smtp.user,
    to,
    subject: SUBJECTS[purpose],
    text: `Hello ${name},\n\n${INTROS[purpose]}\n\n    ${code}\n\nIf you didn't ask for this, you can ignore this email.\n\nRestaurant IMS`,
  });
}

async function sendTest(smtp, to) {
  if (!isConfigured(smtp)) throw new Error('Fill in the server, email address and app password first.');
  await sendMail(serverSettings(smtp), {
    from: smtp.from || smtp.user,
    to,
    subject: SUBJECTS.test,
    text: 'This is a test from Restaurant IMS. Email is working: sign-in and password reset codes will be sent from this address.\n\nRestaurant IMS',
  });
}

module.exports = { sendCode, sendTest, isConfigured };
