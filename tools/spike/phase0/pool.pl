#!/usr/bin/perl
# Phase 0 isolation spike: the stand-in for the pool page worker, a long-lived
# process of the site user with a secret in its environment and its memory.
use strict;
use warnings;
$0 = 'p0-pool';
my $held = $ENV{P0_POOL_SECRET} // 'none';
sleep 1 while 1;
