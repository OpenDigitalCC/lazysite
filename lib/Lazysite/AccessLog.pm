package Lazysite::AccessLog;

# n986: ONE ACCESS-LOG LINE FOR A SURFACE THAT IS NOT THE PROCESSOR.
#
# The first-party access log (lazysite/logs/access-YYYYMMDD.jsonl, SM140) is the
# processor's, written by lazysite-processor/access-log.pm, which is a part of
# the processor and loads no module (ADR 0001). An endpoint that answers on its
# own - the Odoo endpoint was the first to ask - has no line in it, so the time
# it spent (Lazysite::Timing's phases) was in a header the operator had to ask
# for and in no file. This is the same line, written by a surface that may load
# a module, to the same file and under the same two switches:
#
#   first_party: off     in lazysite/stats.conf - the site has the access log
#                        off, and nothing is written;
#   retention_days: N    the same window, applied on the first line of a new day.
#
# WHAT IT WRITES, and nothing else - the caller names each value, no request
# header, cookie, token, session id, query string or body is read here:
#
#   t   the time (epoch seconds)
#   p   the path, the query cut off, control characters removed, 200 characters
#   s   the status number
#   ch  the channel the caller names (a short fixed word; `odoo`), so the stats
#       extension, which counts only the `page` channel as visits, leaves it out
#   h   the request host, when the caller has one
#   ms  the whole request's time in milliseconds
#   tm  the phases (Lazysite::Timing::log_object), a JSON object of numbers
#
# No visitor key (v), user agent (ua), referrer (r) or account (u): the line is
# for where the time went, not for who asked. record() never dies and says
# whether it wrote.
use strict;
use warnings;
use Fcntl      ();
use File::Path ();
use JSON::PP   ();

# stats.conf's two knobs, as the processor reads them (_access_conf there).
sub conf {
    my ($dir) = @_;
    my %c = ( first_party => 1, retention_days => 90 );
    if ( open my $fh, '<', "$dir/stats.conf" ) {
        while ( my $l = <$fh> ) {
            $c{first_party}    = 0      if $l =~ /^first_party\s*:\s*(?:off|false|0)\b/i;
            $c{retention_days} = $1 + 0 if $l =~ /^retention_days\s*:\s*(\d+)/;
        }
        close $fh;
    }
    $c{retention_days} = 90 if $c{retention_days} < 1;
    return \%c;
}

# A caller's text -> safe JSON string content: control characters out, capped.
sub _field {
    my ( $s, $cap ) = @_;
    $s //= '';
    $s =~ s/[\x00-\x1f\x7f]//g;
    $s = substr( $s, 0, $cap ) if length($s) > $cap;
    my $j = JSON::PP->new->allow_nonref->utf8(0)->encode($s);
    return substr( $j, 1, length($j) - 2 );
}

# record( dir => lazysite dir, path =>, status =>, channel =>, host =>, ms =>, tm => )
# Returns 1 when a line was written, 0 when it was not (the site has the log off,
# the file is not writable, or a value was unusable). The caller's `tm` is a JSON
# object text as Lazysite::Timing::log_object makes it, or empty.
sub record {
    my (%a) = @_;
    my $ok = eval {
        my $dir = $a{dir};
        return 0 unless defined $dir && length $dir && -d $dir;
        my $conf = conf($dir);
        return 0 unless $conf->{first_party};
        my $ch = $a{channel} // '';
        return 0 unless $ch =~ /\A[a-z][a-z0-9-]{0,15}\z/;
        my $status = $a{status};
        return 0 unless defined $status && $status =~ /\A(\d{3})\b/;
        $status = $1 + 0;
        my @t   = gmtime;
        my $ymd = sprintf '%04d%02d%02d', $t[5] + 1900, $t[4] + 1, $t[3];
        my $log = "$dir/logs";
        eval { File::Path::make_path($log) } unless -d $log;
        my $file   = "$log/access-$ymd.jsonl";
        my $is_new = !-e $file;
        ( my $path = $a{path} // '' ) =~ s/\?.*//s;
        my $line = '{"t":' . time() . ',"p":"' . _field( $path, 200 ) . '"' . ',"s":' . $status . ',"ch":"' . $ch . '"';
        my $host = $a{host} // '';
        $line .= ',"h":"' . _field( $host, 253 ) . '"' if length $host;
        $line .= ',"ms":' . sprintf( '%.2f', $a{ms} ) if defined $a{ms} && $a{ms} =~ /\A\d+(?:\.\d+)?\z/;
        my $tm = $a{tm} // '';
        $line .= ',"tm":' . $tm if $tm =~ /\A\{(?:"[a-z0-9-]{1,32}":\d+(?:\.\d+)?(?:,"[a-z0-9-]{1,32}":\d+(?:\.\d+)?)*)?\}\z/x && length $tm > 2;
        $line .= "}\n";
        sysopen( my $fh, $file, Fcntl::O_WRONLY() | Fcntl::O_APPEND() | Fcntl::O_CREAT(), 0664 )
            or return 0;
        binmode $fh;
        syswrite( $fh, $line );
        close $fh;
        _prune( $log, $conf->{retention_days} ) if $is_new;
        return 1;
    };
    return $ok ? 1 : 0;
}

# Retention: on the first line of a new day, drop day-files older than the window.
sub _prune {
    my ( $dir, $days ) = @_;
    my @c      = gmtime( time() - $days * 86400 );
    my $cutoff = sprintf '%04d%02d%02d', $c[5] + 1900, $c[4] + 1, $c[3];
    opendir my $dh, $dir or return;
    for my $e ( readdir $dh ) {
        next unless $e =~ /^access-(\d{8})\.jsonl$/;
        unlink "$dir/$e" if $1 lt $cutoff;
    }
    closedir $dh;
    return;
}

1;
