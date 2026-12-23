package P0Trace;

# tools/spike/phase0/vhost/P0Trace.pm - the engine's side of "who answered".
#
# Loaded into every Perl process the check starts for the engine (PERL5OPT=-I<dir> -MP0Trace), it
# appends ONE line to $P0_TRACE_FILE when the process is a CGI request: the time, the pid, the
# script, the method and the three variables the engine reads the path from (REDIRECT_URL,
# REQUEST_URI, PATH_INFO). It reads and changes nothing else, writes nothing to the response, and
# loads no module. A line here means the request reached the engine; no line means the web server
# answered without it. A pooled worker is one long-lived process that loads this once, so it writes
# no line per request; the engine's own access log (lazysite/logs/access-*.jsonl) is its evidence.
use strict;
use warnings;

BEGIN {
    my $file = $ENV{P0_TRACE_FILE};
    if ( defined $file && length $file && defined $ENV{REQUEST_METHOD} ) {
        if ( open my $fh, '>>', $file ) {

            # each variable as the web server set it, or a dash when it set none
            my ( $uri, $redirect, $info ) = map { defined $ENV{$_} ? $ENV{$_} : '-' } qw(REQUEST_URI REDIRECT_URL PATH_INFO);
            my $line = sprintf "%.3f pid=%d script=%s method=%s request_uri=%s redirect_url=%s path_info=%s\n",
                time(), $$, $0, $ENV{REQUEST_METHOD}, $uri, $redirect, $info;
            $line =~ tr/\t\r/  /;
            syswrite $fh, $line;
            close $fh;
        }
    }
}

1;
