use 5.014002;
use ExtUtils::MakeMaker;

# See lib/ExtUtils/MakeMaker.pm for details of how to influence
# the contents of the Makefile that is written.

WriteMakefile(
    NAME         => 'yajg',
    LICENSE      => 'perl',
    AUTHOR       => 'Grigoriy Koudrenko <gragory.mail@gmail.com>',
    VERSION_FROM => 'bin/yajg',
    EXE_FILES    => ['bin/yajg'],
    PREREQ_PM    => {
        'JSON::XS'     => 0,
        'Getopt::Long' => 0,
        'Pod::Usage'   => 0,
        'Data::Dumper' => 0,
    },
    META_MERGE => {
        resources => {
            license    => 'http://dev.perl.org/licenses/',
            repository => 'https://bitbucket.org/gragory/yajg',
        },
    },
    dist => { COMPRESS => 'gzip -9f', SUFFIX => 'gz', },
);
