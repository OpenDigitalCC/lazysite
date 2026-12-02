package ContainerStubs;

# SM1361 R1 (n959): the two programs the shared container's spawner (installers/docker/
# lazysite-spawn) hands its privileged steps to - setpriv(1), which becomes a site's user,
# and chown(1), which gives a site its folder - stood in for, so the entrypoint and
# `lazysite-sites` can run against fixtures as the test's own user. Each stub RECORDS the
# call, one line, in LAZYSITE_STUB_LOG; the setpriv stub then runs the command it was
# given (the drop is the one thing a test cannot do), and the chown stub changes nothing.
#
#   my %env = ContainerStubs::env($dir, $spawn_path);   # to merge into the test's environment
#   ContainerStubs::calls($dir)                           # the recorded lines
use strict;
use warnings;
use Exporter 'import';
our @EXPORT_OK = qw(env calls);

sub _spit {
    my ( $p, $s ) = @_;
    open my $fh, '>', $p or die "$p: $!";
    print {$fh} $s;
    close $fh;
    chmod 0755, $p;
    return;
}

sub env {
    my ( $dir, $spawn ) = @_;
    _spit( "$dir/setpriv", <<'SH' );
#!/bin/bash
# stub setpriv: record the options, then run the command after --
args=()
while [ $# -gt 0 ]; do
    if [ "$1" = -- ]; then shift; break; fi
    args+=("$1")
    shift
done
printf 'setpriv %s -- %s\n' "${args[*]}" "$*" >> "${LAZYSITE_STUB_LOG:-/dev/null}"
exec "$@"
SH
    _spit( "$dir/chown", <<'SH' );
#!/bin/bash
# stub chown: record, change nothing
printf 'chown %s\n' "$*" >> "${LAZYSITE_STUB_LOG:-/dev/null}"
exit 0
SH
    return (
        LAZYSITE_SETPRIV  => "$dir/setpriv",
        LAZYSITE_CHOWN    => "$dir/chown",
        LAZYSITE_STUB_LOG => "$dir/priv.log",
        LAZYSITE_SPAWN    => $spawn,

     # The group a test's files really have: the stubs cannot give a file another one, and
     # install.pl's own health check reads the group the files are in. (t/tools/861 says
     # '' and sees what the container passes: the site's own gid.)
        LAZYSITE_SERVING_GROUP => scalar( getgrgid( ( split ' ', $( )[0] ) ),

        # The chown stub changes no owner, so a folder the spawner made is still the test
        # user's the next time it is looked at: the test user stands in for the previous
        # owner (www-data), whose folders are given to the site's uid.
        LAZYSITE_LEGACY_UID => $<,
        LAZYSITE_LEGACY_GID => ( split ' ', $( )[0],
    );
}

sub calls {
    my ($dir) = @_;
    open my $fh, '<', "$dir/priv.log" or return ();
    chomp( my @l = <$fh> );
    close $fh;
    return @l;
}

1;
