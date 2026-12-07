#!/usr/bin/perl
# SM402: the form handler recorded an identity it could not verify.
#
# form-handler.pl is NOT behind the auth wrapper. The shipped templates front
# only lazysite-processor.pl and lazysite-manager-api.pl with it, and /cgi-bin/
# is otherwise a plain ScriptAlias - so the processor's trust-header stripping
# never runs for this script, and HTTP_X_REMOTE_USER arrives exactly as the
# client sent it. There is no configuration under which it could be trusted:
# auth_proxy_trusted is consulted by the PROCESSOR, on the request the processor
# handles.
#
# IT WAS RECORDED TWICE, AND ONLY ONE OF THEM MATTERED.
#
#   `_auth_user` on the submission was DEAD. Every delivery target - file, SMTP,
#   webhook, and the separate form-smtp extension - skips _-prefixed keys, so it
#   never reached a stored record, an email or a webhook. Worth stating plainly
#   because the original filing claimed an operator could see it in a
#   submissions list, and that was wrong.
#
#   The AUDIT ENTRY was live. An unverifiable name went into the actor column of
#   lazysite/logs/audit.log - the shared trail that manager-api, dav, mcp, oauth
#   and the users tool all write to with an identity they HAVE verified. A
#   forged name there is a false record in the one artefact whose entire purpose
#   is to say who did something.
#
# So the fix is not "drop the dead field". Dropping only the dead one would have
# looked like the fix while leaving the live one in place.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root);

my $root    = repo_root();
my $handler = "$root/extensions/form-handler.pl";
TestHelper::cannot_run( 'a file the repository ships is missing: ' . $handler ) unless -f $handler;

my $src = do { open my $fh, '<', $handler or die $!; local $/; <$fh> };

# Strip comments before asserting on CODE, or a comment explaining why the
# header is not read would satisfy a search for the header being read.
( my $code = $src ) =~ s/^\s*#.*$//mg;

unlike( $code, qr/\$ENV\{HTTP_X_REMOTE_USER\}/,
    'the handler does not read the trust header at all' );
unlike( $code, qr/_auth_user/,
    'and no longer tags submissions with an unverified name' );

# SM1018 (SM1010 Q1, ruled 2026-10-12): the actor is now the account a VERIFIED
# session cookie names, or nobody - never a header. So the audit entry records
# $actor, and $actor has exactly one source: the session verifier's answer.
like( $code, qr/_audit_submission\(\s*\$name,\s*\$actor/,
    'the audit entry records the verified actor, or none' );
my @actor_src = ( $code =~ /\bmy \$actor\s*=\s*([^;]+);/g );
is_deeply( \@actor_src, ['$signed_in ? $signed_in : \'\''],
    'and $actor is set once, from the verified session and nothing else' );
like( $code, qr/verify_session_cookie\(\)/, 'which is the cryptographic verifier' );
unlike( $code, qr/_audit_submission\([^)]*\$auth_user/,
    'and specifically not the header-derived one' );

# The address is a fact that IS known, and must still be recorded - dropping the
# actor should not quietly drop the provenance with it.
#
# SM929: it reads the REQUEST address now rather than REMOTE_ADDR, which behind a
# front proxy was the proxy on every row. The claim this test makes is unchanged -
# the address is still audited - so only the spelling of it moves.
like( $code, qr/_audit_submission\([^)]*_request_ip/,
    'the submitting address is still audited' );
unlike( $code, qr/_audit_submission\([^)]*REMOTE_ADDR/,
    'and not the front proxy, which is what REMOTE_ADDR is behind one' );

# The delivery targets skip _-prefixed keys. Asserted because it is the reason
# `_auth_user` was harmless, and if it ever stopped being true a future
# _-prefixed field would start leaking into stored records.
#
# SM516 PL-3 folded the three verbatim loops into _visible_fields, so the skip
# is asserted where it now lives and the three targets are asserted to go
# through it. That is the same property, read once rather than three times -
# and it closes the gap the old count had, which a fourth target could have
# satisfied without skipping anything.
my ($visible) = $code =~ /\nsub _visible_fields \{(.*?)\n\}/s;
ok( $visible, '_visible_fields is present' );
like( $visible, qr/for my \$k \( sort keys %\$form \) \{\s*next if \$k =~ [^;]+;/,
    'and it is the one place the _-prefixed keys are skipped' );

# SM842: delivery moved to Lazysite::Handlers. The form handler hands every
# handler the visible fields and nothing else, and the deliverers there build
# their records from what they were handed through their own filter - so a
# caller without one (the schedule's payload) cannot leak a _-prefixed key.
like( $code, qr/Lazysite::Handlers::deliver\(\s*\$id,\s*\{\s*_visible_fields\(\s*\\%form\s*\)\s*\}/,
    'every handler is handed the visible fields and nothing else' );
my $hsrc = do { open my $fh, '<', "$root/lib/Lazysite/Handlers.pm" or die $!; local $/; <$fh> };
( my $hcode = $hsrc ) =~ s/^\s*#.*$//mg;
my ($hvis) = $hcode =~ /\nsub _visible \{(.*?)\n\}/s;
like( $hvis // '', qr/grep \{ !\/\\A_\/ \}/,
    'the deliverers\' own filter drops every _-prefixed key' );
my @users = ( $hcode =~ /_visible\(\$fields\)/g );
cmp_ok( scalar @users, '>=', 3,
    'the file, SMTP and connector deliverers each build their record through it' );

my $smtp = "$root/extensions/form-smtp.pl";
SKIP: {
    TestHelper::cannot_run( 'a file the repository ships is missing: ' . $smtp ) unless -f $smtp;
    my $s = do { open my $fh, '<', $smtp or die $!; local $/; <$fh> };
    like( $s, qr/for my \$k \( sort keys %\$form \) \{\s*next if \$k =~/,
        'and so does the separate SMTP extension' );
}

done_testing();
