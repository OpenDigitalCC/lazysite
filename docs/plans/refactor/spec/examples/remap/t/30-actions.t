#!/usr/bin/perl
# remap-list and remap-save through the control API door, as an operator, as a
# scoped token, and as an unscoped token (SM975).
use strict;
use warnings;
use Test::More;
use Lazysite::Module::Test qw(test_site);

my $site = test_site(
    modules => ['remap'],
    domains => [ { host => 'a.example.com', root => '/sites/a' }, { host => 'b.example.com', root => '/sites/b' } ],
    access_log => [
        { t => 1765400000, h => 'a.example.com', rr => '/web', s => 302 },
        { t => 1765400100, h => 'a.example.com', rr => '/web', s => 302 },
    ],
);
my $op       = $site->operator;
my $scoped   = $site->user( name => 'bee', caps => ['manage_domains'], token => 1, scopes => ['/sites/b'] );
my $unscoped = $site->user( name => 'nobody', caps => ['manage_domains'], token => 1, scopes => [] );

my $r = $site->action( 'remap-save', as => $op,
    params => { host => 'a.example.com', rules => [ { prefix => '/web', destination => 'https://x.example' } ] } );
ok $r->{ok}, 'operator saves a rule';
is $r->{rules}, 1, 'one rule written';
is $site->audit_last->{action}, 'remap-save', 'the core wrote the audit row for a mutating action';

$r = $site->action( 'remap-list', as => $op );
is $r->{rules}[0]{hits}, 2, 'use counted from the access log';
is $r->{rules}[0]{last_used}, 1765400100, 'last-used date from the access log';

$r = $site->action( 'remap-save', as => $op, params => { host => 'a.example.com', rules => [ { prefix => 'web', destination => 'x' } ] } );
ok !$r->{ok}, 'an invalid rule is refused';
is $r->{kind},  'invalid', 'house refusal kind';
like $r->{error}, qr/line \d+: 'web' is not a path prefix/, 'the refusal names the line and the problem';

$r = $site->action( 'remap-save', as => $scoped, params => { host => 'a.example.com', rules => [] } );
is $r->{kind}, 'forbidden', 'a scoped token cannot name a domain outside its scope';

$r = $site->action( 'remap-save', as => $scoped, params => { host => 'b.example.com', rules => [] } );
ok $r->{ok}, 'a scoped token may set rules for its own domain';

$r = $site->action( 'remap-list', as => $unscoped );
is_deeply $r->{rules}, [], 'an unscoped token lists no domain (SM975)';

$r = $site->action( 'remap-save', as => $site->user( name => 'ed', caps => ['edit_content'] ),
    params => { host => 'a.example.com', rules => [] } );
is $r->{http_status}, 403, 'without manage_domains the core gate refuses before the handler runs';

done_testing;
