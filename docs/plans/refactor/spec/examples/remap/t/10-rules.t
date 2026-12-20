#!/usr/bin/perl
# Unit tests of the pure rules logic. Needs nothing but Test::More: this file runs
# today (perl -Ilib t/10-rules.t); the other test files need the module test kit.
use strict;
use warnings;
use Test::More;
use Lazysite::Mod::Remap::Rules ();

my $R = 'Lazysite::Mod::Remap::Rules';

subtest 'a valid file parses in file order' => sub {
    my ( $rules, $errors ) = $R->can('parse_rules')->(<<'EOT');
# comment
www.example.com  /web       https://backend.example.com
WWW.EXAMPLE.COM  /helpdesk/ https://backend.example.com/helpdesk  301
www.example.com  /old       /new
EOT
    is_deeply $errors, [], 'no errors';
    is scalar @$rules, 3, 'three rules';
    is $rules->[1]{host},   'www.example.com', 'host lower-cased';
    is $rules->[1]{prefix}, '/helpdesk',       'trailing slash dropped';
    is $rules->[1]{code},   301,               'explicit 301 kept';
    is $rules->[0]{code},   302,               '302 is the default';
};

subtest 'each malformed line is named and is not a rule' => sub {
    my @cases = (
        [ 'www.example.com /web'                                   => 'fields' ],
        [ 'not_a_host /web https://x.example'                       => 'host' ],
        [ 'www.example.com web https://x.example'                   => 'prefix' ],
        [ 'www.example.com /a/../b https://x.example'               => 'prefix' ],
        [ 'www.example.com /web //evil.example'                     => 'destination' ],
        [ 'www.example.com /web javascript:alert(1)'                => 'destination' ],
        [ 'www.example.com /web https://x.example 307'              => 'status' ],
        [ "www.example.com /web https://x.example\nwww.example.com /web/ https://y.example" => 'duplicate' ],
    );
    for my $c (@cases) {
        my ( $rules, $errors ) = $R->can('parse_rules')->( $c->[0] );
        is $errors->[-1]{code}, $c->[1], "refused as $c->[1]: $c->[0]";
    }
};

subtest 'matching is on a segment boundary and keeps path and query' => sub {
    my ($rules) = $R->can('parse_rules')->("www.example.com /web https://b.example/base?x=1\n");
    my $m = $R->can('match_rule');
    my ( $r, $loc ) = $m->( $rules, 'www.example.com', '/web/login', 'y=2' );
    is $loc, 'https://b.example/base/login?x=1&y=2', 'remainder and both queries kept';
    ok !scalar( () = $m->( $rules, 'www.example.com', '/website-terms', '' ) ), 'no match off a segment boundary';
    ok !scalar( () = $m->( $rules, 'other.example.com', '/web', '' ) ),      'other host does not match';
    ( $r, $loc ) = $m->( $rules, 'www.example.com', "/web/a\r\nSet-Cookie:x", '' );
    unlike $loc, qr/[\r\n]/, 'line breaks never reach a Location';
};

done_testing;
