import { describe, expect, it } from 'vitest';
import { approvalFlagsFromUserRow } from '../utils/userApproval';

describe('approvalFlagsFromUserRow', () => {
  it('pending Admin role cannot bypass explicit approval', () => {
    const flags = approvalFlagsFromUserRow({ role: 'Admin', approved: false, signup_rejected: false });
    expect(flags?.approved).toBe(false);
    expect(flags?.signupRejected).toBe(false);
  });

  it('blocks Restricted when approved=false', () => {
    const flags = approvalFlagsFromUserRow({ role: 'Restricted', approved: false, signup_rejected: false });
    expect(flags?.approved).toBe(false);
  });

  it('legacy rows without approved column fail closed', () => {
    const flags = approvalFlagsFromUserRow({ role: 'Restricted' });
    expect(flags?.approved).toBe(false);
  });
  it('rejected status wins even over approved Admin', () => { const flags=approvalFlagsFromUserRow({role:'Admin',approved:true,signup_rejected:true});expect(flags).toEqual({approved:false,signupRejected:true}); });
  it('malformed booleans or missing rejection state fail closed', () => { expect(approvalFlagsFromUserRow({role:'Admin',approved:'true',signup_rejected:false})?.approved).toBe(false);expect(approvalFlagsFromUserRow({role:'Admin',approved:true})?.approved).toBe(false); });
});
