#!/usr/bin/perl
# SM976 R1 (ruled 2026-10-09, "Confined = no instance-wide"): a domain-confined
# caller - a token, MCP grant or cookie manager whose scope binds some domains -
# changes no instance-wide setting. It acts on its own domains only, through the
# actions addressed to a host. The operator, an unbound cookie manager and an
# unbound token or grant (which reach the primary, whose settings these are) are
# unchanged.
#
# Before this, a token scoped to one domain with manage_config rewrote the
# instance's site_name, and confined callers activated the instance theme and
# layout, enabled and configured extensions, rotated the auth secret, wrote the
# connector, handler and schedule registries, deleted layouts, created,
# restored and downloaded whole-instance backups (with the account store), and
# MCP grants did the same through activate_theme/activate_layout without a host,
# install_layout, delete_layout, the handler and schedule tools and create_theme
# with activate. The probe was tmp/q15c-probe.pl.
#
# Every action declared `instance_wide` in Lazysite::ControlApi::Actions is
# called here by every caller that holds its capability on that door; t/lint/218
# holds every mutating action to that list.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use JSON::PP                      qw(encode_json decode_json);
use MIME::Base64                  qw(encode_base64);
use File::Path                    qw(make_path);
use TestHelper                    qw(repo_root run_child);
use ManagerSession                qw(new_site);
use Lazysite::ControlApi::Actions ();

my $root = repo_root();
TestHelper::cannot_run( 'a file the repository ships is missing: ' . "$root/lazysite-manager-api.pl" ) unless -f "$root/lazysite-manager-api.pl";
local $ENV{LAZYSITE_PROCESSOR} = "$root/lazysite-processor.pl";

my @ALL = qw(api ui mcp manage_domains manage_users manage_config manage_content manage_themes
    manage_layouts manage_connectors manage_odoo manage_payments manage_forms manage_data audit_switch purge manage_briefs);
# SM1369 X2 (ruling 71): manage_odoo beside manage_connectors, as the top-up gives it; the
# site's extension index is built as the upgrade builds it, so the doors know Odoo's rows.
my @WORK = grep { !/^(?:api|ui|mcp|manage_users)$/ } @ALL;
my %CHAN = ( cku => 'ui', cks => 'ui', tku => 'api', tks => 'api', mcu => 'mcp', mcs => 'mcp' );

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }

my $s = new_site( root => $root,
    conf => "control_api_enabled: true\nmcp_enabled: true\nlayout: base\ntheme: one\n"
        . "layouts_repo: invalid\nextensions:\n  - extensions/remap.pl\n" );
my $d = $s->docroot;
TestHelper::build_site_index($d);
make_path( "$d/sites/mine", "$d/sites/other" );
spit( "$d/sites/$_/index.md", "# $_\n" ) for qw(mine other);
for my $l (qw(base spare gone)) {
    make_path("$d/lazysite/layouts/$l/themes");
    spit( "$d/lazysite/layouts/$l/layout.tt", "<html>[% content %]</html>\n" );
}
for my $t (qw(one two loose)) {
    make_path("$d/lazysite/layouts/base/themes/$t");
    spit( "$d/lazysite/layouts/base/themes/$t/theme.json",
        qq({"name":"$t","version":"1.0.0","layouts":["base"],"config":{}}) );
}
$s->add_user('op');
$s->grant( 'op', 'g-op', [ 'ui', 'manage_users', @WORK ], \@ALL );
for my $u ( sort keys %CHAN ) {
    $s->add_user( $u, "pw-$u-0123456789" );
    # SM1138: the confined cookie manager also holds manage_users, the cookie gate of the
    # address-profile writes, so that the instance-wide refusal (not the capability one) is what it meets.
    $s->grant( $u, "g-$u", [ $CHAN{$u}, @WORK, ( $u eq q(cks) ? q(manage_users) : () ) ], \@ALL );
}
sub op { my ( $a, $b, $q ) = @_; return $s->call( 'op', $a, ( defined $b ? ( body => $b ) : () ), ( defined $q ? ( query => $q ) : () ) ) }
ok( op( 'domain-add', { host => 'mine.example.org', content_root => 'sites/mine' } )->{ok}, 'setup: mine' );
ok( op( 'domain-add', { host => 'other.example.org', content_root => 'sites/other' } )->{ok}, 'setup: other' );
ok( op( 'domain-set', { host => 'mine.example.org', key => 'allowed_groups', value => 'g-cks, g-tks, g-mcs' } )->{ok},
    'setup: cks, tks and mcs are scoped to mine' );
my $full = op( 'backup-create', {}, 'action=backup-create&scope=full' )->{name} // '';
ok( length $full, 'setup: a full instance backup exists' );
# SM1446 (ruling 248): a full backup is taken in the background; wait until it is listed.
for ( 1 .. 150 ) {
    last if grep { ( $_->{name} // '' ) eq $full } @{ op( 'backup-list', undef, 'action=backup-list' )->{backups} || [] };
    select undef, undef, undef, 0.2;    ## no critic (ProhibitSleepViaSelect)
}

sub uapi {
    my ($p) = @_;
    my $out = run_child( [ $^X, "$root/tools/lazysite-users.pl", '--api', '--docroot', $d ],
        stdin => encode_json($p), stderr => 'inherit' )->{out};
    return eval { decode_json($out) } // {};
}
my %tok = map { $_ => ( uapi( { action => 'token', username => $_ } )->{token} // '' ) } qw(tku tks mcu mcs);

sub api {
    my ( $who, $action, $body, $query ) = @_;
    $query //= "action=$action";
    return $s->call( $who, $action, ( defined $body ? ( body => $body ) : () ), query => $query ) if $who !~ /^tk/;
    my $json = defined $body ? encode_json($body) : undef;
    local %ENV = %ENV;
    delete @ENV{qw(HTTP_X_REMOTE_USER HTTP_X_REMOTE_GROUPS LAZYSITE_AUTH_TRUSTED HTTP_COOKIE HTTP_X_CSRF_TOKEN LAZYSITE_USERS_TOOL)};
    $ENV{DOCUMENT_ROOT}      = $d;
    $ENV{HTTP_AUTHORIZATION} = 'Basic ' . encode_base64( "$who:$tok{$who}", '' );
    $ENV{QUERY_STRING}       = $query;
    $ENV{REQUEST_METHOD}     = defined $json ? 'POST'       : 'GET';
    $ENV{CONTENT_LENGTH}     = defined $json ? length $json : 0;
    my ( $out, $err ) = @{ run_child( [ $^X, "$root/lazysite-manager-api.pl" ],
        stdin => ( $json // '' ) ) }{qw(out err)};
    my ($jb) = $out =~ /\r?\n\r?\n(.*)/s;
    return eval { decode_json( $jb // '' ) } // { _raw => $out, _err => $err };
}

sub mcp {
    my ( $who, $tool, $args ) = @_;
    my $body = encode_json( { jsonrpc => '2.0', id => 1, method => 'tools/call',
            params => { name => $tool, arguments => $args } } );
    local %ENV = %ENV;
    delete @ENV{qw(HTTP_X_REMOTE_USER LAZYSITE_AUTH_TRUSTED HTTP_COOKIE LAZYSITE_USERS_TOOL)};
    $ENV{DOCUMENT_ROOT}      = $d;
    $ENV{REQUEST_METHOD}     = 'POST';
    $ENV{CONTENT_LENGTH}     = length $body;
    $ENV{HTTP_AUTHORIZATION} = "Bearer $who:$tok{$who}";
    my $resp = run_child( [ $^X, "$root/lazysite-mcp.pl" ],
        stdin => $body, stderr => 'inherit' )->{out};
    my ($jb) = $resp =~ /\r?\n\r?\n(.*)/s;
    my $j = eval { decode_json( $jb // '' ) } || {};
    return { ok => 0, error => $j->{error}{message} } if $j->{error};
    my $txt = $j->{result}{content}[0]{text} // '';
    return eval { decode_json($txt) } // { ok => 0, error => $txt };
}

sub refused_iw { my ($r) = @_; return ( !$r->{ok} && ( $r->{error} // '' ) =~ /changes the whole instance/ ) ? 1 : 0 }

# Every instance-wide action, with a call that would do something real.
my %CALL = (
    'config-set'         => [ { key => 'site_name', value => 'Taken' } ],
    'theme-activate'     => [ {}, 'action=theme-activate&theme=two' ],
    'layout-activate'    => [ {}, 'action=layout-activate&layout=spare' ],
    'layouts-repo-set'   => [ { value  => 'probe/repo' } ],
    'layout-install'     => [ { layout => 'x' } ],
    'layouts-install'    => [ { tag    => 'v1' } ],
    'layout-delete'      => [ {}, 'action=layout-delete&layout=gone' ],
    'extension-enable'      => [ { script => 'extensions/remap.pl' } ],
    'extension-disable'     => [ { script => 'extensions/remap.pl' } ],
    'extension-save'        => [ { script => 'extensions/remap.pl', values    => {} } ],
    'extension-action'      => [ { script => 'extensions/remap.pl', action_id => 'none' } ],
    'audit-trail-set'    => [ { state  => 'on',               reason    => 'probe' } ],
    'git-init'           => [ {} ],
    'bad-url-block'      => [ { ip => '192.0.2.7' } ],
    'bad-url-unblock'    => [ { ip => '192.0.2.7' } ],
    # SM1445: a pattern is the instance's key (the blocked-address read refuses a confined caller itself: t/integration/734).
    'bad-url-pattern-add' => [ { pattern => '/probe-scan' } ],
    'rotate-auth-secret' => [ {} ],
    'backup-create'      => [ {} ],
    'backup-restore' => [ {}, 'action=backup-restore&name=lazysite-manual-20260101-000000.tar.gz' ],
    'backup-delete' => [ { name => 'lazysite-manual-20260101-000000.tar.gz' } ],
    'artifact-backups-delete' => [ {}, 'action=artifact-backups-delete&path=lazysite/layouts/base-backup-20260101' ],
    'connector-save' => [ { id => 'probe', connector => { type => 'http', url => 'https://example.invalid/' } } ],
    'connector-secret-set' => [ { id => 'probe', secret => 's' } ],
    'connector-delete'     => [ { id => 'probe' } ],
    'odoo-secret-set'      => [ { secret => 's' } ],
    'odoo-secret-clear'    => [ {} ],
    # SM1513: the read cache and its stock map are the instance's (manage_odoo), so a confined caller is refused both writes.
    'odoo-readcache-purge'         => [ { what => 'all' } ],
    'odoo-readcache-stock-map-set' => [ { map => {} } ],
    # SM1158: the payments extension's key actions are the instance's (declared, mirrored by the helper above).
    'payments-secret-set'   => [ { mode => 'test', kind => 'secret', secret => 'sk_test_probe' } ],
    'payments-secret-clear' => [ { mode => 'test', kind => 'secret' } ],
    # SM1158 S6: the postings select the instance's payments config file, and the hand-off runs for the
    # whole instance (every attempt in its store), so a confined caller is refused both.
    'payments-postings-set' => [ { payment_method_line_id => 1, journal_id => 1 } ],
    'payments-handoff-run'  => [ {} ],
    # SM1480 decision 5: a staff pay link runs through the instance's payments_link_binding.
    'payments-link' => [ { order => 'S00042' } ],
    # SM1587: copying the extension's pay page writes a page to the instance's content.
    'payments-pay-page-copy' => [ {} ],
    # SM1051: handler-save and handler-delete left the list - a handler may carry
    # domain:, and an instance handler (none) is refused to a confined caller in
    # the branch: t/integration/210.
    'schedule-save'   => [ { id => 'probe', handler => 'probe', every => 300 } ],
    'schedule-delete' => [ { id => 'probe' } ],
    'briefs-migrate'  => [ {} ],
    # SM1138: the address profiles are the instance's, and written by the operator (cookie-only).
    'address-profile-set'    => [ { name => 'probe', entries => ['192.0.2.7'] } ],
    'address-profile-delete' => [ { name => 'probe' } ],
    # SM1527: the site's spam keyword list is the instance's (a confined caller sets its form's own).
    'spam-keywords-site-save' => [ { words => ['probe'] } ],
);
TestHelper::mirror_engine();    # SM1369 X2: the declared rows are in the tables too
my %IW = Lazysite::ControlApi::Actions::instance_wide();
is_deeply( [ sort keys %CALL ], [ sort keys %IW ], 'this file calls every instance-wide action' );
my %GATE = %Lazysite::ControlApi::Actions::GATE;
sub door_has { my ( $who, $a ) = @_; return $who =~ /^tk/ ? defined $GATE{$a} : 1 }

my $conf_before = do { open my $fh, '<', "$d/lazysite/lazysite.conf" or die $!; local $/; <$fh> };

# --- the confined callers are refused, and nothing changes ---------------------
for my $who (qw(cks tks)) {
    for my $a ( sort keys %CALL ) {
        next unless door_has( $who, $a );
        my $r = api( $who, $a, @{ $CALL{$a} } );
        ok( refused_iw($r), "$who: $a refused as instance-wide" ) or diag explain $r;
    }
}
my $conf_after = do { open my $fh, '<', "$d/lazysite/lazysite.conf" or die $!; local $/; <$fh> };
is( $conf_after, $conf_before, 'lazysite.conf is unchanged by every refused call' );
ok( -d "$d/lazysite/layouts/gone", 'the layout nobody serves is still installed' );

my %MCP = (
    activate_theme  => { theme  => 'two' },
    activate_layout => { layout => 'spare' },
    install_layout  => { layout => 'x' },
    delete_layout   => { layout => 'gone' },
    odoo_secret_set   => { secret => 's' },    # SM747 E: the key actions' twins
    odoo_secret_clear => {},
    odoo_readcache_purge         => { what => 'all' },    # SM1513
    odoo_readcache_stock_map_set => { map  => {} },
    save_schedule   => { id => 'probe', handler => 'probe', every => 300 },
    delete_schedule => { id => 'probe' },
    add_bad_url_pattern => { pattern => '/probe-scan' },
    set_site_spam_keywords => { words => ['probe'] },    # SM1527
);
my %twin = Lazysite::ControlApi::Actions::mcp_twins();
is_deeply( [ sort keys %MCP ], [ sort map { $twin{$_} } grep { $twin{$_} } keys %IW ],
    'and every MCP twin of one' );
for my $t ( sort keys %MCP ) {
    ok( refused_iw( mcp( 'mcs', $t, $MCP{$t} ) ), "mcs: $t refused as instance-wide" );
}
my $spam = "$d/lazysite/forms/spam-keywords.json";
unlike( -f $spam ? do { open my $fh, "<", $spam or die $!; local $/; <$fh> } : "", qr/probe/, "SM1527: the site spam keyword list is unchanged by the refused calls" );
my $made = mcp( 'mcs', 'create_theme', { layout => 'base', name => 'made', activate => JSON::PP::true } );
ok( refused_iw($made), 'mcs: create_theme with activate refused' );
ok( !-d "$d/lazysite/layouts/base/themes/made", '...before anything was written' );

subtest 'a confined caller still acts on its own domain, through a host' => sub {
    my $r = mcp( 'mcs', 'activate_theme', { theme => 'two', host => 'mine.example.org' } );
    ok( $r->{ok}, 'mcs: activate_theme with its own host' ) or diag explain $r;
    ok( refused_iw( mcp( 'mcs', 'activate_layout', { layout => 'spare' } ) ), '...the same tool without a host is still refused' );
    ok( !refused_iw( mcp( 'mcs', 'activate_theme', { theme => 'two', host => 'other.example.org' } ) ),
        '...another host is the domain rule\'s answer, not this one' );
    ok( mcp( 'mcs', 'create_theme', { layout => 'base', name => 'made2' } )->{ok}, 'mcs: create_theme without activate' );
    ok( mcp( 'mcs', 'copy_theme', { theme => 'two', new_name => 'copied', layout => 'base' } )->{ok}, 'mcs: copy_theme' );
    ok( api( 'cks', 'theme-copy', { new_name => 'copied2', layout => 'base' }, 'action=theme-copy&path=two' )->{ok}, 'cks: theme-copy' );
    ok( api( 'tks', 'regenerate-registries', {} )->{ok}, 'tks: regenerate-registries' );
};

subtest 'a confined manager deletes only its own themes, and sees no instance backup' => sub {
    my $del = api( 'cks', 'theme-delete', {}, 'action=theme-delete&path=loose' );
    ok( !$del->{ok}, 'cks: an operator\'s theme is not its to delete' );
    is( $del->{kind}, 'not-yours', '...for the reason a token is given (SM262)' );
    ok( -d "$d/lazysite/layouts/base/themes/loose", '...and it is still there' );
    my @seen = grep { ( $_->{scope} // '' ) ne 'site' } @{ api( 'cks', 'backup-list' )->{backups} || [] };
    is( scalar @seen, 0, 'cks: backup-list shows no instance backup' );
    ok( refused_iw( api( 'cks', 'backup-download', undef, "action=backup-download&name=$full" ) ),
        'cks: backup-download of the full backup refused' );
    my @op_seen = grep { ( $_->{scope} // '' ) ne 'site' } @{ api( 'cku', 'backup-list' )->{backups} || [] };
    ok( scalar @op_seen, 'cku (unbound): the instance backups are listed' );
};

# --- the unconfined callers are unchanged ----------------------------------------
# Not refused as instance-wide: what each call then does is its own business.
for my $who (qw(op cku tku)) {
    for my $a ( sort grep { $_ ne 'rotate-auth-secret' } keys %CALL ) {
        next unless door_has( $who, $a );
        ok( !refused_iw( api( $who, $a, @{ $CALL{$a} } ) ), "$who: $a is not refused as instance-wide" );
    }
}
my $tc = api( 'tku', 'config-set', { key => 'site_name', value => 'Unbound' } );
ok( $tc->{ok}, 'tku: config-set writes the instance' ) or diag explain $tc;
for my $t ( sort keys %MCP ) {
    ok( !refused_iw( mcp( 'mcu', $t, $MCP{$t} ) ), "mcu: $t is not refused as instance-wide" );
}
ok( !refused_iw( api( 'cku', 'backup-download', undef, "action=backup-download&name=$full" ) ),
    'cku: backup-download is not refused' );

# SM704's manual block never ran: the branch called block() and the script did
# not import it, so every call died ("Undefined subroutine &main::block") and
# answered nothing. Found by this file's probe.
my $blk = api( 'op', 'bad-url-block', { ip => '192.0.2.9' } );
ok( $blk->{ok}, 'op: bad-url-block blocks an address by hand' ) or diag explain $blk;
ok( exists( ( api( q(op), q(bad-url-blocks) )->{blocks} || {} )->{q(192.0.2.9)} ),
    '...and the address is listed' );
ok( api( 'op', 'rotate-auth-secret', {} )->{ok}, 'op: rotate-auth-secret' );

done_testing();
