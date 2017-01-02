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

sub usage ($) {
    my ($exitval) = @_;
    Pod::Usage::pod2usage(
        -exitval  => $exitval,
        -verbose  => 99,
        -sections => [qw(SYNOPSIS)],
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
  color|c!
  filename!
  help|h!
  key_pattern|p:s
  max_depth|d:i
  minimal|m!
  output|o:s
  select|s:s
  value_pattern|P:s
);

my $options = {
    color     => -t STDOUT,
    output    => $CAN_DDP ? 'ddp' : 'json',
    filename  => 0,
    max_depth => 0,
    minimal   => 0,
};

GetOptions($options, @options) or usage(2);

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

usage(0) if $options->{'help'};
usage(2) if -t STDIN and not @ARGV;

$options->{'filename'} = 1 if @ARGV > 1;

my $files = @ARGV || 1;
my $success = 0;

while (defined(my $data = read_file)) {
    my $ref = ref $data;
    $data = select_by_path($data, @select_path) || ($ref eq 'HASH' ? {} : []);
    $data = filter($data, $patterns{'key_pattern'}, $patterns{'value_pattern'});
	$files--;
    $success ||= size $data;
    say $ARGV . ':' if $options->{'filename'};
    $OUT{ $options->{'output'} }->($data, {
            color     => $options->{'color'},
            max_depth => $options->{'max_depth'},
            minimal   => $options->{'minimal'},
    });
}

exit 2 if $files;
exit int not $success;

__END__

=pod

=head1 NAME

B<yajg> - yet another json grep.

=head1 SYNOPSIS

B<yajg> [B<-hcm>]
[B<-p> F<key_pattern>] [B<-P> F<value_pattern>] [B<-s> F<select_path>]
[B<-o> F<output_format>] [B<-d> F<depth>]
[F<files>]

=head1 DESCRIPTION

Simple grep and pretty output for json in each files or standard input.

=head1 OPTIONS

=head2 Grep control

=over 4

=item B<-p, --key_pattern>

Perl regexp pattern for matching hash keys.

=item B<-P, --value_pattern>

Perl regexp pattern for matching array or hash values.

B<WARNING> can change number type to string.

=item B<-s, --select>

Select the element at the structure for grep by the given path. For example:

 yajg -s {rows}.[0,1,2]./id|title/

If there are no L<-p|/-p, --key_pattern> or L<-P|/-P, --value_pattern> options
provided, the B<yajg> will dump the full structure by the path. The path must
be dot-separated (C<.>) string which can contains the following elements:

=over 4

=item B<{HASH KEY}>

If the element of the path in braces (C<{...}>) will try to select by key. Only
supported by hash types.

=item B<[SLICE]>

If the element of the path in brackets (C<[...]>) will try to select the
element by array slice (C<@{$data}[ elements ]>). The element must be an
integer value or comma-separated list of integer values.

=item B</REGEXP/>

If the element of the path between C</> (C</.../>) will try to select elements
by keys/indexes that matches given regexp. For example C</\d+/> will match the
hole array or hash keys that are positive integer numbers.

=item B<UNKNOWN>

If the element has no special symbols at the begin and end will try to select
elements by key or index (depends on data)

=back

If you want to path dot as the element symbol - you must escape it with C<\>.
For example: {data\.s}./^rt\.*/ means to select element by key C<data.s> and
then all elements which keys matches regexp C<m/^rt.*/>

=back

=head2 Output control

=over 4

=item B<-o, --output>

Select the output type. Supported types are:

=over 2

=item * json (via L<JSON::XS>)

=item * perl (via L<Data::Dumper>)

=item * ddp (via L<Data::Printer>)

=back

If the L<Data::Printer> installed than the default value will be ddp otherwise
json.

=item B<-c, --color, --no-color>

Enable/disable colorized output. For B<json> and B<perl> output types you need
to install the L<highlight|http://www.andre-simon.de/> program.

=item B<--filename, --no-filename>

Print or hide filenames. By default print filenames if there are more than one
files.

=item B<-d, --max_depth>

How deep to traverse the data (0 for all)

=item B<-m, --minimal>

Minimize output. Supported only by B<json> and B<perl> output types.

=back

=head2 Miscellaneous

=over 4

=item B<-h, --help>

Display short help message

=back

=head1 EXIT STATUS

Normally the exit status is 0 if the any structure has size, 1 if no structures
has size, and 2 if an error occurred.

=head1 EXAMPLES

F<exaple.json>

 {
    "array" : [
       {
          "data" : {
             "a" : 1,
             "b" : 2
          },
          "id" : "test"
       },
       {
          "data" : {
             "a" : 100,
             "b" : 200
          },
          "id" : "test_2"
       }
    ],
    "hash" : {
       "numbers" : {
          "one" : 1,
          "three" : 3
       },
       "words" : [
          "cat",
          "dog",
          "bird"
       ]
    }
 }

=head2 Key grep and different output format

 $ yajg -p id exaple.json
 {
    "array" : [
       {
          "id" : "test"
       },
       {
          "id" : "test_2"
       }
    ]
 }

 $ yajg -p id -o perl exaple.json
 {
   'array' => [
     {
       'id' => 'test'
     },
     {
       'id' => 'test_2'
     }
   ]
 }

 $ yajg -p id -o ddp exaple.json
 \ {
     array   [
         [0] {
             id   "test"
         },
         [1] {
             id   "test_2"
         }
     ]
 }

=head2 Value grep

 yajg -P '^1$' exaple.json
 {
    "array" : [
       {
          "data" : {
             "a" : "1"
          }
       }
    ],
    "hash" : {
       "numbers" : {
          "one" : "1"
       }
    }
 }

 $ yajg -P 2 -p id exaple.json
 {
    "array" : [
       {
          "id" : "test_2"
       }
    ]
 }

 $ yajg -P 'cat|dog' exaple.json
 {
    "hash" : {
       "words" : [
          "cat",
          "dog"
       ]
    }
 }

=head2 Select option

Simple selection:

 $ yajg -s hash.words.0 exaple.json
 {
    "hash" : {
       "words" : [
          "cat"
       ]
    }
 }

C<words> not a hash:

 $ yajg -s {hash}.{words}.{0} exaple.json
 {}

Last element of C<words>:

 $ yajg -s hash.words.[-1] exaple.json
 {
    "hash" : {
       "words" : [
          "bird"
       ]
    }
 }

First and third element of C<words>:

 $ yajg -s hash.words.[0,2] exaple.json
 {
    "hash" : {
       "words" : [
          "cat",
          "bird"
       ]
    }
 }

Slice on hash will be empty:

 $ yajg -s hash.[0] exaple.json
 {}

Regexp example:

 $ yajg -s 'array./\d+/.id' exaple.json
 {
    "array" : [
       {
          "id" : "test"
       },
       {
          "id" : "test_2"
       }
    ]
 }

 $ yajg -s '/\.*/.numbers./^o/' exaple.json
 {
    "hash" : {
       "numbers" : {
          "one" : 1
       }
    }
 }

=head2 Select with grep

 $ yajg -s 'array.0' -P 1 exaple.json
 {
    "array" : [
       {
          "data" : {
             "a" : "1"
          }
       }
    ]
 }

=head2 Max depth

 $ yajg -d 2 -o json exaple.json
 {
    "array" : [
       "HASH(0x1d239b8)",
       "HASH(0x1ddb958)"
    ],
    "hash" : {
       "numbers" : "HASH(0x1ef51a0)",
       "words" : "ARRAY(0x1ef5218)"
    }
 }

 $ yajg -d 2 -o perl exaple.json
 {
   'array' => [
     'HASH(0xf87dc0)',
     'HASH(0xf87b38)'
   ],
   'hash' => {
     'numbers' => 'HASH(0xf87d78)',
     'words' => 'ARRAY(0x7a93d0)'
   }
 }

 $ yajg -d 2 -o ddp exaple.json
 \ {
     array   [
         [0] { ... },
         [1] { ... }
     ],
     hash    {
         numbers   { ... },
         words     [ ... ]
     }
 }

=head1 SEE ALSO

=over 4

=item L<JSON::XS>

=item L<Data::Dumper>

=item L<Data::Printer>

=item L<highlight(1)>

=back

=head1 LICENSE AND COPYRIGHT

Copyright 2017 Grigoriy Koudrenko C<< <gragory.mail@gmail.com> >>.

This module is free software; you can redistribute it and/or modify it under
the same terms as Perl itself. See L<perlartistic>.

The full text of the license can be found in the LICENSE file included with
this module.

=cut
