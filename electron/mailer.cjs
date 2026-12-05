// BACKEND - emails the 6-digit codes (password reset, manager sign-in).
// Uses the "smtp" settings in db-config.json. See README for Gmail.
const { dialog } = require('electron');
const { sendMail } = require('./smtp.cjs');

const SUBJECTS = {
  password_reset: 'Your Restaurant IMS password reset code',
  login_2fa: 'Your Restaurant IMS sign-in code',
};
const INTROS = {
  password_reset: 'Use this code to set a new password. It expires in 15 minutes.',
  login_2fa: 'Use this code to finish signing in. It expires in 10 minutes.',
};

function isConfigured(smtp) {
  return Boolean(smtp && smtp.host && smtp.user && smtp.pass);
}

async function sendCode(config, { to, name, code, purpose }) {
  if (!isConfigured(config.smtp)) {
    if (config.showCodesWithoutEmail) {
      // Demo mode: no email server, so show the code on this computer instead.
      await dialog.showMessageBox({
        type: 'info',
        title: 'Restaurant IMS (demo mode)',
        message: `Code for ${to}: ${code}`,
        detail: 'Email is not set up, so the code is shown here. Turn this off with "showCodesWithoutEmail": false in db-config.json.',
      });
      return;
    }
    throw new Error('Email is not set up yet. Ask the administrator to add the email (smtp) settings.');
  }
  await sendMail(config.smtp, {
    from: config.smtp.from || config.smtp.user,
    to,
    subject: SUBJECTS[purpose],
    text: `Hello ${name},\n\n${INTROS[purpose]}\n\n    ${code}\n\nIf you didn't ask for this, you can ignore this email.\n\nRestaurant IMS`,
  });
}

module.exports = { sendCode, isConfigured };
