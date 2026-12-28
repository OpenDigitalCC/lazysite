package PageScript;
# SM684: pull a named function out of a manager page, and FAIL when it is not
# there.
#
# THE DEFECT THIS EXISTS TO PREVENT. Six tests extracted a JavaScript function
# from a page with a regex pinned to its exact signature:
#
#     my ($fn) = $src =~ /(function renderHistory\(panel, entries\).*?\n\})/s;
#
# SM683 gave `renderHistory` a third argument. The regex stopped matching, the
# assertions behind it sat inside a SKIP block, and the suite reported sixteen
# tests with five skipped and looked healthy. Adding a parameter to a function
# is a normal, correct thing to do; the test did not object to it, it just
# stopped watching.
#
# Two rules follow, and this module exists to make both automatic:
#
#   1. MATCH THE NAME, NOT THE SIGNATURE. Parameters change. A test that breaks
#      when they do is a test nobody can maintain; a test that goes quiet when
#      they do is worse.
#   2. A FAILED EXTRACTION IS A FAILURE. It dies here, naming the function and
#      the file, rather than returning undef for a caller to skip on. A caller
#      that wants to tolerate absence must say so explicitly with `try_extract`.
use strict;
use warnings;
use Exporter 'import';

our @EXPORT_OK = qw(extract_function try_extract page_source layout_js profile_picker_js fake_response_js);

# The page's source, front matter stripped. Dies if it is not there, because a
# test naming a page that does not exist is a broken test, not a skip.
sub page_source {
    my ($path) = @_;
    open my $fh, '<', $path
        or die "PageScript: cannot read $path: $!\n";
    local $/;
    my $src = <$fh>;
    close $fh;
    $src =~ s/\A---\n.*?\n---\n//s;
    return $src;
}

# The body of `function NAME(...)`, whatever its parameters.
#
# Matched to the first line that closes at column 0 - the house style for these
# pages - which is the same boundary the hand-written regexes used. What
# changes is that the parameter list is `[^)]*` rather than a literal, and that
# no match is fatal.
sub try_extract {
    my ( $src, $name ) = @_;
    return undef unless defined $src && defined $name;
    my ($fn) = $src =~ /(function \Q$name\E\([^)]*\).*?\n\})/s;
    return $fn;
}

sub extract_function {
    my ( $src, $name, $where ) = @_;
    my $fn = try_extract( $src, $name );
    return $fn if defined $fn;
    die "PageScript: no function '$name' in "
        . ( $where // 'the page' )
        . ". If it was renamed, update the test; if it was deleted, that is\n"
        . "the regression. This dies rather than returning undef because the\n"
        . "defect it exists to prevent was a test that skipped its own\n"
        . "assertions when an extraction stopped matching (SM684).\n";
}

# SM1014: the shared manager layout's helpers (window.NAME = function ...),
# as JavaScript a page's extracted functions can call under node: each is
# defined on a stand-in `window` and bound to a global of the same name, as a
# browser makes it. Dies on a helper the layout does not define, for the same
# reason extract_function does.
sub layout_js {
    my (@names) = @_;
    require FindBin;
    my $path;
    for my $up ( '..', '../..', '../../..' ) {
        my $p = "$FindBin::Bin/$up/starter/lazysite/manager/layout.tt";
        if ( -f $p ) { $path = $p; last }
    }
    die "PageScript: cannot find the manager layout from $FindBin::Bin\n"
        unless defined $path;
    my $src = page_source($path);
    my @js  = ('var window = (typeof window === "undefined") ? {} : window;');
    for my $name (@names) {
        my ($def) = $src =~ /(window\.\Q$name\E = function\s*\([^)]*\).*?\n    };)/s;
        die "PageScript: the manager layout defines no window.$name\n"
            unless defined $def;
        # SM1616: mgJson calls mgJsonFailure, a function of the same closure.
        if ( $name eq 'mgJson' ) {
            my ($fail) = $src =~ /(function mgJsonFailure\(.*?\n    \})/s;
            die "PageScript: the manager layout defines no mgJsonFailure\n" unless defined $fail;
            push @js, $fail, 'window.mgJsonFailure = mgJsonFailure;';
        }
        push @js, $def, "var $name = window.$name;";
    }
    return join "\n", @js;
}

# SM1677: the shared address-profile picker (mgSetProfiles, mgLoadProfiles, mgProfileSelect,
# mgProfileNext, mgProfileChosen, mgProfileAdd, mgProfileRemove) as JavaScript a page's
# extracted functions can call under node. The helpers share the layout's private list of
# names and its escaping, so the block is taken whole (from `var PROFILES` to the rights
# editor that follows it) and run on a stand-in `window` beside the layout's own `esc`,
# each helper then bound to a global of the same name as a browser makes it.
sub profile_picker_js {
    require FindBin;
    my $path;
    for my $up ( '..', '../..', '../../..' ) {
        my $p = "$FindBin::Bin/$up/starter/lazysite/manager/layout.tt";
        if ( -f $p ) { $path = $p; last }
    }
    die "PageScript: cannot find the manager layout from $FindBin::Bin\n" unless defined $path;
    my $src = page_source($path);
    my ($block) = $src =~ /(    var PROFILES = null;.*?)(?=\n    \/\* SM678: the rights editor)/s;
    die "PageScript: the manager layout has no address-profile picker block\n" unless defined $block;
    my ($esc) = $src =~ /(    function esc\(s\) \{.*?\n    })/s;
    die "PageScript: the manager layout has no esc helper\n" unless defined $esc;
    my @names = qw(mgSetProfiles mgLoadProfiles mgProfileNext mgProfileChosen mgProfileSelect mgProfileAdd mgProfileRemove);
    return join "\n",
        'var window = (typeof window === "undefined") ? {} : window;',
        '(function(){', $esc, $block, '})();',
        ( map { "var $_ = window.$_;" } @names );
}

# SM1616: a fake fetch answer that carries what the real helper (mgJson) reads: ok, status,
# redirected, headers.get, text() and json(). `mgFakeResp(value[, status])` answers JSON;
# `mgFakeText(text, type, status)` answers a body as given. Use it in a harness's fetch stub in
# place of a bare `{ json: ... }`, so a page that reads its answer through window.mgJson runs
# the real helper (layout_js('mgJson')) rather than a stand-in that could drift.
sub fake_response_js {
    return <<'JS';
function mgFakeText(text, type, status) {
  status = status || 200;
  return { ok: status >= 200 && status < 300, status: status, statusText: '', redirected: false,
    headers: { get: function (k) { return /^content-type$/i.test(k) ? type : null; } },
    text: function () { return Promise.resolve(text); },
    json: function () { return Promise.resolve(JSON.parse(text)); } };
}
function mgFakeResp(value, status) { return mgFakeText(JSON.stringify(value), 'application/json', status); }
JS
}

1;
