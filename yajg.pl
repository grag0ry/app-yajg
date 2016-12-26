#!/usr/bin/env perl

use 5.014000;
use strict;
use warnings;
use utf8;

use Getopt::Long qw(:config no_ignore_case bundling no_auto_abbrev);
use Pod::Usage qw();
use JSON::XS qw();

sub usage ($;$) {
    my ($exitval, $full) = @_;
    Pod::Usage::pod2usage(
        -exitval  => $exitval,
        -verbose  => 99,
        -sections => [$full ? qw(NAME DESCRIPTION) : (), qw(USAGE OPTIONS)],
        -output => $exitval ? \*STDERR : \*STDOUT,
    );
}

sub read_file () {
    local $/;
    local $SIG{__WARN__} = sub {
        warn shift =~ s/at \Q$0\E line [0-9]++(?:\.|, <> chunk [0-9]++\.)//r
    };
    while (<>) {
        utf8::encode($_);
        $_ = eval { JSON::XS::decode_json($_) };
        warn "Failed to parse $ARGV: $@\n" if $@;
        next unless ref $_;
        return 1;
    }
    return;
}

my @options = qw(
  help|h!
  olor|c!
);

my $options = {
    color => -t STDOUT,
};

GetOptions($options, @options) or usage(1);

usage(0, 'full') if $options->{'help'};
usage(1, 'full') if -t STDIN and not @ARGV;

# while (read_file) {
#     $_;
# }

__END__

=pod

=head1 NAME

yajg - yet another json grep.

=head1 DESCRIPTION

Simple grep and pretty output for json in each FILE or starndart input.

=head1 USAGE

sample [OPTIONS]... [FILE]...

=head1 OPTIONS

=over 8

=item B<-h, --help>S<      >display this help message

=item B<-c, --color>S<     >force enable color

=item S<    >B<--no-color>S<  >force disable color

=back

=cut
