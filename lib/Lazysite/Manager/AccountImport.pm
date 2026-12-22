package Lazysite::Manager::AccountImport;

# SM1053 (inbox 2026-10-12, P-5), ruled 2026-10-12, "Operator-run import".
#
# A partner migrating a site had about 700 members to give accounts, and account
# creation is the operator's, by design (SM268: cookie-only). The ruling keeps it
# so and splits the work: the PARTNER PREPARES, THE OPERATOR APPROVES.
#
#   stage   (accounts-import-stage, any manage_users holder, either door): a list
#           of accounts - username, email, groups, and NO password - is written
#           to the staging area, lazysite/auth/import/, as one file.
#   plan    (accounts-import-plan, the operator, cookie only): the dry run - for
#           each row, what applying would do: create; update (n572: the account
#           exists, and its address or groups differ - each change listed);
#           skip; or refuse (the row is invalid); and which named groups
#           exist and will be joined, and which do not and will be left out.
#   apply   (accounts-import-apply, the operator, cookie only, confirmed by the
#           staged file's id): each new account is created with no password, its
#           email recorded, placed in the named groups that exist, and given a
#           claim link (/claim: the person sets their own password). The links are
#           returned to the operator, and mailed to each person only when the
#           operator asks at this apply (`mail`, off by default; n570). The
#           address is recorded, so /forgot also sends a person their own
#           link. Audited: one row per account, written as the account is made (SM1615), and one for the apply, written by the dispatcher. A large apply runs in batches the page drives (SM1615).
#   list    (accounts-import-list, the operator): what is staged, and by whom.
#
# The store is written through the users tool (account-approve), its owner, as
# a registration approval writes it (Extensions::action_form_submission_approve):
# the operator approves, and the operator is not bounded by the delegation
# ceiling - no actor is passed, as no actor is passed for an approval.

use strict;
use warnings;
use Exporter 'import';
use JSON::PP                  ();
use File::Path                qw(make_path);
use POSIX                     qw(strftime);
use Fcntl                     qw(:flock);
use Lazysite::Util            qw(log_event write_private_atomic const_eq);
use Lazysite::Auth::Acl       ();
use Lazysite::Auth::Settings  ();
use Lazysite::Auth::Session   ();  # SM1390: the preview marker no account may be named by
use Lazysite::Manager::Common ();

our @EXPORT_OK = qw(stage plan apply list_staged remove);

our $MAX_ROWS = 5000;

# SM1615: one request applies at most this many rows, or runs this many seconds, and
# a started import with no progress for STALE_SECONDS reads as stopped.
our $BATCH_ROWS    = 25;
our $BATCH_SECONDS = 10;
our $STALE_SECONDS = 600;

# Why _lock failed when it was not because another request holds the lock (empty then).
our $LOCK_ERR = '';
my $USER_RE  = qr/\A[A-Za-z0-9_.-]{1,64}\z/;
my $EMAIL_RE = qr/\A[^@\s]+\@[^@\s]+\.[^@\s]+\z/;
my $ID_RE    = qr/\A[0-9]{8}-[0-9]{6}-[0-9a-f]{8}\z/;

sub _dir { return Lazysite::Auth::Acl::settings_dir() . '/import' }

sub _read_json {
    my ($f) = @_;
    open my $fh, '<:raw', $f or return undef;
    my $raw = do { local $/; <$fh> };
    close $fh;
    my $d = eval { JSON::PP::decode_json($raw) };
    return ref $d eq 'HASH' ? $d : undef;
}

# The rows, from a list of objects or from CSV text (username,email,groups with
# groups separated by ';'). ( \@rows, undef ) or ( undef, why ).
sub _rows_from {
    my ($in) = @_;
    my @rows;
    if ( ref $in->{accounts} eq 'ARRAY' ) {
        @rows = @{ $in->{accounts} };
    }
    elsif ( defined $in->{csv} && !ref $in->{csv} ) {
        my @lines = grep { /\S/ } split /\r?\n/, $in->{csv};
        my $head  = lc( shift(@lines) // '' );
        my @cols  = map { s/^\s+|\s+$//gr } split /,/, $head;
        return ( undef, 'the CSV has no username column' ) unless grep { $_ eq 'username' } @cols;
        for my $l (@lines) {
            my @v = map { s/^\s+|\s+$//gr } split /,/, $l, -1;
            my %r;
            @r{@cols} = @v;
            $r{groups} = [ grep { length } split /\s*;\s*/, ( $r{groups} // '' ) ] if exists $r{groups};
            push @rows, \%r;
        }
    }
    else {
        return ( undef, 'send "accounts": [ {username, email, groups}, ... ] or "csv": the text '
                . '(username,email,groups - groups separated by ;)' );
    }
    return ( undef, 'no accounts were given' ) unless @rows;
    return ( undef, "at most $MAX_ROWS accounts may be staged at once" ) if @rows > $MAX_ROWS;
    return ( \@rows, undef );
}

# accounts-import-stage. NO PASSWORDS: a row carrying any key that looks like
# a credential refuses the whole file, because a password a partner chose for a
# person is the thing SM268 keeps out of a partner's hands.
sub stage {
    my ( $in, %who ) = @_;
    return { ok => 0, kind => 'forbidden',
        error => 'An import is staged by a signed-in account, and no account is asking.' }
        unless length( $who{actor} // '' );
    $in = {} unless ref $in eq 'HASH';
    my ( $rows, $why ) = _rows_from($in);
    return { ok => 0, kind => 'invalid', error => "$why. Nothing was staged." } unless $rows;

    my ( @clean, @bad, %seen );
    my $n = 0;
    for my $r (@$rows) {
        $n++;
        unless ( ref $r eq 'HASH' ) { push @bad, { row => $n, error => 'not an object' }; next }
        if ( my ($k) = grep { /pass|secret|hash|credential|token/i } sort keys %$r ) {
            return { ok => 0, kind => 'invalid', row => $n,
                error => "row $n carries '$k'. An import carries no password: each person sets "
                    . 'their own through a claim link. Nothing was staged.' };
        }
        my $u = $r->{username};
        my $e = $r->{email}  // '';
        my $g = $r->{groups} // [];
        $g = [ grep { length } split /\s*[;,]\s*/, $g ] if !ref $g;
        my @err;
        push @err, 'username must be letters, digits, ., _ or - (64 at most)'
            unless defined $u && !ref $u && $u =~ $USER_RE && lc $u ne 'local';
        # SM1390 (ruling 147): the same refusal the users tool's add gives, so a
        # staged row is not approved into a name that can never hold a session.
        push @err, "'$u' is reserved - it is the preview cookie's marker, and a session for an "
            . 'account so named would be refused as a preview'
            if defined $u && !ref $u && $u eq Lazysite::Auth::Session::PREVIEW_MARKER();
        push @err, 'email is not an address' if ref $e || ( length $e && $e !~ $EMAIL_RE );
        push @err, 'groups is a list of group names'
            if ref $g ne 'ARRAY' || grep { ref $_ || !defined $_ || $_ !~ /\A[A-Za-z0-9_-]{1,64}\z/ } @$g;
        push @err, 'the username appears twice' if defined $u && !ref $u && $seen{$u}++;
        if (@err) { push @bad, { row => $n, ( defined $u && !ref $u ? ( username => $u ) : () ), error => join( '; ', @err ) }; next }
        # n572: a row that names no groups is kept so, and changes no existing
        # account's groups; a row that names them (even none) sets them.
        push @clean, { username => $u, ( length $e ? ( email => $e ) : () ),
            ( exists $r->{groups} ? ( groups => [@$g] ) : () ) };
    }

    # SM1410: a run that stages no account is not written. It was, as a record
    # with `staged: 0` and every row under `invalid`, which the operator's list
    # then showed as an import to review and nobody had asked to keep. The
    # answer still lists each invalid row, and says nothing was staged.
    return { ok => 0, kind => 'invalid', staged => 0, invalid => \@bad,
        error => 'No row could be staged: every row is invalid (each is listed under invalid, '
            . 'with its reason). Nothing was staged and nothing was written; correct the rows '
            . 'and stage them again.' }
        unless @clean;

    my $id = strftime( '%Y%m%d-%H%M%S', gmtime ) . '-' . sprintf( '%08x', int( rand(0xffffffff) ) );
    my $dir = _dir();
    make_path($dir) unless -d $dir;
    my $file = "$dir/$id.json";
    # SM1183: created 0660 (staged accounts), not made under the umask and chmod'ed.
    my ($staged) = write_private_atomic( $file, JSON::PP->new->canonical->pretty->encode( {
                id       => $id,     staged_by => $who{actor}, staged_at => time,
                accounts => \@clean, invalid   => \@bad } ), 0660 );
    return { ok => 0, error => 'the staging area cannot be written; nothing was staged' }
        unless $staged;
    log_event( 'INFO', 'accounts-import', 'accounts staged', id => $id, user => $who{actor},
        accounts => scalar @clean, invalid => scalar @bad );
    return { ok => 1, id => $id, staged => scalar @clean, invalid => \@bad,
        note => 'Staged for the operator, who reviews a dry run in the manager (Users > Account '
            . 'import) and applies it. No account exists until then. To discard this run, send '
            . "accounts-import-remove with id $id (the control API, as the account that staged "
            . 'it), or the operator removes it on that page.' };
}

sub _load {
    my ($id) = @_;
    return ( undef, { ok => 0, kind => 'invalid', field => 'id', error => 'id is a staged import\'s id, as accounts-import-list gives it' } )
        unless defined $id && !ref $id && $id =~ $ID_RE;
    my $d = _read_json( _dir() . "/$id.json" );
    return ( undef, { ok => 0, kind => 'not-found', error => "no staged import '$id'" } ) unless $d;
    return ( $d, undef );
}

# accounts-import-remove (n571): a staged import is removed by the account that
# staged it, or by the operator - nobody else, whatever they hold. The file is
# the import; an applied one is its record of having run, and the trail keeps
# what it did, so removing it after the apply loses nothing the audit holds.
sub remove {
    my ( $id, %who ) = @_;
    return { ok => 0, kind => 'forbidden',
        error => 'An import is removed by a signed-in account, and no account is asking.' }
        unless length( $who{actor} // '' );
    my ( $d, $no ) = _load($id);
    return $no unless $d;
    my $by = $d->{staged_by} // '';
    return { ok => 0, kind => 'forbidden',
        error => "import $d->{id} was staged by $by: it is removed by that account or the operator" }
        unless $who{operator} || ( length $by && $by eq $who{actor} );
    # SM1615: under the import's lock, so a request that is applying it is not
    # pulled from under; a run that is going is not removed, a stopped one is.
    my $lock = _lock( $d->{id} )
        or return { ok => 0, kind => 'conflict',
        error => length $LOCK_ERR
        ? "import $d->{id}: the lock file could not be opened ($LOCK_ERR); nothing was removed"
        : "import $d->{id} is being applied by another request now; nothing was removed" };
    ( $d, $no ) = _load($id);
    return $no unless $d;
    return _refusal( $d, scalar @{ $d->{accounts} || [] }, 'nothing was removed' )
        if $d->{started_at} && !$d->{applied_at} && !_stopped($d);
    # The import file first, then the lock file, then the lock is let go.
    unlink( _dir() . "/$d->{id}.json" )
        or return { ok => 0, error => "import $d->{id} could not be removed" };
    unlink _dir() . "/$d->{id}.lock";
    my $n = scalar @{ $d->{accounts} || [] };
    log_event( 'INFO', 'accounts-import', 'accounts import removed', id => $d->{id},
        user => $who{actor}, staged_by => $by );
    return { ok => 1, id => $d->{id}, removed => 1,
        change => "removed; staged by $by, $n account(s), "
            . ( $d->{applied_at} ? "applied by $d->{applied_by}" : 'not applied' ) };
}

# accounts-import-list.
sub list_staged {
    my $dir = _dir();
    my @out;
    if ( opendir my $dh, $dir ) {
        for my $f ( sort grep { /\A[0-9]{8}-[0-9]{6}-[0-9a-f]{8}\.json\z/ } readdir $dh ) {
            my $d = _read_json("$dir/$f") or next;
            push @out, { id => $d->{id}, staged_by => $d->{staged_by}, staged_at => $d->{staged_at},
                accounts => scalar @{ $d->{accounts} || [] }, invalid => scalar @{ $d->{invalid} || [] },
                ( $d->{applied_at} ? ( applied_at => $d->{applied_at}, applied_by => $d->{applied_by} ) : () ),
# SM1615: a started import says who started it, how far it got, and whether it has stopped.
                _started_facts( $d, scalar @{ $d->{accounts} || [] } ) };
        }
        closedir $dh;
    }
    return { ok => 1, imports => [ reverse @out ] };
}

# The dry run's facts: which accounts and groups exist now, and (n572) what an
# existing account has - its address, its own groups - and which groups an
# import may change: those that exist, and never an operator group (the
# `manager` flag, nesting included: SM991) or a registration group. Group
# settings that cannot be read leave no group an import may change.
sub _now {
    local $Lazysite::Auth::Settings::AUTH_DIR = Lazysite::Auth::Acl::settings_dir();
    my $acc = Lazysite::Auth::Settings::account_names();
    my $grp = Lazysite::Auth::Settings::group_names();
    $acc = {} unless ref $acc eq 'HASH';
    $grp = {} unless ref $grp eq 'HASH';
    my $set    = Lazysite::Auth::Settings::read_settings();
    my $gs     = Lazysite::Auth::Settings::read_group_settings();
    my $gs_bad = Lazysite::Auth::Settings::group_settings_unreadable() ? 1 : 0;
    my %no_change;    # group => why an import never changes it
    for my $g ( keys %$grp ) {
        if ($gs_bad) { $no_change{$g} = 'the group settings cannot be read'; next }
        if ( Lazysite::Auth::Settings::groups_are_operator($g) ) {
            $no_change{$g} = 'an operator group is never changed by an import';
            next;
        }
        $no_change{$g} = 'a registration group is never changed by an import'
            if ref $gs->{$g} eq 'HASH' && $gs->{$g}{registration};
    }
    my %have;
    for my $u ( keys %$acc ) {
        $have{$u} = {
            email    => ( ref $set->{$u} eq 'HASH' ? $set->{$u}{email} // '' : '' ),
            groups   => [ Lazysite::Auth::Settings::direct_groups($u) ],
            operator => Lazysite::Auth::Settings::account_is_operator($u),
        };
    }
    return ( $acc, $grp, \%no_change, \%have );
}

# n572: what applying would change on an existing account - [ changes ],
# [ groups refused ] - each change with the id the operator ticks
# (USER:email, USER:+GROUP, USER:-GROUP). Never a password.
sub _changes {
    my ( $r, $have, $grp, $no_change ) = @_;
    my $u = $r->{username};
    my ( @ch, @refused );
    if ( length( $r->{email} // '' ) && lc $r->{email} ne lc( $have->{email} // '' ) ) {
        push @ch, { id => "$u:email", field => 'email', from => $have->{email} // '', to => $r->{email} };
    }
    return ( \@ch, \@refused ) unless ref $r->{groups} eq 'ARRAY';
    my %want = map { $_ => 1 } @{ $r->{groups} };
    my %own  = map { $_ => 1 } @{ $have->{groups} || [] };
    for my $g ( sort keys %want ) {
        if ( !$grp->{$g} ) { push @refused, { group => $g, why => 'the group does not exist' } }
        elsif ( $no_change->{$g} ) { push @refused, { group => $g, why => $no_change->{$g} } }
        elsif ( !$own{$g} ) { push @ch, { id => "$u:+$g", field => 'group-add', group => $g } }
    }
    for my $g ( sort keys %own ) {
        next if $want{$g} || $no_change->{$g} || !$grp->{$g};
        push @ch, { id => "$u:-$g", field => 'group-remove', group => $g };
    }
    return ( \@ch, \@refused );
}

# accounts-import-plan: what applying would do, row by row. Nothing is written.
sub plan {
    my ($id) = @_;
    my ( $d, $no ) = _load($id);
    return $no unless $d;
    my ( $acc, $grp, $no_change, $have ) = _now();
    my ( @rows, %count, %unknown );
    for my $r ( @{ $d->{accounts} || [] } ) {
        my $u   = $r->{username};
        my %row = ( username => $u, ( $r->{email} ? ( email => $r->{email} ) : () ) );
        if ( !$acc->{$u} ) {
            # n580: a new account never joins an operator or a registration
            # group either (the rule an update has had since n572); a row naming
            # only such groups still creates the account, in none.
            my @join = grep   { $grp->{$_} && !$no_change->{$_} } @{ $r->{groups} || [] };
            my @miss = grep   { !$grp->{$_} } @{ $r->{groups}                     || [] };
            my @refused = map { { group => $_, why => $no_change->{$_} } }
                grep { $grp->{$_} && $no_change->{$_} } @{ $r->{groups} || [] };
            $unknown{$_}++ for @miss;
            $count{create}++;
            push @rows, { %row, action => 'create', groups => \@join,
                ( @miss    ? ( groups_missing => \@miss )    : () ),
                ( @refused ? ( groups_refused => \@refused ) : () ) };
            next;
        }
        # n572: an operator's own account is changed on the Users page, never by
        # a file a partner prepared - its address is where its reset link goes.
        if ( $have->{$u}{operator} ) {
            $count{skip}++;
            push @rows, { %row, action => 'skip', why => 'an operator account is not changed by an import' };
            next;
        }
        my ( $ch, $refused ) = _changes( $r, $have->{$u}, $grp, $no_change );
        $unknown{ $_->{group} }++ for grep { $_->{why} =~ /does not exist/ } @$refused;
        my $do = @$ch ? 'update' : 'skip';
        $count{$do}++;
        push @rows, { %row, action => $do,
            ( @$ch ? ( changes => $ch ) : ( why => 'the account exists and nothing differs' ) ),
            ( @$refused ? ( groups_refused => $refused ) : () ) };
    }
    return { ok => 1, id => $d->{id}, staged_by => $d->{staged_by}, staged_at => $d->{staged_at},
        ( $d->{applied_at} ? ( applied_at => $d->{applied_at} ) : () ),
        _started_facts( $d, scalar @{ $d->{accounts} || [] } ),
        create => $count{create} // 0, update => $count{update} // 0, skip => $count{skip} // 0,
        invalid => $d->{invalid} || [], groups_missing => [ sort keys %unknown ], rows => \@rows };
}

# n570 (SM1053, "mailed only if the operator chooses"): mail one new account its
# claim link, at the address its row carried and the account now records. The
# site's one mail path (Notify::send_mail: the Form SMTP extension and the
# per-hour bound, mail.per_hour), so an import is held to the same bound as
# every other mail the site sends to an account. Returns '' when it was sent, or
# why not - which the caller puts on the row; it never stops the apply.
sub _mail_claim {
    my ( $user, $email, $res ) = @_;
    return 'the row carries no address' unless length( $email // '' );
    require Lazysite::Mail;
    my ( $to, $bad ) = Lazysite::Mail::one_address($email);
    return "the address is refused - $bad" unless defined $to;
    require Lazysite::Notify;
    my $docroot = $Lazysite::Manager::Common::DOCROOT;
    # The link is absolute or it is not sent: a bare path in a mail is not a
    # link, and guessing a host for a credential-bearing URL could send the
    # person to the wrong one (SM863).
    my $link = $res->{url} // '';
    if ( $link !~ m{\A\w+://} ) {
        my $base = Lazysite::Notify::site_base($docroot);
        $link = ( $base =~ m{\A\w+://[^/\s]+} && length( $res->{path} // '' ) ) ? $base . $res->{path} : '';
    }
    return 'the site has no absolute address for the link (set site_url), so it was not mailed'
        unless length $link;
    return Lazysite::Notify::send_mail(
        $docroot,
        to      => $to,
        subject => 'Set your password',
        what    => 'claim link',
        text    => "An account '$user' has been made for you.\n\n"
            . "Open this one-time link (it expires in 24 hours) to set your password:\n\n"
            . "$link\n\n"
            . "If it has expired, use \"forgot password\" with this address to get a new one." );
}

# n572: how a change reads in the trail and on the page - never the address.
sub _said {
    my ($c) = @_;
    return 'address changed'    if $c->{field} eq 'email';
    return "joined $c->{group}" if $c->{field} eq 'group-add';
    return "left $c->{group}"   if $c->{field} eq 'group-remove';
    return 'changed';
}

# n572: make the ticked changes of one planned update, through the users tool -
# the address with settings-set (the one writer of it), a group with group-add
# or group-remove. Never a password. Leaving a group ends no session: groups are
# read fresh on every request (SEC-2026-07 M5), so the account loses the
# group's doors on its next request and keeps its own (SM1070's probe,
# t/integration/243); SM1040 signs sessions out on a changed CREDENTIAL, and an
# import changes none.
sub _update {
    my ( $r, $tick ) = @_;
    my ( @applied, @done, @failed );
    for my $c ( grep { $tick->{ $_->{id} } } @{ $r->{changes} || [] } ) {
        my %req
            = $c->{field} eq 'email'
            ? ( action => 'settings-set', key => 'email', value => $c->{to} )
            : ( action => $c->{field}, group => $c->{group} );
        my $res = Lazysite::Manager::Common::users_api( { %req, username => $r->{username} } ) || {};
        if ( $res->{ok} ) { push @applied, $c->{id}; push @done, $c; next }
        push @failed, { %$c, username => $r->{username}, error => $res->{error} // 'not made' };
    }
    return { username => $r->{username}, applied => \@applied, failed => \@failed, applied_changes => \@done };
}

# SM1615: A LARGE APPLY IS DONE IN BATCHES, AND MARKED AS IT STARTS.
#
# One request used to create every account, mark the import applied after the
# last, and return the audit rows for the dispatcher to write after the reply:
# a request cut off (the front end answers 504 after about 30 s) left accounts
# with no audit row, an import that read as not applied, and a second Apply free
# to start beside the first. Now:
#
#   - a request makes at most $BATCH_ROWS accounts (or changes) or runs for
#     $BATCH_SECONDS, whichever comes first, and answers `partial: 1` with
#     done / total / run while rows remain; the page asks again with the run id;
#   - the FIRST request writes the started mark into the import's own file
#     (started_at, started_by, run, the index of the next row) before any
#     account is made, and each row finished advances the index, so a request
#     cut off resumes at the row after the last one finished;
#   - an apply without the current run id is refused while the import is
#     started and not applied, naming who started it and when; a mark whose
#     last progress is older than $STALE_SECONDS reads as stopped, and the page
#     offers Continue (the plan then carries the run id) - no other way round;
#   - each account's audit row is written as the account is made, through the
#     `audit` writer the dispatcher hands in; without one the rows come back in
#     `_audit_rows`, as before;
#   - one request at a time works on an import (a lock beside the file).
sub _lock {
    my ($id) = @_;
    my $f = _dir() . "/$id.lock";
    $LOCK_ERR = '';
    open my $fh, '>>', $f or do { $LOCK_ERR = "$!"; return undef };
    flock( $fh, LOCK_EX | LOCK_NB ) or return undef;
    return $fh;
}

sub _save {
    my ($d) = @_;
    my ($ok) = write_private_atomic( _dir() . "/$d->{id}.json", JSON::PP->new->canonical->pretty->encode($d), 0660 );
    return $ok;
}

sub _new_run {
    my $raw = '';
    if ( open my $u, '<:raw', '/dev/urandom' ) { read $u, $raw, 12; close $u }
    return unpack( 'H*', $raw ) if length $raw == 12;
    return sprintf( '%08x%08x%08x', time, $$, int rand 0xffffffff );
}

# The progress record, every key present (a file from before a key was added may lack it).
sub _progress {
    my ($d) = @_;
    my $p   = $d->{progress} ||= {};
    $p->{$_} = [] for grep { ref $p->{$_} ne 'ARRAY' } qw(created failed updated change_failed skipped needs_link resumed claimed_since exists_after_cut);
    $p->{mail}       ||= {};
    $p->{mailed}     ||= 0;
    $p->{not_mailed} ||= 0;
    return $p;
}

# Does the account hold a password or any other credential? The users store keeps
# '' for an account nobody has claimed; a redeemed claim sets a password hash, a
# token hash or the passkey marker.
sub _has_credential {
    my ($u) = @_;
    require Lazysite::Auth::Verify;
    local $Lazysite::Auth::Settings::AUTH_DIR = Lazysite::Auth::Acl::settings_dir();
    my %users = Lazysite::Auth::Verify::read_users();
    return length( $users{$u} // '' ) ? 1 : 0;
}

sub _when {

    return strftime( '%Y-%m-%d %H:%M', gmtime $_[0] ) }

# Started, not applied, and no progress for $STALE_SECONDS.
sub _stopped {
    my ($d) = @_;
    return 0 unless $d->{started_at} && !$d->{applied_at};
    return ( time - ( $d->{progress_at} || $d->{started_at} ) > $STALE_SECONDS ) ? 1 : 0;
}

# What the list and the plan say of a started import. The run id is shown only
# when the run has stopped: it is what Continue sends.
sub _started_facts {
    my ( $d, $total ) = @_;
    return () unless $d->{started_at} && !$d->{applied_at};
    my $stopped = _stopped($d);
    return ( started_at => $d->{started_at}, started_by => $d->{started_by}, done => $d->{next} // 0,
        total => $total, stopped => $stopped, ( $stopped ? ( run => $d->{run} ) : () ) );
}

sub _refusal {
    my ( $d, $total, $done ) = @_;
    $done //= 'nothing was created by this request';
    my $stopped = _stopped($d);
    my $what = "this import was started by $d->{started_by} on " . _when( $d->{started_at} )
        . ( $stopped
        ? ' and has stopped with ' . ( $d->{next} // 0 ) . " of $total accounts done. Press Continue on the Account import page to carry it on"
        : ' and is still being applied (' . ( $d->{next} // 0 ) . " of $total accounts done)" );
    return { ok => 0, kind => 'conflict', error => "$what; $done",
        started_by => $d->{started_by}, started_at => $d->{started_at}, stopped => $stopped };
}

# accounts-import-apply: the plan, carried out. confirm must repeat the id.
sub apply {
    my ( $id, $confirm, %who ) = @_;
    return { ok => 0, kind => 'forbidden', error => 'An import is applied by the operator.' }
        unless $who{operator} && length( $who{actor} // '' );
    my ( $d, $no ) = _load($id);
    return $no unless $d;
    return { ok => 0, kind => 'invalid', field => 'confirm',
        error => "confirm must repeat the import's id ($d->{id}); nothing was created" }
        unless defined $confirm && !ref $confirm && $confirm eq $d->{id};
    my $applied = sub {
        return { ok => 0, kind => 'conflict', error => "this import was applied on "
                . _when( $_[0]{applied_at} ) . " by $_[0]{applied_by}" };
    };
    return $applied->($d) if $d->{applied_at};

    my $lock = _lock( $d->{id} )
        or return { ok => 0, kind => 'conflict',
        error => 'another request is applying this import now; nothing was created by this request' };
    ( $d, $no ) = _load($id);
    return $no unless $d;
    return $applied->($d) if $d->{applied_at};

    my $total = scalar @{ $d->{accounts} || [] };

    if ( $d->{started_at} ) {
        my $run = $who{run};
        return _refusal( $d, $total )
            unless defined $run && !ref $run && length $run && const_eq( $run, $d->{run} // '' );
    }
    else {
        # n572: the changes to existing accounts the operator ticked, by the ids the
        # plan shows. None ticked, none made.
        my $ticks = $who{updates} // [];
        return { ok => 0, kind => 'invalid', field => 'updates',
            error => 'updates is a list of the change ids the plan shows (USER:email, USER:+GROUP, '
                . 'USER:-GROUP); nothing was created' }
            if ref $ticks ne 'ARRAY' || grep { !defined $_ || ref $_ } @$ticks;
        my %offered;
        for my $r ( @{ plan($id)->{rows} || [] } ) { $offered{ $_->{id} } = 1 for @{ $r->{changes} || [] } }
        my %seen_tick;
        my @unmatched = sort grep { !$offered{$_} && !$seen_tick{$_}++ } @$ticks;

        # THE STARTED MARK, before any account is made.
        $d->{started_at}  = time;
        $d->{started_by}  = $who{actor};
        $d->{run}         = _new_run();
        $d->{next}        = 0;
        $d->{progress_at} = $d->{started_at};
        $d->{opts}        = { mail => ( $who{mail} ? 1 : 0 ), updates => [@$ticks] };
        $d->{unmatched}   = \@unmatched if @unmatched;
        $d->{progress}    = {};
        return { ok => 0, error => 'the import could not be marked as started; nothing was created' }
            unless _save($d);
    }

    my $mail = $d->{opts}{mail} ? 1 : 0;
    my %tick = map { $_ => 1 } @{ $d->{opts}{updates} || [] };
    my $prog = _progress($d);

    my @fallback;
    my $audit = sub {
        return $who{audit}->(@_) if ref $who{audit} eq 'CODE';
        push @fallback, [@_];
    };

    my ( @created, @skipped, @failed, @updated );

    # An account made just before a cut: the file names the row and the account
    # (inflight) from before account-approve. If the account is there, this run
    # made it, whatever the plan now says: its audit row is written if it was not,
    # and a fresh claim link is issued through the users tool's claim-create (it
    # never touches a credential) and mailed or shown as the run's choice says.
    if ( my $in = $d->{inflight} ) {
        my ($acc) = _now();
        my $u = $in->{username};
        if ( $acc->{$u} && !$in->{made} ) {
          # The run cannot tell whether it made this account (the cut may have come before
          # account-approve, and someone else may have made it since): no link, no mail.
            push @{ $prog->{exists_after_cut} }, { username => $u,
                why => 'found existing after a cut, and the run cannot tell it made it: no claim link was issued; '
                    . 'the person uses "forgot password" with the address recorded' };
            $audit->( 'user-account-approve', $u, 0,
                "accounts import $d->{id}: account found existing after a cut; no claim link was issued" );
            $d->{next} = $in->{row} + 1 if $in->{row} >= ( $d->{next} // 0 );
        }
        elsif ( $acc->{$u} ) {
            my $row = $d->{accounts}[ $in->{row} ] || {};
            push @{ $prog->{created} }, $u unless grep { $_ eq $u } @{ $prog->{created} };
            push @{ $prog->{resumed} }, $u;
            $audit->( 'user-account-approve', $u, 1, "accounts import $d->{id}; made before the run was cut off" )
                unless $in->{audited};
            my $c = { username => $u, groups => [], resumed => 1 };
          # A link only for an account nobody has claimed: one that holds a credential now
          # needs none, and issuing one would hand out a way to replace it.
            my $claimed = _has_credential($u);
            my $res = $claimed ? {} : Lazysite::Manager::Common::users_api( { action => 'claim-create', username => $u } ) || {};
            if ($claimed) {
                $c->{claimed_since_cut} = 1;
                push @{ $prog->{claimed_since} }, $u;
            }
            elsif ( $res->{ok} && length( $res->{claim} // '' ) ) {
                my $q = sub { $_[0] =~ s/([^A-Za-z0-9_.~-])/sprintf( '%%%02X', ord $1 )/ger };
                $c->{claim_path} = '/claim?u=' . $q->($u) . '&c=' . $q->( $res->{claim} );
                if ($mail) {
                    my $why = _mail_claim( $u, $row->{email}, { path => $c->{claim_path} } );
                    $c->{ length $why ? 'mail_error' : 'mailed' } = length $why ? $why : 1;
                    $prog->{ length $why ? 'not_mailed' : 'mailed' }++;
                    $prog->{mail}{$u} = length $why ? $why : 1;
                    $audit->( 'accounts-import-mail', $u, ( length $why ? 0 : 1 ),
                        "accounts import $d->{id}: "
                            . ( length $why ? "claim link not handed over - $why" : 'claim link handed to the mail transport' ) );
                    push @{ $prog->{needs_link} }, { username => $u, why => "made before the run was cut off; its claim link was not handed over - $why" }
                        if length $why;
                }
            }
            else {
                push @{ $prog->{needs_link} }, { username => $u,
                    why => 'made before the run was cut off, and a fresh claim link could not be issued ('
                        . ( $res->{error} // 'no answer' ) . '); the person uses "forgot password" with the address recorded' };
            }
            push @created, $c;
            $d->{next} = $in->{row} + 1 if $in->{row} >= ( $d->{next} // 0 );
        }
        delete $d->{inflight};
        $d->{progress_at} = time;
        return { ok => 0, error => 'the import file could not be written' } unless _save($d);
    }

    my $p    = plan($id);
    my @rows = @{ $p->{rows} || [] };
    my ( $t0, $work, $i ) = ( time, 0, $d->{next} // 0 );
    while ( $i < $total ) {
        my $r = $rows[$i];
        my $is_work = $r->{action} eq 'create' || ( $r->{action} eq 'update' && grep { $tick{ $_->{id} } } @{ $r->{changes} || [] } );
        last if $is_work && $work && ( $work >= $BATCH_ROWS || time - $t0 >= $BATCH_SECONDS );
        if ( !$is_work ) {
            my $why = $r->{action} eq 'update' ? 'no change was ticked' : $r->{why};
            push @skipped, { username => $r->{username}, why => $why };
            push @{ $prog->{skipped} }, $skipped[-1];
        }
        elsif ( $r->{action} eq 'update' ) {
            my $u = _update( $r, \%tick );
            for my $c ( @{ $u->{applied_changes} || [] } ) {
                $audit->( 'accounts-import-update', $u->{username}, 1, "accounts import $d->{id}: " . _said($c) );
            }
            for my $c ( @{ $u->{failed} } ) {
                $audit->( 'accounts-import-update', $u->{username}, 0,
                    "accounts import $d->{id}: " . _said($c) . " not made - $c->{error}" );
            }
            delete $u->{applied_changes};
            push @updated,                    $u;
            push @{ $prog->{updated} },       $u;
            push @{ $prog->{change_failed} }, @{ $u->{failed} };
        }
        else {
            # The groups the plan found to exist, and only those - never the
            # registration groups an approval otherwise falls back to.
            $d->{inflight} = { row => $i, username => $r->{username} };
            return { ok => 0, error => 'the import file could not be written; nothing was created' } unless _save($d);
            my $res = Lazysite::Manager::Common::users_api( {
                    action => 'account-approve', username => $r->{username},
                    groups => [ @{ $r->{groups} || [] } ],
                    ( $r->{email} ? ( email => $r->{email} ) : () ) } ) || {};
            if ( !$res->{ok} && ( $res->{error} // '' ) =~ /already exists/ ) {
                # Made already (a request cut off after the account, before the
                # index): it is done, and is not made twice.
                push @skipped, { username => $r->{username}, why => 'the account already exists' };
                push @{ $prog->{skipped} }, $skipped[-1];
            }
            elsif ( !$res->{ok} ) {
                my $f = { username => $r->{username}, error => $res->{error} // 'not created' };
                push @failed,              $f;
                push @{ $prog->{failed} }, $f;
                $audit->( 'user-account-approve', $r->{username}, 0, "accounts import $d->{id}: $f->{error}" );
            }
            else {
# One audit row per account, written as it is made (the users tool writes none on its API).
                my @placed   = @{ $res->{group}    || [] };
                my @unplaced = @{ $res->{unplaced} || [] };
                my %claim = ( claim_path => $res->{path}, ( $res->{url} ? ( claim_url => $res->{url} ) : () ) );
                my $c = { username => $r->{username}, groups => \@placed, ( @unplaced ? ( unplaced => \@unplaced ) : () ), %claim };
                push @created,              $c;
                push @{ $prog->{created} }, $r->{username};
                $audit->( 'user-account-approve', $r->{username}, 1, "accounts import $d->{id}"
                        . ( @placed ? '; placed in ' . join( ',', @placed ) : '; no group' ) );
                $d->{inflight}{audited} = 1;
                $d->{inflight}{made}    = 1;
                return { ok => 0, error => 'the import file could not be written; the run stopped' } unless _save($d);
                if ($mail) {
                    my $why = _mail_claim( $r->{username}, $r->{email}, $res );
                    $c->{ length $why ? 'mail_error' : 'mailed' } = length $why ? $why : 1;
                    $prog->{mail}{ $r->{username} } = length $why ? $why : 1;
                    $prog->{ length $why ? 'not_mailed' : 'mailed' }++;
                    # n570: one row per claim link the operator asked to be mailed -
                    # sent, or why not. The account is named and the address is not
                    # (SM877: the trail is not a list of addresses).
                    $audit->( 'accounts-import-mail', $r->{username}, ( length $why ? 0 : 1 ),
                        "accounts import $d->{id}: "
                            . ( length $why ? "claim link not handed over - $why" : 'claim link handed to the mail transport' ) );
                }
            }
        }
        $i++;
        if ($is_work) {
            $work++;
            delete $d->{inflight};
            $d->{next}        = $i;
            $d->{progress_at} = time;
            return { ok => 0, error => 'the import file could not be written; the run stopped after '
                    . scalar( @{ $prog->{created} } ) . ' account(s)' }
                unless _save($d);
        }
    }
    $d->{next}        = $i;
    $d->{progress_at} = time;

    my %base = ( id => $d->{id}, run => $d->{run}, done => $i, total => $total,
        created => \@created, skipped => \@skipped, failed => \@failed, updated => \@updated,
        ( @fallback ? ( _audit_rows => \@fallback ) : () ) );
    my $n_skipped = scalar @{ $prog->{skipped} };
    my $n_changes = 0;
    $n_changes += @{ $_->{applied} } for @{ $prog->{updated} };
    my $says = 'created ' . scalar( @{ $prog->{created} } ) . ', skipped ' . $n_skipped
        . ', failed ' . scalar( @{ $prog->{failed} } )
        . ( @{ $prog->{updated} } ? '; updated ' . scalar( @{ $prog->{updated} } ) . " ($n_changes change(s))" : '' )
        . ( $mail ? "; handed to the mail transport $prog->{mailed}, not handed over $prog->{not_mailed}" : '' );

    if ( $i < $total ) {
        return { ok => 0, error => 'the import file could not be written' } unless _save($d);
        return { ok => 1, partial => 1, %base,
            change => "batch of " . ( scalar(@created) + scalar(@updated) ) . "; $i of $total accounts done ($says)" };
    }

    # Marked applied, so a second apply cannot run it again.
    $d->{applied_at} = time;
    $d->{applied_by} = $who{actor};
    $d->{result} = { created => [ @{ $prog->{created} } ], failed => [ @{ $prog->{failed} } ],
        ( @{ $prog->{resumed} } ? ( made_before_cut => [ @{ $prog->{resumed} } ] ) : () ),
        ( @{ $prog->{exists_after_cut} } ? ( exists_after_cut => [ @{ $prog->{exists_after_cut} } ] ) : () ),
        ( @{ $prog->{needs_link} } ? ( needs_link => [ @{ $prog->{needs_link} } ] ) : () ),
        ( @{ $prog->{claimed_since} } ? ( claimed_since_cut => [ @{ $prog->{claimed_since} } ] ) : () ),
        ( @{ $prog->{updated} } ? ( updated => [ @{ $prog->{updated} } ] ) : () ) };
    _save($d);
    log_event( 'INFO', 'accounts-import', 'accounts import applied', id => $d->{id},
        user => $who{actor}, created => scalar @{ $prog->{created} }, skipped => $n_skipped,
        failed => scalar @{ $prog->{failed} },
        ( $mail ? ( mailed => $prog->{mailed}, not_mailed => $prog->{not_mailed} ) : () ) );
    my %full        = map { $_->{username} => $_ } @created;
    my @all_created = map {
        $full{$_} // {
            username => $_, earlier => 1,
            ( $prog->{mail}{$_} ? ( $prog->{mail}{$_} eq '1' ? ( mailed => 1 ) : ( mail_error => $prog->{mail}{$_} ) ) : () ) }
    } @{ $prog->{created} };
    my $nfail = scalar( @{ $prog->{failed} } ) + scalar( @{ $prog->{change_failed} } );
    my @unmatched = @{ $d->{unmatched} || [] };
    return { ok => ( $nfail ? 0 : 1 ),
        ( $nfail ? ( kind => 'partial',
                error => scalar( @{ $prog->{failed} } ) . ' account(s) could not be created and '
                    . scalar( @{ $prog->{change_failed} } ) . ' change(s) could not be made; see failed and updated' ) : () ),
        finished => 1, %base,
       # The whole run's figures; claim links stay with the request that made the account.
        created => \@all_created, skipped => [ @{ $prog->{skipped} } ], failed => [ @{ $prog->{failed} } ],
        updated => [ @{ $prog->{updated} } ],
        totals  => { created => scalar @{ $prog->{created} }, skipped => $n_skipped,
            failed => scalar @{ $prog->{failed} }, updated => scalar @{ $prog->{updated} }, changes => $n_changes },
        ( @{ $prog->{needs_link} } ? ( needs_link => [ @{ $prog->{needs_link} } ] ) : () ),
        ( @{ $prog->{exists_after_cut} } ? ( exists_after_cut => [ @{ $prog->{exists_after_cut} } ] ) : () ),
        ( @{ $prog->{claimed_since} } ? ( claimed_since_cut => [ @{ $prog->{claimed_since} } ] ) : () ),
        ( @unmatched                  ? ( unmatched => \@unmatched ) : () ),
        # SM1111 (0.15.7 test plan U9): "An import apply reported 'mailed 3, not
        # mailed 0' while the same site's sendmail could deliver nothing". `sent`
        # (kept: the key is part of the reply) counts mails the transport accepted,
        # and acceptance is not delivery - the reply says so where it is read.
        ( $mail ? ( mail => { sent => $prog->{mailed}, not_sent => $prog->{not_mailed},
                    meaning => 'sent counts mails handed to the mail transport; delivery is not confirmed' } ) : () ),
        change => $says,
        note => 'Each new account has no password: send each person their claim link, or tell them '
            . 'to use "forgot password" with the address recorded - it sends them their own.' };
}

1;
