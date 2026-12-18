#!/usr/bin/perl

# SM747 CU: THE ODOO ENDPOINT - a page's own JavaScript runs an Odoo binding.
#
# WHY A DIRECT-CGI ENDPOINT, as the data extension has one. A page asking Odoo
# for something is a visitor, usually anonymous, and the control API is the
# sysop's and the agent's door. This endpoint answers for BINDINGS - handlers of
# type odoo that an operator made under manage_connectors - and for nothing
# else: no model, no method, no domain is ever named in a request here.
#
#   GET  ?csrf=1                 tokens for this browser: the visitor token
#                                (minting the visitor cookie if there is none)
#                                and, for a signed-in account, the session one;
#                                for a person signed in to Odoo, who they are
#                                (the display name - SM1145)
#   GET  ?binding=ID&field=v...  run a READ binding (a binding with answer: download
#                                is answered with the document itself, SM1225)
#   POST {binding, params}       run a binding (a write plans, or applies when
#                                the binding says immediate)
#   POST {plan, confirm: true}   apply a plan this caller made
#   POST {plan, withdraw: true}  give up a plan this caller made (SM1162): its file
#                                bytes are removed and it can no longer be confirmed
#   POST {run, resume: true, assume_done: [...], assume_not_done: [...]}
#                                resume a run whose apply left a change unknown
#                                (SM1275): OOM reads each one back first; the assume
#                                lists are a person's word that a change was, or was
#                                not, made - its maker's, or a settle_odoo_writes
#                                holder's. Never for a binding any visitor may run.
#   POST multipart/form-data, ?binding=ID
#                                a binding call that carries FILES (SM1162): the part
#                                named json is the JSON body above (params, tokens), a
#                                part per file is named for the binding's file field.
#                                The binding is named in the query so its cap
#                                (file_max_kb) can refuse the body at its declared
#                                CONTENT_LENGTH before a byte of it is read. A batch
#                                carries no files.
#   POST {calls: [{binding, params}, ...]}
#                                up to 10 of the above in one request, answered
#                                in order, each its own status (SM1146)
#   POST {signin: true, login, password, visitor_token}
#                                sign a person in to Odoo (SM747 B): the password goes
#                                to Odoo through OOM and nowhere else; the answer sets
#                                the Odoo session cookie
#   POST {signin_code: true, code, remember, visitor_token}
#                                the second request of a two-factor sign-in (SM1157): the
#                                authenticator code, for the half-open session the password
#                                request left in its own signed cookie; a wrong code leaves
#                                that session open for another try
#   POST {signout: true, visitor_token}
#                                end that session at Odoo and clear the cookie (and a
#                                half-open sign-in, if one is waiting)
#   GET  ?basket=1               the visitor's basket: held lines before a contact, a quotation after
#                                (SM1480, SM1514: Lazysite::Odoo::Basket::Route; mints the visitor key)
#   POST ?basket=1 {op: add|set|remove|contact, ...}
#                                change it; the kit's token check first, as every POST
#
# IT VERIFIES ITS OWN CALLER (SM411), as the data endpoint does: only the
# processor and the manager API are wrapped, so X-Remote-User arrives here
# exactly as a client sent it. The session cookie is verified; anything else is
# a visitor.
#
# THE MODE IS WHAT THE CALLER IS. A verified session is `authenticated` where
# the binding admits that mode; everywhere else the caller is a member of the
# public, as the form handler treats every poster (SM579: "the form handler
# says public because anyone could have posted"). A signed-in account reaching
# a public binding as public gains nothing an anonymous visitor lacks.
#
# THE COLD PATH IS LIGHT (SM1147). Lazysite::Odoo and the modules under it are
# loaded by the branches that reach Odoo, and by no other: `?csrf=1` - the call
# every page makes first - and a request refused before anything is run (the
# wrong method, a body that is not JSON, a missing token on a sign-in) answer
# from the visitor and session cookies alone.
#
# A STATE-CHANGING POST NEEDS ITS TOKEN (OA5, outcome 9, Q1): the session's
# CSRF token for an authenticated call, the visitor-bound token for a public
# one - and the visitor cookie is SameSite=Strict, so a cross-site POST arrives
# without it.

use strict;
use warnings;
use JSON::PP ();

BEGIN {
    require Cwd;
    require File::Basename;
    # SM1078: then the docroot's ../lib, where install.pl puts it whatever
    # --cgibin was (one rule in every script a cgi-bin runs, t/lint/263).
    my $bin = File::Basename::dirname( Cwd::abs_path(__FILE__) );
    my $doc = $ENV{DOCUMENT_ROOT} || $ENV{REDIRECT_DOCUMENT_ROOT} || '';
    for my $cand ( "$bin/lib", "$bin/../lib", "$bin/../../lib", ( length $doc ? "$doc/../lib" : () ) ) {
        if ( -d "$cand/Lazysite" ) { unshift @INC, $cand; last }
    }
    # SM1369 X7: the extension's own modules are in its payload lib, beside the
    # descriptor in the extensions/ next to that lib, on @INC by the X1 rule.
    require Lazysite::Extensions;
    my $root = Lazysite::Extensions::engine_root();
    Lazysite::Extensions::add_payload_lib( Lazysite::Extensions::extensions_dir($root) . '/odoo.pl' )
        if defined $root;
}

use Lazysite::Timing (); # SM1144: after the lib search, so its load phase covers what is loaded below
use Time::HiRes      ();

# n986 (ruling 370): the phases of an Odoo write's call, declared to Timing's generic
# hook before the stopwatch starts (Lazysite::Odoo declares the same names when it loads).
Lazysite::Timing::register_phases(qw(plan plan-store prune approve apply basket copy cache run-apply oom-load registry));

# File-scope state is set BEFORE the line that runs main(): below it, an
# assignment never runs when this is the program (n981, t/lint/675).
our $MAX_BATCH = 10;    # calls one API.batch holds (SM1146)
# SM1160: the Odoo-minted site session the request carries, if any (see main)
our $SITE_SESSION;
# n923b: why the site session could not be CHECKED (not why there is none)
our $SITE_FAULT = '';
# n986: when this request began (Time::HiRes seconds), for the access-log line's `ms`
our $STARTED;
# n987: set once a request has passed the guard (see main); only then does the prune run
our $GUARDED = 0;

exit main() if !caller;

# Headers set for this response before the body - the visitor cookie, when one
# is minted. Reset at the top of every request.
our @EXTRA;

sub reply {
    my ( $status, $data ) = @_;
    my $body = JSON::PP->new->utf8->canonical->encode($data);
    binmode STDOUT;
    print "Status: $status\r\n";
    print "Content-Type: application/json; charset=utf-8\r\n";
    # What a visitor sees depends on who they are: never cached by anything.
    print "Cache-Control: no-store\r\n";
    my $tm = Lazysite::Timing::header_line();    # SM1144
    print "$tm\r\n" if length $tm;
    print "$_\r\n" for @EXTRA;
    print 'Content-Length: ' . length($body) . "\r\n\r\n";
    print $body;
    STDOUT->flush;
    _access_log($status);    # n987: before the fork, so its tm has no prune
    return 0;
}

# n987: THE PLAN PRUNE, DETACHED. Never inside the write that made a plan (it decoded
# every plan's meta.json and removed what was old, so the first write after a quiet
# spell paid for it), and not merely "after the reply" in this process either: on the
# warm-fork path the answer is an in-memory string the child sends only when the
# endpoint returns, and on a plain CGI the web server ends the response only when every
# holder of the script's stdout has closed it. So the pass runs in a process of its own.
#
# In the request, and cheap: Lazysite::Odoo::prune_claim - one stat of odoo/prune.stamp
# (at most once an hour per site), a non-blocking flock (a busy lock means another
# process is pruning: skip), the stamp rewritten before the pass (a crash is not retried
# on every request). When it is due, this forks TWICE: the parent waits for the
# intermediate only (about a millisecond) and returns; the intermediate exits at once,
# so the pruning grandchild is re-parented to init and nothing - not the warm-fork child,
# not a CGI - has to reap it, and no zombie is left. The grandchild leaves the session
# (setsid), points stdin and stdout at /dev/null and stderr at lazysite/logs/odoo-prune.log
# (its own file: the endpoint's log_event writes to stderr), closes every other
# inherited descriptor but the flock's (the front door's connection in particular, so
# neither the warm parent nor the web server waits for it), runs the bounded pass in an
# eval, logs ONE line ('ran', with the entries removed and the milliseconds the pass
# took: that duration is no longer in the access-log line, which is written BEFORE the
# fork, so the line's `tm` has no prune phase) or an error line, and leaves with _exit.
sub _housekeeping {
    # _serve's `local` of the docroot has been undone by now; the store is found from it
    local $Lazysite::Odoo::DOCROOT = $ENV{DOCUMENT_ROOT} // '';
    my $fh = eval { $INC{'Lazysite/Odoo.pm'} ? Lazysite::Odoo::prune_claim() : undef };
    my $e  = $@;
    if ( !$e && $fh ) {
        eval { _detach_prune($fh); 1 } or do { $e = $@ || 'unknown' };
    }
    if ($e) {
        $e =~ s/\s+\z//;
        eval { require Lazysite::Util; Lazysite::Util::log_event( 'ERROR', 'odoo', 'the plan prune failed', error => "$e" ) };
    }
    _basket_housekeeping();
    _readcache_housekeeping();
    return;
}

# SM1480 (ruling 371): THE BASKET PRUNE, the same way. Only a request that loaded the
# basket store can have made a record, so the claim is made only when the prune module
# is loaded (the cold path loads nothing for it); one stat of basket/prune.stamp when it is.
sub _basket_housekeeping {
    return unless $INC{'Lazysite/Odoo/Basket/Prune.pm'};
    my $e;
    eval {
        require Lazysite::Paths;
        my $lz = Lazysite::Paths::lazysite_dir( $ENV{DOCUMENT_ROOT} // '' );
        my $fh = defined $lz ? Lazysite::Odoo::Basket::Prune::claim($lz) : undef;
        if ($fh) {
            _detach_prune(
                $fh,
                sub { my $n = Lazysite::Odoo::Basket::Prune::run( $lz, $fh ); return $n ? $n->{removed} : undef },
                'odoo-basket', 'the basket prune ran', 'odoo-basket-prune.log'
            );
        }
        1;
    } or do { $e = $@ || 'unknown' };
    if ($e) {
        $e =~ s/\s+\z//;
        eval { require Lazysite::Util; Lazysite::Util::log_event( 'ERROR', 'odoo-basket', 'the basket prune failed', error => "$e" ) };
    }
    return;
}

# SM1513 (ruling 373 item 9): THE READ CACHE'S SWEEP, the same way. Only a request that stored an entry loaded the
# sweep module, so the claim is made only then (the cold path loads nothing for it); one stat of readcache/sweep.stamp.
sub _readcache_housekeeping {
    return unless $INC{'Lazysite/Odoo/ReadCache/Sweep.pm'};
    my $e;
    eval {
        require Lazysite::Paths;
        my $lz = Lazysite::Paths::lazysite_dir( $ENV{DOCUMENT_ROOT} // '' );
        my $fh = defined $lz ? Lazysite::Odoo::ReadCache::Sweep::claim($lz) : undef;
        if ($fh) {
            _detach_prune(
                $fh,
                sub { my $n = Lazysite::Odoo::ReadCache::Sweep::run( $lz, $fh ); return $n ? $n->{removed} : undef },
                'odoo-readcache', 'the read cache sweep ran', 'odoo-readcache-sweep.log'
            );
        }
        1;
    } or do { $e = $@ || 'unknown' };
    if ($e) {
        $e =~ s/\s+\z//;
        eval { require Lazysite::Util; Lazysite::Util::log_event( 'ERROR', 'odoo-readcache', 'the read cache sweep failed', error => "$e" ) };
    }
    return;
}

# $job, $ctx, $said and $logname name what runs detached and where it logs; the plan
# prune is the default of all four.
sub _detach_prune {
    my ( $fh, $job, $ctx, $said, $logname ) = @_;
    require POSIX;
    my $pid = fork();
    die "cannot fork: $!\n" unless defined $pid;
    if ($pid) {    # the request's process: wait for the intermediate only, and go
        close $fh;
        waitpid $pid, 0;
        return;
    }
    my $pid2 = fork();    # the intermediate: leave at once, so the pruner is init's child
    POSIX::_exit( defined $pid2 ? 0 : 1 ) if !defined $pid2 || $pid2;
    eval { _prune_detached( $fh, $job, $ctx, $said, $logname ) };    # the pruner
    POSIX::_exit(0);
}

sub _prune_detached {
    my ( $fh, $job, $ctx, $said, $logname ) = @_;
    $job     //= sub { Lazysite::Odoo::prune_run($fh) };
    $ctx     //= 'odoo';
    $said    //= 'the plan prune ran';
    $logname //= 'odoo-prune.log';
    my $t0 = Time::HiRes::time();
    POSIX::setsid();
    my $docroot = $ENV{DOCUMENT_ROOT} // '';
    open my $null, '+<', '/dev/null' or POSIX::_exit(1);
    my $lf;
    if ( length $docroot ) {
        require Lazysite::Paths;
        require File::Path;
        my $dir = Lazysite::Paths::lazysite_dir($docroot) . '/logs';
        eval { File::Path::make_path($dir) };
        open $lf, '>>', "$dir/$logname" or $lf = undef;
    }
    $lf //= $null;
    my %keep = map { $_ => 1 } grep { defined } ( fileno $fh, fileno $null, fileno $lf );
    my $max  = POSIX::sysconf( POSIX::_SC_OPEN_MAX() ) || 1024;
    $max = 4096 if $max > 4096;
    for my $n ( 3 .. $max - 1 ) { POSIX::close($n) unless $keep{$n} }
    POSIX::dup2( fileno $null, 0 );
    POSIX::dup2( fileno $null, 1 );
    POSIX::dup2( fileno $lf,   2 );
    close $lf   if fileno($lf) > 2 && fileno($lf) != fileno($null);
    close $null if fileno($null) > 2;
    eval { untie *STDIN };
    open( STDIN,  '<&=', 0 ) or POSIX::_exit(1);    # the handles follow the descriptors
    open( STDOUT, '>&=', 1 ) or POSIX::_exit(1);
    open( STDERR, '>&=', 2 ) or POSIX::_exit(1);
    require IO::Handle;
    STDOUT->autoflush(1);                           # _exit flushes nothing
    STDERR->autoflush(1);
    require Lazysite::Util;
    my $n = $job->();                               # logs its own failure
    Lazysite::Util::log_event( 'INFO', $ctx, $said,
        removed => $n, ms => sprintf( '%.0f', ( Time::HiRes::time() - $t0 ) * 1000 ) )
        if defined $n;
    close $fh;    # the lock is released after the line is written
    return;
}
# n986: ONE ACCESS-LOG LINE PER REQUEST, in lazysite/logs/access-YYYYMMDD.jsonl beside the
# processor's. Until now nothing recorded an endpoint request, and the phases of
# SM1144 were in a Server-Timing header only an operator was sent. Written at the one
# place every answer leaves (reply), after the body is sent, by Lazysite::AccessLog,
# which keeps the site's own switches (stats.conf `first_party: off` writes nothing;
# `retention_days` prunes). The values are named here, one by one: the path (the query
# cut off - a binding's id and a read's parameters are in it), the status, the channel
# `odoo` (the stats extension counts only `page` visits), the host, the request's
# milliseconds and the phases. No cookie, token, session id, header or body is passed.
sub _access_log {
    my ($status) = @_;
    eval {
        my $docroot = $ENV{DOCUMENT_ROOT} // '';
        return unless length $docroot && -d $docroot;
        require Lazysite::AccessLog;
        require Lazysite::Paths;
        require Lazysite::Util;
        Lazysite::Timing::finish();
        Lazysite::AccessLog::record(
            dir     => Lazysite::Paths::lazysite_dir($docroot),
            path    => ( $ENV{REDIRECT_URL} || $ENV{REQUEST_URI} || '' ),
            status  => $status,
            channel => 'odoo',
            host    => Lazysite::Util::request_host(),
            ms => ( defined $STARTED ? ( Time::HiRes::time() - $STARTED ) * 1000 : undef ),
            tm => Lazysite::Timing::log_object(),
        );
    };
    return;
}

# A refusal's status comes from its kind, by the one map every surface uses.
sub refuse {
    my ($r) = @_;
    return reply( _refusal_pair($r) );
}

# ( status, data ): a refusal and the status its kind maps to. SM1369 X2: this
# extension's own kinds are its declaration's (hooks.refusal_kinds), read from
# the site's extension index, so the map is mirrored here before it is asked.
sub _refusal_pair {
    my ($r) = @_;
    require Lazysite::Manager::Common;
    require Lazysite::Extensions::Hooks;
    require Lazysite::Paths;
    my $docroot = $ENV{DOCUMENT_ROOT} // '';
    Lazysite::Extensions::Hooks::mirror( Lazysite::Paths::lazysite_dir($docroot), 'light' ) if length $docroot;
    return ( Lazysite::Manager::Common::refusal_status( $r->{kind} ), $r );
}

# SM1480: the fields of an application/x-www-form-urlencoded body, as a hash: the last value of a name
# wins, a name is lower-case letters and underscore, a value is cut at 500 characters, 40 fields at most.
# Read here, before the token check, so nothing of the extension runs before the guard.
sub _form_fields {
    my ($raw) = @_;
    my ( %f, $n );
    for my $pair ( split /&/, defined $raw ? $raw : '' ) {
        last if ++$n > 40;
        my ( $k, $v ) = split /=/, $pair, 2;
        next unless defined $k && length $k;
        for ( $k, $v ) {
            $_ = '' unless defined;
            tr/+/ /;
            s/%([0-9A-Fa-f]{2})/chr hex $1/ge;
            utf8::decode($_);
            $_ = substr( $_, 0, 500 );
        }
        next unless $k =~ /\A[a-z_]{1,24}\z/;
        $f{$k} = $v;
    }
    return \%f;
}

sub _query {
    my %q;
    for my $pair ( split /&/, ( $ENV{QUERY_STRING} // '' ) ) {
        my ( $k, $v ) = split /=/, $pair, 2;
        next unless defined $k && length $k;
        for ( $k, $v ) {
            next unless defined;
            tr/+/ /;
            s/%([0-9A-Fa-f]{2})/chr hex $1/ge;
        }
        $q{$k} = $v // '';
    }
    return \%q;
}

# SM1144: an Odoo call, timed as the `call` phase. The sites agent measured an Odoo
# read at about 550 ms of which Odoo's own answer is 50-90; this is what lets the
# rest be read off the response rather than inferred.
sub _timed {
    my ($code) = @_;
    Lazysite::Timing::to('call');
    Lazysite::Odoo::reset_via();    # SM1164: the phase says which path answered
    my @r   = $code->();
    my $via = Lazysite::Odoo::last_via();
    Lazysite::Timing::desc( 'call', $via eq 'daemon' ? 'oomd' : 'in-process' ) if defined $via;
    Lazysite::Timing::to('render');
    return wantarray ? @r : $r[0];
}

# n987: main() is the request and then, only for a request that PASSED THE GUARD, the
# housekeeping. The housekeeping is not in reply(): reply() also answers the early
# refusals, which come before the guard, and no code of the extension may run on a
# request the guard would refuse (t/lint/351). $GUARDED is set in _serve at the line
# from which a request reaches the engine; the answer has been sent and flushed by then.
sub main {
    local $GUARDED = 0;
    my $rc = _serve();
    _housekeeping() if $GUARDED;
    return $rc;
}

sub _serve {
    local @EXTRA = ();
    my $docroot = $ENV{DOCUMENT_ROOT} // '';
    local $STARTED = Time::HiRes::time();    # n986
    Lazysite::Timing::begin();               # SM1144: where this request's time goes
    return reply( '500 Internal Server Error', { ok => 0, error => 'no document root' } )
        unless length $docroot && -d $docroot;
    my $method = $ENV{REQUEST_METHOD} // 'GET';
    return reply( '405 Method Not Allowed',
        { ok => 0, error => 'this endpoint takes GET to read and POST to change' } )
        unless $method eq 'GET' || $method eq 'POST';

    no warnings 'once';
    Lazysite::Timing::to('load'); # SM1144: the modules this request needs, up to the identity
    require Lazysite::Manager::Extensions;
    require Lazysite::Paths;
    Lazysite::Timing::configure( Lazysite::Paths::lazysite_dir($docroot) );
    local $Lazysite::Manager::Extensions::DOCROOT = $docroot;
    return reply( '403 Forbidden',
        { ok => 0, kind => 'disabled',
            error => 'The Odoo extension is disabled. A sysop can enable it on the Extensions page.' } )
        unless Lazysite::Manager::Extensions::extension_enabled('extensions/odoo.pl');

    # SM1147: the visitor cookie, the session cookie and the identity cookie are
    # read by these small modules; Lazysite::Odoo (the engine, with Egress under
    # it) is _engine()'s, called by the branches that reach Odoo.
    require Lazysite::Endpoint;            # SM1369 X5 (H-4): the request kit
    require Lazysite::Odoo::Visitor;
    require Lazysite::Odoo::SiteSignin;    # SM1160: configuration only, loads no engine
    local $Lazysite::Odoo::DOCROOT          = $docroot;
    local $Lazysite::Odoo::Visitor::DOCROOT = $docroot;

    # THE IDENTITY, verified here.
    Lazysite::Timing::to('identity');      # SM1144
    require Lazysite::Auth::Session;
    local $Lazysite::Auth::Session::LAZYSITE_DIR = Lazysite::Paths::lazysite_dir($docroot);
    my ( $session, $vwhy, %vinfo ) = Lazysite::Auth::Session::verify_session_cookie( stale_ok => 1 );

# n923b, RULING 340: A VERIFIER THAT COULD NOT ANSWER IS SAID, NOT SILENT. The verdicts
# `<provider>-failed` (the provider's hook could not be run: an index the process cannot
# match, an extension directory it was not told of) and `cannot-tell` (a store it cannot
# read) say the check failed, not that the person has no site session. The request holds
# no site identity and, as for every verdict, an Odoo session with no site session behind
# it ends (fail closed, _site_state) - but it ends LOUDLY: an ERROR names the cause, and the
# ?csrf=1 reply says `site_session: "unchecked"` for the page to tell the person.
    local $SITE_FAULT = ( ref $session ne 'HASH' && defined $vwhy && $vwhy =~ /(?:-failed|\Acannot-tell)\z/ ) ? $vwhy : '';
    if ( length $SITE_FAULT ) {
        require Lazysite::Util;
        Lazysite::Util::log_event( 'ERROR', 'odoo', 'the site session could not be checked; an Odoo session without one is ended',
            why => $SITE_FAULT, ( defined $vinfo{error} && !ref $vinfo{error} ? ( error => $vinfo{error} ) : () ) );
    }
    my $user = ( ref $session eq 'HASH' ) ? ( $session->{user} // '' ) : '';

   # SM1160: a session the Odoo sign-in minted (identity `odoo:<login>`). One that is past
   # its time without Odoo being asked is no identity here either - it holds nothing until
   # the ?csrf=1 refresh below asks Odoo - but it is remembered, to be renewed or ended.
    local $SITE_SESSION = ( ref $session eq 'HASH' && ( $session->{provider} // '' ) eq 'odoo' ) ? $session : undef;
    $user = '' if $SITE_SESSION && $SITE_SESSION->{stale};

    # SM1366: a call record made under a person's Odoo session names this account,
    # with the session's hash beside it (Lazysite::Odoo::$SIGNED_IN)
    no warnings 'once';
    local $Lazysite::Odoo::SIGNED_IN = $user;
    my @groups;
    my $caps = {};
    if ( length $user ) {
        my $g = $session->{groups};
        @groups = grep { length } ( ref $g eq 'ARRAY' ? @$g : split /\s*,\s*/, ( $g // '' ) );
        require Lazysite::Auth::Settings;
        local $Lazysite::Auth::Settings::AUTH_DIR = Lazysite::Paths::lazysite_dir($docroot) . '/auth';

      # SM1160: an Odoo-minted identity holds no capability, whatever group a record names
        $caps = $SITE_SESSION ? {} : ( Lazysite::Auth::Settings::caps_for($user) || {} );
        Lazysite::Timing::operator(1) if $caps->{ui}; # SM1144: an operator is shown the phases
    }
    Lazysite::Timing::to('render');
    my $visitor = Lazysite::Odoo::Visitor::key_from_cookie( $ENV{HTTP_COOKIE} // '' );

    # B: the person's Odoo session, if the cookie is one this server minted and it
    # is inside its twelve hours. A credential: it goes to Odoo and nowhere else.
    require Lazysite::Odoo::Session;
    my $odoo_session = Lazysite::Odoo::Session::sid_from_cookie( $ENV{HTTP_COOKIE} // '' );
    my $ip           = _ip($docroot);

    # SM1157: a half-open two-factor sign-in, and the trusted-device cookie. Neither is a
    # session: sid_from_cookie does not read the first, and the second is only ever
    # handed back to Odoo.
    my $pending = Lazysite::Odoo::Session::pending_from_cookie( $ENV{HTTP_COOKIE} // '' );
    my $device  = Lazysite::Odoo::Session::device_from_cookie( $ENV{HTTP_COOKIE}  // '' );

    my $q = _query();
    $GUARDED = 1 if $method eq 'GET' || ( $q->{csrf} // '' ) eq '1';    # no body to guard
    return _renew( $docroot, $q, $user, $odoo_session ) if $method eq 'GET' && ( $q->{renew} // '' ) eq '1';
    if ( ( $q->{csrf} // '' ) eq '1' ) {
        unless ($visitor) {
            my ( $key, $cookie ) = Lazysite::Odoo::Visitor::mint();
            return reply( '503 Service Unavailable',
                { ok => 0, kind => 'unavailable', error => 'a visitor key cannot be made on this host' } )
                unless $key;
            $visitor = $key;
            push @EXTRA, Lazysite::Odoo::Visitor::set_cookie_header( $cookie, secure => $ENV{HTTPS} ? 1 : 0 );
        }
        my $who      = $odoo_session ? _who_is_signed_in() : undef;
        my $had_odoo = $odoo_session ? 1                   : 0;
        my $site_signin = Lazysite::Odoo::SiteSignin::enabled( Lazysite::Paths::lazysite_dir($docroot) );
        if ($site_signin) {
            ( $user, $who, $odoo_session ) = _site_state( $docroot, $user, $who, $odoo_session );
        }
        # SM1396 (rulings 53, 161, 163): `owner`, the label of the signed-in login
        # (Session::login_label, the hash the records name a sign-in by) - what a
        # browser keeps for a person is owned by it. Only on a site that signs in
        # through Odoo, from the site session's user (`odoo:<login>`) while its
        # Odoo session stands. The identity cookie carries no login label and Odoo
        # is asked nothing here, so on a default Odoo site there is no owner and a
        # page keeps nothing and sends nothing kept.
        my $owner;
        if ( $site_signin && $odoo_session && length $user && $user =~ /\Aodoo:(.+)\z/s ) {
            $owner = Lazysite::Odoo::Session::login_label($1);
        }
   # RULING 340: the Odoo session ended because the site session could not be CHECKED (not
   # because there is none): said, in words with no path or text of the fault in them
        my $unchecked = $site_signin && $had_odoo && !$odoo_session && length $SITE_FAULT;
        return reply( '200 OK',
            { ok => 1, visitor_token => Lazysite::Odoo::Visitor::csrf_token($visitor),
                ( $unchecked ? ( site_session => 'unchecked', site_session_reason => $SITE_FAULT ) : () ),
                odoo_signed_in => ( $odoo_session ? 1 : 0 ),
                ( $who                            ? ( identity => $who )   : () ),
                ( defined $owner && length $owner ? ( owner    => $owner ) : () ),
                ( length $user ? ( token => Lazysite::Auth::Session::generate_csrf_token($user) ) : () ) } );
    }

# SM1480 (ruling 371): THE BASKET, a GET. It reads no body and asks no engine unless the basket
# holds a quotation to read; the visitor key is minted here as ?csrf=1 mints it.
    return _basket( $docroot, $method, $user, $visitor, $odoo_session, $ip, undef, ( $q->{view} // '' ) =~ /\A(?:page|confirm)\z/ ? $q->{view} : undef, $q )
        if $method eq 'GET' && ( $q->{basket} // '' ) eq '1';

    my $len = $ENV{CONTENT_LENGTH} || 0;
    my ( $req, $raw ) = ( undef, '' );
    my $form = 0;

    # SM1162: a request that carries files is read by its own branch, which knows
    # the binding (and so the cap) before it reads the body.
    my $multipart = $method eq 'POST' && ( $ENV{CONTENT_TYPE} // '' ) =~ m{\Amultipart/form-data\b}i;
    my $files;
    if ($multipart) {
        my $refused;
        ( $req, $files, $refused ) = _read_multipart( $docroot, $q, $len, user => $user, visitor => $visitor );
        return reply(@$refused) if $refused;
    }
    if ( $method eq 'POST' && !$multipart ) {
        # SM1224: 64 KB, unless the request names (in the query, as a multipart one
        # does) a binding whose rows declare a key with a larger `max`: that
        # binding's own budget, known before the body is read.
        my $budget = 64 * 1024;
        if ( $len > $budget && defined $q->{binding} && length $q->{binding} ) {
            _engine($docroot);
            my ($qb) = Lazysite::Odoo::find_binding( $q->{binding} );

            # The larger budget is for a caller who may call this binding: the
            # engine's own gate (mode, callers, groups, domain, sign-in, switch) and
            # the binding's address rule, decided BEFORE the body is read. Anyone
            # else stays at 64 KB and is refused 413 unread. The rate caps are taken
            # by the call itself, once the body is read. The token is in the body,
            # so it is checked after, as for any call.
            if ( $qb && !_address_refusal($qb) ) {
                require Lazysite::Util;
                my %pre = _ctx( $qb, user => $user, groups => \@groups, caps => $caps, visitor => $visitor,
                    ip => $ip, host => Lazysite::Util::request_host(), odoo_session => $odoo_session );
                my ($allowed) = quiet_gate( $qb, %pre );
                $budget = Lazysite::Odoo::json_budget($qb) if $allowed;
            }
        }
        return reply( '413 Payload Too Large',
            { ok => 0, kind => 'too-large',
                error => $len > 64 * 1024 && $budget == 64 * 1024
                ? 'body too large'
                : "the request is $len bytes; this binding takes at most $budget bytes" } )
            if $len > $budget;
        # SM1369 X5 (H-4): the body through the kit, held to the budget decided above.
        my $refused;
        ( $raw, $refused ) = Lazysite::Endpoint::read_body( $len, $budget );
        return reply(@$refused) if $refused;
# SM1480 (plan section 10): a form post of the no-script page is a urlencoded body, read as the
# JSON call's own fields; everything after it (the token check, the call) is the same.
        $form = ( $q->{basket} // '' ) eq '1' && ( $ENV{CONTENT_TYPE} // '' ) =~ m{\Aapplication/x-www-form-urlencoded\b}i ? 1 : 0;
        if   ($form) { $req = _form_fields($raw) }
        else         { $req = eval { JSON::PP->new->utf8->decode($raw) } }
        return reply( '400 Bad Request', { ok => 0, kind => 'invalid', error => 'the body must be a JSON object' } )
            unless ref $req eq 'HASH';
        return reply( '413 Payload Too Large', { ok => 0, kind => 'too-large', error => 'body too large' } )
            if $len > 64 * 1024
            && ( exists $req->{calls} || !defined $req->{binding} || ( $req->{binding} // '' ) ne ( $q->{binding} // '' ) );

        # B: signing in and out. Neither names a binding, and both are a POST that
        # needs the visitor token (bound to the visitor cookie, which SameSite=Strict
        # keeps from a cross-site request): a forged form must not sign a victim in
        # as somebody else.
        # SM1159 (L2): conf `signin_addresses` / `signin_addresses_deny` limit where a
        # sign-in may come from - the password step and the code step alike. The refusal
        # comes first: before the token is looked at, before the password reaches the
        # engine, before the rate limiter counts it (a refused address is not a rate).
        # Signing out is never refused. These two requests name no binding, so a
        # binding's own narrowing is applied to the calls of a session binding instead
        # (_address_refusal).
        if ( $req->{signin} || $req->{signin_code} ) {
            require Lazysite::Auth::AddressScope;
            return reply( '403 Forbidden',
                { ok => 0, kind => 'address', error => 'Sign-in is not available from your address.' } )
                if Lazysite::Auth::AddressScope::refuse_signin( Lazysite::Paths::lazysite_dir($docroot), 'api' );
        }

        # SM1369 X5 (H-4, G-4): THE KIT'S TOKEN CHECK, before anything of the
        # extension runs on this body: the session's token for the verified
        # account, or the visitor token bound to the visitor cookie. Each branch
        # below may then ask for the one its operation needs (_csrf_ok).
        if ( my $r = Lazysite::Endpoint::post_guard( docroot => $docroot, id => 'odoo', req => $req,
                user => $user, visitor => $visitor ) ) {
            return $form ? _html_refusal(@$r) : reply(@$r);
        }
# SM1480: the basket's POST, after the kit's token check and before anything of the engine
# loads. The same guard every POST of this endpoint has had.
        return _basket( $docroot, $method, $user, $visitor, $odoo_session, $ip, $req, $form ? 'form' : undef, $q ) if ( $q->{basket} // '' ) eq '1';
        if ( $req->{signin} || $req->{signout} ) {
            my %ctx = ( mode => 'public', visitor_key => $visitor );
            return _csrf_refusal( \%ctx ) unless _csrf_ok( \%ctx, $req );
        }
    }

    # From here a request reaches the engine, and so Odoo: it has passed the guard
    # (a POST's token check above, or a GET, which reads no body).
    $GUARDED = 1;
    _engine($docroot);
    require Lazysite::Util;
    my %who = ( user => $user, groups => \@groups, caps => $caps, visitor => $visitor, ip => $ip,
        host    => Lazysite::Util::request_host(), odoo_session => $odoo_session,
        pending => $pending,                       device       => $device );

    if ( $method eq 'GET' ) {
        $who{odoo_session} = _refresh_identity(%who);
        my $id = delete $q->{binding};
        my ( $b, $why ) = Lazysite::Odoo::find_binding($id);
        return refuse( { ok => 0, kind => 'not-found', error => $why } ) unless $b;
        if ( my $r = _address_refusal($b) ) { return refuse($r) }

        # SM1546: a secret in a URL is in the web server's access log, the browser's
        # history and a proxy's - so a binding's secret is a POST body field, and a
        # GET that carries one is refused before anything runs.
        if ( my ($in) = grep { exists $q->{$_} } @{ $b->{secrets} || [] } ) {
            return reply( '405 Method Not Allowed',
                { ok => 0, kind => 'method', error => "'$in' is a secret, and a secret goes in a POST body, never in a URL" } );
        }
        return reply( '405 Method Not Allowed',
            { ok => 0, kind => 'method', error => 'this binding changes data - send it as a POST with its token' } )
            if _writes($b);
        my $res = _timed( sub { Lazysite::Odoo::call( $b, $q, _ctx( $b, %who ), strict => 1 ) } );
        return _download( $b, $res, \%who ) if ( $b->{answer} // '' ) eq 'download';
        return _answer( $res, \%who );
    }

    if ($files) {    # SM1162: the checks of a call are _post_one's, unchanged
        $who{odoo_session} = _refresh_identity(%who);
        return reply( _post_one( $req, \%who, files => $files,
                ( exists $ENV{HTTP_IDEMPOTENCY_KEY} ? ( idem => $ENV{HTTP_IDEMPOTENCY_KEY} ) : () ) ) );
    }
    return _signin( $req, %who )      if $req->{signin};
    return _signin_code( $req, %who ) if $req->{signin_code};
    return _signout( $req, %who )     if $req->{signout};
    $who{odoo_session} = _refresh_identity(%who);
    if ( exists $req->{calls} ) {
        return reply( '400 Bad Request',
            { ok => 0, kind => 'invalid',
                error => 'an Idempotency-Key is for one call: send each call of a queue as its own request' } )
            if exists $ENV{HTTP_IDEMPOTENCY_KEY};
        return _batch( $req, \%who );
    }
    return reply( _post_one( $req, \%who, ( exists $ENV{HTTP_IDEMPOTENCY_KEY} ? ( idem => $ENV{HTTP_IDEMPOTENCY_KEY} ) : () ) ) );
}

# SM1480 decision 4, SM1514 (plan section 7): THE BASKET. A GET reads it (and mints the visitor key if
# the browser has none, as ?csrf=1 does, so one call starts a page); a POST has passed the guard and
# changes it. Lazysite::Odoo::Basket::Route decides and answers; a refusal's status is its kind's by
# the extension's declared map. The answer is never cached by anything (reply says no-store).
sub _basket {
    my ( $docroot, $method, $user, $visitor, $odoo_session, $ip, $req, $view, $q ) = @_;
    $GUARDED = 1;
    require Lazysite::Util;
    require Lazysite::Odoo::Basket::Route;
    require Lazysite::Odoo::Basket::Prune; # a request that touched the store is one that may owe its prune
    if ( !$visitor ) {
        return reply( Lazysite::Endpoint::csrf_refusal( no_key => 1 ) ) unless $method eq 'GET';
        my ( $key, $cookie ) = Lazysite::Odoo::Visitor::mint();
        return reply( '503 Service Unavailable', { ok => 0, kind => 'unavailable', error => 'a visitor key cannot be made on this host' } ) unless $key;
        $visitor = $key;
        push @EXTRA, Lazysite::Odoo::Visitor::set_cookie_header( $cookie, secure => $ENV{HTTPS} ? 1 : 0 );
    }
    my %ctx = ( mode => 'public', visitor_key => $visitor, ip => $ip, host => Lazysite::Util::request_host(), ( $odoo_session ? ( odoo_session => $odoo_session ) : () ) );
    return _basket_plain( $view, $q, $req, $docroot, $method, $visitor, $odoo_session, \%ctx ) if $view;
    my $a = Lazysite::Odoo::Basket::Route::handle(
        docroot => $docroot, visitor => $visitor, odoo_session => $odoo_session, method => $method, req => $req, ctx => \%ctx,
        ( exists $ENV{HTTP_IDEMPOTENCY_KEY} ? ( idem => $ENV{HTTP_IDEMPOTENCY_KEY} ) : () ),
    );
    Lazysite::Timing::to('render');
    return refuse($a) unless ref $a eq 'HASH' && $a->{ok};
    $a->{visitor_token} = Lazysite::Odoo::Visitor::csrf_token($visitor) if $method eq 'GET';
    return reply( '200 OK', $a );
}

# SM1480 (plan section 10): THE BASKET WITHOUT SCRIPT. `view=confirm` (an Add link's page: it changes
# nothing and carries the token), `view=page` (the basket as plain HTML) and a form post (`view=form`:
# the JSON call's own function, then a 303 to the page or to a same-site `next`, or the page again with
# the refusal's words). Lazysite::Odoo::Basket::Plain is the one place that makes the HTML.
sub _basket_plain {
    my ( $view, $q, $req, $docroot, $method, $visitor, $odoo_session, $ctx ) = @_;
    require Lazysite::Odoo::Basket::Plain;
    my $token = Lazysite::Odoo::Visitor::csrf_token($visitor);
    if ( $view eq 'confirm' ) {
        my ( $v, $n ) = ( $q->{variant} // '', $q->{quantity} // '1' );
        return _html( '400 Bad Request', Lazysite::Odoo::Basket::Plain::basket_page( error => 'That is not a product that can be added.', token => $token ) )
            unless $v =~ /\A[1-9][0-9]{0,9}\z/ && $n =~ /\A[0-9]{1,6}(?:\.[0-9]{1,3})?\z/;
        return _html( '200 OK', Lazysite::Odoo::Basket::Plain::confirm_page( token => $token, variant => $v, quantity => $n, next => $q->{next} ) );
    }
    my %h = ( docroot => $docroot, visitor => $visitor, odoo_session => $odoo_session, ctx => $ctx,
        ( exists $ENV{HTTP_IDEMPOTENCY_KEY} ? ( idem => $ENV{HTTP_IDEMPOTENCY_KEY} ) : () ) );
    my $a;
    if ( $view eq 'form' ) {
        $a = Lazysite::Odoo::Basket::Route::handle( %h, method => 'POST', req => $req );
        if ( ref $a eq 'HASH' && $a->{ok} ) {
            Lazysite::Timing::to('render');
            return _see_other( Lazysite::Odoo::Basket::Plain::target( $req->{next} ) );
        }
    }
    my $err = ref $a eq 'HASH' ? $a : undef;
    my $g   = Lazysite::Odoo::Basket::Route::handle( %h, method => 'GET' );
    Lazysite::Timing::to('render');
    my ( $status, $word ) = ( '200 OK', undef );
    if ($err) { ($status) = _refusal_pair($err); $word = $err->{error} }
    my %show = $err && ref $err->{basket} eq 'HASH' ? ( basket => $err->{basket}, rev => $err->{rev} ) : ref $g eq 'HASH' && ref $g->{basket} eq 'HASH' ? ( basket => $g->{basket}, rev => $g->{rev} ) : ( error => 'The basket cannot be shown just now.' );
# ruling 372: the guest-match step, from the refusal's own (a wrong code says how many tries are left) else the read's
    my $match = $err && ref $err->{match} eq 'HASH' ? $err->{match} : ref $g eq 'HASH' && ref $g->{match} eq 'HASH' ? $g->{match} : undef;
    $show{match} = $match                    if $match              && $show{basket};
    $status      = '503 Service Unavailable' if $status eq '200 OK' && !$show{basket};
    return _html( $status, Lazysite::Odoo::Basket::Plain::basket_page( %show, token => $token, ( defined $word ? ( error => $word ) : () ) ) );
}

sub _html_refusal {
    my ( $status, $data ) = @_;
    require Lazysite::Odoo::Basket::Plain;
    return _html( $status, Lazysite::Odoo::Basket::Plain::basket_page( error => $data->{error}, token => '' ) );
}

sub _html {
    my ( $status, $body ) = @_;
    require Lazysite::Odoo::Basket::Plain;
    utf8::encode($body) if utf8::is_utf8($body);
    binmode STDOUT;
    print "Status: $status\r\n";
    print "$_\r\n" for Lazysite::Odoo::Basket::Plain::headers();
    my $tm = Lazysite::Timing::header_line();
    print "$tm\r\n" if length $tm;
    print "$_\r\n" for @EXTRA;
    print 'Content-Length: ' . length($body) . "\r\n\r\n";
    print $body;
    STDOUT->flush;
    _access_log($status);
    return 0;
}

sub _see_other {
    my ($to) = @_;
    binmode STDOUT;
    print "Status: 303 See Other\r\n";
    print "Location: $to\r\n";
    print "Cache-Control: no-store\r\n";
    my $tm = Lazysite::Timing::header_line();
    print "$tm\r\n" if length $tm;
    print "$_\r\n" for @EXTRA;
    print "Content-Length: 0\r\n\r\n";
    STDOUT->flush;
    _access_log('303 See Other');
    return 0;
}

# SM1147: the engine, loaded by the branches that need it. DOCROOT is set after
# the require because the module's own `our $DOCROOT = ''` runs at load.
sub _engine {
    my ($docroot) = @_;
    require Lazysite::Odoo;
    $Lazysite::Odoo::DOCROOT = $docroot;
    return;
}

# SM1159: a session binding may carry its own `signin_addresses` /
# `signin_addresses_deny`, which can only narrow the site's. The sign-in requests
# name no binding, so the endpoint cannot know at sign-in which binding's page the
# person is on; the binding's rule is therefore held where the binding IS named, on
# its calls: a call from an address the binding refuses is not run, session or no
# session. undef when the call may go on, else the refusal.
sub _address_refusal {
    my ($b) = @_;
    return undef unless $b && ( $b->{credential} // '' ) eq 'session';
    my @allow = @{ $b->{signin_addresses}      || [] };
    my @deny  = @{ $b->{signin_addresses_deny} || [] };
    return undef unless @allow || @deny;
    require Lazysite::Auth::AddressScope;
    return undef unless Lazysite::Auth::AddressScope::refuse_signin(
        Lazysite::Paths::lazysite_dir( $ENV{DOCUMENT_ROOT} // '' ), 'api', \@allow, \@deny, $b->{id} );
    return { ok => 0, kind => 'address', error => 'This page is not available from your address.' };
}

# SM1145: who is signed in, for a page to show - the display name
# from the identity cookie this server signed, while it is inside its time, and
# nothing else of the person. undef when there is nothing to trust: the cookie is
# absent, ended or altered. Nothing is asked of Odoo here (the next call that
# reaches Odoo freshens an ended cookie, OI3), so a page that only wants a name
# costs no Odoo call. Presentation only (OI4): nothing is permitted by it.
sub _who_is_signed_in {
    require Lazysite::Odoo::Identity;
    my $id = Lazysite::Odoo::Identity::identity_from_cookie( $ENV{HTTP_COOKIE} // '',
        ttl => Lazysite::Odoo::Identity::configured_ttl() );
    return Lazysite::Odoo::Identity::shown($id);
}

# One POST that names a binding, or confirms a plan: ( status, data ) for reply.
# A single request and each call of a batch (SM1146) go through THIS function, so
# a call in a batch is checked, authorised, rate-capped, recorded and audited
# exactly as the same call sent alone: the same token check, the same engine
# call. $who is mutated when Odoo ends the person's session, so a later call in
# the same batch does not run on a session that has gone.
sub _post_one {
    my ( $req, $who, %o ) = @_;
    if ( $req->{confirm} ) {
        # A confirm names no binding: which binding, and so which mode, is the
        # plan's. The caller's token must fit what the caller is.
        my %ctx = _ctx( undef, %$who );
        return _csrf_pair( \%ctx ) unless _csrf_ok( \%ctx, $req );
        return _settle( _timed( sub { Lazysite::Odoo::confirm( $req->{plan}, %ctx, _idem_ctx( \%o ) ) } ), $who );
    }

    # SM1162: the maker of a plan gives it up: {plan, withdraw: true}. Like a confirm it
    # names no binding, and the caller's token must fit what the caller is.
    if ( $req->{withdraw} ) {
        my %ctx = _ctx( undef, %$who );
        return _csrf_pair( \%ctx ) unless _csrf_ok( \%ctx, $req );
        return _settle( _timed( sub { Lazysite::Odoo::withdraw( $req->{plan}, %ctx, _idem_ctx( \%o ) ) } ), $who );
    }

    # SM1275 (rulings 10a, 10b): a run that ended unknown is resumed: {run, resume: true},
    # with assume_done / assume_not_done (change keys or numbers) when a person says
    # whether a change was made. Like a confirm it names no binding - the run's binding
    # decides, as it stands now - and the caller's token must fit what the caller is.
    # Who may resume, and who may assume, is the engine's (Lazysite::Odoo::resume).
    if ( $req->{resume} ) {
        my %ctx = _ctx( undef, %$who );
        return _csrf_pair( \%ctx ) unless _csrf_ok( \%ctx, $req );
        return _settle( _timed( sub {
                    Lazysite::Odoo::resume( $req->{run}, %ctx,
                        assume_done => $req->{assume_done}, assume_not_done => $req->{assume_not_done} );
        } ), $who );
    }

    my ( $b, $why ) = Lazysite::Odoo::find_binding( $req->{binding} );
    return _refusal_pair( { ok => 0, kind => 'not-found', error => $why } ) unless $b;
    if ( my $r = _address_refusal($b) ) { return _refusal_pair($r) }
    return ( '405 Method Not Allowed',
        { ok => 0, kind => 'method', error => 'this binding answers a download - GET it' } )
        if ( $b->{answer} // '' ) eq 'download';
    my %ctx = _ctx( $b, %$who );

    # SM1168 (OOM Lab, session mode): a binding that runs as the person signed in
    # to Odoo, from a request with NO Odoo session, is answered "sign in" BEFORE
    # the token check. The check ran first and, with no session to hold a token,
    # failed as 403 csrf - and the browser helper opens its sign-in prompt only on
    # 401 signin-required, so the person was never asked. The engine's gate is the
    # one that refuses it (and records the refusal, SM771). This weakens no check:
    # nothing runs and nothing of the binding is told, only "you are not signed
    # in", which the caller already knows. A request WITH a session goes on to the
    # token check below, unchanged. The binding's address rule (SM1159) is held
    # first, above: from an address it refuses, the call is refused, not asked to
    # sign in, since a sign-in from there would be refused too.
    if ( ( $b->{credential} // '' ) eq 'session' && !length( $ctx{odoo_session} // '' ) ) {
        my ( undef, $refusal ) = Lazysite::Odoo::gate( $b, %ctx );
        return _refusal_pair($refusal);
    }
    return _csrf_pair( \%ctx ) unless _csrf_ok( \%ctx, $req, $b );
    return ( '400 Bad Request', { ok => 0, kind => 'invalid', error => 'params must be an object' } )
        if defined $req->{params} && ref $req->{params} ne 'HASH';
    return _settle( _timed( sub { Lazysite::Odoo::call( $b, $req->{params} // {}, %ctx, strict => 1, _idem_ctx( \%o ), ( $o{files} ? ( files => $o{files} ) : () ) ) } ), $who );
}

# SM1224: the engine's gate for a caller, asked before a large body is read: true when
# the caller may call the binding. Its refusal is recorded as any gate's is.
sub quiet_gate {
    my ( $b, %ctx ) = @_;
    my ($ok) = Lazysite::Odoo::gate( $b, %ctx );
    return $ok ? 1 : 0;
}

# SM1223: the caller's Idempotency-Key, from the request header of ONE call (a
# batch carries none: see main). The engine checks its format and scopes it.
sub _idem_ctx {
    my ($o) = @_;
    return defined $o->{idem} ? ( idem_key => $o->{idem} ) : ();
}

# SM1162: THE BODY OF A MULTIPART CALL -> ( $req, \%files ) or ( undef, undef, [ status, data ] ).
#
# Every refusal that can be made WITHOUT the body is made first, in this order:
# the binding must be named in the query, must exist, must be reachable from this
# address, must map a file; then the declared CONTENT_LENGTH is held to what the
# binding's files can weigh (file_max_kb for each file it can be given, the 64 KB
# JSON part and the framing) and to the endpoint's ceiling - over it, 413 and the
# body is never read. Only then is it read, parsed, and its json part checked
# for what a multipart request is not: a batch, a confirm, a sign-in.
# The tokens, the mode, the callers and the sign-in-first rule (SM1168) are
# _post_one's and run unchanged on the request this returns.
sub _read_multipart {
    my ( $docroot, $q, $len, %who ) = @_;
    my $no = sub {
        my ( $kind, $error ) = @_;
        return ( undef, undef, [ _refusal_pair( { ok => 0, kind => $kind, error => $error } ) ] );
    };
    require Lazysite::Odoo::Upload;
    my $bnd = Lazysite::Endpoint::multipart_boundary( $ENV{CONTENT_TYPE} );
    return $no->( 'invalid', 'the multipart request has no boundary in its Content-Type' ) unless defined $bnd;
    my $id = $q->{binding};
    return $no->( 'invalid',
        'a multipart request names its binding in the query string (?binding=ID): its size cap must be '
            . 'known before the body is read' )
        unless defined $id && length $id;
    _engine($docroot);
    my ( $b, $why ) = Lazysite::Odoo::find_binding($id);
    return $no->( 'not-found', $why ) unless $b;
    if ( my $r = _address_refusal($b) ) { return ( undef, undef, [ _refusal_pair($r) ] ) }
    return $no->( 'invalid', "the binding '$id' takes no file" ) unless %{ $b->{file_params} || {} };

    my ( $cap, $n ) = Lazysite::Odoo::upload_budget($b);
    my $allow = Lazysite::Odoo::Upload::allowance( $cap, $n );
    return $no->( 'too-large',
        "the request is $len bytes; this binding takes at most $b->{file_max_kb} KB for one file "
            . "(file_max_kb) and $allow bytes in all" )
        if $len > $allow;
    return $no->( 'invalid', 'the multipart request has no body' ) unless $len > 0;

    # SM1369 X5 (H-4): read and parsed by the kit, and its tokens checked by the
    # kit (G-4) before anything below reads the request.
    my ( $body, $short ) = Lazysite::Endpoint::read_body( $len, $allow );
    return ( undef, undef, $short ) if $short;
    no warnings 'once';    # the upload module's limits, required above

    my ( $parts, $perr ) = Lazysite::Endpoint::parse_multipart( $body, $bnd,
        json_limit => $Lazysite::Odoo::Upload::JSON_LIMIT, max_parts => $Lazysite::Odoo::Upload::MAX_PARTS );
    undef $body;
    return $no->( 'invalid', $perr ) unless $parts;
    my $req = {};
    if ( defined $parts->{json} && length $parts->{json} ) {
        $req = eval { JSON::PP->new->utf8->decode( $parts->{json} ) };
        return $no->( 'invalid', 'the json part must be a JSON object' ) unless ref $req eq 'HASH';
    }
    if ( my $r = Lazysite::Endpoint::post_guard( docroot => $docroot, id => 'odoo', req => $req,
            user => $who{user}, visitor => $who{visitor} ) ) {
        return ( undef, undef, $r );
    }
    return $no->( 'invalid', 'a batch carries no files: send each call with files as its own multipart request' )
        if exists $req->{calls};
    return $no->( 'invalid', 'a multipart request runs one binding with its files; a confirm, a resume, a sign-in and a sign-out are JSON requests' )
        if grep { exists $req->{$_} } qw(plan confirm signin signin_code signout run resume);
    return $no->( 'invalid', "the json part names the binding '$req->{binding}' and the query '$id'" )
        if defined $req->{binding} && $req->{binding} ne $id;
    $req->{binding} = $id;
    return ( $req, $parts->{files} || {}, undef );
}

# SM1146 (the OOM Lab's P2): SEVERAL CALLS IN ONE REQUEST. A page with N reads
# paid this endpoint's start-up N times; a batch pays it once. The cap is
# $MAX_BATCH calls, said in the refusal. The tokens are the request's - one visitor
# token or one session token, sent once - and each call is checked against them
# for what that call's binding needs. A call that fails does not stop the others:
# each answer is the one the call alone would have had, with its own `status`.
# Writes follow the same plan/apply rules as singly (a binding that plans returns
# a plan to confirm; `apply: immediate` applies), because it is the same function.
# A batch carries calls and confirms, never a sign-in or sign-out.
sub _batch {
    my ( $req, $who ) = @_;
    my $calls = $req->{calls};
    return reply( '400 Bad Request',
        { ok => 0, kind => 'invalid', error => 'calls must be a list of {binding, params}' } )
        unless ref $calls eq 'ARRAY';
    return reply( '400 Bad Request',
        { ok => 0, kind => 'invalid', error => "a batch holds 1 to $MAX_BATCH calls" } )
        unless @$calls >= 1 && @$calls <= $MAX_BATCH;
    my @results;
    for my $item (@$calls) {
        my ( $status, $data );
        if ( ref $item ne 'HASH' || grep { exists $item->{$_} } qw(signin signout calls) ) {
            ( $status, $data ) = ( '400 Bad Request',
                { ok => 0, kind => 'invalid', error => 'a batch call is a {binding, params} or a {plan, confirm}' } );
        }
        else {
            # the request's tokens, never one the call carries for itself
            my %one = %$item;
            delete @one{qw(visitor_token token)};
            exists $req->{$_} and $one{$_} = $req->{$_} for qw(visitor_token token);
            ( $status, $data ) = _post_one( \%one, $who );
        }
        my ($code) = $status =~ /\A(\d+)/;
        push @results, { %$data, status => 0 + $code };
    }
    return reply( '200 OK', { ok => 1, results => \@results } );
}

# The call's context: authenticated where the account is verified and the
# binding admits that mode (or, for a confirm, always - the plan's owner check
# is what decides); public otherwise. The visitor key travels as the key, and
# the engine turns it into a hash before anything is recorded.
sub _ctx {
    my ( $b, %w ) = @_;

    # B: a session binding runs as the person signed in to Odoo: authenticated mode,
    # their session, and no visitor key in the engine (a record names the session).
    # The visitor key stays here only to check the token.
    return (
        mode         => 'authenticated',  ip               => $w{ip}, host => $w{host},
        odoo_session => $w{odoo_session}, csrf_visitor_key => $w{visitor},
    ) if $b && ( $b->{credential} // '' ) eq 'session';
    my $authn = length $w{user} && ( !$b || $b->{modes}{authenticated} );
    return (
        mode   => ( $authn ? 'authenticated' : 'public' ),
        actor  => ( $authn ? $w{user}        : '' ),
        groups => $w{groups},
        caps   => $w{caps},
        ip     => $w{ip},
        ( $w{visitor} ? ( visitor_key => $w{visitor} ) : () ),
        ( $w{odoo_session} && !$b ? ( odoo_session => $w{odoo_session}, csrf_visitor_key => $w{visitor} ) : () ),
        host => $w{host},    # E-Q1: a domain's binding runs only for its own host
    );
}

sub _csrf_ok {
    my ( $ctx, $req, $b ) = @_;

    # B: a person signed in to Odoo may have no account on this site, so what a
    # session binding (or a confirm of its plan) carries is the visitor token -
    # bound to the visitor cookie, which a cross-site request does not send.
    if ( length( $ctx->{odoo_session} // '' ) && ( !$b || ( $b->{credential} // '' ) eq 'session' ) ) {
        return 1 if Lazysite::Odoo::Visitor::verify_csrf( $req->{visitor_token} // '', $ctx->{csrf_visitor_key} );
        return 0 if $b;
    }
    if ( $ctx->{mode} eq 'authenticated' ) {
        return Lazysite::Endpoint::session_token_ok( $ctx->{actor}, $req ); # SM1369 X5: the kit's check
    }
    return Lazysite::Odoo::Visitor::verify_csrf( $req->{visitor_token} // '', $ctx->{visitor_key} );
}

sub _csrf_refusal {
    my ($ctx) = @_;
    return reply( _csrf_pair($ctx) );
}

sub _csrf_pair {
    my ($ctx) = @_;
    return Lazysite::Endpoint::csrf_refusal( no_key => ( $ctx->{mode} eq 'public' && !$ctx->{visitor_key} ) );
}

# SM1225: a binding with `answer: download` is answered with the document its call
# returned. A refusal of the call (gate, rate, sign-in, Odoo's) is the JSON refusal it
# always was; only a success becomes the document, or a JSON refusal if it is not
# one (more or fewer than one, or over download_max_kb).
sub _download {
    my ( $b, $r, $who ) = @_;
    my ( $status, $data ) = _settle( $r, $who );
    return reply( $status, $data ) unless $r->{ok};
    require Lazysite::Odoo::Download;
    my $d = Lazysite::Odoo::Download::response( $b, $r );
    return refuse($d) unless $d->{ok};
    binmode STDOUT;
    print "Status: 200 OK\r\n";
    my $tm = Lazysite::Timing::header_line();
    print "$tm\r\n" if length $tm;
    print "$_\r\n" for @EXTRA;
    print "$_\r\n" for @{ $d->{headers} };
    print "\r\n";
    print $d->{body};
    return 0;
}

sub _answer {
    my ( $r, $who ) = @_;
    return reply( _settle( $r, $who ) );
}

# ( status, data ) for an engine answer.
sub _settle {
    my ( $r, $who ) = @_;

    # B: Odoo ended the person's session (or no longer accepts it). The cookie goes,
    # and the body says to sign in - nothing else was run in its place. SM1146: and
    # a later call of the same batch has no session to run on.
    if ( delete $r->{clear_session} ) {
        _clear_cookies();
        $who->{odoo_session} = undef if $who;
    }
    return _refusal_pair($r) unless $r->{ok};

# RULING 340 (SM1532): AN APPLY THAT SAYS NOTHING IS NOT A SUCCESS. A write that was applied
# answers its `result` - the changes made or held, the counts. One with no change and no
# count at all tells the page nothing was written, held or refused, and the page said
# "done" (a pooled site's held write came back as exactly this). It is answered as the
# error it is, and the page does not say it worked.
    if ( $r->{applied} && ref $r->{result} eq 'HASH' && _empty_result( $r->{result} ) ) {
        require Lazysite::Util;
        Lazysite::Util::log_event( 'ERROR', 'odoo', 'an applied write answered no change and no count; it is reported as an error',
            plan => ( $r->{plan} // '' ) );
        return ( '502 Bad Gateway',
            { ok => 0, kind => 'empty-result',
                error => 'the write was applied but its answer holds no change and no count, so nothing is known to have been '
                    . 'made or held - check before trying again, and tell the site operator' } );
    }
    return ( '200 OK', $r );
}

# An apply's `result` with no change and no count: nothing it can be read as having done.
sub _empty_result {
    my ($res)   = @_;
    my $changes = ref $res->{changes} eq 'ARRAY' ? scalar @{ $res->{changes} } : 0;
    my $counts = 0; # a count of nothing (every key 0, as the in-process path answers) is no count
    $counts += ( $_ // 0 ) =~ /\A[0-9]+\z/ ? $_ : 1 for ref $res->{counts} eq 'HASH' ? values %{ $res->{counts} } : ();
    return ( !$changes && !$counts ) ? 1 : 0;
}

# The credential cookie and the identity cookie go together: a person whose
# session has ended is shown no identity either.
sub _clear_cookies {
    push @EXTRA, Lazysite::Odoo::Session::clear_cookie_header( _cookie_scope() );
    require Lazysite::Odoo::Identity;
    push @EXTRA, Lazysite::Odoo::Identity::clear_cookie_header( secure => ( $ENV{HTTPS} ? 1 : 0 ) );
    _end_site_session();
    return;
}

# SM1160 (ruling 3): the Odoo session ends and the site session goes with it - its sid is
# revoked (so a copy of the cookie is dead too) and both site cookies are cleared. Every way
# the Odoo session ends comes through _clear_cookies: signing out, Odoo answering
# session-ended to a call, the identity refresh finding it gone.
sub _end_site_session {
    my ($why) = @_;
    return unless $SITE_SESSION;
    _engine( $ENV{DOCUMENT_ROOT} );
    Lazysite::Odoo::site_session_end( sid => $SITE_SESSION->{sid}, user => $SITE_SESSION->{user},
        ip => _ip( $ENV{DOCUMENT_ROOT} ), why => $why // 'odoo session ended' );
    require Lazysite::Auth::Session;
    push @EXTRA, Lazysite::Auth::Session::session_clear_headers( secure => ( $ENV{HTTPS} ? 1 : 0 ) );
    $SITE_SESSION = undef;
    return;
}

# SM1160 (ruling 3): what ?csrf=1 says about the site session on a site that opted in.
# Free of Odoo calls (SM1145/SM1147) except the one the ruling allows: when the record
# was last checked more than odoo_identity_ttl ago, Odoo is asked ONCE (is the session
# still the person's, which mapped groups do they hold) and the record renewed - or, if
# Odoo has ended the session, the site session ends with it. An Odoo session with NO site
# session behind it is a site session that ended (signed out at the wrapper, revoked,
# lapsed): the Odoo session is ended too, so one never outlives the other.
# Returns ( $user, $who, $odoo_session ) as they now stand.
sub _site_state {
    my ( $docroot, $user, $who, $odoo_session ) = @_;
    require Lazysite::Odoo::Identity;
    if ($SITE_SESSION) {
        if ( $SITE_SESSION->{stale} ) {
            unless ($odoo_session) { _end_site_session('odoo session is gone'); return ( '', undef, undef ) }
            _engine($docroot);
            my $f = _timed( sub {
                    Lazysite::Odoo::site_session_renew( session_id => $odoo_session, site_sid => $SITE_SESSION->{sid} );
            } );
            if ( $f->{ok} ) {
                _identity_cookie_out( $f->{identity_cookie} );
                $user = $SITE_SESSION->{user};
                $who  = { name => $f->{name} } if defined $f->{name} && length $f->{name};
            }
            elsif ( $f->{clear_session} ) { _clear_cookies(); return ( '', undef, undef ) }
            else { return ( '', undef, $odoo_session ) } # could not ask: holds nothing yet
        }
        $who //= Lazysite::Odoo::Identity::shown( { name => $SITE_SESSION->{name} } ) if length( $SITE_SESSION->{name} // '' );
        return ( $user, $who, $odoo_session );
    }
    if ($odoo_session) {
        _engine($docroot);
        Lazysite::Odoo::sign_out( session_id => $odoo_session, ip => _ip($docroot) );
        _clear_cookies();
        return ( '', undef, undef );
    }
    return ( '', undef, undef );
}

# SM1381: THE RENEWAL STEP. A site session the Odoo sign-in minted holds nothing once
# odoo_identity_ttl has passed without Odoo being asked (Auth::Session, `odoo-stale`),
# and only this endpoint receives the person's Odoo session (its cookie is scoped to
# this path), so the page gate sends a refused protected page here:
#
#   GET ?renew=1&next=/path          a page: 303 back to `next` once renewed, else to
#                                    /login?next=/path
#   GET ?renew=1&answer=session      the auth CGI's ?action=session, redirected: the
#                                    same answer, { ok, signed_in }, after renewing
#
# It runs the renewal ?csrf=1 runs (_site_state), once, and nothing else. Only a
# session that is the Odoo sign-in's, stale, with the Odoo session cookie beside it is
# renewed: Odoo is asked once, and if Odoo has ended the session both are ended, as on
# ?csrf=1. Without the Odoo cookie nothing is ended - a cross-site request does not
# carry it (SameSite=Strict), so it cannot sign anybody out - and the visitor is sent
# to sign in. A session that is not stale is answered as signed in and asks nothing.
#
# THE LOOP GUARD: every answer sets lzs_renewed=1 for 60 seconds (path /), and the page
# gate does not send a visitor who holds it here again, so a renewal that does not take
# (Odoo could not be asked, a clock out of step) ends at the sign-in, not in a loop.
# `next` is a same-site path by the sign-in's own rule (Lazysite::Util::sanitise_next).
sub _renew {
    my ( $docroot, $q, $user, $odoo_session ) = @_;
    require Lazysite::Util;
    my $next = Lazysite::Util::sanitise_next( $q->{next} );
    my $lz   = Lazysite::Paths::lazysite_dir($docroot);
    my ( $renewed, $why ) = ( 0, 'no site session from the Odoo sign-in' );
    if ( !Lazysite::Odoo::SiteSignin::enabled($lz) ) { $why = 'the Odoo site sign-in is off' }
    elsif ( $SITE_SESSION && !$SITE_SESSION->{stale} ) { ( $renewed, $why ) = ( 1, 'not stale' ) }
    elsif ( $SITE_SESSION && !$odoo_session ) { $why = 'no Odoo session with it' }
    elsif ($SITE_SESSION) {
        my ($u) = _site_state( $docroot, $user, undef, $odoo_session );
        ( $renewed, $why ) = length( $u // '' ) ? ( 1, 'renewed' ) : ( 0, $SITE_SESSION ? 'Odoo could not be asked' : 'Odoo ended the session' );
    }
    Lazysite::Util::log_event( 'INFO', $ENV{REQUEST_URI} // '', 'odoo: a stale site session at the renewal step',
        renewed => $renewed, why => $why );
    my $secure = $ENV{HTTPS} ? '; Secure' : '';
    push @EXTRA, "Set-Cookie: lzs_renewed=1; Path=/; Max-Age=60; HttpOnly; SameSite=Lax$secure";
    if ($renewed) {
        # SM1425: the stale answer cleared the marker; a renewal sets it again.
        require Lazysite::Auth::Session;
        push @EXTRA, Lazysite::Auth::Session::session_marker_header( secure => ( $ENV{HTTPS} ? 1 : 0 ), dir => $lz );
    }
    if ( ( $q->{answer} // '' ) eq 'session' ) {
        push @EXTRA, "Set-Cookie: lzs_session=; SameSite=Lax; Path=/; Max-Age=0$secure" unless $renewed;
        return reply( '200 OK', { ok => JSON::PP::true(), signed_in => $renewed ? JSON::PP::true() : JSON::PP::false() } );
    }
    # Not renewed: to the site's own sign-in page (lazysite.conf `auth_redirect`, as the
    # page gate's refusal goes), `next` kept.
    my $to = $renewed ? $next : _signin_page($lz) . '?next=' . ( $next =~ s/([^A-Za-z0-9._-])/sprintf( '%%%02X', ord $1 )/ger );
    binmode STDOUT;
    print "Status: 303 See Other\r\n";
    print "Location: $to\r\n";
    print "Cache-Control: no-store\r\n";
    print "$_\r\n" for @EXTRA;
    print "Content-Length: 0\r\n\r\n";
    return 0;
}

# The site's sign-in page: lazysite.conf's `auth_redirect`, held to the shape a
# sign-in return has (a same-site path), else /login - what the page gate and the
# auth CGI fall back to.
sub _signin_page {
    my ($lz) = @_;
    my $text = '';
    if ( open my $fh, '<:utf8', "$lz/lazysite.conf" ) { local $/; $text = <$fh> // ''; close $fh }
    my $p = Lazysite::Util::conf_text_value( $text, 'auth_redirect' );
    return ( defined $p && length $p && $p ne '/' && Lazysite::Util::sanitise_next($p) eq $p ) ? $p : '/login';
}

sub _identity_cookie_out {
    my ($value) = @_;
    return unless defined $value;
    require Lazysite::Odoo::Identity;
    push @EXTRA, Lazysite::Odoo::Identity::set_cookie_header( $value,
        secure => ( $ENV{HTTPS} ? 1 : 0 ), ttl => Lazysite::Odoo::identity_ttl() );
    return;
}

# OI3: the identity cookie is short, and refreshed on the next call after it has
# ended. A person with a session and no (or an ended) identity cookie is asked of
# Odoo, once, through their own session. If Odoo has ended the session both
# cookies are cleared and the call that follows is told to sign in. A failure to
# ask leaves the person as they were, with nothing to show.
sub _refresh_identity {
    my (%who) = @_;
    return $who{odoo_session} unless length( $who{odoo_session} // '' );
    require Lazysite::Odoo::Identity;
    return $who{odoo_session}
        if Lazysite::Odoo::Identity::identity_from_cookie( $ENV{HTTP_COOKIE} // '', ttl => Lazysite::Odoo::identity_ttl() );
    my $f = _timed( sub { Lazysite::Odoo::refresh_identity( session_id => $who{odoo_session} ) } );
    if ( $f->{ok} ) { _identity_cookie_out( $f->{identity_cookie} ); return $who{odoo_session} }
    if ( $f->{clear_session} ) { _clear_cookies(); return undef }
    return $who{odoo_session};
}

sub _cookie_scope {
    return ( path => ( $ENV{SCRIPT_NAME} // '' ), secure => ( $ENV{HTTPS} ? 1 : 0 ) );
}

# B: sign a person in to Odoo. The login and the password are the two things in
# the body that are never logged, never echoed and never stored: they go to the
# engine, which hands the password to OOM and keeps nothing. The answer carries
# the signed session cookie (HttpOnly, SameSite=Strict, Secure over HTTPS, scoped
# to this endpoint) and a name for a greeting; the session id is in no body.
sub _signin {
    my ( $req, %who ) = @_;
    my %ctx = ( mode => 'public', visitor_key => $who{visitor} );
    return _csrf_refusal( \%ctx ) unless _csrf_ok( \%ctx, $req );
    return reply( '400 Bad Request', { ok => 0, kind => 'invalid', error => 'a login and a password are both required' } )
        if ref $req->{login} || ref $req->{password};
    my $r = _timed( sub {
            Lazysite::Odoo::sign_in( login => $req->{login}, password => $req->{password}, ip => $who{ip},
                secure     => ( $ENV{HTTPS} ? 1 : 0 ), trusted_device => $who{device},
                user_agent => $ENV{HTTP_USER_AGENT} );
    } );
    return refuse($r) unless $r->{ok};
    push @EXTRA, Lazysite::Odoo::Session::clear_device_header( _cookie_scope() ) if $r->{clear_device};

    # SM1157: Odoo wants the authenticator code. The half-open session is carried to
    # the next request in its own signed cookie; nothing here is a sign-in yet.
    if ( $r->{second_factor} ) {
        push @EXTRA, Lazysite::Odoo::Session::set_pending_header( $r->{pending_cookie}, _cookie_scope() );
        return reply( '200 OK', { ok => 1, signed_in => 0, second_factor => $r->{second_factor},
                remember_offered => ( $r->{remember_offered} ? 1 : 0 ) } );
    }
    push @EXTRA, Lazysite::Odoo::Session::set_cookie_header( $r->{cookie}, _cookie_scope() );
    _identity_cookie_out( $r->{identity_cookie} );
    _site_cookie_out($r);
    return reply( '200 OK', { ok => 1, signed_in => 1, identity => $r->{identity}, _next($req) } );
}

# SM1299 (ruling 37): where a sign-in page goes once the person is signed in. A
# request that sends `next` (the /odoo-signin page's, from its own ?next=) is
# answered the same-site path to go to - Lazysite::Util::sanitise_next, the check
# /login's return goes through - and '/' for anything else. A request that sends
# none is answered none, as before.
sub _next {
    my ($req) = @_;
    return () unless exists $req->{next};
    require Lazysite::Util;
    return ( next => Lazysite::Util::sanitise_next( $req->{next} ) );
}

# SM1160: the site session's cookies, when the sign-in made one. A site session the browser
# already held (another person's, a stale one) is ended first, so a sign-in never leaves two.
sub _site_cookie_out {
    my ($r) = @_;
    return unless defined $r->{site_cookie};
    _end_site_session('replaced by a new sign-in');
    require Lazysite::Auth::Session;
    push @EXTRA, Lazysite::Auth::Session::session_cookie_headers( $r->{site_cookie},
        secure => ( $ENV{HTTPS} ? 1 : 0 ), dir => Lazysite::Paths::lazysite_dir( $ENV{DOCUMENT_ROOT} ) );
    return;
}

# SM1157: the second request of a two-factor sign-in. The code is the one thing in
# the body that is never logged, echoed or stored, as the password is not; the
# device value Odoo hands back for "remember this device" goes into its own cookie
# (HttpOnly, Secure, SameSite=Strict, this endpoint's path) and into no body, store
# or record. A wrong code leaves the pending cookie alone so the person can try
# again; a pending sign-in that has lapsed clears it and asks for the password.
sub _signin_code {
    my ( $req, %who ) = @_;
    my %ctx = ( mode => 'public', visitor_key => $who{visitor} );
    return _csrf_refusal( \%ctx ) unless _csrf_ok( \%ctx, $req );
    return reply( '400 Bad Request', { ok => 0, kind => 'invalid', error => 'a code is required' } )
        if ref $req->{code};    # remember may be a JSON boolean
    my $r = _timed( sub {
            Lazysite::Odoo::sign_in_code( pending_session => $who{pending}, code => $req->{code},
                remember => ( $req->{remember} ? 1 : 0 ), user_agent => $ENV{HTTP_USER_AGENT},
                ip => $who{ip}, secure => ( $ENV{HTTPS} ? 1 : 0 ) );
    } );
    unless ( $r->{ok} ) {
        push @EXTRA, Lazysite::Odoo::Session::clear_pending_header( _cookie_scope() ) if $r->{clear_pending};
        return refuse($r);
    }
    push @EXTRA, Lazysite::Odoo::Session::set_cookie_header( $r->{cookie}, _cookie_scope() );
    push @EXTRA, Lazysite::Odoo::Session::clear_pending_header( _cookie_scope() );
    if ( defined $r->{trusted_device} ) {
        my $h = Lazysite::Odoo::Session::set_device_header( $r->{trusted_device}, _cookie_scope() );
        push @EXTRA, $h if defined $h;
    }
    _identity_cookie_out( $r->{identity_cookie} );
    _site_cookie_out($r);
    return reply( '200 OK', { ok => 1, signed_in => 1, identity => $r->{identity}, _next($req) } );
}

# B: sign out. Ends the session at Odoo and clears the cookie; a person with no
# session is told ok all the same.
sub _signout {
    my ( $req, %who ) = @_;
    my %ctx = ( mode => 'public', visitor_key => $who{visitor} );
    return _csrf_refusal( \%ctx ) unless _csrf_ok( \%ctx, $req );
    _timed( sub { Lazysite::Odoo::sign_out( session_id => $who{odoo_session}, ip => $who{ip} ) } ) if $who{odoo_session};

    # SM1157: and a half-open two-factor sign-in the person gave up on
    if ( $who{pending} ) {
        _timed( sub { Lazysite::Odoo::sign_out( session_id => $who{pending}, ip => $who{ip} ) } );
        push @EXTRA, Lazysite::Odoo::Session::clear_pending_header( _cookie_scope() );
    }
    _clear_cookies();
    return reply( '200 OK', { ok => 1, signed_in => 0 } );
}

sub _writes {
    my ($b) = @_;
    # SM1180: the stored declaration with the daemon on. Cannot ask: let the call
    # refuse, with the reason it has.
    my $w = eval { Lazysite::Odoo::writes_of($b) };
    return $w // 0;
}

# SM929: the visitor's address, not the front proxy's.
sub _ip {
    my ($docroot) = @_;
    require Lazysite::Util;
    return Lazysite::Util::request_address(
        Lazysite::Util::trusted_proxy_spec( Lazysite::Paths::lazysite_dir($docroot) ) ) // '';
}

1;
