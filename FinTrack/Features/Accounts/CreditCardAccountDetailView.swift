import SwiftUI
import SwiftData
import UniformTypeIdentifiers

// MARK: - Credit Card Account Detail View

/// Dedicated detail screen for `Account` records where `account.type == .creditCard`.
///
/// Mirrors FinTrack's iOS 26 Liquid Glass design system (`FTDesignSystem.swift`):
/// - Portfolio-gradient hero card showing Total Outstanding, Available Balance,
///   Credit Limit, and Utilization bar
/// - Statement-driven Payment Details (Payment Due Date, Outstanding as per
///   Statement, Amount to Avoid Charges, Minimum Amount Due) updated from a
///   PDF statement, pasted e-statement text, or manual entry
/// - Transactions tab with per-transaction Easy to Installment (EPP) conversion
///   supporting percentage-based one-time and monthly fees
/// - Active Installments (EPP) tab with progress tracking
struct CreditCardAccountDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var appState
    @Query private var allTransactions: [Transaction]

    let account: Account
    private let ccStore = CreditCardAccountStore.shared

    @State private var selectedTab = 0          // 0 = Payment, 1 = Transactions, 2 = Installments
    @State private var txFilter: CardTxFilter = .all
    @State private var txSearch = ""
    @State private var showAllTransactions = false

    @State private var activeSheet: ActiveSheet? = nil

    private enum ActiveSheet: Identifiable {
        case edit
        case statement
        case payment
        case installment(Transaction)
        case transaction(Transaction)

        var id: String {
            switch self {
            case .edit:                return "edit"
            case .statement:           return "statement"
            case .payment:             return "payment"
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
        ccStore.profile(for: account.id)
    }

    /// Incoming transfers targeting this credit card (e.g. payments from a bank account).
    private var incomingTransfers: [Transaction] {
        allTransactions.filter { $0.type == .transfer && $0.toAccount?.id == account.id }
    }

    private var metrics: CreditCardAccountMetrics {
        ccStore.metrics(for: account, incomingTransfers: incomingTransfers)
    }

    /// All card transactions (own expenses/income + incoming transfer payments), newest first.
    private var allCardTransactions: [Transaction] {
        var byId: [UUID: Transaction] = [:]
        for tx in account.transactions { byId[tx.id] = tx }
        for tx in incomingTransfers { byId[tx.id] = tx }
        return byId.values.sorted { $0.date > $1.date }
    }

    private var filteredTransactions: [Transaction] {
        let query = txSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return allCardTransactions.filter { tx in
            let isPayment = isPaymentTransaction(tx)
            let hasEpp = ccStore.installmentPlan(for: tx.id, accountId: account.id) != nil
            switch txFilter {
            case .all:
                break
            case .regular:
                if isPayment || hasEpp { return false }
            case .installments:
                if !hasEpp { return false }
            case .payments:
                if !isPayment { return false }
            }
            if !query.isEmpty {
                let inTitle = tx.title.lowercased().contains(query)
                let inCat = tx.category.rawValue.lowercased().contains(query)
                let inMerchant = (tx.merchant ?? "").lowercased().contains(query)
                return inTitle || inCat || inMerchant
            }
            return true
        }
    }

    private var activeInstallmentPairs: [(Transaction, CreditCardInstallmentPlan)] {
        let plans = profile.installmentPlans
        return allCardTransactions.compactMap { tx in
            guard tx.type == .expense, let plan = plans[tx.id] else { return nil }
            return (tx, plan)
        }
    }

    private func isPaymentTransaction(_ tx: Transaction) -> Bool {
        tx.type == .income || (tx.type == .transfer && tx.toAccount?.id == account.id)
    }

    private func isBilled(_ tx: Transaction) -> Bool {
        guard let stmt = profile.latestStatement else { return false }
        let cal = Calendar.current
        return cal.startOfDay(for: tx.date) <= cal.startOfDay(for: stmt.statementDate)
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
                    AddAccountView(editingAccount: account)
                case .statement:
                    CreditCardStatementSheet(account: account)
                case .payment:
                    CreditCardPaymentSheet(account: account, metrics: metrics)
                case .installment(let tx):
                    CreditCardInstallmentSheet(account: account, transaction: tx)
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
                    Text(m.totalOutstanding.formatted(as: account.currency))
                        .font(.ftAmount)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                }
                Spacer()
                if !account.effectiveBankName.isEmpty {
                    Text(account.effectiveBankName)
                        .font(.ftCaption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.white.opacity(0.16), in: .capsule)
                }
            }

            // Card identity + statement/unbilled breakdown
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(account.name)
                        .font(.ftBodySemibold)
                        .foregroundStyle(.white)
                    if let num = account.accountNumber, !num.isEmpty {
                        Text("· •••• \(num.suffix(4))")
                            .font(.ftCaption)
                            .foregroundStyle(.white.opacity(0.75))
                    }
                }
                if profile.latestStatement != nil {
                    Text("Statement \(m.statementRemaining.formatted(as: account.currency)) · Unbilled \((m.unbilledSpend + m.unbilledInstallmentFees).formatted(as: account.currency))")
                        .font(.ftCaption)
                        .foregroundStyle(.white.opacity(0.8))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(.white.opacity(0.12), in: .capsule)
                }
            }

            // Available Balance & Credit Limit tiles
            HStack(spacing: FTSpacing.md) {
                heroMetricTile(
                    label: "AVAILABLE BALANCE",
                    value: m.availableBalance.formatted(as: account.currency),
                    valueColor: FTColor.income
                )
                heroMetricTile(
                    label: "CREDIT LIMIT",
                    value: m.creditLimit > 0 ? m.creditLimit.formatted(as: account.currency) : "Set Limit",
                    valueColor: .white
                )
                .contentShape(Rectangle())
                .onTapGesture {
                    if m.creditLimit <= 0 { activeSheet = .edit }
                }
            }

            // Utilization bar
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
                    .accessibilityElement()
                    .accessibilityLabel("Credit utilization")
                    .accessibilityValue("\(Int((m.utilization * 100).rounded())) percent")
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

    // MARK: - Action Buttons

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

    // MARK: - Tab Switcher Content

    @ViewBuilder
    private var tabContent: some View {
        switch selectedTab {
        case 0:  paymentDetailsTab
        case 1:  transactionsTab
        default: installmentsTab
        }
    }

    // MARK: - Tab 0: Payment Details (Statement-Driven)

    private var paymentDetailsTab: some View {
        VStack(alignment: .leading, spacing: FTSpacing.xl) {
            VStack(alignment: .leading, spacing: FTSpacing.sm) {
                HStack {
                    Text("PAYMENT DETAILS")
                        .font(.ftLabel).tracking(1.6).fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(FTColor.textMuted)
                    Spacer()
                    if let stmt = profile.latestStatement {
                        let days = stmt.daysUntilDue()
                        let label = days < 0 ? "Overdue \(abs(days))d" : (days == 0 ? "Due today" : "Due in \(days)d")
                        let tint = days <= 5 ? FTColor.expense : days <= 12 ? FTColor.gold : FTColor.income
                        BadgeView(text: label, color: tint)
                    }
                }

                if let stmt = profile.latestStatement {
                    statementPaymentCard(stmt)
                } else {
                    emptyStatementCard
                }
            }

            // Recent transactions preview
            VStack(alignment: .leading, spacing: FTSpacing.sm) {
                HStack {
                    Text("RECENT TRANSACTIONS")
                        .font(.ftLabel).tracking(1.6).fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(FTColor.textMuted)
                    Spacer()
                    if !allCardTransactions.isEmpty {
                        Button("See All") {
                            withAnimation(.snappy(duration: 0.25)) { selectedTab = 1 }
                        }
                        .font(.ftCallout)
                        .foregroundStyle(FTColor.accent)
                    }
                }

                if allCardTransactions.isEmpty {
                    EmptyStateView(
                        icon: "creditcard",
                        title: "No Card Transactions",
                        message: "Transactions recorded against this credit card will appear here."
                    )
                    .ftGlass(FTRadius.lg)
                } else {
                    VStack(spacing: 0) {
                        let preview = Array(allCardTransactions.prefix(3))
                        ForEach(preview.indices, id: \.self) { idx in
                            if idx > 0 { Divider().opacity(0.35) }
                            cardTransactionRow(preview[idx])
                        }
                    }
                    .padding(.horizontal, FTSpacing.lg)
                    .ftGlass(FTRadius.lg)
                }
            }
        }
    }

    private func statementPaymentCard(_ stmt: CreditCardStatementDetails) -> some View {
        let m = metrics
        return VStack(spacing: 0) {
            // Source header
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

            paymentDetailRow(
                title: "Payment Due Date",
                subtitle: "Monthly statement day \(profile.statementDay)",
                value: stmt.paymentDueDate.formatted,
                valueColor: FTColor.textPrimary
            )
            Divider().opacity(0.4)

            paymentDetailRow(
                title: "Outstanding as per Statement",
                subtitle: "Total closing balance on statement",
                value: stmt.outstandingAsPerStatement.formatted(as: account.currency),
                valueColor: FTColor.textPrimary
            )
            Divider().opacity(0.4)

            paymentDetailRow(
                title: "Amount to Avoid Charges",
                subtitle: "Pay by due date for 0% interest",
                value: stmt.amountToAvoidCharges.formatted(as: account.currency),
                valueColor: FTColor.accent
            )
            Divider().opacity(0.4)

            paymentDetailRow(
                title: "Minimum Amount Due",
                subtitle: "Minimum required to avoid late fee",
                value: stmt.minimumAmountDue.formatted(as: account.currency),
                valueColor: FTColor.gold
            )

            if m.paymentsSinceStatement > 0 {
                VStack(spacing: 6) {
                    HStack {
                        Text("Paid since statement")
                            .font(.ftCaption)
                            .foregroundStyle(FTColor.textSecondary)
                        Spacer()
                        Text("−\(m.paymentsSinceStatement.formatted(as: account.currency))")
                            .font(.ftCaption.weight(.bold))
                            .foregroundStyle(FTColor.income)
                    }
                    HStack {
                        Text("Remaining to avoid charges")
                            .font(.ftCaption)
                            .foregroundStyle(FTColor.textSecondary)
                        Spacer()
                        Text(m.remainingToAvoidCharges.formatted(as: account.currency))
                            .font(.ftCaption.weight(.bold))
                            .foregroundStyle(FTColor.textPrimary)
                    }
                }
                .padding(FTSpacing.md)
                .background(FTColor.income.opacity(0.12), in: .rect(cornerRadius: FTRadius.sm))
                .padding(.top, FTSpacing.md)
            }
        }
        .padding(FTSpacing.lg)
        .ftGlass(FTRadius.lg)
    }

    private func paymentDetailRow(title: String, subtitle: String, value: String, valueColor: Color) -> some View {
        HStack(spacing: FTSpacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.ftBodySemibold)
                    .foregroundStyle(FTColor.textPrimary)
                Text(subtitle)
                    .font(.ftCaption)
                    .foregroundStyle(FTColor.textSecondary)
            }
            Spacer()
            Text(value)
                .font(.ftBodySemibold.weight(.bold))
                .foregroundStyle(valueColor)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 12)
    }

    private var emptyStatementCard: some View {
        VStack(spacing: FTSpacing.md) {
            FTIconTile(symbol: "doc.badge.plus", tint: FTColor.accent, size: 52)
            Text("No Statement Added Yet")
                .font(.ftHeadline)
                .foregroundStyle(FTColor.textPrimary)
            Text("Import a bank statement PDF, paste statement text, or enter figures manually to track Payment Due Date, Statement Outstanding, Amount to Avoid Charges, and Minimum Amount Due.")
                .font(.ftCaption)
                .foregroundStyle(FTColor.textSecondary)
                .multilineTextAlignment(.center)
            Button { activeSheet = .statement } label: {
                Text("Import or Enter Statement")
            }
            .buttonStyle(.ftPrimary)
            .padding(.top, FTSpacing.xs)
        }
        .padding(FTSpacing.xl)
        .frame(maxWidth: .infinity)
        .ftGlass(FTRadius.lg)
    }

    // MARK: - Tab 1: Transactions

    private var transactionsTab: some View {
        VStack(alignment: .leading, spacing: FTSpacing.md) {
            // Search field
            HStack(spacing: FTSpacing.sm) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(FTColor.textMuted)
                TextField("Search merchant or category", text: $txSearch)
                    .font(.ftBody)
                    .foregroundStyle(FTColor.textPrimary)
                if !txSearch.isEmpty {
                    Button { txSearch = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(FTColor.textMuted)
                    }
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, FTSpacing.md)
            .padding(.vertical, 11)
            .ftGlass(FTRadius.md)

            // Filter chips
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: FTSpacing.sm) {
                    ForEach(CardTxFilter.allCases, id: \.self) { filter in
                        Button {
                            withAnimation(.snappy(duration: 0.2)) { txFilter = filter }
                        } label: {
                            FTChip(
                                symbol: filterIcon(filter),
                                title: filter.rawValue,
                                selected: txFilter == filter
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // List
            if filteredTransactions.isEmpty {
                EmptyStateView(
                    icon: "arrow.left.arrow.right.circle",
                    title: "No Matching Transactions",
                    message: "Try another filter or record a new transaction on this card."
                )
                .ftGlass(FTRadius.lg)
            } else {
                let displayed = showAllTransactions ? filteredTransactions : Array(filteredTransactions.prefix(25))
                VStack(spacing: 0) {
                    ForEach(displayed.indices, id: \.self) { idx in
                        if idx > 0 { Divider().opacity(0.35) }
                        cardTransactionRow(displayed[idx])
                    }
                }
                .padding(.horizontal, FTSpacing.lg)
                .ftGlass(FTRadius.lg)

                if filteredTransactions.count > 25 {
                    Button(showAllTransactions ? "Show Fewer" : "Show All \(filteredTransactions.count) Transactions") {
                        withAnimation(.snappy(duration: 0.2)) { showAllTransactions.toggle() }
                    }
                    .font(.ftCallout)
                    .foregroundStyle(FTColor.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, FTSpacing.sm)
                }
            }
        }
    }

    private func filterIcon(_ filter: CardTxFilter) -> String {
        switch filter {
        case .all:          return "tray.full.fill"
        case .regular:      return "creditcard.fill"
        case .installments: return "calendar.badge.clock"
        case .payments:     return "checkmark.circle.fill"
        }
    }

    private func cardTransactionRow(_ tx: Transaction) -> some View {
        let isPayment = isPaymentTransaction(tx)
        let plan = tx.type == .expense ? ccStore.installmentPlan(for: tx.id, accountId: account.id) : nil
        let tint = isPayment ? FTColor.income : Color.fromString(tx.category.color)
        let billedTag = profile.latestStatement == nil ? "" : (isBilled(tx) ? " · Billed" : " · Unbilled")

        return VStack(alignment: .leading, spacing: FTSpacing.sm) {
            Button { activeSheet = .transaction(tx) } label: {
                HStack(spacing: FTSpacing.md) {
                    FTIconTile(symbol: isPayment ? "checkmark.circle.fill" : tx.category.icon, tint: tint)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(tx.title)
                            .font(.ftBodySemibold)
                            .foregroundStyle(FTColor.textPrimary)
                            .lineLimit(1)
                        Text("\(tx.category.rawValue) · \(tx.date.formatted)\(billedTag)")
                            .font(.ftCaption)
                            .foregroundStyle(FTColor.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text((isPayment ? "+" : "−") + tx.amount.formatted(as: tx.currency))
                            .font(.ftBodySemibold.weight(.bold))
                            .foregroundStyle(isPayment ? FTColor.income : FTColor.expense)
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

            // Easy to Installment action strip for card expense transactions
            if tx.type == .expense {
                HStack(spacing: FTSpacing.sm) {
                    if let plan {
                        BadgeView(text: "EPP · \(plan.paidMonths)/\(plan.months)m", color: FTColor.accent)
                        Text("1x \(plan.oneTimeFeePercent.asPercentage(decimals: 2)) · Mo \(plan.monthlyFeePercent.asPercentage(decimals: 2))")
                            .font(.ftCaption)
                            .foregroundStyle(FTColor.textSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Spacer()
                        Button { activeSheet = .installment(tx) } label: {
                            Text("Manage")
                                .font(.ftCaption.weight(.semibold))
                                .foregroundStyle(FTColor.textPrimary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(FTColor.textPrimary.opacity(0.08), in: .capsule)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text("Split into monthly installments")
                            .font(.ftCaption)
                            .foregroundStyle(FTColor.textMuted)
                        Spacer()
                        Button { activeSheet = .installment(tx) } label: {
                            Label("Easy Installment", systemImage: "calendar.badge.plus")
                                .font(.ftCaption.weight(.semibold))
                                .foregroundStyle(FTColor.accent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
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

    // MARK: - Tab 2: Active Installments (EPP)

    private var installmentsTab: some View {
        VStack(alignment: .leading, spacing: FTSpacing.md) {
            HStack {
                Text("ACTIVE INSTALLMENTS")
                    .font(.ftLabel).tracking(1.6).fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(FTColor.textMuted)
                Spacer()
                if metrics.monthlyInstallmentCommitment > 0 {
                    Text("\(metrics.monthlyInstallmentCommitment.formatted(as: account.currency))/mo")
                        .font(.ftCallout.weight(.bold))
                        .foregroundStyle(FTColor.accent)
                }
            }

            if activeInstallmentPairs.isEmpty {
                VStack(spacing: FTSpacing.md) {
                    FTIconTile(symbol: "calendar.badge.clock", tint: FTColor.accent, size: 52)
                    Text("No Easy Installment Plans")
                        .font(.ftHeadline)
                        .foregroundStyle(FTColor.textPrimary)
                    Text("Tap “Easy Installment” on any credit card purchase in Transactions to split it with custom one-time and monthly percentage fees.")
                        .font(.ftCaption)
                        .foregroundStyle(FTColor.textSecondary)
                        .multilineTextAlignment(.center)
                    Button {
                        withAnimation(.snappy(duration: 0.25)) { selectedTab = 1 }
                    } label: {
                        Text("Browse Transactions")
                    }
                    .buttonStyle(.ftPrimary)
                }
                .padding(FTSpacing.xl)
                .frame(maxWidth: .infinity)
                .ftGlass(FTRadius.lg)
            } else {
                ForEach(activeInstallmentPairs, id: \.0.id) { tx, plan in
                    installmentPlanCard(tx: tx, plan: plan)
                }
            }
        }
    }

    private func installmentPlanCard(tx: Transaction, plan: CreditCardInstallmentPlan) -> some View {
        VStack(alignment: .leading, spacing: FTSpacing.md) {
            HStack(spacing: FTSpacing.md) {
                FTIconTile(symbol: tx.category.icon, tint: Color.fromString(tx.category.color), size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(tx.title)
                        .font(.ftBodySemibold)
                        .foregroundStyle(FTColor.textPrimary)
                        .lineLimit(1)
                    Text("Principal \(plan.principal.formatted(as: tx.currency)) · \(plan.months) months")
                        .font(.ftCaption)
                        .foregroundStyle(FTColor.textSecondary)
                }
                Spacer()
                Button("Edit") { activeSheet = .installment(tx) }
                    .font(.ftCallout)
                    .foregroundStyle(FTColor.accent)
            }

            HStack(spacing: FTSpacing.sm) {
                installmentMetricPill(
                    label: "Monthly",
                    value: plan.monthlyInstallment.formatted(as: tx.currency)
                )
                installmentMetricPill(
                    label: "1x Fee (\(plan.oneTimeFeePercent.asPercentage(decimals: 2)))",
                    value: plan.oneTimeFeeAmount.formatted(as: tx.currency)
                )
                installmentMetricPill(
                    label: "Mo Fee (\(plan.monthlyFeePercent.asPercentage(decimals: 2)))",
                    value: plan.totalMonthlyFees.formatted(as: tx.currency)
                )
            }

            VStack(spacing: 6) {
                HStack {
                    Text("\(plan.paidMonths) of \(plan.months) installments paid")
                        .font(.ftCaption)
                        .foregroundStyle(FTColor.textSecondary)
                    Spacer()
                    Text("\(plan.remainingAmount.formatted(as: tx.currency)) left")
                        .font(.ftCaption.weight(.semibold))
                        .foregroundStyle(FTColor.textPrimary)
                }
                FTProgressBar(
                    value: plan.progress,
                    color: plan.remainingMonths == 0 ? FTColor.income : FTColor.accent,
                    height: 8,
                    accessibilityTitle: "\(tx.title) installment progress"
                )
            }

            HStack {
                Text("Total repayment \(plan.totalRepayment.formatted(as: tx.currency))")
                    .font(.ftCaption)
                    .foregroundStyle(FTColor.textMuted)
                Spacer()
                if plan.remainingMonths > 0 {
                    Button {
                        ccStore.advanceInstallmentPaidMonth(transactionId: tx.id, accountId: account.id, delta: 1)
                    } label: {
                        Label("Mark +1 Paid", systemImage: "checkmark.circle")
                            .font(.ftCaption.weight(.semibold))
                            .foregroundStyle(FTColor.income)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(FTColor.income.opacity(0.14), in: .capsule)
                    }
                    .buttonStyle(.plain)
                } else {
                    BadgeView(text: "Completed", color: FTColor.income)
                }
            }
        }
        .padding(FTSpacing.lg)
        .ftGlass(FTRadius.lg)
    }

    private func installmentMetricPill(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.ftCaption)
                .foregroundStyle(FTColor.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(value)
                .font(.ftCallout.weight(.bold))
                .foregroundStyle(FTColor.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(FTSpacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FTColor.textPrimary.opacity(0.06), in: .rect(cornerRadius: FTRadius.sm))
    }
}

// MARK: - Sheet 1: Statement Import / Update Sheet

struct CreditCardStatementSheet: View {
    @Environment(\.dismiss) private var dismiss
    let cardId: UUID
    let cardName: String
    let currency: String
    var onSaved: ((CreditCardStatementDetails) -> Void)? = nil

    init(account: Account) {
        self.cardId = account.id
        self.cardName = account.name
        self.currency = account.currency
        self.onSaved = nil
    }

    init(cardId: UUID, cardName: String, currency: String, onSaved: ((CreditCardStatementDetails) -> Void)? = nil) {
        self.cardId = cardId
        self.cardName = cardName
        self.currency = currency
        self.onSaved = onSaved
    }

    @State private var mode = 0   // 0 = PDF File, 1 = Paste Text, 2 = Manual
    @State private var showingFileImporter = false
    @State private var pastedText = ""
    @State private var parseStatusMessage: String? = nil
    @State private var parseStatusIsError = false
    @State private var sourceLabel = "Manual Statement"

    @State private var statementDate = Date()
    @State private var paymentDueDate = Calendar.current.date(byAdding: .day, value: 25, to: Date()) ?? Date()
    @State private var statementOutstandingText = ""
    @State private var amountToAvoidText = ""
    @State private var minimumDueText = ""
    @State private var didSubmit = false

    private let ccStore = CreditCardAccountStore.shared

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                ScrollView {
                    VStack(spacing: FTSpacing.lg) {
                        FTSegmentedControl(options: ["PDF File", "Paste Text", "Manual"], selection: $mode)

                        if mode == 0 {
                            pdfUploadCard
                        } else if mode == 1 {
                            pasteTextCard
                        }

                        if let status = parseStatusMessage {
                            HStack(spacing: FTSpacing.sm) {
                                Image(systemName: parseStatusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                    .foregroundStyle(parseStatusIsError ? FTColor.gold : FTColor.income)
                                Text(status)
                                    .font(.ftCaption)
                                    .foregroundStyle(FTColor.textPrimary)
                                Spacer()
                            }
                            .padding(FTSpacing.md)
                            .ftGlass(FTRadius.md)
                        }

                        reviewFieldsCard
                        Color.clear.frame(height: 80)
                    }
                    .padding(.horizontal, FTSpacing.screen)
                    .padding(.top, FTSpacing.sm)
                }
                .scrollDismissesKeyboard(.interactively)

                Button { saveStatement() } label: {
                    Text("Apply Statement")
                }
                .buttonStyle(.ftPrimary)
                .padding(.horizontal, FTSpacing.screen)
                .padding(.bottom, FTSpacing.sm)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { FTBackdrop() }
            .navigationTitle("Import Statement")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: $showingFileImporter,
                allowedContentTypes: [.pdf],
                allowsMultipleSelection: false
            ) { result in
                handlePDFSelection(result)
            }
            .onAppear(perform: loadExisting)
            .dismissKeyboardOnTap()
        }
    }

    private var pdfUploadCard: some View {
        VStack(spacing: FTSpacing.md) {
            FTIconTile(symbol: "doc.text.magnifyingglass", tint: FTColor.accent, size: 48)
            Text("Select Credit Card Statement PDF")
                .font(.ftHeadline)
                .foregroundStyle(FTColor.textPrimary)
            Text("Extracts Payment Due Date, Outstanding as per Statement, Amount to Avoid Charges, and Minimum Amount Due on-device for your review.")
                .font(.ftCaption)
                .foregroundStyle(FTColor.textSecondary)
                .multilineTextAlignment(.center)
            Button { showingFileImporter = true } label: {
                Label("Choose PDF Statement", systemImage: "folder.badge.plus")
                    .font(.ftBodySemibold)
                    .foregroundStyle(FTColor.accent)
                    .padding(.horizontal, FTSpacing.lg)
                    .padding(.vertical, 10)
                    .background(FTColor.accent.opacity(0.14), in: .capsule)
            }
            .buttonStyle(.plain)
        }
        .padding(FTSpacing.lg)
        .frame(maxWidth: .infinity)
        .ftGlass(FTRadius.lg)
    }

    private var pasteTextCard: some View {
        VStack(alignment: .leading, spacing: FTSpacing.sm) {
            Text("PASTE E-STATEMENT OR BANK EMAIL")
                .font(.ftLabel).tracking(1.6).fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(FTColor.textMuted)
            TextEditor(text: $pastedText)
                .font(.ftCaption)
                .frame(minHeight: 110)
                .scrollContentBackground(.hidden)
                .padding(FTSpacing.sm)
                .ftGlass(FTRadius.md)
            Button { parsePastedText() } label: {
                Label("Extract Payment Details", systemImage: "sparkles")
                    .font(.ftBodySemibold)
                    .foregroundStyle(FTColor.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(FTColor.accent.opacity(0.14), in: .rect(cornerRadius: FTRadius.sm))
            }
            .buttonStyle(.plain)
            .disabled(pastedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var reviewFieldsCard: some View {
        VStack(alignment: .leading, spacing: FTSpacing.sm) {
            Text("PAYMENT DETAILS FROM STATEMENT")
                .font(.ftLabel).tracking(1.6).fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(FTColor.textMuted)

            VStack(spacing: 0) {
                DatePicker("Statement Date", selection: $statementDate, displayedComponents: .date)
                    .font(.ftBody)
                    .foregroundStyle(FTColor.textSecondary)
                    .tint(FTColor.accent)
                    .padding(.vertical, 11)

                Divider().opacity(0.4)

                DatePicker("Payment Due Date", selection: $paymentDueDate, displayedComponents: .date)
                    .font(.ftBody)
                    .foregroundStyle(FTColor.textSecondary)
                    .tint(FTColor.accent)
                    .padding(.vertical, 11)

                Divider().opacity(0.4)

                amountRow("Outstanding as per Statement", text: $statementOutstandingText, tint: FTColor.textPrimary)
                Divider().opacity(0.4)

                amountRow("Amount to Avoid Charges", text: $amountToAvoidText, tint: FTColor.accent)
                Divider().opacity(0.4)

                amountRow("Minimum Amount Due", text: $minimumDueText, tint: FTColor.gold)
            }
            .padding(.horizontal, FTSpacing.lg)
            .ftGlass(FTRadius.md)
        }
    }

    private func amountRow(_ label: String, text: Binding<String>, tint: Color) -> some View {
        HStack(spacing: FTSpacing.sm) {
            Text(label)
                .font(.ftBody)
                .foregroundStyle(FTColor.textSecondary)
            Spacer()
            Text(currency)
                .font(.ftCaption)
                .foregroundStyle(FTColor.textMuted)
            AmountTextField("0.00", text: text, font: .ftBodySemibold)
                .foregroundStyle(tint)
                .frame(maxWidth: 115)
        }
        .padding(.vertical, 13)
    }

    private func loadExisting() {
        guard let stmt = ccStore.profile(for: cardId).latestStatement else { return }
        statementDate = stmt.statementDate
        paymentDueDate = stmt.paymentDueDate
        sourceLabel = stmt.sourceLabel
        statementOutstandingText = AmountTextField.format(String(format: "%.2f", stmt.outstandingAsPerStatement))
        amountToAvoidText = AmountTextField.format(String(format: "%.2f", stmt.amountToAvoidCharges))
        minimumDueText = AmountTextField.format(String(format: "%.2f", stmt.minimumAmountDue))
    }

    private func handlePDFSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            sourceLabel = url.lastPathComponent
            guard let text = CreditCardStatementParser.extractText(fromPDF: url) else {
                parseStatusIsError = true
                parseStatusMessage = "Could not read text from \(url.lastPathComponent) (it may be password-protected or scanned). Enter the figures below manually."
                return
            }
            applyParsed(CreditCardStatementParser.parse(text: text), sourceName: url.lastPathComponent)
        case .failure:
            parseStatusIsError = true
            parseStatusMessage = "Could not open the selected PDF file."
        }
    }

    private func parsePastedText() {
        sourceLabel = "Pasted Statement"
        applyParsed(CreditCardStatementParser.parse(text: pastedText), sourceName: "pasted text")
    }

    private func applyParsed(_ parsed: ParsedCreditCardStatement, sourceName: String) {
        if let d = parsed.statementDate { statementDate = d }
        if let d = parsed.paymentDueDate { paymentDueDate = d }
        if let v = parsed.outstandingAsPerStatement {
            statementOutstandingText = AmountTextField.format(String(format: "%.2f", v))
        }
        if let v = parsed.amountToAvoidCharges {
            amountToAvoidText = AmountTextField.format(String(format: "%.2f", v))
        }
        if let v = parsed.minimumAmountDue {
            minimumDueText = AmountTextField.format(String(format: "%.2f", v))
        }

        if parsed.extractedFieldCount > 0 {
            parseStatusIsError = false
            parseStatusMessage = "Extracted \(parsed.extractedFieldCount) field(s) from \(sourceName). Review and confirm below."
        } else {
            parseStatusIsError = true
            parseStatusMessage = "No statement figures were automatically matched in \(sourceName). You can enter them manually below."
        }
    }

    private func saveStatement() {
        guard !didSubmit else { return }
        let stmtOut = AmountTextField.double(from: statementOutstandingText)
        let avoidRaw = AmountTextField.double(from: amountToAvoidText)
        let avoid = avoidRaw > 0 || !amountToAvoidText.trimmingCharacters(in: .whitespaces).isEmpty ? avoidRaw : stmtOut
        let minDue = AmountTextField.double(from: minimumDueText)
        let finalSource = mode == 2 ? "Manual Statement" : sourceLabel

        let details = CreditCardStatementDetails(
            statementDate: statementDate,
            paymentDueDate: paymentDueDate,
            outstandingAsPerStatement: stmtOut,
            amountToAvoidCharges: avoid,
            minimumAmountDue: minDue,
            sourceLabel: finalSource
        )
        ccStore.applyStatement(details, for: cardId)
        onSaved?(details)

        if minDue > 0 {
            NotificationService.shared.scheduleCreditCardReminder(
                cardName: cardName,
                dueDate: paymentDueDate,
                minimumPayment: minDue,
                currency: currency,
                id: cardId.uuidString
            )
        }
        didSubmit = true
        dismiss()
    }
}

// MARK: - Sheet 2: Easy to Installment (EPP) Converter Sheet

struct CreditCardInstallmentSheet: View {
    @Environment(\.dismiss) private var dismiss
    let cardId: UUID
    let transaction: Transaction

    init(account: Account, transaction: Transaction) {
        self.cardId = account.id
        self.transaction = transaction
    }

    init(cardId: UUID, transaction: Transaction) {
        self.cardId = cardId
        self.transaction = transaction
    }

    @State private var months: Int = 6
    @State private var customMonthsText = "6"
    @State private var paidMonths: Int = 0
    @State private var oneTimeFeeText = "0"
    @State private var monthlyFeeText = "0"
    @State private var oneTimeFeeBillingIndex = 0   // 0 = 1st Statement, 1 = Spread Monthly
    @State private var showingRemoveConfirm = false
    @State private var didSubmit = false

    private let ccStore = CreditCardAccountStore.shared
    private let tenurePresets = [3, 6, 9, 12, 18, 24, 36]

    private var isExisting: Bool {
        ccStore.installmentPlan(for: transaction.id, accountId: cardId) != nil
    }

    private var oneTimeFeePercent: Double {
        max(0, AmountTextField.double(from: oneTimeFeeText))
    }

    private var monthlyFeePercent: Double {
        max(0, AmountTextField.double(from: monthlyFeeText))
    }

    private var billingMode: CreditCardOneTimeFeeBilling {
        oneTimeFeeBillingIndex == 0 ? .firstStatement : .spreadMonthly
    }

    private var previewPlan: CreditCardInstallmentPlan {
        CreditCardInstallmentPlan(
            transactionId: transaction.id,
            principal: transaction.amount,
            months: max(1, months),
            paidMonths: min(paidMonths, max(1, months)),
            oneTimeFeePercent: oneTimeFeePercent,
            monthlyFeePercent: monthlyFeePercent,
            oneTimeFeeBilling: billingMode,
            startDate: transaction.date
        )
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                ScrollView {
                    VStack(spacing: FTSpacing.lg) {
                        transactionSummaryCard
                        tenureSection
                        feesSection
                        oneTimeFeeBillingSection
                        if isExisting { progressSection }
                        breakdownCard
                        Color.clear.frame(height: 85)
                    }
                    .padding(.horizontal, FTSpacing.screen)
                    .padding(.top, FTSpacing.sm)
                }
                .scrollDismissesKeyboard(.interactively)

                bottomButtons
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { FTBackdrop() }
            .navigationTitle("Easy Installment")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") { dismiss() }
                }
            }
            .confirmationDialog(
                "Remove Installment Plan?",
                isPresented: $showingRemoveConfirm,
                titleVisibility: .visible
            ) {
                Button("Remove Plan", role: .destructive) {
                    ccStore.removeInstallmentPlan(for: transaction.id, accountId: cardId)
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The transaction stays in your ledger as a regular card purchase.")
            }
            .onAppear(perform: loadExisting)
            .dismissKeyboardOnTap()
        }
    }

    private var transactionSummaryCard: some View {
        HStack(spacing: FTSpacing.md) {
            FTIconTile(symbol: transaction.category.icon, tint: Color.fromString(transaction.category.color), size: 42)
            VStack(alignment: .leading, spacing: 2) {
                Text(transaction.title)
                    .font(.ftBodySemibold)
                    .foregroundStyle(FTColor.textPrimary)
                    .lineLimit(1)
                Text(transaction.date.formatted)
                    .font(.ftCaption)
                    .foregroundStyle(FTColor.textSecondary)
            }
            Spacer()
            Text(transaction.amount.formatted(as: transaction.currency))
                .font(.ftHeadline)
                .foregroundStyle(FTColor.textPrimary)
        }
        .padding(FTSpacing.lg)
        .ftGlass(FTRadius.lg)
    }

    private var tenureSection: some View {
        let cols = Array(repeating: GridItem(.flexible(), spacing: FTSpacing.sm), count: 4)
        return VStack(alignment: .leading, spacing: FTSpacing.sm) {
            Text("TENURE (MONTHS)")
                .font(.ftLabel).tracking(1.6).fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(FTColor.textMuted)

            LazyVGrid(columns: cols, spacing: FTSpacing.sm) {
                ForEach(tenurePresets, id: \.self) { preset in
                    let selected = months == preset
                    Button {
                        months = preset
                        customMonthsText = "\(preset)"
                        if paidMonths > preset { paidMonths = preset }
                    } label: {
                        Text("\(preset)m")
                            .font(.ftCallout)
                            .foregroundStyle(selected ? .white : FTColor.textPrimary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background {
                                if selected {
                                    RoundedRectangle(cornerRadius: FTRadius.sm)
                                        .fill(FTColor.accentGradient)
                                } else {
                                    RoundedRectangle(cornerRadius: FTRadius.sm)
                                        .fill(Color.clear)
                                        .ftGlass(FTRadius.sm)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                }

                // Custom months box
                TextField("Mo", text: $customMonthsText)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.center)
                    .font(.ftCallout)
                    .foregroundStyle(FTColor.textPrimary)
                    .padding(.vertical, 10)
                    .ftGlass(FTRadius.sm)
                    .onChange(of: customMonthsText) { _, newVal in
                        if let parsed = Int(newVal), parsed >= 1 {
                            months = min(parsed, 60)
                            if paidMonths > months { paidMonths = months }
                        }
                    }
            }
        }
    }

    private var feesSection: some View {
        let plan = previewPlan
        return VStack(alignment: .leading, spacing: FTSpacing.sm) {
            Text("FEES (PERCENTAGE)")
                .font(.ftLabel).tracking(1.6).fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(FTColor.textMuted)

            VStack(spacing: 0) {
                HStack(spacing: FTSpacing.md) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("One-Time Fee (%)")
                            .font(.ftBody)
                            .foregroundStyle(FTColor.textPrimary)
                        Text("= \(plan.oneTimeFeeAmount.formatted(as: transaction.currency))")
                            .font(.ftCaption)
                            .foregroundStyle(FTColor.textSecondary)
                    }
                    Spacer()
                    HStack(spacing: 4) {
                        AmountTextField("0", text: $oneTimeFeeText, font: .ftBodySemibold)
                            .foregroundStyle(FTColor.textPrimary)
                            .frame(width: 72)
                        Text("%")
                            .font(.ftCallout)
                            .foregroundStyle(FTColor.textSecondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(FTColor.textPrimary.opacity(0.06), in: .rect(cornerRadius: FTRadius.sm))
                }
                .padding(.vertical, 12)

                Divider().opacity(0.4)

                HStack(spacing: FTSpacing.md) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Monthly Fee (%)")
                            .font(.ftBody)
                            .foregroundStyle(FTColor.textPrimary)
                        Text("= \(plan.monthlyFeeAmount.formatted(as: transaction.currency))/mo")
                            .font(.ftCaption)
                            .foregroundStyle(FTColor.textSecondary)
                    }
                    Spacer()
                    HStack(spacing: 4) {
                        AmountTextField("0", text: $monthlyFeeText, font: .ftBodySemibold)
                            .foregroundStyle(FTColor.textPrimary)
                            .frame(width: 72)
                        Text("%/mo")
                            .font(.ftCallout)
                            .foregroundStyle(FTColor.textSecondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(FTColor.textPrimary.opacity(0.06), in: .rect(cornerRadius: FTRadius.sm))
                }
                .padding(.vertical, 12)
            }
            .padding(.horizontal, FTSpacing.lg)
            .ftGlass(FTRadius.md)
        }
    }

    private var oneTimeFeeBillingSection: some View {
        VStack(alignment: .leading, spacing: FTSpacing.sm) {
            Text("ONE-TIME FEE BILLING")
                .font(.ftLabel).tracking(1.6).fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(FTColor.textMuted)
            FTSegmentedControl(
                options: [CreditCardOneTimeFeeBilling.firstStatement.label, CreditCardOneTimeFeeBilling.spreadMonthly.label],
                selection: $oneTimeFeeBillingIndex
            )
        }
    }

    private var progressSection: some View {
        VStack(alignment: .leading, spacing: FTSpacing.sm) {
            Text("INSTALLMENT PROGRESS")
                .font(.ftLabel).tracking(1.6).fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(FTColor.textMuted)
            Stepper(value: $paidMonths, in: 0...max(1, months)) {
                Text("Paid Installments: \(paidMonths) of \(months)")
                    .font(.ftBody)
                    .foregroundStyle(FTColor.textPrimary)
            }
            .padding(FTSpacing.lg)
            .ftGlass(FTRadius.md)
        }
    }

    private var breakdownCard: some View {
        let plan = previewPlan
        return VStack(spacing: FTSpacing.sm) {
            HStack(alignment: .firstTextBaseline) {
                Text("Monthly Installment")
                    .font(.ftBody)
                    .foregroundStyle(FTColor.textSecondary)
                Spacer()
                Text("\(plan.monthlyInstallment.formatted(as: transaction.currency))/mo")
                    .font(.ftTitle)
                    .foregroundStyle(FTColor.accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(.bottom, 4)

            Divider().opacity(0.4)

            if plan.oneTimeFeeBilling == .firstStatement && plan.oneTimeFeeAmount > 0 {
                summaryLine("1st Statement (incl. 1x fee)", plan.firstStatementPayment.formatted(as: transaction.currency), bold: true)
            }
            summaryLine("Principal", plan.principal.formatted(as: transaction.currency))
            summaryLine("One-Time Fee (\(plan.oneTimeFeePercent.asPercentage(decimals: 2)))", plan.oneTimeFeeAmount.formatted(as: transaction.currency))
            summaryLine("Monthly Fees (\(plan.monthlyFeePercent.asPercentage(decimals: 2)) × \(plan.months)m)", plan.totalMonthlyFees.formatted(as: transaction.currency))

            Divider().opacity(0.4)

            summaryLine("Total Fees", plan.totalFees.formatted(as: transaction.currency), bold: true)
            summaryLine("Total Repayment", plan.totalRepayment.formatted(as: transaction.currency), bold: true)
        }
        .padding(FTSpacing.lg)
        .ftGlass(FTRadius.lg)
    }

    private func summaryLine(_ label: String, _ value: String, bold: Bool = false) -> some View {
        HStack {
            Text(label)
                .font(bold ? .ftBodySemibold : .ftCaption)
                .foregroundStyle(bold ? FTColor.textPrimary : FTColor.textSecondary)
            Spacer()
            Text(value)
                .font(bold ? .ftBodySemibold.weight(.bold) : .ftCaption.weight(.semibold))
                .foregroundStyle(FTColor.textPrimary)
        }
    }

    private var bottomButtons: some View {
        HStack(spacing: FTSpacing.sm) {
            if isExisting {
                Button { showingRemoveConfirm = true } label: {
                    Text("Remove")
                        .font(.ftHeadline)
                        .foregroundStyle(FTColor.expense)
                        .padding(.horizontal, FTSpacing.lg)
                        .padding(.vertical, 17)
                        .background(FTColor.expense.opacity(0.14), in: .rect(cornerRadius: FTRadius.md + 2))
                }
                .buttonStyle(.plain)
            }

            Button { savePlan() } label: {
                Text(isExisting ? "Save Installment" : "Convert to Installment")
            }
            .buttonStyle(.ftPrimary)
        }
        .padding(.horizontal, FTSpacing.screen)
        .padding(.bottom, FTSpacing.sm)
    }

    private func loadExisting() {
        guard let existing = ccStore.installmentPlan(for: transaction.id, accountId: cardId) else { return }
        months = existing.months
        customMonthsText = "\(existing.months)"
        paidMonths = existing.paidMonths
        oneTimeFeeText = existing.oneTimeFeePercent > 0 ? String(format: "%.2f", existing.oneTimeFeePercent) : "0"
        monthlyFeeText = existing.monthlyFeePercent > 0 ? String(format: "%.2f", existing.monthlyFeePercent) : "0"
        oneTimeFeeBillingIndex = existing.oneTimeFeeBilling == .firstStatement ? 0 : 1
    }

    private func savePlan() {
        guard !didSubmit else { return }
        ccStore.setInstallmentPlan(previewPlan, for: cardId)
        didSubmit = true
        dismiss()
    }
}

// MARK: - Sheet 3: Record Credit Card Payment Sheet

struct CreditCardPaymentSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var appState
    @Query(filter: #Predicate<Account> { !$0.isArchived }) private var accounts: [Account]

    let account: Account
    let metrics: CreditCardAccountMetrics

    @State private var amountText = ""
    @State private var selectedSourceId: UUID? = nil
    @State private var paymentDate = Date()
    @State private var didSubmit = false

    private var fundingAccounts: [Account] {
        accounts.filter { $0.id != account.id && $0.type != .creditCard }
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                ScrollView {
                    VStack(spacing: FTSpacing.lg) {
                        quickSelectCard
                        paymentFormCard
                        Color.clear.frame(height: 85)
                    }
                    .padding(.horizontal, FTSpacing.screen)
                    .padding(.top, FTSpacing.sm)
                }
                .scrollDismissesKeyboard(.interactively)

                Button { recordPayment() } label: {
                    Text("Record Payment")
                }
                .buttonStyle(.ftPrimary)
                .disabled(AmountTextField.double(from: amountText) <= 0)
                .opacity(AmountTextField.double(from: amountText) <= 0 ? 0.55 : 1)
                .padding(.horizontal, FTSpacing.screen)
                .padding(.bottom, FTSpacing.sm)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { FTBackdrop() }
            .navigationTitle("Pay \(account.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") { dismiss() }
                }
            }
            .onAppear(perform: populateDefaults)
            .dismissKeyboardOnTap()
        }
    }

    private var quickSelectCard: some View {
        VStack(alignment: .leading, spacing: FTSpacing.sm) {
            Text("QUICK SELECT")
                .font(.ftLabel).tracking(1.6).fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(FTColor.textMuted)

            VStack(spacing: 0) {
                if metrics.remainingMinimumDue > 0 {
                    quickAmountRow("Minimum Amount Due", amount: metrics.remainingMinimumDue, color: FTColor.gold)
                    Divider().opacity(0.4)
                }
                if metrics.remainingToAvoidCharges > 0 {
                    quickAmountRow("Amount to Avoid Charges", amount: metrics.remainingToAvoidCharges, color: FTColor.accent)
                    Divider().opacity(0.4)
                }
                if metrics.statementRemaining > 0 {
                    quickAmountRow("Statement Outstanding", amount: metrics.statementRemaining, color: FTColor.textPrimary)
                    Divider().opacity(0.4)
                }
                quickAmountRow("Total Outstanding", amount: metrics.totalOutstanding, color: FTColor.expense)
            }
            .padding(.horizontal, FTSpacing.lg)
            .ftGlass(FTRadius.md)
        }
    }

    private func quickAmountRow(_ title: String, amount: Double, color: Color) -> some View {
        Button {
            amountText = AmountTextField.format(String(format: "%.2f", amount))
        } label: {
            HStack {
                Text(title)
                    .font(.ftBody)
                    .foregroundStyle(FTColor.textSecondary)
                Spacer()
                Text(amount.formatted(as: account.currency))
                    .font(.ftBodySemibold.weight(.bold))
                    .foregroundStyle(color)
            }
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var paymentFormCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: FTSpacing.md) {
                Text("Amount (\(account.currency))")
                    .font(.ftBody)
                    .foregroundStyle(FTColor.textSecondary)
                Spacer()
                AmountTextField("0.00", text: $amountText, font: .ftHeadline)
                    .foregroundStyle(FTColor.textPrimary)
                    .frame(maxWidth: 140)
            }
            .padding(.vertical, 13)

            Divider().opacity(0.4)

            DatePicker("Payment Date", selection: $paymentDate, displayedComponents: .date)
                .font(.ftBody)
                .foregroundStyle(FTColor.textSecondary)
                .tint(FTColor.accent)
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
                    HStack(spacing: FTSpacing.md) {
                        Text("Pay From")
                            .font(.ftBody)
                            .foregroundStyle(FTColor.textSecondary)
                        Spacer()
                        Text(selectedSourceLabel)
                            .font(.ftBodySemibold)
                            .foregroundStyle(FTColor.textPrimary)
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(FTColor.textMuted)
                    }
                    .padding(.vertical, 13)
                }
            }
        }
        .padding(.horizontal, FTSpacing.lg)
        .ftGlass(FTRadius.md)
    }

    private var selectedSourceLabel: String {
        guard let id = selectedSourceId,
              let src = fundingAccounts.first(where: { $0.id == id }) else {
            return "External / Unlinked"
        }
        return src.name
    }

    private func populateDefaults() {
        let suggested = metrics.remainingToAvoidCharges > 0
            ? metrics.remainingToAvoidCharges
            : metrics.totalOutstanding
        if suggested > 0 {
            amountText = AmountTextField.format(String(format: "%.2f", suggested))
        }
        selectedSourceId = fundingAccounts.first(where: { $0.isDefault })?.id ?? fundingAccounts.first?.id
    }

    private func recordPayment() {
        guard !didSubmit else { return }
        let amount = AmountTextField.double(from: amountText)
        guard amount > 0 else { return }

        let fx = CurrencyService.shared
        let baseAmount = fx.convert(amount, from: account.currency, to: appState.baseCurrency)

        if let srcId = selectedSourceId,
           let sourceAccount = fundingAccounts.first(where: { $0.id == srcId }) {
            let tx = Transaction(
                title: "Card Payment — \(account.name)",
                amount: amount,
                currency: account.currency,
                amountInBaseCurrency: baseAmount,
                type: .transfer,
                category: .creditCard,
                date: paymentDate,
                paymentMethod: .bankTransfer
            )
            tx.account = sourceAccount
            tx.toAccount = account
            sourceAccount.balance -= fx.convert(amount, from: account.currency, to: sourceAccount.currency)
            account.balance += amount
            sourceAccount.updatedAt = Date()
            account.updatedAt = Date()
            context.insert(tx)
        } else {
            let tx = Transaction(
                title: "Card Payment — \(account.name)",
                amount: amount,
                currency: account.currency,
                amountInBaseCurrency: baseAmount,
                type: .income,
                category: .creditCard,
                date: paymentDate,
                paymentMethod: .bankTransfer
            )
            tx.account = account
            account.balance += amount
            account.updatedAt = Date()
            context.insert(tx)
        }

        try? context.save()
        didSubmit = true
        dismiss()
    }
}
