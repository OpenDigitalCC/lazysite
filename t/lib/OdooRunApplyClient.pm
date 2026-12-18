package OdooRunApplyClient;

# SM1581: THE STAND-IN FOR AN oomd THAT OFFERS run-apply (boom 0.65). Since SM1588 the vendored
# oomd offers it too (t/unit/odoo/421 has a subtest on the real one); the stand-in stays for what the
# real one cannot be made to do in a test (a refusal before the plan, a refusal after the approval,
# a timeout, a lost answer, an old daemon). It is a daemon that offers it, played here: an object
# with the client's calls (run, approve, apply, resume, call, health) that WRAPS the real
# vendored client, so the plan, the approval and the result are made by the real OOM
# against its fake Odoo. A `run-apply` request is answered as docs/OPS.md and Service.pm
# of boom 0.65 say it is: the key is required, the plan, the approval and the apply
# carry the request's one actor and the note, the answer is `kind: result` with
# run_id, fingerprint, approval and idem (and no Plan object), a plan with nothing to
# apply is `kind: nothing` with no approval, and a key repeated after its apply was
# refused is `kind: plan` with `repeat: 1` and nothing applied.
#
# Its health drops the real daemon's own `phases` and answers its own. The release check
# on the HPS lab is still a manual run.
#
# Every request the extension makes is recorded by `sent` (the phases), in order, and in
# `requests` in full. Knobs, set on the object by the test:
#   phases          the list health answers (an array), or undef for none at all
#   unknown_phase   answer `run-apply` as a daemon that does not know it (usage)
#   refuse_before   [ kind, code, message ]: refused before anything is planned
#   apply_refuses   [ kind, code, message ]: refused after the approval
#   transport       a transport error on `run-apply`, before anything is done
#   lose_answer     the write is done and the answer is lost (a transport error)
use strict;
use warnings;
use parent -norequire, 'Odoo::Ops::Calls';
BEGIN { eval { require Odoo::Ops::Calls; 1 } }    # absent: the file still compiles

sub new {
    my ( $class, %a ) = @_;
    return bless { %a, log => [], requests => [], health_calls => 0 }, $class;
}

sub sent         { return $_[0]{log} }
sub requests     { return $_[0]{requests} }
sub health_calls { return $_[0]{health_calls} }
sub count        { my ( $s, $ph ) = @_; return scalar grep { $_ eq $ph } @{ $s->{log} } }
sub reset_log { $_[0]{log} = []; $_[0]{requests} = []; $_[0]{health_calls} = 0; return }


sub health {
    my ($self) = @_;
    $self->{health_calls}++;
    die $self->{health_fails} if $self->{health_fails};
    my $h = $self->{real}->health;
    my %h = %$h;
    delete $h{phases};
    return { %h, ( ref $self->{phases} eq 'ARRAY' ? ( phases => [ @{ $self->{phases} } ] ) : () ) };
}

sub call {
    my ( $self, $req ) = @_;
    push @{ $self->{log} }, $req->{phase} // 'run';
    push @{ $self->{requests} }, {%$req};
    return $self->_run_apply($req) if ( $req->{phase} // '' ) eq 'run-apply';
    return $self->{real}->call($req);
}

sub _err {
    my ($k) = @_;
    return Odoo::Error->new( kind => $k->[0], code => $k->[1], message => $k->[2] // $k->[1] );
}

sub _run_apply {
    my ( $self, $req ) = @_;
    die Odoo::Error->new( kind => 'usage', message => "unknown phase 'run-apply'" ) if $self->{unknown_phase};
    die Odoo::Error->new( kind => 'transport', message => 'timed out' ) if $self->{transport};
    die Odoo::Error->new( kind => 'usage', message => 'run-apply needs an idem: a key for the request' )
        unless defined $req->{idem} && length $req->{idem};
    die _err( $self->{refuse_before} ) if $self->{refuse_before};
    my $real = $self->{real};
    my %who = ( credential => $req->{credential}, actor => $req->{actor}, idem => $req->{idem} );
    my $r = $real->call( { %who, phase => 'run', op => $req->{op}, params => $req->{params} } );
    my $fp = ref $r->{plan} ? $r->{plan}->fingerprint : undef;
    if ( $r->{repeat} ) {
        return { %$r, kind => 'result' } if ref $r->{result};
        return { %$r, kind => 'plan' }; # approved and not applied: the daemon does not retry
    }
    my $ap = $real->call( { %who, phase => 'approve', plan => $r->{run_id}, note => $req->{note} } );
    return { kind => 'nothing', run_id => $r->{run_id}, fingerprint => $fp, idem => $req->{idem} }
        if ( $ap->{kind} // '' ) eq 'nothing';
    if ( $self->{apply_refuses} ) {
        die _err( $self->{apply_refuses} );
    }
    my $ar = $real->call( { %who, phase => 'apply', plan => $r->{run_id} } );
    return { kind => 'nothing', run_id => $r->{run_id}, fingerprint => $fp, idem => $req->{idem} }
        unless ref $ar->{result};
    die Odoo::Error->new( kind => 'transport', message => 'timed out' ) if $self->{lose_answer}; # it finished; the answer did not arrive
    return { %$ar, kind => 'result', run_id => $r->{run_id}, fingerprint => $fp,
        approval => ( ref $ap->{record} ? $ap->{record}{approval} : undef ), idem => $req->{idem} };
}

1;
