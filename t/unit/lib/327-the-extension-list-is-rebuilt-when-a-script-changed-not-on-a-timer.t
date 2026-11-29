#!/usr/bin/perl
# SM1520 option A: the extension list is kept while its fingerprint holds, with
# no age limit, and `_enabled` is read from lazysite.conf on every call.
#
# The list was rebuilt whenever the cache file was more than 60 seconds old: the
# first whoami after a quiet minute ran `perl X.pl --describe` for every
# extension, one after another. The fingerprint already says when a script
# changed, so the timer only added the rebuild. This counts the --describe runs.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use JSON::PP ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(site_tempdir);
use Lazysite::Manager::Extensions qw(action_extension_list);
use Lazysite::Manager::Describe   qw(site_capabilities);

sub put { my ( $p, $c ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $c; close $fh; return }

my $d = site_tempdir();
make_path("$d/lazysite");
make_path("$d/../extensions");
my $count = "$d/../n327-describe-count-$$.log";

sub widget {
    my ($provides) = @_;
    put( "$d/../extensions/widget.pl", <<"EXTENSION" );
#!/usr/bin/perl
use strict; use warnings; use JSON::PP qw(encode_json);
if ( grep { \$_ eq '--describe' } \@ARGV ) {
    open my \$c, '>>', '$count' or die; print {\$c} "x\\n"; close \$c;
    print encode_json({ id => 'widget', name => 'Widget', description => 'x',
        version => '1.0', config_file => '', config_schema => [],
        provides => [ '$provides' ] });
}
EXTENSION
    return;
}

sub runs {
    return 0 unless -e $count;
    open my $fh, '<', $count or die;
    my @l = <$fh>;
    close $fh;
    return scalar @l;
}

sub reset_runs { unlink $count; return }

sub ids { my $r = shift; return join ',', sort map { $_->{id} } @{ $r->{extensions} } }

put( "$d/lazysite/lazysite.conf", "site_name: T\n" );
$Lazysite::Manager::Extensions::DOCROOT = $d;
local $ENV{DOCUMENT_ROOT} = $d;
my $cache = "$d/lazysite/cache/extension-list.cache";

widget( 'mail-send' );
my $r = action_extension_list();
is( ids($r), 'widget', 'the first call lists the extension' );
is( runs(), 1, 'and describes it once' );
ok( -e $cache, 'and keeps the list' );

# R2: the cache file is far older than the old 60 seconds; nothing changed.
my $old = time() - 600;
utime $old, $old, $cache;
reset_runs();
$r = action_extension_list();
is( ids($r), 'widget', 'a cache file ten minutes old still answers' );
is( runs(), 0, 'with no --describe run: the list is not rebuilt on a timer' );
is( ( stat $cache )[9], $old, 'and the cache file is left as it was' );

# _enabled comes from the conf on every call, never from the cache.
is( $r->{extensions}[0]{_enabled} ? 1 : 0, 0, 'the extension is off' );
put( "$d/lazysite/lazysite.conf", "site_name: T\nextensions:\n  - extensions/widget.pl\n" );
$r = action_extension_list();
is( $r->{extensions}[0]{_enabled} ? 1 : 0, 1, 'an enable in the conf is seen at once' );
is( runs(), 0, 'without a --describe run' );
is_deeply( site_capabilities(), ['mail-send'], 'and the capabilities follow it' );
is( runs(), 0, 'site_capabilities reads the list kept, not the scripts' );
put( "$d/lazysite/lazysite.conf", "site_name: T\n" );
$r = action_extension_list();
is( $r->{extensions}[0]{_enabled} ? 1 : 0, 0, 'a disable in the conf is seen at once' );
is_deeply( site_capabilities(), [], 'and the capabilities follow it' );
is( runs(), 0, 'again with no --describe run' );

# A caller holding the list hands it on and nothing is read twice.
is_deeply( site_capabilities( [ { _enabled => 1, provides => ['x'] } ] ), ['x'], 'site_capabilities takes the list it is given' );

# A changed script is rebuilt.
sleep 1;
widget( 'other' );
$r = action_extension_list();
is( runs(), 1, 'a script that changed is described again' );
is( $r->{extensions}[0]{provides}[0], 'other', 'and the new descriptor is the answer' );

# stats.pl lists the days with a trails file in its descriptor, so that
# directory is part of what the list was built from.
reset_runs();
action_extension_list();
is( runs(), 0, 'unchanged again, no run' );
make_path("$d/lazysite/stats/trails");
action_extension_list();
is( runs(), 1, 'the trails directory appearing rebuilds the list' );
sleep 1;
put( "$d/lazysite/stats/trails/2026-11-01.json", '{}' );
action_extension_list();
is( runs(), 2, 'and a new day in it rebuilds the list' );
action_extension_list();
is( runs(), 2, 'which is then kept' );

# An extension that gave no answer is dropped, and the list built without it is
# kept as PARTIAL for 60 seconds (n901): a drop that recurs must not rebuild the
# list - twenty --describe starts - on every call.
sleep 1;
put( "$d/../extensions/widget.pl", <<"EXTENSION" );
#!/usr/bin/perl
open my \$c, '>>', '$count' or die; print {\$c} "x\\n"; close \$c;
exit 0;
EXTENSION
reset_runs();
$r = action_extension_list();
is( ids($r), '', 'an extension with no answer is not listed' );
is( runs(), 1, 'it was asked once' );
ok( -e $cache, 'and a list built without it is kept' );
reset_runs();
$r = action_extension_list();
is( ids($r), '', 'a second call within 60 seconds answers the same list' );
is( runs(), 0, 'and runs no --describe' );

# The same partial list, aged past 60 seconds, is rebuilt.
sub age_partial {
    my ($secs) = @_;
    open my $fh, '<', $cache or die; my $j = do { local $/; <$fh> }; close $fh;
    my $p = JSON::PP::decode_json($j);
    ok( $p->{partial}, 'the kept list is marked partial' );
    $p->{built} = time() - $secs;
    put( $cache, JSON::PP::encode_json($p) );
    return;
}
age_partial(30);
reset_runs();
action_extension_list();
is( runs(), 0, 'a partial list 30 seconds old is still trusted' );
age_partial(61);
reset_runs();
action_extension_list();
is( runs(), 1, 'a partial list older than 60 seconds is rebuilt' );
reset_runs();
action_extension_list();
is( runs(), 0, 'and the rebuilt one is kept again' );

# A drop that is later answered gives a complete list, kept with no age limit.
widget( 'mail-send' );
$r = action_extension_list();
is( ids($r), 'widget', 'once the extension answers it is listed' );
open my $cf, '<', $cache or die; my $cj = do { local $/; <$cf> }; close $cf;
ok( !JSON::PP::decode_json($cj)->{partial}, 'and the list is complete, not partial' );

unlink $count, "$d/../extensions/widget.pl";
done_testing;
