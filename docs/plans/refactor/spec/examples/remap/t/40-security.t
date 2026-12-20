#!/usr/bin/perl
# Module-specific security cases, on top of the generic hostile-input, CSRF,
# canary-secret and capability-denial checks the conformance suite runs.
use strict;
use warnings;
use Test::More;
use Lazysite::Module::Test qw(test_site hostile_strings);

my $site = test_site(
    modules => ['remap'],
    stores  => { 'remap/rules.conf' => "www.example.com /web https://backend.example.com\n" },
);

subtest 'the destination never comes from the request (open redirect)' => sub {
    for my $q ( 'to=https://evil.example', 'next=//evil.example', 'url=javascript:alert(1)' ) {
        my $res = $site->request( GET => "/web/x?$q", host => 'www.example.com' );
        like $res->header('Location'), qr{\Ahttps://backend\.example\.com/x\?}, "host fixed by the rule for ?$q";
    }
};

subtest 'nothing from the request breaks out of the Location header' => sub {
    for my $s ( hostile_strings('path') ) {
        my $res = $site->request( GET => "/web/$s", host => 'www.example.com' );
        my $loc = $res->header('Location') // '';
        unlike $loc, qr/[\r\n]/, 'no line break in Location';
        ok !$res->has_header('Set-Cookie'), 'no header injected';
    }
};

subtest 'a save cannot plant a dangerous destination' => sub {
    for my $d ( '//evil.example', 'javascript:alert(1)', "https://x.example\r\nSet-Cookie: a=b", 'https://x.example/"><script>' ) {
        my $r = $site->action( 'remap-save', as => $site->operator,
            params => { host => 'www.example.com', rules => [ { prefix => '/p', destination => $d } ] } );
        is $r->{kind}, 'invalid', "refused: $d";
    }
};

subtest 'the redirect body escapes the location' => sub {
    $site->write_store( 'remap/rules.conf', "www.example.com /q /a?b=1&c=2\n" );
    my $res = $site->request( GET => '/q', host => 'www.example.com' );
    like $res->body, qr/b=1&amp;c=2/, 'the core escapes the location in the HTML body it writes';
};

done_testing;
