package HeldProbe;

# SM1628: loaded into tools/lazysite-users.pl with -MHeldProbe, to look at the hold of the
# stores (Lazysite::Auth::Settings::hold_stores) from inside the tool's own process. Two modes,
# chosen by the environment:
#
#   SM1628_HELD_DIGEST=<file>   Wraps the four readers the hold serves. After every read made
#       under a hold, the held structures are written down as canonical JSON; the first sight of
#       each (settings, group_settings, membership, groups) is the reference, and a later read
#       that finds one of them different from its reference records its name. The file receives
#       { holds => N, reads => N, changed => [names] } when the process ends. Only rows that
#       change what a read handed out to them (the stores are handed out by reference) show.
#
#   SM1628_HELD_WRITES=<file>   Replaces the tool's page-of-accounts step with a scenario: with a
#       hold open, read, write through write_group_settings, write_settings and the tool's own
#       write_groups, and read again. The file receives what each second read saw, and what the
#       hold does when asked to nest. The request itself is not answered.
use strict;
use warnings;
use JSON::PP ();

my $JSON = JSON::PP->new->canonical->allow_nonref;
my ( %first, %changed, $holds, $reads );

sub _look {
    my $held = $Lazysite::Auth::Settings::HELD or return;
    $reads++;
    for my $k ( keys %{$held} ) {
        my $now = $JSON->encode( $held->{$k} );
        if ( !exists $first{$k} ) { $first{$k} = $now; next }
        $changed{$k} = 1 if $first{$k} ne $now;
    }
    return;
}

sub _wrap {
    my ( $name, $list ) = @_;
    no strict 'refs';
    no warnings 'redefine';
    my $orig = \&{$name};
    *{$name} = $list
        ? sub { my @r = $orig->(@_); _look(); return @r }
        : sub { my $r = $orig->(@_); _look(); return $r };
    return;
}

sub _spit {
    my ( $p, $data ) = @_;
    open my $fh, '>', $p or die "$p: $!";
    print {$fh} JSON::PP::encode_json($data);
    close $fh;
    return;
}

if ( $ENV{SM1628_HELD_DIGEST} ) {
    require Lazysite::Auth::Settings;
    require Lazysite::Auth::Verify;
    _wrap( 'Lazysite::Auth::Settings::read_settings',       0 );
    _wrap( 'Lazysite::Auth::Settings::read_group_settings', 0 );
    _wrap( 'Lazysite::Auth::Settings::_groups_membership',  1 );
    _wrap( 'Lazysite::Auth::Verify::read_groups',           1 );
    no warnings 'redefine';
    my $hold = \&Lazysite::Auth::Settings::hold_stores;
    *Lazysite::Auth::Settings::hold_stores = sub { $holds++; return $hold->(@_) };
}

END {
    local $?;
    my $f = $ENV{SM1628_HELD_DIGEST} or return;
    _spit( $f, { holds => $holds // 0, reads => $reads // 0, changed => [ sort keys %changed ] } );
}

# The scenario of SM1628_HELD_WRITES runs in place of the first step of a users-page request
# (_accounts_page), which is called after the tool has worked out its store paths. INIT: the
# tool's subs are compiled by then, and its main code has not run.
INIT {
    my $out = $ENV{SM1628_HELD_WRITES} or return;
    no warnings 'redefine';
    *main::_accounts_page = sub {
        require Lazysite::Auth::Settings;
        require Lazysite::Auth::Verify;
        my %r;

        # a write through write_group_settings
        {
            my $h = Lazysite::Auth::Settings::hold_stores();
            $r{gs_before} = Lazysite::Auth::Settings::read_group_settings()->{team1}{api} ? 1 : 0;
            Lazysite::Auth::Settings::write_group_settings( { team1 => { api => 0 } } );
            $r{gs_after} = Lazysite::Auth::Settings::read_group_settings()->{team1}{api} ? 1 : 0;
        }

        # a write through write_settings
        {
            my $h   = Lazysite::Auth::Settings::hold_stores();
            my $all = Lazysite::Auth::Settings::read_settings();
            $r{set_before} = $all->{acct001}{email};
            Lazysite::Auth::Settings::write_settings(
                { %{$all}, acct001 => { %{ $all->{acct001} }, email => 'changed@example.org' } } );
            $r{set_after} = Lazysite::Auth::Settings::read_settings()->{acct001}{email};
        }

        # a write through the tool's write_groups: both readers of the groups file
        {
            my $h  = Lazysite::Auth::Settings::hold_stores();
            my %v1 = Lazysite::Auth::Verify::read_groups();
            my %m1 = Lazysite::Auth::Settings::_groups_membership();
            $r{groups_before} = join ',', @{ $v1{team1} };
            main::write_groups( team1 => [ 'acct001', 'acct009' ] );
            my %v2 = Lazysite::Auth::Verify::read_groups();
            my %m2 = Lazysite::Auth::Settings::_groups_membership();
            $r{verify_after}     = join ',', @{ $v2{team1} // [] };
            $r{membership_after} = join ',', @{ $m2{team1} // [] };
        }

        # one hold at a time; the guard's end leaves nothing open; a member list handed out
        # by the membership reader is the caller's own
        {
            my $h = Lazysite::Auth::Settings::hold_stores();
            my $ok = eval { Lazysite::Auth::Settings::hold_stores(); 1 };
            $r{nested_died}    = $ok ? 0 : 1;
            $r{nested_message} = $@;
            my %m1 = Lazysite::Auth::Settings::_groups_membership();
            push @{ $m1{team1} }, 'mallory';
            my %m2 = Lazysite::Auth::Settings::_groups_membership();
            $r{membership_own_copy} = ( grep { $_ eq 'mallory' } @{ $m2{team1} } ) ? 0 : 1;
        }
        $r{held_after_guard} = defined $Lazysite::Auth::Settings::HELD ? 1 : 0;
        {
            my $h = Lazysite::Auth::Settings::hold_stores();
            $r{second_hold_opens} = 1;
        }
        $r{held_after_second} = defined $Lazysite::Auth::Settings::HELD ? 1 : 0;
        _spit( $out, \%r );
        exit 0;
    };
}

1;
