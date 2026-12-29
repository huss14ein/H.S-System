import {useRef,useState,useContext} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {DataContext} from '../../context/DataContext';
import {usePrivacyMask} from '../../context/PrivacyContext';
import type {WatchlistItem} from '../../types';
const validSymbol=(v:string)=>/^[A-Z0-9][A-Z0-9.:-]{0,19}$/.test(v);
export default function SourceHeldWatchlistEditor(){
 const auth=useContext(AuthContext),ctx=useContext(DataContext),{maskSensitive}=usePrivacyMask();
 if(!auth?.user?.id||auth.isAdmin!==true||auth.isApproved!==true||maskSensitive||!ctx)return null;
 if(ctx.loading||ctx.isBackgroundSyncing)return <p>Watchlist refresh pending; no prior owner records displayed.</p>;
 return <Editor key={auth.user.id} items={ctx.data.watchlist.filter(w=>w.user_id===auth.user!.id)} add={ctx.addWatchlistItem} update={ctx.updateWatchlistItem} remove={ctx.deleteWatchlistItem}/>;
}
function Editor({items,add,update,remove}:{items:WatchlistItem[];add:(item:WatchlistItem)=>Promise<void>;update:(item:WatchlistItem)=>Promise<void>;remove:(symbol:string)=>Promise<void>}){
 const [symbol,setSymbol]=useState(''),[name,setName]=useState(''),[busy,setBusy]=useState(false),[editing,setEditing]=useState<string|null>(null),[newName,setNewName]=useState(''),[search,setSearch]=useState(''),[status,setStatus]=useState(''),lock=useRef(false);
 const normalized=symbol.trim().toUpperCase(),duplicate=items.some(w=>w.symbol.toUpperCase()===normalized);
 const run=async(action:()=>Promise<void>)=>{if(lock.current)return;lock.current=true;setBusy(true);setStatus('');try{await action();}catch{setStatus('Action not confirmed. Refresh the record before retrying.');}finally{lock.current=false;setBusy(false);}};
 return <section className="rounded-xl border bg-white p-4 space-y-3 min-w-0" aria-label="Saved watchlist editor"><header><h3 className="font-semibold">Saved watchlist</h3><p className="text-sm text-slate-600">Manage symbols without a current valuation. Saved ticker text is not verified security identity, live price, buy/sell signal or activated alert. Research and market evidence stay separate.</p></header>
 <div className="grid grid-cols-1 sm:grid-cols-2 gap-2"><label>Saved symbol<input aria-label="Saved symbol" maxLength={20} className="input-base w-full" value={symbol} onChange={e=>setSymbol(e.target.value.toUpperCase())}/></label><label>Company / instrument label<input aria-label="Company / instrument label" maxLength={100} className="input-base w-full" value={name} onChange={e=>setName(e.target.value)}/></label></div>
 <button className="btn-outline" type="button" disabled={busy||!validSymbol(normalized)||duplicate} onClick={()=>void run(()=>add({symbol:normalized,name:name.trim()||normalized}))}>Save symbol</button>{duplicate&&<p className="text-xs">Existing symbol retained; no overwrite.</p>}
 <label className="block text-sm">Search saved symbols<input aria-label="Search saved symbols" className="input-base w-full" value={search} onChange={e=>setSearch(e.target.value)}/></label>
 <div className="grid grid-cols-1 sm:grid-cols-2 gap-2">{items.filter(w=>(w.symbol+' '+w.name).toLowerCase().includes(search.trim().toLowerCase())).map(w=><article className="rounded-xl border p-3 min-w-0" key={w.symbol}><h4 className="font-semibold break-words">{w.symbol} · {w.name}</h4>{w.thesisStatus&&<p className="text-xs text-slate-600">Recorded thesis: {w.thesisStatus}</p>}{w.researchNotes&&<details><summary>Recorded research notes</summary><p className="text-sm whitespace-pre-wrap break-words">{w.researchNotes}</p></details>}{editing===w.symbol?<div className="space-y-2"><label>Updated label<input className="input-base w-full" value={newName} maxLength={100} onChange={e=>setNewName(e.target.value)}/></label><button className="btn-outline" disabled={busy||!newName.trim()} onClick={()=>void run(()=>update({...w,name:newName.trim()}))}>Update label</button><button className="btn-outline" onClick={()=>setEditing(null)}>Close edit</button></div>:<div className="flex flex-wrap gap-2 mt-2"><button className="btn-outline" disabled={busy} onClick={()=>{setEditing(w.symbol);setNewName(w.name)}}>Edit label</button><button className="btn-outline" disabled={busy} onClick={()=>{if(window.confirm('Remove '+w.symbol+' from your saved watchlist only? Existing investment holdings and alerts are unchanged.'))void run(()=>remove(w.symbol));}}>Remove saved symbol</button></div>}</article>)}</div>
 {!items.length&&<p>No owner-scoped saved symbols.</p>}
 {status&&<p role="alert" className="text-amber-800 text-sm">{status}</p>}<p className="text-xs text-slate-600">List contents reflect returned records; an unconfirmed action does not create a success message or modify the financial ledger.</p></section>;
}
