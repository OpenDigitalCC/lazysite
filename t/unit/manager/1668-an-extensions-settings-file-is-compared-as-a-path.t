#!/usr/bin/perl
# SM1668 point 6: THE GUARD ON AN EXTENSION'S SETTINGS FILE COMPARES A PATH, NOT TEXT.
#
# lib/Lazysite/Manager/Extensions.pm treats `lazysite/lazysite.conf` as the site's
# own conf (SM1641): it is saved through Common's writer under the site-settings
# lock, and a copy of it inside the docroot is never removed as a stray. Both
# tests were string compares, so `lazysite//lazysite.conf` and
# `lazysite/./lazysite.conf` took the ordinary branch - the store lock, no
# settings history - and could have the old conf in the docroot removed as a
# stray copy. Now the name is normalised first (repeated slashes collapsed, `.`
# segments dropped, a leading slash dropped, a lexical step with no filesystem
# call) and a `..` segment is refused.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper                    qw(repo_root site_tempdir);
use Lazysite::Manager::Extensions ();

my $root = repo_root();

sub slurp { open my $h, '<', $_[0] or return '';       local $/;         return <$h> }
sub spit  { open my $h, '>', $_[0] or die "$_[0]: $!"; print {$h} $_[1]; close $h }

sub probe_for {
    my ($file) = @_;
    return <<"PROBE";
#!/usr/bin/perl
use strict;
use warnings;
use JSON::PP ();
if ( grep { \$_ eq '--describe' } \@ARGV ) {
    print JSON::PP::encode_json( {
        id => 'probe', name => 'Probe', description => 'a test descriptor', version => '1',
        config_file   => '$file',
        config_schema => [ { key => 'foo', label => 'Foo', type => 'text' } ],
    } );
}
PROBE
}

# A site with its settings folder beside the docroot, an old site conf INSIDE the
# docroot (the copy that must never be removed), and a probe naming $file.
sub new_site {
    my ($file) = @_;
    my $d      = site_tempdir();
    my ($site) = $d =~ m{\A(.*)/public_html\z};
    make_path("$site/extensions");
    spit( "$site/extensions/probe.pl", probe_for($file) );
    chmod 0755, "$site/extensions/probe.pl";
    my $lz = "$d-lazysite";
    make_path( "$lz/logs", "$d/lazysite" );
    spit( "$lz/lazysite.conf", "site_name: T\n" );
    my $old = "site_name: Old\nsomething_else: the old site conf holds\n";
    spit( "$d/lazysite/lazysite.conf", $old );
    $Lazysite::Manager::Extensions::DOCROOT = $d;
    return ( $d, $lz, $old );
}

sub save { return Lazysite::Manager::Extensions::action_extension_save( undef, 'extensions/probe.pl', { foo => 'bar' } ) }

my @same_file = ( 'lazysite/lazysite.conf', 'lazysite//lazysite.conf', 'lazysite/./lazysite.conf', '/lazysite//lazysite.conf', './lazysite/lazysite.conf',
    'lazysite///./lazysite.conf' );

for my $spelling (@same_file) {
    subtest "save: '$spelling' is the site's own lazysite.conf" => sub {
        my ( $d, $lz, $old ) = new_site($spelling);
        my $r = save();
        ok( $r->{ok}, 'the save answers ok' ) or diag( $r->{error} // '' );
        like( slurp("$lz/lazysite.conf"), qr/^foo: bar$/m, 'the real conf has the change' );
        is( slurp("$d/lazysite/lazysite.conf"), $old, 'the old copy in the docroot is byte-identical' );
        ok( !exists $r->{audit_note}, 'and no removal is reported' );
    };

    subtest "stray removal: '$spelling' never removes the conf in the docroot" => sub {
        my ( $d, $lz, $old ) = new_site($spelling);
        my $note = Lazysite::Manager::Extensions::_remove_stray_extension_conf( $spelling, "$lz/lazysite.conf" );
        is( $note,                              '', 'nothing is reported removed' );
        is( slurp("$d/lazysite/lazysite.conf"), $old, 'the copy inside the docroot is byte-identical' );
    };
}

for my $spelling ( 'lazysite/../lazysite/lazysite.conf', 'lazysite/forms/../lazysite.conf', '../lazysite/lazysite.conf', 'lazysite/lazysite.conf/..' ) {
    subtest "'$spelling' (a .. segment) is refused" => sub {
        my ( $d, $lz, $old ) = new_site($spelling);
        my $r = save();
        ok( !$r->{ok}, 'the save is refused' );
        is( slurp("$lz/lazysite.conf"), "site_name: T\n", 'the real conf is unchanged' );
        is( slurp("$d/lazysite/lazysite.conf"), $old, 'the copy in the docroot is unchanged' );
        my $note = Lazysite::Manager::Extensions::_remove_stray_extension_conf( $spelling, "$lz/lazysite.conf" );
        is( $note, '', 'and the stray removal does nothing for it' );
        is( slurp("$d/lazysite/lazysite.conf"), $old, 'the copy in the docroot is still unchanged' );
    };
}

subtest 'the normal name of a settings file is untouched' => sub {
    my ( $d, $lz ) = new_site('lazysite/forms/smtp.conf');
    make_path("$lz/forms");
    spit( "$lz/forms/smtp.conf", "host: a\n" );
    my $r = save();
    ok( $r->{ok}, 'the save answers ok' ) or diag( $r->{error} // '' );
    like( slurp("$lz/forms/smtp.conf"), qr/^foo: bar$/m, 'it writes the file in the settings folder' );
};

done_testing;
