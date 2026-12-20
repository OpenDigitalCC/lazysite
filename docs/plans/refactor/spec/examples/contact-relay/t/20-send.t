#!/usr/bin/perl
# Black-box behaviour of the send route, through the CGI and the FastCGI
# adapters. The webhook is the kit's HTTP recorder: a test that reaches the
# network fails (C-17).
use strict;
use warnings;
use Test::More;
use Lazysite::Module::Test qw(test_site fake_http);

my $HOOK = 'https://hooks.example.org/in/contact';

for my $mode (qw(cgi pool)) {
    subtest "adapter $mode" => sub {
        my $http = fake_http( "POST $HOOK" => { status => 204 } );
        my $site = test_site(
            modules => ['contact-relay'],
            mode    => $mode,
            http    => $http,
            now     => 1_765_440_000,
            content => { 'contact.md' => "---\ntitle: Contact\n---\n::: contact-relay\n:::\n" },
            conf    => { contact_relay_webhook_url => $HOOK, contact_relay_per_hour => 2 },
            secrets => { 'contact-relay/webhook_token' => 'tok-123' },
        );

        my $page = $site->request( GET => '/contact', host => 'www.example.org' );
        is $page->status, 200, 'the page with the block is served';
        my $token = $page->form_field( 'contact-relay', 'lzs_vt' );
        ok $token, 'the served page carries the visitor token';
        like $page->body, qr/name="website"/, 'the honeypot field is in the form';

        my %form = ( lzs_vt => $token, return => '/contact', name => 'Ada', email => 'ada@example.org', message => 'Hello' );
        my $res = $site->request( POST => '/contact-relay/send', host => 'www.example.org', address => '192.0.2.10',
            form => \%form, headers => { Origin => 'https://www.example.org' } );
        is $res->status, 303, 'accepted messages are answered with a redirect';
        like $res->header('Location'), qr{\A/contact-relay/done\?outcome=sent&ref=CR-\d+-[0-9a-f]{32}-[0-9a-f]{32}&back=/contact\z},
            'to the done page with a reference';
        my @calls = $http->calls;
        is scalar @calls, 1, 'one webhook call';
        is $calls[0]{headers}{authorization}, 'Bearer tok-123', 'the secret is sent to the webhook only';
        is $calls[0]{json}{email}, 'ada@example.org', 'payload carries the message';
        is( ( $site->rate_state('contact_relay_sent')->{'192.0.2.10'} // 0 ), 1, 'one relayed message spent one allowance' );

        $site->advance(7300);    # past the previous hour bucket
        $res = $site->request( POST => '/contact-relay/send', host => 'www.example.org', address => '192.0.2.10',
            form => \%form, headers => { Origin => 'https://www.example.org' } );
        is $res->status, 403, 'a token older than the previous hour is refused by core';
        is $res->refusal, 'forbidden', 'in the house shape';
        is scalar( $http->calls ), 1, 'and nothing was relayed';
    };
}

subtest 'refusals the visitor can fix, and remote failures' => sub {
    my $http = fake_http( "POST $HOOK" => { status => 500 } );
    my $site = test_site(
        modules => ['contact-relay'],
        http    => $http,
        conf    => { contact_relay_webhook_url => $HOOK, contact_relay_per_hour => 1 },
        secrets => { 'contact-relay/webhook_token' => 'tok-123' },
    );
    my $post = sub {
        my (%f) = @_;
        return $site->request( POST => '/contact-relay/send', host => 'www.example.org', address => '192.0.2.20',
            form => { lzs_vt => $site->visitor_token( 'contact-relay', age_s => 10 ), return => '/c', name => 'n', email => 'e@x.example', message => 'm', %f } );
    };
    like $post->( email => 'nope' )->header('Location'), qr/outcome=invalid/, 'an invalid address gives outcome invalid';
    like $post->()->header('Location'), qr/outcome=retry/, 'a webhook 500 gives outcome retry';
    is( ( $site->rate_state('contact_relay_sent')->{'192.0.2.20'} // 0 ), 0, 'a message that was not relayed spends nothing' );

    $http->route( "POST $HOOK" => { status => 204 } );
    like $post->()->header('Location'), qr/outcome=sent/, 'sent once the webhook answers';
    like $post->()->header('Location'), qr/outcome=rate/, 'the second message in the hour is refused (limit 1)';

    $http->route( "POST $HOOK" => { fail => 'egress_timeout' } );
    $site->advance(3601);
    like $post->()->header('Location'), qr/outcome=retry/, 'a webhook timeout gives outcome retry, not a fault';
    is $site->breaker_state('contact-relay')->{'request.route'}{faults}, 0, 'and is not counted as a module fault';
};

subtest 'spam is answered like a success and relayed nowhere' => sub {
    my $http = fake_http( "POST $HOOK" => { status => 204 } );
    my $site = test_site( modules => ['contact-relay'], http => $http,
        conf => { contact_relay_webhook_url => $HOOK }, secrets => { 'contact-relay/webhook_token' => 't' } );
    my $res = $site->request( POST => '/contact-relay/send', host => 'www.example.org',
        form => { lzs_vt => $site->visitor_token( 'contact-relay', age_s => 10 ), return => '/', name => 'n', email => 'e@x.example', message => 'm', website => 'x' } );
    like $res->header('Location'), qr/outcome=sent/, 'same outcome as a success';
    is scalar( $http->calls ), 0, 'nothing relayed';
};

subtest 'the reference check action' => sub {
    my $http = fake_http( "POST $HOOK" => { status => 204 } );
    my $site = test_site( modules => ['contact-relay'], http => $http,
        conf => { contact_relay_webhook_url => $HOOK }, secrets => { 'contact-relay/webhook_token' => 't' } );
    my $loc = $site->request( POST => '/contact-relay/send', host => 'www.example.org',
        form => { lzs_vt => $site->visitor_token( 'contact-relay', age_s => 10 ), return => '/', name => 'n', email => 'e@x.example', message => 'm' } )->header('Location');
    my ($ref) = $loc =~ /ref=([^&]+)/;
    my $op = $site->operator;
    is $site->action( 'contact-relay-check', as => $op, params => { ref => $ref } )->{genuine}, 1, 'an issued reference is genuine';
    ( my $forged = $ref ) =~ s/.\z/ $& eq '0' ? '1' : '0' /e;
    is $site->action( 'contact-relay-check', as => $op, params => { ref => $forged } )->{genuine}, 0, 'one changed character is not';
    is $site->action( 'contact-relay-check', as => $site->user( name => 'u', caps => [] ), params => { ref => $ref } )->{http_status}, 403,
        'a caller without manage_forms is refused by the core gate';
};

done_testing;
