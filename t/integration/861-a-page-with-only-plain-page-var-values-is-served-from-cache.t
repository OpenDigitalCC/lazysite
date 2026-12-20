#!/usr/bin/perl
# SM1598: a page whose `tt_page_var:` block holds only plain values asked nothing of any
# file, so its render wrote no dependency record, and the cache-hit path took the missing
# record as unproven: the page was rendered again on every request. A render that asked
# for nothing now writes an EMPTY record, which deps_fresh answers as fresh.
#
# One worker (handle_one_request, as the pool runs it). WHAT IS COUNTED is renders: every
# call of process_md, by a wrapper installed after the processor loads; plus the record
# itself. A cache that serves a stale page fails the value assertions, one that never
# serves fails the render counts, so each case can fail both ways.
#
# The cases that must stay as they were are here with the new one: an include and a json:
# source invalidate the page when their file changes; a json: file that is not there yet
# is asked for every request until it exists (nothing was read, but something was asked);
# a url: source is never served from cache; a ${VAR} value is the request's; a page that
# stops declaring has its record removed; a gated page is never cached.
use strict;
use warnings;
use Test::More;
use Time::HiRes ();
use FindBin;
use lib "$FindBin::Bin/../lib";
use File::Path     qw(make_path);
use File::Basename qw(dirname);
use JSON::PP ();
use TestHelper qw(setup_test_site site_tempdir repo_root index_extensions);

my $root    = repo_root();
my $docroot = site_tempdir();
setup_test_site($docroot);

# An extension that declares a page source, `probe:`, whose answer is a plain string and
# records nothing: the one kind of source that leaves no trace in the record but the ask.
{
    my $base = dirname($docroot);
    make_path("$base/extensions/probe/lib/ProbeSrc");
    my $json = JSON::PP->new->canonical->encode( {
            id => 'probe', name => 'Probe', contract => 1,
            owns => { hooks => { page_sources => [ { prefix => 'probe', resolve => 'ProbeSrc::Sources::plain', read_only => 1 }, { prefix => 'flaky', resolve => 'ProbeSrc::Sources::flaky', read_only => 1 } ] } } } );
    $json =~ s/'/'\\''/g;
    open my $fh, '>', "$base/extensions/probe.pl" or die $!;
    print {$fh} "#!/usr/bin/perl\nprint q'$json' if \@ARGV && \$ARGV[0] eq '--describe';\nexit 0;\n";
    close $fh;
    chmod 0755, "$base/extensions/probe.pl" or die $!;
    open my $pm, '>', "$base/extensions/probe/lib/ProbeSrc/Sources.pm" or die $!;
    print {$pm} "package ProbeSrc::Sources;\nuse strict; use warnings;\nsub plain { my (\$spec) = \@_; return ( \"probe-says-\$spec\" ) }\nsub flaky { my (\$spec, \$ctx) = \@_; return ( undef, 'down', failed => 1 ) if -e \"\$ctx->{docroot}/flaky.down\"; return ( 'good-data' ) }\n1;\n";
    close $pm;
    open my $cf, '>>', "$docroot/lazysite/lazysite.conf" or die $!;
    print {$cf} "extensions:\n  - extensions/probe.pl\n";
    close $cf;
    my $r = index_extensions($docroot);
    die 'probe not indexed' unless $r->{ok} && grep { $_ eq 'probe' } @{ $r->{indexed} };
}

delete @ENV{qw(HTTP_X_REMOTE_USER HTTP_X_REMOTE_GROUPS LAZYSITE_AUTH_TRUSTED)};
local $ENV{DOCUMENT_ROOT}  = $docroot;
local $ENV{REQUEST_METHOD} = 'GET';
local $ENV{QUERY_STRING}   = '';
local $ENV{REDIRECT_URL}   = '/__load__';

sub put   { my ( $p, $c ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $c; close $fh }
sub slurp { open my $fh, '<', $_[0] or die "$_[0]: $!"; local $/; return scalar <$fh> }

sub capture {
    my ($code) = @_;
    my $out = "$docroot/out.$$";
    open my $so, '>&', \*STDOUT    or die;
    open my $se, '>&', \*STDERR    or die;
    open STDOUT, '>',  $out        or die;
    open STDERR, '>',  '/dev/null' or die;
    $code->();
    open STDOUT, '>&', $so or die;
    open STDERR, '>&', $se or die;
    open my $fh, '<', $out or die;
    local $/;
    return scalar(<$fh>) // '';
}

capture( sub { do "$root/lazysite-processor.pl"; die $@ if $@ } );

{
    no warnings 'redefine';
    my $orig = \&main::process_md;
    *main::process_md = sub { $main::RENDERS_SEEN++; $orig->(@_) };
    *main::fetch_url  = sub { $main::FETCHES_SEEN++; return 'fetched' };
}

sub request { local $ENV{REDIRECT_URL} = $_[0]; capture( sub { main::handle_one_request() } ) }
sub renders { no warnings 'once'; return $main::RENDERS_SEEN // 0 }
sub renders_during { my ($code) = @_; my $b = renders(); $code->(); return renders() - $b }
sub last_modified  { my ($r) = @_; return $r =~ /^Last-Modified:\s*(.+?)\s*$/mi ? $1 : '(none)' }
sub deps_file {
    my ($base) = @_;
    return "$docroot/lazysite/cache/ct/$base.deps";
}

# A page (and its html, deps) stamped in the last second can look the same as its own
# edit; give each write its own second.
sub later { sleep 1 }

# --- 1. plain values: rendered once, then served from the cache --------------------

subtest 'T1 a plain tt_page_var page is rendered once and then served from cache' => sub {
    put( "$docroot/plain.md", "---\ntitle: Plain\ntt_page_var:\n  colour: green\n  size: large\n---\nColour:[% colour %]:\n" );
    my $first;
    is( renders_during( sub { $first = request('/plain') } ), 1, 'the first request renders' );
    like( $first, qr/Colour:\s*green:/, 'with the values' );
    ok( -e deps_file('plain'), 'and writes a record' );
    is( -s deps_file('plain'), 0, 'which is empty: it read nothing, and says so' );
    sleep 1;
    my $second;
    is( renders_during( sub { $second = request('/plain') for 1 .. 5 } ), 0, 'five more requests render 0 times' );
    is( last_modified($second), last_modified($first), 'Last-Modified is the cached render\'s own, not the request\'s' );
    like( $second, qr/Colour:\s*green:/, 'and the page is the same' );
};

# --- 2. an edit to the page re-renders it ------------------------------------------

subtest 'T2 editing the page re-renders it' => sub {
    later();
    put( "$docroot/plain.md", "---\ntitle: Plain\ntt_page_var:\n  colour: blue\n  size: large\n---\nColour:[% colour %]:\n" );
    my $r;
    is( renders_during( sub { $r = request('/plain') } ), 1, 'the next request renders' );
    like( $r, qr/Colour:\s*blue:/, 'and serves the edit' );
    is( renders_during( sub { request('/plain') } ), 0, 'and then holds it' );
};

# --- 3. a block that gains a json: source records it ---------------------------------

subtest 'T3 a block that gains a json: source records it and is invalidated by the file' => sub {
    later();
    put( "$docroot/d.json", '{"n":"one"}' );
    put( "$docroot/plain.md", "---\ntitle: Plain\ntt_page_var:\n  colour: blue\n  d: json:/d.json\n---\nN:[% d.n %]:\n" );
    like( request('/plain'), qr/N:\s*one:/, 'the page reads the file' );
    like( slurp( deps_file('plain') ), qr{/d\.json\n}, 'the record names it' );
    is( renders_during( sub { request('/plain') } ), 0, 'held while the file is as it was' );
    later();
    put( "$docroot/d.json", '{"n":"two"}' );
    my $r;
    is( renders_during( sub { $r = request('/plain') } ), 1, 'the file changed: rendered again' );
    like( $r, qr/N:\s*two:/, 'with the new data' );
};

# --- 4. a source asked for and not found is asked for until it exists -----------------

subtest 'T4 a json: file that is not there yet is not cached as "nothing read"' => sub {
    later();
    put( "$docroot/late.md", "---\ntitle: Late\ntt_page_var:\n  d: json:/later.json\n---\nN:[% d.n %]:\n" );
    is( renders_during( sub { request('/late') for 1 .. 3 } ), 3, 'three requests render three times: it asked, and found nothing' );
    ok( !-e deps_file('late'), 'and no record says the page has no sources' );
    put( "$docroot/later.json", '{"n":"arrived"}' );
    my $r;
    renders_during( sub { $r = request('/late') } );
    like( $r, qr/N:\s*arrived:/, 'the file appears: the very next request has it' );
    is( renders_during( sub { request('/late') } ), 0, 'and then it is held' );
};

# --- 5. an include still lands in the record and invalidates the page -----------------

subtest 'T5 an include is recorded and invalidates; a missing one is asked for again' => sub {
    later();
    put( "$docroot/part.md", "PART-ONE\n" );
    put( "$docroot/inc.md", "---\ntitle: Inc\ntt_page_var:\n  colour: red\n---\n::: include\n/part.md\n:::\n" );
    like( request('/inc'), qr/PART-ONE/, 'the include is rendered' );
    like( slurp( deps_file('inc') ), qr{/part\.md\n}, 'and recorded' );
    is( renders_during( sub { request('/inc') } ), 0, 'held' );
    later();
    put( "$docroot/part.md", "PART-TWO\n" );
    my $r;
    is( renders_during( sub { $r = request('/inc') } ), 1, 'the partial changed: rendered again' );
    like( $r, qr/PART-TWO/, 'with the new partial' );

    put( "$docroot/gone.md", "---\ntitle: Gone\ntt_page_var:\n  colour: red\n---\n::: include\n/not-yet.md\n:::\nTAIL\n" );
    is( renders_during( sub { request('/gone') for 1 .. 2 } ), 2, 'an include that is missing: rendered each time' );
    ok( !-e deps_file('gone'), 'no record' );
};

# --- 6. url: is never served from cache ------------------------------------------------

subtest 'T6 a url: source writes ! and is rendered every request' => sub {
    put( "$docroot/remote.md", "---\ntitle: Remote\ntt_page_var:\n  r: url:http://example.invalid/x\n---\nR:[% r %]:\n" );
    is( renders_during( sub { request('/remote') for 1 .. 3 } ), 3, 'three requests, three renders' );
    like( slurp( deps_file('remote') ), qr/\A!\n/, 'the record is the live marker' );
};

# --- 7. a ${VAR} value belongs to the request --------------------------------------------

subtest 'T7 a value that names a ${VAR} is not held as a page with no sources' => sub {
    put( "$docroot/envy.md", "---\ntitle: Envy\ntt_page_var:\n  here: \${REQUEST_URI}\n---\nHere:[% here %]:\n" );
    is( renders_during( sub { request('/envy') for 1 .. 3 } ), 3, 'rendered each time' );
    ok( !-e deps_file('envy'), 'with no record' );
};

# --- 8. a page that stops declaring has its record removed -----------------------------

subtest 'T8 a page that stops declaring sources has its record removed' => sub {
    later();
    put( "$docroot/plain.md", "---\ntitle: Plain\n---\nNo block now.\n" );
    request('/plain');
    ok( !-e deps_file('plain'), 'the record is gone' );
    is( renders_during( sub { request('/plain') } ), 0, 'and the page is still held' );
};

# --- 9. a page for one viewer is not cached ------------------------------------------------

# A gated, payment-gated, per-viewer, preview or draft render is $protected and never reaches
# write_deps. A signed-in viewer's render of an UNGATED page, a nocache render and a query render
# do reach it and leave an empty record: harmless, because the record says only that the page
# declares no sources, and those renders' HTML is not written.
subtest 'T9 a gated page with plain values is never cached and writes no record' => sub {
    put( "$docroot/mine.md", "---\ntitle: Mine\nauth: required\ntt_page_var:\n  colour: green\n---\nWho:[% auth_user %]:\n" );
    local $ENV{HTTP_X_REMOTE_USER} = 'alice';
    local $ENV{LAZYSITE_AUTH_TRUSTED} = 1;
    my $a = request('/mine');
    ok( !-e "$docroot/mine.html", 'no cached copy beside the page' );
    ok( !-e deps_file('mine'), 'and no record' );
    my $n = renders_during( sub { request('/mine') for 1 .. 2 } );
    is( $n, 2, 'each request renders' );
    local $ENV{HTTP_X_REMOTE_USER} = 'bob';
    my $b = request('/mine');
    unlike( $b, qr/alice/, 'and one visitor\'s page is never the next one\'s' );
};

# --- 10. a source in lazysite.conf belongs to every page --------------------------------------

my $BASE_CONF = slurp("$docroot/lazysite/lazysite.conf");
sub conf_with { later(); put( "$docroot/lazysite/lazysite.conf", $BASE_CONF . join( '', map {"$_\n"} @_ ) ); return }

subtest 'T10 a json: site var in the conf is recorded for a plain tt_page_var page' => sub {
    put( "$docroot/site.json", '{"n":"site-one"}' );
    conf_with('site_data: json:/site.json');
    put( "$docroot/sv.md", "---\ntitle: SV\ntt_page_var:\n  colour: green\n---\nS:[% site_data.n %]:\n" );
    like( request('/sv'), qr/S:\s*site-one:/, 'the page shows the site var' );
    like( slurp( deps_file('sv') ), qr{/site\.json\n}, 'and its record names the conf\'s file' );
    is( renders_during( sub { request('/sv') } ), 0, 'held while the file is as it was' );
    later();
    put( "$docroot/site.json", '{"n":"site-two"}' );
    my $r;
    is( renders_during( sub { $r = request('/sv') } ), 1, 'the file changed: rendered again' );
    like( $r, qr/S:\s*site-two:/, 'the page is not served stale' );
};

subtest 'T11 a url: site var in the conf keeps a plain tt_page_var page live' => sub {
    conf_with('site_remote: url:http://example.invalid/r');
    put( "$docroot/svu.md", "---\ntitle: SVU\ntt_page_var:\n  colour: green\n---\nR:[% site_remote %]:\n" );
    is( renders_during( sub { request('/svu') for 1 .. 3 } ), 3, 'rendered every request' );
    like( slurp( deps_file('svu') ), qr/\A!\n/, 'the record is the live marker' );
};

# --- 11. every kind of source that can answer nothing is asked for again -------------------

subtest 'T12 a scan that matches nothing and records nothing is asked again' => sub {
    conf_with();
    put( "$docroot/sc.md", "---\ntitle: SC\ntt_page_var:\n  l: scan:/nowhere/**/*.md\n---\nL\n" );
    is( renders_during( sub { request('/sc') for 1 .. 3 } ), 3, 'three requests, three renders' );
    ok( !-e deps_file('sc'), 'and no record' );
};

subtest 'T13 a db: binding with the data extension off is asked again' => sub {
    put( "$docroot/dbp.md", "---\ntitle: DBP\ntt_page_var:\n  rows: db:items\n---\nD\n" );
    is( renders_during( sub { request('/dbp') for 1 .. 3 } ), 3, 'three requests, three renders' );
    ok( !-e deps_file('dbp'), 'and no record' );
};

subtest 'T14 a schedule: binding with the data extension off is asked again' => sub {
    put( "$docroot/scp.md", "---\ntitle: SCP\ntt_page_var:\n  hours: schedule:opening\n---\nH\n" );
    is( renders_during( sub { request('/scp') for 1 .. 3 } ), 3, 'three requests, three renders' );
    ok( !-e deps_file('scp'), 'and no record' );
};

subtest 'T15 a source an extension declares is asked again, whatever it records' => sub {
    put( "$docroot/hk.md", "---\ntitle: HK\ntt_page_var:\n  v: probe:abc\n---\nV:[% v %]:\n" );
    my $r;
    is( renders_during( sub { $r = request('/hk') for 1 .. 3 } ), 3, 'three requests, three renders' );
    like( $r, qr/probe-says-abc/, 'the source answered' );
    ok( !-e deps_file('hk'), 'and no record' );
};

# --- 12. a failed read of a site var does not replace a good copy ---------------------------------

subtest 'T16 a site var whose source fails leaves the good copy in place' => sub {
    conf_with('site_flaky: flaky:x');
    put( "$docroot/kp.md", "---\ntitle: KP\ntt_page_var:\n  colour: green\n---\nK:[% site_flaky %]:\n" );
    like( request('/kp'), qr/K:\s*good-data:/, 'the page renders with the site var' );
    my $before = slurp("$docroot/kp.html");
    like( $before, qr/good-data/, 'and the good copy is kept beside the page' );
    my $mtime = ( stat "$docroot/kp.html" )[9];
    later();
    put( "$docroot/flaky.down", "1\n" );
    my $r = request('/kp');
    like( $r, qr/good-data/, 'the source is down: the visitor is served the good copy' );
    is( slurp("$docroot/kp.html"), $before, 'and the copy on disk is as it was' );
    is( ( stat "$docroot/kp.html" )[9], $mtime, 'with its time too' );
    unlink "$docroot/flaky.down";
};

done_testing;
