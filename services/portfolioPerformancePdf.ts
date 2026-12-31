import {PDFDocument,StandardFonts,rgb,type PDFPage,type PDFFont} from 'pdf-lib';
import type {PortfolioReport} from './portfolioPerformanceReport';
const W=595.28,H=841.89,M=36;
const navy=rgb(.075,.14,.26),muted=rgb(.29,.36,.45),blue=rgb(.11,.32,.72),teal=rgb(.05,.46,.43),light=rgb(.94,.97,.99),line=rgb(.83,.88,.94);
const format=(n:string|number|null|undefined,currency?:string)=>n===null||n===undefined||!Number.isFinite(Number(n))?'Unavailable':new Intl.NumberFormat('en-US',{minimumFractionDigits:2,maximumFractionDigits:2}).format(Number(n))+(currency?' '+currency:'');
const canonical=(v:string)=>v.replace(/[\u2010-\u2015]/g,'-').replace(/[\u2018\u2019]/g,"'").replace(/[\u201c\u201d]/g,'"').replace(/\u2022/g,'|').replace(/\u2026/g,'...');
const plain=(v:string)=>/^[\x20-\x7e]*$/.test(v);
export async function generatePortfolioPerformancePdf(report:PortfolioReport):Promise<Uint8Array>{
 const doc=await PDFDocument.create(),font=await doc.embedFont(StandardFonts.Helvetica),bold=await doc.embedFont(StandardFonts.HelveticaBold);
 doc.setTitle('Finova Portfolio Performance Report');doc.setSubject(report.start+' through '+report.end);doc.setCreator('Finova');
 let page=doc.addPage([W,H]),y=H-M;
 const pages:PDFPage[]=[page];
 const put=(s:string,x:number,at:number,size=11,f:PDFFont=font,color=navy)=>page.drawText(canonical(s),{x,y:at,size,font:f,color});
 const box=(x:number,top:number,w:number,h:number,color=light)=>page.drawRectangle({x,y:top-h,width:w,height:h,color});
 const wrap=(s:string,width:number,size:number,f:PDFFont=font)=>{
  const words=canonical(s).split(/\s+/),out:string[]=[];let current='';
  for(const word of words){const next=current?current+' '+word:word;if(f.widthOfTextAtSize(next,size)<=width){current=next;continue;}if(current)out.push(current);let chunk='';for(const ch of word){if(chunk&&f.widthOfTextAtSize(chunk+ch,size)>width){out.push(chunk);chunk=''}chunk+=ch}current=chunk;}if(current)out.push(current);return out;
 };
 const text=(s:string,x:number,top:number,width:number,size=10,color=muted,f=font)=>{
  const ls=wrap(s,width,size,f);for(let i=0;i<ls.length;i++)put(ls[i]!,x,top-size-i*(size+4),size,f,color);return ls.length*(size+4);
 };
 // Standard Latin fonts keep text searchable. Other scripts use a local browser canvas;
 // the user-supplied name is rendered as pixels, not discarded or sent to a service.
 const name=async(s:string,x:number,at:number,width:number)=>{
  s=canonical(s);if(plain(s)){const size=Math.max(8,Math.min(14,width/Math.max(1,bold.widthOfTextAtSize(s,14))*14));if(bold.widthOfTextAtSize(s,size)>width){const ls=wrap(s,width,size,bold);ls.slice(0,2).forEach((l,i)=>put(l,x,at-i*11,size,bold));return}put(s,x,at,size,bold);return}
  if(typeof document==='undefined')throw Error('Browser canvas required for non-Latin portfolio names.');
  const c=document.createElement('canvas');c.width=Math.ceil(width*3);c.height=65;const g=c.getContext('2d');if(!g)throw Error('Browser font renderer unavailable.');
  g.font='bold 42px sans-serif';g.fillStyle='#14243f';g.textBaseline='middle';g.textAlign='left';g.fillText(s,6,32,c.width-12);
  const img=await doc.embedPng(c.toDataURL('image/png'));page.drawImage(img,{x,y:at-5,width,height:65/3});
 };
 const header=(continued=false)=>{
  put('FINOVA / INVESTMENTS',M,H-35,10,bold,blue);
  put(continued?'Portfolio details | continued':'Portfolio performance report',M,H-63,continued?19:25,bold);
  put(report.start+' to '+report.end+'  |  Owner portfolios  |  Read-only evidence',M,H-84,10,font,muted);
  page.drawLine({start:{x:M,y:H-97},end:{x:W-M,y:H-97},thickness:1,color:line});
  y=H-114;
 };
 const ensure=(need:number)=>{if(y-need<57){page=doc.addPage([W,H]);pages.push(page);header(true)}};
 const title=(s:string)=>{ensure(33);put(s,M,y,16,bold);y-=23};
 const band=(s:string,color=light)=>{const h=Math.max(41,wrap(s,W-2*M-24,10).length*14+15);ensure(h+12);box(M,y,W-2*M,h,color);text(s,M+11,y-7,W-2*M-22,10);y-=h+13};
 const metrics=(items:Array<[string,string]>,columns=3)=>{
  const gap=8,bw=(W-2*M-gap*(columns-1))/columns;
  for(let i=0;i<items.length;i+=columns){const batch=items.slice(i,i+columns);ensure(62);batch.forEach(([label,val],j)=>{const x=M+(bw+gap)*j;box(x,y,bw,52);text(label,x+8,y-5,bw-16,9,muted,bold);const size=Math.max(8,Math.min(15,(bw-16)/Math.max(1,bold.widthOfTextAtSize(val,15))*15));put(val,x+8,y-35,size,bold,label.includes('gain')&&val.startsWith('-')?rgb(.70,.15,.20):label.includes('gain')?teal:navy)});y-=61}
 };
 header();
 const complete=report.rows.filter(r=>r.period).length;
 metrics([['Selected portfolios',String(report.rows.length)],['Period evidence available',String(complete)],['Missing period evidence',String(report.rows.length-complete)]]);
 if(report.rows.length){box(M,y,W-2*M,10,line);if(complete)box(M,y,(W-2*M)*complete/report.rows.length,10,teal);y-=21;}
 band('How to read this: missing data stays unavailable, not zero. Historical statement marks are not live prices or annual returns. Deposits and withdrawals are not investment profit. Recorded dividends are not added twice. Native currencies remain separate.');
 title('Whole portfolio view');
 if(!report.groups.length)band('No same-period aggregate can be calculated because dated opening or closing evidence is missing.',rgb(1,.96,.88));
 for(const g of report.groups){
  ensure(145);put(g.currency+' | '+g.covered+' of '+g.total+' selected portfolios',M,y,12,bold,teal);y-=20;
  if(!g.totals)band('Unavailable because exact source cutoffs differ.');
  else{
   metrics([['Opening value',format(g.totals.opening,g.currency)],['Closing value',format(g.totals.closing,g.currency)],['Period gain / loss',format(g.totals.change,g.currency)],['Contributions',format(g.totals.contributions,g.currency)],['Withdrawals',format(g.totals.withdrawals,g.currency)]]);
   if(g.covered!==g.total)band('Only the covered subset is represented; not a consolidated total.');
  }
 }
 title('Portfolio by portfolio');
 if(!report.rows.length)band('No eligible owner portfolios for this selection.');
 for(const r of report.rows){
  ensure(180);box(M,y,W-2*M,29,rgb(.90,.94,.99));await name(r.name,M+10,y-19,W-2*M-20);y-=40;
  if(r.period){
   const p=r.period;metrics([['Opening value',format(p.opening,p.currency)],['Closing value',format(p.closing,p.currency)],['Period gain / loss',format(p.change,p.currency)],['Contributions',format(p.contributions,p.currency)],['Withdrawals',format(p.withdrawals,p.currency)]]);
   ensure(44);y-=text('Opening cutoff: '+p.openingCutoff+' | Closing cutoff: '+p.closingCutoff+' | Source: '+p.source,M,y,W-2*M,9)+7;
  }else band('Period gain/loss unavailable: missing exact opening or closing evidence, or inconsistent capital/cutoff.',rgb(1,.96,.88));
  if(r.latest){
   ensure(60);y-=text('Historical statement: '+r.latest.as_of_date+' | Value '+format(r.latest.total_value,r.latest.currency)+' | Lifetime gain/loss '+format(r.latest.gain_loss,r.latest.currency)+' | '+r.latest.mark_source,M,y,W-2*M,10,navy)+7;
  }else{ensure(28);y-=text('No eligible dated broker statement.',M,y,W-2*M,10)+7}
  for(const c of r.recordedCapital){ensure(42);y-=text('Recorded capital ledger (not source-certified): '+format(c.contributions,c.currency)+' in, '+format(c.withdrawals,c.currency)+' out ('+c.count+' rows).',M,y,W-2*M,10)+6}
  if(!r.recordedCapital.length){ensure(32);y-=text('Recorded capital ledger: unavailable / no eligible rows.',M,y,W-2*M,10)+6}
  ensure(40);y-=text(r.dividends?'Recorded net dividends: '+format(r.dividends.net,r.dividends.currency)+' ('+r.dividends.count+' rows, coverage unverified).':'Recorded dividends: unavailable / no eligible rows.',M,y,W-2*M,10)+8;
  page.drawLine({start:{x:M,y},end:{x:W-M,y},thickness:.6,color:line});y-=17;
 }
 ensure(43);band('Next action: obtain complete statement cutoffs and capital-flow evidence for portfolios with missing period results. Do not use a partial period return for portfolio allocation decisions.');
 for(let i=0;i<pages.length;i++){const p=pages[i]!;p.drawLine({start:{x:M,y:42},end:{x:W-M,y:42},color:line,thickness:.7});p.drawText('FINOVA  |  Historical evidence, not certified financial statement',{x:M,y:27,size:8,font,color:muted});p.drawText(String(i+1)+' / '+pages.length,{x:W-M-42,y:27,size:8,font:bold,color:navy});}
 return doc.save();
}
export function downloadPortfolioPerformancePdf(bytes:Uint8Array,report:PortfolioReport){
 const url=URL.createObjectURL(new Blob([new Uint8Array(bytes)],{type:'application/pdf'}));const a=document.createElement('a');a.href=url;a.download='portfolio-performance-'+report.start+'-'+report.end+'.pdf';a.click();window.setTimeout(()=>URL.revokeObjectURL(url),1000);
}
