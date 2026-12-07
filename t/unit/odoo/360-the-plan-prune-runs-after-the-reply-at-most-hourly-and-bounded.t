#!/usr/bin/perl
# n987: THE PLAN PRUNE IS NOT IN A CUSTOMER'S WAIT. IT RUNS AFTER THE REPLY, AT MOST
# HOURLY PER SITE, AND ONE PASS IS BOUNDED.
#
# Reported from odoo/boomlab on 7 December 2026 (the owner ranks shop performance a
# project risk). Every new plan called _prune_plans and _prune_runs inside the
# basket write: it opened and decoded every odoo/plans/*/meta.json, statted every
# odoo/runs/* and removed what was older than $PLAN_KEEP_DAYS, so the cost grew with
# the number of plans and the first write after a quiet spell paid for every deletion.
# n986 timed it as the `prune` phase of the write.
#
# NOW (extensions/odoo/lib/Lazysite/Odoo.pm prune_claim and prune_run, detached by reply() in
# lazysite-odoo.pl after the body is sent and flushed):
#
#   - _new_plan_dir does not prune;
#   - the prune starts only after the whole answer has been printed;
#   - a stamp (odoo/prune.stamp) decides with one stat: nothing runs within an hour;
#   - the process that wins an exclusive non-blocking flock prunes, a busy lock skips;
#   - a pass removes at most $PRUNE_MAX entries (plans and runs together);
#   - a prune that dies (or is not even loadable) does not change the reply.
#
# Driven in-process as t/unit/odoo/271 is: the transport is OOM's fake Odoo.
use strict;
use warnings;
use Test::More;
use JSON::PP   qw(encode_json decode_json);
use File::Path qw(make_path);
use Fcntl      qw(:flock);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root);
use OdooTest   qw(oom_or_skip shop_ready bind quiet);

BEGIN { oom_or_skip() }

my $root = repo_root();
require "$root/lazysite-odoo.pl";
use Lazysite::Odoo ();

my ( $d, $fake ) = shop_ready();
bind( $d, id => 'add', operation => 'shop.add', modes => 'public', apply => 'immediate',
    params => 'product=product, qty=qty', visitor_param => 'basket_key' );

my $SCRIPT = '/cgi-bin/lazysite-odoo.pl';
my $PLANS  = Lazysite::Odoo::plans_dir();
my $RUNS   = Lazysite::Odoo::store_dir() . '/runs';
my $STAMP  = Lazysite::Odoo::prune_stamp();
make_path( $PLANS, $RUNS );
my $OLD = time - ( $Lazysite::Odoo::PLAN_KEEP_DAYS + 2 ) * 86400;

# the operator sees Server-Timing, so the header can be read
{
    open my $fh, '>>', "$d/lazysite/lazysite.conf" or die $!;
    print {$fh} "\nserver_timing: on\n";
    close $fh;
}

my $seq = 0;

# an expired plan (the id is 32 hex digits, as the store makes them)
sub old_plan {
    my $id = sprintf '%032x', 0xabc000 + ++$seq;
    make_path("$PLANS/$id");
    open my $fh, '>', "$PLANS/$id/meta.json" or die $!;
    print {$fh} encode_json( { created => $OLD } );
    close $fh;
    return $id;
}

# an old daemon run folder, nothing names it
sub old_run {
    my $id = 'run-' . ++$seq;
    make_path("$RUNS/$id");
    utime $OLD, $OLD, "$RUNS/$id";
    return $id;
}

sub left_over {
    opendir my $p, $PLANS or die $!;
    opendir my $r, $RUNS  or die $!;
    return scalar( grep { !/\A\./ } readdir $p ) + scalar( grep { !/\A\./ } readdir $r );
}

# entries made by old_plan / old_run that are still there
sub expired_left {
    my $n = 0;
    for my $e ( glob "$PLANS/*" ) { my $m = Lazysite::Odoo::_read_json_file("$e/meta.json"); $n++ if $m && ( $m->{created} // 0 ) == $OLD }
    $n += () = glob "$RUNS/run-*";
    return $n;
}

sub age_stamp {
    my $t = time - 2 * 3600;
    utime $t, $t, $STAMP or die "no stamp to age: $!";
}

# A detached prune holds the stamp's lock; wait (bounded) until it is free.
sub wait_prune {
    for ( 1 .. 200 ) {
        if ( open my $fh, '<', $STAMP ) {
            if ( flock( $fh, LOCK_EX | LOCK_NB ) ) { flock( $fh, LOCK_UN ); return 1 }
        }
        select( undef, undef, undef, 0.05 );
    }
    return 0;
}

sub log_lines {
    my @lines;
    for my $f ( sort glob "$d/lazysite/logs/access-*.jsonl" ) {
        open my $fh, '<', $f or die "$f: $!";
        push @lines, map { chomp; $_ } <$fh>;
        close $fh;
    }
    return @lines;
}

# What the output held when the prune began; prune_claim, which the endpoint calls after the reply, is wrapped to say.
our $SAW;

sub hit {
    my (%o)  = @_;
    my $body = defined $o{json} ? encode_json( $o{json} ) : '';
    my $out  = '';
    $SAW = undef;
    {
        local %ENV = (
            %{ $o{env} || {} },
            PATH           => $ENV{PATH},
            DOCUMENT_ROOT  => $d,
            REQUEST_METHOD => $o{method} // 'GET',
            QUERY_STRING   => $o{qs}     // '',
            REQUEST_URI    => $SCRIPT . ( length( $o{qs} // '' ) ? "?$o{qs}" : '' ),
            SCRIPT_NAME    => $SCRIPT,
            HTTP_HOST      => 'shop.example',
            CONTENT_LENGTH => length $body,
            CONTENT_TYPE   => 'application/json',
            REMOTE_ADDR    => '203.0.113.5',
            ( defined $o{cookie} ? ( HTTP_COOKIE => $o{cookie} ) : () ),
        );
        local *STDIN;
        open STDIN, '<', \$body or die $!;
        local *STDOUT;
        open STDOUT, '>', \$out or die $!;
        no warnings 'redefine';
        my $orig = \&Lazysite::Odoo::prune_claim;
        local *Lazysite::Odoo::prune_claim = $o{prune} || sub { $SAW //= $out; return $orig->(@_) };
        quiet( sub { main::main() } );
    }
    my ( $head, $payload ) = split /\r\n\r\n/, $out, 2;
    my ($st) = $head =~ /Status:\s*(\d+)/;
    my ($cl) = $head =~ /Content-Length:\s*(\d+)/;
    return ( $st // 0, ( eval { decode_json( $payload // '' ) } || {} ), $head, ( defined $cl && $cl == length( $payload // '' ) ? 1 : 0 ) );
}

sub write_req {
    my ( $cookie, $tok ) = @_;
    return hit( method => 'POST', cookie => $cookie, qs => 'binding=add', %{ $_[2] || {} },
        json => { binding => 'add', params => { product => 1, qty => 2 }, visitor_token => $tok->{visitor_token} } );
}

# ---- the first request: the prune is after the reply, not in it ----------------------
my $first_old = old_plan();
ok( !-e $STAMP, 'no stamp yet: the first request finds a prune due' );

my ( $st0, $tok, $head0, $whole0 ) = hit( qs => 'csrf=1' );
is( $st0, 200, 'the token request is answered' );
my ($cookie) = $head0 =~ /Set-Cookie: (lzs_odoo_visitor=[^;]+)/;
ok( $cookie, 'a visitor cookie was minted' );

subtest 'the prune starts only after the whole answer is out' => sub {
    ok( defined $SAW, 'the prune ran on the first request' );
    my ( $h, $b ) = split /\r\n\r\n/, ( $SAW // '' ), 2;
    ok( defined $b && length $b, 'the body had been printed when it began' );
    my ($cl) = ( $h // '' ) =~ /Content-Length:\s*(\d+)/;
    is( length( $b // '' ), $cl, 'all of it, to its Content-Length' );
    unlike( $h // '', qr/prune/, 'and the Server-Timing header, already sent, holds no prune phase' );
    like( $h // '', qr/Server-Timing:.*render;dur=/, 'though it holds the others' );
    ok( -e $STAMP, 'the stamp was made' );
    my @l = log_lines();
    is( scalar @l, 1, 'one access-log line' );
    my $tm = decode_json( $l[0] )->{tm};
    ok( !defined $tm->{prune}, 'the line is written before the fork: tm has no prune phase' ) or diag $l[0];
    ok( wait_prune(), 'the detached prune finished' );
    ok( !-d "$PLANS/$first_old", 'and the expired plan is gone' );
    my $plog = do { open my $pf, '<', "$d/lazysite/logs/odoo-prune.log" or die "no prune log: $!"; local $/; <$pf> };
    like( $plog, qr/the plan prune ran(?=.*removed=1)(?=.*ms=\d+)/, 'it logged one line of its own, with its duration' );
};

# ---- a write's own wait holds no prune; a second within the hour does not prune -----
subtest 'a write within the hour does not prune' => sub {
    my $old = old_plan();
    my $n   = () = log_lines();
    my ( $st, $r, $head, $whole ) = write_req( $cookie, $tok );
    is( $st, 200, 'answered' ) or diag explain $r;
    ok( $r->{applied}, 'applied in the request' );
    ok( $whole, 'the whole body arrived, to its Content-Length' );
    ok( -d "$PLANS/$old", 'the expired plan is still there' );
    unlike( $head, qr/prune/, 'no prune in the Server-Timing header' );
    my @l = log_lines();
    is( scalar @l, $n + 1, 'one line' );
    my $tm = decode_json( $l[-1] )->{tm};
    ok( !defined $tm->{prune}, 'and the line has no prune phase' ) or diag $l[-1];
    ok( defined $tm->{plan} && defined $tm->{'plan-store'} && defined $tm->{approve} && defined $tm->{apply},
        'the write\'s own phases are there' ) or diag $l[-1];
};

subtest 'after the hour it prunes, after the reply' => sub {
    age_stamp();
    my ( $st, $r, $head ) = write_req( $cookie, $tok );
    is( $st, 200, 'answered' ) or diag explain $r;
    ok( defined $SAW, 'the prune began' );
    like( $SAW // '', qr/\r\n\r\n.*\S/s, 'with the answer already out' );
    unlike( $head, qr/prune/, 'not in the header' );
    ok( wait_prune(), 'the detached prune finished' );
    is( expired_left(), 0, 'the expired plan is gone' );
    my $tm = decode_json( ( log_lines() )[-1] )->{tm};
    ok( !defined $tm->{prune}, 'the line has no prune phase' );
    ok( ( stat $STAMP )[9] >= time - 5, 'and the stamp is now' );
};

# ---- the unit rules ------------------------------------------------------------------
subtest 'a pass removes expired plans and runs, at most N, the rest wait' => sub {
    local $Lazysite::Odoo::PRUNE_MAX = 3;
    my $base = left_over();    # plans the earlier writes made are fresh and stay
    my @mine = ( ( map { old_plan() } 1 .. 5 ), ( map { old_run() } 1 .. 4 ) );
    my $fresh = sprintf '%032x', 0xabc000 + ++$seq;
    make_path("$PLANS/$fresh");
    open my $fh, '>', "$PLANS/$fresh/meta.json" or die $!;
    print {$fh} encode_json( { created => time } );
    close $fh;
    is( left_over(), $base + 10, 'nine more expired, one fresh' );
    my @passes;
    for my $i ( 1 .. 6 ) {
        age_stamp();
        my $n = Lazysite::Odoo::prune_if_due();
        push @passes, $n // 'undef';
        last if left_over() == $base + 1;
    }
    is_deeply( \@passes, [ 3, 3, 3 ], 'three passes of three, and no more' ) or diag explain \@passes;
    is( left_over(), $base + 1, 'only the fresh plan is left besides those already there' );
    ok( -d "$PLANS/$fresh", 'and it is the fresh one' );
};

subtest 'a second call within the hour, and a busy lock, do not prune' => sub {
    my $a = old_plan();
    age_stamp();
    is( Lazysite::Odoo::prune_if_due(), 1, 'due: one removed' );
    my $b = old_plan();
    is( Lazysite::Odoo::prune_if_due(), undef, 'within the hour: nothing runs' );
    ok( -d "$PLANS/$b", 'the new expired plan stays' );

    age_stamp();
    open my $held, '+<', $STAMP or die $!;
    ok( flock( $held, LOCK_EX | LOCK_NB ), 'another process holds the lock' );
    my $m0 = ( stat $STAMP )[9];
    is( Lazysite::Odoo::prune_if_due(), undef, 'a busy lock skips, it does not wait' );
    ok( -d "$PLANS/$b", 'and nothing was removed' );
    is( ( stat $STAMP )[9], $m0, 'nor was the stamp touched' );
    close $held;
    is( Lazysite::Odoo::prune_if_due(), 1, 'the lock free, the due prune runs' );
};

subtest 'the stamp is set before the pass: a crash does not repeat it' => sub {
    my $x = old_plan();
    age_stamp();
    no warnings 'redefine';
    my $died;
    local *Lazysite::Odoo::_prune_plans = sub { $died = ( stat $STAMP )[9]; die "boom in the pass\n" };
    my @logged;
    local *Lazysite::Odoo::log_event = sub { push @logged, join ' ', grep { defined } @_ };
    is( Lazysite::Odoo::prune_if_due(), undef, 'a dying pass returns nothing and does not die' );
    ok( $died >= time - 5, 'the stamp was already new when the pass began' );
    like( join( '|', @logged ), qr/the plan prune failed.*boom in the pass/, 'one line was logged' );
    is( scalar @logged, 1, 'only one' );
    is( Lazysite::Odoo::prune_if_due(), undef, 'and the next request does not try again' );
    ok( -d "$PLANS/$x", 'the plan is still there for the next hour\'s pass' );
};

# ---- a prune that dies does not change the reply -------------------------------------
subtest 'a prune that dies does not change the reply or its status' => sub {
    age_stamp();
    my ( $st_ok, $r_ok, undef, $whole_ok ) = write_req( $cookie, $tok );

    # (1) the pass really fails: the stamp is a directory, which cannot be locked
    unlink $STAMP;
    mkdir $STAMP or die $!;
    my $t = time - 2 * 3600;
    utime $t, $t, $STAMP;
    my ( $st1, $r1, undef, $whole1 ) = write_req( $cookie, $tok );
    is( $st1, $st_ok, 'a stamp that cannot be opened: the status is the same' );
    ok( $r1->{applied} && $whole1, 'the write applied and the body is whole' ) or diag explain $r1;
    my $line = decode_json( ( log_lines() )[-1] );
    is( $line->{s}, $st_ok, 'and the access-log line has the same status' );
    rmdir $STAMP;

    # (2) prune_if_due dies outright (it cannot, but the endpoint does not rely on that)
    my @logged;
    no warnings 'redefine';
    local *Lazysite::Util::log_event = sub { push @logged, join ' ', grep { defined } @_ };
    my ( $st2, $r2, undef, $whole2 ) = write_req( $cookie, $tok, { prune => sub { die "boom\n" } } );
    is( $st2, $st_ok, 'a prune that dies: the status is the same' );
    ok( $r2->{applied} && $whole2, 'applied, the body whole' ) or diag explain $r2;
    like( join( '|', @logged ), qr/the plan prune failed.*boom/, 'one line says so' );
    is( decode_json( ( log_lines() )[-1] )->{s}, $st_ok, 'and the line is still written, with the status' );
};

done_testing;
