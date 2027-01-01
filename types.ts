





export type Page = 'Dashboard' | 'Summary' | 'Wealth Analytics' | 'Accounts' | 'Goals' | 'Liabilities' | 'Transactions' | 'Budgets' | 'Analysis' | 'Forecast' | 'Zakat' | 'Notifications' | 'Settings' | 'Investments' | 'Plan' | 'Wealth Ultra' | 'Market Events' | 'Recovery Plan' | 'Investment Plan' | 'Dividend Tracker' | 'AI Rebalancer' | 'Watchlist' | 'Assets' | 'System & APIs Health' | 'Statement Upload' | 'Statement History' | 'Commodities' | 'Engines & Tools' | 'Installments' | 'Rewards' | 'Documents' | 'Subscriptions' | 'Estate';

/** User tasks on the Notifications page (persisted per account). */
export type TodoPriority = 'low' | 'medium' | 'high';
export type TodoStatus = 'open' | 'completed';
/** When not `done`, completing the parent rolls due date forward instead of archiving (see TodosContext). */
export type TodoRecurrence = 'none' | 'daily' | 'weekly' | 'monthly';

export interface TodoSubtask {
  id: string;
  title: string;
  done: boolean;
}

/** Attachment metadata in localStorage; file bytes in IndexedDB (see todoAttachmentIdb). */
export interface TodoAttachmentMeta {
  id: string;
  name: string;
  mimeType: string;
  sizeBytes: number;
  createdAt: string;
}

export interface TodoItem {
  id: string;
  title: string;
  notes?: string;
  priority: TodoPriority;
  status: TodoStatus;
  /** Calendar day yyyy-mm-dd */
  dueDate?: string;
  /** Local wall time HH:mm (24h), together with dueDate for reminders */
  dueTime?: string;
  /** Minutes before due date+time to show in-app toast (default applied in UI if unset) */
  reminderMinutesBefore?: number;
  recurrence?: TodoRecurrence;
  /** Last calendar day we fired the due reminder (yyyy-mm-dd) */
  lastReminderNotifiedYmd?: string;
  /** Show at top of lists */
  pinned?: boolean;
  /** Hide from due/overdue until this calendar day (yyyy-mm-dd) */
  snoozedUntil?: string;
  /** List / project bucket */
  listId?: string;
  /** Free-form tags (lowercase recommended) */
  tags?: string[];
  subtasks?: TodoSubtask[];
  /** File metadata only; blobs stored separately in IndexedDB. */
  attachments?: TodoAttachmentMeta[];
  linkedPage?: Page;
  /** When created from an alert row */
  sourceNotificationId?: string;
  createdAt: string;
  updatedAt: string;
  completedAt?: string;
  sortOrder: number;
}

export type UserRole = 'Admin' | 'Restricted';
export type ApprovalStatus = 'Pending' | 'Approved' | 'Rejected';

/** Account role for cash allocation and sweep logic (logic layer). */
export type AccountRole =
  | 'operating_cash'
  | 'physical_cash'
  | 'salary_receiving'
  | 'bills_payment'
  | 'emergency_reserve'
  | 'investment_funding'
  | 'trading_capital'
  | 'long_term_savings'
  | 'goal_reserve'
  | 'debt_servicing';

/** Bucket type for cash separation (operating vs investable etc.). */
export type AccountBucketType = 'operating' | 'reserve' | 'provision' | 'goal' | 'investable';

/** Transaction type for classification and reporting (logic layer). */
export type TransactionType =
  | 'income'
  | 'transfer'
  | 'expense'
  | 'investment_buy'
  | 'investment_sell'
  | 'dividend'
  | 'interest'
  | 'fee'
  | 'refund'
  | 'debt_payment'
  | 'goal_contribution'
  | 'goal_withdrawal'
  | 'adjustment'
  | 'fx_conversion'
  | 'cash_deposit'
  | 'cash_withdrawal';

/** Profile fields for logic (base currency, timezone, etc.). Can be backed by Settings or a profile table later. */
export interface Profile {
  baseCurrency?: 'SAR' | 'USD';
  timezone?: string;
  riskProfile?: RiskProfile;
  investmentStyle?: string;
  familySize?: number;
  salaryCycle?: 'monthly' | 'bi-weekly' | 'annual';
}

export interface Goal {
  id: string;
  user_id?: string;
  name: string;
  targetAmount: number;
  currentAmount: number;
  deadline: string;
  savingsAllocationPercent?: number;
  priority?: 'High' | 'Medium' | 'Low';
  /**
   * Virtual escrow reserved toward this goal (SAR-equivalent stored in goal currency as number).
   * Subtracted from Available Liquidity; not a separate bank account.
   */
  reservedAmount?: number;
  /** When true, treat as a sinking-fund milestone (vehicle, real estate, etc.). */
  isSinkingFund?: boolean;
}

export type RewardsType = 'points' | 'miles' | 'cash';
export type RewardsTxType = 'earn' | 'redeem' | 'expire' | 'adjust' | 'transfer_in' | 'transfer_out';
export type RewardsTxLinkKind =
  | 'statement_credit'
  | 'broker_deposit'
  | 'cash_deposit'
  | 'spend_earn'
  | 'other';

export interface RewardsAccount {
  id: string;
  providerName: string;
  rewardType: RewardsType;
  unitLabel: string;
  fiatCurrency: 'SAR' | 'USD';
  /** e.g. 100 points = 1.00 fiat unit */
  pointsPerFiatUnit: number;
  currentBalance: number;
  linkedAccountId?: string | null;
  linkedLiabilityId?: string | null;
  owner?: string;
  expiryPolicyDays?: number | null;
  templateKey?: string | null;
  archived?: boolean;
  createdAt?: string;
  updatedAt?: string;
}

export interface RewardsTransaction {
  id: string;
  accountId: string;
  transactionType: RewardsTxType;
  amount: number;
  fiatEquivalent: number;
  rateSnapshot?: number | null;
  effectiveDate: string;
  expiresOn?: string | null;
  note?: string;
  reason?: string;
  idempotencyKey: string;
  redemptionGroupId?: string | null;
  status: 'posted' | 'incomplete' | 'reversed';
  reversesTxId?: string | null;
  createdAt?: string;
}

export interface RewardsTxLink {
  id: string;
  rewardTxId: string;
  financialTxId?: string | null;
  investmentTxId?: string | null;
  linkKind: RewardsTxLinkKind;
  createdAt?: string;
}

export interface RewardsLot {
  id: string;
  accountId: string;
  earnTxId: string;
  quantityRemaining: number;
  expiresOn?: string | null;
  createdAt?: string;
}

/** Household member for multi-tier allocations (KSA family budgets). */
export type HouseholdMemberRole = 'self' | 'spouse' | 'dependent';
export interface HouseholdMember {
  id: string;
  name: string;
  role: HouseholdMemberRole;
  owner?: string;
  notes?: string;
}

export type MemberAllocationKind = 'allowance' | 'education_public' | 'education_private' | 'other';
export interface MemberAllocation {
  id: string;
  memberId: string;
  kind: MemberAllocationKind;
  categoryId: string;
  label: string;
  monthlyAmount: number;
  /** Months 1–12 when this allocation applies; empty = every month. */
  scheduleMonths?: number[];
  enabled?: boolean;
}

/** Durable closed-period lock (server SOT; replaces localStorage-only month lock). */
export interface PeriodLock {
  id: string;
  yearMonth: string;
  lockedAt: string;
  reason?: string;
}

/** Non-insurance document vault entry. */
export interface VaultDocument {
  id: string;
  title: string;
  kind: 'deed' | 'contract' | 'statement' | 'other';
  linkedEntityType?: 'asset' | 'liability' | 'account' | 'goal' | null;
  linkedEntityId?: string | null;
  notes?: string;
  createdAt?: string;
}

/** Subscription lifecycle (beyond raw recurring txs). */
export interface SubscriptionRecord {
  id: string;
  name: string;
  amount: number;
  currency?: 'SAR' | 'USD';
  cadence: 'monthly' | 'yearly' | 'weekly';
  nextRenewalDate?: string;
  status: 'active' | 'paused' | 'cancelled';
  priceHistory?: { at: string; amount: number }[];
  accountId?: string;
  categoryId?: string;
  notes?: string;
}

/** GOSI / pension / provident contribution schedule (KSA). */
export interface PensionAccount {
  id: string;
  name: string;
  kind: 'gosi' | 'provident' | 'pension' | 'other';
  balance: number;
  currency?: 'SAR' | 'USD';
  employeeContributionMonthly?: number;
  employerContributionMonthly?: number;
  owner?: string;
}

export interface EstateBeneficiary {
  id: string;
  name: string;
  relationship?: string;
  sharePercent?: number;
  notes?: string;
}

export interface Account {
  /** Transient RPC-verified source opening; never persisted as account data. */
  reviewedCompleteBankSource?: import('./services/completeBankEconomicSource').CompleteBankEconomicSource;
  /** Transient owner-only exact card exposure and neutral source observation. */
  reviewedCompleteCardSource?: import('./services/completeCardEconomicSource').CompleteCardEconomicSource;
  id:string;
  user_id?: string;
  name: string;
  type: 'Checking' | 'Savings' | 'Investment' | 'Credit';
  balance: number;
  /** Denomination of `balance` and transfer amounts for Checking/Savings (defaults via investment plan / SAR). */
  currency?: 'USD' | 'SAR';
  owner?: string;
  /** For Investment accounts: linked cash account IDs that can fund this platform */
  linkedAccountIds?: string[];
  /**
   * Last 4 digits of debit/credit card or account mask (for SMS auto-routing).
   * Persisted in `platform_details.cardLast4` when no dedicated DB column exists.
   */
  lastFourDigits?: string;
  platformDetails?: {
    features: string[];
    assetTypes: string[];
    fees: string;
    /** Mirror of `lastFourDigits` for JSON persistence on accounts.platform_details. */
    cardLast4?: string;
  };
  /** Cash allocation role (persisted when DB column exists). */
  accountRole?: AccountRole;
  bucketType?: AccountBucketType;
}

export type AssetType =
  | 'Cash'
  | 'Property' // Residential/Commercial
  | 'Land'
  | 'Vehicle'
  | 'Jewelry'
  | 'Artworks and collectibles'
  | 'Islamic finance instruments' // Murabaha, etc.
  | 'Accounts receivable'
  | 'Household Goods'
  | 'Electronics'
  | 'Other';

export interface Asset {
  id: string;
  user_id?: string;
  name: string;
  type: AssetType;
  value: number;
  purchasePrice?: number;
  isRental?: boolean;
  monthlyRent?: number;
  goalId?: string;
  owner?: string;
  /** Free-form details (location, deed ref, insurance, condition, etc.). */
  notes?: string;
}

export type SukukPositionStatus = 'active' | 'completed';

/** Direct Sukuk contract (investments domain — not physical assets). */
export interface SukukPosition {
  id: string;
  user_id?: string;
  name: string;
  investmentAccountId: string;
  currency: TradeCurrency;
  faceValue: number;
  outstandingPrincipal: number;
  purchasePrice?: number | null;
  issueDate: string;
  maturityDate: string;
  status: SukukPositionStatus;
  goalId?: string | null;
  notes?: string | null;
  metadata?: Record<string, unknown>;
  createdAt?: string;
  updatedAt?: string;
}

export interface Liability {
  id: string;
  user_id?: string;
  name: string;
  type: 'Mortgage' | 'Loan' | 'Credit Card' | 'Personal Loan' | 'Receivable';
  amount: number;
  status: 'Active' | 'Paid';
  apr?: number;
  minPayment?: number;
  maturityDate?: string;
  payoffPriority?: number;
  /** When type is Credit Card: links to the `Account` of type Credit used for card transactions (NW uses liability amount as source of truth). */
  accountId?: string;
  goalId?: string;
  owner?: string;
}

export interface Transaction {
  id: string;
  user_id?: string;
  date: string;
  description: string;
  amount: number;
  category: string; // Specific expense category e.g. "Groceries"
  accountId: string; // Link to the account
  budgetCategory?: string; // Broader budget group e.g. "Food and Groceries"
  subcategory?: string;
  type: 'income' | 'expense';
  transactionNature?: 'Fixed' | 'Variable';
  expenseType?: 'Core' | 'Discretionary';
  status?: ApprovalStatus;
  categoryId?: string;
  note?: string;
  rejectionReason?: string;
  /** Set when transaction was auto-created from a recurring rule. */
  recurringId?: string;
  /** Optional link to the financial statement (e.g. bank/trading) this transaction was imported from. */
  statementId?: string;
  /** Logical transfer id linking transfer principal legs and optional transfer fee rows. */
  transferGroupId?: string;
  /** Role inside a grouped transfer (`principal_out`, `principal_in`, or `fee`). */
  transferRole?: 'principal_out' | 'principal_in' | 'fee';
  /** Authoritative historical transfer audit; group is reversed atomically. */
  historicalTransferRestorationId?: string;
  /** Parsed from note (see transactionSplitNote); not a separate DB column. */
  splitLines?: { category: string; amount: number }[];
}

export type HoldingAssetClass =
  | 'Stock' // Tadawul, International
  | 'Sukuk' // Islamic Bond
  | 'Mutual Fund'
  | 'ETF'
  | 'REIT'
  | 'Cryptocurrency'
  | 'Commodity' // Oil, Metals
  | 'CD' // Certificate of Deposit
  | 'Private Equity'
  | 'Venture Capital'
  | 'Savings Bond'
  | 'NFT'
  | 'Other';

/** Allowed `holdings.asset_class` values (Supabase check + app). Keep in sync with migrations. */
export const HOLDING_ASSET_CLASS_OPTIONS: readonly HoldingAssetClass[] = [
  'Stock',
  'Sukuk',
  'Mutual Fund',
  'ETF',
  'REIT',
  'Cryptocurrency',
  'Commodity',
  'CD',
  'Private Equity',
  'Venture Capital',
  'Savings Bond',
  'NFT',
  'Other',
];

export interface Holding {
  id: string; 
  user_id?: string;
  portfolio_id?: string;
  symbol: string;
  name?: string;
  quantity: number;
  avgCost: number;
  currentValue: number;
  /** Latest trusted provider unit price in the symbol's quote currency. */
  currentPrice?: number;
  /** ISO timestamp when currentPrice/currentValue were last persisted from a trusted quote. */
  priceUpdatedAt?: string;
  /**
   * Unrealized P/L in portfolio book currency from the last trusted mark
   * (`currentValue − quantity × avgCost`). Kept in sync with share price persistence.
   */
  unrealizedPnL?: number;
  goalId?: string;
  assetClass?: HoldingAssetClass;
  percentage?: number;
  zakahClass: 'Zakatable' | 'Non-Zakatable';
  realizedPnL: number;
  dividendDistribution?: 'Reinvest' | 'Payout';
  dividendYield?: number;
  /** Expected annual dividend (SAR) — persisted on holding. */
  expectedAnnualDividendSar?: number;
  dividendPayoutCadence?: 'none' | 'monthly' | 'quarterly' | 'annual' | 'reinvest';
  /** Calendar months 1–12 when cash dividends usually arrive. */
  typicalPayoutMonths?: number[];
  /** DB/schema: 'ticker' | 'manual_fund' etc. Used when persisting to backend. */
  holdingType?: string;
  /** ISO date (YYYY-MM-DD). Zakat lunar hawl (~354d) from this lot’s start; if unset, app infers earliest buy. */
  acquisitionDate?: string;
}

export interface InvestmentPortfolio {
  id: string;
  user_id?: string;
  name: string;
  accountId: string;
  /** Direct hydrated record only, not a fallback currency/account inference. */
  sourceRecordedCurrency?: TradeCurrency | null;
  sourceRecordedAccountId?: string | null;
  /** Base currency for this portfolio (all holding values are in this currency). If unset, inferred from holdings (Tadawul *.SR/*.SA ⇒ SAR). */
  currency?: TradeCurrency;
  holdings: Holding[];
  goalId?: string;
  owner?: string;
}

export type TradeCurrency = 'USD' | 'SAR';

export interface ReviewedMarketSettlement {authority:'immutable_reviewed_market_settlement';financial_posting:false;transactionId:string;accountId:string;portfolioId:string;symbol:string;date:string;type:'buy'|'sell';nativeCurrency:'USD';settlementCurrency:'SAR';nativeNet:string;gross:string;fee:string;tax:string;cashSigned:string;fxRate:string;fxResidual:string;fxReference:string;fxResidualReason:string|null;sourceHash:string;documentSha:string;ordinal:string;page:string;executionDate:string;settlementDate:string;}
export interface InvestmentTransaction {
  /** Exact separately reviewed SAR settlement for a generated USD execution; null is held. */
  reviewedMarketSettlement?: ReviewedMarketSettlement|null;
  id: string;
  user_id?: string;
  accountId: string;
  /** Explicit hydrated source account; null when account was inferred. */
  sourceRecordedAccountId?: string | null;
  /** When present (e.g. DB column), ties the row to a portfolio for scoping. */
  portfolioId?: string;
  date: string;
  type: 'buy' | 'sell' | 'dividend' | 'dividend_reversal' | 'deposit' | 'withdrawal' | 'fee' | 'vat';
  /** Independently reviewed source settled SAR magnitude for an immutable dividend debit. */
  reviewedDividendReversalSettledSar?: string | number | null;
  symbol: string;
  quantity: number;
  price: number;
  total: number;
  /** Optional commissions/fees in the same currency as the trade (included in `total` for ledger cash). */
  fees?: number;
  /** Currency the trade was recorded in (display & reporting). */
  currency?: TradeCurrency;
  /** For deposits/withdrawals: the linked cash account ID (source for deposits, destination for withdrawals) */
  linkedCashAccountId?: string;
  /** Idempotent replay guard for system-generated rows (DRIP, corporate actions). */
  idempotencyKey?: string;
  /** Audited cash-neutral historical dividend restoration pair; ordinary edits are prohibited. */
  historicalDividendRestorationId?: string;
  historicalTransferRestorationId?: string;
  /** Independently verified execution order, scoped to portfolio, symbol and date. */
  verifiedExecutionRank?: number;
  /**
   * Optional ledger annotation. Broker-cash reconcile rows use
   * `reconciliation:reconcile_balance:` so capital Invested/Withdrawn/ROI exclude them.
   */
  note?: string;
}

export type CorporateActionDbType =
  | 'stock_split'
  | 'reverse_stock_split'
  | 'cash_in_lieu'
  | 'spinoff'
  | 'merger'
  | 'dividend_cash'
  | 'dividend_drip'
  | 'stock_dividend';

export interface CorporateActionEvent {
  id: string;
  user_id?: string;
  portfolioId: string;
  actionType: CorporateActionDbType;
  symbol: string;
  linkedSymbol?: string | null;
  executionDate: string;
  ratioNumerator?: number | null;
  ratioDenominator?: number | null;
  cashPerShare?: number | null;
  cashInLieuPrice?: number | null;
  costBasisAllocationPct?: number | null;
  idempotencyKey: string;
  status?: 'applied' | 'reversed';
}

export interface InvestmentCostLot {
  id: string;
  user_id?: string;
  portfolioId: string;
  symbol: string;
  market: 'US' | 'Tadawul' | 'Other';
  acquisitionDate: string;
  quantityRemaining: number;
  costPerShare: number;
  bookCurrency: 'SAR' | 'USD';
  sourceTransactionId?: string | null;
  sourceCorporateActionId?: string | null;
  verifiedAcquisitionRank?: number;
}

export type SukukPayoutCadence = 'monthly' | 'quarterly' | 'maturity_only' | 'custom';
export type SukukPayoutKind = 'coupon' | 'principal';

export interface SukukPayoutSchedule {
  id: string;
  user_id?: string;
  sukukPositionId: string;
  investmentAccountId: string;
  currency: TradeCurrency;
  cadence: SukukPayoutCadence;
  dayOfMonth?: number | null;
  couponAmount?: number | null;
  principalAmount?: number | null;
  /** Periodic principal return during contract (amortizing). */
  principalInstallmentAmount?: number | null;
  startDate?: string | null;
  endDate?: string | null;
  enabled: boolean;
  metadata?: Record<string, unknown>;
  createdAt?: string;
  updatedAt?: string;
}

export interface SukukPayoutEvent {
  id: string;
  user_id?: string;
  scheduleId: string;
  sukukPositionId: string;
  investmentAccountId: string;
  kind: SukukPayoutKind;
  payoutDate: string; // YYYY-MM-DD
  amount: number;
  currency: TradeCurrency;
  posted: boolean;
  postedAt?: string | null;
  postedInvestmentTransactionId?: string | null;
  metadata?: Record<string, unknown>;
  createdAt?: string;
}

/** Budget tier: Core (essential), Supporting (important), Optional (discretionary). */
export type BudgetTier = 'Core' | 'Supporting' | 'Optional';

export interface Budget {
  id: string;
  user_id?: string;
  category: string;
  limit: number;
  month: number; // 1-12
  year: number;
  /** When 'yearly', limit is total per year. When 'weekly'/'daily', limit is per week/day. When missing or 'monthly', limit is per month. */
  period?: 'monthly' | 'yearly' | 'weekly' | 'daily';
  /** Type of budget: Core (essential), Supporting, or Optional. Used for prioritization and display. */
  tier?: BudgetTier;
  /** Optional: account ID to route surplus/deficit for this budget (e.g. savings account). */
  destinationAccountId?: string;
  /** Optional: life goal this envelope funds (goal-based projections use linked budgets first). */
  goalId?: string;
}


export interface GovernanceUser {
  id: string;
  name: string;
  role: UserRole;
}

export interface BudgetCategory {
  id: string;
  name: string;
  monthlyLimit: number;
  totalSpent: number;
}

export interface CategoryPermission {
  userId: string;
  categoryId: string;
}

export interface BudgetRequest {
  id: string;
  userId: string;
  requestType: 'NewCategory' | 'IncreaseLimit' | 'AdvanceFromNextMonth';
  categoryId?: string;
  categoryName?: string;
  amount: number;
  note?: string;
  status: 'Pending' | 'Finalized' | 'Rejected';
  created_at?: string;
}

export interface CommodityHolding {
  id: string;
  user_id?: string;
  name: 'Gold' | 'Silver' | 'Bitcoin' | 'Other';
  quantity: number;
  unit: 'gram' | 'ounce' | 'BTC' | 'unit';
  /** Gold purity in karat (required for gold valuation). */
  goldKarat?: 24 | 22 | 21 | 18;
  purchaseValue: number;
  currentValue: number;
  symbol: string; // e.g., XAU_GRAM_24K, BTC_USD
  zakahClass: 'Zakatable' | 'Non-Zakatable';
  owner?: string;
  goalId?: string;
  /** ISO date (YYYY-MM-DD). Lunar hawl start for this commodity lot. */
  acquisitionDate?: string;
  /** Server timestamp when the row was created (hawl fallback). */
  createdAt?: string;
}

export interface WatchlistItem {
    user_id?: string;
    symbol: string;
    name: string;
    targetBuyLow?: number;
    targetBuyHigh?: number;
    fairValue?: number;
    qualityScore?: number;
    valuationScore?: number;
    catalyst?: string;
    thesisStatus?: string;
    researchNotes?: string;
}

export type RiskProfile = 'Conservative' | 'Moderate' | 'Aggressive';

export interface SalaryInvestmentTargets {
    /** Optional monthly salary-to-invest target in SAR. */
    monthlyInvestTargetSar?: number;
    /** Optional per-platform monthly targets in SAR keyed by investment account id. */
    platformTargets?: Record<string, number>;
    /** Optional per-asset-class monthly targets in SAR keyed by asset class label. */
    assetClassTargets?: Record<string, number>;
    /** Optional income-category allowlist override (matches category / budgetCategory labels). */
    salaryIncomeCategories?: string[];
    /** Optional preferred salary source account for attribution confidence. */
    salarySourceAccountId?: string;
    /** Optional preferred funding source account for investment deposits. */
    defaultFundingAccountId?: string;
    /** Days into the financial month before invest-rate reminders escalate. */
    investLagAlertDays?: number;
    /** When true, treat bonus-tagged income as salary for invest-rate KPIs. */
    includeBonusInSalaryIncome?: boolean;
}

export interface Settings {
    user_id?: string;
    riskProfile: RiskProfile;
    budgetThreshold: number; // e.g., 90%
    driftThreshold: number; // e.g., 5%
    enableEmails: boolean;
    goldPrice: number;
    /**
     * Defines the "financial month" boundary across KPIs and Budgets.
     * 1 = calendar month. 2–31 shifts the preferred window start; short months cap to the last day (e.g. 31 → Feb 28/29).
     */
    monthStartDay?: number;
    /** Spouse / education category mapping for fixed-vs-variable donut (synced to settings). */
    spendingIntelMapping?: { spouseCats?: string[]; educationCats?: string[] };
    /** Optional: nisab amount override (e.g. in SAR). When set, Zakat uses this instead of goldPrice * 85. */
    nisabAmount?: number;
    /**
     * When true (default), unredeemed rewards points/miles count in a separate non-cash Rewards NW bucket
     * via sumRewardsFiatSar. Never income / EF / investable cash.
     */
    includeRewardsInNetWorth?: boolean;
    /** Months of essential expenses to treat as emergency-fund floor when computing Available Liquidity. */
    emergencyFundMonthsTarget?: number;
    /**
     * Durable dismissals for reconcile/integrity prompts (synced via settings.ui_acks).
     * Fingerprinted so a real new drift resurfaces.
     */
    uiAcks?: {
      holdingsQtyIntegrity?: Record<
        string,
        {
          portfolioId: string;
          symbol: string;
          kind: 'keep_stored' | 'keep_closed' | 'reconciled' | 'rebuilt';
          storedQtyFingerprint: number;
          /** When set, dismissal is bound to this ledger qty as well. */
          ledgerQtyFingerprint?: number;
          at: string;
        }
      >;
      cashBalanceDrift?: Record<
        string,
        {
          accountId: string;
          balanceFp: number;
          netFp: number;
          at: string;
        }
      >;
      /** System Health investment KPI cash-ledger drift dismissal. */
      investmentCashLedgerDrift?: {
        driftSarFp: number;
        at: string;
      };
      /** Investments Today / Daily P/L preferences (default off preserves open-MTM behavior). */
      dailyPnLPrefs?: {
        includeRealizedFromSells?: boolean;
        zeroOutsideSession?: boolean;
      };
    };
    /** Salary-to-investment target configuration (preferences only; historical results stay derived). */
    salaryInvestmentTargets?: SalaryInvestmentTargets;
}

export interface ZakatPayment {
    id: string;
    user_id?: string;
    date: string;
    amount: number;
    notes?: string;
}

export type PriceAlertCurrency = 'USD' | 'SAR';

export interface PriceAlert {
  id: string;
  user_id?: string;
  symbol: string;
  targetPrice: number;
  /** Currency for the target price (selected when adding the alert). */
  currency?: PriceAlertCurrency;
  status: 'active' | 'triggered';
  createdAt: string;
}

export interface Notification {
  id: string;
  user_id?: string;
  type: 'system' | 'alert' | 'update';
  message: string;
  read: boolean;
  createdAt: string;
  link?: string;
}

export interface PlannedTrade {
  id: string;
  user_id?: string;
  symbol: string;
  name: string;
  tradeType: 'buy' | 'sell';
  conditionType: 'price' | 'date';
  targetValue: number; // Price or Date timestamp
  quantity?: number;
  amount?: number; // in SAR
  priority: 'High' | 'Medium' | 'Low';
  status: 'Planned' | 'Executed';
  notes?: string;
  trancheIndex?: number;
  trancheGroupId?: string;
  filledQty?: number;
  targetQty?: number;
  /** Optional: buy sizing / execute flows use cash on this portfolio’s linked investment account. */
  portfolioId?: string | null;
  /** Optional: buy sizing / execute flows use cash on this investment platform when set (or derived from {@link portfolioId}). */
  accountId?: string | null;
}

/** Template for monthly recurring transactions (e.g. salary deposit, rent). */
export interface RecurringTransaction {
  id: string;
  user_id?: string;
  description: string;
  amount: number; // positive; type determines income vs expense
  type: 'income' | 'expense';
  accountId: string;
  budgetCategory?: string;
  category: string;
  /** Day of month (1–28) when the transaction should be created. */
  dayOfMonth: number;
  enabled: boolean;
  /** When true, do not auto-record on the day; user must apply manually from Transactions. When false (default), system records on dayOfMonth automatically. */
  addManually?: boolean;
}

export interface FinancialData {
  /** Budget-only allocations; never change cash ledger dates. */
  budgetPeriodAttributions?: import('./services/budgetPeriodAttribution').BudgetPeriodAttribution[]|null;
  /** Read-only source plan existence guard; never a pension balance or asset. */
  retirementProviderScopeHeld?:boolean;
  /** Owner-only independently verified mixed retirement expense attribution, not persisted transaction edits. */
  reviewedMarketSettlements?: ReviewedMarketSettlement[]|null;
  reviewedDividendReversals?: import('./services/reviewedDistributionReversal').ReviewedDividendReversal[] | null;
  retirementMixedBudgetFacts?: import('./services/retirementMixedBudget').MixedRetirementFact[]|null;
  /** Pending/authorized but unconsumed shared/FX refund scope; only own affected categories. */
  crossScopeRefundAuthorityHold?: {held:boolean;categories:string[];unavailable?:boolean}|null;
  /** Owner-reviewed original-purchase expense revisions, read-only; null means unavailable. */
  originalRefundAttributions?: import('./services/originalRefundAttribution').OriginalRefundAttribution[]|null;
  reviewedCompleteBankSources?: import('./services/completeBankEconomicSource').CompleteBankEconomicSource[];
  reviewedCompleteCardSources?: import('./services/completeCardEconomicSource').CompleteCardEconomicSource[];
  /** Memory-only independently reviewed route read model. Never persists raw ledger changes. */
  recoveredBankBrokerRoutes?: import('./services/recoveredBankBrokerRoutes').RecoveredBankBrokerRoute[];
  accounts: Account[];
  assets: Asset[];
  liabilities: Liability[];
  goals: Goal[];
  transactions: Transaction[];
  recurringTransactions: RecurringTransaction[];
  investments: InvestmentPortfolio[];
  investmentTransactions: InvestmentTransaction[];
  corporateActionEvents?: CorporateActionEvent[];
  investmentCostLots?: InvestmentCostLot[];
  sukukPositions?: SukukPosition[];
  sukukPayoutSchedules?: SukukPayoutSchedule[];
  sukukPayoutEvents?: SukukPayoutEvent[];
  rewardsAccounts?: RewardsAccount[];
  rewardsTransactions?: RewardsTransaction[];
  rewardsTxLinks?: RewardsTxLink[];
  rewardsLots?: RewardsLot[];
  householdMembers?: HouseholdMember[];
  memberAllocations?: MemberAllocation[];
  periodLocks?: PeriodLock[];
  vaultDocuments?: VaultDocument[];
  subscriptions?: SubscriptionRecord[];
  pensionAccounts?: PensionAccount[];
  estateBeneficiaries?: EstateBeneficiary[];
  budgets: Budget[];
  commodityHoldings: CommodityHolding[];
  watchlist: WatchlistItem[];
  settings: Settings;
  zakatPayments: ZakatPayment[];
  priceAlerts: PriceAlert[];
  plannedTrades: PlannedTrade[];
  investmentPlan: InvestmentPlanSettings;
  /** Wealth Ultra default parameters from app settings/config only (not from DB). */
  wealthUltraConfig?: WealthUltraSystemConfig | null;
  portfolioUniverse: UniverseTicker[];
  statusChangeLog: StatusChangeLog[];
  executionLogs: InvestmentPlanExecutionLog[];
  notifications: Notification[];
  /** Admin-only: All users' transactions for approval notifications */
  allTransactions?: Transaction[];
  /** Admin-only: All users' budgets for tracking */
  allBudgets?: Budget[];
  /** Budget requests (e.g. new category / increase limit) for governance */
  budgetRequests?: BudgetRequest[];
  /** Personal wealth only (owner empty): use for "my" net worth and KPIs. Populated by DataContext. */
  personalAccounts?: Account[];
  personalAssets?: Asset[];
  personalLiabilities?: Liability[];
  personalInvestments?: InvestmentPortfolio[];
  personalCommodityHoldings?: CommodityHolding[];
  personalSukukPositions?: SukukPosition[];
  personalRewardsAccounts?: RewardsAccount[];
  /** Transactions that hit personal accounts only (for "my" income/expense). */
  personalTransactions?: Transaction[];
  /** Durable reconciliation ledger (from Supabase; optional until migration applied). */
  reconciliationAdjustments?: ReconciliationAdjustmentRecord[];
  reconciliationAuditEvents?: ReconciliationAuditEventRecord[];
  reconciliationRuns?: ReconciliationRunRecord[];
}

/** Lightweight shapes for hydrate — full helpers live in services/reconciliation. */
export interface ReconciliationAdjustmentRecord {
  id: string;
  mechanism: string;
  entityType: string;
  entityId: string;
  portfolioId?: string | null;
  accountId?: string | null;
  symbol?: string | null;
  effectiveDate: string;
  currency: string;
  beforeValue: number;
  actualValue: number;
  delta: number;
  reason: string;
  idempotencyKey: string;
  status: string;
  reversedByAdjustmentId?: string | null;
  reversesAdjustmentId?: string | null;
  generatedInvestmentTransactionId?: string | null;
  createdAt?: string;
}

export interface ReconciliationAuditEventRecord {
  id: string;
  at: string;
  kind: string;
  mechanism: string;
  entityType: string;
  entityId: string;
  effectiveDate?: string | null;
  beforeValue?: number | null;
  afterValue?: number | null;
  delta?: number | null;
  currency?: string | null;
  reason?: string | null;
  adjustmentId?: string | null;
  runId?: string | null;
  summary: string;
}

export interface ReconciliationRunRecord {
  id: string;
  adjustmentId?: string | null;
  status: string;
  effectiveFrom?: string | null;
  entityType?: string | null;
  entityIds?: string[];
  errorMessage?: string | null;
  metadata?: Record<string, unknown>;
  createdAt?: string;
  completedAt?: string | null;
}

/**
 * Financial data as provided by DataContext: personal* arrays are always populated.
 * Use this type when you know the source is DataContext (e.g. context.data) so "my" metrics use personal* directly.
 */
export type DataContextFinancialData = FinancialData & {
  personalAccounts: Account[];
  personalAssets: Asset[];
  personalLiabilities: Liability[];
  personalInvestments: InvestmentPortfolio[];
  personalCommodityHoldings: CommodityHolding[];
  personalSukukPositions: SukukPosition[];
  personalRewardsAccounts: RewardsAccount[];
  personalTransactions: Transaction[];
};

export interface KPISummary {
  netWorth: number;
  liquidNetWorth: number;
  assetMix: { name: string; value: number }[];
  liabilitiesCoverage: number;
  monthlyIncome: number;
  monthlyExpenses: number;
  monthlyPnL: number;
  budgetVariance: number;
  roi: number;
  roiDecimal?: number | null;
  roiQuality?: 'recorded' | 'estimated' | 'incomplete';
}

export interface FeedItem {
    type: 'BUDGET' | 'GOAL' | 'INVESTMENT' | 'SAVINGS';
    title: string;
    description: string;
    emoji: string;
}

export interface ReportCardItem {
    metric: string;
    value: string;
    rating: 'Excellent' | 'Good' | 'Needs Improvement';
    analysis: string;
    suggestion: string;
}

export interface PersonaAnalysis {
    persona: {
        title: string;
        description: string;
    };
    reportCard: ReportCardItem[];
}

// --- Investment Plan Types ---

export interface CorePortfolioDefinition {
  ticker: string;
  weight: number; // e.g., 0.5 for 50%
}

export interface UpsideSleeveDefinition {
  ticker: string;
  weight: number; // e.g., 0.25 for 25%
}

export interface BrokerConstraints {
    allowFractionalShares: boolean;
    minimumOrderSize: number;
    roundingRule: 'round' | 'floor' | 'ceil';
    leftoverCashRule: 'reinvest_core' | 'hold';
}

/** General sleeve definition from the system (not code-specific). */
export interface SleeveDefinition {
  id: string;
  label: string;
  targetPct: number;
  tickers: string[];
}

export interface InvestmentPlanSettings {
  user_id?: string;
  monthlyBudget: number;
  budgetCurrency: 'SAR';
  executionCurrency: 'USD';
  fxRateSource: string; // e.g., 'GoogleFinance:CURRENCY:SARUSD'
  coreAllocation: number; // e.g., 0.7 for 70%
  upsideAllocation: number; // e.g., 0.3 for 30%
  minimumUpsidePercentage: number; // e.g., 25 for 25%
  stale_days: number;
  min_coverage_threshold: number;
  redirect_policy: 'priority' | 'pro-rata';
  target_provider: string;
  corePortfolio: CorePortfolioDefinition[];
  upsideSleeve: UpsideSleeveDefinition[];
  /** General sleeve definitions from system. If set, used instead of core/upside/spec split. */
  sleeves?: SleeveDefinition[] | null;
  brokerConstraints: BrokerConstraints;
  /** Set when user saves monthly plan (DB + notifications for FX freshness). */
  fxRateUpdatedAt?: string | null;
  /**
   * Per investment portfolio (`investment_portfolios.id`): budget, sleeves, etc.
   * Stored as `plans_by_portfolio_id` JSON on `investment_plan`. Nested values must omit `plansByPortfolioId`.
   */
  plansByPortfolioId?: Record<string, Omit<InvestmentPlanSettings, 'plansByPortfolioId'>>;
}

/** Wealth Ultra default parameters (from app settings/config, not DB). General share/sleeve config. */
export interface WealthUltraSystemConfig {
  fxRate: number;
  cashReservePct: number;
  maxPerTickerPct: number;
  riskWeightLow: number;
  riskWeightMed: number;
  riskWeightHigh: number;
  riskWeightSpec: number;
  defaultTarget1Pct: number;
  defaultTarget2Pct: number;
  defaultTrailingPct: number;
  /** Monthly deploy default (USD) from Settings / engine seed when present. */
  monthlyDeposit?: number;
}

export interface ProposedTrade {
    ticker: string;
    /** Amount in plan currency (used for totals/logs). */
    amount: number;
    /** Trade currency of the underlying share/portfolio for this ticker. */
    tradeCurrency?: TradeCurrency;
    /** Optional converted amount in the trade currency (if different from plan currency). */
    amountInTradeCurrency?: number;
    reason: 'Core' | 'Upside' | 'Speculative' | 'Redirected' | 'Rebalance' | 'Unused Upside Funds' | 'Leftover';
}

export interface InvestmentPlanExecutionResult {
    date: string;
    totalInvestment: number;
    coreInvestment: number;
    upsideInvestment: number;
    speculativeInvestment: number;
    redirectedInvestment: number;
    unusedUpsideFunds: number;
    trades: ProposedTrade[];
    status: 'success' | 'failure';
    log_details: string;
}

export interface InvestmentPlanExecutionLog extends InvestmentPlanExecutionResult {
    id: string;
    user_id: string;
    created_at: string;
    status: 'success' | 'failure';
    log_details: string; // Can be a stringified JSON of the result or an error message
}

export type TickerStatus = 'Core' | 'High-Upside' | 'Watchlist' | 'Quarantine' | 'Speculative' | 'Excluded';

export interface UniverseTicker {
  id: string;
  user_id?: string;
  /** When set, this universe row applies only to this investment portfolio (`investment_portfolios.id`). */
  portfolioId?: string | null;
  ticker: string;
  name: string;
  status: TickerStatus;
  monthly_weight?: number; // Used for Core, High-Upside, Speculative
  max_position_weight?: number; // Risk cap
  min_upside_threshold_override?: number;
  min_coverage_override?: number;
}

export interface StatusChangeLog {
    id: string;
    user_id?: string;
    ticker: string;
    timestamp: string;
    from_status: TickerStatus;
    to_status: TickerStatus;
}

// --- Wealth Ultra Portfolio Engine ---

export type WealthUltraSleeve = 'Core' | 'Upside' | 'Spec';
export type WealthUltraRiskTier = 'Low' | 'Med' | 'High' | 'Spec';
export type WealthUltraStrategyMode = 'Hold' | 'Adjust' | 'DipBuy' | 'Trim' | 'Exit';

export interface WealthUltraConfig {
  fxRate: number;
  targetCorePct: number;
  targetUpsidePct: number;
  targetSpecPct: number;
  defaultTarget1Pct: number;
  defaultTarget2Pct: number;
  defaultTrailingPct: number;
  monthlyDeposit: number;
  cashAvailable: number;
  cashReservePct: number;
  maxPerTickerPct: number;
  riskWeightLow: number;
  riskWeightMed: number;
  riskWeightHigh: number;
  riskWeightSpec: number;
  /** Ticker lists from system (e.g. investment_plan); general config, not hardcoded. */
  coreTickers?: string[];
  upsideTickers?: string[];
  specTickers?: string[];
  /** From Settings: rebalancing alert when sleeve drifts from target by more than this %. Default 5. */
  driftAlertPct?: number;
}

export interface WealthUltraPosition {
  ticker: string;
  sleeveType: WealthUltraSleeve;
  riskTier: WealthUltraRiskTier;
  strategyMode: WealthUltraStrategyMode;
  /** Composite 0–100 risk score based on volatility, drawdown, and concentration; higher = riskier. */
  riskScore?: number;
  currentShares: number;
  avgCost: number;
  currentPrice: number;
  marketValue: number;
  plDollar: number;
  plPct: number;
  buy1Qty?: number;
  buy1Price?: number;
  buy2Qty?: number;
  buy2Price?: number;
  buy3Qty?: number;
  buy3Price?: number;
  plannedAddedShares?: number;
  plannedAddedCost?: number;
  newTotalShares?: number;
  newAvgCost?: number;
  target1PctOverride?: number;
  applyTarget1: boolean;
  target1Price?: number;
  target2PctOverride?: number;
  applyTarget2: boolean;
  target2Price?: number;
  trailingPctOverride?: number;
  applyTrailing: boolean;
  trailingStopPrice?: number;
}

export interface WealthUltraSleeveAllocation {
  sleeve: WealthUltraSleeve;
  marketValue: number;
  allocationPct: number;
  targetPct: number;
  driftPct: number;
}

export interface WealthUltraOrder {
  type: 'BUY' | 'SELL';
  ticker: string;
  qty?: number;
  limitPrice?: number;
  orderType: 'LIMIT';
  tif: 'GTC';
  target1Price?: number;
  target2Price?: number;
  trailingStopPrice?: number;
  /** Optional engine priority score (higher = more impact per unit of capital). */
  priorityScore?: number;
  /** Short human-readable explanation for why this order exists. */
  rationale?: string;
}

export type WealthUltraAlertType =
  | 'sleeve_drift'            // over or under target
  | 'sleeve_overweight'
  | 'spec_breach'
  | 'max_per_ticker_breach'
  | 'over_budget'
  | 'position_trim_suggest'   // > +40%
  | 'position_risk_review'    // < -30%
  | 'dip_buy_opportunity'     // Core/Upside down 15%+ (DipBuy mode)
  | 'deployment_opportunity'  // monthly Core deploy has suggested ticker
  | 'cash_reserve_low'        // deployable below reserve
  | 'concentration_risk'      // top tickers too high % of portfolio
  | 'spec_loss_review'        // Spec position large loss
  | 'trailing_stop_near'      // price near trailing stop
  | 'underperformer_review'   // worst capital efficiency — review holdings
  | 'cash_deploy_prompt'      // deployable cash + Core under target
  | 'portfolio_stress'        // many positions in meaningful loss
  | 'portfolio_on_track';     // positive: allocation on target, no critical issues

export type WealthUltraAlertSeverity = 'critical' | 'warning' | 'info';

export interface WealthUltraAlert {
  type: WealthUltraAlertType;
  message: string;
  /** Short actionable suggestion for the user. */
  actionHint?: string;
  /** Optional short title for UI (e.g. "Rebalance", "Opportunity"). */
  title?: string;
  /** critical = act soon; warning = review; info = opportunity or FYI. */
  severity?: WealthUltraAlertSeverity;
  ticker?: string;
  /** For grouped alerts (e.g. multiple trim candidates). */
  tickers?: string[];
  sleeve?: WealthUltraSleeve;
  value?: number;
  /** Optional in-app navigation (Wealth Ultra alert cards). */
  links?: Array<{ label: string; page: Page; action?: string }>;
}

// --- Recovery Plan (Averaging / Correction Engine) ---

export type RecoveryPlanState =
  | 'NORMAL'      // no action
  | 'WATCH'       // down but not triggered
  | 'QUALIFIED'   // loss crossed trigger; recovery allowed
  | 'PLANNED'     // ladder created + exits generated
  | 'PARTIAL_FILL'// some ladder filled → recompute avg + exits
  | 'READY_TO_EXIT'// price reached target → suggest sell
  | 'CLOSED'      // position reduced/closed
  | 'FROZEN';     // blocked (spec breach / cash shortage / rule breach)

/** Per-position recovery config (stored or derived). */
export interface RecoveryPositionConfig {
  symbol: string;
  recoveryEnabled: boolean;
  lossTriggerPct: number;       // e.g. 20 → qualifies when loss >= 20%
  cashCap: number;              // max money allowed for correction on this ticker
  maxAddShares?: number;
  maxAddCost?: number;
  sleeveType: WealthUltraSleeve;
  riskTier: WealthUltraRiskTier;
}

/** One level in the buy ladder. */
export interface RecoveryLadderLevel {
  level: 1 | 2 | 3;
  qty: number;
  price: number;
  cost: number;
  weightPct?: number;
}

/** Exit targets (optional toggles). */
export interface RecoveryExitPlan {
  applyTarget1: boolean;
  target1Pct: number;
  target1Price?: number;
  applyTarget2: boolean;
  target2Pct: number;
  target2Price?: number;
  applyTrailing: boolean;
  trailPct: number;
  trailStopPrice?: number;
}

/** Global config for recovery plan. */
export interface RecoveryGlobalConfig {
  deployableCash: number;
  reservePct: number;
  maxPerTickerPct: number;
  maxPerTickerCost?: number;
  recoveryBudgetPct: number;    // e.g. 0.2 = 20% of deployable for recovery
  specFreezeRules: boolean;    // when true, SPEC recovery blocked unless override
  minDeployableThreshold: number;
  /** Ladder step multipliers below current price (e.g. [0.07, 0.12, 0.18] = 7%, 12%, 18%). */
  ladderStepsByRisk: Record<WealthUltraRiskTier, [number, number, number]>;
  /** Level weights for allocating budget (e.g. [0.4, 0.35, 0.25]). */
  ladderWeights: [number, number, number];
}

/** Full recovery plan for one position. */
export interface RecoveryPlanResult {
  symbol: string;
  state: RecoveryPlanState;
  qualified: boolean;
  reason?: string;
  costBasis: number;
  marketValue: number;
  plUsd: number;
  plPct: number;
  currentPrice: number;
  shares: number;
  avgCost: number;
  ladder: RecoveryLadderLevel[];
  totalPlannedCost: number;
  newShares: number;
  newAvgCost: number;
  exitPlan: RecoveryExitPlan;
  budgetImpact: number;
  capCheckOk: boolean;
}

/** Draft order for broker/execution. */
export interface RecoveryOrderDraft {
  type: 'BUY' | 'SELL';
  symbol: string;
  qty: number;
  limitPrice: number;
  orderType: 'LIMIT';
  target1Price?: number;
  target2Price?: number;
  trailingStopPrice?: number;
  label?: string;
  /** Links draft to execution tracker (recycling vs buy ladder). */
  trancheKind?: 'recycle_sell' | 'recycle_rebuy' | 'ladder_buy';
  trancheIndex?: 1 | 2 | 3;
}
