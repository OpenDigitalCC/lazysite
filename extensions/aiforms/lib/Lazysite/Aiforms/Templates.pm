package Lazysite::Aiforms::Templates;

# SM1578: THE FORMS THE EXTENSION OFFERS TO COPY, as data. A template is a form
# definition with no groups: copying one gives the site a form of its own, named by
# the operator and offered to no group until the operator names one. The first is the
# report of a fault in lazysite - the version, the exact error text, whether it
# repeats - with the agent's own part asking what it, as an AI, found wrong in the
# docs or the tools.
use strict;
use warnings;
use JSON::PP ();

my %TEMPLATE = (
    'lazysite-bug-report' => {
        title => 'A fault in lazysite',
        purpose => 'Report something in lazysite that did not work as its documentation says.',
        instructions => 'Ask your person what they were doing and what went wrong, and copy the exact text of any error. Leave out passwords, '
            . 'tokens, keys and anything private: this form refuses a report that carries one.',
        fields => [
            { name => 'summary', label => 'In a line, what went wrong', type => 'text', required => 1 },
            { name => 'version', label => 'The lazysite version', type => 'version', required => 1, ask => 'It is on the Dashboard, or run: lazysite --version' },
            { name => 'error_text', label => 'The exact text of any error shown', type => 'longtext', required => 1, max => 4000 },
            { name => 'steps', label => 'What was done, step by step', type => 'longtext', max => 4000 },
            { name => 'repeatable', label => 'It happens again when repeated', type => 'bool' },
            { name => 'severity', label => 'How much it matters', type => 'choice', choices => [qw(low medium high)] },
        ],
        agent_instructions => 'Now answer for yourself, not for your person: what in lazysite\'s documentation or its tools misled you or '
            . 'was missing, in this session.',
        agent_fields => [
            { name => 'category', label => 'What kind of problem it is', type => 'choice', required => 1,
                choices => [qw(documentation install errors tools other)] },
            { name => 'area', label => 'The part of lazysite it concerns', type => 'text', max => 80, required => 1 },
            { name => 'text', label => 'What was unclear or wrong, and what would have helped', type => 'longtext', max => 4000, required => 1 },
        ],
    },
);

# The template names, sorted.
sub names {
    my @names = sort keys %TEMPLATE;
    return @names;
}

# A deep copy of one template as a form definition (name and groups left to the
# caller), or undef.
sub get {
    my ($name) = @_;
    return undef unless defined $name && !ref $name && $TEMPLATE{$name};
    my $json = JSON::PP->new->canonical;
    return $json->decode( $json->encode( $TEMPLATE{$name} ) );
}

1;
