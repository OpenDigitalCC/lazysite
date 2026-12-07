#!/usr/bin/perl
# SM1526: a select, radio or checklist field accepts only a value its form offered.
#
# Seen on a 0.17.2 site: three submissions stored '-- Select --' (the placeholder
# LABEL, which a browser never posts: its value is "") in two select fields. The
# handler checked required, type, max and pattern and nothing checked a chooser's
# value against its options.
#
# THE SIDECAR COMES FROM A REAL RENDER (as t/unit/forms/31 does), so the options
# the handler holds a value to are the ones the renderer parsed - the same
# _form_options - and the page's own <option> values are read back from the HTML
# and every one of them is posted, so "a value the rendered form offers is always
# accepted" is measured, not assumed. validate_fields is lifted, as in 31.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use JSON::PP   qw(decode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root site_tempdir setup_test_site run_processor);

my $root = repo_root();
my $doc  = site_tempdir();
setup_test_site($doc);
make_path("$doc/lazysite/forms");

open my $cf, '>', "$doc/lazysite/forms/poll.conf" or die $!;
print {$cf} "targets:\n  - handler: local-storage\n";
close $cf;

# Options with a space, a comma inside quotes, an ampersand, a slash,
# a semicolon and a non-ASCII letter: every one must round-trip.
open my $pg, '>:utf8', "$doc/poll.md" or die $!;
print {$pg} <<"PAGE";
---
title: Poll
form: poll
---
:::form
topic    | Topic    | required select:Sales enquiry, "Smith, John", R&D / Labs, Caf\x{e9} au lait
size     | Size     | radio:Small, Large (L), 10-20 units
extras   | Extras   | checklist:Gift wrap, Rush; same day, Plain
parts    | Parts    | checklist-qty:Bolt, Nut (M4)
loose    | Loose    | select:Red, Green
need     | Need     | required radio:Yes, No
pick     | Pick     | required checklist:Only
submit   | Send     |
:::
PAGE
close $pg;

my $html = run_processor( $doc, '/poll' );
like( $html, qr/<form /, 'the page rendered a form' ) or TestHelper::cannot_run($html);

my $rules_path = "$doc/lazysite/forms/poll.rules";
ok( -f $rules_path, 'rendering wrote the rules sidecar' ) or TestHelper::cannot_run('no sidecar');
my $spec = decode_json( do { open my $fh, '<:raw', $rules_path or die $!; local $/; <$fh> } );
my %by = map { $_->{name} => $_ } @{ $spec->{fields} };

subtest 'the sidecar records the options the render parsed' => sub {
    is_deeply( $by{size}{options}, [ 'Small', 'Large (L)', '10-20 units' ], 'radio options' );
    is( $by{size}{choice},   'one',  'a radio takes one value' );
    is( $by{extras}{choice}, 'many', 'a checklist takes several' );
    is( $by{parts}{qty},     1,      'checklist-qty says so' );
    ok( !$by{extras}{qty}, 'a plain checklist does not' );
    is( $by{topic}{required}, 1, 'required is still recorded' );
    ok( ( grep { $_ eq 'Smith, John' } @{ $by{topic}{options} } ), 'a quoted comma stays one option' );
};

# --- the handler's own sub ----------------------------------------------------
my $src = do { open my $fh, '<:raw', "$root/extensions/form-handler.pl" or die $!; local $/; <$fh> };
my %lift;
for my $n (qw(reject_invalid validate_fields refuse refusal_text)) {
    ( $lift{$n} ) = $src =~ /^(sub \Q$n\E \{.*?^\})/ms or TestHelper::cannot_run("could not lift $n");
}
# Not a BAIL: a handler without it (the code before SM1526) must FAIL the assertions below, not stop the file.
( $lift{value_is_offered} ) = $src =~ /^(sub value_is_offered \{.*?^\})/ms;
$lift{value_is_offered} //= '';
my ($table) = $src =~ /^(our %REFUSAL_SAID = \(.*?\n\);)/ms or TestHelper::cannot_run('no %REFUSAL_SAID');

our @REJECTED;
{
    ## no critic
    eval "package FV;
        use strict; use warnings;
        use JSON::PP;
        our \$FORMS_DIR;
        our \$INVALID_REASON = '';
        sub reject_user { push \@main::REJECTED, [ \$_[0], \$INVALID_REASON ]; die \"USER\\n\" }
        $table
        $lift{refusal_text}
        $lift{refuse}
        $lift{reject_invalid}
        $lift{value_is_offered}
        $lift{validate_fields}
        1;
    " or TestHelper::cannot_run("could not compile the lifted subs: $@");
}
{
    no warnings 'once';
    $FV::FORMS_DIR = "$doc/lazysite/forms";
}
unshift @INC, "$root/lib";

# Reasons come back one per refused field, because reject_user dies on the first.
sub refusals {
    my (%post) = @_;
    @REJECTED = ();
    eval { FV::validate_fields( 'poll', \%post ) };
    return [@REJECTED];
}

my %GOOD = ( topic => 'Sales enquiry', size => 'Large (L)', need => 'Yes', pick => 'Only' );

is( scalar @{ refusals( %GOOD, topic => '' ) }, 1, 'the lifted sub reaches the sidecar (an empty required select is refused)' )
    or TestHelper::cannot_run('validate_fields is not reading the rules; the rest would pass vacuously');

subtest 'a good submission passes' => sub {
    is_deeply( refusals(%GOOD), [], 'nothing refused' );
};

subtest 'every value the rendered page offers is accepted' => sub {
    # Read back from the HTML, so the check follows the renderer and not the
    # options this file believes it wrote. HTML-unescape as a browser does.
    my %offered;
    while ( $html =~ /<option value="([^"]+)">/g )                                { push @{ $offered{select} }, $1 }
    while ( $html =~ /<input type="radio" name="size"[^>]*value="([^"]*)"/g )     { push @{ $offered{size} },   $1 }
    my @topics = map { _unesc($_) } @{ $offered{select} };
    cmp_ok( scalar @topics, '>=', 6, 'the page offers the options (topic and loose)' );
    for my $v (@topics) {
        next unless grep { $_ eq $v } @{ $by{topic}{options} };
        is_deeply( refusals( %GOOD, topic => $v ), [], "topic offered: $v" );
    }
    for my $v ( map { _unesc($_) } @{ $offered{size} } ) {
        is_deeply( refusals( %GOOD, size => $v ), [], "size offered: $v" );
    }
    for my $v ( 'Smith, John', 'R&D / Labs', "Caf\x{e9} au lait" ) {
        is_deeply( refusals( %GOOD, topic => $v ), [], "topic with punctuation or non-ASCII: $v" );
    }
    ok( ( grep { $_ eq 'Smith, John' } @topics ), 'and the page really offered the comma option' );
};

sub _unesc {
    my ($s) = @_;
    $s =~ s/&quot;/"/g;
    $s =~ s/&lt;/</g;
    $s =~ s/&gt;/>/g;
    $s =~ s/&amp;/&/g;
    return $s;
}

subtest 'select: the placeholder label and a made-up value are refused' => sub {
    for my $bad ( '-- Select --', 'sales enquiry', 'Sales enquiry ', 'Elsewhere' ) {
        my $r = refusals( %GOOD, topic => $bad );
        is( scalar @$r, 1, "refused: '$bad'" );
        is( $r->[0][1], 'field_option', 'as an option breach' );
        like( $r->[0][0], qr/'topic'/, 'naming the field' );
    }
};

subtest 'an empty value: optional accepted, required refused' => sub {
    is_deeply( refusals( %GOOD, loose => '' ), [], 'an optional select, empty' );
    is_deeply( refusals(%GOOD), [], 'an optional select, absent' );
    is( refusals( %GOOD, topic => '' )->[0][1], 'field_required', 'a required select, empty' );
    is( refusals( %GOOD, need => '' )->[0][1], 'field_required', 'a required radio, empty' );
    is_deeply( refusals( %GOOD, extras => '' ), [], 'an optional checklist, empty' );
};

subtest 'radio' => sub {
    is_deeply( refusals( %GOOD, need => 'No' ), [], 'a declared option' );
    my $r = refusals( %GOOD, need => '-- Select --' );
    is( $r->[0][1], 'field_option', 'the placeholder label is refused' );
    is( refusals( %GOOD, size => 'Medium' )->[0][1], 'field_option', 'an undeclared value is refused' );
};

subtest 'checklist: each ticked value must be an option' => sub {
    is_deeply( refusals( %GOOD, extras => 'Plain' ),                       [], 'one option' );
    is_deeply( refusals( %GOOD, extras => 'Gift wrap; Plain' ),            [], 'two options joined as the handler joins them' );
    is_deeply( refusals( %GOOD, extras => 'Rush; same day' ),              [], 'one option that itself contains "; "' );
    is_deeply( refusals( %GOOD, extras => 'Rush; same day; Gift wrap' ),   [], 'and followed by another' );
    is( refusals( %GOOD, extras => 'Gift wrap; Elsewhere' )->[0][1], 'field_option', 'one bad value among good ones' );
    is( refusals( %GOOD, extras => 'Gift wrap;' )->[0][1], 'field_option', 'a dangling separator' );
    is( refusals( %GOOD, extras => '-- Select --' )->[0][1], 'field_option', 'the placeholder label' );
    is( refusals( %GOOD, extras => 'Gift wrap=2' )->[0][1], 'field_option', 'a quantity on a plain checklist' );
};

subtest 'checklist-qty: an option may carry =N' => sub {
    is_deeply( refusals( %GOOD, parts => 'Bolt=3; Nut (M4)' ), [], 'quantity and plain' );
    is_deeply( refusals( %GOOD, parts => 'Nut (M4)=12' ), [], 'a quantity alone' );
    is( refusals( %GOOD, parts => 'Washer=3' )->[0][1], 'field_option', 'an undeclared option with a quantity' );
    is( refusals( %GOOD, parts => 'Bolt=x' )->[0][1], 'field_option', 'a non-numeric quantity' );
};

subtest 'a single-box required checklist still refuses empty, and accepts its box' => sub {
    is( refusals( %GOOD, pick => '' )->[0][1], 'field_required', 'empty' );
    is( refusals( %GOOD, pick => 'Other' )->[0][1], 'field_option', 'a value that is not the box' );
};

subtest 'a long value of near-matches is refused promptly' => sub {
    my $v = join '; ', ('Gift wrap') x 5000;
    my $t = time;
    is_deeply( refusals( %GOOD, extras => $v ), [], 'a long list of valid options passes' );
    my $bad = $v . '; x';
    is( refusals( %GOOD, extras => $bad )->[0][1], 'field_option', 'and one bad tail is refused' );
    cmp_ok( time - $t, '<', 20, 'without pathological time' );
};

subtest 'a form with a non-ASCII option is still enforced at all' => sub {
    # The rules file holds "Café"; read through a :utf8 layer decode_json died
    # and the whole form enforced nothing.
    is( refusals( %GOOD, need => 'Maybe' )->[0][1], 'field_option', 'a refusal happens beside the non-ASCII option' );
};

done_testing();
