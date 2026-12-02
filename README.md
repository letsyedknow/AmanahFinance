# Amanah Finance — iOS MVP source

This is a local-first SwiftUI starter project for the approved Amanah Finance concept.

## Included
- Receivable account seeded at INR 6,000,000.
- Monthly INR 50,000 installments due on the 25th, beginning October 2025.
- November 2025 is marked Missed.
- Other past installments are marked Unverified, not assumed paid.
- Add people with receivable/payable ledgers and currencies (INR, USD, AED, BDT, GBP, EUR, CAD, AUD, SAR).
- Record repayments and transaction references.
- Add Islamic finance agreement records: Diminishing Musharakah, Musharakah, Ijarah, Mudarabah, Murabaha and Qard Hasan.
- Local iOS notifications on the 20th, 24th, 25th and 26th at 9:00 AM.
- UPI deep link to open the payer's UPI app with ₹50,000 prefilled.

## Open in Xcode
1. On a Mac, open Xcode and create a new iOS App project named `AmanahFinance` using SwiftUI.
2. Set the deployment target to iOS 17 or later.
3. Replace the generated app entry-point and view source with `ContentView.swift` from this bundle (it contains the app entry point and all views/models).
4. Add `Info.plist` values as appropriate, or keep Xcode's generated Info.plist and set the display name to Amanah Finance.
5. Select your iPhone simulator or connected iPhone and press Run.
6. On first launch, enable notifications in Reminders & Settings.

## Important payment clarification
The supplied `khankgp@axl` is the payer's UPI ID. The payer UPI ID is stored as contact information only. Add your own receiving UPI ID in Settings; the app then creates a shareable UPI payment intent addressed to your receiving ID for ₹50,000. The payer opens the shared link on their phone and authorizes payment. A bank-side collect request and automatic settlement verification require an authorized payment gateway / UPI PSP integration and merchant onboarding.

## Data correctness
No historical installments are assumed paid. The app starts with ₹0 confirmed received and ₹60,00,000 outstanding. Mark historical payments as Paid or record them to reduce the balance. Only November 2025 is pre-marked Missed, as instructed.

## Production work still required
- Create and configure a real Xcode project, bundle ID, signing team and App Store provisioning.
- Secure local database encryption and optional authenticated cloud sync/backup.
- Correct receiving-side UPI collection via a licensed provider / PSP, server-side payment verification and webhook handling.
- Push notification service for reminders to another person's phone; local notifications only notify the iPhone running this app.
- FX rate source and explicit exchange-rate snapshots for cross-currency reporting.
- Agreement-specific calculation schedules and review of Islamic finance/legal terms.
- QA, accessibility, privacy disclosures and App Store review.

This bundle is source code, not a signed IPA and cannot be installed by tapping the ZIP on an iPhone.
