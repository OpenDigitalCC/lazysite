package StubLayoutsRepo;
# SM1582: loaded into a CHILD CGI via PERL5OPT (-MStubLayoutsRepo), so a refusal
# that reads the layouts repository's manifest.json reads this instead of the
# network. Active only when LAZYSITE_TEST_MANIFEST names a file: its content is
# the manifest, answered for any URL ending in manifest.json. With no such
# variable every get answers 404. LAZYSITE_TEST_GETS, when set, names a file each
# get is appended to as "URL timeout".
use strict;
use warnings;

{

    package LWP::UserAgent;
    use strict;
    use warnings;

    sub new {
        my ( $class, %args ) = @_;
        return bless {%args}, $class;
    }

    sub get {
        my ( $self, $url ) = @_;
        if ( defined $ENV{LAZYSITE_TEST_GETS} && open my $log, '>>', $ENV{LAZYSITE_TEST_GETS} ) {
            print {$log} "$url " . ( $self->{timeout} // '' ) . "\n";
            close $log;
        }
        my $file = $ENV{LAZYSITE_TEST_MANIFEST};
        if ( $url =~ m{/manifest\.json\z} && defined $file && open my $fh, '<:raw', $file ) {
            local $/;
            my $body = <$fh>;
            close $fh;
            return bless { status => 200, body => $body }, 'StubLayoutsRepo::Response';
        }
        return bless { status => 404, body => '' }, 'StubLayoutsRepo::Response';
    }
}

{

    package StubLayoutsRepo::Response;
    use strict;
    use warnings;

    sub is_success  { return $_[0]{status} == 200 ? 1 : 0 }
    sub content     { return $_[0]{body} }
    sub status_line { return "$_[0]{status} stub" }
}

$INC{'LWP/UserAgent.pm'} = __FILE__;

1;
