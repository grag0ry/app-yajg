#!/usr/bin/env perl

use 5.014000;
use strict;
use warnings;
no if $] >= 5.017011, warnings => 'experimental::smartmatch';
use utf8;

use Getopt::Long qw(:config no_ignore_case bundling no_auto_abbrev);
use Pod::Usage qw();
use JSON::XS qw();
use Data::Dumper;

my $CAN_DDP;
my $DDP_ERR;

BEGIN {
    $CAN_DDP = eval { require Data::Printer };
    $DDP_ERR = $@;
}

sub usage ($;$) {
    my ($exitval, $full) = @_;
    Pod::Usage::pod2usage(
        -exitval  => $exitval,
        -verbose  => 99,
        -sections => [$full ? qw(NAME DESCRIPTION) : (), qw(USAGE OPTIONS)],
        -output => $exitval ? \*STDERR : \*STDOUT,
    );
}

sub warn_without_line {
    warn
        shift =~ s/at (?:\Q$0\E|\(eval [0-9]++\)) line [0-9]++(?:\.|, <> (?:chunk|line) [0-9]++\.)//r
}

sub die_without_line {
    die
        shift =~ s/at (?:\Q$0\E|\(eval [0-9]++\)) line [0-9]++(?:\.|, <> (?:chunk|line) [0-9]++\.)//r
}

sub size ($) {
    ref $_[0] eq 'ARRAY' and @{ $_[0] } or ref $_[0] eq 'HASH' and %{ $_[0] }
}

sub read_file () {
    local $/;
    local $SIG{__WARN__} = \&warn_without_line;
    while (<>) {
        utf8::encode($_);
        $_ = eval { JSON::XS::decode_json($_) };
        warn "Failed to parse $ARGV: $@" if $@;
        next unless ref $_;
        return $_;
    }
    return;
}

sub highlight ($$) {
    my ($string, $lang) = @_;

    state $can_highlight = eval {
        qx(which highlight 2>/dev/null) and $? == 0
    };
    return $string unless $can_highlight;

    my $pid = open(my $hl_out, '-|');
    if (not defined $pid) {
        warn "highlight failed: $!\n";
        return $string;
    }

    unless ($pid) {
        open(my $hl_in, '|-', 'highlight', '-O', 'ansi', '-S', $lang)
          or die "$!\n";
        print $hl_in $string;
        close $hl_in;
        exit 0;
    }

    local $/;
    my $highlighted = <$hl_out>;
    close $hl_out;    # may be waitpid($pid, 0); ??
    return $string unless $? == 0;

    return $highlighted || $string;
}

sub select_by_path {
    my ($data, @path) = @_;
    return $data unless @path;
    return undef unless ref $data ~~ [qw/HASH ARRAY/];

    my $current = shift @path;
    if ($current->{'type'} eq 'HASH') {
        return undef unless ref $data eq 'HASH';
        return undef unless exists $data->{$current->{'val'}};
        my $selected = select_by_path($data->{$current->{'val'}}, @path);
        return undef unless defined $selected;
        return { $current->{'val'} => $selected };
    }
    elsif ($current->{'type'} eq 'ARRAY') {
        return undef unless ref $data eq 'ARRAY';
        my @selected;
        for (@$data[ @{$current->{'val'}} ]) {
            my $selected = select_by_path($_, @path);
            push @selected, $selected if defined $selected;
        }
        return @selected ? \@selected : undef;
    }
    elsif ($current->{'type'} eq 'REGEXP') {
        if (ref $data eq 'ARRAY') {
            my @selected;
            for (grep {m/$current->{'val'}/} keys @$data) {
                my $selected = select_by_path($data->[$_], @path);
                push @selected, $selected if defined $selected;
            }
            return @selected ? \@selected : undef;
        }
        elsif (ref $data eq 'HASH') {
            my %selected = ();
            for (grep {m/$current->{'val'}/} keys %$data) {
                my $selected = select_by_path($data->{$_}, @path);
                $selected{$_} = $selected if defined $selected;
            }
            return %selected ? \%selected : undef;
        }
    }
    else {
        if (ref $data eq 'ARRAY') {
            my @selected;
            for (grep {$_ eq $current->{'val'}} keys @$data) {
                my $selected = select_by_path($data->[$_], @path);
                push @selected, $selected if defined $selected;
            }
            return @selected ? \@selected : undef;
        }
        elsif (ref $data eq 'HASH') {
            my %selected = ();
            for (grep {$_ eq $current->{'val'}} keys %$data) {
                my $selected = select_by_path($data->{$_}, @path);
                $selected{$_} = $selected if defined $selected;
            }
            return %selected ? \%selected : undef;
        }
    }

    return $data;
}

sub filter {
    my ($data, $key_pat, $val_pat, $visited, $r) = @_;

    return $data unless defined $key_pat or defined $val_pat;

    $r //= 0;
    if (++$r > 300) {
        warn "Too deep filtering\n";
        return $data;
    }

    return $data unless ref $data ~~ [qw/ARRAY HASH/];

    $visited //= {};
    return $visited->{$data} if $visited->{$data};

    my $ret;

    if (ref $data eq 'HASH') {
        $ret = {};
        for (keys %$data) {
            if (not ref $data->{$_} and defined $data->{$_}) {
                # key and value grep
                if (defined $key_pat and defined $val_pat) {
                    $ret->{$_} = $data->{$_} if m/$key_pat/ and $data->{$_} =~ m/$val_pat/;
                }
                # key only
                elsif (defined $key_pat) {
                    $ret->{$_} = $data->{$_} if m/$key_pat/;
                }
                # value only
                elsif (defined $val_pat) {
                    $ret->{$_} = $data->{$_} if $data->{$_} =~ m/$val_pat/;
                }
            }
            elsif (ref $data->{$_} ~~ [qw/ARRAY HASH/]) {
                my $filtered = filter($data->{$_}, $key_pat, $val_pat, $visited, $r);
                $ret->{$_} = $filtered if size($filtered);
            }
            else {
                next;
            }
        }
    }
    elsif (ref $data eq 'ARRAY') {
        $ret = [];
        for (@$data) {
            if (ref $_ ~~ [qw/HASH ARRAY/]) {
                my $filtered = filter($_, $key_pat, $val_pat, $visited, $r);
                push @$ret, $filtered if size($filtered);
            }
            elsif (defined $val_pat and defined $_ and not ref $_ and m/$val_pat/) {
                push @$ret, $_;
            }
        }
    }

    return $visited->{$data} = $ret;
}

my %OUT = (
    'ddp' => sub {
        my ($data, $args) = @_;
        my $ddp = Data::Printer::np($data,
            colored   => $args->{'color'},
            max_depth => $args->{'max_depth'},
        );
        say $ddp;
    },
    'json' => sub {
        my ($data, $args) = @_;
        local $SIG{__WARN__} = \&warn_without_line;

        if ($args->{'max_depth'}) {
            my $VAR1;
            eval Data::Dumper->new([$data])->Maxdepth($args->{'max_depth'})->Dump();
            if ($@ or not defined $VAR1) {
                warn "max_depth failed: $@";
            }
            else {
                $data = $VAR1;
            }
        }

        my $json = eval {
            JSON::XS
              ->new
              ->pretty
              ->allow_nonref
              ->canonical
              ->encode($data)
        };
        warn($@), return if $@;
        $json = highlight($json, 'js') if $args->{'color'};
        print $json;
    },
    'perl' => sub {
        my ($data, $args) = @_;
        local $SIG{__WARN__} = \&warn_without_line;
        local $Data::Dumper::Useperl = 1;
        my $perl = eval {
            Data::Dumper->new([$data])
              ->Indent(1)
              ->Pair(' => ')
              ->Terse(1)
              ->Sortkeys(1)
              ->Useqq(0)
              ->Maxdepth($args->{'max_depth'})
              ->Dump()
        };
        warn($@), return if $@;
        $perl = highlight($perl, 'perl') if $args->{'color'};
        print $perl;
    },
);

my @options = qw(
  help|h!
  color|c!
  output|o:s
  filename!
  max-depth|d:i
  key_pattern|p:s
  value_pattern|P:s
  select|s:s
);

my $options = {
    color       => -t STDOUT,
    output      => $CAN_DDP ? 'ddp' : 'json',
    filename    => 0,
    'max-depth' => 0,
};

GetOptions($options, @options) or usage(1);

die 'output must be one of ' . join(' ' => map {"'$_'"} sort keys %OUT) . "\n"
  unless $OUT{ $options->{'output'} };

die "can't require Data::Printer : $DDP_ERR\n"
  if not $CAN_DDP and $options->{'output'} eq 'ddp';

my @select_path;
if ($options->{'select'}) {
    for (split /(?<!\\)\.+/ => $options->{'select'}) {
        s/\\\././g;
        my $type = '';
        if (s/^\{(.*)\}$/$1/) {
            $type = 'HASH';
        }
        elsif (s/^\[(.*)\]$/$1/) {
            $type = 'ARRAY';
            s/^\s*|\s*$//g;
            my $list = [ /([+-]?[0-9]++)\s*(?:,|$)/g ];
            die "Failed to parse select: '$_' not a number or list of numbers\n"
                unless @$list;
            $_ = $list;
        }
        elsif (s/^\/(.*)\/$/$1/) {
            $type = 'REGEXP';
            local $SIG{__DIE__} = \&die_without_line;
            eval { $_ = qr/$_/ } or die "Failed to parse select: $@";
        }
        else {
            $type = 'UNKNOWN';
            no warnings 'uninitialized';
            s/^\\(\/)|\\(\/)$/$1$2/g;
            s/^\\(\{)|\\(\})$/$1$2/g;
            s/^\\(\[)|\\(\])$/$1$2/g;
        }
        push @select_path, {
            type => $type,
            val  => $_,
        };
    }
}

my %patterns;

for (grep { $options->{$_} } qw/key_pattern value_pattern/) {
    local $SIG{__DIE__} = \&die_without_line;
    $patterns{$_} = eval {qr/$options->{$_}/};
    die "Bad option $_: $@" if $@;
}

usage(0, 'full') if $options->{'help'};
usage(1, 'full') if -t STDIN and not @ARGV;

$options->{'filename'} = 1 if @ARGV > 1;

while (defined(my $data = read_file)) {
    my $ref = ref $data;
    $data = select_by_path($data, @select_path);
    if ($data) {
        $data = filter($data, $patterns{'key_pattern'}, $patterns{'value_pattern'});
    }
    else {
        $data = $ref eq 'HASH' ? {} : [];
    }
    say $ARGV . ':' if $options->{'filename'};
    $OUT{ $options->{'output'} }->($data, {
            color     => $options->{'color'},
            max_depth => $options->{'max-depth'},
    });
}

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

=item B<-h, --help>S<          >display this help message

=item

=item B<-c, --color>S<         >force enable color

=item S<    >B<--no-color>S<      >force disable color

=item

=item S<    >B<--filename>S<      >print file names

=item S<    >B<--no-filenameS<   >hide file names

=item

=item B<-o, --output>S<        >specify output format:

=item S<                    >json perl or ddp (via Data::Printer)

=item

=item B<-d, --max_depth>S<     >how deep to traverse the data (0 for all)

=item B<-p, --key_pattern>S<   >regexp pattern for keys

=item B<-P, --value_pattern>S< >regexp pattern for values

=back

=cut
