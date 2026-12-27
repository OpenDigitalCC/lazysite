#!/usr/bin/perl
# SM1662 step 1 (C5): A PUBLIC TOOL ROW HAS A TITLE, A CLASS THAT CAN EXIST, AND
# NO PARAMETER NAMED method.
#
# A tool an extension declares public (`gate => 'PUBLIC'`) is offered, in later
# steps, to a caller with no account, and a client shows its `title` and its
# class (read, write, sensitive write) to a person who decides whether to allow
# the call. So every PUBLIC row:
#
#   - has a title and a public_reason (the index build requires both; this holds
#     the shipped descriptors to it as a gate of their own);
#   - never says `sensitive` without `mutates` (a sensitive read is not a class
#     the door publishes: sensitive is a kind of write);
#   - takes no parameter named `method` (a caller must not choose an HTTP verb).
#
# NO SHIPPED EXTENSION DECLARES A PUBLIC ROW YET, so the scan of extensions/*.pl
# proves nothing by itself. The rule is therefore a function, and the lint proves
# the function against fixture rows first: each bad row fails it, naming the
# fault, and a good one passes. The shipped descriptors are then run through the
# same function, each one's --describe, as 201 does.
use strict;
use warnings;
use Test::More;
use JSON::PP qw(decode_json);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root);

# The faults of one api_actions row, as sentences; none for a row that is not
# PUBLIC or one that is sound.
sub public_row_faults {
    my ($r) = @_;
    return () unless ref $r eq 'HASH' && !ref( $r->{gate} // [] ) && ( $r->{gate} // '' ) eq 'PUBLIC';
    my @f;
    push @f, 'has no title' unless defined $r->{title} && !ref $r->{title} && length $r->{title};
    push @f, 'has no public_reason' unless defined $r->{public_reason} && !ref $r->{public_reason} && length $r->{public_reason};
    push @f, 'says sensitive without mutates' if $r->{sensitive} && !$r->{mutates};
    push @f, 'takes a parameter named method'
        if grep { ref $_ eq 'HASH' && ( $_->{name} // '' ) eq 'method' } @{ ref $r->{params} eq 'ARRAY' ? $r->{params} : [] };
    return @f;
}

# --- the rule, proved against fixture rows ---------------------------------------
my %good = (
    name => 'x-find', mcp => 'x_find', gate => 'PUBLIC', public_reason => 'it reads what every visitor sees',
    title => 'Find a thing', params => [ { name => 'q', in => 'query' } ],
);
is_deeply( [ public_row_faults( {%good} ) ], [], 'a good PUBLIC read passes' );
is_deeply( [ public_row_faults( { %good, mutates => 1, sensitive => 1 } ) ], [], 'and a good sensitive write' );
is_deeply( [ public_row_faults( { %good, mutates => 1 } ) ], [], 'and a plain write' );
my %bad = (
    'no title'              => [ { %good, title => undef },                         qr/no title/ ],
    'an empty title'        => [ { %good, title => '' },                            qr/no title/ ],
    'no public_reason'      => [ { %good, public_reason => undef },                 qr/no public_reason/ ],
    'sensitive, no mutates' => [ { %good, sensitive => 1 },                         qr/sensitive without mutates/ ],
    'a method parameter'    => [ { %good, params => [ { name => 'method', in => 'body' } ] }, qr/parameter named method/ ],
);
for my $what ( sort keys %bad ) {
    my ( $row, $why ) = @{ $bad{$what} };
    my @f = public_row_faults($row);
    ok( scalar @f, "a PUBLIC row with $what fails" );
    like( join( '; ', @f ), $why, "and says why ($what)" );
}
is_deeply( [ public_row_faults( { %good, gate => 'ALWAYS', title => undef, params => [ { name => 'method' } ] } ) ], [],
    'a row that is not PUBLIC is not this lint\'s' );

# --- the shipped extensions -------------------------------------------------------
my $root       = repo_root();
my @extensions = sort glob( $root . '/extensions/*.pl' );
cmp_ok( scalar @extensions, '>=', 10, 'the extension set is present' );
my $rows = 0;
for my $p (@extensions) {
    ( my $base = $p ) =~ s{.*/}{};
    my $out = qx{$^X "$p" --describe 2>/dev/null};
    my $d   = eval { decode_json($out) };
    unless ( ref $d eq 'HASH' ) {
        fail("$base: --describe did not produce a descriptor");
        next;
    }
    my $owns = ref $d->{owns} eq 'HASH' ? $d->{owns} : {};
    my $hooks = ref $owns->{hooks} eq 'HASH' ? $owns->{hooks} : {};
    my @faults;
    for my $r ( @{ ref $hooks->{api_actions} eq 'ARRAY' ? $hooks->{api_actions} : [] } ) {
        next unless ref $r eq 'HASH';
        $rows++ if ( $r->{gate} // '' ) eq 'PUBLIC';
        push @faults, map { "'" . ( $r->{name} // '?' ) . "' $_" } public_row_faults($r);
    }
    is_deeply( \@faults, [], "$base: every PUBLIC row has a title, a class and no method parameter" );
}
diag("PUBLIC rows declared by the shipped extensions: $rows");

done_testing();
