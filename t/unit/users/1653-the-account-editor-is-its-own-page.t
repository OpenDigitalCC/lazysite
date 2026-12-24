#!/usr/bin/perl
# SM1653: the account editor is its own page. It was the full-width sheet of the Users list, opened
# over the list and fed from the rows the list had loaded. It is /manager/user?name=NAME now.
#
# starter/manager/user.md (the account page) and starter/manager/users.md (the list) are run in node
# against a stand-in for the browser's document and for the manager API, which answers as the tool
# does for a site of 683 accounts, and every request the pages make is recorded. The pages' shared
# script (starter/lazysite/manager/assets/manager-users.js) is loaded as the layout loads it.
#
# The account page
#   * opens from its address alone: three requests, and no more: users-page for the ONE account
#     (the `user` key only: never limit, cursor or find), the channel services, and the start-page
#     control's read. On 683 accounts it asks for no page of accounts
#   * carries any account name: an @, dots, capitals, a plus, a space, a no-break space, a name
#     with a %-sequence that is no text (no account, no request)
#   * every control sends the request the modal of the Users list sent. EXPECTED holds what the
#     modal sent, recorded from the page as it was before this change (the sheet at 8fc234734)
#   * after a save the page draws what a fresh read of that one account returns; after a refused
#     save it asks for nothing; a delete goes to the list, a rename to the page of the name the server
#     answers (it keeps [a-zA-Z0-9_.-] of the text; when that differs the page says so on arrival)
#   * a save keeps the credential, setup link, 2FA secret and pairing code on show, the text typed and
#     not saved, focus and scroll; a read that fails after a save leaves the editor and says so
#   * the confirm before the last manager-interface group is removed; the heading escapes markup
#   * an account that is not there says so and links back to the list; a read the server refuses
#     shows the server's words and none of the account's data
#   * the controls shown to the operator, to a manage_users holder, and to a delegate
#   * the "move under" suggestions ask `find` with limit 10 and never page
# The list
#   * a row's Edit and the find box's match are links to the account page; ?user=NAME (the SM1637
#     address) goes there and loads nothing; the list carries no editor and no pinned-account code
use strict;
use warnings;
use Test::More;
use JSON::PP   qw(encode_json decode_json);
use File::Temp qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root run_child);

my $node = `sh -c 'command -v node 2>/dev/null'`;
chomp $node;
TestHelper::cannot_run('node is not installed; the page scripts cannot be run') unless length $node && -x $node;

my $root = repo_root();
# The files may be pointed at copies by the sabotage runs.
my $user_page  = $ENV{SM1653_USER_PAGE}  || "$root/starter/manager/user.md";
my $users_page = $ENV{SM1653_USERS_PAGE} || "$root/starter/manager/users.md";
my $asset_dir  = $ENV{SM1653_ASSET_DIR}  || "$root/starter/lazysite/manager/assets";
for my $f ( $user_page, $users_page, "$asset_dir/manager-users.js" ) {
    TestHelper::cannot_run("a file the repository ships is missing: $f") unless -f $f;
}

my $dir     = tempdir( CLEANUP => 1 );
my $harness = "$dir/harness.js";
{
    local $/;
    my $js = <DATA>;
    open my $fh, '>', $harness or die $!;
    print {$fh} $js;
    close $fh;
}

sub scenario {
    my ($name) = @_;
    my $r = run_child( [ $node, $harness, $user_page, $users_page, $asset_dir, $name ], stderr => 'inherit' );
    my $o = eval { decode_json( $r->{out} // '' ) };
    return ref $o eq 'HASH' ? $o : { error => "no answer: " . ( $r->{out} // '' ) };
}

# What the modal sent for each control, recorded from the Users page before the editor was moved
# (the writes only: what a page reads again afterwards differs by design).
my $EXPECTED = decode_json(<<'JSON');
[
 {"confirms":[],"fn":"setUserType ai","requests":[{"action":"settings-set","key":"ui","username":"bob","value":"off"}]},
 {"confirms":[],"fn":"setUserType human","requests":[{"action":"settings-set","key":"ui","username":"bob","value":"on"}]},
 {"confirms":[],"fn":"saveDisplayName","requests":[{"action":"settings-set","key":"display_name","username":"bob","value":"Bob B"}]},
 {"confirms":[],"fn":"saveComment","requests":[{"action":"settings-set","key":"comment","username":"bob","value":"a note"}]},
 {"confirms":[],"fn":"saveEmail","requests":[{"action":"settings-set","key":"email","username":"bob","value":"b@example.org"}]},
 {"confirms":[],"fn":"savePhone","requests":[{"action":"settings-set","key":"phone","username":"bob","value":"+44 1"}]},
 {"confirms":[],"fn":"savePassword","requests":[{"action":"passwd","password":"secret1","username":"bob"}]},
 {"confirms":[],"fn":"setupLink","requests":[{"action":"claim-create","revoke":0,"username":"bob"}]},
 {"confirms":[],"fn":"setupLink reset","requests":[{"action":"claim-create","revoke":1,"username":"bob"}]},
 {"confirms":["Cancel the outstanding setup link for \"bob\"? Its URL stops working immediately. The account and its current credential are untouched."],"fn":"cancelSetupLink","requests":[{"action":"claim-cancel","username":"bob"}]},
 {"confirms":["Reset two-factor for \"bob\"? They can set it up again on their account page, and their other sessions are signed out."],"fn":"disable2fa","requests":[{"action":"mfa-disable","username":"bob"}]},
 {"confirms":[],"fn":"cancel2fa","requests":[{"action":"mfa-disable","username":"bob"}]},
 {"confirms":["Remove all passkeys of \"bob\"? They can add new ones on their account page, and every session of the account is signed out."],"fn":"wipePasskeys","requests":[{"action":"passkey-wipe","username":"bob"}]},
 {"confirms":[],"fn":"toggleGroup on","requests":[{"action":"group-add","group":"editors","username":"bob"}]},
 {"confirms":[],"fn":"toggleGroup off","requests":[{"action":"group-remove","group":"editors","username":"bob"}]},
 {"confirms":["Add \"bob\" to the group @mcp-ai? That grants the \"mcp\" channel, which is what this client connects over. It is the same change as ticking the group on the Groups page, and it is audited the same way."],"fn":"connectAs web","requests":[{"action":"group-add","group":"mcp-ai","username":"bob"},{"action":"onboarding-web","username":"bob"},{"action":"credential-status","username":"bob"}]},
 {"confirms":[],"fn":"regenerateConnectCode","requests":[{"action":"onboarding-web","username":"bob"},{"action":"credential-status","username":"bob"}]},
 {"confirms":["Generate a new credential for \"bob\"? Any existing password or credential for this account will stop working."],"fn":"connectAs desktop","requests":[{"action":"token","username":"bob"}]},
 {"confirms":["Add \"bob\" to the group @agent-ai? That grants the \"api\" channel, which is what this client connects over. It is the same change as ticking the group on the Groups page, and it is audited the same way."],"fn":"connectAs code","requests":[{"action":"group-add","group":"agent-ai","username":"bob"},{"action":"onboarding","username":"bob"}]},
 {"confirms":[],"fn":"loadPermGrid","requests":[{"action":"permissions-grid","username":"bob"}]},
 {"confirms":[],"fn":"setExpiry","requests":[{"action":"settings-set","key":"expires_at","username":"bob","value":"1801439999"}]},
 {"confirms":[],"fn":"clearExpiry","requests":[{"action":"settings-set","key":"expires_at","username":"bob","value":""}]},
 {"confirms":[],"fn":"renameUser","requests":[{"action":"rename","to":"robert","username":"bob"}]},
 {"confirms":[],"fn":"reassignUser","requests":[{"action":"account-reassign","to":"dave","username":"bob"}]},
 {"confirms":["Promote \"bob\" to top level? This clears its managing parent. Its content access is unchanged - that is the \"Content access\" setting, which is separate."],"fn":"promoteUser","requests":[{"action":"account-promote","username":"bob"}]},
 {"confirms":[],"fn":"toggleScopeIndependent on","requests":[{"action":"account-scope-independent","username":"bob","value":1}]},
 {"confirms":[],"fn":"toggleScopeIndependent off","requests":[{"action":"account-scope-independent","username":"bob","value":0}]},
 {"confirms":["Disable \"bob\"? They will be unable to authenticate anywhere until re-enabled."],"fn":"toggleDisabled disable","requests":[{"action":"account-disable","username":"bob"}]},
 {"confirms":[],"fn":"toggleDisabled enable","requests":[{"action":"account-enable","username":"bob"}]},
 {"confirms":["Delete user \"bob\"? This cannot be undone."],"fn":"deleteUser","requests":[{"action":"remove","username":"bob"}]}
]
JSON

subtest 'the page opens from its address with three requests, none of them a page of accounts' => sub {
    my $o = scenario('open');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    is_deeply( $o->{posts}, [ { action => 'users-page', user => 'bob' } ], 'one users-page, naming the account, and nothing else in it' );
    is_deeply( $o->{gets}, ['channel-services'], 'and the channel services' );
    is_deeply( $o->{starts}, ['bob'], 'and the start-page control asked for the account' );
    is( scalar @{ $o->{posts} } + scalar @{ $o->{gets} } + scalar @{ $o->{starts} }, 3, 'three requests in all, on a site of 683 accounts' );
    ok( !( grep { exists $_->{limit} || exists $_->{cursor} || exists $_->{find} } @{ $o->{posts} } ), 'no limit, cursor or find: no page of accounts' );
    like( $o->{title}, qr/Configuring bob/, 'the heading names the account' );
    like( $o->{title}, qr/sub-user of carol/, 'and says it is a sub-user of its parent' );
    like( $o->{body}, qr/id="note-bob"/, 'the controls of the account are drawn' );
    like( $o->{body}, qr{<a href="/manager/user\?name=kid1">kid1</a>}, 'its sub-account is a link to its page' );
    is( $o->{card_display}, '', 'the card is shown' );
    is( $o->{missing_display}, 'none', 'and the problem line is not' );
};

subtest 'an account name is carried whole: an @, dots, capitals, a plus, a space' => sub {
    my $o = scenario('names');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    for my $c ( @{ $o->{cases} } ) {
        is( $c->{asked}, $c->{name}, "the page asks for '$c->{label}' by its decoded name" );
        is( $c->{posts}, 1, "... in one request to the manager API" );
    }
    my %by = map { $_->{label} => $_ } @{ $o->{cases} };
    like( $by{'at, dots, capitals'}{title}, qr/Configuring Mary\.Smith\@Example\.org/, 'the heading shows an @ and capitals as typed' );
    like( $by{'a plus'}{title}, qr/Configuring a\+b\@x\.org/, 'and a plus is a plus, not a space' );
    like( $by{'at, dots, capitals'}{body}, qr/id="note-Mary\.Smith\@Example\.org"/, 'the controls carry the name' );
    is( $by{'a plus (raw, not encoded)'}{asked}, 'a+b@x.org', 'a raw + in the address is a plus' );
    is( $by{'a space'}{asked}, 'a b', 'an encoded space is a space' );
    is( $by{'a no-break space'}{asked}, "a\x{a0}b", 'and a no-break space stays one' );
    is( $o->{round_trip}, 1, 'every name goes into an address and comes back out of it the same' );
    is( $o->{bad_requests}, 0, 'a %-sequence that is no text names no account and asks for nothing' );
    like( $o->{bad_problem}, qr/names no account/, '... the page says the address names no account' );
    is( $o->{none_requests}, 0, 'an address with no name asks for nothing' );
};

subtest 'every control sends the request the modal sent' => sub {
    my $o = scenario('controls');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    is( scalar @{ $o->{controls} }, scalar @$EXPECTED, 'every control the modal had is driven' );
    for my $i ( 0 .. $#$EXPECTED ) {
        my ( $want, $got ) = ( $EXPECTED->[$i], $o->{controls}[$i] );
        is_deeply( $got, $want, "$want->{fn}: the same requests (and the same question put first)" );
    }
};

subtest 'after a save the page draws a fresh read of the one account' => sub {
    my $o = scenario('aftersave');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    is_deeply(
        $o->{after},
        [ { action => 'settings-set', username => 'bob', key => 'comment', value => 'hello' }, { action => 'users-page', user => 'bob' } ],
        'the write, then one read of that one account'
    );
    like( $o->{body}, qr/id="note-bob" value="hello"/, 'the note drawn is what the server holds' );
    is( $o->{msg}, 'Saved.', 'and "Saved." is said beside it after the redraw' );
    is_deeply( $o->{refused_after}, [ { action => 'settings-set', username => 'bob', key => 'comment', value => 'no' } ], 'a refused save asks for nothing more' );
    is( $o->{refused_msg}, 'Not allowed', 'and shows the server\'s words beside the control' );
    is_deeply( $o->{group_after}, [ { action => 'group-add', username => 'bob', group => 'editors' }, { action => 'users-page', user => 'bob' } ], 'a group ticked: the write, then the read' );
};

subtest 'an answer to an older read is dropped' => sub {
    my $o = scenario('race');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    like( $o->{body}, qr/id="note-bob" value="second"/, 'the page shows the later read' );
    unlike( $o->{body}, qr/value="first"/, 'and not the earlier one that came after it' );
};

subtest 'a delete goes to the list, a rename to the page of the name the server gives' => sub {
    my $o = scenario('leave');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    is_deeply( $o->{delete_nav}, ['/manager/users'], 'a delete goes to the list' );
    is_deeply( $o->{delete_after}, [ { action => 'remove', username => 'bob' } ], 'and reads nothing of the account that is gone' );
    # the server keeps [a-zA-Z0-9_.-] of what was typed (tools/lazysite-users.pl cmd_rename)
    my %want = (
        'Robert@Example.org' => '/manager/user?name=RobertExample.org&typed=Robert%40Example.org',
        'Jo Bloggs'          => '/manager/user?name=JoBloggs&typed=Jo%20Bloggs',
        'a+b@x.org'          => '/manager/user?name=abx.org&typed=a%2Bb%40x.org',
        'robert'             => '/manager/user?name=robert',
        'Mixed.Case_1-x'     => '/manager/user?name=Mixed.Case_1-x',
        '  spaced  '         => '/manager/user?name=spaced',
    );
    for my $to ( sort keys %want ) {
        is_deeply( $o->{renames}{$to}, [ $want{$to} ], "renamed with '$to': the page of the name the account now has" );
    }
    is_deeply( $o->{rename_after}{'Robert@Example.org'}, [ { action => 'rename', username => 'bob', to => 'Robert@Example.org' } ], 'with no read of the old name' );
    is_deeply( $o->{no_field_nav}, ['/manager/user?name=plain'], 'an answer without the name falls back to the text typed' );
    is_deeply( $o->{refused_nav}, [], 'a name with nothing left of it is refused and the page stays' );
    is( $o->{refused_msg}, 'Invalid new username', 'with the server\'s words' );
};

subtest 'arriving after a rename that dropped characters says so' => sub {
    my $o = scenario('renamed_arrival');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    is( $o->{asked}, 'RobertExample.org', 'the account asked for is the name in the address' );
    is( $o->{posts}, 1, 'and nothing more is asked because of the text' );
    is( scalar @{ $o->{toasts} }, 1, 'one message' );
    like( $o->{toasts}[0][0], qr/Renamed to "RobertExample\.org"/, 'it names the name the account now has' );
    like( $o->{toasts}[0][0], qr/"Robert\@Example\.org" were dropped/, 'and the text typed, whose other characters were dropped' );
    is_deeply( $o->{same_toasts},  [], 'no message when the text is the name' );
    is_deeply( $o->{plain_toasts}, [], 'no message without the text' );
    is_deeply( $o->{bad_toasts},   [], 'a malformed text says nothing' );
};

subtest 'a save does not destroy what the server will not show again, nor what was typed' => sub {
    my $o = scenario('keep');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    like( $o->{cred_made}{text}, qr/shown once.*tok123/s, 'the credential is shown once' );
    for my $k (qw(cred_after_note cred_after_group cred_after_email cred_after_phone cred_after_expiry cred_after_wipe cred_after_note2)) {
        my $c = $o->{$k};
        like( $c->{text}, qr/tok123/, "$k: the credential's text is still in the page" );
        ok( $c->{attached} && $c->{same_node}, "$k: it is still in the editor" );
        isnt( $c->{shown}, 'none', "$k: and still shown" );
    }
    like( $o->{setup_made}{text}, qr/claim\?u=bob&amp;c=c1|claim\?u=bob&c=c1/, 'a setup link is made' );
    for my $k (qw(setup_after_note)) {
        like( $o->{$k}{text}, qr/claim\?u=bob&amp;c=c1|claim\?u=bob&c=c1/, "$k: the setup link is still in the page" );
        ok( $o->{$k}{attached}, "$k: and in the editor" );
    }
    like( $o->{mfa_after_note}{text}, qr/SECRET123/, 'a two-factor secret on show is still there after a save' );
    ok( $o->{mfa_after_note}{attached}, '... in the editor' );
    like( $o->{onb_after_note}{text}, qr/PAIR-4321/, 'a pairing code on show is still there after a save' );
    ok( $o->{onb_after_note}{attached}, '... in the editor' );
    unlike( $o->{mfa_after_reset}{text}, qr/SECRET123/, 'a 2FA reset takes the secret it showed away (it is no longer true)' );
    like( $o->{setup_after_reset}{text}, qr/claim\?u=bob/, 'but the setup link is still there after it' );
    is_deeply(
        $o->{typed},
        { phone => '+44 7700 900', dn => 'Draft name', rename => 'newname', reassign => 'car', note => 'saved note' },
        'text typed and not saved in other fields is still there after a save; the saved field is the saved text'
    );
    is( $o->{pw_after}, '', 'the password field just saved comes back empty' );
    is( $o->{typed_after_pw}, '+44 7700 900', 'and the other typed text is still there after it' );
    is_deeply( [ @{ $o->{focus} }{qw(id start end)} ], [ 'phone-bob', 2, 4 ], 'the focused field is focused again, with its caret' );
    ok( $o->{focus}{fresh_node}, 'the field that has the focus is the one now on the page' );
    is( $o->{note_fresh}, 'padded', 'the field just saved shows what the server holds, not what was typed' );
    is_deeply( $o->{focus}{scrolls}, [250], 'and the page is put back where it was scrolled to' );
    SKIP_NOT: {
        if ( $o->{details_count} ) { ok( $o->{details_open}, 'an open details stays open' ) }
        else               { pass('the editor draws no details element in this fixture') }
    }
};

subtest 'a read that fails after a save leaves the editor as it is' => sub {
    my $o = scenario('keep_fail');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    is( $o->{html_set_again}, 0, 'the editor is not drawn again' );
    ok( $o->{body_same}, 'and holds what it held' );
    is( $o->{card_display}, '', 'it is still shown' );
    is( $o->{missing_display}, 'none', 'and no problem line takes its place' );
    is( $o->{saved_msg}, 'Saved.', '"Saved." is not lost' );
    is_deeply( $o->{toasts}[-1], [ 'The accounts store is busy', 'error' ], 'the problem is a message, in the server\'s words' );
    is( scalar( grep { $_->[1] eq 'error' } @{ $o->{toasts} } ), 1, 'and the only one' );
    ok( $o->{cred_attached}, 'the credential on show is still there' );
    is( $o->{phone}, 'typed not saved', 'and so is the text typed and not saved' );
    is( $o->{thrown}{saved_msg}, 'Saved.', 'a read that never answered: "Saved." is not lost' );
    is( $o->{thrown}{card_display}, '', 'the editor stays' );
    is( $o->{thrown}{missing_display}, 'none', 'with no problem line' );
    like( $o->{thrown}{toasts}[0][0], qr/network down/, 'and the failure is a message' );
    is( $o->{gone}{card_display}, '', 'an account that vanished between the save and the read: the editor stays' );
    like( $o->{gone}{toasts}[0][0], qr/There is no account named "bob"/, 'and the message says it is gone' );
};

subtest 'the confirm before removing the last group that grants the manager interface' => sub {
    my $o = scenario('lastgroup');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    ok( ( grep { $_ eq 'mgrs' } @{ $o->{ui_groups} } ) && ( grep { $_ eq 'subs' } @{ $o->{ui_groups} } ), 'the fixture has two groups that grant the interface' );
    is( scalar @{ $o->{decline}{asked} }, 1, 'asked once' );
    like( $o->{decline}{asked}[0], qr/will disable their manager interface/, 'in words about the manager interface' );
    is_deeply( $o->{decline}{sent}, [], 'declined: nothing is sent' );
    ok( $o->{decline}{checked}, 'and the box is put back' );
    is( scalar @{ $o->{accept}{asked} }, 1, 'asked again' );
    is_deeply( $o->{accept}{sent}, [ { action => 'group-remove', username => 'bob', group => 'mgrs' }, { action => 'users-page', user => 'bob' } ], 'accepted: group-remove, then the read' );
    is_deeply( $o->{second}{asked}, [], 'with a second group that grants it: no question' );
    is( $o->{second}{sent}[0]{action}, 'group-remove', 'and the removal is sent' );
    is_deeply( $o->{plain}{asked}, [], 'a group that does not grant it: no question' );
    is( $o->{plain}{sent}[0]{action}, 'group-remove', 'and the removal is sent' );
};

subtest 'the heading and the editor escape an account name that is markup' => sub {
    my $o = scenario('heading_markup');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    is( $o->{asked}, q{<i>m</i>&"'}, 'the account asked for is the name as written' );
    like( $o->{title}, qr/Configuring &lt;i&gt;m&lt;\/i&gt;&amp;&quot;(?:&#39;|&#x27;)/, 'the heading shows it as text' );
    unlike( $o->{title}, qr/<i>/, 'no element is made from it in the heading' );
    unlike( $o->{body}, qr/<i>m<\/i>/, 'nor in the editor' );
};

subtest 'an account that is not there: one line, and the way back' => sub {
    my $o = scenario('missing');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    is( $o->{note}, 'There is no account named "ghost". Back to the list of accounts', 'the page says so' );
    is( $o->{note_html_set}, 0, 'as text' );
    is( $o->{link_href}, '/manager/users', 'and links to the list' );
    is( $o->{note_display}, '', 'the line is shown' );
    is( $o->{card_display}, 'none', 'the editor is not' );
    is( $o->{body}, '', 'nothing of an account is drawn' );
    is( $o->{starts_count}, 0, 'and no start-page control is asked for' );
    my $m = scenario('missing_markup');
    like( $m->{note}, qr/^There is no account named "<b>x<\/b>"\./, 'a name with markup is carried as text' );
    is( $m->{note_html_set}, 0, '... never through innerHTML' );
};

subtest 'a read the server refuses is shown plainly, with no data of the account' => sub {
    my $o = scenario('refused');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    like( $o->{note}, qr/^That account operation requires the 'Users & groups' permission/, 'the server\'s words' );
    is( $o->{link_href}, '/manager/users', 'with the way back' );
    is( $o->{card_display}, 'none', 'the editor is not shown' );
    is( $o->{body}, '', 'no control of the account is drawn' );
    is( $o->{title}, '', 'and the heading does not name it' );
    is_deeply( $o->{posts}, [ { action => 'users-page', user => 'bob' } ], 'one ask, and no other read of the account' );
};

subtest 'the controls shown to the operator, a manage_users holder and a delegate' => sub {
    my $o = scenario('callers');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    my $ops  = $o->{boss}{handlers};
    my $mgr  = $o->{op}{handlers};
    my $dele = $o->{dele}{handlers};
    is_deeply( $mgr, $ops, 'a manage_users holder who is not the operator sees what the operator sees' );
    is_deeply( $ops, [ qw(cancelSetupLink clearExpiry copyText deleteUser disable2fa loadPermGrid promoteUser reassignUser renameUser saveComment saveDisplayName saveEmail savePassword savePhone setExpiry setUserType setupLink suggestParents toggleDisabled toggleGroup toggleScopeIndependent wipePasskeys) ], 'the operator: every control of the modal' );
    is_deeply( $dele, [ qw(cancelSetupLink clearExpiry copyText deleteUser disable2fa loadPermGrid reassignUser renameUser saveComment saveDisplayName saveEmail savePassword savePhone setExpiry setUserType setupLink suggestParents toggleDisabled toggleGroup wipePasskeys) ], 'a delegate: the same, but not the operator-only ones (top level, scope ceiling)' );
    ok( $o->{boss}{top_level_button}, 'the operator is offered "top level" for an account that has a parent' );
    ok( $o->{boss}{scope_ceiling}, '... and the scope ceiling' );
    ok( !$o->{dele}{top_level_button} && !$o->{dele}{scope_ceiling}, 'a delegate is offered neither' );
    ok( !$o->{boss_top}{top_level_button}, 'an account already at top level is not offered "top level"' );
    # Measured against the modal on 8fc234734 for the same three callers: the same controls, but
    # "top level" was an option of the move-under list (so no promoteUser handler of its own) and
    # there were no suggestions (suggestParents).
};

subtest 'the "move under" name is suggested by find, ten at a time, and an old answer is dropped' => sub {
    my $o = scenario('suggest');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    is_deeply( $o->{asks}, [ { action => 'users-page', find => 'Name', limit => 10 } ], 'one ask, after the pause, with find and limit 10, and no cursor' );
    is( scalar @{ $o->{options} }, 10, 'ten suggestions' );
    ok( !( grep { $_ eq 'bob' } @{ $o->{options} } ), 'the account itself is not offered' );
    ok( ( !grep { !/Name/ } @{ $o->{options} } ), 'each is an account whose name holds the text' );
    ok( scalar @{ $o->{zed} } && ( !grep { !/^ZED_/ } @{ $o->{zed} } ), 'the later text\'s answer is what is offered' );
    is_deeply( $o->{after_older}, $o->{zed}, 'an answer to the earlier text arriving after it changes nothing' );
    is( $o->{cleared}, '', 'an empty text clears the suggestions' );
};

subtest 'the account page is one page with one editor, and the list holds none of it' => sub {
    my $u = do { local ( @ARGV, $/ ) = $user_page; <> };
    my $l = do { local ( @ARGV, $/ ) = $users_page; <> };
    my $a = do { local ( @ARGV, $/ ) = "$asset_dir/manager-users.js"; <> };
    like( $u, qr/^query_params:\n  - name\n/m, 'the account page declares the name it reads' );
    like( $u, qr{<script src="/manager/assets/manager-users\.js\?v=\[% lazysite_version %\]"></script>}, 'the account page loads the shared script as the layout loads others' );
    like( $l, qr{<script src="/manager/assets/manager-users\.js\?v=\[% lazysite_version %\]"></script>}, 'the list loads the same one' );
    for my $fn (qw(accountSettingsHtml setUserType toggleGroup savePassword connectAs deleteUser renameUser reassignUser toggleScopeIndependent loadPermGrid)) {
        like( $u, qr/function \Q$fn\E\(/, "the account page has $fn" );
        unlike( $l, qr/function \Q$fn\E\(/, "the list does not" );
        unlike( $a, qr/function \Q$fn\E\(/, "nor the shared script" );
    }
    for my $fn (qw(apiCall escHtml showStatus parentOfSettings applyUsersReply loadChannelServices accountUrl)) {
        like( $a, qr/function \Q$fn\E\(/, "the shared script has $fn" );
        unlike( $u, qr/function \Q$fn\E\(/, "the account page does not define it again" );
        unlike( $l, qr/function \Q$fn\E\(/, "nor the list" );
    }
    unlike( $l, qr/withPinned|usersPinned|usersPinTried|focusUserFromUrl|cfg-sheet|configureUser|renderConfigSheet|closeConfig|rowsByUser|user-focus-note|showUserNote/, 'the list carries no modal and no pinned-account code' );
    unlike( $l, qr/user:\s*u\b/, 'and asks for no account by name' );
};

# ---- the list ------------------------------------------------------------------------------

subtest 'the list: a row\'s Edit is a link to the account page, whatever the name' => sub {
    my $o = scenario('list_links');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    my ( $a, $b ) = ( $o->{first}, $o->{find} );
    is( scalar @{ $a->{drawn} }, 50, 'the first page is 50 accounts' );
    is( scalar @{ $a->{hrefs} }, 50, 'each row has an Edit link' );
    is_deeply( $a->{hrefs}, [ map { '/manager/user?name=' . $_ } @{ $a->{encoded} } ], 'to the account page of its own name, encoded' );
    is( scalar @{ $b->{hrefs} }, 50, 'and so does each row of a find' );
    is_deeply( $b->{hrefs}, [ map { '/manager/user?name=' . $_ } @{ $b->{encoded} } ], 'to the page of its own name' );
    ok( ( grep { m{name=Mary\.Smith%40Example\.org\z} } @{ $b->{hrefs} } ), 'an @, dots and capitals are carried' );
    ok( ( grep { m{name=a%2Bb%40x\.org\z} } @{ $b->{hrefs} } ), 'a plus is carried as %2B' );
    for my $v ( $a, $b ) {
        unlike( $v->{html}, qr/configureUser|onclick="[^"]*Config/, 'no row opens an editor over the list' );
        unlike( $v->{html}, qr/<button[^>]*mg-configbtn/, 'and the Edit control is not a button' );
    }
    is_deeply( $a->{posts}, [ { action => 'users-page', limit => 50 } ], 'the list asks for its first page, as before' );
};

subtest 'the list: ?user=NAME (the SM1637 address) goes to the account page and loads nothing' => sub {
    my $o = scenario('list_redirect');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    is_deeply( $o->{replaced}, ['/manager/user?name=Mary.Smith%40Example.org'], 'the account page of the name, encoded' );
    is( $o->{requests}, 0, 'the list asked for nothing' );
    is_deeply( $o->{plus_replaced}, ['/manager/user?name=a%2Bb%40x.org'], 'a plus in the name stays a plus' );
    is_deeply( $o->{space_replaced}, ['/manager/user?name=a%20b'], 'an encoded space stays one' );
    is_deeply( $o->{bad_replaced}, [], 'a malformed %-sequence is no user: no redirect' );
    is( scalar @{ $o->{bad_drawn} }, 50, '... the list is drawn as usual' );
};

subtest 'the list: the find box\'s match opens the account page' => sub {
    my $o = scenario('list_find');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    is( $o->{exact}{href}, '/manager/user?name=Mary.Smith%40Example.org', 'a text that is an account name (any case) offers its page' );
    like( $o->{exact}{text}, qr/^Open the account page of Mary\.Smith\@Example\.org$/, 'in words' );
    is( $o->{exact}{display}, '', 'shown' );
    is_deeply( $o->{exact}{nav}, ['/manager/user?name=Mary.Smith%40Example.org'], 'and Enter goes there' );
    is( $o->{one}{href}, '/manager/user?name=kid1', 'a text with one match offers that match' );
    is( $o->{many}{display}, 'none', 'a text with many matches and none exact offers none' );
    ok( @{ $o->{many}{hrefs} } > 1, '... each match has its own link' );
    is_deeply( $o->{changed}{nav}, [], 'Enter goes nowhere while the text typed is not yet the one answered' );
    is( $o->{changed}{display}, 'none', 'and the offer is gone once the new text is answered' );
};

done_testing;

__DATA__
'use strict';
process.env.TZ = 'UTC';
const fs = require('fs'), vm = require('vm');
const [, , userPage, usersPage, assetDir, scenarioName] = process.argv;

// ---- the fake manager API: a site of 683 accounts ---------------------------------------
const p3 = i => String(i).padStart(3, '0');
const special = ['bob', 'carol', 'kid1', 'Mary.Smith@Example.org', 'a+b@x.org'];
const names = special.slice();
for (let i = 1; names.length < 683; i++) {
  const n = i % 5;
  names.push(n === 0 ? 'acct' + p3(i) : n === 1 ? 'Member.Name' + p3(i) : n === 2 ? 'n' + p3(i) + '@example.org' : n === 3 ? (i % 10) + 'lives' + p3(i) : 'ZED_' + p3(i));
}
names.sort();
const store = {};
names.forEach(n => { store[n] = { ui: true, email: n + '@example.org' }; });
Object.assign(store.bob, { claim_pending: true, mfa_enrolled: true, passkeys: 2, webdav: true, managed_by: 'carol', created_by: 'carol', comment: '' });
store.carol.top_level = true;
store.kid1.managed_by = 'bob';
store.kid1.created_by = 'bob';
const GROUPS = who => ({
  editors: { label: 'editors', description: 'edit', assignable: true, members: [], caps: {} },
  'mcp-ai': { label: 'mcp-ai', description: 'mcp', assignable: true, members: [], caps: { mcp: true } },
  'agent-ai': { label: 'agent-ai', description: 'api', assignable: true, members: [], caps: { api: true } },
  ops: { label: 'ops', description: 'operators', assignable: true, members: who === 'boss' ? ['boss'] : [], caps: { manage_users: true, ui: true } },
  mgrs: { label: 'mgrs', description: 'user managers', assignable: true, members: who === 'op' ? ['op'] : [], caps: { manage_users: true, ui: true } },
  subs: { label: 'subs', description: 'sub-user managers', assignable: true, members: who === 'dele' ? ['dele'] : [], caps: { create_sub_users: true, ui: true } },
});
const row = n => ({ user: n, settings: Object.assign({}, store[n]), roles: [] });
const ANSWERS = {
  token: { ok: true, token: 'tok123' },
  'onboarding-web': { ok: true, assistant_prompt: 'prompt', connect_code: 'CODE', connect_code_expires_at: 0, domain: 'd.example', connector_url: 'https://d.example/mcp', prereqs: { web: { ready: true } } },
  onboarding: { ok: true, onboarding: 'brief' },
  'claim-create': { ok: true, claim: 'c1', purpose: 'set-password' },
  'passkey-wipe': { ok: true, removed: 2 },
  'credential-status': { ok: true, used: false },
  'permissions-grid': { ok: true, groups: ['editors'], channels: ['ui'], actions: ['manage_users'], granted_by: {}, surface: {}, sections: [] },
  'claim-cancel': { ok: true, cancelled: true },
};

// ---- one page in its own world -------------------------------------------------------
function makeEnv(which, opts) {
  opts = opts || {};
  const env = { scrolls: [], posts: [], gets: [], starts: [], nav: [], replaced: [], toastErrors: 0, toasts: [], winConfirms: [], winConfirm: true, confirms: [], fail: opts.fail || {}, hold: false, held: [],
    caller: opts.caller || 'boss', refuse: !!opts.refuse };
  const els = env.els = {};
  let timers = [], tid = 0, now = 0;
  const settle = env.settle = async () => { for (let i = 0; i < 15; i++) await new Promise(r => setImmediate(r)); };
  env.advance = async ms => {
    const end = now + ms;
    for (;;) {
      const due = timers.filter(t => t.at <= end).sort((a, b) => a.at - b.at || a.id - b.id)[0];
      if (!due) break;
      timers = timers.filter(t => t !== due);
      now = Math.max(now, due.at);
      due.fn();
      await settle();
    }
    now = end;
    await settle();
  };
  function serve(b) {
    if (env.fail[b.action]) return { ok: false, error: env.fail[b.action] };
    if (b.action === 'users-page') {
      if (env.refuse) return { ok: false, kind: 'forbidden', error: "That account operation requires the 'Users & groups' permission (full user management)." };
      const base = { ok: true, me: env.caller, groups: GROUPS(env.caller) };
      if (b.user !== undefined) {
        if (!store[b.user]) return Object.assign(base, { users: [] });
        return Object.assign(base, { users: [row(b.user)], sub_users: names.filter(n => store[n].managed_by === b.user) });
      }
      const find = b.find ? String(b.find).toLowerCase() : '';
      const list = find ? names.filter(n => n.toLowerCase().includes(find)) : names;
      const to = Math.min(list.length, b.limit || 50);
      const out = Object.assign(base, { users: list.slice(0, to).map(row), limit: b.limit, total: list.length });
      if (to < list.length) out.next_cursor = 'c' + to;
      return out;
    }
    if (b.action === 'rename') {
      // cmd_rename keeps [a-zA-Z0-9_.-] of what was typed and answers the name the account now has
      const now = String(b.to).replace(/[^a-zA-Z0-9_.-]/g, '');
      if (!now) return { ok: false, error: 'Invalid new username' };
      return { ok: true, user: now, message: 'Account renamed' };
    }
    if (b.action === 'settings-set') {
      const k = b.key, v = b.value;
      if (store[b.username]) store[b.username][k] = (k === 'ui') ? (v === 'on') : (k === 'comment' ? String(v).trim() : v);
    }
    return ANSWERS[b.action] || { ok: true };
  }
  const reply = body => ({ ok: true, status: 200, json: () => Promise.resolve(body) });
  function fetchStub(url, o) {
    if (url.indexOf('action=users') !== -1 && o && o.body) {
      const b = JSON.parse(o.body);
      if (env.posts.length > 80) throw new Error('runaway: more than 80 requests');
      env.posts.push(b);
      if (env.hold && b.action === 'users-page') return new Promise(resolve => env.held.push({ b, resolve: () => resolve(reply(serve(b))) }));
      return Promise.resolve(reply(serve(b)));
    }
    if (url.indexOf('channel-services') !== -1) { env.gets.push('channel-services'); return Promise.resolve(reply({ ok: true, services: {}, labels: {} })); }
    if (url.indexOf('recent-changes') !== -1) { env.gets.push('recent-changes'); return Promise.resolve(reply({ ok: true, changes: {} })); }
    env.gets.push(url);
    return Promise.resolve(reply({ ok: true }));
  }
  // A tiny DOM. Static elements of the page (status, account-card, ...) are made on first use,
  // as before. What is put into an element's innerHTML on the ACCOUNT page is parsed into nodes
  // (tag, attributes, children, parent), registered by id, so that a redraw which moves a node
  // across, or puts typed text back, is seen to do it. No browser is in this.
  const registry = {};
  const VOID = { input: 1, br: 1, hr: 1, img: 1, meta: 1, link: 1, col: 1 };
  function unregister(n) { (n.children || []).forEach(c => { if (c && c.tag) { if (c.id && registry[c.id] === c) delete registry[c.id]; unregister(c); } }); }
  function parseInto(parent, html) {
    unregister(parent);
    parent.children = [];
    const stack = [parent];
    const rx = /<!--[\s\S]*?-->|<\/([a-zA-Z0-9]+)\s*>|<([a-zA-Z0-9]+)((?:\s+[^\s=>\/]+(?:\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+))?)*)\s*(\/?)>|([^<]+)/g;
    let m;
    while ((m = rx.exec(html))) {
      if (m[1]) {
        const tag = m[1].toLowerCase();
        for (let i = stack.length - 1; i > 0; i--) { if (stack[i].tag === tag) { stack.length = i; break; } }
      } else if (m[2]) {
        const attrs = {}; let a; const ra = /([^\s=]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+)))?/g;
        while ((a = ra.exec(m[3] || ''))) attrs[a[1]] = a[2] !== undefined ? a[2] : a[3] !== undefined ? a[3] : a[4] !== undefined ? a[4] : '';
        const n = mkEl(attrs.id || '');
        n.tag = m[2].toLowerCase(); n.attrs = attrs; n.type = attrs.type || (n.tag === 'input' ? 'text' : '');
        n.value = n.defaultValue = attrs.value !== undefined ? attrs.value : '';
        n.checked = n.defaultChecked = 'checked' in attrs; n.open = 'open' in attrs;
        n.parentNode = stack[stack.length - 1]; n.parentNode.children.push(n);
        if (n.id) registry[n.id] = n;
        if (!VOID[n.tag] && !m[4]) stack.push(n);
      } else if (m[5]) {
        const tn = { text: m[5], parentNode: stack[stack.length - 1] };
        stack[stack.length - 1].children.push(tn);
      }
    }
  }
  const textOf = n => n.text !== undefined ? n.text : (n.children || []).map(textOf).join('');
  function mkEl(id) {
    const e = { id, _text: null, style: {}, value: '', children: [], listeners: {}, className: '', checked: false, htmlSet: 0, href: '',
      addEventListener(t, f) { (this.listeners[t] = this.listeners[t] || []).push(f); },
      appendChild(c) { this.children.push(c); return c; }, removeChild() {},
      setAttribute() {}, removeAttribute() {}, scrollIntoView() {}, click() {},
      focus() { document.activeElement = this; },
      setSelectionRange(a, b) { this.selectionStart = a; this.selectionEnd = b; },
      contains(n) { for (let x = n; x; x = x.parentNode) if (x === this) return true; return false; },
      replaceChild(nw, old) {
        const i = this.children.indexOf(old);
        if (i < 0) return old;
        this.children[i] = nw; nw.parentNode = this; old.parentNode = null;
        if (nw.id) registry[nw.id] = nw;
        return old;
      },
      querySelector() { return null; },
      querySelectorAll(sel) {
        const tags = String(sel).split(',').map(s => s.trim().toLowerCase());
        const out = [];
        (function walk(n) { (n.children || []).forEach(c => { if (c && c.tag) { if (tags.includes(c.tag)) out.push(c); walk(c); } }); })(this);
        return out;
      },
      classList: { add() {}, remove() {}, toggle() {}, contains() { return false; } },
      options: [], parentElement: null, dataset: {}, hidden: false, scrollTop: 0, selectionStart: null, selectionEnd: null };
    Object.defineProperty(e, 'textContent', {
      get() { return this._text !== null ? this._text : (this._html !== undefined ? textOf(this) : ''); },
      set(v) { this._text = String(v); this.children = []; this._html = undefined; } });
    let html = '';
    Object.defineProperty(e, 'innerHTML', { get() { return html; },
      set(v) { html = String(v); e.htmlSet++; e._text = null; e._html = html; if (which === 'user') parseInto(e, html); } });
    return e;
  }
  const document = {
    getElementById(id) { return registry[id] || els[id] || (els[id] = mkEl(id)); },
    createElement(t) { return mkEl('new-' + t); },
    activeElement: null,
    querySelector() { return null; }, querySelectorAll() { return []; },
    addEventListener() {}, body: mkEl('body'), title: ''
  };
  const location = { search: opts.search || '', pathname: '/x', origin: 'https://site.example',
    set href(v) { env.nav.push(v); }, get href() { return ''; },
    replace(v) { env.replaced.push(v); }, assign(v) { env.nav.push(v); } };
  const win = { mgJson: r => r.json(), CSS: { escape: s => String(s) }, addEventListener() {}, location, pageYOffset: 0, scrollTo(x, y) { env.scrolls.push(y); }, confirm(text) { env.winConfirms.push(text); return env.winConfirm; },
    mgStartPageControl(el, u) { env.starts.push(u); } };
  const sandbox = {
    document, location, window: win, CSS: win.CSS, fetch: fetchStub, history: { replaceState() {} },
    setTimeout(fn, ms) { const id = ++tid; timers.push({ id, at: now + (ms || 0), fn }); return id; },
    clearTimeout(id) { timers = timers.filter(t => t.id !== id); },
    console, navigator: {}, Promise, JSON, Object, Array, String, Number, Math, Date, RegExp,
    encodeURIComponent, decodeURIComponent, parseInt, isNaN, Error, alert() {}, confirm(text) { env.winConfirms.push(text); return env.winConfirm; }, Blob: function() {}, URL: { createObjectURL() { return ''; }, revokeObjectURL() {} },
    mgToast(msg, kind) { env.toasts.push([msg, kind]); if (kind === 'error') env.toastErrors++; },
    mgGroupLabel: g => '@' + g, mgGroupName: s => String(s || '').replace(/^@/, ''),
    mgConfirm(text) { env.confirms.push(text); return Promise.resolve(true); },
    localStorage: { getItem() { return null; }, setItem() {} }
  };
  sandbox.mgStartPageControl = win.mgStartPageControl;
  sandbox.globalThis = sandbox;
  vm.createContext(sandbox);
  const ctx = env.ctx = code => vm.runInContext(code, sandbox);
  const src = fs.readFileSync(which === 'user' ? userPage : usersPage, 'utf8');
  let js = '', m; const re = /<script(?![^>]*\bsrc=)[^>]*>([\s\S]*?)<\/script>/g;
  while ((m = re.exec(src))) { if (m[1].length > js.length) js = m[1]; }
  const assets = [], rs = /<script[^>]*\bsrc="\/manager\/assets\/([^"?]+)/g;
  while ((m = rs.exec(src))) assets.push(m[1]);
  env.start = async () => {
    assets.forEach(a => ctx(fs.readFileSync(assetDir + '/' + a, 'utf8')));
    ctx(js);
    await settle();
    return env;
  };
  env.set = (id, v) => { document.getElementById(id).value = v; };
  env.el = id => document.getElementById(id);
  env.run = async code => { ctx(code); await settle(); };
  env.writes = () => env.posts.filter(r => r.action !== 'users-page');
  return env;
}
const page = async (search, opts) => makeEnv('user', Object.assign({ search }, opts)).start();
const list = async (search, opts) => makeEnv('users', Object.assign({ search }, opts)).start();
const q = name => '?name=' + encodeURIComponent(name);
const handlers = html => { const s = {}; let m; const rx = /\bon(?:click|change|input|toggle)="([A-Za-z0-9_]+)\(/g; while ((m = rx.exec(html))) s[m[1]] = 1; return Object.keys(s).sort(); };

const scenarios = {
  async open() {
    const e = await page(q('bob'));
    return { posts: e.posts, gets: e.gets, starts: e.starts, title: e.el('account-title').innerHTML, body: e.el('account-body').innerHTML,
      card_display: e.el('account-card').style.display === undefined ? '' : e.el('account-card').style.display,
      missing_display: e.el('account-missing').style.display };
  },

  async names() {
    const cases = [
      { label: 'at, dots, capitals', name: 'Mary.Smith@Example.org', search: q('Mary.Smith@Example.org') },
      { label: 'a plus', name: 'a+b@x.org', search: q('a+b@x.org') },
      { label: 'a plus (raw, not encoded)', name: 'a+b@x.org', search: '?name=a+b@x.org' },
      { label: 'a space', name: 'a b', search: '?name=a%20b' },
      { label: 'a no-break space', name: 'a b', search: '?name=a%C2%A0b' },
      { label: 'an ampersand and a quote', name: "o'x&y", search: q("o'x&y") },
    ];
    let roundTrip = 1;
    for (const c of cases) {
      const e = await page(c.search);
      const ask = e.posts.filter(p => p.action === 'users-page')[0] || {};
      c.asked = ask.user;
      c.posts = e.posts.length;
      c.title = e.el('account-title').innerHTML;
      c.body = e.el('account-body').innerHTML;
      const url = e.ctx('accountUrl')(c.name);
      const back = decodeURIComponent((/[?&]name=([^&]*)/.exec(url) || [])[1] || '');
      if (back !== c.name) roundTrip = 0;
    }
    const bad = await page('?name=%E0%A4%A');
    const none = await page('');
    return { cases, round_trip: roundTrip, bad_requests: bad.posts.length + bad.gets.length + bad.starts.length, bad_problem: bad.el('account-missing').textContent,
      none_requests: none.posts.length + none.gets.length + none.starts.length };
  },

  async controls() {
    const e = await page(q('bob'));
    const calls = [];
    const run = async (fn, code) => {
      const before = e.posts.length, cb = e.confirms.length;
      await e.run(code);
      calls.push({ fn, requests: e.posts.slice(before).filter(r => r.action !== 'users-page'), confirms: e.confirms.slice(cb) });
    };
    await run('setUserType ai', "setUserType('bob','ai')");
    await run('setUserType human', "setUserType('bob','human')");
    e.set('dn-bob', 'Bob B');  await run('saveDisplayName', "saveDisplayName('bob')");
    e.set('note-bob', 'a note'); await run('saveComment', "saveComment('bob')");
    e.set('email-bob', 'b@example.org'); await run('saveEmail', "saveEmail('bob')");
    e.set('phone-bob', '+44 1'); await run('savePhone', "savePhone('bob')");
    e.set('pw-bob', 'secret1'); await run('savePassword', "savePassword('bob')");
    await run('setupLink', "setupLink('bob', false)");
    await run('setupLink reset', "setupLink('bob', true)");
    await run('cancelSetupLink', "cancelSetupLink('bob')");
    await run('disable2fa', "disable2fa('bob')");
    await run('cancel2fa', "cancel2fa('bob')");
    await run('wipePasskeys', "wipePasskeys('bob')");
    await run('toggleGroup on', "toggleGroup('bob','editors',{checked:true})");
    await run('toggleGroup off', "toggleGroup('bob','editors',{checked:false})");
    await run('connectAs web', "connectAs('bob','web')");
    await run('regenerateConnectCode', "regenerateConnectCode('bob')");
    await run('connectAs desktop', "connectAs('bob','desktop')");
    await run('connectAs code', "connectAs('bob','code')");
    await run('loadPermGrid', "loadPermGrid('bob',{open:true})");
    e.set('exp-bob', '2027-01-31'); await run('setExpiry', "setExpiry('bob')");
    await run('clearExpiry', "clearExpiry('bob')");
    e.set('rename-bob', 'robert'); await run('renameUser', "renameUser('bob')");
    e.set('reassign-bob', 'dave'); await run('reassignUser', "reassignUser('bob')");
    await run('promoteUser', "promoteUser('bob')");
    await run('toggleScopeIndependent on', "toggleScopeIndependent('bob', true)");
    await run('toggleScopeIndependent off', "toggleScopeIndependent('bob', false)");
    await run('toggleDisabled disable', "toggleDisabled('bob', false)");
    await run('toggleDisabled enable', "toggleDisabled('bob', true)");
    await run('deleteUser', "deleteUser('bob')");
    return { controls: calls };
  },

  async aftersave() {
    const e = await page(q('bob'));
    let n = e.posts.length;
    e.set('note-bob', 'hello'); await e.run("saveComment('bob')");
    const after = e.posts.slice(n);
    const body = e.el('account-body').innerHTML, msg = e.el('notemsg-bob').textContent;
    n = e.posts.length;
    e.fail['settings-set'] = 'Not allowed';
    e.set('note-bob', 'no'); await e.run("saveComment('bob')");
    const refused_after = e.posts.slice(n), refused_msg = e.el('notemsg-bob').textContent;
    delete e.fail['settings-set'];
    n = e.posts.length;
    await e.run("toggleGroup('bob','editors',{checked:true})");
    return { after, body, msg, refused_after, refused_msg, group_after: e.posts.slice(n) };
  },

  // two reads in flight; the later one is answered first, the earlier one after it
  async race() {
    const e = await page(q('bob'));
    e.hold = true;
    e.ctx('reloadAccount()'); e.ctx('reloadAccount()'); await e.settle();
    const pair = e.held.splice(0, 2);
    store.bob.comment = 'second'; pair[1].resolve(); await e.settle();
    store.bob.comment = 'first';  pair[0].resolve(); await e.settle();
    store.bob.comment = '';
    return { body: e.el('account-body').innerHTML };
  },

  async leave() {
    const e = await page(q('bob'));
    let n = e.posts.length;
    await e.run("deleteUser('bob')");
    const delete_nav = e.nav.slice(), delete_after = e.posts.slice(n);
    const renames = {}, rename_after = {};
    for (const to of ['Robert@Example.org', 'Jo Bloggs', 'a+b@x.org', 'robert', 'Mixed.Case_1-x', '  spaced  ']) {
      const f = await page(q('bob'));
      n = f.posts.length;
      f.set('rename-bob', to); await f.run("renameUser('bob')");
      renames[to] = f.nav.slice(); rename_after[to] = f.posts.slice(n);
    }
    // an answer without the new field (an older tool): the text typed is used
    const g = await page(q('bob'));
    g.fail = {};
    g.ctx("var __a = apiCall; apiCall = function(b) { return b.action === 'rename' ? Promise.resolve({ ok: true }) : __a(b); };");
    g.set('rename-bob', 'plain'); await g.run("renameUser('bob')");
    // nothing left of the text: the server refuses and the page stays
    const h = await page(q('bob'));
    h.set('rename-bob', '@@@'); await h.run("renameUser('bob')");
    return { delete_nav, delete_after, renames, rename_after, no_field_nav: g.nav.slice(), refused_nav: h.nav.slice(), refused_msg: h.el('renmsg-bob').textContent };
  },

  async renamed_arrival() {
    store.RobertExample_org = null; delete store.RobertExample_org;
    store['RobertExample.org'] = { ui: true };
    const e = await page('?name=RobertExample.org&typed=Robert%40Example.org');
    const same = await page('?name=bob&typed=bob');
    const plain = await page(q('bob'));
    const bad = await page('?name=RobertExample.org&typed=%E0%A4%A');
    delete store['RobertExample.org'];
    return { toasts: e.toasts, posts: e.posts.length, asked: (e.posts[0] || {}).user, same_toasts: same.toasts, plain_toasts: plain.toasts, bad_toasts: bad.toasts };
  },

  // what a save must not destroy: the credential, the setup link, the 2FA box, typed text, focus, scroll
  async keep() {
    store.bob.ui = false;   // an AI account: the credential and connect panels are drawn for it
    const e = await page(q('bob'));
    const panelOf = env => id => { const p = env.el(id); return { text: p.innerHTML, shown: p.style.display, attached: env.el('account-body').contains(p), same_node: p === env.ctx("document.getElementById('" + id + "')") }; };
    const panel = panelOf(e);
    const out = {};
    await e.run("generateCredential('bob')");
    out.cred_made = panel('cred-bob');
    e.set('note-bob', 'n1'); await e.run("saveComment('bob')");   out.cred_after_note = panel('cred-bob');
    await e.run("toggleGroup('bob','editors',{checked:true})");   out.cred_after_group = panel('cred-bob');
    e.set('email-bob', 'x@y.org'); await e.run("saveEmail('bob')"); out.cred_after_email = panel('cred-bob');
    e.set('phone-bob', '+44 1'); await e.run("savePhone('bob')");   out.cred_after_phone = panel('cred-bob');
    e.set('exp-bob', '2030-01-01'); await e.run("setExpiry('bob')"); out.cred_after_expiry = panel('cred-bob');
    await e.run("wipePasskeys('bob')");                            out.cred_after_wipe = panel('cred-bob');
    e.set('note-bob', 'n2'); await e.run("saveComment('bob')");   out.cred_after_note2 = panel('cred-bob');
    // the connect panel with its pairing code
    e.el('onb-bob').style.display = 'block'; e.el('onb-bob').innerHTML = '<code id="cc-bob">PAIR-4321</code>';
    e.set('note-bob', 'n4'); await e.run("saveComment('bob')");   out.onb_after_note = panel('onb-bob');

    // a human account: the setup link and the two-factor box are drawn for it
    store.bob.ui = true;
    const u = await page(q('bob'));
    const upanel = panelOf(u);
    await u.run("setupLink('bob', false)");
    out.setup_made = upanel('setup-bob');
    u.set('note-bob', 'n2'); await u.run("saveComment('bob')");   out.setup_after_note = upanel('setup-bob');
    // the 2FA box (the page draws one when a secret is being enrolled)
    u.el('mfa-bob').style.display = 'block'; u.el('mfa-bob').innerHTML = '<code id="mfasecret-bob">SECRET123</code>';
    u.set('note-bob', 'n3'); await u.run("saveComment('bob')");   out.mfa_after_note = upanel('mfa-bob');
    // 2FA reset: the secret it showed is no longer true, and goes
    await u.run("disable2fa('bob')");                              out.mfa_after_reset = upanel('mfa-bob');
    out.setup_after_reset = upanel('setup-bob');

    // text typed and not saved survives a save of another field; the saved field is what the server holds
    const f = await page(q('bob'));
    f.set('phone-bob', '+44 7700 900'); f.set('dn-bob', 'Draft name'); f.set('rename-bob', 'newname'); f.set('reassign-bob', 'car');
    f.set('note-bob', 'saved note');
    await f.run("saveComment('bob')");
    out.typed = { phone: f.el('phone-bob').value, dn: f.el('dn-bob').value, rename: f.el('rename-bob').value, reassign: f.el('reassign-bob').value, note: f.el('note-bob').value };
    // the field just saved shows what the server holds (it trims a note), not what was typed
    f.set('note-bob', '  padded  '); await f.run("saveComment('bob')");
    out.note_fresh = f.el('note-bob').value;
    // the password field is the one just saved: it comes back empty
    f.set('pw-bob', 'a-long-password-1'); await f.run("savePassword('bob')");
    out.pw_after = f.el('pw-bob').value;
    out.typed_after_pw = f.el('phone-bob').value;

    // focus, caret and scroll
    const g = await page(q('bob'));
    g.set('phone-bob', '12345'); const ph = g.el('phone-bob'); ph.focus(); ph.setSelectionRange(2, 4);
    g.ctx('window.pageYOffset = 250');
    g.set('note-bob', 'z'); await g.run("saveComment('bob')");
    const act = g.ctx('document.activeElement');
    const now_ph = g.el('phone-bob');
    out.focus = { id: act && act.id, fresh_node: act === now_ph, start: now_ph.selectionStart, end: now_ph.selectionEnd, scrolls: g.scrolls.slice() };
    // an open <details> stays open
    const h = await page(q('bob'));
    const ds = h.el('account-body').querySelectorAll('details');
    out.details_count = ds.length;
    if (ds.length) { ds[0].open = true; h.set('note-bob', 'q'); await h.run("saveComment('bob')"); out.details_open = h.el('account-body').querySelectorAll('details')[0].open; }
    return out;
  },

  // the save went through and the read after it failed: the editor stays, the problem is a message
  async keep_fail() {
    store.bob.ui = false;
    const e = await page(q('bob'));
    await e.run("generateCredential('bob')");
    const htmlSet = e.el('account-body').htmlSet, before = e.el('account-body').innerHTML;
    e.fail['users-page'] = 'The accounts store is busy';
    e.set('phone-bob', 'typed not saved'); e.set('note-bob', 'kept?');
    await e.run("saveComment('bob')");
    const out = {
      html_set_again: e.el('account-body').htmlSet - htmlSet,
      body_same: e.el('account-body').innerHTML === before,
      card_display: e.el('account-card').style.display, missing_display: e.el('account-missing').style.display,
      saved_msg: e.el('notemsg-bob').textContent, toasts: e.toasts.slice(),
      cred_attached: e.el('account-body').contains(e.el('cred-bob')), phone: e.el('phone-bob').value,
    };
    // and a read that does not answer at all
    const f = await page(q('bob'));
    f.ctx("var __b = apiCall; apiCall = function(b) { return b.action === 'users-page' ? Promise.reject(new Error('network down')) : __b(b); };");
    f.set('note-bob', 'x'); await f.run("saveComment('bob')");
    out.thrown = { saved_msg: f.el('notemsg-bob').textContent, card_display: f.el('account-card').style.display, missing_display: f.el('account-missing').style.display, toasts: f.toasts.slice() };
    // the account gone at the re-read (deleted by someone else): the editor stays, and says so
    const g = await page(q('bob'));
    const keepBob = store.bob; delete store.bob;
    g.set('note-bob', 'y'); await g.run("saveComment('bob')");
    store.bob = keepBob;
    out.gone = { card_display: g.el('account-card').style.display, missing_display: g.el('account-missing').style.display, toasts: g.toasts.slice() };
    return out;
  },

  // the last group that grants the manager interface: a confirm first
  async lastgroup() {
    const e = await page(q('bob'));
    const uis = e.ctx("Object.keys(uiGroups).sort()");
    e.ctx("allGroups['mgrs'] = ['bob']; allGroups['subs'] = []; allGroups['ops'] = []");
    const out = { ui_groups: uis };
    e.winConfirm = false;
    let n = e.posts.length;
    e.ctx("globalThis.__el = { checked: false }; toggleGroup('bob', 'mgrs', __el);"); await e.settle();
    out.decline = { asked: e.winConfirms.slice(), sent: e.posts.slice(n), checked: e.ctx('__el.checked') };
    e.winConfirm = true; e.winConfirms.length = 0; n = e.posts.length;
    e.ctx("globalThis.__el = { checked: false }; toggleGroup('bob', 'mgrs', __el);"); await e.settle();
    out.accept = { asked: e.winConfirms.slice(), sent: e.posts.slice(n) };
    // a second group that grants the interface: no question
    e.ctx("allGroups['mgrs'] = ['bob']; allGroups['subs'] = ['bob']");
    e.winConfirms.length = 0; n = e.posts.length;
    e.ctx("globalThis.__el = { checked: false }; toggleGroup('bob', 'mgrs', __el);"); await e.settle();
    out.second = { asked: e.winConfirms.slice(), sent: e.posts.slice(n) };
    // a group that does not grant the interface: no question either
    e.ctx("allGroups['editors'] = ['bob']; allGroups['mgrs'] = ['bob']; allGroups['subs'] = []");
    e.winConfirms.length = 0; n = e.posts.length;
    e.ctx("globalThis.__el = { checked: false }; toggleGroup('bob', 'editors', __el);"); await e.settle();
    out.plain = { asked: e.winConfirms.slice(), sent: e.posts.slice(n) };
    return out;
  },

  // the heading and the page escape an account name that is markup
  async heading_markup() {
    const name = '<i>m</i>&"\'';
    store[name] = { ui: true };
    const e = await page(q(name));
    delete store[name];
    return { title: e.el('account-title').innerHTML, body: e.el('account-body').innerHTML, asked: (e.posts[0] || {}).user };
  },

  async missing() {
    const e = await page(q('ghost'));
    const n = e.el('account-missing');
    return { note: n.textContent + (n.children[0] ? n.children[0].textContent : ''), note_html_set: n.htmlSet, link_href: n.children[0] && n.children[0].href,
      note_display: n.style.display, card_display: e.el('account-card').style.display, body: e.el('account-body').innerHTML, starts_count: e.starts.length };
  },
  async missing_markup() {
    const e = await page(q('<b>x</b>'));
    const n = e.el('account-missing');
    return { note: n.textContent, note_html_set: n.htmlSet };
  },

  async refused() {
    const e = await page(q('bob'), { refuse: true });
    const n = e.el('account-missing');
    return { note: n.textContent, link_href: n.children[0] && n.children[0].href, card_display: e.el('account-card').style.display,
      body: e.el('account-body').innerHTML, title: e.el('account-title').innerHTML, posts: e.posts };
  },

  async callers() {
    const out = {};
    for (const who of ['boss', 'op', 'dele']) {
      const e = await page(q('bob'), { caller: who });
      const html = e.el('account-body').innerHTML;
      out[who] = { handlers: handlers(html), top_level_button: /Make top level/.test(html), scope_ceiling: /Scope ceiling/.test(html) };
    }
    const e = await page(q('carol'), { caller: 'boss' });
    const h = e.el('account-body').innerHTML;
    out.boss_top = { top_level_button: /Make top level/.test(h) };
    return out;
  },

  async suggest() {
    const e = await page(q('bob'));
    const opts = () => (e.el('reassign-list-bob').innerHTML.match(/value="([^"]*)"/g) || []).map(s => s.slice(7, -1));
    let n = e.posts.length;
    e.ctx("suggestParents('bob','Na')");
    await e.advance(100);
    e.ctx("suggestParents('bob','Name')");   // typed over before the pause was over: one ask
    await e.advance(300);
    const asks = e.posts.slice(n);
    const options = opts();
    // two asks out: the later text's answer comes first, the earlier one's after it
    e.hold = true;
    e.ctx("suggestParents('bob','Mary')"); await e.advance(300);
    e.ctx("suggestParents('bob','ZED')"); await e.advance(300);
    const pair = e.held.splice(0, 2);
    pair[1].resolve(); await e.settle();
    const zed = opts();
    pair[0].resolve(); await e.settle();
    const after_older = opts();
    e.hold = false;
    e.ctx("suggestParents('bob','')");
    await e.advance(10);
    return { asks, options, zed, after_older, cleared: e.el('reassign-list-bob').innerHTML };
  },

  async list_links() {
    const unesc = s => s.replace(/&quot;/g, '"').replace(/&#39;/g, "'").replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&amp;/g, '&');
    const view = e => {
      const html = e.el('user-list').innerHTML;
      let m; const drawn = [], hrefs = [], encoded = [];
      const rd = /data-user="([^"]*)"/g;
      while ((m = rd.exec(html))) { if (!drawn.includes(m[1])) drawn.push(m[1]); }
      const rh = /<a class="mg-btn mg-btn-sm mg-configbtn"[^>]*href="([^"]*)"/g;
      while ((m = rh.exec(html))) hrefs.push(unesc(m[1]));
      // the name each row carries, encoded as a link must carry it, in the order the Edit links come
      const rx = /data-cfg="([^"]*)"/g;
      while ((m = rx.exec(html))) encoded.push(encodeURIComponent(unesc(m[1])));
      return { drawn, hrefs, encoded, html };
    };
    const e = await list('');
    const first = view(e);
    first.posts = e.posts.slice();
    // a find that brings names with an @, a plus, dots and capitals
    const box = e.el('user-find'); box.value = '@';
    (box.listeners.input || []).forEach(f => f({ target: box }));
    await e.advance(300);
    return { first, find: view(e) };
  },

  async list_redirect() {
    const a = await list('?user=Mary.Smith%40Example.org');
    const b = await list('?user=a%2Bb%40x.org');
    const c = await list('?user=a%20b');
    const d = await list('?user=%E0%A4%A');
    const rd = /data-user="([^"]*)"/g; let m; const drawn = []; const html = d.el('user-list').innerHTML;
    while ((m = rd.exec(html))) { if (!drawn.includes(m[1])) drawn.push(m[1]); }
    return { replaced: a.replaced, requests: a.posts.length + a.gets.length, plus_replaced: b.replaced, space_replaced: c.replaced, bad_replaced: d.replaced, bad_drawn: drawn };
  },

  async list_find() {
    const typeIt = async (e, text) => {
      const box = e.el('user-find'); box.value = text;
      (box.listeners.input || []).forEach(f => f({ target: box }));
      await e.advance(300);
    };
    const press = (e, key) => { const box = e.el('user-find'); (box.listeners.keydown || []).forEach(f => f({ key, target: box })); };
    const view = e => { const o = e.el('user-find-open'); return { display: o.style.display, href: o.children[0] && o.children[0].href, text: o.children[0] && o.children[0].textContent }; };
    const e1 = await list('');
    await typeIt(e1, 'mary.smith@example.org');
    const exact = view(e1); press(e1, 'Enter'); exact.nav = e1.nav.slice();
    const e2 = await list('');
    await typeIt(e2, 'kid');
    const one = view(e2);
    const e3 = await list('');
    await typeIt(e3, 'Member.Name');
    const many = view(e3);
    many.hrefs = (e3.el('user-list').innerHTML.match(/mg-configbtn" data-cfg/g) || []);
    // a text typed over the first, the pause not yet over: Enter goes nowhere (the offer is the old text's)
    const e4 = await list('');
    await typeIt(e4, 'kid');
    const box = e4.el('user-find'); box.value = 'Mem';
    (box.listeners.input || []).forEach(f => f({ target: box }));
    press(e4, 'Enter');
    const changed = { nav: e4.nav.slice() };
    await e4.advance(300);
    changed.display = view(e4).display;   // the new text has many matches and none exact
    return { exact, one, many, changed };
  },
};

(async () => {
  try {
    const r = await scenarios[scenarioName]();
    process.stdout.write(JSON.stringify(r));
  } catch (e) {
    process.stdout.write(JSON.stringify({ error: String(e && e.stack || e) }));
  }
  process.exit(0);
})();
