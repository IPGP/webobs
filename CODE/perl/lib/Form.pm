package WebObs::Form;

=head1 NAME

Package WebObs : Common perl-cgi variables and functions

=head1 SYNOPSIS

    use WebObs::Form;
    $F = new WebObs::Form('EAUX');

    # Path to FORMSdirectory/thisform
    # eg: /webobs/site/path/to/forms/EAUX
    print $F->path;     

    # full name of FORM's data file
    # eg: /webobs/site/data/EAUX.DAT
    print $F->fnam

    # any parameter from FORM's conf file
    # eg: CGI_SHOW : showEAUX.pl
    print $F->conf(CGI-SHOW)

    # read FORM's data file's record id = 1130  
    ($recs, $ts) = $F->data(1130); @line = @$recs;  

    # read FORM's data file  
    ($recs, $ts) = $F->data; @lines = @$recs;  

    # get list of all procs pointing to this FORM, along with their 'long' name
    %P = $F->procs
    print $P{SOURCES};                 #eg: 'Analyse Sources Thermales'
    map { print "$_ ... " } keys(%P);  #eg: 'TRACAGE2010 ... SOURCES ...' 

    # get all NODEs (and its ALIAS,NAME and FID) of a PROC pointing to this FORM 
    %N = $F->nodes(SOURCES); 
    map {print "$_ ... "} keys(%N);    #eg: GCSGAL1 ... GCSTAR1 ... GCSACQ0 ...  
    print $N{GCSGAL1}{ALIAS};                 #eg: 'GA'

    # dump the FORM object
    print $F->dump; 


=head1 DESCRIPTION

FORM object. See SYNOPSIS examples above. 

=cut

use strict;
use warnings;
use Date::Parse;
use WebObs::Config;
use WebObs::Grids;
use WebObs::Utils;
use Locale::TextDomain('webobs');
use CGI::Carp qw(fatalsToBrowser set_message);
use POSIX qw/strftime/;
set_message(\&webobs_cgi_msg);

require Exporter;
our(@ISA, @EXPORT, @EXPORT_OK, $VERSION);
@ISA = qw(Exporter);
@EXPORT = qw(datetime_maxmin2array datetime2maxmin simplify_date date_duration
  extract_formula extract_list extract_type extract_text count_inputs count_consts count_columns datetime_input
  connectDbForms);

# FORM constructor
sub new {
    my ( $class, $Name ) = @_;
    my $self  = {};

    die "Missing form name" if !defined($Name);
    $self->{_name} = $Name;

    $self->{_path}  = "$WEBOBS{PATH_FORMS}/$Name";
    die "No configuration found for FORM.$Name" if !(-e $self->{_path}."/$Name.conf");
    $self->{_conf}  = { readCfg($self->{_path}."/$Name.conf") };
    $self->{_fnam}  = "$WEBOBS{PATH_DATA_DB}/".$self->{_conf}{FILE_NAME};

    opendir(DIR, "$WEBOBS{PATH_GRIDS2FORMS}");
    my @Ps = grep { s/\.$Name$//g && s/^PROC\.//g } readdir(DIR) ;
    for my $proc ( @Ps ) {
        my %P = readProc($proc);
        $self->{_procs}{$proc} = $P{$proc}{NAME} ;
    }
    closedir(DIR);

    bless $self, $class;
    return $self;
}

# get path to this FORM's configuration files
sub path {
    my ($self) = @_;
    return $self->{_path};
}

# get configuration parameter
sub conf {
    my ($self, $k) = @_;
    return $self->{_conf}{$k} if (defined($k));
    return %{$self->{_conf}};
}

# get data (all or matching $id) for this FORM using WebObs::xreadFile
sub data {
    my ($self, $id) = @_;
    my $fptr = 0;
    my $fts  = -1;
    if (defined($id)) {
        my $fid = qr/^$id\|/;
        ($fptr,$fts) = xreadFile($self->{_fnam}, $fid);
    } else {
        ($fptr,$fts) = xreadFile($self->{_fnam});
    }
    return ($fptr, $fts);
}

# get PROC(s) of this FORM as a hash of their 'long' name (NAME)
sub procs {
    my ($self) = @_;
    return %{$self->{_procs}};
}

# get nodes of a PROC of this FORM, returned as a hash of their NAME, ALIAS and FID 
sub nodes {
    my ($self, $proc) = @_;
    die "no proc requested" unless defined($proc);
    die "$proc not in ".$self->{_name} unless exists($self->{_procs}{$proc});
    my %L = listGridNodes(grid=>"PROC.$proc", valid=>1);
    return %L;
}

# get a dump of this FORM as a string
# usage, eg: print $F->dump
sub dump {
    my ($self) = @_;
    my $dmp = '';
    $dmp .= sprintf( "Form %s\n", $self->{_name} );
    $dmp .= sprintf( "Form configuration path: %s\n", $self->{_path} );
    for my $k ( keys %{ $self->{_conf} } ) {
        $dmp .= sprintf( " %s => %s\n",$k, $self->{_conf}{$k});
    }
    $dmp .= sprintf( "Form data file is: %s\n", $self->{_fnam} );
    $dmp .= "Related proc(s): ";
    for ( keys(%{$self->{_procs}}) ) {
        $dmp .= sprintf("%s(%s) ", $_, $self->{_procs}{$_});
    }
    $dmp .= "\n";
    return $dmp;
}

1;

# ---- GENFORM sub

# from (date_max,date_min) interval, returns an array of (year,month,day,hour,minute,second)
sub datetime_maxmin2array {
    my $date = shift;
    my $date_min = shift;
    my @d  = split(/[-: ]/,$date);
    my @dm = split(/[-: ]/,$date_min);
    if ($date eq $date_min || $date_min eq "") { return @d };
    @d = ($d[0],   "",   "",   "",   "","") if ($d[1] ne $dm[1]);
    @d = ($d[0],$d[1],   "",   "",   "","") if ($d[2] ne $dm[2]);
    @d = ($d[0],$d[1],$d[2],   "",   "","") if ($d[3] ne $dm[3]);
    @d = ($d[0],$d[1],$d[2],$d[3],   "","") if ($d[4] ne $dm[4]);
    @d = ($d[0],$d[1],$d[2],$d[3],$d[4],"") if ($d[5] ne $dm[5]);
    return @d;
}

# from full/partial date string, returns interval array (date_max,date_min)
sub datetime2maxmin {
    my ($y,$m,$d,$hr,$mn,$ss) = @_;
    $y = sprintf("%04d", $y);
    my $date_min = "$y-$m-$d $hr:$mn:$ss";
    my $date_max = "$y-$m-$d $hr:$mn:$ss";
    if ($m eq "") {
        $date_min = "$y-01-01";
        $date_max = "$y-12-31";
    } elsif ($d eq "") {
        $date_min = qx(date -d "$y-$m-01" "+%Y-%m-%d 00:00");
        chomp($date_min);
        $date_max = qx(date -d "$y-$m-01 1 month 1 day ago" "+%Y-%m-%d 23:59");
        chomp($date_max);
    } elsif ($hr eq "") {
        $date_min = "$y-$m-$d 00:00";
        $date_max = "$y-$m-$d 23:59";
    } elsif ($mn eq "") {
        $date_min = "$y-$m-$d $hr:00";
        $date_max = "$y-$m-$d $hr:59";
    } elsif ($ss eq "") {
        $date_min = "$y-$m-$d $hr:$mn:00";
        $date_max = "$y-$m-$d $hr:$mn:59";
    }
    return ("$date_max", "$date_min");
}

sub datetime_input {
    my ($formref, $field, $uvals, $title) = @_;
    my @uvals = @$uvals;
    
    my $Ctod = time();
    my @tod = localtime($Ctod);
    
    $title = $title ne "" ? $title : "Date";
    my %FORM = %{$formref};
    my ($sel_y2, $sel_m2, $sel_d2, $sel_hr2, $sel_mn2, $sel_sec2);
    my $type = $FORM{uc($field."_TYPE")};
    if ($field =~ /^(edate|sdate)$/) {
        my ($fmt,$default) = split (/:/, $FORM{DATETIME_FORMAT});
        $type = "datetime($fmt):$default";
    }
    my %datetime_length = ("yce" => 0, "ymd" => 3, "hm" => 5, "hms" => 6); # Array size mapping for Date/Time inputs
    my ($fmt, $default) = extract_type($type);
    my $len = defined $datetime_length{lc($fmt)} ? $datetime_length{lc($fmt)} : 3;
    my @datetime = datetime_maxmin2array(@uvals[0..1]);
    if (scalar(@datetime) < $len) { $datetime[$len - 1] = ""; } # for a new record

    ($sel_y2, $sel_m2, $sel_d2, $sel_hr2, $sel_mn2, $sel_sec2) = @datetime;

    if ($default eq "now" && $FORM{BANG} && !$sel_y2 && !$sel_m2 && !$sel_d2) {
        $sel_d2 = strftime('%d', @tod);
        $sel_m2 = strftime('%m', @tod);
        $sel_y2 = strftime('%Y', @tod);
        if ($len > 4) {
            $sel_hr2 = strftime('%H', @tod);
            $sel_mn2 = strftime('%M', @tod);
        }
        if ($len > 5) {
            $sel_sec2 = strftime('%S', @tod);
        }
    }

    my $ovl = "onMouseOut=\"nd()\" onMouseOver=\"overlib('"."$__{'Date/time must be in'} ".sprintf("GMT%+03d", $FORM{TZ})."')\"";

    my %names = ("year" => "year", "month" => "month", "day" => "day", "hr" => "hr", "mn" => "mn", "sec" => "sec");
    if ( $field ) {
        foreach ( keys %names ) {
            $names{$_} = $field."_$names{$_}"
        }
    }

    my $currentYear = strftime('%Y', @tod);
    my @yearList = ("", $FORM{BANG}..$currentYear);
    my @monthList  = ("","01".."12");
    my @dayList    = ("","01".."31");
    my @hourList   = ("","00".."23");
    my @minuteList = ("","00".."59");
    my @secondList = ("","00".."59");

    print qq(<fieldset class="fieldset3"><b>$__{$title}: </b>);
    if ( $len > 0 ) {
        print qq(<select name="$names{year}" size="1" $ovl>);
        date_time_option(\@yearList, $sel_y2);
        print qq(</select>\n);

        print qq(<select name="$names{month}" size="1" $ovl>);
        date_time_option(\@monthList, $sel_m2);
        print qq(</select>\n);

        print qq( <select name="$names{day}" size="1" $ovl>);
        date_time_option(\@dayList, $sel_d2);
        print "</select>\n";
    } else {
        print qq(<input type="hidden" name="$names{year}" value="$sel_y2">);
        print qq(<input type="hidden" name="$names{month}" value="$sel_m2">);
        print qq(<input type="hidden" name="$names{day}" value="$sel_d2">);
    }

    if ( $len > 3 ) {
        print qq(&nbsp;&nbsp;<b>$__{'Time'}: </b><select name="$names{hr}" size="1" $ovl>);
        date_time_option(\@hourList, $sel_hr2);
        print qq(</select>\n);

        print qq(<select name="$names{mn}" size="1" $ovl>);
        date_time_option(\@minuteList, $sel_mn2);
        print qq(</select>\n);
    } else {
        print qq(<input type="hidden" name="$names{hr}" value="$sel_hr2">);
        print qq(<input type="hidden" name="$names{mn}" value="$sel_mn2">);
    }

    if ( $len == 6 ) {
        print qq(<select name="$names{sec}" size="1" $ovl>);
        date_time_option(\@secondList, $sel_sec2);
        print qq(</select>\n);
    } else {
        print qq(<input type="hidden" name="$names{sec}" value="$sel_sec2">);
    }

    if ($field =~ /^(edate|sdate)$/ && isok($FORM{UDATE}) || $fmt eq "yce") {
        yce_input($type, $field, \@uvals);
    }
    print "</fieldset>\n";
}

sub date_time_option {
    my ($fieldList, $value) = @_;
    for (@$fieldList) {
        if ( $_ eq $value ) {
            print qq(<option selected value="$_">$_</option>);
        } else {
            print qq(<option value="$_">$_</option>);
        }
    }
}

sub yce_input {
    my ($type, $field, $uvals) = @_;
    my @columns_udate = ("date", "date_min", "yce", "yce_min");
    my @units = ("", "", "maximum year before Common Era", "minimum year before Common Era");

    my @uvals;
    if (defined $uvals) {
        @uvals = @$uvals;
    } else {
        @uvals = map {""} @columns_udate;
    }

    print "<table>";
    foreach my $j (scalar(@columns_udate) - 1, 2) {
        my $hlp = ("$__{'Enter a '.$units[$j].' for '}". uc($field));
        print qq(<tr><td class="udateRow"><b>$columns_udate[$j] = </b><input type="text" pattern="[0-9\\.\\-]*" size="10" class="inputNum"
            name="$field\_$columns_udate[$j]" value="$uvals[$j]"
            onMouseOut="nd()" onmouseover="overlib('$hlp')"></td></tr>);
    }
    print "</table>";
}

# from (date_max, date_min) interval, returns a string of full/partial date "yyyy[-mm[-dd[ HH[:MM[:SS]]]]]"
sub simplify_date {
    my $date0 = shift;
    my $date1 = shift;
    my ($y0,$m0,$d0,$H0,$M0,$S0) = split(/[-: ]/,$date0);
    my ($y1,$m1,$d1,$H1,$M1,$S1) = split(/[-: ]/,$date1);
    my $date = "$y1-$m1-$d1 $H1:$M1:$S1";
    if ($date0 eq $date1 || $date1 eq "") { return $date0; }
    if    ($y1 ne $y0) { $date = "$y0-$y1"; }
    elsif ($m1 ne $m0) { $date = "$y1"; }
    elsif ($d1 ne $d0) { $date = "$y1-$m1"; }
    elsif ($H1 ne $H0) { $date = "$y1-$m1-$d1"; }
    elsif ($M1 ne $M0) { $date = "$y1-$m1-$d1 $H1"; }
    elsif ($S1 ne $S0) { $date = "$y1-$m1-$d1 $H1:$M1"; }
    return $date;
}

# from 2 date intervals ($sdate_min, $sdate_max, $edate_min, $edate_max), returns an array of min/max duration in days
# last optional argument returns duration in day:hour:minute:second
sub date_duration {
    my @dd = @_;
    $dd[0] = $dd[1] if ($dd[0] eq "");
    $dd[2] = $dd[3] if ($dd[2] eq "");
    # for hm datetime format, forces seconds to 00
    if (scalar(@dd) > 4 && $dd[4] eq "hm") {
        for (@dd[0..3]) {
            substr($_, 17, 2, '00') if length($_) >= 19;
        }
    }
    my $dur_min = (str2time($dd[2]) - str2time($dd[1]))/86400;
    my $dur_max = (str2time($dd[3]) - str2time($dd[0]))/86400;
    if (scalar(@dd) > 4 && $dd[4] ne "ymd") {
        return (day2dhms($dur_min,$dd[4]),day2dhms($dur_max,$dd[4]));
    } else {
        return (sprintf("%+.0f",$dur_min), sprintf("%+.0f",$dur_max));
    }
}

sub day2dhms {
    my $d = shift;
    my $f = shift;
    my $s = sprintf("%+d:%02d:%02d",int($d),int(24*($d - int($d))),int(60*($d*24 - int($d*24))));
    $s .= sprintf(":%02.0f",60*($d*1440 - int($d*1440))) if ($f eq "hms");
    return $s;
}


# extract_formula ($type) returns $formula and @x an array of used fields (input or output)
sub extract_formula {
    my $type = shift;
    my @x;
    my ($fmt, $formula) = extract_type($type);
    while ($formula =~ /((IN|OUT)PUT[0-9]{2,3}|CONST[0-9]{2,3}|DURATION)/g) {
        push(@x,$1);
    }
    return ($formula, $fmt, @x);
}

# extract_list ($type,$form) returns %list (HoH) with $list{}{_SO_} additional key for sorting
sub extract_list {
    my $type = shift;
    my $form = shift;
    my $filename = (split /\: /, $type)[1];
    my %list = readCfg("$WEBOBS{PATH_FORMS}/$form/$filename",'sorted');

    return %list;
}

# extract_type returns format $fmt and default value $default from "type(fmt):default"
# $fmt can be size, option or specific format string
sub extract_type {
    my $val = shift;
    # extraction must fit "type(fmt):default", "type", "type(fmt)", or "type:default" (default may contain parenthesis, e.g. formulas)
    my ($a,$default) = split (/:/, $val);
    my ($type, $fmt) = $a =~ /^([^(]+)(?:\(([^)]*)\))?$/;
    if ($type eq "datetime") {
         $fmt = "hm" if ($fmt eq "");
    } elsif ($fmt eq "") {
        $fmt = 5;
    }
    return ($fmt, $default);
}

sub extract_text {
    my $text = shift;
    $text =~ s/^text[:]*//;
    return (trim($text));
}

# count_inputs (@keys) returns max index of INPUTnn fields in array @keys
sub count_inputs {
    my $count = 0;
    foreach(@_) {
        if ($_ =~ /INPUT([0-9]{2,3})_NAME/) {
            $count = $1 if ($count < $1);
        }
    }
    return $count;
}

# count_consts (@keys) returns max index of CONSTnn fields in array @keys
sub count_consts {
    my $count = 0;
    foreach(@_) {
        if ($_ =~ /CONST([0-9]{2,3})_VALUE/) {
            $count = $1 if ($count < $1);
        }
    }
    return $count;
}

# count_columns (@keys) returns max index of COLUMNnn fields in array @keys
sub count_columns {
    my $count = 0;
    foreach(@_) {
        if ($_ =~ /COLUMN([0-9]{2})_LIST/) {
            $count = $1 if ($count < $1);
        }
    }
    return $count;
}

# Open an SQLite connection to the forms database
sub connectDbForms {
    my $db = @_ ? $_[0] : $WEBOBS{SQL_FORMS};
    return DBI->connect("dbi:SQLite:$db", "", "", {
            'AutoCommit' => 1,
            'PrintError' => 1,
            'RaiseError' => 1,
        }) || die "Error connecting to $db: $DBI::errstr";
}

__END__

=pod

=head1 AUTHOR

Didier Lafon, François Beauducel, Lucas Dassin, Jérôme Touvier

=head1 COPYRIGHT

WebObs - 2012-2026 - Institut de Physique du Globe Paris

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program.  If not, see <http://www.gnu.org/licenses/>.

=cut
                
