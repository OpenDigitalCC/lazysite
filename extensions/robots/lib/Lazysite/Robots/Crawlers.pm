package Lazysite::Robots::Crawlers;

# SM1645: THE CRAWLER LIST of the robots extension, the one place a crawler name
# is written. It is a Perl module and not a data file because the install rules
# classify `<id>/lib/*.pm` and have no rule for a data file.
#
# EVERY NAME IS A VENDOR'S OWN, read on the vendor's own page on the date the
# entry carries. A name is added only after somebody has read the vendor's page:
# the names below are the ones read, and a vendor whose page was not read is not
# here. ByteDance, Cohere and Microsoft are not listed: on 25 December 2026 their
# pages were tried and none could be read (bytespider.bytedance.com does not
# resolve, the TikTok and Bing pages returned no text, and Cohere's documentation
# names no crawler), so no name of theirs is given. The list changes with a
# release and is never fetched: a list that changed between releases would change
# a site's published position without the operator acting.
#
# THE CLASSES ARE A TABLE. A class of crawler is one entry in @CLASSES (its setting,
# its default, the sentence the written file uses) and its crawlers are the entries
# of @LIST that name it. A further class is one more entry in each, and the unit's
# descriptor gains the setting it names. There are three: training, search (the
# indexers behind a vendor's AI search results) and agents.
#
# A name must be safe to write as `User-agent: <name>` on a line of its own, so it
# is held to a plain token (entry_problems): no line break, no `#`, no `:`, no
# space. A test refuses a list with an entry that is not.

use strict;
use warnings;
use Exporter 'import';

our @EXPORT_OK = qw(classes list release entry_problems list_problems list_problems_in);

# The release of the list, written into every block (the date it was last read).
our $RELEASE = '2026-12-25';

# The classes, in the order the block writes them. `setting` is the key of the
# unit's settings; `default` is 1 when the class is allowed by default; `label`
# is the phrase the written comment uses.
#
# The order is training, search, agents: the block reads from the use that is
# blocked by default to the two that are allowed, and search (a vendor's own index,
# built ahead of any question) comes before agents (a fetch for a person who is
# asking now), the order of how directly a person is involved.
my @CLASSES = (
    {
        id      => 'training',
        setting => 'allow_training',
        default => 0,
        label   => 'AI training crawlers',
    },
    {
        id      => 'search',
        setting => 'allow_search',
        default => 1,
        label   => 'AI search indexers (a vendor\'s index for its AI search results)',
    },
    {
        id      => 'agents',
        setting => 'allow_agents',
        default => 1,
        label   => 'AI agent fetchers (an assistant fetching for a person)',
    },
);

# The five fields every entry holds: name, vendor, class, url, read. `caveat` is
# the vendor's own statement that the name may not follow robots.txt, where it
# makes one, kept so the manager and the documents can say so.
my $PAGE_OPENAI    = 'https://developers.openai.com/api/docs/bots';
my $PAGE_ANTHROPIC = 'https://support.claude.com/en/articles/8896518';
my $PAGE_GOOGLE = 'https://developers.google.com/search/docs/crawling-indexing/google-common-crawlers';
my $PAGE_GOOGLE_U = 'https://developers.google.com/search/docs/crawling-indexing/google-user-triggered-fetchers';
my $PAGE_APPLE      = 'https://support.apple.com/en-us/119829';
my $PAGE_PERPLEXITY = 'https://docs.perplexity.ai/guides/bots';
my $PAGE_META    = 'https://developers.facebook.com/docs/sharing/webmasters/web-crawlers';
my $PAGE_AMAZON  = 'https://developer.amazon.com/amazonbot';
my $PAGE_MISTRAL = 'https://docs.mistral.ai/robots';
my $PAGE_COMMONCRAWL = 'https://commoncrawl.org/ccbot';
my $PAGE_DUCKDUCKGO  = 'https://duckduckgo.com/duckduckgo-help-pages/results/duckassistbot';

my @LIST = (

    # Training.
    { name => 'GPTBot', vendor => 'OpenAI', class => 'training', url => $PAGE_OPENAI, read => '2026-12-24' },
    { name => 'ClaudeBot', vendor => 'Anthropic', class => 'training', url => $PAGE_ANTHROPIC, read => '2026-12-24' },
    { name => 'MistralAI-Training', vendor => 'Mistral', class => 'training', url => $PAGE_MISTRAL, read => '2026-12-24' },

    # A control name with no crawler of its own: the vendor describes it as the
    # control for training use.
    { name => 'Google-Extended', vendor => 'Google', class => 'training', url => $PAGE_GOOGLE, read => '2026-12-24' },
    { name => 'Applebot-Extended', vendor => 'Apple', class => 'training', url => $PAGE_APPLE, read => '2026-12-24' },

    # One name for several uses, training among them: the stricter choice rules,
    # so each follows the training setting.
    { name => 'meta-externalagent', vendor => 'Meta', class => 'training', url => $PAGE_META, read => '2026-12-24' },
    { name => 'Amazonbot', vendor => 'Amazon', class => 'training', url => $PAGE_AMAZON, read => '2026-12-24' },

    # The page describes an open repository of crawl data and does not mention
    # training; it is listed under training by the owner's ruling of 25 December
    # 2026, as the stricter reading of an unstated use. The vendor's FAQ says the
    # crawler checks robots.txt first.
    { name => 'CCBot', vendor => 'Common Crawl', class => 'training', url => $PAGE_COMMONCRAWL, read => '2026-12-25' },

    # Search indexers: a vendor's index for its AI search results, not training.
    # Applebot is not here: Apple uses the one name for search and for training and
    # gives Applebot-Extended (listed under training) as the training control.
    { name => 'OAI-SearchBot', vendor => 'OpenAI', class => 'search', url => $PAGE_OPENAI, read => '2026-12-25' },
    { name => 'Claude-SearchBot', vendor => 'Anthropic', class => 'search', url => $PAGE_ANTHROPIC, read => '2026-12-25' },
    { name => 'PerplexityBot', vendor => 'Perplexity', class => 'search', url => $PAGE_PERPLEXITY, read => '2026-12-25' },
    { name => 'meta-webindexer', vendor => 'Meta', class => 'search', url => $PAGE_META, read => '2026-12-25' },
    { name => 'Amzn-SearchBot', vendor => 'Amazon', class => 'search', url => $PAGE_AMAZON, read => '2026-12-25' },
    { name => 'MistralAI-Index', vendor => 'Mistral', class => 'search', url => $PAGE_MISTRAL, read => '2026-12-25' },
    { name => 'DuckAssistBot', vendor => 'DuckDuckGo', class => 'search', url => $PAGE_DUCKDUCKGO, read => '2026-12-24' },

    # Agents.
    {
        name => 'ChatGPT-User', vendor => 'OpenAI', class => 'agents', url => $PAGE_OPENAI, read => '2026-12-24',
        caveat => 'the vendor says robots.txt rules may not apply to it',
    },
    { name => 'Claude-User', vendor => 'Anthropic', class => 'agents', url => $PAGE_ANTHROPIC, read => '2026-12-24' },
    {
        name => 'Google-Agent', vendor => 'Google', class => 'agents', url => $PAGE_GOOGLE_U, read => '2026-12-24',
        caveat => 'the vendor says it generally ignores robots.txt rules',
    },
    {
        name => 'Perplexity-User', vendor => 'Perplexity', class => 'agents', url => $PAGE_PERPLEXITY, read => '2026-12-24',
        caveat => 'the vendor says it generally ignores robots.txt rules',
    },
    {
        name => 'meta-externalfetcher', vendor => 'Meta', class => 'agents', url => $PAGE_META, read => '2026-12-24',
        caveat => 'the vendor says it may bypass robots.txt',
    },
    {
        name => 'Amzn-User', vendor => 'Amazon', class => 'agents', url => $PAGE_AMAZON, read => '2026-12-24',
        caveat => 'the vendor says it may not follow all robots.txt directives',
    },
    { name => 'MistralAI-User', vendor => 'Mistral', class => 'agents', url => $PAGE_MISTRAL, read => '2026-12-24' },
);

sub release { return $RELEASE }

# The classes, as a list of fresh hashes (a caller cannot change the table).
sub classes { return map { { %$_ } } @CLASSES }

# The entries, as a list of fresh hashes.
sub list { return map { { %$_ } } @LIST }

# Why one entry cannot be in the list: a list of sentences, empty when it can.
# The name is the dangerous field - it is written on a line of the file - so it is
# held to a token that cannot end the line, open a comment, start a field or split
# in two; the other four are required and must be one plain line.
sub entry_problems {
    my ( $e, $classes ) = @_;
    return ('an entry is not a hash') unless ref $e eq 'HASH';
    my @bad;
    my $name = $e->{name};
    if ( !defined $name || ref $name || !length $name ) {
        push @bad, 'an entry has no name';
    }
    elsif ( $name !~ /\A[A-Za-z0-9][A-Za-z0-9._-]*\z/ ) {
        push @bad, 'the name ' . _show($name) . ' holds a character that is not a letter, digit, dot, dash or underscore '
            . '(a line break, a #, a : or a space cannot be written to robots.txt)';
    }
    my %class = map { $_->{id} => 1 } ref $classes eq 'ARRAY' ? @$classes : @CLASSES;
    for my $f (qw(vendor class url read)) {
        my $v = $e->{$f};
        if ( !defined $v || ref $v || $v !~ /\S/ ) {
            push @bad, ( defined $name && !ref $name ? $name : '?' ) . " has no $f";
        }
        elsif ( $v =~ /[\r\n]/ ) {
            push @bad, ( defined $name && !ref $name ? $name : '?' ) . " has a line break in its $f";
        }
    }
    push @bad, "$name names a class the table does not hold ($e->{class})"
        if defined $e->{class} && !ref $e->{class} && length $e->{class} && !$class{ $e->{class} };
    push @bad, "$name has a page that is not an https address"
        if defined $e->{url} && !ref $e->{url} && $e->{url} !~ m{\Ahttps://[A-Za-z0-9.-]+/\S*\z};
    push @bad, "$name has a read date that is not a date"
        if defined $e->{read} && !ref $e->{read} && $e->{read} !~ /\A\d{4}-\d\d-\d\d\z/;
    return @bad;
}

# Why a whole list cannot be used: every entry's problems, and a name given twice.
sub list_problems { return list_problems_in( undef, @_ ) }

# The same, against a table of classes a caller holds (a table with a third entry).
sub list_problems_in {
    my ( $classes, @entries ) = @_;
    my @bad;
    my %seen;
    for my $e (@entries) {
        push @bad, entry_problems( $e, $classes );
        next unless ref $e eq 'HASH' && defined $e->{name} && !ref $e->{name};
        push @bad, "$e->{name} is in the list twice" if $seen{ lc $e->{name} }++;
    }
    return @bad;
}

sub _show {
    my ($s) = @_;
    $s =~ s/([^\x20-\x7e])/sprintf( '\\x%02x', ord $1 )/ge;
    return "'$s'";
}

1;
