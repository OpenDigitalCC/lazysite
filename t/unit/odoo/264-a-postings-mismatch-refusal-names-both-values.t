#!/usr/bin/perl
# n944 (OOM 0.48): THE ONE REFUSAL TEXT THAT TRAVELS. OOM's pay.record refuses postings that are not the
# provider's own as `postings-mismatch`, and its message names both values ("journal_id: given 7, the
# provider's journal is 6"), which is what the operator needs to correct the setting. Lazysite::Odoo::fault
# keeps every refusal's text in the log (SM1158's t/unit/odoo/263), and passes this one's, through the same
# filter as a usage text: a path, a token or a secret's name withholds it.
#
# Sabotage: pass every refusal's text (263 goes red); pass none (the first subtest goes red).
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use OdooTest qw(oom_or_skip);

BEGIN { oom_or_skip() }
use Odoo::Error;
use Lazysite::Odoo ();

$ENV{LAZYSITE_LOG_LEVEL} = 'FATAL';

subtest 'postings-mismatch carries OOM\'s sentence' => sub {
    my $f = Lazysite::Odoo::fault( Odoo::Error->new( kind => 'refused', code => 'postings-mismatch',
            message => "journal_id: given 7, the provider's journal is 6" ) );
    is_deeply( [ @$f{qw(ok kind code)} ], [ 0, 'refused', 'postings-mismatch' ], 'refused, with its code' );
    is( $f->{message}, "journal_id: given 7, the provider's journal is 6", 'and both values' );
};

subtest 'a text with a path in it is withheld, and no other refusal passes its text' => sub {
    my $f = Lazysite::Odoo::fault( Odoo::Error->new( kind => 'refused', code => 'postings-mismatch', message => 'see /srv/odoo/x.py' ) );
    ok( !exists $f->{message}, 'withheld' );
    $f = Lazysite::Odoo::fault( Odoo::Error->new( kind => 'refused', code => 'provider-disabled', message => 'the provider is disabled' ) );
    ok( !exists $f->{message}, 'provider-disabled: no text' );
};

done_testing();
