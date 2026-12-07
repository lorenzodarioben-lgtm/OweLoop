import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {randomBytes} from 'node:crypto';
import {createReceiptHandler,receiptMime,MAX_RECEIPT_BYTES,RECEIPT_REJECTED} from '../supabase/functions/receipts/handler.mjs';
const bytes=Uint8Array.from(Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=','base64'));
const id='a5555555-1111-4111-8111-111111111101',expense='a5555555-1111-4111-8111-111111111102';
const upload={action:'upload',receipt_id:id,expense_id:expense,mime_type:'image/png',data_base64:Buffer.from(bytes).toString('base64')};
const row={id,object_key:`${expense}/${id}.png`,state:'pending'};
const json=(value,status=200)=>new Response(JSON.stringify(value),{status,headers:{'content-type':'application/json'}});
const request=body=>new Request('http://localhost/receipts',{method:'POST',headers:{Authorization:'Bearer user','Content-Type':'application/json'},body:JSON.stringify(body)});
test('image validation rejects active formats, corruption and excessive dimensions',()=>{
  assert.equal(receiptMime(bytes),'image/png');
  const jpeg=readFileSync(new URL('./fixtures/receipt.jpg',import.meta.url));
  assert.equal(receiptMime(jpeg),'image/jpeg');
  assert.throws(()=>receiptMime(jpeg.subarray(0,jpeg.length-2)));
  for(const data of [new TextEncoder().encode('<svg/>'),bytes.slice(0,30),new Uint8Array([...bytes,1])])assert.throws(()=>receiptMime(data));
  const huge=bytes.slice();new DataView(huge.buffer).setUint32(16,4097);assert.throws(()=>receiptMime(huge));
});
const webpLossy=Buffer.from('UklGRiIAAABXRUJQVlA4IBYAAAAwAQCdASoBAAEADsD+JaQAA3AAAAAA','base64');
const webpLossless=Buffer.from('UklGRhoAAABXRUJQVlA4TA0AAAAvAAAAEAcQERGIiP4HAA==','base64');
const webp=readFileSync(new URL('./fixtures/receipt.webp',import.meta.url));
const pdf=readFileSync(new URL('./fixtures/receipt.pdf',import.meta.url));
const latin=value=>Buffer.from(value,'latin1');
test('WebP validation needs a complete RIFF WEBP image chunk within bounds',()=>{
  for(const data of [webpLossy,webpLossless,webp])assert.equal(receiptMime(data),'image/webp');
  const fourcc=Buffer.from(webp);fourcc.write('WEBQ',8,'latin1');assert.throws(()=>receiptMime(fourcc));
  const chunk=Buffer.from(webpLossy);chunk.write('VP9 ',12,'latin1');assert.throws(()=>receiptMime(chunk));
  const riff=Buffer.from(webpLossy);riff.writeUInt32LE(riff.readUInt32LE(4)+2,4);assert.throws(()=>receiptMime(riff));
  assert.throws(()=>receiptMime(webpLossy.subarray(0,webpLossy.length-2)));
  const appended=Buffer.concat([webpLossy,Buffer.from('<svg/>')]);appended.writeUInt32LE(appended.length-8,4);assert.throws(()=>receiptMime(appended));
  const animated=Buffer.from(webp);animated[20]|=0x02;assert.throws(()=>receiptMime(animated));
  const wide=Buffer.from(webp);wide.writeUIntLE(4096,24,3);assert.throws(()=>receiptMime(wide));
  const lossyWide=Buffer.from(webpLossy);lossyWide.writeUInt16LE(4097,26);assert.throws(()=>receiptMime(lossyWide));
  const losslessWide=Buffer.from(webpLossless);losslessWide.writeUInt32LE(4096,21);assert.throws(()=>receiptMime(losslessWide));
  const withChunk=(base,chunk)=>{const out=Buffer.concat([base,chunk]);out.writeUInt32LE(out.length-8,4);return out;};
  const chunkOf=(type,payload)=>Buffer.concat([latin(type),Buffer.from(Uint32Array.of(payload.length).buffer),payload,payload.length&1?Buffer.alloc(1):Buffer.alloc(0)]);
  const anim=chunkOf('ANIM',Buffer.alloc(6));
  assert.equal(webp[20]&0x02,0);
  assert.throws(()=>receiptMime(withChunk(webp,anim)),undefined,'ANIM chunk without the animation flag');
  const second=webp.subarray(webp.indexOf('VP8 ',30));
  assert.equal(receiptMime(withChunk(webp,chunkOf('XMP ',Buffer.from('x')))),'image/webp');
  assert.throws(()=>receiptMime(withChunk(webp,second)),undefined,'two VP8 bitstreams in an extended file');
  assert.throws(()=>receiptMime(withChunk(webpLossy,webpLossy.subarray(12))),undefined,'two VP8 bitstreams in a simple file');
});
test('PDF validation needs a version header and a final startxref EOF trailer',()=>{
  assert.equal(receiptMime(pdf),'application/pdf');
  assert.equal(receiptMime(Buffer.concat([pdf,latin('\r\n')])),'application/pdf');
  assert.throws(()=>receiptMime(pdf.subarray(0,pdf.lastIndexOf('%%EOF'))));
  assert.throws(()=>receiptMime(pdf.subarray(0,pdf.length-200)));
  assert.throws(()=>receiptMime(Buffer.concat([pdf,bytes])));
  assert.throws(()=>receiptMime(Buffer.concat([latin('%PDF-x.4'),pdf.subarray(8)])));
  assert.throws(()=>receiptMime(Buffer.concat([latin(' '),pdf])));
  const at=pdf.lastIndexOf('startxref');
  const withOffset=offset=>Buffer.concat([pdf.subarray(0,at),latin(`startxref\n${offset}\n%%EOF\n`)]);
  assert.equal(receiptMime(withOffset(pdf.length-1)),'application/pdf');
  assert.throws(()=>receiptMime(withOffset(pdf.length)));
  assert.throws(()=>receiptMime(withOffset(99999999)));
  for(const pad of [[0],[0x1a],[0x0a,0]])assert.throws(()=>receiptMime(Buffer.concat([pdf,Buffer.from(pad)])),undefined,`padding ${pad}`);
});
test('PDF content is not scanned: a 1 MiB random binary stream is accepted',()=>{
  // Compressed streams look random, so any byte-pattern scan would reject real PDFs.
  for(let run=0;run<5;run++) {
    const noise=randomBytes(1024*1024);
    const object=Buffer.concat([latin(`9 0 obj\n<< /Length ${noise.length} /Filter /FlateDecode >>\nstream\n`),noise,latin('\nendstream\nendobj\n')]);
    const xref=pdf.lastIndexOf('xref\n0 ');
    const head=Buffer.concat([pdf.subarray(0,xref),object]);
    const tail=pdf.subarray(xref,pdf.lastIndexOf('startxref'));
    const file=Buffer.concat([head,tail,latin(`startxref\n${head.length}\n%%EOF\n`)]);
    assert.equal(receiptMime(file),'application/pdf');
  }
});
test('declared type must match sniffed content for every format',async()=>{
  let reserved=0;
  const handler=createReceiptHandler({url:'http://localhost',anonKey:'public',serviceKey:'secret',fetcher:async url=>{
    if(url.endsWith('/auth/v1/user'))return json({id});
    if(url.endsWith('/reserve_expense_receipt')){reserved++;return json({...row,state:'ready'});}
    throw Error('unexpected');
  }});
  const send=(data,mime)=>handler(request({...upload,mime_type:mime,data_base64:Buffer.from(data).toString('base64')}));
  for(const [data,mime] of [[webp,'application/pdf'],[pdf,'image/webp'],[pdf,'image/png'],[bytes,'image/webp'],[webp,'image/png'],[pdf,'application/x-pdf']]) {
    const response=await send(data,mime);
    assert.equal(response.status,400,mime);
    assert.deepEqual(await response.json(),{error:'Choose a PNG, JPEG, WebP or PDF up to 4 MiB; images up to 4096 pixels per side.',code:RECEIPT_REJECTED});
  }
  // A file starting as a PDF with WebP bytes appended has no PDF trailer and no RIFF header.
  assert.equal((await send(Buffer.concat([pdf,webp]),'application/pdf')).status,400);
  assert.equal((await send(Buffer.concat([pdf,webp]),'image/webp')).status,400);
  assert.equal(reserved,0);
  for(const [data,mime] of [[webp,'image/webp'],[pdf,'application/pdf']])assert.equal((await send(data,mime)).status,200,mime);
  assert.equal(reserved,2);
});
test('oversized WebP and PDF uploads are rejected before reservation',async()=>{
  let reserved=0;
  const handler=createReceiptHandler({url:'http://localhost',anonKey:'public',serviceKey:'secret',fetcher:async url=>{
    if(url.endsWith('/auth/v1/user'))return json({id});
    reserved++;return json({...row,state:'ready'});
  }});
  const padding=Buffer.alloc(MAX_RECEIPT_BYTES+1-pdf.length,0x20);
  const bigPdf=Buffer.concat([pdf.subarray(0,pdf.lastIndexOf('startxref')),padding,pdf.subarray(pdf.lastIndexOf('startxref'))]);
  assert.equal(bigPdf.length,MAX_RECEIPT_BYTES+1);
  assert.ok(bigPdf.toString('base64').length<=Math.ceil(MAX_RECEIPT_BYTES/3)*4);
  assert.equal(receiptMime(bigPdf),'application/pdf');
  const bigWebp=Buffer.concat([webp,Buffer.alloc(MAX_RECEIPT_BYTES+2-webp.length)]);
  bigWebp.write('XMP ',webp.length,'latin1');bigWebp.writeUInt32LE(bigWebp.length-webp.length-8,webp.length+4);bigWebp.writeUInt32LE(bigWebp.length-8,4);
  assert.equal(receiptMime(bigWebp),'image/webp');
  assert.ok(bigWebp.length>MAX_RECEIPT_BYTES&&bigWebp.toString('base64').length<=Math.ceil(MAX_RECEIPT_BYTES/3)*4);
  for(const [data,mime] of [[bigPdf,'application/pdf'],[bigWebp,'image/webp']])
    assert.equal((await handler(request({...upload,mime_type:mime,data_base64:data.toString('base64')}))).status,400,mime);
  assert.equal(reserved,0);
});
test('missing auth does not contact backend and malformed bytes never reserve',async()=>{
  let calls=0;
  const handler=createReceiptHandler({url:'http://localhost',anonKey:'public',serviceKey:'secret',fetcher:async()=>{calls++;return json({id});}});
  assert.equal((await handler(new Request('http://localhost',{method:'POST'}))).status,401);
  assert.equal(calls,0);
  assert.equal((await handler(request({...upload,data_base64:'PHN2Zy8+'}))).status,400);
  assert.equal(calls,1);
  assert.equal((await handler(request({...upload,mime_type:'text/html'}))).status,400);
  assert.equal((await handler(request({...upload,data_base64:'A'.repeat(Math.ceil(MAX_RECEIPT_BYTES/3)*4+1)}))).status,400);
});
test('lost finalize response preserves possibly ready object and same-ID replay',async()=>{
  const calls=[];let ready=false;
  const handler=createReceiptHandler({url:'http://localhost',anonKey:'public',serviceKey:'secret',fetcher:async(url,options)=>{
    calls.push([url,options.method]);
    if(url.endsWith('/auth/v1/user'))return json({id});
    if(url.endsWith('/reserve_expense_receipt'))return json({...row,state:ready?'ready':'pending'});
    if(url.endsWith('/finish_expense_receipt')){ready=true;throw Error('response lost');}
    if(url.includes('/storage/'))return json({});
    throw Error('unexpected');
  }});
  assert.equal((await handler(request(upload))).status,409);
  const replay=await handler(request(upload));assert.equal(replay.status,200);
  assert.ok(!(await replay.text()).includes('secret'));
  assert.equal(calls.filter(([url])=>url.includes('/storage/')).length,1);
  assert.ok(calls.every(([,method])=>method!=='DELETE'));
});
test('interrupted upload verifies existing bytes before finalizing',async()=>{
  let finalized=false;
  const handler=createReceiptHandler({url:'http://localhost',anonKey:'public',serviceKey:'secret',fetcher:async(url,options)=>{
    if(url.endsWith('/auth/v1/user'))return json({id});
    if(url.endsWith('/reserve_expense_receipt'))return json(row);
    if(url.endsWith('/finish_expense_receipt')){finalized=true;return json({...row,state:'ready'});}
    if(options.method==='POST')return json({},400);
    return new Response(bytes);
  }});
  assert.equal((await handler(request(upload))).status,200);assert.ok(finalized);
});
test('failed object deletion cannot report deleted metadata',async()=>{
  let finalized=false;
  const handler=createReceiptHandler({url:'http://localhost',anonKey:'public',serviceKey:'secret',fetcher:async(url)=>{
    if(url.endsWith('/auth/v1/user'))return json({id});
    if(url.endsWith('/delete_expense_receipt'))return json({...row,state:'deleting'});
    if(url.endsWith('/finish_expense_receipt')){finalized=true;return json({});}
    return json({},503);
  }});
  assert.equal((await handler(request({action:'delete',receipt_id:id}))).status,409);
  assert.equal(finalized,false);
});
test('only pre-reservation validation failures carry the rejection marker',async()=>{
  assert.equal(RECEIPT_REJECTED,'receipt_rejected');
  const body=async response=>{const text=await response.text();return text?JSON.parse(text):null;};
  let reserve=()=>json({...row,state:'pending'}),storage=()=>json({}),finish=()=>json({...row,state:'ready'});
  const handler=createReceiptHandler({url:'http://localhost',anonKey:'public',serviceKey:'secret',fetcher:async(url,options)=>{
    if(url.endsWith('/auth/v1/user'))return json({id});
    if(url.endsWith('/reserve_expense_receipt'))return reserve();
    if(url.endsWith('/finish_expense_receipt'))return finish();
    if(url.includes('/storage/'))return storage(options);
    throw Error('unexpected');
  }});
  const rejected=await handler(request({...upload,mime_type:'image/webp'}));
  assert.equal(rejected.status,400);assert.equal((await body(rejected)).code,RECEIPT_REJECTED);
  const outcomes=[];
  outcomes.push(await handler(new Request('http://localhost',{method:'GET'})));
  outcomes.push(await handler(new Request('http://localhost',{method:'POST'})));
  outcomes.push(await createReceiptHandler({url:'',anonKey:'',serviceKey:''})(request(upload)));
  reserve=()=>json({message:'Invalid receipt'},400);outcomes.push(await handler(request(upload)));
  reserve=()=>json({...row,state:'pending'});storage=()=>json({},500);outcomes.push(await handler(request(upload)));
  storage=()=>json({});finish=()=>json({},400);outcomes.push(await handler(request(upload)));
  assert.deepEqual(outcomes.map(x=>x.status),[405,401,503,409,409,409]);
  for(const response of outcomes)assert.equal((await body(response))?.code,undefined);
});
