#!/usr/bin/perl
# n943 (R4, edge 0.17.10): THE SITE-PACKAGE LIST NEEDS manage_domains, NOT manage_config.
#
# loadBackups filled the content, site-package and full-system lists from ONE
# backup-list call, which needs manage_config. An account holding only
# manage_domains was refused it, so its package list stayed at "Loading..." with
# no Download button, although site-backup-download (the button's action) serves
# that account. ruling 312 / SM1525 R2 gave the package rows manage_domains'
# download; the list they hang on was left behind.
#
# site-backup-list answers the site packages and nothing else, gated
# manage_domains and held to the caller's own domains by the refusal the
# download and delete verbs use. The page asks it beside backup-list and shows
# each list from the call that answered it; a list whose call was refused shows
# the server's refusal in its place.
#
# The API half is driven through the real manager API as three accounts. The
# page half runs the page's own script in node against the answers those
# accounts actually got. Against main there is no site-backup-list (unknown
# action) and loadBackups calls backup-list only.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use File::Temp ();
use JSON::PP   ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper     qw(repo_root run_child);
use ManagerSession qw(new_site);
use PageScript ();

my $root = repo_root();
my @ALL  = qw(ui manage_domains manage_users manage_config manage_content);
my $s    = new_site( root => $root );

$s->add_user('boss');    # unconfined: all the grants
$s->grant( 'boss', 'bosses', [@ALL], \@ALL );
$s->add_user('dm');      # manage_domains alone, confined to mine.example.org
$s->grant( 'dm', 'domainfolk', [ 'ui', 'manage_domains' ], \@ALL );
$s->add_user('cfg');     # manage_config alone
$s->grant( 'cfg', 'cfgfolk', [ 'ui', 'manage_config' ], \@ALL );

for my $h (qw(mine other)) {
    my $dir = $s->docroot . "/sites/$h";
    make_path($dir);
    open my $fh, '>', "$dir/index.md" or die $!;
    print {$fh} "# $h\n";
    close $fh;
    my $r = $s->call( 'boss', 'domain-add',
        body => { host => "$h.example.org", content_root => "sites/$h",
            site_url => "https://$h.example.org", site_name => $h } );
    ok( $r->{ok}, "set up $h.example.org" ) or diag( $r->{error} // '' );
}
{
    my $r = $s->call( 'boss', 'domain-set',
        body => { host => 'mine.example.org', key => 'allowed_groups', value => 'domainfolk' } );
    ok( $r->{ok}, 'dm is confined to mine.example.org by its group' ) or diag( $r->{error} // '' );
}
my %pkg;
for my $h (qw(mine other)) {
    my $r = $s->call( 'boss', 'site-backup-create', body => { host => "$h.example.org" } );
    ok( $r->{ok}, "a package of $h.example.org" ) or diag( $r->{error} // '' );
    $pkg{$h} = $r->{name};
}
$s->call( 'boss', 'backup-create', body => { kind => 'content' } );

# --- the API ------------------------------------------------------------------
my $dm_sites = $s->call( 'dm', 'site-backup-list' );
subtest 'a manage_domains-only account is refused backup-list and reads its own packages' => sub {
    my $refused = $s->call( 'dm', 'backup-list' );
    ok( !$refused->{ok}, 'backup-list still needs manage_config' );
    like( $refused->{error} // '', qr/manage_config/, '...and says so' );

    ok( $dm_sites->{ok}, 'site-backup-list answers it' ) or diag( JSON::PP::encode_json($dm_sites) );
    my @names = map { $_->{name} } @{ $dm_sites->{backups} || [] };
    ok( ( grep { $_ eq $pkg{mine} } @names ), 'its own domain\'s package is listed' );
    ok( !( grep { $_ eq $pkg{other} } @names ), 'another domain\'s package is not' );
    is( scalar( grep { ( $_->{scope} // '' ) ne 'site' } @{ $dm_sites->{backups} || [] } ), 0,
        'and nothing that is not a site package' );
};

my $boss_sites = $s->call( 'boss', 'site-backup-list' );
my $boss_all   = $s->call( 'boss', 'backup-list' );
subtest 'an unconfined account sees every package, and backup-list as before' => sub {
    my %n = map { $_->{name} => 1 } @{ $boss_sites->{backups} || [] };
    ok( $n{ $pkg{mine} } && $n{ $pkg{other} }, 'site-backup-list names both domains\' packages' );
    my %a = map { ( $_->{scope} // '' ) => 1 } @{ $boss_all->{backups} || [] };
    ok( $a{site} && $a{content}, 'backup-list still carries the packages and the content backups' )
        or diag( join ',', sort keys %a );
};

my $cfg_sites = $s->call( 'cfg', 'site-backup-list' );
my $cfg_all   = $s->call( 'cfg', 'backup-list' );
subtest 'a manage_config-only account is refused site-backup-list and reads backup-list' => sub {
    ok( !$cfg_sites->{ok}, 'site-backup-list needs manage_domains' );
    like( $cfg_sites->{error} // '', qr/manage_domains/, '...and says so' );
    ok( $cfg_all->{ok}, 'backup-list answers it' );
};

# --- the page, in node, against those answers -------------------------------
my ($node) = grep { -x } map { "$_/node" } split /:/, $ENV{PATH} // '';
($node) = grep { -x } map { "$_/nodejs" } split /:/, $ENV{PATH} // '' unless $node;

SKIP: {
    skip 'node not installed', 1 unless $node;
    my $page = PageScript::page_source("$root/starter/manager/backups.md");
    my $fns  = join "\n", map { PageScript::extract_function( $page, $_ ) }
        qw(escHtml fmtDate fmtSize pkgHost renderPackages renderBackups renderUnfinished
        askList refusedList showBackups loadBackups);

    my $js = JSON::PP->new->canonical;
    my $dom = <<'JS';
function El() { this.textContent = ''; this.innerHTML = 'Loading'; this.hidden = true; }
var els = { 'package-list': new El(), 'content-list': new El(), 'full-list': new El(),
            'unfinished': new El(), 'unfinished-list': new El() };
var document = { getElementById: function (id) { return els[id] || null; } };
var API = '/api', sent = [], replies = {};
function fetch(url) {
  var a = url.replace(/^.*action=/, '');
  sent.push(a);
  return Promise.resolve(mgFakeResp(JSON.parse(JSON.stringify(replies[a]))));
}
function tick() { return new Promise(function (r) { setTimeout(r, 10); }); }
function out(o) { console.log(JSON.stringify(o)); }
function snap(step) {
  out({ step: step, sent: sent.slice(), pkg: els['package-list'].innerHTML,
        content: els['content-list'].innerHTML, full: els['full-list'].innerHTML });
  sent = [];
}
JS
    my $drive = 'var WHO = ' . $js->encode( {
        dm   => { 'backup-list' => $s->call( 'dm', 'backup-list' ),   'site-backup-list' => $dm_sites },
        boss => { 'backup-list' => $boss_all,                         'site-backup-list' => $boss_sites },
        cfg  => { 'backup-list' => $cfg_all,                          'site-backup-list' => $cfg_sites },
    } ) . ";\n" . <<'JS';
(async function () {
  for (var who in WHO) {
    replies = WHO[who];
    loadBackups();
    await tick();
    snap(who);
  }
})();
JS
    my $dir = File::Temp->newdir;
    open my $fh, '>', "$dir/t.js" or die "t.js: $!";
    print {$fh} $dom, PageScript::layout_js(q~mgJson~), PageScript::fake_response_js(), $fns, "\n", $drive;
    close $fh;
    my $run   = run_child( [ $node, "$dir/t.js" ], stderr => 'merge' );
    my @lines = split /\n/, $run->{out};
    my %r     = map { my $o = eval { JSON::PP::decode_json($_) }; $o ? ( $o->{step} => $o ) : () } @lines;
    diag "node said: @lines" unless keys %r == 3;

    subtest 'the manage_domains-only account\'s page shows its packages and the refusal elsewhere' => sub {
        my $p = $r{dm} or return fail('no result');
        like( $p->{pkg}, qr/\Q$pkg{mine}\E/, 'its own package is on the page, with the row\'s Download' );
        like( $p->{pkg}, qr/downloadPackage\(/, '...and the Download button is there' );
        unlike( $p->{pkg}, qr/\Q$pkg{other}\E/, 'another domain\'s package is not' );
        unlike( $p->{pkg}, qr/Loading/, 'the package list is not left at Loading' );
        like( $p->{content}, qr/manage_config/, 'the content list shows the server\'s refusal' );
        like( $p->{full},    qr/manage_config/, 'and so does the full-system list' );
        unlike( $p->{content} . $p->{full}, qr/Loading/, 'neither is left at Loading' );
        is_deeply( [ sort @{ $p->{sent} } ], [qw(backup-list site-backup-list)], 'two reads, one per grant' );
    };
    subtest 'the manage_config account sees all three lists, as before' => sub {
        my $p = $r{boss} or return fail('no result');
        like( $p->{pkg}, qr/\Q$pkg{mine}\E/, 'a package' );
        like( $p->{pkg}, qr/\Q$pkg{other}\E/, 'and the other domain\'s' );
        unlike( $p->{content}, qr/manage_config|Loading/, 'the content list is a list' );
        unlike( $p->{full},    qr/manage_config|Loading/, 'the full-system list is a list' );
    };
    subtest 'an account with manage_config and not manage_domains still sees the packages' => sub {
        my $p = $r{cfg} or return fail('no result');
        like( $p->{pkg}, qr/\Q$pkg{mine}\E/, 'the package list falls back to the instance listing' );
        unlike( $p->{content}, qr/manage_domains|Loading/, 'the content list is a list' );
    };
}

done_testing();
