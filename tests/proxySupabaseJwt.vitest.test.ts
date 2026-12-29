import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest';
import { SignJWT } from 'jose';
import type { HandlerEvent } from '@netlify/functions';
import {
  assertProxySupabaseJwt,
  extractBearerToken,
  isProxyJwtVerificationEnabled,
  verifySupabaseAccessToken,
} from '../netlify/functions/proxySupabaseJwt';

describe('proxySupabaseJwt', () => {
  const origEnv = { ...process.env };

  beforeEach(() => {
    process.env = { ...origEnv };
    delete process.env.PROXY_REQUIRE_SUPABASE_JWT;
    delete process.env.SUPABASE_JWT_SECRET;
    delete process.env.SUPABASE_URL;
    delete process.env.VITE_SUPABASE_URL;
    delete process.env.VITE_SUPABASE_ANON_KEY;
    delete process.env.SUPABASE_ANON_KEY;
    delete process.env.FINOVA_PROVIDER_MFA;
  });

  afterEach(() => {
    process.env = { ...origEnv };
    vi.unstubAllGlobals();
  });

  it('extractBearerToken parses Authorization header', () => {
    const ev = {
      headers: { authorization: 'Bearer abc.def.ghi' },
    } as HandlerEvent;
    expect(extractBearerToken(ev)).toBe('abc.def.ghi');
  });

  it('isProxyJwtVerificationEnabled reads env', () => {
    expect(isProxyJwtVerificationEnabled()).toBe(false);
    process.env.PROXY_REQUIRE_SUPABASE_JWT = '1';
    expect(isProxyJwtVerificationEnabled()).toBe(true);
  });

  it('isProxyJwtVerificationEnabled defaults on in production even without JWT secret (fail closed)', () => {
    delete process.env.PROXY_REQUIRE_SUPABASE_JWT;
    process.env.CONTEXT = 'production';
    delete process.env.SUPABASE_JWT_SECRET;
    expect(isProxyJwtVerificationEnabled()).toBe(true);
  });

  it('isProxyJwtVerificationEnabled defaults on in production when JWT secret is set', () => {
    delete process.env.PROXY_REQUIRE_SUPABASE_JWT;
    process.env.CONTEXT = 'production';
    process.env.SUPABASE_JWT_SECRET = 'prod-secret-at-least-32-characters-long';
    expect(isProxyJwtVerificationEnabled()).toBe(true);
  });

  it('isProxyJwtVerificationEnabled cannot be disabled explicitly in production', () => {
    process.env.CONTEXT = 'production';
    process.env.SUPABASE_JWT_SECRET = 'prod-secret-at-least-32-characters-long';
    process.env.PROXY_REQUIRE_SUPABASE_JWT = '0';
    expect(isProxyJwtVerificationEnabled()).toBe(true);
  });

  it('verifySupabaseAccessToken accepts HS256 token signed with JWT secret', async () => {
    process.env.SUPABASE_JWT_SECRET = 'unit-test-jwt-secret-at-least-32-chars-long';
    const key = new TextEncoder().encode(process.env.SUPABASE_JWT_SECRET);
    const token = await new SignJWT({ sub: 'user-xyz',role:'authenticated',aud:'authenticated' })
      .setProtectedHeader({ alg: 'HS256' })
      .setIssuedAt()
      .setExpirationTime('2h')
      .sign(key);

    const payload = await verifySupabaseAccessToken(token);
    expect(payload?.sub).toBe('user-xyz');
  });

  it('verifySupabaseAccessToken enforces issuer when SUPABASE_URL is set', async () => {
    process.env.SUPABASE_JWT_SECRET = 'unit-test-jwt-secret-at-least-32-chars-long';
    process.env.SUPABASE_URL = 'https://test-project.supabase.co';
    const key = new TextEncoder().encode(process.env.SUPABASE_JWT_SECRET);
    const tokenNoIss = await new SignJWT({ sub: 'user-a',role:'authenticated',aud:'authenticated' })
      .setProtectedHeader({ alg: 'HS256' })
      .setIssuedAt()
      .setExpirationTime('2h')
      .sign(key);
    expect(await verifySupabaseAccessToken(tokenNoIss)).toBeNull();

    const tokenOk = await new SignJWT({ sub: 'user-b',role:'authenticated',aud:'authenticated' })
      .setProtectedHeader({ alg: 'HS256' })
      .setIssuedAt()
      .setExpirationTime('2h')
      .setIssuer('https://test-project.supabase.co/auth/v1')
      .sign(key);
    const payload = await verifySupabaseAccessToken(tokenOk);
    expect(payload?.sub).toBe('user-b');
  });
  it('explicit provider MFA boundary cannot be bypassed by proxy verification opt-out', async()=>{
    process.env.FINOVA_PROVIDER_MFA='1';process.env.PROXY_REQUIRE_SUPABASE_JWT='0';
    process.env.SUPABASE_JWT_SECRET='synthetic-test-key-at-least-32-characters';process.env.SUPABASE_URL='https://local.invalid';process.env.SUPABASE_ANON_KEY='synthetic-publishable';
    const token=await new SignJWT({sub:'synthetic-user',aal:'aal1',role:'authenticated',aud:'authenticated'}).setProtectedHeader({alg:'HS256'}).setIssuer('https://local.invalid/auth/v1').setExpirationTime('1h').sign(new TextEncoder().encode(process.env.SUPABASE_JWT_SECRET));
    const ev={headers:{authorization:'Bearer '+token}} as HandlerEvent;
    const request=vi.fn(async()=>new Response('false',{status:200}));vi.stubGlobal('fetch',request);
    expect((await assertProxySupabaseJwt(ev)).ok).toBe(false);
    expect(request).toHaveBeenCalledWith('https://local.invalid/rest/v1/rpc/read_finova_approved_access',expect.objectContaining({method:'POST'}));
    request.mockResolvedValueOnce(new Response('true',{status:200}));
    expect((await assertProxySupabaseJwt(ev)).ok).toBe(true);
    request.mockRejectedValueOnce(new Error('network'));expect((await assertProxySupabaseJwt(ev)).ok).toBe(false);
  });
  it('rejects validly signed service role, missing expiry, or unapproved current session', async()=>{
    process.env.PROXY_REQUIRE_SUPABASE_JWT='1';process.env.SUPABASE_JWT_SECRET='synthetic-test-key-at-least-32-characters';process.env.SUPABASE_URL='https://local.invalid';process.env.SUPABASE_ANON_KEY='synthetic-publishable';
    const key=new TextEncoder().encode(process.env.SUPABASE_JWT_SECRET);const pass=await new SignJWT({sub:'fake',role:'service_role',aud:'authenticated'}).setProtectedHeader({alg:'HS256'}).setIssuer('https://local.invalid/auth/v1').setExpirationTime('1h').sign(key);expect(await verifySupabaseAccessToken(pass)).toBeNull();
    const noExp=await new SignJWT({sub:'fake',role:'authenticated',aud:'authenticated'}).setProtectedHeader({alg:'HS256'}).setIssuer('https://local.invalid/auth/v1').sign(key);expect(await verifySupabaseAccessToken(noExp)).toBeNull();
    const good=await new SignJWT({sub:'fake',role:'authenticated',aud:'authenticated'}).setProtectedHeader({alg:'HS256'}).setIssuer('https://local.invalid/auth/v1').setExpirationTime('1h').sign(key);const ev={headers:{authorization:'Bearer '+good}} as HandlerEvent;vi.stubGlobal('fetch',vi.fn(async()=>new Response('false',{status:200})));expect((await assertProxySupabaseJwt(ev)).ok).toBe(false);
  });

});
