import {dispatchServerScheduledJob} from '../../services/serverScheduledDispatch';
export const config={schedule:'0 0 * * *'};
export default async function handler(){const status=await dispatchServerScheduledJob('rewards_expiry',process.env);if(status==='unknown'||status==='configuration_held')throw new Error('Finova rewards dispatch held or delivery unknown');}
