package P0Site;

# Changes which extensions the scratch site has enabled: rewrites the `extensions:` block of its
# lazysite.conf and rebuilds the hook index, as the manager does when an extension is switched.
use strict;
use warnings;
use Exporter 'import';
use IPC::Open3 ();
use Symbol     ();

our @EXPORT_OK = qw(set_extensions);

# set_extensions( \%env, \@files ): @files are the extension file names (an empty list is none).
# Returns the exit status of the index rebuild.
sub set_extensions {
    my ( $E, $files ) = @_;
    my $path = "$E->{lz}/lazysite.conf";
    open my $in, '<:utf8', $path or die "$path: $!\n";
    my $conf = do { local $/; <$in> };
    close $in;
    my ( @keep, $skip );
    for my $l ( split /\n/, $conf ) {
        if ( $l =~ /^extensions\s*:\s*$/ ) { $skip = 1; next }
        if ($skip) { next if $l =~ /^\s+-\s/; $skip = 0 }
        push @keep, $l;
    }
    my $new = join( "\n", @keep ) . "\n" . ( @{$files} ? "extensions:\n" . join( '', map { "  - extensions/$_\n" } @{$files} ) : '' );
    open my $out, '>:utf8', $path or die "$path: $!\n";
    print {$out} $new;
    close $out;
    my $err = Symbol::gensym();
    my $pid = IPC::Open3::open3( my $w, my $r, $err, $^X, "-I$E->{site}/lib", '-MLazysite::Manager::Extensions', '-e',
        'exit Lazysite::Manager::Extensions::rebuild_hook_index_main(@ARGV)', $E->{docroot} );
    close $w;
    { local $/; my $o = <$r>; my $e = <$err>; }
    waitpid $pid, 0;
    return $? >> 8;
}

1;
