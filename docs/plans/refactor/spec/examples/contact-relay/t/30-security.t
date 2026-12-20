#!/usr/bin/perl
# Module-specific security cases, on top of the generic hostile-input, CSRF,
# canary-secret and capability-denial checks the conformance suite runs (C-11,
# C-12, C-13, C-16).
use strict;
use warnings;
use Test::More;
use Lazysite::Module::Test qw(test_site fake_http hostile_strings canary_secret);

my $HOOK   = 'https://hooks.example.org/in/contact';
my $canary = canary_secret();
my $http   = fake_http( "POST $HOOK" => { status => 204 } );
my $site   = test_site(
    modules => ['contact-relay'],
    http    => $http,
    conf    => { contact_relay_webhook_url => $HOOK },
    secrets => { 'contact-relay/webhook_token' => $canary },
);
my %ok = ( return => '/c', name => 'n', email => 'e@x.example', message => 'm' );
my $vt = sub { $site->visitor_token( 'contact-relay', age_s => 10 ) };

subtest 'cross-site and token failures are refused by core before the handler' => sub {
    my $calls0 = $site->module_calls('contact-relay')->{'request.route:send'} // 0;
    my @cases = (
        [ 'no token',           { %ok } ],
        [ 'forged token',       { %ok, lzs_vt => 'vt1.contact-relay.1.' . ( '0' x 32 ) . '.' . ( '0' x 32 ) } ],

        [ 'token too old',      { %ok, lzs_vt => $site->visitor_token( 'contact-relay', age_s => 7300 ) } ],
        [ 'other form token',   { %ok, lzs_vt => $site->visitor_token( 'other-form', age_s => 10 ) } ],
        [ 'other host token',   { %ok, lzs_vt => $site->visitor_token( 'contact-relay', age_s => 10, host => 'other.example.org' ) } ],
    );
    for my $c (@cases) {
        my $res = $site->request( POST => '/contact-relay/send', host => 'www.example.org', form => $c->[1] );
        is $res->status, 403, "$c->[0]: 403";
    }
    my $res = $site->request( POST => '/contact-relay/send', host => 'www.example.org', form => { %ok, lzs_vt => $vt->() },
        headers => { Origin => 'https://evil.example' } );
    is $res->status, 403, 'a cross-site Origin is refused';
    $res = $site->request( POST => '/contact-relay/send', host => 'www.example.org', form => { %ok, lzs_vt => $vt->() },
        headers => { 'Sec-Fetch-Site' => 'cross-site' } );
    is $res->status, 403, 'Sec-Fetch-Site cross-site is refused';
    is( ( $site->module_calls('contact-relay')->{'request.route:send'} // 0 ), $calls0, 'the handler never ran' );
};

subtest 'nothing from the request breaks out of the Location header or the done page' => sub {
    for my $s ( hostile_strings('param') ) {
        my $res = $site->request( POST => '/contact-relay/send', host => 'www.example.org',
            form => { %ok, lzs_vt => $vt->(), return => $s, name => $s } );
        unlike( ( $res->header('Location') // '' ), qr/[\r\n]|\A\/\/|\A[a-z]+:/i, 'Location stays a same-site path' );
        my $done = $site->request( GET => "/contact-relay/done?outcome=$s&ref=$s&back=$s", host => 'www.example.org' );
        unlike $done->body, qr/<script|on\w+=|javascript:/i, 'the done page reflects nothing unescaped';
    }
};

subtest 'the webhook token never leaves towards anyone but the webhook' => sub {
    $site->request( POST => '/contact-relay/send', host => 'www.example.org', form => { %ok, lzs_vt => $vt->() } );
    my @calls = $http->calls;
    is $calls[-1]{headers}{authorization}, "Bearer $canary", 'sent to the configured webhook';
    unlike join( "\n", $site->log_lines ), qr/\Q$canary\E/, 'not in the module or core logs';
    unlike join( "\n", map { $_->body } $site->request( GET => '/contact-relay/done?outcome=sent', host => 'www.example.org' ) ),
        qr/\Q$canary\E/, 'not in any response';
};

subtest 'egress only to the configured host' => sub {
    $site->set_conf( contact_relay_webhook_url => 'https://other.example.net/in' );
    my $res = $site->request( POST => '/contact-relay/send', host => 'www.example.org', form => { %ok, lzs_vt => $vt->() } );
    like $res->header('Location'), qr/outcome=retry/, 'a host the recorder does not know fails as a remote failure';
    is( scalar( grep { $_->{url} =~ /other\.example\.net/ } $http->calls ), 1, 'and the call went to the newly configured host only' );
    $site->set_conf( contact_relay_webhook_url => 'http://hooks.example.org/in' );
    is $site->conf_get('contact_relay_webhook_url'), 'https://other.example.net/in', 'an http URL is refused at save (validate)';
};

subtest 'the reference cannot be minted without core' => sub {
    my $trace = $site->ctx_trace('contact-relay');
    ok( ( grep { $_->{service} eq 'crypto' && $_->{method} eq 'sign' } @$trace ), 'references are signed by core' );
    ok( !( grep { $_->{service} eq 'secrets' && $_->{method} eq 'get' && ( $_->{args}[0] // '' ) eq 'ref' } @$trace ),
        'the module never reads key material' );
};

done_testing;
