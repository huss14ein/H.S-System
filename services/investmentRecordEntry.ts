import {validArchiveDay} from './recordedWealthArchive';
export function explicitDestination(current:string,available:readonly {id:string}[]):string{
 if(current&&available.filter(p=>p.id===current).length===1)return current;
 return available.length===1?available[0].id:'';
}
const decimal=(s:string,allowZero=false)=>/^\d{1,12}(?:\.\d{1,8})?$/.test(s)&&(allowZero||/[1-9]/.test(s));
export function completedTradeInputError(i:{type:string;quantity:string;price:string;dividend:string;contribution:string;usesContribution:boolean;fees:string;date:string;today:string;manualValue:string}):string|null{
 if(!validArchiveDay(i.date)||!validArchiveDay(i.today)||i.date>i.today)return 'Choose an actual completed trade date no later than today.';
 if(i.type==='dividend'){if(!decimal(i.dividend))return 'Enter the exact positive native dividend amount.';return null;}
 if(i.usesContribution?!decimal(i.contribution):!decimal(i.quantity)||!decimal(i.price))return 'Enter exact positive decimal trade values.';
 if(i.fees!==''&&!decimal(i.fees,true))return 'Enter the exact nonnegative fee, or leave blank if zero is recorded.';
 if(i.manualValue!==''&&!decimal(i.manualValue,true))return 'Enter an exact dated manual value.';
 return null;
}
