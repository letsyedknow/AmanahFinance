import SwiftUI
import UIKit
import UserNotifications

private struct SMSReminderRegistration: Encodable {
    let phone: String
    let name: String
    let amount: Double
    let currency: String
    let consent: Bool
    let enabled: Bool
}

private struct SMSReminderPaidMonth: Encodable {
    let month: String
}

enum SMSReminderService {
    static func register(baseURL: String, token: String, phone: String, name: String,
                         amount: Double, currency: String) async throws {
        let url = try endpoint(baseURL, path: "/api/reminders")
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(
            SMSReminderRegistration(phone: phone, name: name, amount: amount,
                                    currency: currency, consent: true, enabled: true)
        )
        try await validate(request)
    }

    static func disable(baseURL: String, token: String) async throws {
        let url = try endpoint(baseURL, path: "/api/reminders")
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        try await validate(request)
    }

    static func sendTest(baseURL: String, token: String) async throws {
        let url = try endpoint(baseURL, path: "/api/reminders/test")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        try await validate(request)
    }

    static func markPaid(month: String) async {
        let defaults = UserDefaults.standard
        guard let baseURL = defaults.string(forKey: "smsBackendURL"),
              let token = defaults.string(forKey: "smsAPIToken"),
              !baseURL.isEmpty, !token.isEmpty else { return }
        do {
            let url = try endpoint(baseURL, path: "/api/reminders/paid")
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.httpBody = try JSONEncoder().encode(SMSReminderPaidMonth(month: month))
            try await validate(request)
        } catch {
            print("Could not sync paid installment to SMS service: \(error)")
        }
    }

    private static func endpoint(_ baseURL: String, path: String) throws -> URL {
        guard let base = URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let relativeURL = URL(string: path, relativeTo: base),
              let url = URL(string: relativeURL.absoluteString),
              url.scheme == "https" || url.scheme == "http" else {
            throw URLError(.badURL)
        }
        return url
    }

    private static func validate(_ request: URLRequest) async throws {
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
    }
}

// Amanah Finance — iOS MVP
// Local-first prototype. No bank credentials or payment collection are handled.

struct Person: Identifiable, Codable {
    var id = UUID()
    var name: String
    var phone: String
    var email: String? = nil
    var upiID: String
    var currency: String
    var relationship: String
    var openingAmount: Double
    var direction: String // "Receivable" or "Payable"
}

struct LedgerEntry: Identifiable, Codable {
    var id = UUID()
    var personID: UUID
    var date: Date
    var amount: Double
    var currency: String
    var kind: String // Credit, Debit, Repayment received, Repayment made
    var note: String
}

struct Installment: Identifiable, Codable {
    var id = UUID()
    var dueDate: Date
    var amount: Double
    var status: String // Unverified, Missed, Paid, Upcoming
    var note: String = ""
}

struct FinanceAgreement: Identifiable, Codable {
    var id = UUID()
    var title: String
    var type: String
    var currency: String
    var assetValue: Double
    var partyContribution: Double
    var termMonths: Int
    var monthlyPayment: Double
    var notes: String
}

@MainActor
final class FinanceStore: ObservableObject {
    @Published var people: [Person] = []
    @Published var entries: [LedgerEntry] = []
    @Published var installments: [Installment] = []
    @Published var agreements: [FinanceAgreement] = []

    private let fileName = "amanah-finance-data.json"

    init() {
        load()
        if people.isEmpty {
            seed()
            save()
        }
    }

    var payer: Person? { people.first(where: { $0.name == "Monthly repayment contact" }) }
    var confirmedReceived: Double {
        entries.filter { $0.kind == "Repayment received" }.reduce(0) { $0 + $1.amount }
    }
    var principal: Double { payer?.openingAmount ?? 6_000_000 }
    var outstanding: Double { max(0, principal - confirmedReceived) }

    func addPerson(_ person: Person) {
        people.append(person); save()
    }

    // Remove a person and their associated ledger entries together.
    // This prevents orphaned transactions from remaining in the local ledger.
    func deletePerson(_ person: Person) {
        people.removeAll { $0.id == person.id }
        entries.removeAll { $0.personID == person.id }
        save()
    }

    func addEntry(_ entry: LedgerEntry) {
        entries.append(entry)
        if entry.kind == "Repayment received" {
            if let index = installments.firstIndex(where: {
                Calendar.current.isDate($0.dueDate, equalTo: entry.date, toGranularity: .month) &&
                $0.status != "Paid"
            }), entry.amount >= installments[index].amount {
                installments[index].status = "Paid"
                let formatter = DateFormatter()
                formatter.dateFormat = "yyyy-MM"
                let paidMonth = formatter.string(from: installments[index].dueDate)
                Task { await SMSReminderService.markPaid(month: paidMonth) }
            }
        }
        save()
    }
    func setStatus(_ installment: Installment, _ status: String) {
        guard let i = installments.firstIndex(where: { $0.id == installment.id }) else { return }
        installments[i].status = status
        save()
        if status == "Paid" {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM"
            Task { await SMSReminderService.markPaid(month: formatter.string(from: installment.dueDate)) }
        }
    }
    func addAgreement(_ agreement: FinanceAgreement) {
        agreements.append(agreement); save()
    }

    func save() {
        let data = StoreData(people: people, entries: entries, installments: installments, agreements: agreements)
        do {
            let url = try dataURL()
            let encoded = try JSONEncoder().encode(data)
            try encoded.write(to: url, options: .atomic)
        } catch { print("Save failed: \(error)") }
    }
    private func load() {
        do {
            let url = try dataURL()
            let data = try Data(contentsOf: url)
            let decoded = try JSONDecoder().decode(StoreData.self, from: data)
            people = decoded.people; entries = decoded.entries
            installments = decoded.installments; agreements = decoded.agreements
        } catch { }
    }
    private func dataURL() throws -> URL {
        let dir = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return dir.appendingPathComponent(fileName)
    }
    private func seed() {
        let contact = Person(name: "Monthly repayment contact", phone: "+919800172410",
                             upiID: "khankgp@axl", currency: "INR",
                             relationship: "Personal receivable", openingAmount: 6_000_000,
                             direction: "Receivable")
        people = [contact]
        let cal = Calendar(identifier: .gregorian)
        for year in 2025...2026 {
            for month in 1...12 {
                guard let date = cal.date(from: DateComponents(year: year, month: month, day: 25)) else { continue }
                if date < cal.date(from: DateComponents(year: 2025, month: 10, day: 1))! { continue }
                if date > cal.date(from: DateComponents(year: 2026, month: 12, day: 25))! { continue }
                let status = (year == 2025 && month == 11) ? "Missed" :
                    (year == 2026 && month == 12) ? "Upcoming" : "Unverified"
                installments.append(Installment(dueDate: date, amount: 50_000, status: status))
            }
        }
    }
}

struct StoreData: Codable {
    var people: [Person]
    var entries: [LedgerEntry]
    var installments: [Installment]
    var agreements: [FinanceAgreement]
}

@MainActor
final class ReminderManager: ObservableObject {
    @Published var enabled = false
    func requestAndSchedule() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            DispatchQueue.main.async {
                self.enabled = granted
                if granted { self.schedule() }
            }
        }
    }
    func schedule() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["amanah-20", "amanah-24", "amanah-25", "amanah-26"])
        let messages: [(Int, String, String)] = [
            (20, "Upcoming repayment", "₹50,000 repayment is due on the 25th."),
            (24, "Repayment due tomorrow", "Please follow up on the ₹50,000 installment."),
            (25, "Repayment due today", "The ₹50,000 installment is due today."),
            (26, "Repayment overdue", "Check whether the ₹50,000 installment was received.")
        ]
        for (day, title, body) in messages {
            var date = DateComponents()
            date.day = day; date.hour = 9; date.minute = 0
            let content = UNMutableNotificationContent()
            content.title = title; content.body = body; content.sound = .default
            let trigger = UNCalendarNotificationTrigger(dateMatching: date, repeats: true)
            center.add(UNNotificationRequest(identifier: "amanah-\(day)", content: content, trigger: trigger))
        }
    }
}

@main
struct AmanahFinanceApp: App {
    @StateObject private var store = FinanceStore()
    var body: some Scene {
        WindowGroup { MainTabView().environmentObject(store).tint(Color(red: 0.08, green: 0.34, blue: 0.27)) }
    }
}

struct MainTabView: View {
    var body: some View {
        TabView {
            DashboardView().tabItem { Label("Home", systemImage: "square.grid.2x2") }
            PeopleView().tabItem { Label("People", systemImage: "person.2") }
            ActivityView().tabItem { Label("Activity", systemImage: "list.bullet.rectangle") }
            SettingsView().tabItem { Label("Reminders", systemImage: "bell") }
        }
    }
}

struct DashboardView: View {

    @EnvironmentObject var store: FinanceStore

    private func money(_ amount: Double, currency: String) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        formatter.maximumFractionDigits = 2
        formatter.minimumFractionDigits = 0
        return formatter.string(from: NSNumber(value: amount))
            ?? "\(currency) \(amount)"
    }

    // Calculate each person's remaining balance independently.
    private func balance(for person: Person) -> Double {
        let payments = store.entries.filter {
            $0.personID == person.id
        }

        let received = payments
            .filter { $0.kind == "Repayment received" }
            .reduce(0.0) { $0 + $1.amount }

        let paid = payments
            .filter { $0.kind == "Repayment made" }
            .reduce(0.0) { $0 + $1.amount }

        if person.direction == "Receivable" {
            return max(0, person.openingAmount - received)
        } else {
            return max(0, person.openingAmount - paid)
        }
    }

    // Total amount already recorded against this person's account.
    private func settledAmount(for person: Person) -> Double {
        store.entries
            .filter {
                $0.personID == person.id &&
                (person.direction == "Receivable"
                    ? $0.kind == "Repayment received"
                    : $0.kind == "Repayment made")
            }
            .reduce(0.0) { $0 + $1.amount }
    }

    private func currencies(for direction: String) -> [String] {
        Array(Set(
            store.people
                .filter { $0.direction == direction }
                .map { $0.currency }
        )).sorted()
    }

    private func total(for direction: String, currency: String) -> Double {
        store.people
            .filter {
                $0.direction == direction &&
                $0.currency == currency
            }
            .reduce(0.0) {
                $0 + balance(for: $1)
            }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {

                    // Header
                    VStack(alignment: .leading, spacing: 8) {
                        Text("AMANAH FINANCE")
                            .font(.caption.weight(.bold))
                            .tracking(2)
                            .foregroundStyle(.white.opacity(0.75))

                        Text("Your money, entrusted.")
                            .font(.title2.bold())
                            .foregroundStyle(.white)

                        Text("Your complete financial overview")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.8))
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        Color(red: 0.06, green: 0.23, blue: 0.18),
                        in: RoundedRectangle(cornerRadius: 24)
                    )

                    // Receivable and payable summary
                    HStack(spacing: 12) {

                        summaryCard(
                            title: "Receivables",
                            direction: "Receivable",
                            icon: "arrow.down.left",
                            color: .green
                        )

                        summaryCard(
                            title: "Payables",
                            direction: "Payable",
                            icon: "arrow.up.right",
                            color: .red
                        )
                    }

                    // Currency-wise totals
                    currencySection(
                        title: "Receivables by currency",
                        direction: "Receivable",
                        color: .green
                    )

                    currencySection(
                        title: "Payables by currency",
                        direction: "Payable",
                        color: .red
                    )

                    // All people
                    VStack(alignment: .leading, spacing: 12) {

                        HStack {
                            Text("Person-wise overview")
                                .font(.title3.bold())

                            Spacer()

                            Text("\(store.people.count) accounts")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        ForEach(store.people) { person in

                            NavigationLink {
                                PersonDetailView(person: person)
                            } label: {

                                HStack(spacing: 12) {

                                    Image(systemName: "person.crop.circle.fill")
                                        .font(.system(size: 34))
                                        .foregroundStyle(
                                            person.direction == "Receivable"
                                            ? .green : .red
                                        )

                                    VStack(alignment: .leading, spacing: 5) {

                                        Text(person.name)
                                            .font(.headline)
                                            .foregroundStyle(.primary)

                                        Text(
                                            "\(person.direction) • \(person.currency)"
                                        )
                                        .font(.caption)
                                        .foregroundStyle(.secondary)

                                        if !person.phone.isEmpty {
                                            Text(person.phone)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }

                                    Spacer()

                                    VStack(alignment: .trailing, spacing: 5) {

                                        Text(
                                            money(
                                                balance(for: person),
                                                currency: person.currency
                                            )
                                        )
                                        .font(.headline)
                                        .foregroundStyle(.primary)

                                        Text("Outstanding")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(
                                                person.direction == "Receivable"
                                                ? .green : .red
                                            )

                                        Text(
                                            "\(person.direction == "Receivable" ? "Received" : "Paid"): \(money(settledAmount(for: person), currency: person.currency))"
                                        )
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    }

                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(14)
                                .background(
                                    Color(uiColor: .secondarySystemGroupedBackground),
                                    in: RoundedRectangle(cornerRadius: 16)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    // Primary repayment schedule
                    VStack(alignment: .leading, spacing: 10) {

                        Text("Upcoming collections")
                            .font(.headline)

                        if let next = store.installments.first(
                            where: { $0.status == "Upcoming" }
                        ) {

                            HStack {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(
                                        next.dueDate.formatted(
                                            date: .long,
                                            time: .omitted
                                        )
                                    )
                                    .font(.headline)

                                    Text("Monthly repayment contact")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                Text(money(next.amount, currency: "INR"))
                                    .font(.headline)
                            }
                            .padding()
                            .background(
                                Color(uiColor: .secondarySystemGroupedBackground),
                                in: RoundedRectangle(cornerRadius: 16)
                            )
                        }
                    }

                }
                .padding()
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Overview")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    // Summary card
    private func summaryCard(
        title: String,
        direction: String,
        icon: String,
        color: Color
    ) -> some View {

        VStack(alignment: .leading, spacing: 10) {

            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(color)

            Text(title)
                .font(.headline)

            let codes = currencies(for: direction)

            if codes.isEmpty {
                Text("No accounts")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(codes, id: \.self) { code in
                    Text(money(total(for: direction, currency: code), currency: code))
                        .font(.subheadline.bold())
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }

        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 18)
        )
    }

    // Currency breakdown
    private func currencySection(
        title: String,
        direction: String,
        color: Color
    ) -> some View {

        let codes = currencies(for: direction)

        return VStack(alignment: .leading, spacing: 10) {

            Text(title)
                .font(.headline)

            if codes.isEmpty {
                Text("No \(direction.lowercased()) accounts yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(codes, id: \.self) { code in
                    HStack {
                        Text(code)
                            .font(.subheadline.weight(.semibold))

                        Spacer()

                        Text(
                            money(
                                total(for: direction, currency: code),
                                currency: code
                            )
                        )
                        .font(.subheadline.bold())
                        .foregroundStyle(color)
                    }
                    .padding(12)
                    .background(
                        Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 12)
                    )
                }
            }
        }
    }
}

struct PeopleView: View {
    @EnvironmentObject var store: FinanceStore
    @State private var showAdd = false
    @State private var personToDelete: Person?

    var body: some View {
        NavigationStack {
            List {
                ForEach(store.people) { p in
                    NavigationLink {
                        PersonDetailView(person: p)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(p.name).font(.headline)
                            Text("\(p.direction) • \(p.currency) • \(p.phone)").font(.caption).foregroundStyle(.secondary)
                            if !p.upiID.isEmpty { Text("UPI: \(p.upiID)").font(.caption2).foregroundStyle(.secondary) }
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            personToDelete = p
                        } label: {
                            Label("Remove", systemImage: "trash")
                        }
                    }
                }
            }
            .navigationTitle("People")
            .toolbar { Button { showAdd = true } label: { Image(systemName: "plus") } }
            .sheet(isPresented: $showAdd) { AddPersonView() }
            .confirmationDialog(
                "Remove this person?",
                isPresented: Binding(
                    get: { personToDelete != nil },
                    set: { if !$0 { personToDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Remove Person and Ledger", role: .destructive) {
                    if let person = personToDelete {
                        store.deletePerson(person)
                    }
                    personToDelete = nil
                }
                Button("Cancel", role: .cancel) {
                    personToDelete = nil
                }
            } message: {
                Text("This permanently removes the person and all ledger transactions associated with them from this iPhone. This action cannot be undone.")
            }
        }
    }
}

struct PersonDetailView: View {
    @EnvironmentObject var store: FinanceStore
    let person: Person
    var body: some View {
        List {
            Section("Account") {
                LabeledContent("Direction", value: person.direction)
                LabeledContent("Currency", value: person.currency)
                LabeledContent("Opening amount", value: String(format: "%@ %.2f", person.currency, person.openingAmount))
                LabeledContent("Phone", value: person.phone)
                if let email = person.email, !email.isEmpty {
                    LabeledContent("Email", value: email)
                }
                LabeledContent("UPI ID", value: person.upiID)
            }
            Section("Ledger entries") {
                ForEach(store.entries.filter { $0.personID == person.id }) { e in
                    HStack {
                        VStack(alignment: .leading) { Text(e.kind); Text(e.date.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary) }
                        Spacer(); Text("\(e.currency) \(e.amount, specifier: "%.2f")").bold()
                    }
                }
            }
        }.navigationTitle(person.name)
    }
}

struct AddPersonView: View {
    @EnvironmentObject var store: FinanceStore
    @Environment(\.dismiss) var dismiss
    @State private var name = ""
    @State private var phone = ""
    @State private var email = ""
    @State private var upi = ""
    @State private var currency = "INR"
    @State private var direction = "Receivable"
    @State private var amount = ""
    @State private var relationship = "Personal"
    private let currencies = ["INR", "USD", "AED", "BDT", "GBP", "EUR", "CAD", "AUD", "SAR"]
    var body: some View {
        NavigationStack {
            Form {
                Section("Person") {
                    TextField("Name", text: $name)
                    TextField("Phone", text: $phone).keyboardType(.phonePad)
                    TextField("Email address (optional)", text: $email)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("UPI ID /Zelle/ payment handle (optional)", text: $upi)
                }
                Section("Account") {
                    Picker("Relationship", selection: $relationship) { Text("Personal").tag("Personal"); Text("Business").tag("Business"); Text("Investment").tag("Investment") }
                    Picker("Account type", selection: $direction) { Text("Receivable").tag("Receivable"); Text("Payable").tag("Payable") }
                    Picker("Currency", selection: $currency) { ForEach(currencies, id: \.self) { Text($0).tag($0) } }
                    TextField("Opening amount", text: $amount).keyboardType(.decimalPad)
                }
            }.navigationTitle("Add person")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let value = Double(amount) ?? 0
                        let emailAddress = email.trimmingCharacters(in: .whitespacesAndNewlines)
                        store.addPerson(Person(name: name, phone: phone, email: emailAddress.isEmpty ? nil : emailAddress, upiID: upi, currency: currency, relationship: relationship, openingAmount: value, direction: direction))
                        dismiss()
                    }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

struct AgreementsView: View {
    @EnvironmentObject var store: FinanceStore
    @State private var showAdd = false
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Track partnership ownership, asset value, rent, equity buyout and payment schedules. Calculations are records, not a Shariah or legal certification.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(store.agreements) { a in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(a.title).font(.headline)
                        Text("\(a.type) • \(a.currency) • \(a.termMonths) months").font(.caption).foregroundStyle(.secondary)
                        Text("Monthly: \(a.currency) \(a.monthlyPayment, specifier: "%.2f")")
                    }
                }
            }.navigationTitle("Islamic Finance")
            .toolbar { Button { showAdd = true } label: { Image(systemName: "plus") } }
            .sheet(isPresented: $showAdd) { AddAgreementView() }
        }
    }
}

struct AddAgreementView: View {
    @EnvironmentObject var store: FinanceStore
    @Environment(\.dismiss) var dismiss
    @State private var title = ""
    @State private var type = "Diminishing Musharakah"
    @State private var currency = "INR"
    @State private var asset = ""
    @State private var contribution = ""
    @State private var term = "120"
    @State private var monthly = "50000"
    @State private var notes = ""
    var body: some View {
        NavigationStack {
            Form {
                TextField("Agreement name", text: $title)
                Picker("Structure", selection: $type) {
                    ForEach(["Diminishing Musharakah", "Musharakah", "Ijarah", "Mudarabah", "Murabaha", "Qard Hasan"], id: \.self) { Text($0) }
                }
                Picker("Currency", selection: $currency) { ForEach(["INR","USD","AED","BDT","GBP","EUR"], id: \.self) { Text($0) } }
                TextField("Asset / principal value", text: $asset).keyboardType(.decimalPad)
                TextField("Your contribution", text: $contribution).keyboardType(.decimalPad)
                TextField("Term (months)", text: $term).keyboardType(.numberPad)
                TextField("Monthly payment / rent", text: $monthly).keyboardType(.decimalPad)
                TextField("Agreement notes", text: $notes, axis: .vertical)
            }.navigationTitle("New agreement")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        store.addAgreement(FinanceAgreement(title: title.isEmpty ? type : title, type: type, currency: currency, assetValue: Double(asset) ?? 0, partyContribution: Double(contribution) ?? 0, termMonths: Int(term) ?? 120, monthlyPayment: Double(monthly) ?? 0, notes: notes))
                        dismiss()
                    }
                }
            }
        }
    }
}

struct ActivityView: View {
    @EnvironmentObject var store: FinanceStore
    @State private var selected: Installment?
    
    var body: some View {
        NavigationStack {
            List {
                Section("Monthly repayment schedule") {
                    ForEach(store.installments.sorted(by: { $0.dueDate < $1.dueDate })) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.dueDate.formatted(date: .abbreviated, time: .omitted)).font(.headline)
                                Text("₹50,000").font(.subheadline)
                            }
                            Spacer()
                            Menu {
                                Button("Mark paid") { store.setStatus(item, "Paid") }
                                Button("Mark missed") { store.setStatus(item, "Missed") }
                                Button("Mark unverified") { store.setStatus(item, "Unverified") }
                                Button("Record payment…") { selected = item }
                            } label: {
                                Text(item.status).font(.caption.weight(.semibold))
                                    .padding(.horizontal, 10).padding(.vertical, 6)
                                    .background(statusColor(item.status).opacity(0.14), in: Capsule())
                                    .foregroundStyle(statusColor(item.status))
                            }
                        }
                    }
                }
                Section("Ledger") {
                    if store.entries.isEmpty {
                        Text("No confirmed transactions yet. Record payments to update the outstanding balance.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(store.entries.sorted(by: { $0.date > $1.date })) { e in
                        HStack {
                            VStack(alignment: .leading) { Text(e.kind); Text(e.note).font(.caption).foregroundStyle(.secondary) }
                            Spacer(); Text("\(e.currency) \(e.amount, specifier: "%.2f")").bold()
                        }
                    }
                }
            }.navigationTitle("Activity")
                .sheet(item: $selected) { installment in
                    RecordPaymentView(installment: installment)
                        .environmentObject(store)
                }
        }
    }
    private func statusColor(_ status: String) -> Color {
        switch status { case "Paid": return .green; case "Missed": return .red; case "Upcoming": return .blue; default: return .orange }
    }
}

struct RecordPaymentView: View {
    @EnvironmentObject var store: FinanceStore
    @Environment(\.dismiss) var dismiss
    let installment: Installment
    @State private var amount = "50000"
    @State private var reference = ""
    @State private var date = Date()
    var body: some View {
        NavigationStack {
            Form {
                TextField("Amount received (INR)", text: $amount).keyboardType(.decimalPad)
                DatePicker("Received date", selection: $date, displayedComponents: .date)
                TextField("UPI transaction reference (optional)", text: $reference)
            }.navigationTitle("Record repayment")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let payer = store.payer else { dismiss(); return }
                        store.addEntry(LedgerEntry(personID: payer.id, date: date, amount: Double(amount) ?? 0, currency: "INR", kind: "Repayment received", note: reference))
                        dismiss()
                    }
                }
            }
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var store: FinanceStore
    @StateObject private var reminders = ReminderManager()
    @State private var receivingUPI = ""
    @State private var smsBackendURL = UserDefaults.standard.string(forKey: "smsBackendURL") ?? ""
    @State private var smsAPIToken = UserDefaults.standard.string(forKey: "smsAPIToken") ?? ""
    @State private var receiverSMSPhone = UserDefaults.standard.string(forKey: "receiverSMSPhone") ?? "+919800172410"
    @State private var receiverSMSName = UserDefaults.standard.string(forKey: "receiverSMSName") ?? "there"
    @State private var receiverSMSConsent = UserDefaults.standard.bool(forKey: "receiverSMSConsent")
    @State private var smsStatus = ""
    @State private var smsWorking = false
    @State private var showUPI = false
    private var collectionLink: URL? {
        let saved = UserDefaults.standard.string(forKey: "receivingUPI") ?? receivingUPI
        guard !saved.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "upi"
        components.host = "pay"
        components.queryItems = [
            URLQueryItem(name: "pa", value: saved),
            URLQueryItem(name: "pn", value: "Amanah Finance"),
            URLQueryItem(name: "am", value: "50000"),
            URLQueryItem(name: "cu", value: "INR"),
            URLQueryItem(name: "tn", value: "Monthly repayment")
        ]
        return components.url
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("Monthly reminders") {
                    Label("20th — Upcoming payment", systemImage: "bell")
                    Label("24th — Due tomorrow", systemImage: "bell.badge")
                    Label("25th — Due today", systemImage: "calendar")
                    Label("26th — Overdue follow-up", systemImage: "exclamationmark.circle")
                    Button("Enable / refresh reminders") { reminders.requestAndSchedule() }
                    Text("Notifications are scheduled locally on this iPhone at 9:00 AM. Allow notifications when iOS asks.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Receiver SMS reminders") {
                    TextField("SMS backend URL (HTTPS)", text: $smsBackendURL)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                    SecureField("SMS API token", text: $smsAPIToken)
                        .textInputAutocapitalization(.never)
                    TextField("Receiver name", text: $receiverSMSName)
                    TextField("Receiver phone (+country code)", text: $receiverSMSPhone)
                        .keyboardType(.phonePad)
                    Toggle("Receiver has agreed to SMS reminders", isOn: $receiverSMSConsent)
                    Text("Only enable this after the receiver has explicitly agreed. Messages are sent on the 20th, 24th, 25th and 26th at 9:00 AM in the backend's configured timezone. The receiver can opt out by replying STOP where supported by the SMS provider.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button(smsWorking ? "Connecting…" : "Enable receiver SMS reminders") {
                        Task {
                            smsWorking = true
                            smsStatus = ""
                            UserDefaults.standard.set(smsBackendURL, forKey: "smsBackendURL")
                            UserDefaults.standard.set(smsAPIToken, forKey: "smsAPIToken")
                            UserDefaults.standard.set(receiverSMSPhone, forKey: "receiverSMSPhone")
                            UserDefaults.standard.set(receiverSMSName, forKey: "receiverSMSName")
                            UserDefaults.standard.set(receiverSMSConsent, forKey: "receiverSMSConsent")
                            do {
                                try await SMSReminderService.register(
                                    baseURL: smsBackendURL,
                                    token: smsAPIToken,
                                    phone: receiverSMSPhone,
                                    name: receiverSMSName,
                                    amount: store.installments.first?.amount ?? 50000,
                                    currency: "INR"
                                )
                                smsStatus = "Receiver SMS reminders are enabled on the backend."
                            } catch {
                                smsStatus = "Could not enable SMS reminders. Check the backend URL, token and server status."
                            }
                            smsWorking = false
                        }
                    }
                    .disabled(smsWorking || !receiverSMSConsent || smsBackendURL.isEmpty || smsAPIToken.isEmpty || receiverSMSPhone.isEmpty)
                    Button(smsWorking ? "Sending…" : "Send test SMS to receiver") {
                        Task {
                            smsWorking = true
                            do {
                                try await SMSReminderService.sendTest(baseURL: smsBackendURL, token: smsAPIToken)
                                smsStatus = "Test SMS accepted by the SMS provider. Check the receiver's phone and provider delivery logs."
                            } catch {
                                smsStatus = "Test SMS failed. Confirm reminders are enabled and the backend/Twilio configuration is valid."
                            }
                            smsWorking = false
                        }
                    }
                    .disabled(smsWorking || smsBackendURL.isEmpty || smsAPIToken.isEmpty)

                    Button("Disable receiver SMS reminders", role: .destructive) {
                        Task {
                            smsWorking = true
                            do {
                                try await SMSReminderService.disable(baseURL: smsBackendURL, token: smsAPIToken)
                                smsStatus = "Receiver SMS reminders disabled."
                            } catch {
                                smsStatus = "Could not disable SMS reminders. Check the backend connection."
                            }
                            smsWorking = false
                        }
                    }
                    .disabled(smsWorking || smsBackendURL.isEmpty || smsAPIToken.isEmpty)
                    if !smsStatus.isEmpty {
                        Text(smsStatus).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section("UPI collection") {
                    Text("Payer UPI: khankgp@axl")
                    Text("Payer phone: +91 98001 72410")
                    TextField("Your receiving UPI ID", text: $receivingUPI)
                    Button("Save receiving UPI ID") { UserDefaults.standard.set(receivingUPI, forKey: "receivingUPI") }
                    if let link = collectionLink {
                        ShareLink(item: link) {
                            Label("Share ₹50,000 payment link with payer", systemImage: "square.and.arrow.up")
                        }
                    } else {
                        Text("Add your own receiving UPI ID to create a payment link for the payer.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Text("The shared UPI link must use your receiving UPI ID as the payee. The payer opens it on their phone and authorizes payment. This MVP does not send a bank-side collect request or verify settlement.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Data & privacy") {
                    Text("Your records are stored locally on this iPhone in this MVP. Back up your device. Cloud sync, authentication and encrypted export are future production tasks.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }.navigationTitle("Reminders & Settings")
            .onAppear { receivingUPI = UserDefaults.standard.string(forKey: "receivingUPI") ?? "" }
        }
    }
}
