import React, { createContext, useState, useEffect, ReactNode, useContext, useRef, useCallback, useMemo } from 'react';
import { supabase } from '../services/supabaseClient';
import { AuthContext } from './AuthContext';
import { safeCsvTextCell } from '../services/safeCsvTextCell';
import type { Transaction, InvestmentTransaction } from '../types';
import {
  isStatementUuid,
  STATEMENT_DETAIL_SELECT,
  STATEMENT_LIST_SELECT,
} from '../services/statementPersistence';


const STATEMENT_FILE_BUCKET = 'financial-statements';

export interface FinancialStatement {
  id: string;
  fileName: string;
  fileType: 'pdf' | 'csv' | 'xlsx' | 'ofx' | 'qfx';
  fileSize: number;
  uploadedAt: Date;
  processedAt?: Date;
  status: 'uploading' | 'processing' | 'completed' | 'failed' | 'reviewing';
  bankName?: string;
  accountNumber?: string;
  /** Linked app account when upload was tied to a cash account (book currency for extracted amounts). */
  accountId?: string | null;
  accountType?: 'checking' | 'savings' | 'credit' | 'investment';
  statementPeriod: {
    startDate: Date;
    endDate: Date;
  };
  openingBalance: number;
  closingBalance: number;
  transactions: ExtractedTransaction[];
  summary: StatementSummary;
  confidence: number;
  errors?: string[];
  /** Supabase Storage (optional). */
  storageBucket?: string;
  storagePath?: string;
}

export interface ExtractedTransaction {
  id: string;
  date: Date;
  description: string;
  amount: number;
  type: 'debit' | 'credit';
  balance?: number;
  category?: string;
  subcategory?: string;
  tags: string[];
  confidence: number;
  rawText: string;
  matchedTransaction?: string;
  reconciliationStatus: 'unmatched' | 'matched' | 'duplicate' | 'discrepancy';
}

export interface StatementSummary {
  totalCredits: number;
  totalDebits: number;
  netChange: number;
  transactionCount: number;
  categories: Record<string, number>;
  averageTransaction: number;
  largestTransaction: number;
  smallestTransaction: number;
  dailySpending: Record<string, number>;
}

export interface StatementProcessingContextType {
  statements: FinancialStatement[];
  currentStatement: FinancialStatement | null;
  isProcessing: boolean;
  uploadStatement: (file: File, bankInfo?: BankInfo) => Promise<FinancialStatement>;
  /** After real parse on Statement Upload: persist metadata + extracted rows (Supabase + state). */
  commitParsedStatementFromUpload: (params: {
    file: File;
    bankInfo?: BankInfo;
    accountId: string | null;
    bankTransactions?: Transaction[];
    investmentTransactions?: InvestmentTransaction[];
  }) => Promise<FinancialStatement>;
  processStatement: (statementId: string) => Promise<void>;
  reviewStatement: (statementId: string) => void;
  approveStatement: (statementId: string) => Promise<void>;
  rejectStatement: (statementId: string, reason: string) => Promise<void>;
  deleteStatement: (statementId: string) => void;
  reconcileTransactions: (statementId: string) => Promise<ReconciliationResult>;
  exportTransactions: (statementId: string) => string;
  /** Signed URL for original file (requires Storage bucket + policies). */
  getStatementDownloadUrl: (statementId: string) => Promise<string | null>;
  getStatementById: (id: string) => FinancialStatement | undefined;
  getStatementsByAccount: (accountNumber: string) => FinancialStatement[];
  getProcessingStats: () => ProcessingStats;
}

export interface BankInfo {
  bankName: string;
  accountNumber: string;
  accountType: 'checking' | 'savings' | 'credit' | 'investment';
}

export interface ReconciliationResult {
  totalTransactions: number;
  matchedTransactions: number;
  unmatchedTransactions: number;
  duplicateTransactions: number;
  discrepancies: TransactionDiscrepancy[];
  confidence: number;
}

export interface TransactionDiscrepancy {
  extractedTransaction: ExtractedTransaction;
  existingTransaction?: any;
  type: 'amount_mismatch' | 'date_mismatch' | 'description_mismatch' | 'missing_transaction';
  severity: 'low' | 'medium' | 'high';
  suggestion: string;
}

export interface ProcessingStats {
  totalStatements: number;
  processedStatements: number;
  failedStatements: number;
  totalTransactions: number;
  averageProcessingTime: number;
  supportedBanks: string[];
  successRate: number;
}

const StatementProcessingContext = createContext<StatementProcessingContextType | null>(null);

export const useStatementProcessing = () => {
  const context = React.useContext(StatementProcessingContext);
  if (!context) {
    throw new Error('useStatementProcessing must be used within a StatementProcessingProvider');
  }
  return context;
};

interface StatementProcessingProviderProps {
  children: ReactNode;
}

export const StatementProcessingProvider: React.FC<StatementProcessingProviderProps> = ({ children }) => {
  const [statements, setStatements] = useState<FinancialStatement[]>([]);
  const [currentStatement, setCurrentStatement] = useState<FinancialStatement | null>(null);
  const isProcessing=false;
  const auth = useContext(AuthContext);
  const principalRef=useRef<string|null>(null);principalRef.current=auth?.isAdmin?auth.user?.id??null:null;
  const detailLoadInFlightRef = useRef<Set<string>>(new Set());

  const mapExtractedRow = useCallback((row: any): ExtractedTransaction => ({
              id: row.id,
              date: new Date(row.transaction_date),
              description: row.description ?? '',
              amount: Number(row.amount),
              type: row.transaction_type as ExtractedTransaction['type'],
              balance: row.balance != null ? Number(row.balance) : undefined,
              category: row.category ?? undefined,
              subcategory: row.subcategory ?? undefined,
              tags: Array.isArray(row.tags) ? row.tags : [],
              confidence: row.confidence ?? 0,
              rawText: row.raw_text ?? '',
              matchedTransaction: row.matched_transaction_id ?? undefined,
              reconciliationStatus: (row.reconciliation_status || 'unmatched') as ExtractedTransaction['reconciliationStatus'],
  }), []);

  const mapDbStatementRow = useCallback(
    (s: any, transactions: ExtractedTransaction[]): FinancialStatement => ({
                id: s.id,
                fileName: s.file_name,
                fileType: s.file_type as FinancialStatement['fileType'],
                fileSize: s.file_size,
                uploadedAt: new Date(s.uploaded_at),
                processedAt: s.processed_at ? new Date(s.processed_at) : undefined,
                status: s.status as FinancialStatement['status'],
                bankName: s.bank_name,
                accountNumber: s.account_number,
                accountId: s.account_id ?? undefined,
                accountType: s.account_type as FinancialStatement['accountType'],
                statementPeriod: {
                  startDate: s.statement_period_start ? new Date(s.statement_period_start) : new Date(),
                  endDate: s.statement_period_end ? new Date(s.statement_period_end) : new Date(),
                },
                openingBalance: Number(s.opening_balance) || 0,
                closingBalance: Number(s.closing_balance) || 0,
                transactions,
                summary: (s.summary as StatementSummary) || {
                  totalCredits: 0,
                  totalDebits: 0,
                  netChange: 0,
                  transactionCount: 0,
                  categories: {},
                  averageTransaction: 0,
                  largestTransaction: 0,
                  smallestTransaction: 0,
                  dailySpending: {},
                },
                confidence: s.confidence ?? 0,
                errors: s.errors ? (Array.isArray(s.errors) ? s.errors : []) : [],
                storageBucket: s.storage_bucket ?? undefined,
                storagePath: s.storage_path ?? undefined,
    }),
    [],
  );

  const loadStatementDetail = useCallback(
    async (statementId: string): Promise<void> => {
      if (!supabase || !auth?.user || !auth.isAdmin || !isStatementUuid(statementId)) return;
      const principal=auth.user.id;
      if (detailLoadInFlightRef.current.has(statementId)) return;
      detailLoadInFlightRef.current.add(statementId);
      try {
        const { data, error } = await supabase
          .from('financial_statements')
          .select(STATEMENT_DETAIL_SELECT)
          .eq('id', statementId)
          .eq('user_id', auth.user!.id)
          .maybeSingle();
        if (error || !data || principalRef.current!==principal) return;
        const rawExtracted = (data as any).extracted_transactions;
        const extractedList: any[] = Array.isArray(rawExtracted)
          ? rawExtracted
          : rawExtracted
            ? [rawExtracted]
            : [];
        const transactions = extractedList
          .map(mapExtractedRow)
          .sort((a, b) => a.date.getTime() - b.date.getTime());
        const merged = mapDbStatementRow(data, transactions);
        setStatements((prev) => prev.map((s) => (s.id === statementId ? merged : s)));
        setCurrentStatement((cur) => (cur?.id === statementId ? merged : cur));
      } catch (e) {
        console.error('Failed to load statement detail:', e);
      } finally {
        detailLoadInFlightRef.current.delete(statementId);
      }
    },
    [auth?.user?.id, auth?.isAdmin, mapDbStatementRow, mapExtractedRow],
  );

  // Source statements are sensitive and ownership is proven only by authenticated DB reads.
  // Never fall back to the legacy device-wide financialStatements cache.
  useEffect(() => {
    let cancelled = false;
    setStatements([]);
    setCurrentStatement(null);
    const userId = auth?.user?.id;
    if (!supabase || !userId || !auth?.isAdmin) return;
    const client = supabase;
    void (async () => {
      try {
        const { data: dbStatements, error } = await client
          .from('financial_statements')
          .select(STATEMENT_LIST_SELECT)
          .eq('user_id', userId)
          .order('uploaded_at', { ascending: false });
        if (!cancelled && !error && dbStatements && principalRef.current===userId) {
          setStatements(dbStatements.map((s: any) => mapDbStatementRow(s, [])));
        }
      } catch {
        // Fail closed, not to a previous user’s sensitive local statement.
      }
    })();
    return () => { cancelled = true; };
  }, [auth?.user?.id, auth?.isAdmin, mapDbStatementRow]);

  // Retired legacy operations fabricated OCR rows, uploaded raw originals before consent,
  // or fuzzy-matched/AI-exported private data. Only explicit exact source intake may retain/post.
  const uploadStatement=async (_file:File,_bankInfo?:BankInfo):Promise<FinancialStatement>=>{throw new Error('Use private exact local Statement Upload; legacy raw upload retired.');};
  const processStatement=async (_statementId:string):Promise<void>=>{throw new Error('Legacy simulated statement processing retired; use exact source review.');};
  const reviewStatement=(_statementId:string)=>{throw new Error('Legacy statement metadata is read-only; use independently reviewed source.');};
  const approveStatement=async (_statementId:string):Promise<void>=>{throw new Error('Legacy statement approval cannot prove source coverage.');};
  const rejectStatement=async (_statementId:string,_reason:string):Promise<void>=>{throw new Error('Retain original source; use scoped audit review.');};
  const deleteStatement=(_statementId:string)=>{throw new Error('Original source history is retained; no ordinary deletion.');};
  const reconcileTransactions=async (_statementId:string):Promise<ReconciliationResult>=>{throw new Error('Legacy fuzzy matching is retired; use source-native data reconciliation.');};

  const getStatementDownloadUrl = async (statementId: string): Promise<string | null> => {
    const stmt = statements.find((s) => s.id === statementId);
    const userId = auth?.user?.id;
    if (!auth?.isAdmin || !userId || !stmt?.storagePath || stmt.storageBucket !== STATEMENT_FILE_BUCKET || !supabase || !stmt.storagePath.startsWith(`${userId}/${statementId}/`)) return null;
    const { data, error } = await supabase.storage
      .from(stmt.storageBucket)
      .createSignedUrl(stmt.storagePath, 180);
    if (principalRef.current!==userId || error || !data?.signedUrl) {
      console.warn('Signed URL failed:', error?.message);
      return null;
    }
    return data.signedUrl;
  };

  const exportTransactions = (statementId: string): string => {
    if(!auth?.isAdmin)return '';
    const statement = statements.find(s => s.id === statementId);
    if (!statement) return '';

    const csvContent = [
      'Date,Description,Amount,Type,Category,Subcategory,Tags',
      ...statement.transactions.map(t => 
        [t.date.toISOString().split('T')[0], safeCsvTextCell(t.description), String(t.amount), safeCsvTextCell(t.type), safeCsvTextCell(t.category), safeCsvTextCell(t.subcategory), safeCsvTextCell(t.tags.join(';'))].join(',')
      )
    ].join('\n');

    return csvContent;
  };

  const getStatementById = (id: string): FinancialStatement | undefined => {
    const found = statements.find(s => s.id === id);
    if (found && found.transactions.length === 0 && isStatementUuid(id)) {
      void loadStatementDetail(id);
    }
    return found;
  };

  const getStatementsByAccount = (accountNumber: string): FinancialStatement[] => {
    return statements.filter(s => s.accountNumber === accountNumber);
  };

  const getProcessingStats = (): ProcessingStats => {
    const processedStatements = statements.filter(s => s.status === 'completed').length;
    const failedStatements = statements.filter(s => s.status === 'failed').length;
    const totalTransactions = statements.reduce((sum, s) => sum + s.transactions.length, 0);
    const successRate = statements.length > 0 ? (processedStatements / statements.length) * 100 : 0;

    return {
      totalStatements: statements.length,
      processedStatements,
      failedStatements,
      totalTransactions,
      averageProcessingTime: 0, // Legacy history has no verified timing.
      supportedBanks: [],
      successRate
    };
  };

  const commitParsedStatementFromUpload:StatementProcessingContextType['commitParsedStatementFromUpload']=async(_params)=>{throw new Error('Raw upload before confirmation retired; use exact private source intake.');};

  const value = useMemo<StatementProcessingContextType>(
    () => ({
    statements,
    currentStatement,
    isProcessing,
    uploadStatement,
    commitParsedStatementFromUpload,
    processStatement,
    reviewStatement,
    approveStatement,
    rejectStatement,
    deleteStatement,
    reconcileTransactions,
    exportTransactions,
    getStatementDownloadUrl,
    getStatementById,
    getStatementsByAccount,
      getProcessingStats,
    }),
    [
      statements,
      currentStatement,
      isProcessing,
      uploadStatement,
      commitParsedStatementFromUpload,
      processStatement,
      reviewStatement,
      approveStatement,
      rejectStatement,
      deleteStatement,
      reconcileTransactions,
      exportTransactions,
      getStatementDownloadUrl,
      getStatementById,
      getStatementsByAccount,
      getProcessingStats,
    ],
  );

  return React.createElement(
    StatementProcessingContext.Provider,
    { value },
    children
  );
};

export default StatementProcessingContext;
