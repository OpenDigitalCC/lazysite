package RecorderCopy;

# SM1548: the test-history recorder a scratch tree carries. tools/heavy-lock.sh gives prove
# `--formatter TestHistory` when tools/lib/TestHistory.pm sits beside it; a rig that builds a scratch
# repository and copies heavy-lock.sh, release.sh or suite.sh into it copies the recorder too
# (copy_recorder), so the scratch tree runs the same code as a real one. Without it the run still
# goes ahead, with one line saying recording is off (t/tools/922).
#
#   use RecorderCopy qw(copy_recorder);
#   copy_recorder( $root, $scratch );     # $root/tools/lib/TestHistory* -> $scratch/tools/lib/...

use strict;
use warnings;
use Exporter 'import';
use File::Copy qw(copy);
use File::Path qw(make_path);

our @EXPORT_OK = qw(copy_recorder recorder_files);

# The files, relative to tools/lib. Store.pm is what TestHistory.pm loads; Log.pm reads a build
# machine's log (tools/test-history.pl).
sub recorder_files { return qw(TestHistory.pm TestHistory/Store.pm TestHistory/Log.pm) }

sub copy_recorder {
    my ( $root, $dest ) = @_;
    make_path("$dest/tools/lib/TestHistory");
    for my $f ( recorder_files() ) {
        copy( "$root/tools/lib/$f", "$dest/tools/lib/$f" ) or die "copy_recorder $f: $!";
    }
    # heavy_limits points prove --exec at tools/test-file-limit.sh beside it, so it travels too.
    copy( "$root/tools/test-file-limit.sh", "$dest/tools/test-file-limit.sh" ) or die "copy_recorder test-file-limit.sh: $!";
    chmod 0755, "$dest/tools/test-file-limit.sh";
    return 1;
}

1;
