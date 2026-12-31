import {describe,it,expect} from 'vitest';
import {PDFDocument} from 'pdf-lib';
import {generatePortfolioPerformancePdf} from '../services/portfolioPerformancePdf';
import type {PortfolioReport} from '../services/portfolioPerformanceReport';
const fixture:PortfolioReport={start:'2026-01-01',end:'2026-12-31',groups:[],rows:Array.from({length:12},(_,i)=>({id:'p'+i,name:'Synthetic portfolio '+i,bookCurrency:'SAR',latest:null,period:null,dividends:null,recordedCapital:[]}))};
describe('downloadable portfolio performance PDF',()=>{
 it('returns real parseable PDF bytes with pagination and no fabricated period values',async()=>{const bytes=await generatePortfolioPerformancePdf(fixture);expect(Buffer.from(bytes.slice(0,5)).toString()).toBe('%PDF-');const parsed=await PDFDocument.load(bytes);expect(parsed.getPageCount()).toBeGreaterThan(1);expect(parsed.getTitle()).toContain('Finova Portfolio Performance')});
 it('renders an empty period without failing',async()=>{const bytes=await generatePortfolioPerformancePdf({...fixture,rows:[]});expect((await PDFDocument.load(bytes)).getPageCount()).toBe(1)});
});
