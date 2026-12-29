/**
 * Lightweight installment snapshot for Period Financial Report (optional depth).
 * Plans live in Supabase, not FinancialData — fetch only when the report modal opens.
 */
import { supabase } from './supabaseClient';

export type PeriodReportInstallmentPlan = {
  id: string;
  provider: string;
  currency: string;
  totalAmount: number;
  installmentCount: number;
  status: string;
  description: string;
  budgetCategory: string;
};

export type PeriodReportInstallmentRow = {
  id: string;
  planId: string;
  planName: string;
  sequence: number;
  dueDate: string;
  amount: number;
  currency: string;
  status: string;
  paidAt: string | null;
  lifecycleManaged?: boolean;
};

export type LifecyclePayment = {id:string;planId:string;date:string;kind:string;amount:number;currency:string;financialTransactionId:string|null};

export type PeriodReportInstallmentSnapshot = {
  plans: PeriodReportInstallmentPlan[];
  installments: PeriodReportInstallmentRow[];
  fetchedAtIso: string;
  lifecycleEvents?: LifecyclePayment[];
  error?: string;
};

function minorToMajor(minor: string | number | null | undefined): number {
  const n = Number(minor);
  if (!Number.isFinite(n)) return 0;
  return n / 100;
}

/**
 * Fetch active/pending plans and their installment rows for the signed-in user.
 * Soft-fails to empty snapshot (never throws to callers).
 */
export async function fetchPeriodReportInstallmentSnapshot(
  userId: string | null | undefined,
): Promise<PeriodReportInstallmentSnapshot> {
  const empty: PeriodReportInstallmentSnapshot = {
    plans: [],
    installments: [],
    fetchedAtIso: new Date().toISOString(),
  };
  if (!supabase || !userId) {
    return { ...empty, error: 'Installments unavailable (sign in / Supabase).' };
  }
  try {
    const { data: planRows, error: planErr } = await supabase
      .from('installment_plans')
      .select('id,provider,currency,total_amount_minor,installment_count,status,metadata')
      .order('created_at', { ascending: false })
      .limit(40);
    if (planErr) return { ...empty, error: planErr.message };
    const plans: PeriodReportInstallmentPlan[] = (planRows ?? []).map((r: any) => {
      const meta = r.metadata && typeof r.metadata === 'object' ? r.metadata : {};
      return {
        id: String(r.id),
        provider: String(r.provider ?? 'MANUAL'),
        currency: r.currency === 'USD' ? 'USD' : 'SAR',
        totalAmount: minorToMajor(r.total_amount_minor),
        installmentCount: Number(r.installment_count) || 0,
        status: String(r.status ?? ''),
        description: String(meta.description ?? '').trim() || 'Installment plan',
        budgetCategory: String(meta.budgetCategory ?? meta.budget_category ?? '').trim() || 'Installments',
      };
    });
    if (!plans.length) return { ...empty, fetchedAtIso: new Date().toISOString() };

    const planIds = plans.map((p) => p.id);
    const byPlan = new Map(plans.map((p) => [p.id, p]));
    const { data: instRows, error: instErr } = await supabase
      .from('installments')
      .select('id,plan_id,sequence,due_date,amount_minor,status,paid_at,metadata')
      .in('plan_id', planIds)
      .order('due_date', { ascending: true })
      .limit(400);
    if (instErr) {
      return { plans, installments: [], fetchedAtIso: new Date().toISOString(), error: instErr.message };
    }
    const installments: PeriodReportInstallmentRow[] = (instRows ?? []).map((r: any) => {
      const plan = byPlan.get(String(r.plan_id));
      return {
        id: String(r.id),
        planId: String(r.plan_id),
        planName: plan?.description ?? 'Plan',
        sequence: Number(r.sequence) || 0,
        dueDate: String(r.due_date ?? '').slice(0, 10),
        amount: minorToMajor(r.metadata?.bnpl_remaining_minor ?? r.amount_minor),
        lifecycleManaged: typeof r.metadata?.bnpl_remaining_minor === 'string',
        currency: plan?.currency ?? 'SAR',
        status: String(r.status ?? ''),
        paidAt: r.paid_at ? String(r.paid_at) : null,
      };
    });
    const life=await supabase.rpc('read_my_bnpl_lifecycle');
    const lifecycleEvents: LifecyclePayment[]=!life.error&&Array.isArray(life.data)?life.data.flatMap((p:any)=>p.status==='verified_lifecycle'&&Array.isArray(p.events)?p.events.map((e:any)=>({id:String(e.id),planId:String(p.plan_id),date:String(e.event_date),kind:String(e.kind),amount:minorToMajor(e.amount_minor),currency:String(p.currency),financialTransactionId:e.financial_transaction_id??null})):[]):[];
    return { plans, installments, lifecycleEvents, fetchedAtIso: new Date().toISOString(), ...(life.error?{error:'Provider lifecycle events unavailable; linked totals may be incomplete.'}:{}) };
  } catch (e) {
    return {
      ...empty,
      error: e instanceof Error ? e.message : 'Failed to load installments',
    };
  }
}

/** Filter installment rows whose due date falls in [startIso, endIso] inclusive. */
export function filterInstallmentsInWindow(
  rows: PeriodReportInstallmentRow[],
  startIso: string,
  endIso: string,
): PeriodReportInstallmentRow[] {
  const a = String(startIso).slice(0, 10);
  const b = String(endIso).slice(0, 10);
  return rows.filter((r) => {
    const d = String(r.dueDate).slice(0, 10);
    return d >= a && d <= b;
  });
}
