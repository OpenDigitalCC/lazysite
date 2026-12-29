#!/usr/bin/perl
# SM1686: THE CONFIG PAGE SHOWS THE PUBLIC SWITCH BESIDE THE OTHER DOOR SWITCHES AND ITS
# FOUR LIMITS BESIDE IT, and says which half is missing.
#
# Driven in node through the page's own code (PageScript extracts the functions, the way
# t/unit/manager/2678 does), with a stand-in document:
#
#   - the switch is a toggle in a card headed "Services:", after the MCP connector's
#     and before the Manager theme card, carrying true (on) or false (off);
#   - the four limits are fields of their own in the same card, each with the default the
#     engine uses as its placeholder;
#   - the switch's note says in one sentence what turning it on does;
#   - when the switch is on and no extension that offers public tools is on (or the
#     reverse), the page says which half is missing, and names an extension only as
#     config-read declared it: neither the page nor Config.pm names a particular one
#     (ruling 370);
#   - a limit saved empty is sent as empty (the key is cleared to the default).
use strict;
use warnings;
use Test::More;
use File::Temp ();
use JSON::PP ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root);
use PageScript ();

my $root = repo_root();
chomp( my $node = `sh -c 'command -v node || command -v nodejs' 2>/dev/null` );
ok( length $node && -x $node, 'node is installed' ) or do { done_testing(); exit };

my $dir    = File::Temp->newdir;
my $config = PageScript::page_source("$root/starter/manager/config.md");
my ($schema) = $config =~ /(var SITE_SCHEMA = \[.*?\n\];)/s or die 'no SITE_SCHEMA in config.md';

my $js = join "\n",
    PageScript::profile_picker_js(),
    $schema,
    'var availableLayouts = null; var SERVICE_PRESETS = {}; var location = { protocol: "https:", host: "x" };',
    'var publicOffer = null;',
    PageScript::extract_function( $config, 'esc' ),
    PageScript::extract_function( $config, 'renderSiteForm' ),
    PageScript::extract_function( $config, 'publicHalfText' ),
    'var API = "/api";';

my $test = <<'JS';
function out(o) { console.log(JSON.stringify(o)); }
var keys = SITE_SCHEMA.map(function(f) { return f.key; });
var i = function(k) { return keys.indexOf(k); };
var sw = SITE_SCHEMA[i('mcp_public')] || {};
var LIM = ['mcp_public_write_per_address_hour', 'mcp_public_write_per_hour',
           'mcp_public_read_per_address_hour', 'mcp_public_read_per_hour'];
var html = renderSiteForm({ mcp_public: 'true', mcp_public_read_per_hour: '55' });
var htmlOff = renderSiteForm({});
function hidden(h, k) { var m = new RegExp('<input type="hidden" name="' + k + '"[^>]*value="([^"]*)"').exec(h); return m ? m[1] : null; }
function textOf(h, k) { var m = new RegExp('<input type="text" name="' + k + '" value="([^"]*)"([^>]*)>').exec(h); return m ? { value: m[1], rest: m[2] } : null; }
out({
  hasSwitch: i('mcp_public') >= 0,
  type: sw.type, on: sw.on, off: sw.off, group: sw.group, note: sw.note,
  afterMcp: i('mcp_public') > i('mcp_enabled'),
  afterAllDoors: i('mcp_public') > i('token_exchange_enabled'),
  beforeStyle: i('mcp_public') < i('manager_style'),
  limitsFollow: LIM.every(function(k, n) { return i(k) === i('mcp_public') + 1 + n; }),
  limitGroups: LIM.map(function(k) { return (SITE_SCHEMA[i(k)] || {}).group; }),
  limitDefaults: LIM.map(function(k) { return (SITE_SCHEMA[i(k)] || {}).placeholder; }),
  limitNotes: LIM.map(function(k) { return (SITE_SCHEMA[i(k)] || {}).note; }),
  hiddenOn: hidden(html, 'mcp_public'), hiddenOff: hidden(htmlOff, 'mcp_public'),
  checkedOn: /<input type="checkbox" class="mg-toggle" checked onchange="var h=document.getElementById\('cfg-mcp_public'\)/.test(html),
  checkedOff: /<input type="checkbox" class="mg-toggle" onchange="var h=document.getElementById\('cfg-mcp_public'\)/.test(htmlOff),
  limitValue: textOf(html, 'mcp_public_read_per_hour'),
  limitEmpty: textOf(html, 'mcp_public_write_per_hour'),
  halfAnchor: /id="cfg-public-half"/.test(html),
  half: {
    onNone:  publicHalfText('true',  { on: [], off: [] }),
    onOff:   publicHalfText('true',  { on: [], off: ['Alpha tools', 'Beta tools'] }),
    onOn:    publicHalfText('true',  { on: ['Alpha tools'], off: [] }),
    offOn:   publicHalfText('false', { on: ['Alpha tools', 'Gamma'], off: [] }),
    offNone: publicHalfText('false', { on: [], off: ['Alpha tools'] }),
    noOffer: publicHalfText('true',  null),
  }
});
JS

open my $fh, '>', "$dir/p.js" or die $!;
print {$fh} "$js\n$test\n";
close $fh;
my $raw = `\Q$node\E \Q$dir/p.js\E 2>&1`;
my $r   = eval { JSON::PP::decode_json($raw) };
ok( $r, 'the page script runs' ) or do { diag $raw; done_testing(); exit };

ok( $r->{hasSwitch}, 'the Config page has mcp_public' ) or do { done_testing(); exit };
is( $r->{type}, 'toggle', 'it is a toggle, as the other door switches are' );
is( $r->{on},   'true',   'on writes true' );
is( $r->{off},  'false',  'off writes false' );
like( $r->{group}, qr/\AServices:/, 'it sits in a Services card' );
ok( $r->{afterMcp},      'after the MCP connector' );
ok( $r->{afterAllDoors}, 'after the five door switches' );
ok( $r->{beforeStyle},   'and before the Manager theme card' );
ok( $r->{limitsFollow},  'the four limits follow it, in the order write per address, write, read per address, read' );
is_deeply( $r->{limitGroups}, [ ( $r->{group} ) x 4 ], 'in the same card' );
is_deeply( $r->{limitDefaults}, [ 10, 200, 120, 2000 ], 'each shows the default the engine uses' );
like( $r->{note}, qr/callers with no account may list and call the tools extensions declare public, counted by the hour for each address and for the site/,
    'the switch says in one sentence what turning it on does' );
unlike( $r->{note}, qr/\.\s+\S.*\./, 'and it is one sentence' );
for my $n ( @{ $r->{limitNotes} } ) {
    like( $n, qr/1 to 100000/, 'a limit says what it takes' );
}
is( $r->{hiddenOn},  'true',  'a site with the switch on carries true' );
is( $r->{hiddenOff}, 'false', 'a site that never set it carries false' );
ok( $r->{checkedOn},   'on shows the toggle checked' );
ok( $r->{checkedOff},  'and absent shows it unchecked' );
is( $r->{limitValue}{value}, '55', 'a limit shows its set value' );
is( $r->{limitEmpty}{value}, '',   'and an unset one shows empty, so saving it leaves the default' );
ok( $r->{halfAnchor}, 'the page has a place for the missing-half sentence' );

my $h = $r->{half};
like( $h->{onNone}, qr/no installed extension offers public tools/i, 'switch on, no extension offers any: says so' );
like( $h->{onOff}, qr/no extension that offers public tools is on/i, 'switch on, those that offer them are off: says so' );
like( $h->{onOff},  qr/Alpha tools, Beta tools/, 'switch on, extensions that offer them are off: names them as declared' );
like( $h->{onOff},  qr/Extensions page/, 'and says where to turn them on' );
is( $h->{onOn}, '', 'switch on and an extension on: nothing is missing' );
like( $h->{offOn},  qr/Alpha tools, Gamma/, 'switch off, extensions on: names them' );
like( $h->{offOn},  qr/switch is off/, 'and says the switch is the missing half' );
is( $h->{offNone}, '', 'switch off and no extension on: nothing is missing' );
is( $h->{noOffer}, '', 'no offer read: says nothing rather than guess' );
like( $config, qr/el\.textContent = publicHalfText\(/, 'the sentence is put on the page as text, so a declared name is never markup' );

# Ruling 370: core names no extension.
my $cfgpm = do { open my $f, '<', "$root/lib/Lazysite/Manager/Config.pm" or die $!; local $/; <$f> };
my $decl  = do { open my $f, '<', "$root/lib/Lazysite/Extensions/Declared.pm" or die $!; local $/; <$f> };
unlike( $config, qr/publictools/i, 'the Config page does not name the public tools extension' );
unlike( $cfgpm,  qr/publictools/i, 'Config.pm does not name it' );
unlike( $decl,   qr/publictools/i, 'nor does the declaration reader' );

done_testing();
