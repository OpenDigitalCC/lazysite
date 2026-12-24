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
#     answers (it keeps [a-zA-Z0-9_.-] of the text; when that differs the page says so on arrival,
#     from sessionStorage and never from the address)
#   * a save keeps the credential, setup link and pairing code on show, the text typed and
#     not saved, focus and scroll; a read that fails after a save leaves the editor and says so
#   * the confirm before the last manager-interface group is removed; the heading escapes markup
#   * an account that is not there says so and links back to the list; a read the server refuses
#     shows the server's words and none of the account's data
#   * the controls shown to the operator, to a manage_users holder, and to a delegate
#   * "move under" is a <select> from mgPrincipalSelect (SM305), filled by one `list` when it is first focused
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
        'Robert@Example.org' => '/manager/user?name=RobertExample.org',
        'Jo Bloggs'          => '/manager/user?name=JoBloggs',
        'a+b@x.org'          => '/manager/user?name=abx.org',
        'robert'             => '/manager/user?name=robert',
        'Mixed.Case_1-x'     => '/manager/user?name=Mixed.Case_1-x',
        '  spaced  '         => '/manager/user?name=spaced',
    );
    for my $to ( sort keys %want ) {
        is_deeply( $o->{renames}{$to}, [ $want{$to} ], "renamed with '$to': the page of the name the account now has" );
    }
    is_deeply( $o->{rename_after}{'Robert@Example.org'}, [ { action => 'rename', username => 'bob', to => 'Robert@Example.org' } ], 'with no read of the old name' );
    for my $to ( 'Robert@Example.org', 'Jo Bloggs', 'a+b@x.org' ) {
        unlike( $o->{renames}{$to}[0], qr/typed/, "'$to': the address carries no text typed" );
        like( $o->{stored}{$to}{ $o->{key} }, qr/"typed":/, "'$to': what was typed is in the one storage key" );
    }
    is_deeply( $o->{nochange}{nav}, [], 'a rename that changes nothing on the server: the page stays' );
    like( $o->{nochange}{msg}, qr/^Nothing changed\..*present name/, 'and says that nothing changed, and why' );
    like( $o->{nochange}{cls}, qr/mg-status-error/, 'in the line of the rename' );
    is_deeply( $o->{nochange}{session}, {}, 'and stores nothing' );
    is_deeply( $o->{nochange}{toasts}, [], 'and no message of a rename' );
    is_deeply( $o->{thrown}{nav}, ['/manager/user?name=RobertExample.org'], 'storage that throws: the page of the new name is still gone to' );
    is( $o->{thrown}{msg}, 'Renamed.', 'and the rename is reported' );
    is_deeply( $o->{no_field_nav}, ['/manager/user?name=plain'], 'an answer without the name falls back to the text typed' );
    is_deeply( $o->{refused_nav}, [], 'a name with nothing left of it is refused and the page stays' );
    is( $o->{refused_msg}, 'Invalid new username', 'with the server\'s words' );
};

subtest 'arriving after a rename that dropped characters says so, once, from storage' => sub {
    my $o = scenario('renamed_arrival');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    is( $o->{first_asked}, 'RobertExample.org', 'the account asked for is the name in the address' );
    is( $o->{first_posts}, 1, 'and nothing more is asked because of the text' );
    is( scalar @{ $o->{first_toasts} }, 1, 'one message' );
    like( $o->{first_toasts}[0][0], qr/Renamed to "RobertExample\.org"/, 'it names the name the account now has' );
    like( $o->{first_toasts}[0][0], qr/"Robert\@Example\.org" were dropped/, 'and the text typed, whose other characters were dropped' );
    is( $o->{left}, 0, 'what was stored is taken away on arrival' );
    is_deeply( $o->{reload_toasts}, [], 'a reload says nothing' );
    is_deeply( $o->{craft_toasts}, [], 'a crafted address (?typed=) says nothing' );
    is_deeply( $o->{craft2_toasts}, [], 'not even one that names the account that was renamed' );
    is_deeply( $o->{wrong_toasts}, [], 'a text stored for another name says nothing' );
    is( $o->{wrong_left}, 0, '... and is taken away' );
    is_deeply( $o->{eq_toasts}, [], 'a text that is the name says nothing' );
    is_deeply( $o->{bad_toasts}, [], 'a malformed value says nothing' );
    ok( $o->{bad_body}, '... and the page opens' );
    is( scalar @{ $o->{long_toasts} }, 1, 'a long text: one message' );
    like( $o->{long_toasts}[0][0], qr/"a\+x{78}\.\.\."/, 'cut to 80 characters' );
    unlike( $o->{long_toasts}[0][0], qr/x{79}/, 'no more than that' );
    is_deeply( $o->{thr_toasts}, [], 'storage that throws: no message' );
    ok( $o->{thr_body}, '... and the page opens' );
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
    is_deeply( $o->{once_shown}, [qw(cred- setup- onb-)], 'a redraw carries the credential, setup link and pairing code, and no panel that nothing fills' );
    like( $o->{onb_after_note}{text}, qr/PAIR-4321/, 'a pairing code on show is still there after a save' );
    ok( $o->{onb_after_note}{attached}, '... in the editor' );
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
    is_deeply( $ops, [ qw(cancelSetupLink clearExpiry copyText deleteUser disable2fa loadParents loadPermGrid promoteUser reassignUser renameUser saveComment saveDisplayName saveEmail savePassword savePhone setExpiry setUserType setupLink toggleDisabled toggleGroup toggleScopeIndependent wipePasskeys) ], 'the operator: every control of the modal' );
    is_deeply( $dele, [ qw(cancelSetupLink clearExpiry copyText deleteUser disable2fa loadParents loadPermGrid reassignUser renameUser saveComment saveDisplayName saveEmail savePassword savePhone setExpiry setUserType setupLink toggleDisabled toggleGroup wipePasskeys) ], 'a delegate: the same, but not the operator-only ones (top level, scope ceiling)' );
    ok( $o->{boss}{top_level_button}, 'the operator is offered "top level" for an account that has a parent' );
    ok( $o->{boss}{scope_ceiling}, '... and the scope ceiling' );
    ok( !$o->{dele}{top_level_button} && !$o->{dele}{scope_ceiling}, 'a delegate is offered neither' );
    ok( !$o->{boss_top}{top_level_button}, 'an account already at top level is not offered "top level"' );
    # Measured against the modal on 8fc234734 for the same three callers: the same controls, but
    # "top level" was an option of the move-under list (so no promoteUser handler of its own) and
    # the parent picker was a list of the rows loaded.
};

subtest '"Move under" is a <select> from the shared picker, filled once when it is first used' => sub {
    my $o = scenario('parent');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    is_deeply( $o->{open_actions}, ['users-page'], 'opening the page asks nothing for the select' );
    like( $o->{select_html}, qr/<select class="mg-inp mg-principal-pick" id="reassign-bob" onfocus="loadParents\(/, 'it is the shared picker\'s select' );
    unlike( $o->{body}, qr/<datalist|list="reassign/, 'no datalist' );
    is( $o->{options_before}, 1, 'with only its empty option before it is used' );
    is( $o->{loading}, 'Loading...', 'a plain Loading... while the names come' );
    is_deeply( $o->{list_asks}, [ { action => 'list' } ], 'opening the control asks once, for the names, with no paging' );
    is( $o->{opened_twice}, 1, 'and focusing it again asks nothing more' );
    is( $o->{option_count}, 682, 'the options are the accounts of the site but the account itself (683 less one)' );
    ok( !$o->{has_self}, 'the account itself is not offered' );
    ok( !$o->{has_group}, 'no group is offered' );
    is( $o->{first_option}, 'move under (choose an account)', 'with an empty first option' );
    is_deeply( $o->{move}, [ { action => 'account-reassign', username => 'bob', to => 'acct003' } ], 'a move sends the account chosen' );
    is( $o->{kept_pick}, 'acct004', 'the choice stays after a save of another field' );
    is( $o->{kept_lists}, 1, '... without asking for the names again' );
    is( $o->{empty_requests}, 0, 'a move with nothing chosen sends nothing' );
    like( $o->{empty_toast}, qr/Choose an account/, '... and says so' );
    for my $w ( 'Cannot reassign an account to itself', "New parent 'ghost' not found", 'Cannot reassign: cycle' ) {
        ok( ( grep { $_->[0] eq $w && $_->[1] eq 'error' } @{ $o->{refusals} } ), "the server's refusal is shown: $w" );
    }
    is( $o->{failed}{restored}, 'move under (choose an account)', 'a list that fails puts the empty option back' );
    like( $o->{failed}{toast}, qr/could not be listed: The accounts store is busy/, '... and says so, in the server\'s words' );
    is( $o->{failed}{again}, 2, 'the next focus asks again' );
    is( $o->{failed}{options}, 682, '... and fills' );
    like( $o->{thrown}{toast}, qr/could not be listed: network down/, 'a list that never answers says so' );
};

subtest 'the select\'s onfocus attribute runs, and is escaped, for any name' => sub {
    my $o = scenario('parent_attr');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    for my $k (qw(plain odd)) {
        my $c = $o->{$k};
        ok( defined $c->{raw}, "$k: the select has an onfocus attribute" ) or next;
        is( $c->{threw}, undef, "$k: evaluating the attribute as the browser does throws nothing" );
        is( $c->{got},   $c->{name}, "$k: and it calls loadParents with the account's name" );
        ok( !$c->{unescaped_markup}, "$k: no markup of the name is in the page as markup" );
    }
    like( $o->{odd}{raw}, qr/&quot;/, 'a quote in the name is &quot; in the attribute' );
    like( $o->{odd}{raw}, qr/&lt;/,   'a < in the name is &lt; in the attribute' );
    unlike( $o->{odd}{raw}, qr/[<>"]/, 'and no raw quote or angle bracket is' );
};

subtest 'a second focus while the names are being asked for asks nothing more' => sub {
    my $o = scenario('parent_pending');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    is( $o->{asks}, 1, 'two focuses while `list` is pending: one request' );
};

subtest 'SM1656: "Move under" offers a delegate only itself and the accounts it manages' => sub {
    my $o = scenario('parent_callers');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    is_deeply( $o->{dele}{after}, [ 'Mary.Smith@Example.org', 'dele', 'kid1' ], 'a delegate: the accounts the read answered, and no other' );
    is( $o->{dele}{before}, 3, 'a delegate is offered them as the page opens' );
    is( $o->{dele}{lists}, 0, 'and the page asks for no list of every account' );
    is( $o->{boss}{after_count}, 682, 'the operator: every account but this one' );
    is( $o->{boss}{lists}, 1, 'after asking for the list' );
    is( $o->{op}{after_count}, 682, 'a manage_users holder who is not the operator: the same' );
    is( $o->{flag}{after_count}, 682, 'an unconfined caller the page does not know as operator (no move_under answered): every account' );
    is( $o->{flag}{lists}, 1, '... from the list asked on first focus' );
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
    my $n_mfa   = () = $u =~ /'mfa-'/g;
    my $n_clear = () = $u =~ /clearOnceShown\(user, \['mfa-'\]\)/g;
    ok( $n_mfa > 0 && $n_mfa == $n_clear, 'the mfa- panel is only ever cleared on this page, never filled' );
    unlike( $u, qr/&typed=|- typed\n/, 'the address carries no text typed (no typed parameter)' );
    unlike( $l, qr/withPinned|usersPinned|usersPinTried|focusUserFromUrl|cfg-sheet|configureUser|renderConfigSheet|closeConfig|rowsByUser|user-focus-note|showUserNote/, 'the list carries no modal and no pinned-account code' );
    unlike( $l, qr/user:\s*u\b/, 'and asks for no account by name' );
};

subtest 'an action that makes a once-shown panel untrue takes the panel away' => sub {
    my $o = scenario('onceshown');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    like( $o->{cred_made}{text}, qr/shown once.*tok123/s, 'a credential is shown' );
    like( $o->{cred_human}{text}, qr/tok123/, 'and is still there on the account when it is human' );
    is( $o->{cred_after_password}{text}, '', 'a password saved takes the credential away (the password replaced it)' );
    is( $o->{cred_after_password}{shown}, 'none', '... and hides the panel' );
    like( $o->{cred_after_refused_password}{text}, qr/tok123/, 'a password refused leaves the credential' );
    like( $o->{cred_after_link}{text}, qr/tok123/, 'a setup link that revokes nothing leaves the credential' );
    like( $o->{setup_made}{text}, qr/claim\?u=bob/, 'a setup link is shown' );
    is( $o->{cred_after_reset_link}{text}, '', 'a setup link that resets the credential takes the credential away' );
    is( $o->{setup_after_cancel}{text}, '', 'a cancelled setup link is taken away' );
    is( $o->{setup_after_cancel}{shown}, 'none', '... and hidden' );
    like( $o->{setup_after_refused_cancel}{text}, qr/claim\?u=bob/, 'a cancel that is refused leaves it' );
    like( $o->{before_disable}{cred}{text}, qr/tok123/, 'a credential is on show' );
    like( $o->{before_disable}{setup}{text}, qr/claim\?u=bob/, 'and a setup link' );
    like( $o->{cred_after_enable}{text}, qr/tok123/, 'enabling the account leaves the credential' );
    like( $o->{setup_after_enable}{text}, qr/claim\?u=bob/, '... and the setup link' );
    is( $o->{cred_after_disable}{text}, '', 'disabling the account takes the credential away' );
    is( $o->{setup_after_disable}{text}, '', '... and the setup link' );
    like( $o->{onb_after_enable}{text}, qr/PAIR-4321/, 'enabling leaves the connect panel' );
    is( $o->{onb_after_disable}{text}, '', 'disabling takes the connect panel away' );
    is( $o->{cred_after_disable_ai}{text}, '', '... and the credential of an AI account' );
};

subtest 'held state left stale by a failed read is read again before connectAs decides from it' => sub {
    my $o = scenario('stale');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    ok( $o->{stale_flag}, 'a read that failed after a save leaves the page knowing it is stale' );
    is_deeply( [ map { $_->{action} } @{ $o->{after} } ], [qw(users-page token)], 'the account is read again, and the held channel is the server\'s: no second group-add' );
    ok( !$o->{stale_after}, 'and it is no longer stale' );
    is_deeply( $o->{again_failed}{posts}, [ { action => 'users-page', user => 'bob' } ], 'a read that fails again: only that read is sent' );
    is( $o->{again_failed}{confirms}, 0, '... and nothing is asked' );
    like( $o->{again_failed}{toasts}[-1][0], qr/could not be read again, so nothing was done/, 'and the page says so' );
    is( $o->{again_failed}{toasts}[-1][1], 'error', 'as an error' );
    ok( $o->{again_failed}{stale}, 'and it is still stale' );
    is_deeply( $o->{removed}, [qw(users-page group-add users-page token)], 'a group the server no longer has is asked for, after the read' );
    is_deeply( $o->{fresh}, ['token'], 'with nothing stale, nothing is read first' );
    is_deeply( $o->{add_seq}, [qw(group-add users-page token)], 'the group-add is followed by the re-read every save ends in' );
};

subtest 'text typed into a field while its own save is out' => sub {
    my $o = scenario('typing');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    is( $o->{note_typed_during}, 'first and more', 'text typed during the save is kept, unsaved' );
    is( $o->{note_msg}, 'Saved.', 'and the line says what was saved' );
    is( $o->{note_trimmed}, 'padded', 'a saved value the server changed (a trimmed note) shows the server\'s value' );
    is( $o->{note_same_text}, 'again', 'text typed back to what was sent shows the server\'s value' );
    is( $o->{dn_typed_during}, 'Name Longer', 'the display name does the same' );
    is( $o->{phone_typed_during}, '+44 12', 'the phone does the same' );
    is( $o->{email_typed_during}, 'a@b.orgx', 'the email does the same' );
};

# ---- the list ----------------------------------------------------------------------------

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
  const env = { scrolls: [], posts: [], gets: [], starts: [], nav: [], replaced: [], toastErrors: 0, toasts: [], winConfirms: [], winConfirm: true, confirms: [], fail: opts.fail || {}, hold: false, holdSave: false, held: [], session: opts.session || {},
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
        // SM1656: the server answers a caller's own `move_under` with the account's read: the accounts
        // the caller may move it under (a delegate: itself and the accounts it manages, less the
        // account and its own sub-tree). The page is shown what the server answered; the server's
        // own working-out is tested through the manager door (t/unit/users/1656).
        // ONLY for the delegate, as the real server does (a confined caller; any other is unconfined
        // and gets no key, however the page decides "operator").
        const out = Object.assign(base, { users: [row(b.user)], sub_users: names.filter(n => store[n].managed_by === b.user) });
        if (env.caller === 'dele') out.move_under = ['dele', 'kid1', 'Mary.Smith@Example.org'];
        return out;
      }
      const find = b.find ? String(b.find).toLowerCase() : '';
      const list = find ? names.filter(n => n.toLowerCase().includes(find)) : names;
      const to = Math.min(list.length, b.limit || 50);
      const out = Object.assign(base, { users: list.slice(0, to).map(row), limit: b.limit, total: list.length });
      if (to < list.length) out.next_cursor = 'c' + to;
      return out;
    }
    if (b.action === 'list') return { ok: true, users: names.slice() };
    if (b.action === 'rename') {
      // cmd_rename keeps [a-zA-Z0-9_.-] of what was typed and answers the name the account now has
      const now = String(b.to).replace(/[^a-zA-Z0-9_.-]/g, '');
      if (!now) return { ok: false, error: 'Invalid new username' };
      return { ok: true, user: now, message: 'Account renamed' };
    }
    if (b.action === 'group-add' && store[b.username]) {
      // the channel the group provides is held from then on, as on the server
      const ch = { 'mcp-ai': 'mcp', 'agent-ai': 'api' }[b.group];
      if (ch) store[b.username][ch] = true;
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
      if ((env.hold && b.action === 'users-page') || (env.holdSave && b.action === 'settings-set')) return new Promise(resolve => env.held.push({ b, resolve: () => resolve(reply(serve(b))) }));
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
    localStorage: { getItem() { return null; }, setItem() {} },
    // sessionStorage: a plain stand-in, shared between pages through opts.session (one tab); or one that throws
    sessionStorage: opts.sessionThrows
      ? { getItem() { throw new Error('storage blocked'); }, setItem() { throw new Error('storage blocked'); }, removeItem() { throw new Error('storage blocked'); } }
      : { getItem(k) { return Object.prototype.hasOwnProperty.call(env.session, k) ? env.session[k] : null; }, setItem(k, v) { env.session[k] = String(v); }, removeItem(k) { delete env.session[k]; } }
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
    if (which === 'user') {
      // the shared principal picker as the layout has it (the text between its two markers)
      const lay = fs.readFileSync(assetDir + '/../layout.tt', 'utf8');
      const a = lay.indexOf('var USERS = [], GROUPS = [];'), b = lay.indexOf('/* SM678');
      if (a < 0 || b < a) throw new Error('the principal picker is not in the layout');
      ctx('(function(){' + lay.slice(a, b) + '})()');
      ['mgSetPrincipals', 'mgPrincipalOptions', 'mgPrincipalSelect'].forEach(k => { sandbox[k] = win[k]; });
    }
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
const handlers = html => { const s = {}; let m; const rx = /\bon(?:click|change|input|toggle|focus)="([A-Za-z0-9_]+)\(/g; while ((m = rx.exec(html))) s[m[1]] = 1; return Object.keys(s).sort(); };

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
    const renames = {}, rename_after = {}, stored = {};
    for (const to of ['Robert@Example.org', 'Jo Bloggs', 'a+b@x.org', 'robert', 'Mixed.Case_1-x', '  spaced  ']) {
      const f = await page(q('bob'));
      n = f.posts.length;
      f.set('rename-bob', to); await f.run("renameUser('bob')");
      renames[to] = f.nav.slice(); rename_after[to] = f.posts.slice(n); stored[to] = Object.assign({}, f.session);
    }
    // a rename that changes nothing on the server (what is left of the text is the present name)
    const same = await page(q('bob'));
    same.set('rename-bob', 'b@o b'); await same.run("renameUser('bob')");
    const nochange = { nav: same.nav.slice(), msg: same.el('renmsg-bob').textContent, cls: same.el('renmsg-bob').className, session: Object.assign({}, same.session), toasts: same.toasts.slice(), card: same.el('account-card').style.display };
    // storage that throws: the rename still goes, to the same address, with no message and no error
    const thr = await page(q('bob'), { sessionThrows: true });
    thr.set('rename-bob', 'Robert@Example.org'); await thr.run("renameUser('bob')");
    const thrown = { nav: thr.nav.slice(), msg: thr.el('renmsg-bob').textContent };
    // an answer without the new field (an older tool): the text typed is used
    const g = await page(q('bob'));
    g.fail = {};
    g.ctx("var __a = apiCall; apiCall = function(b) { return b.action === 'rename' ? Promise.resolve({ ok: true }) : __a(b); };");
    g.set('rename-bob', 'plain'); await g.run("renameUser('bob')");
    // nothing left of the text: the server refuses and the page stays
    const h = await page(q('bob'));
    h.set('rename-bob', '@@@'); await h.run("renameUser('bob')");
    return { delete_nav, delete_after, renames, rename_after, stored, nochange, thrown, key: h.ctx('RENAMED_KEY'), no_field_nav: g.nav.slice(), refused_nav: h.nav.slice(), refused_msg: h.el('renmsg-bob').textContent };
  },

  // the message after a rename comes from sessionStorage, once; nothing in the address says it
  async renamed_arrival() {
    store['RobertExample.org'] = { ui: true };
    store['abx.org'] = { ui: true };
    // the real way: rename on the page of bob, then arrive at the page of the answered name
    const from = await page(q('bob'));
    from.set('rename-bob', 'Robert@Example.org'); await from.run("renameUser('bob')");
    const session = from.session;
    const key = from.ctx('RENAMED_KEY');
    const first = await page(q('RobertExample.org'), { session });
    const left = Object.keys(session).length;
    const reload = await page(q('RobertExample.org'), { session });
    // a crafted address says nothing, whatever it carries
    const craft = await page('?name=bob&typed=admin');
    const craft2 = await page('?name=RobertExample.org&typed=Robert%40Example.org');
    // the stored text is for another name: nothing is said, and it is taken away
    const other = { [key]: JSON.stringify({ to: 'RobertExample.org', typed: 'Robert@Example.org' }) };
    const wrong = await page(q('bob'), { session: other });
    // the stored text is the name: nothing is said
    const eq = await page(q('bob'), { session: { [key]: JSON.stringify({ to: 'bob', typed: 'bob' }) } });
    // a malformed value: nothing is said, the page opens
    const bad = await page(q('bob'), { session: { [key]: '{not json' } });
    // a long text is cut in the message
    const longText = 'a+' + 'x'.repeat(200);
    const lg = await page(q('abx.org'), { session: { [key]: JSON.stringify({ to: 'abx.org', typed: longText }) } });
    // storage that throws on arrival: the page opens, no message
    const thr = await page(q('bob'), { sessionThrows: true });
    delete store['RobertExample.org']; delete store['abx.org'];
    return { stored_before: key, first_toasts: first.toasts, first_asked: (first.posts[0] || {}).user, first_posts: first.posts.length, left, reload_toasts: reload.toasts,
      craft_toasts: craft.toasts, craft_posts: craft.posts.length, craft2_toasts: craft2.toasts, wrong_toasts: wrong.toasts, wrong_left: Object.keys(other).length,
      eq_toasts: eq.toasts, bad_toasts: bad.toasts, bad_body: bad.el('account-body').innerHTML.length > 0, long_toasts: lg.toasts,
      thr_toasts: thr.toasts, thr_body: thr.el('account-body').innerHTML.length > 0 };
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
    // a 2FA reset does not touch the setup link
    await u.run("disable2fa('bob')");
    out.setup_after_reset = upanel('setup-bob');
    // nothing on this page fills the mfa- box, so it is not among what a redraw carries
    out.once_shown = u.ctx('ONCE_SHOWN.slice()');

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

  // an action that makes what a once-shown panel says untrue takes the panel away
  async onceshown() {
    const out = {};
    const st = env => id => { const p = env.el(id); return { text: p.innerHTML, shown: p.style.display, attached: env.el('account-body').contains(p) }; };
    // an AI account: a credential is shown, then a password is saved (a password account only: the
    // field is on a human account, so the credential panel is asked for through the same account)
    store.bob.ui = false;
    store.bob.mcp = true;
    const a = await page(q('bob'));
    await a.run("generateCredential('bob')");
    out.cred_made = st(a)('cred-bob');
    store.bob.ui = true;
    await a.run("reloadAccount()");
    out.cred_human = st(a)('cred-bob');
    a.set('pw-bob', 'a-new-password'); await a.run("savePassword('bob')");
    out.cred_after_password = st(a)('cred-bob');
    // a password refused leaves the credential
    await a.run("generateCredential('bob')");
    a.fail['passwd'] = 'Too short';
    a.set('pw-bob', 'x'); await a.run("savePassword('bob')");
    out.cred_after_refused_password = st(a)('cred-bob');
    delete a.fail['passwd'];
    // a reset link takes the credential away; a plain setup link leaves it
    await a.run("setupLink('bob', false)");
    out.cred_after_link = st(a)('cred-bob');
    out.setup_made = st(a)('setup-bob');
    await a.run("setupLink('bob', true)");
    out.cred_after_reset_link = st(a)('cred-bob');
    // the setup link, then cancelled
    await a.run("cancelSetupLink('bob')");
    out.setup_after_cancel = st(a)('setup-bob');
    // the cancel refused: the link stays
    await a.run("setupLink('bob', false)");
    a.fail['claim-cancel'] = 'Busy';
    await a.run("cancelSetupLink('bob')");
    out.setup_after_refused_cancel = st(a)('setup-bob');
    delete a.fail['claim-cancel'];
    // a credential and a setup link on show, then the account is disabled; then enabled
    await a.run("generateCredential('bob')");
    out.before_disable = { cred: st(a)('cred-bob'), setup: st(a)('setup-bob') };
    await a.run("toggleDisabled('bob', true)");
    out.cred_after_enable = st(a)('cred-bob');
    out.setup_after_enable = st(a)('setup-bob');
    await a.run("toggleDisabled('bob', false)");
    out.cred_after_disable = st(a)('cred-bob');
    out.setup_after_disable = st(a)('setup-bob');
    // the connect panel with a pairing code, then the account disabled
    store.bob.ui = false;
    const b = await page(q('bob'));
    b.el('onb-bob').style.display = 'block'; b.el('onb-bob').innerHTML = '<code id="cc-bob">PAIR-4321</code>';
    await b.run("generateCredential('bob')");
    await b.run("toggleDisabled('bob', true)");
    out.onb_after_enable = st(b)('onb-bob');
    await b.run("toggleDisabled('bob', false)");
    out.onb_after_disable = st(b)('onb-bob');
    out.cred_after_disable_ai = st(b)('cred-bob');
    store.bob.ui = true; delete store.bob.mcp;
    return out;
  },

  // a read that failed after a save leaves what is held stale; connectAs reads again first
  async stale() {
    store.bob.ui = false;
    const out = {};
    // 1. the group is held as absent, the server has it: no second group-add
    const e = await page(q('bob'));
    store.bob.mcp = true;                     // the server has the channel now, the page was not told
    e.fail['users-page'] = 'The accounts store is busy';
    e.set('note-bob', 'x'); await e.run("saveComment('bob')");
    out.stale_flag = e.ctx('accountStale');
    delete e.fail['users-page'];
    let n = e.posts.length;
    await e.run("connectAs('bob', 'desktop')");
    out.after = e.posts.slice(n);
    out.stale_after = e.ctx('accountStale');
    // 2. the read fails again: it says so and does nothing
    const f = await page(q('bob'));
    f.fail['users-page'] = 'The accounts store is busy';
    f.set('note-bob', 'y'); await f.run("saveComment('bob')");
    n = f.posts.length; const confirms = f.confirms.length;
    await f.run("connectAs('bob', 'desktop')");
    out.again_failed = { posts: f.posts.slice(n), confirms: f.confirms.length - confirms, toasts: f.toasts.slice(), stale: f.ctx('accountStale') };
    // 3. the group is held as present, the server no longer has it: it is asked for
    delete store.bob.mcp; delete e.fail['users-page'];
    store.bob.mcp = true;
    const g = await page(q('bob'));
    g.fail['users-page'] = 'busy';
    g.set('note-bob', 'z'); await g.run("saveComment('bob')");
    delete g.fail['users-page'];
    delete store.bob.mcp;
    n = g.posts.length;
    await g.run("connectAs('bob', 'desktop')");
    out.removed = g.posts.slice(n).map(p => p.action);
    // 4. not stale: nothing is read first
    store.bob.mcp = true;
    const h = await page(q('bob'));
    n = h.posts.length;
    await h.run("connectAs('bob', 'desktop')");
    out.fresh = h.posts.slice(n).map(p => p.action);
    delete store.bob.mcp;
    // 5. connectAs adds the group, then reads the account again, and the Groups tick shows
    const k = await page(q('bob'));
    n = k.posts.length;
    await k.run("connectAs('bob', 'desktop')");
    const seq = k.posts.slice(n).map(p => p.action);
    out.add_seq = seq;
    store.bob.ui = true;
    return out;
  },

  // text typed into a field while its own save is out
  async typing() {
    const out = {};
    const e = await page(q('bob'));
    e.holdSave = true;
    e.set('note-bob', 'first'); e.ctx("saveComment('bob')"); await e.settle();
    e.set('note-bob', 'first and more');
    e.holdSave = false;
    e.held.splice(0).forEach(h => h.resolve()); await e.settle();
    out.note_typed_during = e.el('note-bob').value;
    out.note_msg = e.el('notemsg-bob').textContent;
    // and without typing during the save: a trimmed note shows the server's value
    e.set('note-bob', '  padded  '); await e.run("saveComment('bob')");
    out.note_trimmed = e.el('note-bob').value;
    // typed during the save, but back to what was sent: the server's value
    e.holdSave = true;
    e.set('note-bob', '  again  '); e.ctx("saveComment('bob')"); await e.settle();
    e.set('note-bob', '  again  '); e.holdSave = false;
    e.held.splice(0).forEach(h => h.resolve()); await e.settle();
    out.note_same_text = e.el('note-bob').value;
    // another field saved while this one is typed in: the other field keeps what was typed
    e.holdSave = true;
    e.set('dn-bob', 'Name'); e.ctx("saveDisplayName('bob')"); await e.settle();
    e.set('dn-bob', 'Name Longer'); e.holdSave = false;
    e.held.splice(0).forEach(h => h.resolve()); await e.settle();
    out.dn_typed_during = e.el('dn-bob').value;
    // the phone, email and expiry fields do the same
    e.holdSave = true;
    e.set('phone-bob', '+44 1'); e.ctx("savePhone('bob')"); await e.settle();
    e.set('phone-bob', '+44 12'); e.holdSave = false;
    e.held.splice(0).forEach(h => h.resolve()); await e.settle();
    out.phone_typed_during = e.el('phone-bob').value;
    e.holdSave = true;
    e.set('email-bob', 'a@b.org'); e.ctx("saveEmail('bob')"); await e.settle();
    e.set('email-bob', 'a@b.orgx'); e.holdSave = false;
    e.held.splice(0).forEach(h => h.resolve()); await e.settle();
    out.email_typed_during = e.el('email-bob').value;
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

  async parent() {
    const out = {};
    const e = await page(q('bob'));
    out.open_actions = e.posts.map(p => p.action);
    out.body = e.el('account-body').innerHTML;
    out.select_html = (/<select[^>]*id="reassign-bob"[^>]*>/.exec(e.ctx("accountSettingsHtml(account)")) || [''])[0];
    const optsOf = () => e.el('reassign-bob').children.filter(c => c.tag === 'option');
    out.options_before = optsOf().length;
    // the names come: Loading... until they do
    e.ctx("var __r; var __a = apiCall; apiCall = function(b) { return b.action === 'list' ? new Promise(function(r) { __r = r; }) : __a(b); };");
    e.ctx("loadParents('bob')"); await e.settle();
    out.loading = optsOf().map(c => c.children.map(t => t.text).join(''))[0];
    e.ctx("__r({ ok: true, users: " + JSON.stringify(names) + " })"); await e.settle();
    e.ctx("apiCall = __a");
    let n = e.posts.length;
    e.ctx("loadParents('bob')"); await e.settle();
    out.opened_twice = 1 + e.posts.slice(n).filter(p => p.action === 'list').length;
    const texts = optsOf().map(c => c.children.map(t => t.text).join(''));
    out.option_count = texts.length - 1;
    out.has_self = texts.indexOf('bob') >= 0;
    out.has_group = texts.some(x => x.charAt(0) === '@');
    out.first_option = texts[0];
    // the list asked once (the stand-in of apiCall above did not post): ask again for the request
    const f = await page(q('bob'));
    await f.run("loadParents('bob')");
    out.list_asks = f.posts.filter(p => p.action === 'list');
    // choose, move
    f.set('reassign-bob', 'acct003');
    await f.run("reassignUser('bob')");
    out.move = f.posts.filter(p => p.action === 'account-reassign');
    // the choice stays after a save of another field, with no second ask
    f.set('reassign-bob', 'acct004');
    f.set('note-bob', 'n'); await f.run("saveComment('bob')");
    out.kept_pick = f.el('reassign-bob').value;
    out.kept_lists = f.posts.filter(p => p.action === 'list').length;
    // nothing chosen
    f.set('reassign-bob', '');
    n = f.posts.length; const t0 = f.toasts.length;
    await f.run("reassignUser('bob')");
    out.empty_requests = f.posts.slice(n).length;
    out.empty_toast = (f.toasts[t0] || [''])[0];
    // the server's refusals, in its words
    out.refusals = [];
    for (const w of ['Cannot reassign an account to itself', "New parent 'ghost' not found", 'Cannot reassign: cycle']) {
      f.fail['account-reassign'] = w; f.set('reassign-bob', 'acct003');
      const k = f.toasts.length;
      await f.run("reassignUser('bob')");
      out.refusals.push(f.toasts[k]);
    }
    // a list that fails, then works
    const g = await page(q('bob'));
    g.fail['list'] = 'The accounts store is busy';
    await g.run("loadParents('bob')");
    const gopts = () => g.el('reassign-bob').children.filter(c => c.tag === 'option');
    const txt = c => c.children.map(t => t.text).join('');
    out.failed = { restored: gopts().map(txt)[0], toast: g.toasts[g.toasts.length - 1][0] };
    delete g.fail['list'];
    await g.run("loadParents('bob')");
    out.failed.again = g.posts.filter(p => p.action === 'list').length;
    out.failed.options = gopts().length - 1;
    // a list that never answers
    const h = await page(q('bob'));
    h.ctx("var __b = apiCall; apiCall = function(b) { return b.action === 'list' ? Promise.reject(new Error('network down')) : __b(b); };");
    await h.run("loadParents('bob')");
    out.thrown = { toast: h.toasts[h.toasts.length - 1][0] };
    return out;
  },

  // The select's onfocus attribute, taken from the markup the page generates, un-escaped as a
  // browser does, and evaluated in the page's scope: for a plain name and for one carrying a
  // quote, markup and an ampersand. loadParents is replaced by a recorder, so what the attribute
  // calls it WITH is what is read.
  async parent_attr() {
    const unesc = s => s.replace(/&quot;/g, '"').replace(/&#39;/g, "'").replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&amp;/g, '&');
    const e = await page(q('bob'));
    e.ctx("var __got = []; loadParents = function(u) { __got.push(u); };");
    const out = {};
    for (const [k, nm] of [['plain', 'bob'], ['odd', 'a"b<i>&\'c']]) {
      const html = e.ctx("parentSelectHtml(" + JSON.stringify(nm) + ")");
      const m = /onfocus="([^"]*)"/.exec(html);
      const o = out[k] = { name: nm, raw: m ? m[1] : null, unescaped_markup: /<i>/.test(html), threw: null, got: null };
      if (m) {
        try { e.ctx(unesc(m[1])); } catch (err) { o.threw = String(err); }
        const all = JSON.parse(e.ctx("JSON.stringify(__got)"));
        o.got = all[all.length - 1];
      }
    }
    return out;
  },

  // A second focus while the names are still being asked for asks nothing more.
  async parent_pending() {
    const e = await page(q('bob'));
    e.ctx("var __n = 0; var __a = apiCall; apiCall = function(b) { if (b.action === 'list') { __n++; return new Promise(function() {}); } return __a(b); };");
    e.ctx("loadParents('bob')");
    e.ctx("loadParents('bob')");
    await e.settle();
    return { asks: e.ctx("__n") };
  },

  // SM1656: what "Move under" offers a delegate, a manage_users holder and the operator.
  async parent_callers() {
    const out = {};
    // 'flag' is in no group that grants manage_users (amOperator false) and the server answers it no
    // move_under: an operator by the manager flag, or local, whom the server does not confine.
    for (const who of ['boss', 'op', 'flag', 'dele']) {
      const e = await page(q('bob'), { caller: who });
      const texts = () => e.el('reassign-bob').children.filter(c => c.tag === 'option').map(c => c.children.map(t => t.text).join(''));
      const before = texts();
      const n = e.posts.length;
      await e.run("loadParents('bob')");
      const after = texts();
      out[who] = { before: before.length - 1, after: after.slice(1), after_count: after.length - 1, lists: e.posts.slice(n).filter(p => p.action === 'list').length };
    }
    return out;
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
