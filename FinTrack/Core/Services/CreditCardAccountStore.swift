import Foundation
import Observation
import PDFKit

// MARK: - Credit Card Account Side-Store Models

/// Billing option for a one-time Easy Payment Plan (EPP) processing fee.
enum CreditCardOneTimeFeeBilling: String, Codable, CaseIterable, Sendable {
    case firstStatement = "firstStatement"
    case spreadMonthly  = "spreadMonthly"

    var label: String {
        switch self {
        case .firstStatement: return "1st Statement"
        case .spreadMonthly:  return "Spread Monthly"
        }
    }
}

/// Statement-driven payment details for an `Account` whose `type == .creditCard`.
struct CreditCardStatementDetails: Codable, Hashable, Sendable, Identifiable {
    var id: UUID
    var statementDate: Date
    var paymentDueDate: Date
    var outstandingAsPerStatement: Double
    var amountToAvoidCharges: Double
    var minimumAmountDue: Double
    var sourceLabel: String
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        statementDate: Date,
        paymentDueDate: Date,
        outstandingAsPerStatement: Double,
        amountToAvoidCharges: Double,
        minimumAmountDue: Double,
        sourceLabel: String = "Manual Statement",
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.statementDate = statementDate
        self.paymentDueDate = paymentDueDate
        self.outstandingAsPerStatement = max(0, outstandingAsPerStatement)
        self.amountToAvoidCharges = max(0, amountToAvoidCharges)
        self.minimumAmountDue = max(0, minimumAmountDue)
        self.sourceLabel = sourceLabel
        self.updatedAt = updatedAt
    }

    /// Days from start of today until `paymentDueDate` (negative if overdue).
    nonisolated func daysUntilDue(reference: Date = Date()) -> Int {
        let cal = Calendar.current
        let start = cal.startOfDay(for: reference)
        let due = cal.startOfDay(for: paymentDueDate)
        return cal.dateComponents([.day], from: start, to: due).day ?? 0
    }
}

/// Per-transaction Easy to Installment (EPP) plan with percentage-based
/// one-time and monthly fees.
struct CreditCardInstallmentPlan: Codable, Hashable, Sendable, Identifiable {
    var id: UUID { transactionId }
    var transactionId: UUID
    var principal: Double
    var months: Int
    var paidMonths: Int
    /// Percentage of principal charged once (e.g. `1.5` = 1.5%).
    var oneTimeFeePercent: Double
    /// Flat monthly percentage of principal per month (e.g. `0.75` = 0.75%/mo).
    var monthlyFeePercent: Double
    var oneTimeFeeBilling: CreditCardOneTimeFeeBilling
    var startDate: Date

    init(
        transactionId: UUID,
        principal: Double,
        months: Int,
        paidMonths: Int = 0,
        oneTimeFeePercent: Double = 0,
        monthlyFeePercent: Double = 0,
        oneTimeFeeBilling: CreditCardOneTimeFeeBilling = .firstStatement,
        startDate: Date = Date()
    ) {
        self.transactionId = transactionId
        self.principal = max(0, principal)
        self.months = max(1, months)
        self.paidMonths = min(max(0, paidMonths), max(1, months))
        self.oneTimeFeePercent = max(0, oneTimeFeePercent)
        self.monthlyFeePercent = max(0, monthlyFeePercent)
        self.oneTimeFeeBilling = oneTimeFeeBilling
        self.startDate = startDate
    }

    nonisolated var oneTimeFeeAmount: Double {
        principal * (oneTimeFeePercent / 100.0)
    }

    nonisolated var monthlyFeeAmount: Double {
        principal * (monthlyFeePercent / 100.0)
    }

    nonisolated var totalMonthlyFees: Double {
        monthlyFeeAmount * Double(months)
    }

    nonisolated var totalFees: Double {
        oneTimeFeeAmount + totalMonthlyFees
    }

    nonisolated var totalRepayment: Double {
        principal + totalFees
    }

    nonisolated var monthlyInstallment: Double {
        let count = Double(max(months, 1))
        switch oneTimeFeeBilling {
        case .firstStatement:
            return (principal + totalMonthlyFees) / count
        case .spreadMonthly:
            return totalRepayment / count
        }
    }

    nonisolated var firstStatementPayment: Double {
        switch oneTimeFeeBilling {
        case .firstStatement:
            return monthlyInstallment + oneTimeFeeAmount
        case .spreadMonthly:
            return monthlyInstallment
        }
    }

    nonisolated var remainingMonths: Int {
        max(months - paidMonths, 0)
    }

    nonisolated var remainingAmount: Double {
        Double(remainingMonths) * monthlyInstallment
    }

    nonisolated var progress: Double {
        guard months > 0 else { return 0 }
        return min(max(Double(paidMonths) / Double(months), 0), 1)
    }
}

/// Side-store record for an `Account` with `type == .creditCard`.
///
/// Stored outside SwiftData (keyed by `Account.id`) so adding credit card
/// features never forces a schema bump that wipes existing user data.
/// Backed up inside `FinTrackBackup.creditCardAccountProfiles` and cleared by
/// `DataResetService.wipeDerivedData()`.
struct CreditCardAccountProfile: Codable, Hashable, Sendable, Identifiable {
    var id: UUID { accountId }
    var accountId: UUID
    var creditLimit: Double
    var statementDay: Int
    var latestStatement: CreditCardStatementDetails?
    var statementHistory: [CreditCardStatementDetails]
    var installmentPlans: [UUID: CreditCardInstallmentPlan]

    init(
        accountId: UUID,
        creditLimit: Double = 0,
        statementDay: Int = 1,
        latestStatement: CreditCardStatementDetails? = nil,
        statementHistory: [CreditCardStatementDetails] = [],
        installmentPlans: [UUID: CreditCardInstallmentPlan] = [:]
    ) {
        self.accountId = accountId
        self.creditLimit = max(0, creditLimit)
        self.statementDay = min(max(statementDay, 1), 28)
        self.latestStatement = latestStatement
        self.statementHistory = statementHistory
        self.installmentPlans = installmentPlans
    }
}

/// Live derived metrics for a credit-card `Account`.
struct CreditCardAccountMetrics: Sendable {
    let creditLimit: Double
    let totalOutstanding: Double
    let availableBalance: Double
    let utilization: Double
    let statementRemaining: Double
    let unbilledSpend: Double
    let unbilledInstallmentFees: Double
    let paymentsSinceStatement: Double
    let remainingToAvoidCharges: Double
    let remainingMinimumDue: Double
    let activeInstallmentCount: Int
    let monthlyInstallmentCommitment: Double
}

// MARK: - Side Store

@Observable
@MainActor
final class CreditCardAccountStore {
    static let shared = CreditCardAccountStore()

    private let storageKey = "ft_credit_card_account_profiles_v1"

    /// Keyed by `Account.id`. Mutating this dictionary notifies SwiftUI views
    /// observing `CreditCardAccountStore.shared`.
    private(set) var profiles: [UUID: CreditCardAccountProfile] = [:]

    private init() {
        load()
    }

    // MARK: - Queries

    func profile(for accountId: UUID) -> CreditCardAccountProfile {
        profiles[accountId] ?? CreditCardAccountProfile(accountId: accountId)
    }

    func hasProfile(for accountId: UUID) -> Bool {
        profiles[accountId] != nil
    }

    func installmentPlan(for transactionId: UUID, accountId: UUID) -> CreditCardInstallmentPlan? {
        profiles[accountId]?.installmentPlans[transactionId]
    }

    func allProfiles() -> [CreditCardAccountProfile] {
        Array(profiles.values)
    }

    // MARK: - Mutations

    func updateLimitAndCycle(for accountId: UUID, creditLimit: Double, statementDay: Int) {
        var p = profile(for: accountId)
        p.creditLimit = max(0, creditLimit)
        p.statementDay = min(max(statementDay, 1), 28)
        profiles[accountId] = p
        save()
    }

    func applyStatement(_ statement: CreditCardStatementDetails, for accountId: UUID) {
        var p = profile(for: accountId)
        if let previous = p.latestStatement {
            p.statementHistory.insert(previous, at: 0)
            if p.statementHistory.count > 12 {
                p.statementHistory = Array(p.statementHistory.prefix(12))
            }
        }
        p.latestStatement = statement
        profiles[accountId] = p
        save()
    }

    func setInstallmentPlan(_ plan: CreditCardInstallmentPlan, for accountId: UUID) {
        var p = profile(for: accountId)
        p.installmentPlans[plan.transactionId] = plan
        profiles[accountId] = p
        save()
    }

    func advanceInstallmentPaidMonth(transactionId: UUID, accountId: UUID, delta: Int = 1) {
        guard var p = profiles[accountId], var plan = p.installmentPlans[transactionId] else { return }
        plan.paidMonths = min(max(plan.paidMonths + delta, 0), plan.months)
        p.installmentPlans[transactionId] = plan
        profiles[accountId] = p
        save()
    }

    func removeInstallmentPlan(for transactionId: UUID, accountId: UUID) {
        guard var p = profiles[accountId] else { return }
        p.installmentPlans.removeValue(forKey: transactionId)
        profiles[accountId] = p
        save()
    }

    func removeProfile(for accountId: UUID) {
        guard profiles.removeValue(forKey: accountId) != nil else { return }
        save()
    }

    /// Used by backup restore. In replace mode wipes existing entries first;
    /// in merge mode preserves existing profiles unless absent.
    func restoreProfiles(_ incoming: [CreditCardAccountProfile], replaceExisting: Bool) {
        if replaceExisting {
            profiles = Dictionary(uniqueKeysWithValues: incoming.map { ($0.accountId, $0) })
        } else {
            for p in incoming where profiles[p.accountId] == nil {
                profiles[p.accountId] = p
            }
        }
        save()
    }

    func clearAll() {
        profiles = [:]
        UserDefaults.standard.removeObject(forKey: storageKey)
    }

    // MARK: - Derived Metrics

    /// Computes Credit Limit, Total Outstanding, Available Balance, and
    /// statement-relative balances for a credit-card `Account`.
    ///
    /// - When a statement is present, `Total Outstanding` starts from
    ///   `statement.outstandingAsPerStatement`, subtracts payments posted on/after
    ///   `statementDate`, and adds unbilled expenses (and any unbilled EPP fees)
    ///   posted strictly after `statementDate`.
    /// - Before any statement is supplied, falls back to the ledger balance
    ///   (`abs(account.balance)` when negative, matching FinTrack's expense sign
    ///   convention) plus any active EPP fees.
    func metrics(for account: Account, incomingTransfers: [Transaction] = []) -> CreditCardAccountMetrics {
        let p = profile(for: account.id)
        let fx = CurrencyService.shared
        let cal = Calendar.current

        let postedOwn = account.transactions.filter { !$0.isPending && !$0.isScheduled }
        let postedIncoming = incomingTransfers.filter {
            !$0.isPending && !$0.isScheduled && $0.type == .transfer && $0.toAccount?.id == account.id
        }

        // Sync active EPP plans with existing transactions so deleted
        // transactions don't inflate commitments.
        let ownById = Dictionary(uniqueKeysWithValues: account.transactions.map { ($0.id, $0) })
        let activePlans: [(Transaction, CreditCardInstallmentPlan)] = p.installmentPlans.values.compactMap { plan in
            guard let tx = ownById[plan.transactionId], tx.type == .expense else { return nil }
            return (tx, plan)
        }
        let monthlyEppCommit = activePlans.reduce(0.0) { sum, pair in
            let (_, plan) = pair
            return sum + (plan.remainingMonths > 0 ? plan.monthlyInstallment : 0)
        }

        let totalOutstanding: Double
        let statementRemaining: Double
        let unbilledSpend: Double
        let unbilledFees: Double
        let paymentsSinceStmt: Double
        let remainingAvoid: Double
        let remainingMin: Double

        if let stmt = p.latestStatement {
            let stmtDayStart = cal.startOfDay(for: stmt.statementDate)

            unbilledSpend = postedOwn
                .filter { $0.type == .expense && cal.startOfDay(for: $0.date) > stmtDayStart }
                .reduce(0.0) { $0 + fx.convert($1.amount, from: $1.currency, to: account.currency) }

            let directPayments = postedOwn
                .filter { $0.type == .income && cal.startOfDay(for: $0.date) >= stmtDayStart }
                .reduce(0.0) { $0 + fx.convert($1.amount, from: $1.currency, to: account.currency) }

            let transferPayments = postedIncoming
                .filter { cal.startOfDay(for: $0.date) >= stmtDayStart }
                .reduce(0.0) { $0 + fx.convert($1.amount, from: $1.currency, to: account.currency) }

            paymentsSinceStmt = directPayments + transferPayments

            unbilledFees = activePlans.reduce(0.0) { sum, pair in
                let (tx, plan) = pair
                guard cal.startOfDay(for: tx.date) > stmtDayStart else { return sum }
                return sum + fx.convert(plan.totalFees, from: tx.currency, to: account.currency)
            }

            statementRemaining = max(stmt.outstandingAsPerStatement - paymentsSinceStmt, 0)
            totalOutstanding = max(statementRemaining + unbilledSpend + unbilledFees, 0)
            remainingAvoid = max(stmt.amountToAvoidCharges - paymentsSinceStmt, 0)
            remainingMin = max(stmt.minimumAmountDue - paymentsSinceStmt, 0)
        } else {
            // FinTrack expenses subtract from `balance` (negative = owed), while
            // older versions of AddAccountView only accepted positive opening
            // balances. If there are no transactions yet and balance > 0, treat
            // it as the opening outstanding amount rather than zero.
            let ledgerOwed: Double
            if account.balance < 0 {
                ledgerOwed = abs(account.balance)
            } else if account.transactions.isEmpty && account.balance > 0 {
                ledgerOwed = account.balance
            } else {
                ledgerOwed = 0
            }
            let planFees = activePlans.reduce(0.0) { sum, pair in
                let (tx, plan) = pair
                return sum + fx.convert(plan.totalFees, from: tx.currency, to: account.currency)
            }
            statementRemaining = 0
            unbilledSpend = ledgerOwed
            unbilledFees = planFees
            paymentsSinceStmt = 0
            totalOutstanding = max(ledgerOwed + planFees, 0)
            remainingAvoid = 0
            remainingMin = 0
        }

        let available = max(p.creditLimit - totalOutstanding, 0)
        let util = p.creditLimit > 0 ? totalOutstanding / p.creditLimit : 0

        return CreditCardAccountMetrics(
            creditLimit: p.creditLimit,
            totalOutstanding: totalOutstanding,
            availableBalance: available,
            utilization: util,
            statementRemaining: statementRemaining,
            unbilledSpend: unbilledSpend,
            unbilledInstallmentFees: unbilledFees,
            paymentsSinceStatement: paymentsSinceStmt,
            remainingToAvoidCharges: remainingAvoid,
            remainingMinimumDue: remainingMin,
            activeInstallmentCount: activePlans.count,
            monthlyInstallmentCommitment: monthlyEppCommit
        )
    }

    /// Computes Credit Limit, Total Outstanding, Available Balance, and
    /// statement-driven payment details for legacy standalone `CreditCard`
    /// records (created via `AddCreditCardView`), keeping full parity with
    /// `Account(type: .creditCard)`.
    func metrics(for card: CreditCard, matchingTransactions: [Transaction] = []) -> CreditCardAccountMetrics {
        let p = profile(for: card.id)
        let fx = CurrencyService.shared
        let cal = Calendar.current

        let effectiveLimit = p.creditLimit > 0 ? p.creditLimit : card.creditLimit
        let posted = matchingTransactions.filter { !$0.isPending && !$0.isScheduled }
        let byId = Dictionary(uniqueKeysWithValues: matchingTransactions.map { ($0.id, $0) })

        let activePlans: [(Transaction, CreditCardInstallmentPlan)] = p.installmentPlans.values.compactMap { plan in
            guard let tx = byId[plan.transactionId], tx.type == .expense else { return nil }
            return (tx, plan)
        }
        let monthlyEppCommit = activePlans.reduce(0.0) { sum, pair in
            sum + (pair.1.remainingMonths > 0 ? pair.1.monthlyInstallment : 0)
        }

        let totalOutstanding: Double
        let statementRemaining: Double
        let unbilledSpend: Double
        let unbilledFees: Double
        let paymentsSinceStmt: Double
        let remainingAvoid: Double
        let remainingMin: Double

        if let stmt = p.latestStatement {
            let stmtDayStart = cal.startOfDay(for: stmt.statementDate)
            unbilledSpend = posted
                .filter { $0.type == .expense && cal.startOfDay(for: $0.date) > stmtDayStart }
                .reduce(0.0) { $0 + fx.convert($1.amount, from: $1.currency, to: card.currency) }
            paymentsSinceStmt = posted
                .filter { ($0.type == .income || $0.type == .transfer) && cal.startOfDay(for: $0.date) >= stmtDayStart }
                .reduce(0.0) { $0 + fx.convert($1.amount, from: $1.currency, to: card.currency) }
            unbilledFees = activePlans.reduce(0.0) { sum, pair in
                let (tx, plan) = pair
                guard cal.startOfDay(for: tx.date) > stmtDayStart else { return sum }
                return sum + fx.convert(plan.totalFees, from: tx.currency, to: card.currency)
            }
            statementRemaining = max(stmt.outstandingAsPerStatement - paymentsSinceStmt, 0)
            totalOutstanding = max(statementRemaining + unbilledSpend + unbilledFees, 0)
            remainingAvoid = max(stmt.amountToAvoidCharges - paymentsSinceStmt, 0)
            remainingMin = max(stmt.minimumAmountDue - paymentsSinceStmt, 0)
        } else {
            let planFees = activePlans.reduce(0.0) { sum, pair in
                sum + fx.convert(pair.1.totalFees, from: pair.0.currency, to: card.currency)
            }
            statementRemaining = card.outstandingBalance
            unbilledSpend = 0
            unbilledFees = planFees
            paymentsSinceStmt = 0
            totalOutstanding = max(card.outstandingBalance + planFees, 0)
            remainingAvoid = card.outstandingBalance
            remainingMin = card.minimumPayment
        }

        let available = max(effectiveLimit - totalOutstanding, 0)
        let util = effectiveLimit > 0 ? totalOutstanding / effectiveLimit : 0

        return CreditCardAccountMetrics(
            creditLimit: effectiveLimit,
            totalOutstanding: totalOutstanding,
            availableBalance: available,
            utilization: util,
            statementRemaining: statementRemaining,
            unbilledSpend: unbilledSpend,
            unbilledInstallmentFees: unbilledFees,
            paymentsSinceStatement: paymentsSinceStmt,
            remainingToAvoidCharges: remainingAvoid,
            remainingMinimumDue: remainingMin,
            activeInstallmentCount: activePlans.count,
            monthlyInstallmentCommitment: monthlyEppCommit
        )
    }

    // MARK: - Persistence

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([CreditCardAccountProfile].self, from: data) else {
            profiles = [:]
            return
        }
        profiles = Dictionary(uniqueKeysWithValues: decoded.map { ($0.accountId, $0) })
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(Array(profiles.values)) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }
}

// MARK: - Statement PDF / Text Parser

struct ParsedCreditCardStatement: Sendable {
    var statementDate: Date?
    var paymentDueDate: Date?
    var outstandingAsPerStatement: Double?
    var amountToAvoidCharges: Double?
    var minimumAmountDue: Double?
    var extractedFieldCount: Int {
        [
            statementDate != nil,
            paymentDueDate != nil,
            outstandingAsPerStatement != nil,
            amountToAvoidCharges != nil,
            minimumAmountDue != nil
        ].filter { $0 }.count
    }
}

/// Offline regex/PDFKit extractor for credit card statements (UAE & global banks).
/// Always returns optional fields so the user can review and edit before saving.
nonisolated enum CreditCardStatementParser {

    static func extractText(fromPDF url: URL) -> String? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let document = PDFDocument(url: url) else { return nil }
        var pages: [String] = []
        pages.reserveCapacity(document.pageCount)
        for index in 0..<document.pageCount {
            if let pageText = document.page(at: index)?.string, !pageText.isEmpty {
                pages.append(pageText)
            }
        }
        let joined = pages.joined(separator: "\n")
        return joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : joined
    }

    static func parse(text: String) -> ParsedCreditCardStatement {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var result = ParsedCreditCardStatement()

        result.statementDate = firstDate(
            in: normalized,
            labels: [
                "statement\\s*date",
                "billing\\s*date",
                "closing\\s*date"
            ]
        )

        result.paymentDueDate = firstDate(
            in: normalized,
            labels: [
                "payment\\s*due\\s*date",
                "due\\s*date",
                "pay\\s*by(?:\\s*date)?",
                "due\\s*by"
            ]
        )

        result.outstandingAsPerStatement = firstAmount(
            in: normalized,
            labels: [
                "outstanding\\s+as\\s+per\\s+statement",
                "total\\s+amount\\s+due",
                "total\\s+outstanding(?:\\s+balance)?",
                "statement\\s+balance",
                "closing\\s+balance",
                "new\\s+balance",
                "current\\s+balance"
            ]
        )

        result.amountToAvoidCharges = firstAmount(
            in: normalized,
            labels: [
                "amount\\s+to\\s+avoid\\s+(?:finance\\s+|interest\\s+)?charges",
                "amount\\s+to\\s+avoid\\s+interest",
                "avoid\\s+(?:finance\\s+)?charges",
                "interest\\s*-?\\s*free\\s+amount"
            ]
        )

        result.minimumAmountDue = firstAmount(
            in: normalized,
            labels: [
                "minimum\\s+(?:amount|payment)\\s+due",
                "min\\.?\\s*(?:amount|payment)\\s*due",
                "minimum\\s+payment",
                "minimum\\s+due"
            ]
        )

        return result
    }

    // MARK: - Helpers

    private static func firstAmount(in text: String, labels: [String]) -> Double? {
        for label in labels {
            let pattern = "(?i)(?:\(label))[^\\d\\n]{0,36}([\\d,]+(?:\\.\\d{1,2})?)"
            if let captured = firstCapture(pattern: pattern, in: text) {
                let cleaned = captured.replacingOccurrences(of: ",", with: "")
                if let val = Double(cleaned), val >= 0 {
                    return val
                }
            }
        }
        return nil
    }

    private static func firstDate(in text: String, labels: [String]) -> Date? {
        let dateToken = "(\\d{4}-\\d{1,2}-\\d{1,2}|\\d{1,2}[/-]\\d{1,2}[/-]\\d{2,4}|\\d{1,2}\\s+[A-Za-z]{3,9}\\s+\\d{2,4}|[A-Za-z]{3,9}\\s+\\d{1,2},?\\s+\\d{2,4})"
        for label in labels {
            let pattern = "(?i)(?:\(label))[^\\dA-Za-z\\n]{0,20}\(dateToken)"
            if let raw = firstCapture(pattern: pattern, in: text),
               let parsed = parseDateToken(raw) {
                return parsed
            }
        }
        return nil
    }

    private static func firstCapture(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges > 1,
              let capRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[capRange]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseDateToken(_ token: String) -> Date? {
        let formats = [
            "yyyy-MM-dd",
            "dd/MM/yyyy",
            "dd-MM-yyyy",
            "dd/MM/yy",
            "dd-MM-yy",
            "d MMM yyyy",
            "dd MMM yyyy",
            "d MMMM yyyy",
            "dd MMMM yyyy",
            "d MMM yy",
            "MMM d, yyyy",
            "MMMM d, yyyy",
            "MMM d yyyy",
            "MMMM d yyyy"
        ]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        for format in formats {
            formatter.dateFormat = format
            if let date = formatter.date(from: token) {
                return date
            }
        }
        return nil
    }
}
