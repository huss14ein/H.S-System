import React from 'react';
import {readFileSync} from 'node:fs';
import {renderToStaticMarkup} from 'react-dom/server';
import {describe,expect,it} from 'vitest';
import HistoricalAccountSourceReplayPanel from '../components/reconciliation/HistoricalAccountSourceReplayPanel';
import {AuthContext} from '../context/AuthContext';
const screen=(userRole:string,userId:string|null)=>renderToStaticMarkup(React.createElement(AuthContext.Provider,{value:{user:userId?{id:userId}:null,userRole} as React.ContextType<typeof AuthContext>},React.createElement(HistoricalAccountSourceReplayPanel)));
describe('historical source review entry',()=>{
 it('renders local-only control for admin and hides it for all other users',()=>{
  expect(screen('admin','synthetic-owner')).toContain('Historical bank and card source replay');
  expect(screen('admin','synthetic-owner')).toContain('type="file"');
  expect(screen('admin','synthetic-owner')).toContain('does not post');
  expect(screen('viewer','synthetic-viewer')).toBe('');
  expect(screen('admin',null)).toBe('');
 });
 it('is wired into actual audit and has no client or persistence operation',()=>{
  expect(readFileSync('components/reconciliation/ReconciliationAuditPanel.tsx','utf8')).toContain('<HistoricalAccountSourceReplayPanel />');
  const source=readFileSync('components/reconciliation/HistoricalAccountSourceReplayPanel.tsx','utf8');
  expect(source).not.toMatch(/supabaseClient|\.rpc\(|localStorage|sessionStorage|fetch\(/);
 });
});
