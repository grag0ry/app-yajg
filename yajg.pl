#!/usr/bin/env perl

use 5.014000;
use strict;
use warnings;
use utf8;

use Getopt::Long qw(GetOptionsFromArray :config no_ignore_case bundling no_auto_abbrev);
use JSON::XS qw();

# Options and help
{
    my %options = (
        'help|h' => 'display this help message',
    );

    sub parse_options (+) {
        my $parsed = {};
        GetOptionsFromArray(shift, $parsed, keys %options)
          or print_help(), exit 1;
        return $parsed;
    }

    sub print_help () {
        local $, = "\n";
        say "Usage: $0 [OPTIONS]... [FILE]...",
        'Simple grep for json in each FILE or starndart input.',
        'Options:';
        printf(
            "-%s, --%-18s %s\n",
            (reverse m/^(\w++)\|(\w++)[:=!]?.?$/g),
            $options{$_},
        ) for sort keys %options;
    }
}

my $options = parse_options @ARGV;
print_help, exit if $options->{'help'};
print_help, exit 1 if -t STDIN and not @ARGV;

$options->{'color'}  //= -t STDOUT;
$options->{'output'} //= 'json';

my $r = 0;
$r += process_file($_) for (\*STDIN) x !(-t STDIN), @ARGV;
exit(int not $r);

sub process_file {
    my ($file, $options) = @_;
    my $fh;
    if (ref $file eq 'GLOB') {
        $fh = $file;
    }
    else {
        open($fh, '<', $file) or warn("Can't open $file: $!\n"), return;
    }
    my $data = eval { local $/; utf8::encode(my $j = (<$fh>)); JSON::XS::decode_json($j) };
    if (ref $file eq 'GLOB') {
        $file = '<STDIN>';
    }
    else {
        close $fh;
    }
    warn("Failed to parse $file: $@"), return if $@;

    return process_data($data, $options);
}

sub print_data ($$) {
    my ($data, $format) = @_;
}

sub process_data {
    my ($data, $options) = @_;
    my $out = $data;
    print_data($out, $options->{'output'});
    return 1;
}



