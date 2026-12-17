// SM1582: the stand-ins and the scenes for t/unit/manager/1582. The test puts the
// Appearance page's own functions where FUNCTIONS is and runs this under node.
var API = '/api';
var els = {};
function el(id, extra) {
  var e = { id: id, hidden: false, disabled: false, title: '', textContent: '', innerHTML: '', files: [], value: '' };
  for (var k in (extra || {})) e[k] = extra[k];
  els[id] = e;
  return e;
}
var document = { getElementById: function (id) { return els[id] || null; } };
var posts = [], said = [], asked = [], loads = 0, cats = 0;
var script = [];            // the answers fetch gives, in order
var confirmAnswer = true;
function fetch(url, opts) {
  posts.push({ url: url, method: (opts || {}).method || 'GET', body: (opts || {}).body });
  var d = script.shift() || { ok: 0, error: 'no answer scripted' };
  return Promise.resolve({ json: function () { return d; } });
}
function FileReader() {}
FileReader.prototype.readAsArrayBuffer = function () { this.onload({ target: { result: 'ZIPBYTES' } }); };
function mgConfirm(msg) { asked.push(msg); return Promise.resolve(confirmAnswer); }
function showStatus(msg, err) { said.push((err ? 'ERR ' : '') + msg); }
function loadAll() { loads++; }
function loadCatalogue() { cats++; }
function escHtml(s) { return String(s); }
var CATALOGUE_ASKED = false;   // the page's own flag, declared beside renderLayoutState
/*FUNCTIONS*/
function flush() { return new Promise(function (r) { setImmediate(r); }); }
var out = {};
function fresh() {
  posts = []; said = []; asked = []; loads = 0; cats = 0; script = []; confirmAnswer = true;
  el('theme-file', { files: [{ name: 'kit.zip' }], value: 'kit.zip' });
}
async function scene(name, fn) {
  fresh();
  await fn();
  for (var i = 0; i < 8; i++) await flush();
  out[name] = { posts: posts, said: said, asked: asked, loads: loads, cats: cats,
    fileValue: els['theme-file'].value };
}
var OFFER = { ok: 0, kind: 'missing-layout', missing: ['studio'], offered: true,
  error: 'Theme targets missing layout(s): studio.',
  install_with: [{ action: 'layout-install', layout: 'studio' }] };
(async function () {
  el('no-layout-note', { hidden: true }); el('theme-upload-btn'); el('upload-layouts'); el('installed');
  await scene('no layout', function () {
    renderLayoutState([]);
    out.noteNone = els['no-layout-note'].hidden; out.btnNone = els['theme-upload-btn'].disabled;
    out.titleNone = els['theme-upload-btn'].title; out.cardNone = els['upload-layouts'].textContent;
    renderLayoutState([]);                         // a reload does not ask for the catalogue again
    renderInstalled([], {});
    out.emptyText = els['installed'].innerHTML;
  });
  await scene('one layout', function () {
    renderLayoutState(['default']);
    out.noteOne = els['no-layout-note'].hidden; out.btnOne = els['theme-upload-btn'].disabled;
    out.cardOne = els['upload-layouts'].textContent;
    renderLayoutState(['default', 'studio']);
    out.cardTwo = els['upload-layouts'].textContent;
  });
  await scene('offer accepted', function () {
    script = [OFFER, { ok: 1 }, { ok: 1, name: 'kit' }];
    uploadTheme();
  });
  await scene('offer declined', function () {
    confirmAnswer = false; script = [OFFER]; uploadTheme();
  });
  await scene('no grant', function () {
    script = [OFFER, { ok: 0, kind: 'forbidden', error: "This action requires the 'manage_layouts' permission." }];
    uploadTheme();
  });
  await scene('theme refused after the layout', function () {
    script = [OFFER, { ok: 1 }, { ok: 0, error: 'Invalid theme.json' }]; uploadTheme();
  });
  await scene('not offered', function () {
    script = [{ ok: 0, kind: 'missing-layout', missing: ['studio'], offered: false,
      error: 'Theme targets missing layout(s): studio. The repository does not offer it; check layouts_repo.' }];
    uploadTheme();
  });
  await scene('repository unread', function () {
    script = [{ ok: 0, kind: 'missing-layout', missing: ['studio'], error: 'Theme targets missing layout(s): studio.' }];
    uploadTheme();
  });
  await scene('plain upload', function () {
    script = [{ ok: 1, name: 'kit' }]; uploadTheme();
  });
  console.log(JSON.stringify(out));
})();
