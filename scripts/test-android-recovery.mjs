// Only disposable emulators. No credentials, financial payloads or raw app logs
// are printed. APK must be the debug recovery_probe_app.dart target.
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {existsSync} from 'node:fs';
import {resolve} from 'node:path';
import {waitForCheckpoint} from './native-checkpoint.mjs';
const [serial,apkArgument,mode='all']=process.argv.slice(2);
// all (default, CI): the backend phases only, unchanged. p1: P1 only, no
// backend needed; run explicitly, it is not on the default path.
// p1-control: P1 only against a build whose storage resets on error; the
// verify phase must fail, proving the phases can see the defect.
assert.ok(['all','p1','p1-control'].includes(mode),'Unknown mode.');
assert.match(serial||'',/^emulator-\d+$/,'Select a disposable Android emulator serial.');
const apk=resolve(apkArgument||'mobile/build/app/outputs/flutter-apk/app-debug.apk');
assert.ok(existsSync(apk),'Build the debug recovery probe APK first.');
const packageId='com.oweloop.oweloop';
function adb(args){const result=spawnSync('adb',['-s',serial,...args],{encoding:'utf8',timeout:30000,maxBuffer:8*1024*1024});assert.equal(result.status,0,`ADB step failed: ${args[0]}`);return result.stdout;}
assert.equal(adb(['shell','getprop','ro.kernel.qemu']).trim(),'1','Physical devices are refused.');
adb(['install','-r',apk]);
// P1 (DRAFT until a reported run is accepted; p1 and p1-control modes only,
// never the default all path): make the seeded record's ciphertext
// undecryptable while the app is stopped, then check it was left in place.
const securePrefs='shared_prefs/FlutterSecureStorage.xml';
const p1Key='oweloop.financial_operations.v1.p1-probe-account-a';
function readPrefs(){return adb(['shell','run-as',packageId,'cat',securePrefs]);}
function corruptP1Record(){
  adb(['shell','am','force-stop',packageId]);
  const xml=readPrefs();
  const pattern=new RegExp(`(<string name="[^"]*_${p1Key.replaceAll('.','\\.')}">)([^<]+)(</string>)`);
  const match=xml.match(pattern);
  assert.ok(match,'P1 record not found after seeding.');
  const value=match[2];
  // Flip one base64 letter in the middle: the GCM tag check then fails.
  let at=Math.floor(value.length/2); while(at<value.length&&!/[A-Za-z0-9]/.test(value[at])) at++;
  assert.ok(at<value.length,'P1 record has no base64 text.');
  const flipped=value.slice(0,at)+(value[at]==='A'?'B':'A')+value.slice(at+1);
  const result=spawnSync('adb',['-s',serial,'shell',`run-as ${packageId} sh -c 'cat > ${securePrefs}'`],{input:xml.replace(match[0],match[1]+flipped+match[3]),encoding:'utf8',timeout:30000});
  assert.equal(result.status,0,'ADB step failed: corrupt');
  assert.ok(readPrefs().includes(match[1]+flipped+match[3]),'P1 corruption did not persist.');
  return match[1]+flipped+match[3];
}
async function runP1(){
  adb(['shell','pm','clear',packageId]);
  await runPhase('p1-seed','PASS:p1-seed');
  const corrupted=corruptP1Record();
  if(mode==='p1-control'){
    await assert.rejects(runPhase('p1-verify','PASS:p1-verify'),/FAIL:p1_(sent|loaded_empty|record_deleted|canary_lost)\b/,'Control build did not show the defect.');
    assert.ok(!readPrefs().includes(corrupted),'Control build kept the record.');
    console.log('PASS: P1 control build loses the undecryptable record, as expected.');
    return;
  }
  await runPhase('p1-verify','PASS:p1-verify');
  assert.ok(readPrefs().includes(corrupted),'Undecryptable record was not kept byte for byte.');
  console.log('PASS: P1 undecryptable recovery record fails closed and stays on disk.');
}
async function runPhase(phase,expected){
  adb(['shell','am','force-stop',packageId]);
  adb(['shell','run-as',packageId,'sh','-c',`"mkdir -p files; printf '%s' '${phase}' > files/oweloop-probe-phase"`]);
  adb(['logcat','-c']);
  adb(['shell','am','start','-n',`${packageId}/.MainActivity`]);
  await waitForCheckpoint(()=>adb(['logcat','-d','-s','flutter']),phase,expected);
  console.log(`PASS: ${phase}`);
}
try {
  if(mode!=='all'){await runP1();} else {
  await runPhase('before','WAIT:before');
  await runPhase('resume-before','PASS:resume-before');
  await runPhase('after','WAIT:after');
  await runPhase('resume-after','PASS:resume-after');
  await runPhase('draft','WAIT:draft');
  await runPhase('resume-draft','PASS:resume-draft');
  console.log('PASS: real Android process termination, secure-store reload and same-ID before/after-commit recovery.');
  }
} finally {adb(['shell','am','force-stop',packageId]);}
