#!/usr/bin/perl
# Phase 0 item 6: the MODULE-SPEC 17.1 optree walk over today's extensions/ and
# lib/Lazysite/Remap.pm, to measure false positives. Read-only: it compiles
# each file in a child perl and walks the optree with B; it writes nothing but
# its report. See phase0/SPIKE-LINT.md.
#
#   perl docs/plans/refactor/phase0/lint-spike.pl --root <checkout> [--out hits.tsv]
#
# Output (TSV, one row per hit): file, line, op, check, detail, source line.
# `check` says which 17.1 rule produced the hit:
#   name        an op refused by name (open, unlink, stat, ft*, socket, system, ...)
#   require     require or do FILE whose argument is not a constant
#   entereval   string eval (the op is refused outright)
#   entersub    a call of a named function outside the F-23 lists and the
#               module's own packages (detail: Package::function)
#   symbolic    a call through a constant string name (&{"name"})
#   method      a method call on a constant class outside the allowlist
#   env         %ENV in any form (rv2hv, rv2av, rv2sv or rv2gv of the ENV glob)
#   stdin       a read of STDIN
#   unlisted    an op the F-rules forbid in effect that the 17.1 list does not
#               name (flock, waitpid, sleep, exit, pipe, select, umask, chdir,
#               chroot, fcntl, ioctl); reported, and counted apart from the hits
# The 17.1 checks it does not do: regex ops carrying code blocks (the walk
# does not see them in a form this script reads), and the source scan (pass 2).
# Per-file rows start with `#FILE`, with the op count and walk time.
use strict;
use warnings;
use B ();
use File::Find ();
use File::Basename qw(dirname);
use IPC::Open3 ();
use Symbol ();
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC);

if ( @ARGV && $ARGV[0] eq '--child' ) { child( @ARGV[ 1 .. $#ARGV ] ); exit 0 }

my ( $root, $out ) = ( '', '' );
while ( my $a = shift @ARGV ) {
    if    ( $a eq '--root' ) { $root = shift }
    elsif ( $a eq '--out' )  { $out  = shift }
    else                     { die "usage: $0 --root CHECKOUT [--out FILE]\n" }
}
die "usage: $0 --root CHECKOUT [--out FILE]\n" unless length $root && -d "$root/extensions";

my @files = ("$root/lib/Lazysite/Remap.pm");
File::Find::find( { no_chdir => 1, wanted => sub { push @files, $File::Find::name if /\.pm\z/ && $File::Find::name =~ m{/lib/} } }, "$root/extensions" );
@files = grep { -f } sort @files;

# The module's own packages: every package named in the same extension's lib/.
my %own;
for my $f (@files) {
    my $ext = $f =~ m{^\Q$root\E/extensions/([^/]+)/} ? $1 : 'core';
    open my $fh, '<', $f or die "$f: $!";
    while (<$fh>) { $own{$ext}{$1} = 1 if /^\s*package\s+([\w:]+)\s*;/ }
    close $fh;
}

my $fh_out = \*STDOUT;
if ( length $out ) { open $fh_out, '>', $out or die "$out: $!" }
print {$fh_out} join( "\t", qw(file line op check detail source) ), "\n";

my ( $nfiles, $nfail, $tot_ops ) = ( 0, 0, 0 );
for my $f (@files) {
    my $ext = $f =~ m{^\Q$root\E/extensions/([^/]+)/} ? $1 : 'core';
    ( my $lib = $f ) =~ s{/lib/.*}{/lib};
    my $err = Symbol::gensym();
    my $pid = IPC::Open3::open3( my $in, my $o, $err, $^X, "-I$root/lib", "-I$lib", $0, '--child', $f, join( ',', sort keys %{ $own{$ext} } ) );
    close $in;
    my @lines = <$o>;
    { local $/; my $e = <$err>; }
    waitpid $pid, 0;
    ( my $rel = $f ) =~ s{^\Q$root\E/}{};
    my $failed;
    for my $l (@lines) {
        chomp $l;
        if ( $l =~ /^COMPILE_FAIL\t(.*)/ ) { print {$fh_out} "#FILE\t$rel\tCOMPILE_FAIL\t$1\n"; $failed = 1; next }
        if ( $l =~ /^FILE\t(\d+)\t(\d+)\t([\d.]+)\t(\d+)\t(\d+)/ ) {
            $nfiles++;
            $tot_ops += $2;
            print {$fh_out} "#FILE\t$rel\tsubs=$1\tops=$2\twalk_ms=$3\tcoderef_calls=$4\tmethod_calls_on_non_constant=$5\n";
            next;
        }
        if ( $l =~ /^HIT\t(\d+)\t(\S+)\t(\S+)\t([^\t]*)\t(.*)/ ) { print {$fh_out} join( "\t", $rel, $1, $2, $3, $4, $5 ), "\n"; next }
    }
    $nfail++ if $failed || !@lines;
}
print {$fh_out} "#TOTAL\tfiles_walked=$nfiles\tfailed=$nfail\tops=$tot_ops\n";
close $fh_out if length $out;
exit 0;

# ------------------------------------------------------------------ child
sub child {
    my ( $path, $ownlist ) = @_;
    my %own = map { $_ => 1 } split /,/, $ownlist;
    $own{'Lazysite::Module::API'} = 1;
    my %REF = map { $_ => 1 } qw(open sysopen open_dir readdir unlink rename mkdir rmdir chmod chown utime symlink link readlink truncate glob stat lstat
      ftrread ftrwrite ftrexec fteread ftewrite fteexec ftis ftsize ftmtime ftatime ftctime ftrowned fteowned ftzero ftsock ftchr ftblk ftfile ftdir ftpipe
      ftsuid ftsgid ftsvtx ftlink fttty fttext ftbinary
      socket connect bind listen accept send recv system exec backtick fork wait kill syscall entereval);
    # ops that F-01, F-02, F-05 or F-16 forbid in effect but 17.1's list does not name
    my %UNLISTED = map { $_ => 1 } qw(flock waitpid sleep exit pipe_op sselect umask chdir chroot fcntl ioctl);
    my %ALLOW_FN = map { $_ => 1 } qw(POSIX::floor POSIX::ceil POSIX::strftime Encode::encode Encode::decode Encode::encode_utf8 Encode::decode_utf8
      Encode::is_utf8 Digest::SHA::sha1_hex Digest::SHA::sha256_hex Digest::SHA::sha256_base64 Digest::SHA::sha512_hex);
    my %ALLOW_PKG = map { $_ => 1 } qw(strict warnings utf8 constant List::Util Scalar::Util Time::Local Unicode::Normalize MIME::Base64);

    open my $sfh, '<', $path or do { print "COMPILE_FAIL\tcannot read\n"; return };
    my @src = <$sfh>;
    close $sfh;
    my %pkgs = map { $_ => 1 } grep { defined } map { /^\s*package\s+([\w:]+)\s*;/ ? $1 : undef } @src;
    unless (%pkgs) { print "COMPILE_FAIL\tno package statement\n"; return }

    my $t0 = clock_gettime(CLOCK_MONOTONIC);
    eval { require $path; 1 } or do { my $e = $@; $e =~ s/\s+/ /g; print "COMPILE_FAIL\t$e\n"; return };

    my @queue;
    {
        no strict 'refs';
        for my $pkg ( sort keys %pkgs ) {
            for my $n ( sort keys %{"${pkg}::"} ) {
                next unless defined &{"${pkg}::$n"};
                my $o = B::svref_2object( \&{"${pkg}::$n"} );
                next unless $o->isa('B::CV') && ${ $o->ROOT } && $o->FILE eq $path;
                push @queue, $o;
            }
        }
    }
    my ( $ops, $line, %seen, @PAD, $CUR ) = ( 0, 0 );
    my ( $nsubs, $dyn, $lexmeth ) = ( 0, 0, 0 );

    my $kids = sub {
        my $op = shift;
        return () unless $op->isa('B::UNOP') || $op->isa('B::LISTOP') || $op->isa('B::BINOP') || $op->isa('B::LOGOP');
        return () unless $op->flags & B::OPf_KIDS;
        my @k;
        my $k = $op->first;
        while ($$k) { push @k, $k; $k = $k->sibling }
        return @k;
    };
    my $gvname = sub {
        my $op = shift;
        return undef unless $$op && ( $op->name eq 'gv' );
        my $g = $op->can('padix') ? $PAD[ $op->padix ] : eval { $op->gv };
        return undef unless $g && $$g && $g->isa('B::GV');
        return ( $g->STASH->NAME // 'main' ) . '::' . $g->SAFENAME;
    };
    my $cpv = sub {
        my $op = shift;
        my $s  = $PAD[ $op->targ ];
        return $s && $$s && $s->can('PV') ? $s->PV : '';
    };
    my $emit = sub {
        my ( $op, $check, $detail ) = @_;
        my $src = defined $src[ $line - 1 ] ? $src[ $line - 1 ] : '';
        $src =~ s/^\s+|\s+$//g;
        $src =~ s/\t/ /g;
        $detail =~ s/\t/ /g;
        print "HIT\t$line\t$op\t$check\t$detail\t$src\n";
    };

    no warnings 'once';
    *B::OP::lintw = sub {
        my $op   = shift;
        my $name = $op->name;
        $ops++;
        if ( $op->isa('B::COP') ) { $line = $op->line; return }
        # a constant CV (an anonymous sub without a closure) or an anoncode: queue it
        if ( $name eq 'anoncode' ) {
            my $c = $PAD[ $op->targ ];
            push @queue, $c if $c && $$c && $c->isa('B::CV') && ${ $c->ROOT } && !$seen{$$c}++;
        }
        if ( $name eq 'multideref' ) {
            for my $x ( eval { $op->aux_list($CUR) } ) {
                $emit->( $name, 'env', 'main::ENV' ) if ref $x && $x->isa('B::GV') && $x->SAFENAME eq 'ENV' && ( $x->STASH->NAME // '' ) eq 'main';
            }
            return;
        }
        if ( $name eq 'require' || $name eq 'dofile' ) {
            my @k = $kids->($op);
            my $first = $k[0];
            my $const = $first && $first->name eq 'const';
            $emit->( $name, 'require', $const ? 'constant' : 'non-constant' ) unless $const;
            return;
        }
        if ( $name eq 'entereval' ) { $emit->( $name, 'entereval', '' ); return }
        if ( $REF{$name} ) { $emit->( $name, 'name', '' ); return }
        if ( $UNLISTED{$name} ) { $emit->( $name, 'unlisted', 'an op the F-rules cover that the 17.1 list does not name' ); return }
        if ( $name =~ /^(?:rv2hv|rv2av|rv2sv|rv2gv|rv2cv)$/ ) {
            my @k = $kids->($op);
            my $g = $k[0] ? $gvname->( $k[0] ) : undef;
            $emit->( $name, 'env', $g ) if defined $g && $g eq 'main::ENV' && $name ne 'rv2cv';
            return;
        }
        if ( $name =~ /^(?:readline|read|sysread|getc|eof)$/ ) {
            for my $k ( $kids->($op) ) {
                my $g = $gvname->($k);
                $emit->( $name, 'stdin', $g ) if defined $g && $g eq 'main::STDIN';
            }
            return;
        }
        if ( $name eq 'entersub' ) {
            my @k = $kids->($op);
            if ( @k == 1 && $k[0]->name eq 'null' ) { @k = $kids->( $k[0] ) }
            my $last = $k[-1] or return;
            my $leaf = $last;
            while ( $$leaf && ( $leaf->name eq 'null' || $leaf->name eq 'rv2cv' ) ) {
                my @c = $kids->($leaf);
                last unless @c;
                $leaf = $c[0];
            }
            if ( $leaf->name eq 'gv' ) {
                my $g = $leaf->can('padix') ? $PAD[ $leaf->padix ] : eval { $leaf->gv };
                return unless $g && $$g && $g->isa('B::GV');
                my ( $pk, $nm ) = ( $g->STASH->NAME // 'main', $g->SAFENAME );
                # resolve an imported sub to the package that defines it
                no strict 'refs';
                my $code = eval { *{"${pk}::${nm}"}{CODE} };
                if ($code) { my $cg = B::svref_2object($code)->GV; if ( $cg && $$cg && $cg->isa('B::GV') ) { ( $pk, $nm ) = ( $cg->STASH->NAME, $cg->SAFENAME ) } }
                my $full = "${pk}::${nm}";
                return if $ALLOW_FN{$full} || $ALLOW_PKG{$pk} || $own{$pk} || $pk eq 'CORE' && 0;
                $emit->( $name, 'entersub', $full );
            }
            elsif ( $last->name eq 'method_named' || $last->name eq 'method' ) {
                if ( $last->name eq 'method' ) { $lexmeth++; return }
                my $inv = @k >= 2 ? $k[1] : undef;
                $lexmeth++ unless $inv && $inv->name eq 'const';
                if ( $inv && $inv->name eq 'const' ) {
                    my $cls  = $cpv->($inv);
                    my $meth = $cpv->($last) || '?';
                    $emit->( $name, 'method', "$cls->$meth" ) if length $cls && !$own{$cls};
                }
            }
            elsif ( $leaf->name eq 'const' ) {
                $emit->( $name, 'symbolic', 'constant string used as a sub name' );
            }
            else { $dyn++ }
            return;
        }
    };

    while ( my $cv = shift @queue ) {
        $CUR = $cv;
        @PAD = eval { ( ( $cv->PADLIST->ARRAY )[1]->ARRAY ) };
        $nsubs++;
        B::walkoptree( $cv->ROOT, 'lintw' );
    }
    printf "FILE\t%d\t%d\t%.3f\t%d\t%d\n", $nsubs, $ops, ( clock_gettime(CLOCK_MONOTONIC) - $t0 ) * 1e3, $dyn, $lexmeth;
}
