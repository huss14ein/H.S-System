import Modal from '../Modal';
import type { Account } from '../../types';
import DatedSourceReconciliationPanel from './DatedSourceReconciliationPanel';
/** Preserve original account/statement navigation; arbitrary client balance mutation is retired. */
export interface ReconcileBalanceModalProps {
  isOpen:boolean; onClose:()=>void; account:Account|null;
  transactions?:{accountId?:string;category?:string}[];
  investmentTransactions?:{accountId?:string;portfolioId?:string}[];
  portfolioIds?:string[];
  onApply?: (args:{accountId:string;actualValue:number;reason:string;effectiveDate:string;confirmBackdated:boolean;mechanism:'reconcile_balance'|'opening_balance'})=>Promise<void>;
}
export default function ReconcileBalanceModal({isOpen,onClose,account}:ReconcileBalanceModalProps){
 if(!account||!isOpen)return null;
 return <Modal isOpen={isOpen} onClose={onClose} title={`Reconcile Balance — ${account.name}`} maxWidthClass="max-w-2xl"><DatedSourceReconciliationPanel accountId={account.id}/></Modal>;
}
