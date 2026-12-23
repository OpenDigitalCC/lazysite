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
use File::Path qw(make_path remove_tree);
use File::Copy qw(copy);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root site_tempdir run_cmd run_child);
use Lazysite::Manager::Extensions ();
use Digest::SHA qw(hmac_sha256_hex);
use JSON::PP    qw(encode_json decode_json);
use Fcntl       qw(:flock);
use POSIX       ();

my $root = repo_root();
local $ENV{PERL5LIB} = "$root/lib" . ( $ENV{PERL5LIB} ? ":$ENV{PERL5LIB}" : '' );

sub slurp { open my $h, '<', $_[0] or return ''; local $/; return <$h> }
sub spit  { open my $h, '>', $_[0] or die "$_[0]: $!"; print {$h} $_[1]; close $h }

# A test descriptor: an extension whose config_file is not a settings file.
my $PROBE = <<'PROBE';
#!/usr/bin/perl
use strict;
use warnings;
use JSON::PP ();
if ( grep { $_ eq '--describe' } @ARGV ) {
    print JSON::PP::encode_json( {
        id => 'probe', name => 'Probe', description => 'a test descriptor', version => '1',
        config_file   => 'lazysite/auth/users',
        config_schema => [ { key => 'foo', label => 'Foo', type => 'text' } ],
    } );
}
PROBE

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
    spit( "$site/extensions/probe.pl", $PROBE );
    chmod 0755, "$site/extensions/probe.pl";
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
    my ( $d, $lz ) = new_site('beside');
    my $secret = 'e' x 64;
    spit( "$lz/lazysite.conf", "site_name: T\nmanager: enabled\nmanager_groups: managers\n" );
    make_path("$lz/auth");
    spit( "$lz/auth/.secret", $secret );
    chmod 0600, "$lz/auth/.secret";
    make_path("$d/lazysite/forms");
    spit( "$d/lazysite/forms/smtp.conf", "password: typed-into-the-stray\n" );

    my $body = encode_json( { script => 'extensions/form-smtp.pl', values => { host => 'mail.example.net' } } );
    local %ENV = %ENV;
    delete @ENV{qw(HTTP_AUTHORIZATION LAZYSITE_AUTH_TOKEN HTTP_COOKIE CONTENT_TYPE)};
    $ENV{DOCUMENT_ROOT}         = $d;
    $ENV{REQUEST_METHOD}        = 'POST';
    $ENV{QUERY_STRING}          = 'action=extension-save&extension=form-smtp';
    $ENV{CONTENT_LENGTH}        = length $body;
    $ENV{HTTP_X_REMOTE_USER}    = 'admin';
    $ENV{HTTP_X_REMOTE_GROUPS}  = 'managers';
    $ENV{LAZYSITE_AUTH_TRUSTED} = 1;
    $ENV{LAZYSITE_USERS_TOOL}   = "$root/tools/lazysite-users.pl";
    $ENV{HTTP_X_CSRF_TOKEN}     = hmac_sha256_hex( 'csrf:admin:' . int( time() / 3600 ), $secret );
    my $out = run_child( [ $^X, "$root/lazysite-manager-api.pl" ], stdin => $body, stderr => 'discard' )->{out};
    my ( undef, $jb ) = split /\r?\n\r?\n/, $out, 2;
    my $res = eval { decode_json( $jb // '' ) } // {};
    ok( $res->{ok}, 'the save answers ok through the API' ) or diag( $out );
    like( slurp("$lz/forms/smtp.conf"), qr/^host: mail\.example\.net$/m, 'the settings folder has it' );
    ok( !-e "$d/lazysite", 'the stray folder is gone' );
    my $log = slurp("$lz/logs/audit.log");
    my ($row) = grep { /\| extension-save \|/ } split /\n/, $log;
    ok( defined $row, 'an extension-save row is in the audit log' ) or diag($log);
    like( $row // '', qr{removed the stray copy lazysite/forms/smtp\.conf}, 'the row carries the note' );
    unlike( $row // '', qr/typed-into/, '...and no content' );
};

# ---- the delete stays inside the site (F1) ------------------------------------------------
subtest 'a linked <docroot>/lazysite is not followed' => sub {
    my ( $d, $lz ) = new_site('beside');
    my $out = "$d/../elsewhere";
    make_path("$out/forms");
    spit( "$out/forms/smtp.conf",       "host: outside.example.net\n" );
    spit( "$out/forms/.smtp.conf.lock", '' );
    symlink( $out, "$d/lazysite" ) or die "symlink: $!";
    my $r = save( 'form-smtp', host => 'mail.example.net' );
    ok( $r->{ok}, 'the save answers ok' ) or diag( $r->{error} // '' );
    is( slurp("$out/forms/smtp.conf"), "host: outside.example.net\n", 'the file outside is untouched' );
    ok( -e "$out/forms/.smtp.conf.lock", '...with its lock' );
    ok( -d "$out/forms", '...and its folder is still there' );
    ok( -l "$d/lazysite", 'the link itself stays' );
    like( $r->{audit_note} // '', qr/left the stray copy lazysite\/forms\/smtp\.conf.*is a link/, 'the note says why' );
    like( slurp("$lz/forms/smtp.conf"), qr/^host: mail\.example\.net$/m, 'the real file has the save' );
};

subtest 'a linked folder on the stray path is not followed' => sub {
    my ( $d, $lz ) = new_site('beside');
    my $out = "$d/../elsewhere";
    make_path($out);
    spit( "$out/smtp.conf", "host: outside.example.net\n" );
    make_path("$d/lazysite");
    symlink( $out, "$d/lazysite/forms" ) or die "symlink: $!";
    my $r = save( 'form-smtp', host => 'mail.example.net' );
    ok( $r->{ok}, 'the save answers ok' ) or diag( $r->{error} // '' );
    is( slurp("$out/smtp.conf"), "host: outside.example.net\n", 'the file outside is untouched' );
    ok( -d $out, '...and the folder outside is still there' );
    ok( -l "$d/lazysite/forms" && -d "$d/lazysite", 'the link and its parent stay' );
    like( $r->{audit_note} // '', qr/is a link/, 'the note says why' );
};

# ---- only a settings file, never lazysite.conf (F2, F3), and only with a real file (F5) --------
subtest 'a file that is not a settings file is kept' => sub {
    my ( $d, $lz ) = new_site('beside');
    make_path( "$lz/auth", "$d/lazysite/auth" );
    spit( "$lz/auth/users",       "real:x\n" );
    spit( "$d/lazysite/auth/users", "stray-account:x\n" );
    my $r = save( 'probe', foo => 'bar' );
    ok( $r->{ok}, 'the save answers ok' ) or diag( $r->{error} // '' );
    is( slurp("$d/lazysite/auth/users"), "stray-account:x\n", 'the file inside the docroot is kept' );
    ok( !exists $r->{audit_note}, '...and nothing is reported removed' );
};

subtest 'a stray lazysite.conf is never removed' => sub {
    my ( $d, $lz ) = new_site('beside');
    make_path("$d/lazysite");
    my $old = "site_name: Old\nsomething_else: the old site conf holds\n";
    spit( "$d/lazysite/lazysite.conf", $old );
    my $r = save( 'bad-url-blocker', bad_url_threshold => '7' );
    ok( $r->{ok}, 'the save answers ok' ) or diag( $r->{error} // '' );
    is( slurp("$d/lazysite/lazysite.conf"), $old, 'the copy inside the docroot is byte-identical' );
    like( slurp("$lz/lazysite.conf"), qr/^bad_url_threshold: 7$/m, 'the real file has the change' );
    ok( !exists $r->{audit_note}, '...and no removal is reported' );
};

subtest 'nothing is removed when the real file does not exist' => sub {
    my ( $d, $lz ) = new_site('beside');
    make_path("$d/lazysite/forms");
    spit( "$d/lazysite/forms/smtp.conf", "host: stray\n" );
    my $note = Lazysite::Manager::Extensions::_remove_stray_extension_conf(
        'lazysite/forms/smtp.conf', "$lz/forms/not-there.conf" );
    is( $note, '', 'no note' );
    ok( -f "$d/lazysite/forms/smtp.conf", 'the stray is still there' );
};

# ---- lazysite.conf has one writer lock (F4) ---------------------------------------------------
subtest 'the save of lazysite.conf takes the site-settings lock and is recorded' => sub {
    my ( $d, $lz ) = new_site('beside');
    spit( "$lz/lazysite.conf", "site_name: T\nkeep_me: yes\n" );
    require Lazysite::Git;
    my @recorded;
    no warnings 'redefine';
    local *Lazysite::Git::commit_paths = sub { push @recorded, [ @_[ 1 .. $#_ ] ]; return 1 };
    use warnings 'redefine';

    # Hold the lock the site-settings writer takes. A save in a child must wait for it.
    open my $held, '>', "$lz/lazysite.conf.lock" or die $!;
    flock $held, LOCK_EX or die $!;
    my $pid = fork();
    die "fork: $!" unless defined $pid;
    if ( !$pid ) {
        my $r = save( 'bad-url-blocker', bad_url_threshold => '9' );
        POSIX::_exit( $r->{ok} ? 0 : 1 );
    }
    select( undef, undef, undef, 1.5 );
    is( waitpid( $pid, POSIX::WNOHANG() ), 0, 'the save is waiting while the site-settings lock is held' );
    unlike( slurp("$lz/lazysite.conf"), qr/bad_url_threshold/, '...and has written nothing' );
    flock $held, LOCK_UN;
    close $held;
    waitpid( $pid, 0 );
    is( $? >> 8, 0, 'it finishes once the lock is released' );
    my $c = slurp("$lz/lazysite.conf");
    like( $c, qr/^bad_url_threshold: 9$/m, 'the change is in the file' );
    like( $c, qr/^keep_me: yes$/m, '...and a key the extension does not own is untouched' );

    # The same save in this process is recorded as a site-settings change.
    my $r = save( 'bad-url-blocker', bad_url_threshold => '11' );
    ok( $r->{ok}, 'a save in this process answers ok' ) or diag( $r->{error} // '' );
    is( scalar @recorded, 1, 'one history entry' );
    like( $recorded[0][1] // '', qr{\Aedit lazysite/lazysite\.conf \(bad_url_threshold\)\z}, '...worded as a site-settings change' );
    is( $recorded[0][2] // '', 'lazysite/lazysite.conf', '...of that file' );
    save( 'bad-url-blocker', bad_url_threshold => '11' );
    is( scalar @recorded, 1, 'a save that changes nothing records nothing' );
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

    # A stray folder holding a lazysite.conf may be the old site conf: the
    # operator decides, so it is not offered for deletion.
    remove_tree("$d/lazysite");
    make_path("$d/lazysite/forms");
    spit( "$d/lazysite/forms/smtp.conf", "password: do-not-print-this\n" );
    spit( "$d/lazysite/lazysite.conf",   "site_name: Old\n" );
    my $conf = run_cmd(@cmd);
    unlike( $conf, qr/holds settings files/, 'a stray folder holding lazysite.conf gets no delete-it wording' );
    like( $conf, qr/engine tree in BOTH places/, '...it gets the engine-tree finding' );
};

done_testing;
