#!/usr/bin/perl
# Black-box behaviour of the request.unmatched hook, through the core's CGI
# adapter (the kit's default) and again through the FastCGI adapter in one
# process, so per-process caching cannot hide a stale rule.
use strict;
use warnings;
use Test::More;
use Lazysite::Module::Test qw(test_site);

for my $mode (qw(cgi pool)) {
    subtest "adapter $mode" => sub {
        my $site = test_site(
            modules => ['remap'],
            mode    => $mode,
            content => { 'index.md' => "---\ntitle: Home\n---\nHome", 'web/real.md' => "---\ntitle: Real\n---\nReal" },
            stores  => { 'remap/rules.conf' => "www.example.com /web https://backend.example.com 301\n" },
        );

        my $res = $site->request( GET => '/web/login?next=%2Fa', host => 'www.example.com' );
        is $res->status, 301, 'a matching path is redirected with the rule code';
        is $res->header('Location'), 'https://backend.example.com/login?next=%2Fa', 'path remainder and query kept';
        is $res->access_record->{rr}, '/web', 'the rule is recorded in the access log as rr';
        ok $res->has_security_headers, 'core applied the security headers to the module response';

        is $site->request( GET => '/web/real', host => 'www.example.com' )->status, 200,
            'a real page under the prefix wins over the rule';
        is $site->request( GET => '/web/login', host => 'other.example.com' )->status, 404,
            'another host is not redirected';
        is $site->request( POST => '/web/login', host => 'www.example.com' )->status, 404,
            'POST is not redirected (when.methods)';

        $site->write_store( 'remap/rules.conf', "www.example.com /web /local 302\n" );
        $res = $site->request( GET => '/web/x', host => 'www.example.com' );
        is $res->header('Location'), '/local/x', 'a changed rules file is seen by the next request in the same process';

        $site->disable('remap');
        is $site->request( GET => '/web/x', host => 'www.example.com' )->status, 404,
            'switched off, the module answers nothing';
    };
}

done_testing;
