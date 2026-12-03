import "dotenv/config";
import express from "express";
import cron from "node-cron";
import Database from "better-sqlite3";
import twilio from "twilio";

const app = express();
app.use(express.json({ limit: "32kb" }));

const {
  PORT = "3000",
  API_TOKEN,
  TWILIO_ACCOUNT_SID,
  TWILIO_AUTH_TOKEN,
  TWILIO_MESSAGING_SERVICE_SID,
  TWILIO_FROM_NUMBER,
  REMINDER_TIMEZONE = "Asia/Kolkata"
} = process.env;

if (!API_TOKEN) throw new Error("API_TOKEN is required");
if (!TWILIO_ACCOUNT_SID || !TWILIO_AUTH_TOKEN) throw new Error("Twilio credentials are required");
if (!TWILIO_MESSAGING_SERVICE_SID && !TWILIO_FROM_NUMBER) {
  throw new Error("Set TWILIO_MESSAGING_SERVICE_SID or TWILIO_FROM_NUMBER");
}

const sms = twilio(TWILIO_ACCOUNT_SID, TWILIO_AUTH_TOKEN);
const db = new Database(process.env.DB_PATH || "./amanah-reminders.sqlite");
db.pragma("journal_mode = WAL");
db.exec(`
  CREATE TABLE IF NOT EXISTS reminder_config (
    id INTEGER PRIMARY KEY CHECK (id = 1),
    phone TEXT NOT NULL,
    name TEXT NOT NULL,
    amount REAL NOT NULL,
    currency TEXT NOT NULL,
    enabled INTEGER NOT NULL DEFAULT 1,
    consent INTEGER NOT NULL DEFAULT 0,
    updated_at TEXT NOT NULL
  );
  CREATE TABLE IF NOT EXISTS paid_months (
    month TEXT PRIMARY KEY
  );
  CREATE TABLE IF NOT EXISTS sent_messages (
    month TEXT NOT NULL,
    reminder_day INTEGER NOT NULL,
    message_sid TEXT,
    sent_at TEXT NOT NULL,
    PRIMARY KEY (month, reminder_day)
  );
`);

function authorized(req, res, next) {
  const supplied = req.header("authorization") || "";
  if (supplied !== `Bearer ${API_TOKEN}`) return res.status(401).json({ error: "Unauthorized" });
  next();
}

function validPhone(value) {
  return typeof value === "string" && /^\\+[1-9]\\d{7,14}$/.test(value);
}

app.get("/health", (_req, res) => res.json({ ok: true }));

app.put("/api/reminders", authorized, (req, res) => {
  const { phone, name = "there", amount, currency = "INR", consent, enabled = true } = req.body || {};
  if (!validPhone(phone)) return res.status(400).json({ error: "Phone must be in E.164 format, e.g. +919800172410" });
  if (typeof amount !== "number" || !Number.isFinite(amount) || amount <= 0) {
    return res.status(400).json({ error: "amount must be a positive number" });
  }
  if (consent !== true) return res.status(400).json({ error: "Receiver's explicit SMS consent is required" });
  db.prepare(`
    INSERT INTO reminder_config (id, phone, name, amount, currency, enabled, consent, updated_at)
    VALUES (1, ?, ?, ?, ?, ?, 1, ?)
    ON CONFLICT(id) DO UPDATE SET phone=excluded.phone, name=excluded.name,
      amount=excluded.amount, currency=excluded.currency, enabled=excluded.enabled,
      consent=1, updated_at=excluded.updated_at
  `).run(phone, String(name).slice(0, 80), amount, String(currency).slice(0, 3), enabled ? 1 : 0, new Date().toISOString());
  res.json({ ok: true, enabled: !!enabled, timezone: REMINDER_TIMEZONE });
});

app.post("/api/reminders/test", authorized, async (_req, res) => {
  const config = db.prepare("SELECT * FROM reminder_config WHERE id=1 AND enabled=1 AND consent=1").get();
  if (!config) return res.status(409).json({ error: "Enable reminders with receiver consent before sending a test SMS" });
  try {
    const message = await sms.messages.create({
      body: `Amanah Finance test: SMS reminders are configured for your ${config.currency} ${new Intl.NumberFormat("en-IN").format(config.amount)} repayment. No payment is due because of this test.`,
      to: config.phone,
      ...(TWILIO_MESSAGING_SERVICE_SID
        ? { messagingServiceSid: TWILIO_MESSAGING_SERVICE_SID }
        : { from: TWILIO_FROM_NUMBER })
    });
    res.json({ ok: true, messageSid: message.sid, status: message.status });
  } catch (error) {
    console.error("Test SMS failed:", error.message);
    res.status(502).json({ error: "SMS provider rejected the test message" });
  }
});

app.delete("/api/reminders", authorized, (_req, res) => {
  db.prepare("UPDATE reminder_config SET enabled=0 WHERE id=1").run();
  res.json({ ok: true, enabled: false });
});

app.post("/api/reminders/paid", authorized, (req, res) => {
  const { month } = req.body || {};
  if (typeof month !== "string" || !/^\\d{4}-(0[1-9]|1[0-2])$/.test(month)) {
    return res.status(400).json({ error: "month must use YYYY-MM format" });
  }
  db.prepare("INSERT OR IGNORE INTO paid_months(month) VALUES (?)").run(month);
  res.json({ ok: true, month, remindersStopped: true });
});

const reminderText = (config, day) => {
  const amount = new Intl.NumberFormat("en-IN", { maximumFractionDigits: 2 }).format(config.amount);
  const greeting = config.name ? `Hi ${config.name},` : "Hello,";
  const lines = {
    20: `${greeting} a friendly reminder that your ${config.currency} ${amount} repayment is due on the 25th. Thank you.`,
    24: `${greeting} your ${config.currency} ${amount} repayment is due tomorrow (25th). Thank you.`,
    25: `${greeting} your ${config.currency} ${amount} repayment is due today. Thank you.`,
    26: `${greeting} a friendly follow-up: the ${config.currency} ${amount} repayment was due yesterday. Please let me know if you have already paid. Thank you.`
  };
  return lines[day];
};

async function sendDueReminder(now = new Date()) {
  const day = Number(new Intl.DateTimeFormat("en-US", { timeZone: REMINDER_TIMEZONE, day: "numeric" }).format(now));
  if (![20, 24, 25, 26].includes(day)) return;
  const monthParts = new Intl.DateTimeFormat("en-US", { timeZone: REMINDER_TIMEZONE, year: "numeric", month: "2-digit" }).formatToParts(now);
  const month = `${monthParts.find(part => part.type === "year").value}-${monthParts.find(part => part.type === "month").value}`;
  const config = db.prepare("SELECT * FROM reminder_config WHERE id=1 AND enabled=1 AND consent=1").get();
  if (!config) return;
  if (db.prepare("SELECT 1 FROM paid_months WHERE month=?").get(month)) return;
  if (db.prepare("SELECT 1 FROM sent_messages WHERE month=? AND reminder_day=?").get(month, day)) return;

  const payload = {
    body: reminderText(config, day),
    to: config.phone,
    ...(TWILIO_MESSAGING_SERVICE_SID
      ? { messagingServiceSid: TWILIO_MESSAGING_SERVICE_SID }
      : { from: TWILIO_FROM_NUMBER })
  };
  const message = await sms.messages.create(payload);
  db.prepare("INSERT INTO sent_messages(month, reminder_day, message_sid, sent_at) VALUES (?, ?, ?, ?)")
    .run(month, day, message.sid, new Date().toISOString());
  console.log(`SMS reminder sent for ${month} day ${day}: ${message.sid}`);
}

cron.schedule("0 9 * * *", () => {
  sendDueReminder().catch(error => console.error("Reminder send failed:", error.message));
}, { timezone: REMINDER_TIMEZONE });

app.listen(Number(PORT), () => {
  console.log(`Amanah SMS reminder service listening on port ${PORT}; timezone=${REMINDER_TIMEZONE}`);
});
