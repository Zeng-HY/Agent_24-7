"""Exercise the upload entry point without storing or transferring file contents."""
from pathlib import Path
import subprocess


def test_upload_limit_and_message_follow_device_route():
    script = Path(__file__).resolve().parents[1] / "static/files-ui.js"
    subprocess.run(["node", "-e", """
const fs = require('node:fs');
const vm = require('node:vm');
const assert = require('node:assert/strict');
const source = fs.readFileSync(process.argv[1], 'utf8');
const element = {append(){}, after(){}, addEventListener(){}, setAttribute(){}, querySelector(){return element}};
for (const [pathname, limit] of [['/d/device/',64], ['/d/device/files',64], ['/',100], ['/d/',100], ['/other/d/device/',100]]) {
  const messages = [], files = [], queued = new Error('queued');
  const context = {location:{pathname}, ICONS:{}, crypto:require('node:crypto').webcrypto,
    document:{head:element, body:element}, el:()=>element, $:()=>element, icon:()=>'',
    toast:message=>messages.push(message), window:{}};
  vm.runInNewContext(source, context);
  const upload = size => context.window.filesUI.upload([{name:'sample', size}], {
    list:()=>files, changed(){throw queued}
  });
  upload(limit * 1024**2 + 1);
  assert.equal(files.length, 0);
  assert.deepEqual(messages, ['「sample」超过 ' + limit + ' MB，传不了']);
  assert.throws(()=>upload(limit * 1024**2), e=>e===queued);
  assert.equal(files.length, 1);
}
""", str(script)], check=True, encoding="utf-8")
