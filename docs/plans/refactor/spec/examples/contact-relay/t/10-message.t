#!/usr/bin/perl
# Unit tests of the pure message rules. Needs nothing but Test::More: this file
# runs today (prove -I examples/contact-relay/lib examples/contact-relay/t/10-message.t);
# the other test files need the module test kit.
use strict;
use warnings;
use utf8;
use Test::More;
use Lazysite::Mod::ContactRelay::Message ();

my $M = 'Lazysite::Mod::ContactRelay::Message';
my $normalise = $M->can('normalise');

subtest 'a valid message is accepted and trimmed' => sub {
    my ( $m, $e, $spam ) = $normalise->( { name => '  Ada  ', email => 'ada@example.org', message => "Hello\r\nthere" } );
    is_deeply $e, [], 'no errors';
    ok !$spam, 'not spam';
    is $m->{name}, 'Ada', 'name trimmed';
    is $m->{message}, "Hello\nthere", 'CR LF becomes LF in the message';
};

subtest 'required fields, lengths and the address' => sub {
    my ( undef, $e ) = $normalise->( {} );
    is_deeply [ map { "$_->{field}:$_->{code}" } @$e ], [qw(name:required email:required message:required)], 'all three required';
    ( undef, $e ) = $normalise->( { name => 'x' x 101, email => 'a@b.example', message => 'm' } );
    is_deeply [ map { "$_->{field}:$_->{code}" } @$e ], ['name:too_long'], 'name over 100 characters';
    ( undef, $e ) = $normalise->( { name => 'n', email => 'not an address', message => 'm' } );
    is_deeply [ map { "$_->{field}:$_->{code}" } @$e ], ['email:email'], 'malformed address';
    ( undef, $e ) = $normalise->( { name => 'n', email => 'a@b.example', message => 'm' x 5001 } );
    is_deeply [ map { "$_->{field}:$_->{code}" } @$e ], ['message:too_long'], 'message over 5000 characters';
};

subtest 'no header break through name or address' => sub {
    for my $f (qw(name email)) {
        my %form = ( name => 'n', email => 'a@b.example', message => 'm' );
        $form{$f} .= "\r\nBcc: victim\@example.org";
        my ( undef, $e ) = $normalise->( \%form );
        is_deeply [ map { "$_->{field}:$_->{code}" } @$e ], ["$f:line_break"], "line break in $f refused";
    }
};

subtest 'control characters and repeated fields' => sub {
    my ( $m, $e ) = $normalise->( { name => [ "Ada\x{7}", 'Eve' ], email => 'a@b.example', message => "a\x{0}b\tc" } );
    is_deeply $e, [], 'no errors';
    is $m->{name}, 'Ada', 'first value of a repeated field, bell removed';
    is $m->{message}, "ab\tc", 'NUL removed, tab kept';
    ( $m, $e ) = $normalise->( { name => 'Zoë', email => 'z@b.example', message => 'ünïcode' } );
    is $m->{name}, 'Zoë', 'characters outside ASCII kept';
};

subtest 'the honeypot marks spam' => sub {
    my ( undef, undef, $spam ) = $normalise->( { name => 'n', email => 'a@b.example', message => 'm', website => 'http://spam.example' } );
    ok $spam, 'a filled honeypot is spam';
};

subtest 'return path is same-site only' => sub {
    my $sr = $M->can('safe_return');
    is $sr->('/contact'),              '/contact', 'a site path is kept';
    is $sr->('//evil.example/x'),      '/',        'protocol-relative refused';
    is $sr->('https://evil.example/'), '/',        'absolute URL refused';
    is $sr->('/a/../../etc'),          '/',        'dot-dot refused';
    is $sr->("/a\r\nLocation: x"),     '/',        'line break refused';
    is $sr->(undef),                   '/',        'absent gives /';
};

subtest 'references round-trip and reject anything else' => sub {
    my $nonce = 'a' x 32;
    my $tag   = 'b' x 32;
    my $ref   = $M->can('format_ref')->( 1765440000, $nonce, $tag );
    is_deeply $M->can('parse_ref')->($ref), { issued => 1765440000, nonce_hex => $nonce, tag_hex => $tag }, 'parsed back';
    is $M->can('parse_ref')->("$ref "), undef, 'trailing space refused';
    is $M->can('parse_ref')->('CR-1-x-y'), undef, 'short fields refused';
    is $M->can('ref_message')->( 5, 'ff' ), 'contact-relay-ref|5|ff', 'signed text is fixed';
};

subtest 'done location carries only closed-set values' => sub {
    my $dl = $M->can('done_location');
    is $dl->( 'sent', undef, '/contact us' ), '/contact-relay/done?outcome=sent&back=/', 'invalid back becomes /';
    is $dl->( 'rate', undef, '/contact' ), '/contact-relay/done?outcome=rate&back=/contact', 'valid back kept';
    ok !eval { $dl->( 'hacked', undef, '/' ); 1 }, 'an unknown outcome dies';
};

subtest 'webhook URL is https only' => sub {
    my $vw = $M->can('valid_webhook');
    ok $vw->('https://hooks.example.org/in/abc?x=1'), 'https accepted';
    ok !$vw->('http://hooks.example.org/in'), 'http refused';
    ok !$vw->('https://user:pw@hooks.example.org/'), 'user part refused';
    ok !$vw->("https://hooks.example.org/\n"), 'line break refused';
};

subtest 'payload shape' => sub {
    my $p = $M->can('payload')->( { name => 'n', email => 'e@x.example', message => 'm' }, 'CR-1', 'www.example.org', 7 );
    is_deeply $p, { site => 'www.example.org', ref => 'CR-1', received => 7, name => 'n', email => 'e@x.example', message => 'm' }, 'fields';
};

done_testing;
