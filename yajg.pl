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
        # FIXME: probably will not work if not unix os
        qx(which highlight 2>/dev/null) and $? == 0
    };
    return $string unless $can_highlight;

    # IPC::Open2 hangs on big data so we will do like this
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
    my $data = shift;

    # no path
    return $data unless @_;
    # we can select only at ARRAY or HASH
    return undef unless ref $data ~~ [qw/HASH ARRAY/];

    my $current = shift;
    # grep lambda for keys
    my $grep    = $current->{'type'} eq 'REGEXP'
      ? sub { shift =~ m/$current->{'val'}/ }
      : sub { shift eq $current->{'val'} };
    if (ref $data eq 'HASH') {
        return if $current->{'type'} eq 'SLICE';
        my %selected = ();
        for (grep { $grep->($_) } keys %$data) {
            my $selected = select_by_path($data->{$_}, @_);
            $selected{$_} = $selected if defined $selected;
        }
        return %selected ? \%selected : undef;
    }
    elsif (ref $data eq 'ARRAY') {
        return if $current->{'type'} eq 'HASH';
        my @selected;
        for (
            $current->{'type'} eq 'SLICE'
            ? (@$data[@{ $current->{'val'} }])
            : (map { $data->[$_] } grep { $grep->($_) } keys @$data)
          ) {
            my $selected = select_by_path($_, @_);
            push @selected, $selected if defined $selected;
        }
        return @selected ? \@selected : undef;
    }
    return;
}

sub filter {
    my ($data, $key_pat, $val_pat, $visited, $r) = @_;

    # Nothing to filter if we have no filter patterns
    return $data unless defined $key_pat or defined $val_pat;

    # Deep recursion protection
    $r //= 0;
    if (++$r > 300) {
        warn "Too deep filtering\n";
        return $data;
    }

    # for $val_pat we do grep at array or hash loops
    return $data unless ref $data ~~ [qw/ARRAY HASH/];

    # If we have been already visited this ref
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
              ->pretty(int not $args->{'minimal'})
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
              ->Indent(int not $args->{'minimal'})
              ->Pair($args->{'minimal'} ? '=>' : ' => ')
              ->Terse(1)
              ->Sortkeys(int not $args->{'minimal'})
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
  minimal|m!
);

my $options = {
    color       => -t STDOUT,
    output      => $CAN_DDP ? 'ddp' : 'json',
    filename    => 0,
    'max-depth' => 0,
    minimal     => 0,
};

GetOptions($options, @options) or usage(1);

die 'output must be one of ' . join(' ' => map {"'$_'"} sort keys %OUT) . "\n"
  unless $OUT{ $options->{'output'} };

die "can't require Data::Printer : $DDP_ERR\n"
  if not $CAN_DDP and $options->{'output'} eq 'ddp';

my @select_path;
if ($options->{'select'}) {
    # split by '.' exept '\.'
    for (split /(?<!\\)\.+/ => $options->{'select'}) {
        # now we can do unescape '\.'
        s/\\\././g;
        my $type = '';
        # {....}
        if (s/^\{(.*)\}$/$1/) {
            $type = 'HASH';
        }
        # [....]
        elsif (s/^\[(.*)\]$/$1/) {
            $type = 'SLICE';
            s/^\s*|\s*$//g;    # trim
            my $list = [/([+-]?[0-9]++)\s*(?:,|$)/g];    # '2, 3, -2' -> [2, 3, 4]
            die "Failed to parse select: '$_' not a number or list of numbers\n"
              unless @$list;
            $_ = $list;
        }
        # /..../
        elsif (s/^\/(.*)\/$/$1/) {
            $type = 'REGEXP';
            local $SIG{__DIE__} = \&die_without_line;
            eval { $_ = qr/$_/ } or die "Failed to parse select: $@";
        }
        else {
            $type = 'UNKNOWN';
            no warnings 'uninitialized';
            s/^\\(\/)|\\(\/)$/$1$2/g;    # \/...\/ -> /.../
            s/^\\(\{)|\\(\})$/$1$2/g;    # \{...\} -> {...}
            s/^\\(\[)|\\(\])$/$1$2/g;    # \[...\] -> [...]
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
    $data = select_by_path($data, @select_path) || ($ref eq 'HASH' ? {} : []);
    $data = filter($data, $patterns{'key_pattern'}, $patterns{'value_pattern'});
    say $ARGV . ':' if $options->{'filename'};
    $OUT{ $options->{'output'} }->($data, {
            color     => $options->{'color'},
            max_depth => $options->{'max-depth'},
            minimal   => $options->{'minimal'},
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

=item B<-m, --minimal>S<       >minimize output

=item

=item B<-d, --max_depth>S<     >how deep to traverse the data (0 for all)

=item B<-p, --key_pattern>S<   >regexp pattern for keys

=item B<-P, --value_pattern>S< >regexp pattern for values

=item S<                    >WARN: can change number to string

=item

=item B<-s, --select>S<        >select element for grep

=item S<                    >{hashkey}.[slice]./re/.key.index

=item S<                    >('.' must be escaped as '\.')


=item

=back

=cut
