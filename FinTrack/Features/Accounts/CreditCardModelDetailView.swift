import SwiftUI
import SwiftData

// MARK: - CreditCard Model Detail View (for standalone CreditCard records)

/// Dedicated Liquid Glass detail screen for standalone `CreditCard` records
/// (created via legacy `AddCreditCardView`), matching `CreditCardAccountDetailView`
/// so tapping any credit card in `AccountsView` opens the full experience:
/// Credit Limit, Available Balance, Total Outstanding, statement-driven Payment
/// Details, Pay Card, Transactions with Easy to Installment (EPP), and Edit.
struct CreditCardModelDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var appState
    @Query private var allTransactions: [Transaction]

    let card: CreditCard
    private let ccStore = CreditCardAccountStore.shared

    @State private var selectedTab = 0
    @State private var txFilter: CardTxFilter = .all
    @State private var txSearch = ""
    @State private var activeSheet: ActiveSheet? = nil

    private enum ActiveSheet: Identifiable {
        case edit
        case statement
        case payment
        case addSpend
        case installment(Transaction)
        case transaction(Transaction)

        var id: String {
            switch self {
            case .edit:                return "edit"
            case .statement:           return "statement"
            case .payment:             return "payment"
            case .addSpend:            return "add-spend"
            case .installment(let tx): return "epp-\(tx.id.uuidString)"
            case .transaction(let tx): return "tx-\(tx.id.uuidString)"
            }
        }
    }

    enum CardTxFilter: String, CaseIterable {
        case all          = "All"
        case regular      = "Regular"
        case installments = "Installments"
        case payments     = "Payments"
    }

    private var profile: CreditCardAccountProfile {
        ccStore.profile(for: card.id)
    }

    private var cardTag: String {
        "cc:\(card.id.uuidString)"
    }

    /// Transactions tagged for this `CreditCard`, or `.creditCard` transactions
    /// whose notes/title mention the card's last 4 digits or name.
    private var matchingTransactions: [Transaction] {
        let nameLower = card.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let last4 = card.last4Digits.trimmingCharacters(in: .whitespacesAndNewlines)

        return allTransactions
            .filter { tx in
                if tx.tags.contains(cardTag) { return true }
                guard tx.paymentMethod == .creditCard || tx.category == .creditCard else { return false }
                let hay = "\(tx.title) \(tx.notes ?? "") \(tx.merchant ?? "")".lowercased()
                if !last4.isEmpty && hay.contains(last4) { return true }
                if !nameLower.isEmpty && hay.contains(nameLower) { return true }
                return false
            }
            .sorted { $0.date > $1.date }
    }

    private var metrics: CreditCardAccountMetrics {
        ccStore.metrics(for: card, matchingTransactions: matchingTransactions)
    }

    private var filteredTransactions: [Transaction] {
        let query = txSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return matchingTransactions.filter { tx in
            let isPay = tx.type == .income || tx.type == .transfer
            let hasEpp = ccStore.installmentPlan(for: tx.id, accountId: card.id) != nil
            switch txFilter {
            case .all:          break
            case .regular:      if isPay || hasEpp { return false }
            case .installments: if !hasEpp { return false }
            case .payments:     if !isPay { return false }
            }
            if !query.isEmpty {
                return tx.title.lowercased().contains(query)
                    || tx.category.rawValue.lowercased().contains(query)
                    || (tx.merchant ?? "").lowercased().contains(query)
            }
            return true
        }
    }

    private var activeInstallmentPairs: [(Transaction, CreditCardInstallmentPlan)] {
        let plans = profile.installmentPlans
        return matchingTransactions.compactMap { tx in
            guard tx.type == .expense, let plan = plans[tx.id] else { return nil }
            return (tx, plan)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: FTSpacing.xl) {
                    heroCard
                    actionRow
                    FTSegmentedControl(
                        options: [
                            "Payment",
                            "Transactions",
                            "Installments (\(activeInstallmentPairs.count))"
                        ],
                        selection: $selectedTab
                    )
                    tabContent
                }
                .padding(.horizontal, FTSpacing.screen)
                .padding(.top, FTSpacing.sm)
                .padding(.bottom, 100)
            }
            .scrollDismissesKeyboard(.interactively)
            .background { FTBackdrop() }
            .navigationTitle("Credit Card")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Edit") { activeSheet = .edit }
                }
            }
            .sheet(item: $activeSheet) { sheet in
                switch sheet {
                case .edit:
                    EditCreditCardModelSheet(card: card)
                case .statement:
                    CreditCardStatementSheet(
                        cardId: card.id,
                        cardName: card.name,
                        currency: card.currency
                    ) { details in
                        card.dueDate = details.paymentDueDate
                        card.outstandingBalance = details.outstandingAsPerStatement
                        card.minimumPayment = details.minimumAmountDue
                        try? context.save()
                    }
                case .payment:
                    CreditCardModelPaymentSheet(card: card, metrics: metrics, cardTag: cardTag)
                case .addSpend:
                    CreditCardModelAddSpendSheet(card: card, cardTag: cardTag)
                case .installment(let tx):
                    CreditCardInstallmentSheet(cardId: card.id, transaction: tx)
                case .transaction(let tx):
                    TransactionDetailView(transaction: tx)
                }
            }
            .dismissKeyboardOnTap()
        }
    }

    // MARK: - Hero Card

    private var heroCard: some View {
        let m = metrics
        let utilColor: Color = m.utilization > 0.75
            ? FTColor.expense
            : m.utilization > 0.45 ? FTColor.gold : FTColor.accentBright

        return VStack(alignment: .leading, spacing: FTSpacing.lg) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: FTSpacing.xs) {
                    Text("TOTAL OUTSTANDING")
                        .font(.ftLabel).tracking(1.6).fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(.white.opacity(0.68))
                    Text(m.totalOutstanding.formatted(as: card.currency))
                        .font(.ftAmount)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                }
                Spacer()
                if !card.bankName.isEmpty {
                    Text(card.bankName)
                        .font(.ftCaption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.white.opacity(0.16), in: .capsule)
                }
            }

            HStack(spacing: 6) {
                Text(card.name)
                    .font(.ftBodySemibold)
                    .foregroundStyle(.white)
                if !card.last4Digits.isEmpty {
                    Text("· •••• \(card.last4Digits.suffix(4))")
                        .font(.ftCaption)
                        .foregroundStyle(.white.opacity(0.75))
                }
            }

            HStack(spacing: FTSpacing.md) {
                heroMetricTile(
                    label: "AVAILABLE BALANCE",
                    value: m.availableBalance.formatted(as: card.currency),
                    valueColor: FTColor.income
                )
                heroMetricTile(
                    label: "CREDIT LIMIT",
                    value: m.creditLimit > 0 ? m.creditLimit.formatted(as: card.currency) : "Set Limit",
                    valueColor: .white
                )
                .contentShape(Rectangle())
                .onTapGesture {
                    if m.creditLimit <= 0 { activeSheet = .edit }
                }
            }

            if m.creditLimit > 0 {
                VStack(spacing: 6) {
                    HStack {
                        Text("Credit Utilization")
                            .font(.ftCaption)
                            .foregroundStyle(.white.opacity(0.75))
                        Spacer()
                        Text("\(Int((m.utilization * 100).rounded()))% used")
                            .font(.ftCaption.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.15))
                            Capsule().fill(utilColor)
                                .frame(width: max(8, geo.size.width * min(m.utilization, 1)))
                        }
                    }
                    .frame(height: 9)
                }
            }
        }
        .padding(FTSpacing.xl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FTColor.portfolioGradient, in: .rect(cornerRadius: FTRadius.xl))
    }

    private func heroMetricTile(label: String, value: String, valueColor: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.ftLabel).tracking(1.2).fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(.white.opacity(0.65))
            Text(value)
                .font(.ftHeadline)
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
        .padding(FTSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.09), in: .rect(cornerRadius: FTRadius.md))
        .overlay(
            RoundedRectangle(cornerRadius: FTRadius.md)
                .strokeBorder(.white.opacity(0.10), lineWidth: 1)
        )
    }

    // MARK: - Actions

    private var actionRow: some View {
        HStack(spacing: FTSpacing.md) {
            Button { activeSheet = .statement } label: {
                Label("Import Statement", systemImage: "doc.text.fill")
                    .font(.ftCallout.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(FTColor.accentGradient, in: .rect(cornerRadius: FTRadius.md + 2))
            }
            .buttonStyle(.plain)

            Button { activeSheet = .payment } label: {
                Label("Pay Card", systemImage: "checkmark.circle.fill")
                    .font(.ftCallout.weight(.bold))
                    .foregroundStyle(FTColor.textPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .ftGlassInteractive(FTRadius.md + 2)
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Tabs

    @ViewBuilder
    private var tabContent: some View {
        switch selectedTab {
        case 0:  paymentTab
        case 1:  transactionsTab
        default: installmentsTab
        }
    }

    private var paymentTab: some View {
        VStack(alignment: .leading, spacing: FTSpacing.xl) {
            VStack(alignment: .leading, spacing: FTSpacing.sm) {
                HStack {
                    Text("PAYMENT DETAILS")
                        .font(.ftLabel).tracking(1.6).fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(FTColor.textMuted)
                    Spacer()
                    let dueDate = profile.latestStatement?.paymentDueDate ?? card.dueDate
                    let days = Calendar.current.dateComponents(
                        [.day],
                        from: Calendar.current.startOfDay(for: Date()),
                        to: Calendar.current.startOfDay(for: dueDate)
                    ).day ?? 0
                    let label = days < 0 ? "Overdue \(abs(days))d" : (days == 0 ? "Due today" : "Due in \(days)d")
                    let tint = days <= 5 ? FTColor.expense : days <= 12 ? FTColor.gold : FTColor.income
                    BadgeView(text: label, color: tint)
                }

                if let stmt = profile.latestStatement {
                    statementPaymentCard(stmt)
                } else {
                    emptyStatementCard
                }
            }
        }
    }

    private func statementPaymentCard(_ stmt: CreditCardStatementDetails) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: FTSpacing.md) {
                FTIconTile(symbol: "doc.text.fill", tint: FTColor.accent, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(stmt.sourceLabel)
                        .font(.ftCallout)
                        .foregroundStyle(FTColor.textPrimary)
                        .lineLimit(1)
                    Text("Statement dated \(stmt.statementDate.formatted)")
                        .font(.ftCaption)
                        .foregroundStyle(FTColor.textSecondary)
                }
                Spacer()
                Button("Update") { activeSheet = .statement }
                    .font(.ftCallout)
                    .foregroundStyle(FTColor.accent)
            }
            .padding(.bottom, FTSpacing.md)

            Divider().opacity(0.4)
            paymentRow("Payment Due Date", "Statement day \(card.statementDate)", stmt.paymentDueDate.formatted, FTColor.textPrimary)
            Divider().opacity(0.4)
            paymentRow("Outstanding as per Statement", "Total closing balance", stmt.outstandingAsPerStatement.formatted(as: card.currency), FTColor.textPrimary)
            Divider().opacity(0.4)
            paymentRow("Amount to Avoid Charges", "Pay by due date for 0% interest", stmt.amountToAvoidCharges.formatted(as: card.currency), FTColor.accent)
            Divider().opacity(0.4)
            paymentRow("Minimum Amount Due", "Minimum to avoid late fee", stmt.minimumAmountDue.formatted(as: card.currency), FTColor.gold)
        }
        .padding(FTSpacing.lg)
        .ftGlass(FTRadius.lg)
    }

    private func paymentRow(_ title: String, _ subtitle: String, _ value: String, _ color: Color) -> some View {
        HStack(spacing: FTSpacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.ftBodySemibold).foregroundStyle(FTColor.textPrimary)
                Text(subtitle).font(.ftCaption).foregroundStyle(FTColor.textSecondary)
            }
            Spacer()
            Text(value).font(.ftBodySemibold.weight(.bold)).foregroundStyle(color)
        }
        .padding(.vertical, 12)
    }

    private var emptyStatementCard: some View {
        VStack(spacing: FTSpacing.md) {
            FTIconTile(symbol: "doc.badge.plus", tint: FTColor.accent, size: 52)
            Text("No Statement Added Yet")
                .font(.ftHeadline)
                .foregroundStyle(FTColor.textPrimary)
            Text("Import a bank statement PDF, paste statement text, or enter figures manually to populate Payment Due Date, Outstanding as per Statement, Amount to Avoid Charges, and Minimum Amount Due.")
                .font(.ftCaption)
                .foregroundStyle(FTColor.textSecondary)
                .multilineTextAlignment(.center)
            Button { activeSheet = .statement } label: {
                Text("Import or Enter Statement")
            }
            .buttonStyle(.ftPrimary)
        }
        .padding(FTSpacing.xl)
        .frame(maxWidth: .infinity)
        .ftGlass(FTRadius.lg)
    }

    private var transactionsTab: some View {
        VStack(alignment: .leading, spacing: FTSpacing.md) {
            HStack {
                Text("CARD TRANSACTIONS")
                    .font(.ftLabel).tracking(1.6).fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(FTColor.textMuted)
                Spacer()
                Button { activeSheet = .addSpend } label: {
                    Label("Add Spend", systemImage: "plus.circle.fill")
                        .font(.ftCallout)
                        .foregroundStyle(FTColor.accent)
                }
                .buttonStyle(.plain)
            }

            if filteredTransactions.isEmpty {
                VStack(spacing: FTSpacing.md) {
                    EmptyStateView(
                        icon: "creditcard",
                        title: "No Transactions Yet",
                        message: "Add a card purchase here to track spending and convert any transaction to Easy Installment (EPP)."
                    )
                    Button { activeSheet = .addSpend } label: {
                        Text("Add Card Purchase")
                    }
                    .buttonStyle(.ftPrimary)
                }
                .padding(FTSpacing.lg)
                .ftGlass(FTRadius.lg)
            } else {
                VStack(spacing: 0) {
                    ForEach(filteredTransactions.indices, id: \.self) { idx in
                        if idx > 0 { Divider().opacity(0.35) }
                        txRow(filteredTransactions[idx])
                    }
                }
                .padding(.horizontal, FTSpacing.lg)
                .ftGlass(FTRadius.lg)
            }
        }
    }

    private func txRow(_ tx: Transaction) -> some View {
        let isPay = tx.type == .income || tx.type == .transfer
        let plan = tx.type == .expense ? ccStore.installmentPlan(for: tx.id, accountId: card.id) : nil

        return VStack(alignment: .leading, spacing: FTSpacing.sm) {
            Button { activeSheet = .transaction(tx) } label: {
                HStack(spacing: FTSpacing.md) {
                    FTIconTile(symbol: isPay ? "checkmark.circle.fill" : tx.category.icon, tint: isPay ? FTColor.income : Color.fromString(tx.category.color))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(tx.title).font(.ftBodySemibold).foregroundStyle(FTColor.textPrimary).lineLimit(1)
                        Text("\(tx.category.rawValue) · \(tx.date.formatted)").font(.ftCaption).foregroundStyle(FTColor.textSecondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text((isPay ? "+" : "−") + tx.amount.formatted(as: tx.currency))
                            .font(.ftBodySemibold.weight(.bold))
                            .foregroundStyle(isPay ? FTColor.income : FTColor.expense)
                        if let plan {
                            Text("\(plan.monthlyInstallment.formatted(as: tx.currency))/mo")
                                .font(.ftCaption.weight(.semibold))
                                .foregroundStyle(FTColor.accent)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if tx.type == .expense {
                HStack(spacing: FTSpacing.sm) {
                    if let plan {
                        BadgeView(text: "EPP · \(plan.paidMonths)/\(plan.months)m", color: FTColor.accent)
                        Text("1x \(plan.oneTimeFeePercent.asPercentage(decimals: 2)) · Mo \(plan.monthlyFeePercent.asPercentage(decimals: 2))")
                            .font(.ftCaption).foregroundStyle(FTColor.textSecondary).lineLimit(1)
                        Spacer()
                        Button { activeSheet = .installment(tx) } label: {
                            Text("Manage")
                                .font(.ftCaption.weight(.semibold))
                                .foregroundStyle(FTColor.textPrimary)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(FTColor.textPrimary.opacity(0.08), in: .capsule)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text("Split into monthly installments").font(.ftCaption).foregroundStyle(FTColor.textMuted)
                        Spacer()
                        Button { activeSheet = .installment(tx) } label: {
                            Label("Easy Installment", systemImage: "calendar.badge.plus")
                                .font(.ftCaption.weight(.semibold))
                                .foregroundStyle(FTColor.accent)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(FTColor.accent.opacity(0.14), in: .capsule)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.leading, 54)
            }
        }
        .padding(.vertical, 12)
    }

    private var installmentsTab: some View {
        VStack(alignment: .leading, spacing: FTSpacing.md) {
            HStack {
                Text("ACTIVE INSTALLMENTS")
                    .font(.ftLabel).tracking(1.6).fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(FTColor.textMuted)
                Spacer()
                if metrics.monthlyInstallmentCommitment > 0 {
                    Text("\(metrics.monthlyInstallmentCommitment.formatted(as: card.currency))/mo")
                        .font(.ftCallout.weight(.bold))
                        .foregroundStyle(FTColor.accent)
                }
            }

            if activeInstallmentPairs.isEmpty {
                VStack(spacing: FTSpacing.md) {
                    FTIconTile(symbol: "calendar.badge.clock", tint: FTColor.accent, size: 52)
                    Text("No Easy Installment Plans").font(.ftHeadline).foregroundStyle(FTColor.textPrimary)
                    Text("Convert any card purchase in the Transactions tab to track monthly installments and fees.")
                        .font(.ftCaption).foregroundStyle(FTColor.textSecondary).multilineTextAlignment(.center)
                    Button { withAnimation(.snappy(duration: 0.25)) { selectedTab = 1 } } label: {
                        Text("Browse Transactions")
                    }
                    .buttonStyle(.ftPrimary)
                }
                .padding(FTSpacing.xl)
                .frame(maxWidth: .infinity)
                .ftGlass(FTRadius.lg)
            } else {
                ForEach(activeInstallmentPairs, id: \.0.id) { tx, plan in
                    VStack(alignment: .leading, spacing: FTSpacing.md) {
                        HStack {
                            Text(tx.title).font(.ftBodySemibold).foregroundStyle(FTColor.textPrimary)
                            Spacer()
                            Button("Edit") { activeSheet = .installment(tx) }
                                .font(.ftCallout).foregroundStyle(FTColor.accent)
                        }
                        Text("\(plan.monthlyInstallment.formatted(as: tx.currency))/mo · \(plan.paidMonths)/\(plan.months) paid · 1x \(plan.oneTimeFeePercent.asPercentage(decimals: 2)) · Mo \(plan.monthlyFeePercent.asPercentage(decimals: 2))")
                            .font(.ftCaption).foregroundStyle(FTColor.textSecondary)
                        FTProgressBar(value: plan.progress, color: FTColor.accent, height: 8)
                        if plan.remainingMonths > 0 {
                            Button {
                                ccStore.advanceInstallmentPaidMonth(transactionId: tx.id, accountId: card.id, delta: 1)
                            } label: {
                                Label("Mark +1 Paid", systemImage: "checkmark.circle")
                                    .font(.ftCaption.weight(.semibold))
                                    .foregroundStyle(FTColor.income)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(FTSpacing.lg)
                    .ftGlass(FTRadius.lg)
                }
            }
        }
    }
}

// MARK: - Helper Sheets for Legacy CreditCard Model

private struct EditCreditCardModelSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    let card: CreditCard

    @State private var name = ""
    @State private var bankName = ""
    @State private var last4 = ""
    @State private var creditLimitText = ""
    @State private var outstandingText = ""
    @State private var statementDay = 1
    @State private var didSubmit = false

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                ScrollView {
                    VStack(spacing: FTSpacing.lg) {
                        VStack(spacing: 0) {
                            fieldRow("Card Name", text: $name)
                            Divider().opacity(0.4)
                            fieldRow("Bank", text: $bankName)
                            Divider().opacity(0.4)
                            fieldRow("Last 4 Digits", text: $last4, keyboard: .numberPad)
                        }
                        .padding(.horizontal, FTSpacing.lg)
                        .ftGlass(FTRadius.md)

                        VStack(spacing: 0) {
                            HStack {
                                Text("Credit Limit (\(card.currency))").font(.ftBody).foregroundStyle(FTColor.textSecondary)
                                Spacer()
                                AmountTextField("0.00", text: $creditLimitText, font: .ftBodySemibold)
                                    .foregroundStyle(FTColor.textPrimary)
                                    .frame(maxWidth: 130)
                            }
                            .padding(.vertical, 13)

                            Divider().opacity(0.4)

                            HStack {
                                Text("Outstanding (\(card.currency))").font(.ftBody).foregroundStyle(FTColor.textSecondary)
                                Spacer()
                                AmountTextField("0.00", text: $outstandingText, font: .ftBodySemibold)
                                    .foregroundStyle(FTColor.textPrimary)
                                    .frame(maxWidth: 130)
                            }
                            .padding(.vertical, 13)

                            Divider().opacity(0.4)

                            Menu {
                                Picker("Statement Day", selection: $statementDay) {
                                    ForEach(1...28, id: \.self) { d in Text("Day \(d)").tag(d) }
                                }
                            } label: {
                                HStack {
                                    Text("Statement Day").font(.ftBody).foregroundStyle(FTColor.textSecondary)
                                    Spacer()
                                    Text("Day \(statementDay) of month").font(.ftBodySemibold).foregroundStyle(FTColor.textPrimary)
                                }
                                .padding(.vertical, 13)
                            }
                        }
                        .padding(.horizontal, FTSpacing.lg)
                        .ftGlass(FTRadius.md)

                        Color.clear.frame(height: 80)
                    }
                    .padding(.horizontal, FTSpacing.screen)
                    .padding(.top, FTSpacing.sm)
                }
                .scrollDismissesKeyboard(.interactively)

                Button { save() } label: { Text("Save Card") }
                    .buttonStyle(.ftPrimary)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    .padding(.horizontal, FTSpacing.screen)
                    .padding(.bottom, FTSpacing.sm)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { FTBackdrop() }
            .navigationTitle("Edit Credit Card")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("Cancel") { dismiss() } }
            }
            .onAppear {
                name = card.name
                bankName = card.bankName
                last4 = card.last4Digits
                let prof = CreditCardAccountStore.shared.profile(for: card.id)
                let limit = prof.creditLimit > 0 ? prof.creditLimit : card.creditLimit
                creditLimitText = limit > 0 ? AmountTextField.format(String(format: "%.2f", limit)) : ""
                outstandingText = card.outstandingBalance > 0 ? AmountTextField.format(String(format: "%.2f", card.outstandingBalance)) : ""
                statementDay = max(1, min(28, card.statementDate))
            }
            .dismissKeyboardOnTap()
        }
    }

    private func fieldRow(_ label: String, text: Binding<String>, keyboard: UIKeyboardType = .default) -> some View {
        HStack {
            Text(label).font(.ftBody).foregroundStyle(FTColor.textSecondary)
            Spacer()
            TextField(label, text: text)
                .keyboardType(keyboard)
                .multilineTextAlignment(.trailing)
                .font(.ftBodySemibold)
                .foregroundStyle(FTColor.textPrimary)
        }
        .padding(.vertical, 13)
    }

    private func save() {
        guard !didSubmit else { return }
        let limit = AmountTextField.double(from: creditLimitText)
        let out = AmountTextField.double(from: outstandingText)
        card.name = name
        card.bankName = bankName
        card.last4Digits = last4
        card.creditLimit = limit
        card.outstandingBalance = out
        card.statementDate = statementDay
        CreditCardAccountStore.shared.updateLimitAndCycle(for: card.id, creditLimit: limit, statementDay: statementDay)
        try? context.save()
        didSubmit = true
        dismiss()
    }
}

private struct CreditCardModelPaymentSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var appState
    @Query(filter: #Predicate<Account> { !$0.isArchived }) private var accounts: [Account]

    let card: CreditCard
    let metrics: CreditCardAccountMetrics
    let cardTag: String

    @State private var amountText = ""
    @State private var selectedSourceId: UUID? = nil
    @State private var paymentDate = Date()
    @State private var didSubmit = false

    private var fundingAccounts: [Account] {
        accounts.filter { $0.type != .creditCard }
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                ScrollView {
                    VStack(spacing: FTSpacing.lg) {
                        VStack(spacing: 0) {
                            HStack {
                                Text("Amount (\(card.currency))").font(.ftBody).foregroundStyle(FTColor.textSecondary)
                                Spacer()
                                AmountTextField("0.00", text: $amountText, font: .ftHeadline)
                                    .foregroundStyle(FTColor.textPrimary)
                                    .frame(maxWidth: 140)
                            }
                            .padding(.vertical, 13)

                            Divider().opacity(0.4)

                            DatePicker("Payment Date", selection: $paymentDate, displayedComponents: .date)
                                .font(.ftBody).foregroundStyle(FTColor.textSecondary).tint(FTColor.accent)
                                .padding(.vertical, 11)

                            if !fundingAccounts.isEmpty {
                                Divider().opacity(0.4)
                                Menu {
                                    Picker("Pay From", selection: $selectedSourceId) {
                                        Text("External / Unlinked").tag(UUID?.none)
                                        ForEach(fundingAccounts) { acc in
                                            Text("\(acc.name) (\(acc.balance.formatted(as: acc.currency)))").tag(UUID?.some(acc.id))
                                        }
                                    }
                                } label: {
                                    HStack {
                                        Text("Pay From").font(.ftBody).foregroundStyle(FTColor.textSecondary)
                                        Spacer()
                                        Text(fundingAccounts.first(where: { $0.id == selectedSourceId })?.name ?? "External / Unlinked")
                                            .font(.ftBodySemibold).foregroundStyle(FTColor.textPrimary)
                                    }
                                    .padding(.vertical, 13)
                                }
                            }
                        }
                        .padding(.horizontal, FTSpacing.lg)
                        .ftGlass(FTRadius.md)

                        Color.clear.frame(height: 80)
                    }
                    .padding(.horizontal, FTSpacing.screen)
                    .padding(.top, FTSpacing.sm)
                }

                Button { recordPayment() } label: { Text("Record Payment") }
                    .buttonStyle(.ftPrimary)
                    .disabled(AmountTextField.double(from: amountText) <= 0)
                    .padding(.horizontal, FTSpacing.screen)
                    .padding(.bottom, FTSpacing.sm)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { FTBackdrop() }
            .navigationTitle("Pay \(card.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("Cancel") { dismiss() } }
            }
            .onAppear {
                let suggested = metrics.remainingToAvoidCharges > 0 ? metrics.remainingToAvoidCharges : metrics.totalOutstanding
                if suggested > 0 { amountText = AmountTextField.format(String(format: "%.2f", suggested)) }
                selectedSourceId = fundingAccounts.first(where: { $0.isDefault })?.id ?? fundingAccounts.first?.id
            }
            .dismissKeyboardOnTap()
        }
    }

    private func recordPayment() {
        guard !didSubmit else { return }
        let amount = AmountTextField.double(from: amountText)
        guard amount > 0 else { return }
        let fx = CurrencyService.shared
        let baseAmount = fx.convert(amount, from: card.currency, to: appState.baseCurrency)

        let tx = Transaction(
            title: "Card Payment — \(card.name)",
            amount: amount,
            currency: card.currency,
            amountInBaseCurrency: baseAmount,
            type: .transfer,
            category: .creditCard,
            date: paymentDate,
            paymentMethod: .bankTransfer,
            tags: [cardTag]
        )
        if let srcId = selectedSourceId, let src = fundingAccounts.first(where: { $0.id == srcId }) {
            tx.account = src
            src.balance -= fx.convert(amount, from: card.currency, to: src.currency)
            src.updatedAt = Date()
        }
        card.outstandingBalance = max(card.outstandingBalance - amount, 0)
        context.insert(tx)
        try? context.save()
        didSubmit = true
        dismiss()
    }
}

private struct CreditCardModelAddSpendSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var appState

    let card: CreditCard
    let cardTag: String

    @State private var title = ""
    @State private var amountText = ""
    @State private var date = Date()
    @State private var category: TransactionCategory = .shopping
    @State private var didSubmit = false

    private let expenseCategories: [TransactionCategory] = [
        .shopping, .food, .travel, .utilities, .transportation, .fuel, .entertainment, .medical, .subscriptions, .other
    ]

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                ScrollView {
                    VStack(spacing: FTSpacing.lg) {
                        VStack(spacing: 0) {
                            HStack {
                                Text("Merchant").font(.ftBody).foregroundStyle(FTColor.textSecondary)
                                Spacer()
                                TextField("e.g. Apple Store", text: $title)
                                    .multilineTextAlignment(.trailing)
                                    .font(.ftBodySemibold).foregroundStyle(FTColor.textPrimary)
                            }
                            .padding(.vertical, 13)

                            Divider().opacity(0.4)

                            HStack {
                                Text("Amount (\(card.currency))").font(.ftBody).foregroundStyle(FTColor.textSecondary)
                                Spacer()
                                AmountTextField("0.00", text: $amountText, font: .ftHeadline)
                                    .foregroundStyle(FTColor.textPrimary)
                                    .frame(maxWidth: 140)
                            }
                            .padding(.vertical, 13)

                            Divider().opacity(0.4)

                            Menu {
                                Picker("Category", selection: $category) {
                                    ForEach(expenseCategories, id: \.self) { cat in
                                        Label(cat.rawValue, systemImage: cat.icon).tag(cat)
                                    }
                                }
                            } label: {
                                HStack {
                                    Text("Category").font(.ftBody).foregroundStyle(FTColor.textSecondary)
                                    Spacer()
                                    Text(category.rawValue).font(.ftBodySemibold).foregroundStyle(FTColor.textPrimary)
                                }
                                .padding(.vertical, 13)
                            }

                            Divider().opacity(0.4)

                            DatePicker("Date", selection: $date, displayedComponents: .date)
                                .font(.ftBody).foregroundStyle(FTColor.textSecondary).tint(FTColor.accent)
                                .padding(.vertical, 11)
                        }
                        .padding(.horizontal, FTSpacing.lg)
                        .ftGlass(FTRadius.md)

                        Color.clear.frame(height: 80)
                    }
                    .padding(.horizontal, FTSpacing.screen)
                    .padding(.top, FTSpacing.sm)
                }

                Button { saveSpend() } label: { Text("Add Purchase") }
                    .buttonStyle(.ftPrimary)
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty || AmountTextField.double(from: amountText) <= 0)
                    .padding(.horizontal, FTSpacing.screen)
                    .padding(.bottom, FTSpacing.sm)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { FTBackdrop() }
            .navigationTitle("Add Card Purchase")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("Cancel") { dismiss() } }
            }
            .dismissKeyboardOnTap()
        }
    }

    private func saveSpend() {
        guard !didSubmit else { return }
        let amount = AmountTextField.double(from: amountText)
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, amount > 0 else { return }
        let baseAmount = CurrencyService.shared.convert(amount, from: card.currency, to: appState.baseCurrency)

        let tx = Transaction(
            title: trimmed,
            amount: amount,
            currency: card.currency,
            amountInBaseCurrency: baseAmount,
            type: .expense,
            category: category,
            date: date,
            paymentMethod: .creditCard,
            tags: [cardTag]
        )
        card.outstandingBalance += amount
        context.insert(tx)
        try? context.save()
        didSubmit = true
        dismiss()
    }
}
