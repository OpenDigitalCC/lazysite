package Lazysite::Odoo::Basket::Plain;

# SM1480 decision 4, SM1514 R2, ruling 371 (plan section 10): THE BASKET WITHOUT SCRIPT. A visitor whose
# browser runs no script gets the same actions as an ordinary form post and a page: a confirm view an
# `Add` link leads to, the form post it makes, and the basket as a plain page with a form per line and a
# contact form. All three are small standalone HTML pages from the endpoint, not in the site's layout
# (ruling 371, question 8); the form's post is the JSON call's own function, so the same sequence gives
# the same record and the same basket.
#
# Everything shown is escaped here, once, by esc(): a product's name or an Odoo word is text, never
# markup. No script is sent and none is needed. The token in each form is the visitor's own, the one
# `?csrf=1` gives; a guest quotation's access token is never in a page.
use strict;
use warnings;
use Lazysite::Util ();

our $PAGE = '/cgi-bin/lazysite-odoo.pl?basket=1&view=page';
our $POST = '/cgi-bin/lazysite-odoo.pl?basket=1';

# The security headers of a page of this kind: nothing may run, nothing may frame it, a form may go only home.
sub headers {
    return (
        'Content-Type: text/html; charset=utf-8',
        'Cache-Control: no-store',
        'X-Content-Type-Options: nosniff',
        "Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'",
        'Referrer-Policy: same-origin',
    );
}

sub esc {
    my ($t) = @_;
    $t = '' unless defined $t;
    $t = "$t";
    $t =~ s/&/&amp;/g;
    $t =~ s/</&lt;/g;
    $t =~ s/>/&gt;/g;
    $t =~ s/"/&quot;/g;
    $t =~ s/'/&#39;/g;
    return $t;
}

# target( $next ) -> where a form post goes after it: `next` when it is a same-site path, else the page.
sub target {
    my ($next) = @_;
    return $PAGE unless defined $next && !ref $next && length $next;
    my $n = Lazysite::Util::sanitise_next($next);
    return $PAGE if $n eq '/' && $next ne '/';
    return $n;
}

sub _hidden {
    my (%h) = @_;
    return join '', map { qq{<input type="hidden" name="$_" value="} . esc( $h{$_} ) . qq{">} } grep { defined $h{$_} } sort keys %h;
}

sub _page {
    my ( $title, $body ) = @_;
    return '<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">'
        . '<title>' . esc($title) . '</title></head><body><main><h1>' . esc($title) . '</h1>' . $body . '</main></body></html>';
}

# confirm_page( token => , variant => , quantity => , next => ) -> HTML: what Add will do, and a button.
# It changes nothing: a state-changing GET is never used (ruling 371).
sub confirm_page {
    my (%o) = @_;
    my $body =
        '<p>Add <strong>' . esc( $o{quantity} ) . '</strong> of product <strong>' . esc( $o{variant} ) . '</strong> to your basket.</p>'
        . qq{<form method="post" action="} . esc($POST) . '">'
        . _hidden( visitor_token => $o{token}, op => 'add', variant => $o{variant}, quantity => $o{quantity}, ( defined $o{next} && length $o{next} ? ( next => $o{next} ) : () ) )
        . '<button type="submit">Add to basket</button></form>'
        . ( defined $o{next} && length $o{next} && Lazysite::Util::sanitise_next( $o{next} ) ne '/' ? '<p><a href="' . esc( $o{next} ) . '">Back</a></p>' : '' );
    return _page( 'Add to your basket', $body );
}

# basket_page( basket => \%basket, token => , error => ) -> HTML: the lines, the totals, the notices, and
# a form per line (set, remove) and a contact form, each with the hidden token.
sub basket_page {
    my (%o) = @_;
    my $b   = ref $o{basket} eq 'HASH' ? $o{basket} : {};
    my $tok = $o{token};
    my $h   = '';
    $h .= '<p role="alert">' . esc( $o{error} ) . '</p>' if defined $o{error} && length $o{error};
    $h .= '<ul>' . join( '', map { '<li>' . esc( $_->{text} ) . '</li>' } grep { ref $_ eq 'HASH' } @{ $b->{notices} || [] } ) . '</ul>'
        if @{ $b->{notices} || [] };
    my @lines = grep { ref $_ eq 'HASH' } @{ $b->{lines} || [] };
    if (@lines) {
        $h .= '<table><thead><tr><th>Item</th><th>Quantity</th><th>Price</th><th></th></tr></thead><tbody>';
        for my $l (@lines) {
            my $name = defined $l->{name} && length $l->{name} ? $l->{name} : 'Product ' . $l->{variant};
            $h .= '<tr><td>' . esc($name) . '</td><td>'
                . qq{<form method="post" action="} . esc($POST) . '">'
                . _hidden( visitor_token => $tok, op => 'set', variant => $l->{variant}, rev => $o{rev} )
                . qq{<input name="quantity" value="} . esc( $l->{quantity} ) . qq{" size="4" aria-label="Quantity"><button type="submit">Change</button></form></td><td>}
                . esc( defined $l->{total} ? $l->{total} : $l->{unit} ) . '</td><td>'
                . qq{<form method="post" action="} . esc($POST) . '">'
                . _hidden( visitor_token => $tok, op => 'remove', variant => $l->{variant}, rev => $o{rev} )
                . '<button type="submit">Remove</button></form></td></tr>';
        }
        $h .= '</tbody></table>';
        my $t = ref $b->{totals} eq 'HASH' ? $b->{totals} : {};
        $h .= '<p>Total: <strong>' . esc( $t->{total} ) . '</strong> ' . esc( $b->{currency} ) . '</p>' if defined $t->{total};
    }
    elsif ( ref $o{match} eq 'HASH' && $o{match}{step} ) {
        $h .= '<p>Your order is paid.</p>';
    }
    else {
        $h .= '<p>Your basket is empty.</p>';
    }
    if ( ( $b->{state} // 'lines' ) eq 'lines' && @lines ) {
        $h .= '<h2>Your details</h2><form method="post" action="' . esc($POST) . '">'
            . _hidden( visitor_token => $tok, op => 'contact', rev => $o{rev} )
            . join( '', map { qq{<p><label>$_->[1] <input name="$_->[0]"></label></p>} }
                [ name => 'Name' ], [ email => 'Email' ], [ phone => 'Phone' ], [ street => 'Street' ], [ street2 => 'Street 2' ], [ city => 'Town or city' ], [ zip => 'Postcode' ], [ country => 'Country' ] )
            . '<button type="submit">Continue</button></form>';
    }
    elsif ( $b->{can_pay} ) {
        $h .= '<p>Your order is ready to pay for.</p>';
    }
    $h .= match_section( $o{match}, $tok ) if ref $o{match} eq 'HASH';
    return _page( 'Your basket', $h );
}

# match_section( \%match, $token ) -> HTML of the guest-match step a read carries (Match::status, ruling 372):
# `send` a button that mails the code, `code` a six-digit field, `retry` one line and a button that asks again,
# `done` the server's fixed sentence. Each form posts op=match to the basket call; no link or GET changes anything.
sub match_section {
    my ( $m, $tok ) = @_;
    my $step = ref $m eq 'HASH' ? $m->{step} // '' : '';
    my $form = sub {
        my ( $inner, $button ) = @_;
        return qq{<form method="post" action="} . esc($POST) . '">' . _hidden( visitor_token => $tok, op => 'match' ) . $inner . '<button type="submit">' . esc($button) . '</button></form>';
    };
    my $h = '<section><h2>Link this order to your account</h2>';
    if ( $step eq 'send' ) {
        $h .= '<p>We can email a code to the address you gave, to link this order to your account.</p>' . $form->( '', 'Email me a code' );
    }
    elsif ( $step eq 'code' ) {
        $h .= '<p>Enter the six-digit code we emailed you.</p>'
            . $form->( qq{<p><label>Code <input name="code" inputmode="numeric" pattern="[0-9]{6}" maxlength="6" size="8" autocomplete="one-time-code" required></label></p>}, 'Confirm' );
        $h .= '<p>' . esc( $m->{left} ) . ' tries left.</p>' if defined $m->{left} && $m->{left} =~ /\A[0-9]\z/;
    }
    elsif ( $step eq 'retry' ) {
        $h .= '<p>Your email address is confirmed, but the link to your account did not finish.</p>' . $form->( '', 'Try again' );
    }
    elsif ( $step eq 'done' ) { $h .= '<p>' . esc( $m->{message} ) . '</p>' }
    else                      { return '' }
    return $h . '</section>';
}

1;
