package Lazysite::FormMail;

# SM762: A FORM'S MAIL IS WORDED IN A MARKDOWN TEMPLATE, rendered at send time.
#
# A template is a file the SITE ENGINE owns, lazysite/forms/templates/NAME.md - not
# the content tree, where an anonymous request would be answered with it (the
# argument the pandoc brand folder and notify-templates already make) - and it is
# never served. Its first line may be `Subject: ...`; the rest is Markdown with
# {{name}} placeholders. One source makes both parts of the message: the text part
# is the template with the values put in, the HTML part is the template rendered
# and THEN given the values.
#
# EVERY VALUE IS DATA. A submitted value is attacker-controlled text, so it is
# never put into the Markdown before it is rendered (a value of `[x](http://evil)`
# would become a link). The HTML is made from the template alone, with each
# placeholder held as an inert word, and the escaped value goes in afterwards;
# the text part carries the value as typed. Nothing a value holds can reach a
# header: the Subject is refused outright when a value in it holds a line break,
# and the transport folds CR/LF again.
#
# A TEMPLATE THAT NAMES A VARIABLE THE SEND DOES NOT HAVE IS REFUSED, and so is one
# with a `{{` that is not a placeholder: a message that must not go out malformed
# is not sent, rather than sent with a hole in it (SM762 decision 4).
#
# Why not Template Toolkit, which Lazysite::Outbox uses for notification rules: it
# inserts a value into the template's text, which is exactly the Markdown-injection
# above, and a form template needs nothing but placeholders.
use strict;
use warnings;

our $VERSION = '1.0';

my $NAME_RE   = qr/[A-Za-z0-9_.-]{1,64}/;
my $MAX_VALUE = 1000;

sub valid_name { return defined $_[0] && $_[0] =~ /\A[A-Za-z0-9][A-Za-z0-9_-]{0,63}\z/ ? 1 : 0 }

sub template_dir {
    my ($docroot) = @_;
    require Lazysite::Paths;
    return Lazysite::Paths::lazysite_dir($docroot) . '/forms/templates';
}

# ( $text ) or ( undef, $why ). A template that exists and will not open is a
# fault and says so; one that is not there says that.
sub load {
    my ( $docroot, $name ) = @_;
    return ( undef, 'the template name is not one (letters, digits, - and _)' ) unless valid_name($name);
    my $p = template_dir($docroot) . "/$name.md";
    open my $fh, '<:utf8', $p or do {
        return ( undef, "there is no template '$name' (expected at lazysite/forms/templates/$name.md)" )
            if $!{ENOENT};
        return ( undef, "the template '$name' exists and could not be read: $!" );
    };
    local $/;
    my $t = <$fh>;
    close $fh;
    return ( undef, "the template '$name' is empty" ) unless defined $t && $t =~ /\S/;
    return ($t);
}

# A value as a message may carry it: control characters other than a newline or
# tab removed, and bounded.
sub _clean {
    my ($v) = @_;
    $v = '' unless defined $v;
    $v =~ s/\r\n?/\n/g;
    $v =~ s/[\x00-\x08\x0b-\x1f\x7f]//g;
    $v = substr( $v, 0, $MAX_VALUE ) . ' [...]' if length $v > $MAX_VALUE;
    return $v;
}

sub _esc {
    my ($s) = @_;
    $s =~ s/&/&amp;/g;
    $s =~ s/</&lt;/g;
    $s =~ s/>/&gt;/g;
    $s =~ s/"/&quot;/g;
    $s =~ s/'/&#39;/g;
    return $s;
}

# { subject, text, html } or ( undef, $why ).
#   $src   the template's text
#   $vars  { name => value } - the only names it may use
#   %o     link => { var => 'confirm_link', words => '...' }: a link the template
#          must carry; when it names no such variable the engine appends it, so a
#          template cannot leave out what the message is for.
sub render {
    my ( $src, $vars, %o ) = @_;
    return ( undef, 'no template' ) unless defined $src;
    $vars ||= {};
    $src =~ s/\r\n?/\n/g;

    my $subject      = '';
    my $have_subject = $src =~ s/\A[ \t]*Subject:[ \t]*([^\n]*)\n(?:[ \t]*\n)?// ? 1 : 0;
    $subject = $1 if $have_subject;

    # Every placeholder, checked before anything is made.
    my %used;
    for my $part ( $subject, $src ) {
        $used{$1} = 1 while $part =~ /\{\{\s*($NAME_RE)\s*\}\}/g;
        ( my $rest = $part ) =~ s/\{\{\s*$NAME_RE\s*\}\}//g;
        return ( undef, 'the template holds a "{{" that is not a {{name}} placeholder' )
            if $rest =~ /\{\{|\}\}/;
    }
    my @missing = sort grep { !exists $vars->{$_} } keys %used;
    return ( undef, 'the template uses ' . join( ', ', map { "{{$_}}" } @missing )
            . ' which this message does not have - nothing was sent' )
        if @missing;

    my %val = map { $_ => _clean( $vars->{$_} ) } keys %used;

    # The Subject: values put in, and a value with a line break refused.
    if ($have_subject) {
        for my $n ( $subject =~ /\{\{\s*($NAME_RE)\s*\}\}/g ) {
            return ( undef, "the value of {{$n}} holds a line break, so it cannot go in the Subject - nothing was sent" )
                if $val{$n} =~ /\n/;
        }
        $subject =~ s/\{\{\s*($NAME_RE)\s*\}\}/$val{$1}/g;
        $subject =~ s/\t/ /g;
        $subject = substr( $subject, 0, 200 );
    }

    # The text part: values as typed.
    ( my $text = $src ) =~ s/\{\{\s*($NAME_RE)\s*\}\}/$val{$1}/g;
    $text =~ s/\s+\z//;

    # The HTML part: the template rendered with each placeholder held as a word
    # Markdown leaves alone, then the escaped value in its place.
    my ( @held, %idx );
    my $hold = sub {
        my ($n) = @_;
        unless ( exists $idx{$n} ) { push @held, $n; $idx{$n} = $#held }
        return "zqlzfmv$idx{$n}q";
    };
    ( my $held_src = $src ) =~ s/\{\{\s*($NAME_RE)\s*\}\}/$hold->($1)/ge;
    require Text::MultiMarkdown;
    my $html = Text::MultiMarkdown->new( tab_width => 4 )->markdown($held_src);
    my $put  = sub {
        my $v = _esc( $val{ $held[ $_[0] ] } );
        $v =~ s{\n}{<br>\n}g;
        return $v;
    };
    $html =~ s/zqlzfmv(\d+)q/$put->($1)/ge;

    if ( my $l = $o{link} ) {
        unless ( $used{ $l->{var} } ) {
            my $url = _clean( $vars->{ $l->{var} } );
            $text .= "\n\n$l->{words} $url";
            $html .= '<p>' . _esc( $l->{words} ) . ' <a href="' . _esc($url) . '">' . _esc($url) . "</a></p>\n";
        }
    }
    $text .= "\n";
    return { subject => $subject, text => $text, html => $html, has_subject => $have_subject };
}

1;
