# Amanah Finance — receiver SMS reminders

This service sends the receiver SMS reminders on the 20th, 24th, 25th and 26th of each month at 9:00 AM in `REMINDER_TIMEZONE`. The iOS app continues to schedule local notifications independently on the owner's iPhone.

## Important prerequisites

- Deploy this service to an always-on host with persistent disk storage (SQLite stores the receiver configuration and de-duplicates sends).
- Create a Twilio account and configure a Messaging Service or a Twilio phone number capable of sending SMS to the receiver's country.
- Configure the required environment variables from `.env.example` in the hosting provider's secret manager. Never put Twilio credentials in the iOS app or commit real secrets.
- Obtain and retain the receiver's explicit consent to receive recurring SMS reminders. Only enable the app setting after consent has been given.
- Configure Twilio Messaging Service opt-out management and follow applicable local messaging laws. Recipients must be able to opt out with STOP; do not message anyone who has opted out.

## Run

```sh
cd backend
npm install
cp .env.example .env
# Set real credentials and a long random API_TOKEN in .env
npm start
```

Health check: `GET /health`.

## API

All API calls except health require `Authorization: Bearer <API_TOKEN>`.

- `PUT /api/reminders` with JSON `{ "phone":"+919800172410", "name":"Receiver", "amount":50000, "currency":"INR", "consent":true, "enabled":true }`
- `POST /api/reminders/paid` with JSON `{ "month":"2026-12" }` stops remaining reminders for that month.
- `DELETE /api/reminders` disables future SMS reminders.

Phone numbers must use E.164 format. The server sends at 9:00 AM using `REMINDER_TIMEZONE` (default: Asia/Kolkata). Change this to the receiver's local timezone if needed.

## Operational notes

The backend must remain online for scheduled delivery. The current iOS app stores its finance records locally; the app must register the receiver and monthly amount with this service. A successful API registration does not itself prove carrier delivery; inspect Twilio message logs for delivery status. For production, add authenticated user accounts, a managed database, webhook signature validation, monitoring, and an explicit opt-out synchronization workflow.
