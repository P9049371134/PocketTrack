//
//  FinancialPlanningService.swift
//  PocketTrack
//
//  Deterministic multi-objective financial planner supporting explicit editable
//  user assumptions (income overrides, upcoming expenses, savings starting balance,
//  and essential/discretionary category overrides), preserving small goals (P6-11),
//  and honoring common observation windows.
//

import Foundation
import SwiftData

nonisolated struct AISavingsBasis: Codable, Equatable, Sendable {
    let incomeKnown: Bool
    let expensesKnown: Bool
    let remaining: Decimal
    let appliedSavings: Decimal?
    let trim: Decimal
    let windowMonths: Int
    let extendedMonths: Int
}

@MainActor
enum FinancialPlanningService {
    private static let essentialCategoryKeywords = [
        "rent", "housing", "grocer", "bill", "utilit", "electric", "internet",
        "health", "medic", "doctor", "pharmacy", "education", "college", "tuition",
        "fuel", "transport", "commute", "emi", "insurance", "water", "gas"
    ]

    private static let discretionaryCategoryKeywords = [
        "food", "dining", "restaurant", "coffee", "shopping", "entertainment",
        "movie", "subscri", "travel", "vacation", "gift", "fitness", "game", "hobby"
    ]

    static func buildPlan(
        in context: ModelContext,
        title: String,
        kind: AIPlanGoalKind,
        targetAmount: Decimal,
        horizonMonths: Int,
        assumptions: AIPlanningAssumptions = .none,
        referenceDate: Date = .now,
        calendar: Calendar = .current
    ) throws -> AIPlanGoal {
        let clampedHorizon = max(1, min(60, horizonMonths))
        let analysis = try FinancialAnalysisService.analyzeSpendingHistory(
            in: context,
            monthsBack: 3,
            referenceDate: referenceDate,
            calendar: calendar
        )

        // Common observation window from first active month onward (retains quiet interior months, P6-11).
        let activeSeries = Array(analysis.monthlySeries.drop { $0.expenseCount == 0 && $0.income == .zero })
        let windowMonths = max(1, activeSeries.count)

        let recordedMonthlyIncome = LedgerCalculator.roundDecimal(analysis.totalPeriodIncome / Decimal(windowMonths), scale: 2)
        let recordedMonthlyExpense = LedgerCalculator.roundDecimal(analysis.totalPeriodExpenses / Decimal(windowMonths), scale: 2)

        let avgMonthlyIncome = assumptions.assumedMonthlyIncome ?? recordedMonthlyIncome
        let extraMonthlyExpense = max(.zero, assumptions.additionalMonthlyExpense ?? .zero)
        let avgMonthlyExpense: Decimal
        if let explicitExpected = assumptions.expectedMonthlyExpenses {
            avgMonthlyExpense = max(.zero, explicitExpected) + extraMonthlyExpense
        } else {
            avgMonthlyExpense = recordedMonthlyExpense + extraMonthlyExpense
        }
        let currentSurplus = avgMonthlyIncome - avgMonthlyExpense

        // Classify spending into Essential vs Discretionary vs Unknown respecting user overrides (P6-11).
        let allTransactions = try context.fetch(FetchDescriptor<Transaction>())
        let allFriends = try context.fetch(FetchDescriptor<Friend>())
        let threeMonthStart = LedgerCalculator.shiftedAnchorDate(referenceDate, for: .monthly, offset: -2, calendar: calendar)
        let rangeStart = LedgerCalculator.dateRange(for: .monthly, anchorDate: threeMonthStart, calendar: calendar).start
        let rangeEnd = LedgerCalculator.dateRange(for: .monthly, anchorDate: referenceDate, calendar: calendar)
        let window = DateRangeWindow(
            start: rangeStart,
            endExclusive: rangeEnd.endExclusive,
            displayEnd: rangeEnd.displayEnd,
            dayCount: max(1, calendar.dateComponents([.day], from: rangeStart, to: rangeEnd.endExclusive).day ?? 90),
            title: "3-Month Baseline"
        )

        let breakdown = LedgerCalculator.categoryBreakdown(from: allTransactions, within: window)
        var essentialTotal: Decimal = .zero
        var discretionaryTotal: Decimal = .zero
        var unknownTotal: Decimal = .zero
        var discretionaryItems: [CategoryBreakdownItem] = []

        for item in breakdown {
            let monthlyAvg = LedgerCalculator.roundDecimal(item.totalSpent / Decimal(windowMonths), scale: 2)
            let lower = item.name.lowercased()
            let userEssential = assumptions.essentialCategoryOverrides.contains {
                lower.contains($0.lowercased()) || $0.lowercased().contains(lower)
            }
            let userDiscretionary = assumptions.discretionaryCategoryOverrides.contains {
                lower.contains($0.lowercased()) || $0.lowercased().contains(lower)
            }

            if userEssential {
                essentialTotal += monthlyAvg
            } else if userDiscretionary {
                discretionaryTotal += monthlyAvg
                discretionaryItems.append(item)
            } else if essentialCategoryKeywords.contains(where: { lower.contains($0) }) {
                essentialTotal += monthlyAvg
            } else if discretionaryCategoryKeywords.contains(where: { lower.contains($0) }) {
                discretionaryTotal += monthlyAvg
                discretionaryItems.append(item)
            } else {
                unknownTotal += monthlyAvg
            }
        }

        // Preserve valid small goals (P6-11): do not clamp < ₹100 up to ₹100.
        let safeTarget = max(Decimal(string: "0.01")!, targetAmount)
        let existingSavings = max(.zero, assumptions.currentSavingsAvailable ?? .zero)
        let netRemainingTarget = max(.zero, safeTarget - existingSavings)
        let requiredMonthly = LedgerCalculator.roundDecimal(netRemainingTarget / Decimal(clampedHorizon), scale: 2)

        let incomeKnown = assumptions.assumedMonthlyIncome != nil || analysis.totalPeriodIncome > 0
        let expensesKnown = assumptions.expectedMonthlyExpenses != nil || analysis.totalPeriodExpenses > 0
        let uncertain = netRemainingTarget > 0 && (!incomeKnown || !expensesKnown)
        let cut20Discretionary = LedgerCalculator.roundDecimal(min(discretionaryTotal, avgMonthlyExpense) / 5, scale: 2)
        let currentSavingsRateCapacity = max(.zero, currentSurplus)
        // Apply the trim before clamping. A deficit must be covered before any saving is possible.
        let balancedMonthlyCapacity = max(.zero, currentSurplus + cut20Discretionary)

        let scenarioBaseline = makeScenario(
            title: "Current Pace",
            summary: uncertain ? "Keep current spending unchanged." : "Saves existing monthly net surplus (\(INRFormatter.string(from: currentSavingsRateCapacity))/mo) without spending cuts.",
            capacity: currentSavingsRateCapacity,
            requiredMonthly: requiredMonthly,
            targetAmount: netRemainingTarget,
            surplusAfterGoal: currentSurplus - requiredMonthly,
            duration: clampedHorizon, uncertain: uncertain,
            tradeOffs: uncertain ? ["Feasibility depends on your monthly cashflow."] : currentSavingsRateCapacity * Decimal(clampedHorizon) >= netRemainingTarget
                ? ["Maintains current lifestyle while meeting your \(clampedHorizon)-month target."]
                : ["Short by \(INRFormatter.string(from: max(.zero, requiredMonthly - currentSurplus)))/month unless income rises, discretionary spending drops, or timeline extends."]
        )

        let scenarioBalanced = makeScenario(
            title: "Balanced Trim (20% Cut)",
            summary: "Trims discretionary spending by ~20% (\(INRFormatter.string(from: cut20Discretionary))/mo).",
            capacity: balancedMonthlyCapacity,
            requiredMonthly: requiredMonthly,
            targetAmount: netRemainingTarget,
            surplusAfterGoal: currentSurplus + cut20Discretionary - requiredMonthly,
            duration: clampedHorizon, uncertain: uncertain,
            tradeOffs: discretionaryItems.prefix(2).map {
                let trim = LedgerCalculator.roundDecimal(($0.totalSpent / Decimal(windowMonths)) * Decimal(string: "0.20")!, scale: 0)
                return "Trim \($0.name) by ~\(INRFormatter.string(from: trim))/month."
            }
        )

        // A bounded alternative horizon keeps comparisons useful even with very little surplus.
        let extendedMonths = clampedHorizon + 6
        let relaxedRequired = LedgerCalculator.roundDecimal(netRemainingTarget / Decimal(max(1, extendedMonths)), scale: 2)
        let scenarioExtended = makeScenario(
            title: "Extended (\(extendedMonths) Mo)",
            summary: "Lowers monthly savings requirement to \(INRFormatter.string(from: relaxedRequired))/month.",
            capacity: currentSavingsRateCapacity,
            requiredMonthly: relaxedRequired,
            targetAmount: netRemainingTarget,
            surplusAfterGoal: currentSurplus - relaxedRequired,
            duration: extendedMonths, uncertain: uncertain,
            tradeOffs: ["Extends timeline to \(extendedMonths) month(s) with lower monthly pressure."]
        )

        var steps: [AIPlanStep] = []
        if existingSavings > .zero {
            steps.append(
                AIPlanStep(
                    title: "Apply Existing Savings Balance",
                    detail: "Earmarks \(INRFormatter.string(from: min(existingSavings, safeTarget))) already on hand, leaving \(INRFormatter.string(from: netRemainingTarget)) to accumulate.",
                    targetMonthlyDelta: existingSavings
                )
            )
        }

        let shortfall = max(.zero, requiredMonthly - currentSurplus)
        if shortfall > .zero && !uncertain {
            var remainingCut = shortfall
            for item in discretionaryItems.prefix(3) where remainingCut > .zero {
                let itemMonthly = LedgerCalculator.roundDecimal(item.totalSpent / Decimal(windowMonths), scale: 2)
                let suggestedCut = min(remainingCut, LedgerCalculator.roundDecimal(itemMonthly * Decimal(string: "0.25")!, scale: 0))
                if suggestedCut > .zero {
                    steps.append(
                        AIPlanStep(
                            title: "Cap \(item.name) Spending",
                            detail: "Target saving ~\(INRFormatter.string(from: suggestedCut))/mo vs your recent average of \(INRFormatter.string(from: itemMonthly))/mo.",
                            targetMonthlyDelta: suggestedCut,
                            categoryName: item.name
                        )
                    )
                    remainingCut -= suggestedCut
                }
            }
        }

        if kind == .friendDebtRepayment {
            let friendSummary = LedgerCalculator.friendSummary(from: allFriends)
            if friendSummary.totalIOwe > .zero {
                steps.insert(
                    AIPlanStep(
                        title: "Prioritize Outstanding Friend Payables",
                        detail: "Current friend ledger shows you owe \(INRFormatter.string(from: friendSummary.totalIOwe)) across unsettled friends.",
                        targetMonthlyDelta: LedgerCalculator.roundDecimal(friendSummary.totalIOwe / Decimal(clampedHorizon), scale: 0)
                    ),
                    at: 0
                )
            }
            if friendSummary.totalOwedToMe > .zero {
                steps.append(
                    AIPlanStep(
                        title: "Follow Up on Receivables",
                        detail: "Friends currently owe you \(INRFormatter.string(from: friendSummary.totalOwedToMe)); settling part of this improves cashflow without extra cuts.",
                        targetMonthlyDelta: friendSummary.totalOwedToMe
                    )
                )
            }
        }

        if steps.isEmpty && netRemainingTarget > 0 {
            steps.append(
                AIPlanStep(
                    title: "Set Aside Monthly Savings Manually",
                    detail: "Plan to set aside \(INRFormatter.string(from: requiredMonthly))/month toward \"\(title)\" after income arrives (PocketTrack never transfers money from your bank account automatically).",
                    targetMonthlyDelta: requiredMonthly
                )
            )
        }

        var planAssumptions = [
            "Baseline averages computed across a common \(windowMonths)-month window using recorded personal cashflow only (excluding friend ledger movements).",
            "Categories not explicitly classified by you use heuristic grouping (essential vs discretionary); unclassified/custom categories (\(INRFormatter.string(from: unknownTotal))/mo) remain untouched."
        ]
        if let overrideIncome = assumptions.assumedMonthlyIncome {
            planAssumptions.append("Assumed monthly income override: \(INRFormatter.string(from: overrideIncome)) (recorded average was \(INRFormatter.string(from: recordedMonthlyIncome))).")
        } else if avgMonthlyIncome <= .zero {
            planAssumptions.append("No personal income was recorded in this window; savings feasibility assumes income data is missing or logged separately.")
        }
        if let explicitExpected = assumptions.expectedMonthlyExpenses {
            planAssumptions.append("Assumed total monthly expenses override: \(INRFormatter.string(from: explicitExpected)) (recorded average was \(INRFormatter.string(from: recordedMonthlyExpense))).")
        }
        if extraMonthlyExpense > .zero {
            planAssumptions.append("Included additional planned monthly obligation: \(INRFormatter.string(from: extraMonthlyExpense))/mo.")
        }
        if !assumptions.essentialCategoryOverrides.isEmpty {
            planAssumptions.append("Treated as essential per your instruction: \(assumptions.essentialCategoryOverrides.joined(separator: ", ")).")
        }
        if !assumptions.discretionaryCategoryOverrides.isEmpty {
            planAssumptions.append("Treated as discretionary per your instruction: \(assumptions.discretionaryCategoryOverrides.joined(separator: ", ")).")
        }

        var risks: [String] = []
        if !incomeKnown && netRemainingTarget > 0 {
            risks.append("Missing recorded income prevents verifying true net monthly surplus.")
        } else if !expensesKnown && netRemainingTarget > 0 {
            risks.append("Monthly expenses are needed to check feasibility.")
        } else if currentSurplus < requiredMonthly && netRemainingTarget > 0 {
            risks.append("Required \(INRFormatter.string(from: requiredMonthly))/mo exceeds projected monthly net surplus (\(INRFormatter.string(from: max(.zero, currentSurplus)))/mo) by \(INRFormatter.string(from: requiredMonthly - currentSurplus))/mo.")
        }
        if windowMonths < 2 {
            risks.append("Fewer than 2 months of recorded transactions; single-month variance may shift averages.")
        }

        return AIPlanGoal(
            id: UUID(),
            sourceResultID: analysis.resultID,
            title: title,
            kind: kind,
            targetAmount: safeTarget,
            horizonMonths: clampedHorizon,
            baselineMonthlyIncome: avgMonthlyIncome,
            baselineMonthlyExpense: avgMonthlyExpense,
            essentialMonthlyEstimate: essentialTotal,
            discretionaryMonthlyEstimate: discretionaryTotal,
            unclassifiedMonthlyEstimate: unknownTotal,
            assumptions: planAssumptions,
            risks: risks,
            steps: steps,
            scenarios: [scenarioBaseline, scenarioBalanced, scenarioExtended],
            savingsBasis: AISavingsBasis(incomeKnown: incomeKnown, expensesKnown: expensesKnown,
                remaining: netRemainingTarget, appliedSavings: assumptions.currentSavingsAvailable,
                trim: cut20Discretionary, windowMonths: windowMonths, extendedMonths: extendedMonths),
            createdAt: .now,
            updatedAt: .now
        )
    }

    private static func makeScenario(
        title: String,
        summary: String,
        capacity: Decimal,
        requiredMonthly: Decimal,
        targetAmount: Decimal,
        surplusAfterGoal: Decimal,
        duration: Int, uncertain: Bool,
        tradeOffs: [String]
    ) -> AIPlanScenario {
        let monthsNeeded: Int?
        if targetAmount <= .zero {
            monthsNeeded = 0
        } else if !uncertain && capacity > .zero {
            var raw = targetAmount / capacity
            var rounded = Decimal.zero
            NSDecimalRound(&rounded, &raw, 0, .up)
            monthsNeeded = Int(NSDecimalNumber(decimal: rounded).stringValue)
        } else {
            monthsNeeded = nil
        }

        let feasibility: String
        if uncertain {
            feasibility = "Awaiting cashflow"
        } else if targetAmount <= .zero || capacity * Decimal(duration) >= targetAmount {
            feasibility = "Feasible on schedule"
        } else if capacity > .zero {
            feasibility = "Achievable with extended timeline"
        } else {
            feasibility = "Needs extra income or cuts"
        }

        return AIPlanScenario(
            id: UUID(),
            title: title,
            summary: summary,
            monthlyRequiredSaving: requiredMonthly,
            estimatedMonthsToTarget: monthsNeeded,
            monthlySurplusAfterGoal: surplusAfterGoal,
            feasibilityLabel: feasibility,
            tradeOffs: tradeOffs.isEmpty ? ["Balanced option with moderate adjustments."] : tradeOffs
        )
    }
}

extension FinancialPlanningService {
    static func savingsReply(_ plan: AIPlanGoal, record: AIToolCallRecord, chart: Bool) -> AIChatMessage {
        guard let basis = plan.savingsBasis, let first = plan.scenarios.first, let extended = plan.scenarios.last else {
            return AIChatMessage(role: .systemNotice, content: "I couldn’t verify the savings scenarios.", toolCalls: [record])
        }
        func money(_ value: Decimal) -> String { INRFormatter.string(from: value) }
        let monthly = first.monthlyRequiredSaving
        let expense = plan.baselineMonthlyExpense
        let income = plan.baselineMonthlyIncome
        let pending = basis.remaining > 0 && (!basis.incomeKnown || !basis.expensesKnown)
        var lines = [String]()
        if basis.remaining == 0 {
            lines.append("Your stated savings already cover the \(money(plan.targetAmount)) goal.")
        } else {
            lines.append("For \(money(plan.targetAmount)) in \(plan.horizonMonths) months, set aside about \(money(monthly))/month.")
            let lastPayment = basis.remaining - monthly * Decimal(plan.horizonMonths - 1)
            if lastPayment != monthly && lastPayment > 0 {
                lines.append("Set aside \(money(lastPayment)) in the final month to cover rounding.")
            }
            if let savings = basis.appliedSavings {
                lines.append("After applying \(money(savings)) in existing savings, \(money(basis.remaining)) remains.")
            } else {
                lines.append("This assumes you’re starting from zero.")
            }
            if basis.expensesKnown {
                lines.append("Monthly spending baseline: \(money(expense)).")
                if basis.incomeKnown {
                    let surplus = income - expense
                    lines.append("At \(money(income)) income, your monthly cashflow is \(money(surplus)). " +
                        (surplus * Decimal(plan.horizonMonths) >= basis.remaining ? "The goal fits at your current pace." : "You’re short by \(money(basis.remaining - surplus * Decimal(plan.horizonMonths))) over the full term."))
                    if basis.trim > 0 {
                        let after = basis.remaining - (surplus + basis.trim) * Decimal(plan.horizonMonths)
                        lines.append("Cutting discretionary costs by 20% frees \(money(basis.trim))/month. " +
                            (after <= 0 ? "That covers the goal." : "You’d still need \(money(after)) more over the full term."))
                    }
                } else {
                    lines.append("At this spending level, you’d need about \(money(expense + monthly)) income per month.")
                    if basis.trim > 0 {
                        lines.append("A 20% discretionary cut lowers the income needed to \(money(expense + monthly - basis.trim))/month.")
                    }
                }
            }
            lines.append("Over \(basis.extendedMonths) months, the target drops to about \(money(extended.monthlyRequiredSaving))/month.")
            if !basis.incomeKnown {
                lines.append("What monthly take-home income should I use to check feasibility?")
            } else if !basis.expensesKnown {
                lines.append("What monthly spending should I use to check feasibility?")
            }
        }
        var message = AIChatMessage(role: .assistant, content: lines.joined(separator: "\n"), toolCalls: [record],
            charts: chart && !pending ? [AIChartService.buildPlanScenarioChart(from: plan)] : [],
            plans: [plan], diagnosticsSummary: "Native savings comparison • 0 inference passes", usedFinancialData: true)
        message.turnStatus = pending ? .awaitingInput : .completed
        return message
    }
}
