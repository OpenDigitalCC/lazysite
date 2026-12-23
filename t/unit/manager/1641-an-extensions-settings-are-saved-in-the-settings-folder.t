#!/usr/bin/perl
# SM1641 (0.17.21 edge test): A SAVE OF AN EXTENSION'S SETTINGS LANDS IN THE
# SITE'S SETTINGS FOLDER, WHEREVER THAT IS.
#
# On a site whose settings folder is beside the docroot (<docroot>-lazysite),
# extension-save for Form SMTP answered ok with the changed keys and wrote a NEW
# <docroot>/lazysite/forms/smtp.conf inside the docroot; the file the installer
# laid and the mailer reads was untouched, and a second save answered
# `changed: []` because the manager read its own copy back. A descriptor names
# its file `lazysite/forms/smtp.conf`; the manager joined that to the docroot.
#
# Here: the same save on that layout writes the settings folder's file and
# makes nothing under the docroot; a read returns what was saved; a stray copy
# an earlier save left is removed by the next save (and only then, and only when
# it is a different file); lazysite-check names the stray directory.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use File::Copy qw(copy);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root site_tempdir run_cmd);
use Lazysite::Manager::Extensions ();

my $root = repo_root();
local $ENV{PERL5LIB} = "$root/lib" . ( $ENV{PERL5LIB} ? ":$ENV{PERL5LIB}" : '' );

sub slurp { open my $h, '<', $_[0] or return ''; local $/; return <$h> }
sub spit  { open my $h, '>', $_[0] or die "$_[0]: $!"; print {$h} $_[1]; close $h }

# A site: docroot, extensions beside it, and (when asked) the settings folder
# beside the docroot, as the installer lays it for a container site.
sub new_site {
    my ($layout) = @_;
    my $d      = site_tempdir();
    my ($site) = $d =~ m{\A(.*)/public_html\z};
    make_path("$site/extensions");
    for my $x (qw(form-smtp notify-xmpp bad-url-blocker)) {
        copy( "$root/extensions/$x.pl", "$site/extensions/$x.pl" ) or die $!;
        chmod 0755, "$site/extensions/$x.pl";
    }
    my $lz = $layout eq 'beside' ? "$d-lazysite" : "$d/lazysite";
    make_path( "$lz/forms", "$lz/logs" );
    spit( "$lz/forms/smtp.conf", "method: smtp\nhost: installed.example.net\n" );
    spit( "$lz/lazysite.conf",   "site_name: T\n" );
    $Lazysite::Manager::Extensions::DOCROOT = $d;
    return ( $d, $lz );
}
sub save { return Lazysite::Manager::Extensions::action_extension_save( undef, "extensions/$_[0].pl", { @_[ 1 .. $#_ ] } ) }
sub read_ext { return Lazysite::Manager::Extensions::action_extension_read( undef, "extensions/$_[0].pl" ) }

# ---- Form SMTP, settings folder beside the docroot ---------------------------------
subtest 'form-smtp saves into the settings folder beside the docroot' => sub {
    my ( $d, $lz ) = new_site('beside');
    my $r = save( 'form-smtp', host => 'mail.example.net' );
    ok( $r->{ok}, 'the save answers ok' ) or diag( $r->{error} // '' );
    is_deeply( $r->{changed}, ['host'], '...with the changed key' );
    like( slurp("$lz/forms/smtp.conf"), qr/^host: mail\.example\.net$/m, 'the file the mailer reads has it' );
    like( slurp("$lz/forms/smtp.conf"), qr/^method: smtp$/m, '...and keeps what the installer laid' );
    ok( !-e "$d/lazysite", 'nothing is made under the docroot' )
        or diag( join ' ', glob("$d/lazysite/*") );
    is( read_ext('form-smtp')->{values}{host}, 'mail.example.net', 'a read returns what was saved' );
    my $again = save( 'form-smtp', host => 'mail.example.net' );
    is_deeply( $again->{changed}, [], 'a second identical save changes nothing' );
    my $other = save( 'form-smtp', host => 'mail2.example.net' );
    is_deeply( $other->{changed}, ['host'], 'and a different value is a change against the real file' );
};

# ---- another extension with its own file, and a password in it ------------------------
subtest 'notify-xmpp saves into the settings folder beside the docroot' => sub {
    my ( $d, $lz ) = new_site('beside');
    my $r = save( 'notify-xmpp', to => 'ops@example.net', password => 's3cret' );
    ok( $r->{ok}, 'the save answers ok' ) or diag( $r->{error} // '' );
    like( slurp("$lz/notify-xmpp.conf"), qr/^to: ops\@example\.net$/m, 'the settings folder holds it' );
    like( slurp("$lz/notify-xmpp.conf"), qr/^password: s3cret$/m, '...password included' );
    ok( !-e "$d/lazysite", 'nothing is made under the docroot, so no password sits in it' );
    is( read_ext('notify-xmpp')->{values}{to}, 'ops@example.net', 'a read returns it' );
    ok( !exists read_ext('notify-xmpp')->{values}{password}, '...and never the password' );
};

# ---- the auto-blocker: config_file is lazysite/lazysite.conf ---------------------------
subtest 'the auto-blocker saves into the site\'s real lazysite.conf' => sub {
    my ( $d, $lz ) = new_site('beside');
    my $r = save( 'bad-url-blocker', bad_url_threshold => '5' );
    ok( $r->{ok}, 'the save answers ok' ) or diag( $r->{error} // '' );
    my $c = slurp("$lz/lazysite.conf");
    like( $c, qr/^bad_url_threshold: 5$/m, 'the settings folder\'s lazysite.conf has it' );
    like( $c, qr/^site_name: T$/m, '...beside the site\'s own keys' );
    ok( !-e "$d/lazysite", 'no second lazysite.conf is made in the docroot' );
    is( read_ext('bad-url-blocker')->{values}{bad_url_threshold}, '5', 'a read returns it' );
};

# ---- a stray copy from an earlier save -----------------------------------------------
subtest 'the next save removes the stray copy an earlier save left' => sub {
    my ( $d, $lz ) = new_site('beside');
    make_path("$d/lazysite/forms");
    spit( "$d/lazysite/forms/smtp.conf",       "host: stray.example.net\npassword: typed-into-the-stray\n" );
    spit( "$d/lazysite/forms/.smtp.conf.lock", '' );
    my $r = save( 'form-smtp', host => 'mail.example.net' );
    ok( $r->{ok}, 'the save answers ok' ) or diag( $r->{error} // '' );
    ok( !-e "$d/lazysite/forms/smtp.conf", 'the stray file is gone' );
    ok( !-e "$d/lazysite/forms/.smtp.conf.lock", '...and its lock' );
    ok( !-e "$d/lazysite", '...and the folders it left empty, up to the docroot' );
    ok( -d $d, '...but not the docroot' );
    my $real = slurp("$lz/forms/smtp.conf");
    like( $real, qr/^host: mail\.example\.net$/m, 'the real file has what was saved' );
    unlike( $real, qr/stray|typed-into/, '...and nothing from the stray copy: it is not merged' );
    like( $r->{audit_note} // '', qr{removed the stray copy lazysite/forms/smtp\.conf}, 'the result carries the audit note' );
    unlike( $r->{audit_note} // '', qr/typed-into|stray\.example/, '...which shows no content' );

    # A folder that holds something else stays.
    make_path("$d/lazysite/forms");
    spit( "$d/lazysite/forms/smtp.conf", "host: again\n" );
    spit( "$d/lazysite/keep.txt",        "kept\n" );
    my $r2 = save( 'form-smtp', host => 'mail3.example.net' );
    ok( !-e "$d/lazysite/forms", 'an emptied folder goes' );
    ok( -f "$d/lazysite/keep.txt", '...a folder with something else in it stays' );

    # No stray: no note.
    my $r3 = save( 'form-smtp', host => 'mail4.example.net' );
    ok( !exists $r3->{audit_note}, 'a save with no stray copy says nothing about one' );
};

# ---- never the real file ----------------------------------------------------------------
subtest 'a site whose engine tree is inside the docroot behaves as before' => sub {
    my ( $d, $lz ) = new_site('inside');
    my $r = save( 'form-smtp', host => 'mail.example.net' );
    ok( $r->{ok}, 'the save answers ok' ) or diag( $r->{error} // '' );
    is( $lz, "$d/lazysite", 'the settings folder is the in-docroot one' );
    like( slurp("$d/lazysite/forms/smtp.conf"), qr/^host: mail\.example\.net$/m, 'the file is where it always was' );
    ok( !exists $r->{audit_note}, 'nothing is removed' );
    is( read_ext('form-smtp')->{values}{host}, 'mail.example.net', 'a read returns it' );
};

subtest 'the real file is never removed when the two paths are one file' => sub {
    my ( $d, $lz ) = new_site('inside');

    # The settings folder beside the docroot is a link to the in-docroot one:
    # two names, one file. The "stray" is the real file.
    symlink( "$d/lazysite", "$d-lazysite" ) or die "symlink: $!";
    is( Lazysite::Paths::lazysite_dir($d), "$d-lazysite", 'the resolver answers the beside name' );
    my $r = save( 'form-smtp', host => 'mail.example.net' );
    ok( $r->{ok}, 'the save answers ok' ) or diag( $r->{error} // '' );
    ok( -f "$d/lazysite/forms/smtp.conf", 'the file is still there' );
    like( slurp("$d/lazysite/forms/smtp.conf"), qr/^host: mail\.example\.net$/m, '...with what was saved' );
    ok( !exists $r->{audit_note}, '...and no removal is reported' );
};

# ---- the audit row carries the note ---------------------------------------------------------
subtest 'the manager API puts the note in the audit row' => sub {
    my $api = slurp("$root/lazysite-manager-api.pl");
    like( $api, qr/\$aud_extra\s*=\s*\$result->\{audit_note\}\s+if \$action eq 'extension-save'/,
        'extension-save\'s audit detail is the result\'s audit_note' );
};

# ---- lazysite-check ----------------------------------------------------------------------
subtest 'lazysite-check names a stray settings folder inside the docroot' => sub {
    my ( $d, $lz ) = new_site('beside');
    my $cgi = "$d/../cgi-bin";
    make_path($cgi);
    my @cmd = ( $^X, "$root/tools/lazysite-check.pl", '--docroot', $d, '--cgibin', $cgi );

    my $clean = run_cmd(@cmd);
    unlike( $clean, qr/holds settings files/, 'no finding on a site with no stray folder' );

    make_path("$d/lazysite/forms");
    spit( "$d/lazysite/forms/smtp.conf",       "password: do-not-print-this\n" );
    spit( "$d/lazysite/forms/.smtp.conf.lock", '' );
    my $out = run_cmd(@cmd);
    like( $out, qr/\Q$d\E\/lazysite holds settings files/, 'the stray folder is named' );
    unlike( $out, qr/do-not-print-this/, '...and no content is shown' );

    # Something that is not a settings file: the half-moved engine tree finding.
    make_path("$d/lazysite/auth");
    spit( "$d/lazysite/auth/users", "someone:x\n" );
    my $both = run_cmd(@cmd);
    unlike( $both, qr/holds settings files/, 'a stray with an account store in it is the engine-tree finding' );
    like( $both, qr/engine tree in BOTH places/, '...which is reported as before' );
};

done_testing;
