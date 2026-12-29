import {dispatchServerScheduledJob} from '../../services/serverScheduledDispatch';
export const config={schedule:'0 6 * * 1'};
export default async function handler(){const status=await dispatchServerScheduledJob('weekly_digest',process.env);if(status==='unknown'||status==='configuration_held')throw new Error('Finova weekly dispatch held or delivery unknown');}
