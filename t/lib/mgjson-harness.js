/* SM1616: the manager's shared JSON helper (window.mgJson, in the manager layout), driven
 * under node with fake fetch responses. argv[2] is a file holding the helper's source,
 * cut out of starter/lazysite/manager/layout.tt by t/unit/manager/1584. Prints one JSON
 * object: for each case, {value} when the helper returned data, {error, status} when it
 * threw. */
'use strict';
const fs = require('fs');
const vm = require('vm');
const sandbox = { window: {}, Error: Error, JSON: JSON };
vm.runInNewContext(fs.readFileSync(process.argv[2], 'utf8'), sandbox);
const mgJson = sandbox.window.mgJson;

function resp(status, type, body, extra) {
  const r = {
    ok: status >= 200 && status < 300, status: status, statusText: '', redirected: false,
    headers: { get: function (k) { return /^content-type$/i.test(k) ? type : null; } },
    text: function () { return Promise.resolve(body); },
    json: function () { throw new Error('a page must not call json() itself'); },
  };
  return Object.assign(r, extra || {});
}

const cases = {
  json_ok:        resp(200, 'application/json', '{"ok":1,"n":3}'),
  json_error:     resp(403, 'application/json; charset=utf-8', '{"ok":0,"error":"no"}'),
  html_504:       resp(504, 'text/html', '<html><body><h1>504 Gateway Time-out</h1></body></html>'),
  html_502:       resp(502, 'text/html', '<html><body>Bad Gateway</body></html>'),
  html_500:       resp(500, 'text/html', '<html>Internal Server Error</html>'),
  empty_200:      resp(200, 'text/plain', ''),
  empty_504:      resp(504, '', ''),
  signin_html:    resp(200, 'text/html', '<form><input type="password" name="p"></form>', { redirected: true }),
  expired_401:    resp(401, 'text/html', '<html>Unauthorized</html>'),
  json_no_ctype:  resp(200, '', '{"ok":1}'),
  json_bad_body:  resp(200, 'application/json', '<html>oops</html>'),
  scalar_noct:    resp(200, "", "true"),
  scalar_text:    resp(200, "text/plain", "5"),
  bom_json:       resp(200, "application/json", "\uFEFF{\"ok\":1}"),
  empty_204:      resp(204, "", ""),
  html_500_pw:    resp(500, "text/html", "<form><input type=\"password\"></form>"),
};

(async function () {
  const out = {};
  for (const k of Object.keys(cases)) {
    try { out[k] = { value: await mgJson(cases[k]) }; }
    catch (e) { out[k] = { error: e.message, status: e.mgStatus }; }
  }
  process.stdout.write(JSON.stringify(out));
})();
