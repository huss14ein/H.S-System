/** Read a complete owner-scoped ledger rather than trusting the API's default row ceiling.
 * A deterministic primary-key order and exact count (when provided) guard against
 * truncated, repeated or changed membership. A failure never returns partial rows. */
type LedgerTable = 'transactions' | 'investment_transactions';
type LedgerRow = { id: string; user_id: string; [key:string]:unknown };
type LedgerResult = { data: LedgerRow[] | null; error: { code?: string; message?: string } | null };
type PageResult = LedgerResult & { count?: number | null };
type LedgerReader = { from: (table: LedgerTable) => {
  select: (columns: string, opts: { count:'exact' }) => {
    eq: (column: 'user_id', value: string) => {
      order: (column:'id', opts:{ascending:true}) => { range:(from:number,to:number)=>PromiseLike<PageResult> }
    }
  }
} };
const PAGE_SIZE = 500;
const MAX_ROWS = 100_000;

export async function readAllOwnedLedgerRows(db: LedgerReader, table: LedgerTable, userId:string):Promise<LedgerResult> {
  const fail=(message:string):LedgerResult=>({data:null,error:{code:'LEDGER_INCOMPLETE',message}});
  if(!userId)return fail('Owner scope is required.');
  const rows: LedgerRow[]=[];
  const ids=new Set<string>();
  let expected:number|undefined;
  try{
    for(;;){
      const offset=rows.length;
      const result=await db.from(table).select('*',{count:'exact'}).eq('user_id',userId).order('id',{ascending:true}).range(offset,offset+PAGE_SIZE-1);
      if(result.error)return {data:null,error:result.error};
      if(!Array.isArray(result.data)||result.data.length>PAGE_SIZE)return fail('Ledger response exceeds requested page or is missing.');
      if(result.count!=null){
        if(!Number.isSafeInteger(result.count)||result.count<0||result.count>MAX_ROWS||(expected!==undefined&&expected!==result.count))return fail('Ledger count changed or is invalid; refresh before reporting.');
        expected=result.count;
      }
      for(const row of result.data){
        if(typeof row?.id!=='string'||!row.id||row.user_id!==userId||ids.has(row.id))return fail('Ledger page contains duplicate or out-of-scope rows.');
        ids.add(row.id);rows.push(row);
      }
      if(expected!==undefined){
        if(rows.length===expected)return {data:rows,error:null};
        if(rows.length>expected||result.data.length===0)return fail('Ledger count does not match received rows.');
      }else if(result.data.length<PAGE_SIZE)return {data:rows,error:null};
      if(rows.length>=MAX_ROWS||result.data.length===0)return fail('Ledger exceeds supported complete-read limit.');
    }
  }catch(err){return fail(err instanceof Error?err.message:'Ledger page read failed.');}
}
