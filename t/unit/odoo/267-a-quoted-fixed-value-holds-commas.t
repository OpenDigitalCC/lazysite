#!/usr/bin/perl
# SM1542 (n964, from the BOOM Lab demo shop): a `fixed:` value may hold a comma
# list. The list is `name=value` pairs separated by commas, so a binding could not
# pin `fields=name,street,city`. A value written in double quotes now holds its
# commas; inside the quotes `\"` is a quote and `\\` a backslash, any other
# backslash and an unterminated quote are refused, and a value NOT in quotes is
# read exactly as before. The binding the editor saves reads back unchanged.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(site_tempdir);
use OdooTest   qw(enable_odoo quiet);

use Lazysite::Odoo::Binding ();
use Lazysite::Handlers      ();

sub parse { return Lazysite::Odoo::Binding::parse( { id => 'b', operation => 'core.read', @_ } ) }

subtest 'a quoted value holds its commas' => sub {
    my ( $b, $why ) = parse( fixed => 'model=res.partner, fields="name,street,city"' );
    ok( $b, 'it parses' ) or diag $why;
    is( $b->{fixed}{fields}, 'name,street,city', 'the value is the whole list' );
    is( $b->{fixed}{model},  'res.partner',      'the pair before it is as it was' );

    ( $b, $why ) = parse( fixed => 'fields="a, b ,c",model=res.partner' );
    is( $b->{fixed}{fields}, 'a, b ,c', 'blanks inside the quotes are kept' );
    is( $b->{fixed}{model},  'res.partner', 'and a pair after it is read' );

    ( $b, $why ) = parse( fixed => 'fields="name" , model=x' );
    is( $b->{fixed}{fields}, 'name', 'a quoted value with no comma' );
    is( $b->{fixed}{model},  'x',    'blanks around the separator are the separator' );
};

subtest 'escapes inside the quotes' => sub {
    my ( $b, $why ) = parse( fixed => 'note="say \"hi\", then \\\\ go"' );
    ok( $b, 'it parses' ) or diag $why;
    is( $b->{fixed}{note}, 'say "hi", then \\ go', '\" is a quote and \\\\ a backslash' );
};

subtest 'what is refused' => sub {
    my %bad = (
        'an unterminated quote'              => [ 'fields="name,street',           qr/no closing quote/ ],
        'a backslash that is not an escape'  => [ 'fields="na\me"',               qr/backslash/ ],
        'a trailing backslash'               => [ 'fields="name\\',                qr/backslash|closing quote/ ],
        'text after the closing quote'       => [ 'fields="a"b,model=x',           qr/after the closing quote/ ],
        'an empty quoted value'              => [ 'fields=""',                     qr/is not name=value/ ],
    );
    for my $what ( sort keys %bad ) {
        my ( $text, $re ) = @{ $bad{$what} };
        my ( $b, $why, $field ) = parse( fixed => $text );
        ok( !$b, "$what is refused" );
        like( $why // '', $re, '  and says why' );
        is( $field, 'fixed', '  naming the field' );
    }
};

subtest 'a value without quotes is read as it always was' => sub {
    my ( $b, $why ) = parse( fixed => 'a=1, b=two words ,c=3,' );
    ok( $b, 'it parses' ) or diag $why;
    is_deeply( $b->{fixed}, { a => 1, b => 'two words', c => 3 }, 'the same pairs as before' );

    ( $b, $why ) = parse( fixed => 'model=res.partner,fields=name,street,city' );
    ok( !$b, 'the unquoted comma list is still refused' );
    like( $why, qr/'street' is not name=value/, 'in the same words' );

    ( $b, $why ) = parse( fixed => 'a=b"c"' );
    is( $b->{fixed}{a}, 'b"c"', 'a quote inside an unquoted value is a character' );

    ( $b, $why ) = parse( fixed => 'a=b=c' );
    is( $b->{fixed}{a}, 'b=c', 'so is a second equals sign' );
};

subtest 'the lists the rule reaches' => sub {
    # params: its values are parameter names, which never hold a comma
    my ( $b, $why ) = parse( params => 'q="query"' );
    ok( $b, 'params reads a quoted name' ) or diag $why;
    is( $b->{params}{q}, 'query', 'as the name' );
    ( $b, $why ) = parse( params => 'q="a,b"' );
    ok( !$b, 'a comma is never a parameter name' );
    like( $why, qr/'a,b' is not a parameter name/, 'and is said so' );

    # file_params: its values are parameter names too
    ( $b, $why ) = parse( file_params => 'photo="a,b"', file_max_kb => 100 );
    ok( !$b, 'file_params holds no comma either' );
};

subtest 'the editor, the control API and MCP save it and read it back unchanged' => sub {
    my $d = site_tempdir();
    enable_odoo($d);
    local $Lazysite::Handlers::DOCROOT = $d;
    my $fixed = 'model=res.partner, fields="name,street,city", note="a \"q\" and \\\\"';
    my ( undef, $r ) = quiet( sub {
            Lazysite::Handlers::action_handler_save(
                { type => 'odoo', id => 'rt', name => 'rt', operation => 'core.read', fixed => $fixed },
                unconstrained => 1 );
    } );
    ok( $r->{ok}, 'the shared save accepts it' ) or diag explain $r;
    my $h = Lazysite::Handlers::find_handler( Lazysite::Handlers::read_handlers(), 'rt' );
    ok( $h, 'it is stored' );
    is( $h->{fixed}, $fixed, 'and read back as it was written' );
    my ($b) = Lazysite::Odoo::Binding::parse($h);
    is( $b->{fixed}{fields}, 'name,street,city', 'the stored binding parses to the list' );
    is( $b->{fixed}{note},   'a "q" and \\',     'escapes included' );

    # saving the stored binding again (an edit that changes nothing) changes nothing
    ( undef, $r ) = quiet( sub {
            Lazysite::Handlers::action_handler_save( { %$h, type => 'odoo', id => 'rt', name => 'rt' }, unconstrained => 1 );
    } );
    ok( $r->{ok}, 'saved again' ) or diag explain $r;
    $h = Lazysite::Handlers::find_handler( Lazysite::Handlers::read_handlers(), 'rt' );
    is( $h->{fixed}, $fixed, 'the same text after a second save' );

    ( undef, $r ) = quiet( sub {
            Lazysite::Handlers::action_handler_save(
                { type => 'odoo', id => 'bad', name => 'bad', operation => 'core.read', fixed => 'fields="a,b' },
                unconstrained => 1 );
    } );
    ok( !$r->{ok}, 'an unterminated quote is refused at save' );
    is( $r->{field}, 'fixed', 'naming the field' );
};

done_testing();
