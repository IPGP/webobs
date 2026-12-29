#!/usr/bin/perl

=head1 NAME

showGENFORM.pl

=head1 SYNOPSIS

http://..../showGENFORM.pl?.... see 'query string parameters' ...

=head1 DESCRIPTION

'GENFORM' is the generic WebObs FORM.

This script allows displaying and editing data from any proc associated to a
GENFORM form. See formGRID.pl for description of configuration.

=head1 Query string parameters

=over

=item B<date selection

time span of the data, including partial recordings.
y1= , m1= , d1=
 start date (year, month, day) included

 y2= , m2= , d2=
  end date (year, month, day) included

=item B<node=>

node to display, in the format PROC.I<procName>.I<nodeID>. If the node ID is omitted,
PROC.I<procName> will display all nodes associated to the proc 'procName'. The default
is to display all nodes associated to any proc using the form (and user having the
read authorization).

=back

=cut

use strict;
use warnings;
use POSIX qw/strftime/;
use CGI;
my $cgi = new CGI;
use CGI::Carp qw(fatalsToBrowser set_message);
set_message(\&webobs_cgi_msg);
use URI;
use File::Basename qw(basename fileparse);
use Math::Trig 'pi';
use List::Util qw[min max sum];

# ---- webobs stuff
use WebObs::Config;
use WebObs::Users qw($CLIENT clientMaxAuth userName);
use WebObs::Grids;
use WebObs::Utils;
use WebObs::i18n;
use Locale::TextDomain('webobs');
use WebObs::Form;

# Keep the URL where the user should be returned after edition
# (this will keep the filters selected by the user)
my $return_url = $cgi->url(-query_string => 1);

my $form = $cgi->param('form');

# Stops early if not authorized
my $clientAuth = clientMaxAuth(type=>"authforms",name=>"('$form')");
die "You can't view $form reports." if ($clientAuth < 1);

my %G = readForm($form);
my %FORM = %{$G{$form}};
my $table_geoloc = "geoloc";
my $table_udate = "udate";
my @columns_geoloc = ("latitude", "northern_error", "longitude", "eastern_error", "elevation", "elevation_error");
my @columns_udate = ("date", "date_min", "yce", "yce_min");

my $title = $FORM{NAME} ? $FORM{NAME}:$FORM{DESCRIPTION};
my $sort = isok($FORM{SORT_ASCENDING}) ? "ASC":"DESC";
my $disp_sigdig = $FORM{DISPLAY_SIGNIFICANT_DIGIT} // 4;
my $comp_color = $FORM{COMPLETION_COLOR} // "#339933";
my $comp_width = $FORM{COMPLETION_WIDTH} // "5px";

# ---- DateTime inits ----------------------------------------
my $Ctod  = time();  my @tod  = localtime($Ctod);
my $day   = strftime('%d',@tod);
my $month = strftime('%m',@tod);
my $year  = strftime('%Y',@tod);
my $today = strftime('%F',@tod);
my $default_days = $FORM{DEFAULT_DAYS} // 365;
my $datetime_format = $FORM{DATETIME_FORMAT} // "hm";
my ($y1,$m1,$d1) = split(/[-T]/,DateTime->today()->subtract(days => $default_days - 1));

# ---- get CGI parameters
my $QryParm = $cgi->Vars;
$QryParm->{'y1'}        //= $y1;
$QryParm->{'m1'}        //= $m1;
$QryParm->{'d1'}        //= $d1;
$QryParm->{'y2'}        //= $year;
$QryParm->{'m2'}        //= $month;
$QryParm->{'d2'}        //= $day;
$QryParm->{'node'}      //= "";
$QryParm->{'quality'}   //= "";
$QryParm->{'trash'}     //= "0";
$QryParm->{'opers'}     //= "";
$QryParm->{'debug'}     //= "";

my $re = $QryParm->{'filter'};

my @allFormNodes;
my @formnodes;
my %Ns;
my @NODESSelList;
for (@{$FORM{NODESLIST}}) {
    my $id = $_;
    my %N = readNode($id);
    push(@NODESSelList,"$id|$N{$id}{ALIAS}: $N{$id}{NAME}");
    %Ns = (%Ns, %N);
    push(@formnodes, $id) if ($QryParm->{'node'} =~ /^($id|)$/);
    push(@allFormNodes, $id);
}
my @OpersSelList;
foreach my $op (split(/[, ]/, $FORM{OPERATORS_LIST})) {
    if ($op =~ /^+/) {
        foreach my $u (WebObs::Users::groupListUser("$op")) {
            push(@OpersSelList, $u."|".join('',userName($u))) if (!grep(/^$u$/, @OpersSelList));
        }
    } else {
        push(@OpersSelList, $op."|".join('',userName($op))) if (!grep(/^$op$/, @OpersSelList));
    }
}

my @validity = split(/[, ]/, ($FORM{VALIDITY_COLORS} ? $FORM{VALIDITY_COLORS}:"#66FF66,#FFD800,#FFAAAA"));

# make a list of formulas and thresholds
my @formulas;
my @thresh;
foreach (sort keys %FORM) {
    if ($_ =~ /^OUTPUT.*_TYPE/ && $FORM{$_} =~ /^formula/) {
        push(@formulas, (split /_TYPE/, $_)[0]);
    }
    if ($_ =~ /^(IN|OUT)PUT.*_THRESHOLD/) {
        push(@thresh, (split /_THRESHOLD/, $_)[0]);
    }
}

# make a hash of explicit formulas (HTML)
my %fullformulas;
foreach (@formulas) {
    my ($formula, $size, @x) = extract_formula($FORM{$_."_TYPE"});
    my $name = $FORM{$_."_NAME"};
    my $unit = ($FORM{$_."_UNIT"} ne "" ? " (".$FORM{$_."_UNIT"}.")" : "");
    foreach (@x) {
        my $v = ($_ =~ /((IN|OUT)PUT|CONST)[0-9]{2,3}/ ? $FORM{$_."_NAME"} : $_);
        $formula =~ s/$_/<b>$v<\/b>/g;
    }
    $fullformulas{lc($_)} = "<B>$name</B>$unit = $formula";
}
my $max_consts = count_consts(keys %FORM);

# ---- specific FORMS inits ----------------------------------
my @html;
my @csv;
my $s = '';
my $i = 0;

$ENV{LANG} = $WEBOBS{LOCALE};

my $fileCSV = $WEBOBS{WEBOBS_ID}."_".$form."_$today.csv";

my $starting_date = isok($FORM{STARTING_DATE});

my $startDate = "$QryParm->{'y1'}-$QryParm->{'m1'}-$QryParm->{'d1'} 00:00:00";
my $endDate = "$QryParm->{'y2'}-$QryParm->{'m2'}-$QryParm->{'d2'} 23:59:59";
my $delay = datediffdays($startDate,$endDate);

my $PATH_FORMDOCS = $GRIDS{SPATH_FORMDOCS} || "FORMDOCS";
my $PATH_THUMBNAILS = $GRIDS{SPATH_THUMBNAILS} || "THUMBNAILS";
my $PATH_SLIDES = $GRIDS{SPATH_SLIDES} || "SLIDES";
my $MAX_IMAGES = $GRIDS{GENFORM_THUMB_MAX_IMAGES} || 20;
my $MAX_COLS = $GRIDS{GENFORM_THUMB_MAX_COLUMNS} || 4;
my $THUMB_DISPLAYED_HEIGHT = 16;

# ---- Temporary file cleanup
if ($WEBOBS{ROOT_DATA} && $PATH_FORMDOCS && $CLIENT && $form) {
    my $path = "$WEBOBS{ROOT_DATA}/$PATH_FORMDOCS/.tmp/".$CLIENT."/".uc($form);
    qx(rm $path -R);
}

# ---- start html if not CSV output 

print $cgi->header(-charset=>'utf-8');
print "<!DOCTYPE HTML PUBLIC \"-//W3C//DTD HTML 4.01 Transitional//EN\">\n",
  "<html><head><title>".$title."</title>\n",
  "<meta http-equiv=\"content-type\" content=\"text/html; charset=utf-8\">",
  "<link rel=\"stylesheet\" type=\"text/css\" href=\"/$WEBOBS{FILE_HTML_CSS}\">\n";

print <<"EOF";
</head>
<body style="background-attachment: fixed\">
<div id="waiting">$__{'Searching for data, please wait.'}</div>
<div id="overDiv" style="position:absolute; visibility:hidden; z-index:1000;"></div>
<script language="JavaScript" src="/js/overlib/overlib.js" type="text/javascript"></script>
<script language="JavaScript" src="/js/jquery.js" type="text/javascript"></script>
<script language="JavaScript" src="/js/wolb.js" type="text/javascript"></script>
<link href="/css/wolb.css" rel="stylesheet">
<script language="JavaScript" src="/js/htmlFormsUtils.js" type="text/javascript"></script>
<script language="JavaScript" src="/js/tables.js" type="text/javascript"></script>
<script language="JavaScript" src="/js/overlib/overlib.js"></script>
<!-- overLIB (c) Erik Bosrup -->

<script type="text/javascript">
<!--
function eraseFilter()
{
    document.form.filter.value = "";
}
//-->
</script>
EOF

# ---- Read the data file 
#
my $formDB = $FORM{SQL_DB_FORM} // $WEBOBS{SQL_FORMS};

# --- connecting to the database
my $dbh = connectDbForms($formDB);

my $tbl = lc($form);
my @db_columns = ("trash", "quality", "node", "edate", "sdate", "operators", "comment", "tsupd", "userupd");
my $ncol = scalar(@db_columns);

# get the total number or records
my $stmt = "SELECT COUNT(id) FROM $tbl"." WHERE node IN ('".join("', '",@allFormNodes)."');";
my $sth = $dbh->prepare($stmt);
my $rv = $sth->execute() or die $DBI::errstr;
my @row = $sth->fetchrow_array();
my $nbData = join('',@row);
$sth->finish();

# get the list of columns
$stmt = "SELECT group_concat(name, '|') FROM pragma_table_info('$tbl')";
$sth = $dbh->prepare($stmt);
$rv = $sth->execute() or die $DBI::errstr;
my @rownames = split(/\|/,$sth->fetchrow_array());
$sth->finish();
my @inputoutputs = @rownames[$ncol+1..@rownames-1];

# make an hash of hash of input type lists
my %lists;
foreach my $k (@rownames) {
    my $list = $FORM{uc("$k")."_TYPE"};
    if ($list =~ /^list:/) {
        my %l = extract_list($list,$form);
        $lists{$k} = {%l};
    }
}

# get the requested data
my @filter = "trash = 0" if (!$QryParm->{'trash'});
push(@filter, "quality = 0") if ($QryParm->{'quality'} eq "0");
push(@filter, "quality = 'checked'") if ($QryParm->{'quality'} eq "1");
push(@filter, "node IN ('".join("','",@formnodes)."')") if ($#formnodes >= 0);
push(@filter, "operators = '".$QryParm->{'opers'}."'") if ($QryParm->{'opers'} ne "");
foreach (keys %lists) {
    my $sel_list = $QryParm->{$_};
    push(@filter, "$_ = \"$sel_list\"") if ($sel_list ne "");
}
push(@filter, "comment REGEXP '$re'") if ($re ne "");
my $filter;

if ($FORM{BANG}) {
    push(@filter, qq((end_date.date BETWEEN '$startDate' AND '$endDate'
    OR end_date.date_min BETWEEN '$startDate' AND '$endDate'
    OR start_date.date BETWEEN '$startDate' AND '$endDate'
    OR start_date.date_min BETWEEN '$startDate' AND '$endDate')));
    $filter = join(" AND ", @filter);

    $stmt = qq(SELECT t.*, end_date.date, end_date.date_min FROM $tbl t
    LEFT JOIN udate end_date ON t.edate = end_date.id LEFT JOIN udate start_date ON t.sdate = start_date.id
    WHERE $filter ORDER BY end_date.date $sort;);
} elsif ($QryParm->{'yce_min'} ne "" && $QryParm->{'yce'} ne "") {
    $startDate = $QryParm->{'yce_min'};
    $endDate = $QryParm->{'yce'};
    push(@filter, qq(((strftime('%Y', end_date.date_min) + IFNULL(end_date.yce_min, 0)) BETWEEN $startDate AND $endDate
    OR (strftime('%Y', end_date.date) + IFNULL(end_date.yce, 0)) BETWEEN $startDate AND $endDate
    OR (strftime('%Y', start_date.date_min) + IFNULL(start_date.yce_min, 0)) BETWEEN $startDate AND $endDate
    OR (strftime('%Y', start_date.date) + IFNULL(start_date.yce, 0)) BETWEEN $startDate AND $endDate)));
    $filter = join(" AND ", @filter);

    $stmt = qq(SELECT t.*, end_date.*, start_date.* FROM $tbl t
    LEFT JOIN udate end_date ON t.edate = end_date.id LEFT JOIN udate start_date ON t.sdate = start_date.id
    WHERE $filter ORDER BY end_date.yce $sort;);
} else {
    $filter = @filter ? "WHERE " . join(" AND ", @filter) : "";
    $stmt = qq(SELECT t.*, end_date.yce FROM $tbl t
    LEFT JOIN udate end_date ON t.edate = end_date.id
    $filter ORDER BY end_date.yce $sort;);
}

$sth = $dbh->prepare($stmt);
$rv = $sth->execute() or die $DBI::errstr;

my @rows;
while(my @row = $sth->fetchrow_array()) {
    push(@rows, \@row);
}

$dbh->disconnect();

# ---- Prepare form contains
#
my @fieldsets;
my $max_columns = count_columns(keys %FORM);
my $max_inputs = count_inputs(keys %FORM);
foreach (map { sprintf("COLUMN%02d_LIST", $_) } (1..$max_columns)) {
    push(@fieldsets, split(/,/, $FORM{$_}));
}


# ---- Form for display selection
#

my @list_years = reverse($FORM{BANG} .. $year);
my @list_months = reverse("01" .. "12"); 
my @list_days = reverse("01" .. "31");

print "<FORM name=\"form\" action=\"/cgi-bin/showGENFORM.pl\" method=\"get\">",
  "<INPUT name=\"form\" type=\"hidden\" value=\"$form\">",
  "<INPUT name=\"debug\" type=\"hidden\" value=\"$QryParm->{'debug'}\">";
print "<P class=\"boitegrise\" align=\"center\">",
  "<TABLE width=\"100%\"><TR><TD style=\"border:0;text-align:center\">";
if ($FORM{BANG}) {
    print "<B>$__{'Start Date'}:</B> ";
    print "<SELECT name=\"y1\" size=\"1\">\n";
    for (@list_years) { print "<OPTION value=\"$_\"".($QryParm->{'y1'} eq $_ ? " selected":"").">$_</OPTION>\n" }
    print "</SELECT>\n";
    print "<SELECT name=\"m1\" size=\"1\">\n";
    for (@list_months) { print "<OPTION value=\"$_\"".($QryParm->{'m1'} eq $_ ? " selected":"").">$_</OPTION>\n" }
    print "</SELECT>\n";
    print "<SELECT name=\"d1\" size=\"1\">\n";
    for (@list_days) { print "<OPTION value=\"$_\"".($QryParm->{'d1'} eq $_ ? " selected":"").">$_</OPTION>\n" }
    print "</SELECT>\n";
    print "&nbsp;&nbsp;<B>$__{'End Date'}:</B> ";
    print "<SELECT name=\"y2\" size=\"1\">\n";
    for (@list_years) { print "<OPTION value=\"$_\"".($QryParm->{'y2'} eq $_ ? " selected":"").">$_</OPTION>\n" }
    print "</SELECT>\n";
    print "<SELECT name=\"m2\" size=\"1\">\n";
    for (@list_months) { print "<OPTION value=\"$_\"".($QryParm->{'m2'} eq $_ ? " selected":"").">$_</OPTION>\n" }
    print "</SELECT>\n";
    print "<SELECT name=\"d2\" size=\"1\">\n";
    for (@list_days) { print "<OPTION value=\"$_\"".($QryParm->{'d2'} eq $_ ? " selected":"").">$_</OPTION>\n" }
    print "</SELECT>\n";
} else {
    print qq(<b>Date min</b>:&nbsp;<INPUT size="30" value="$QryParm->{'yce_min'}" name="yce_min" type="number" onmouseout="nd()" onmouseover="overlib('')"> );
    print qq(<b>Date max</b>:&nbsp;<INPUT size="30" value="$QryParm->{'yce'}" name="yce" type="number" onmouseout="nd()" onmouseover="overlib('')">);
}
print "&nbsp;&nbsp;<SELECT name=\"node\" size=\"1\">";
for ("|$__{'All nodes'}",@NODESSelList) {
    my ($key,$val) = split (/\|/,$_);
    my $sel = ("$key" eq "$QryParm->{'node'}" ? "selected":"");
    print "<option $sel value=$key>$val</option>\n";
}
print "</SELECT>";
if (isok($FORM{OPERATORS_FILT})) {
    print "&nbsp;&nbsp;<B>$__{'Operator(s)'}:</B> <SELECT name=\"opers\" size=\"1\">";
    for ("|$__{'All operators'}",@OpersSelList) {
        my ($key,$val) = split (/\|/,$_);
        my $sel = ("$key" eq "$QryParm->{'opers'}" ? "selected":"");
        print "<option $sel value=$key>$val</option>\n";
    }
    print "</SELECT>";
}
print "<BR>\n";
print " \n";
# filters for inputs/outputs with _FILT option
foreach my $i (sort keys %lists) {
    if (isok($FORM{uc($i)."_FILT"})) {
        my @keys = sort { $lists{$i}{$a}{'_SO_'} <=> $lists{$i}{$b}{'_SO_'} } keys %{$lists{$i}};
        print "<B>".$FORM{uc($i)."_NAME"}.":</B>&nbsp;<SELECT name=\"$i\" size=\"1\">\n";
        print "<OPTION value=\"\"></OPTION>\n";
        my $nam;
        foreach (@keys) {
            $nam = ($lists{$i}{$_}{name} ? $lists{$i}{$_}{name}:$lists{$i}{$_}{value});
            my $sel = ($QryParm->{$i} eq $_ ? "selected":"");
            print "<OPTION value=\"$_\" $sel>$_: $nam</OPTION>\n";
        }
        print "</SELECT>\n";
    }
}
# checkboxes for fieldsets with _TOGGLE option
foreach my $fs (@fieldsets) {
    if (isok($FORM{$fs.'_TOGGLE'})) {
        print " <INPUT type=\"checkbox\" name=\"".lc($fs)."\" value=\"1\"".($QryParm->{lc($fs)} ? " checked":"")
            ." onMouseOut=\"nd()\" onMouseOver=\"overlib('".js($__{help_disp_fieldset})." $fs')\">&nbsp;<B>$FORM{$fs.'_NAME'}</B>";
    }
}

print "</TD><TD style=\"border:0;text-align:center\">";
print "<IMG src=\"/icons/search.png\">&nbsp;<INPUT name=\"filter\" type=\"text\" size=\"15\" value=\"$re\""
    ." onMouseOut=\"nd()\" onmouseover=\"overlib('".js($__{help_search_comment})."')\">";
if ($re ne "") {
    print "<img style=\"border:0;vertical-align:text-bottom\" src=\"/icons/cancel.gif\" onClick=eraseFilter()>";
}
print "<BR>\n";
if (isok($FORM{QUALITY_CHECK})) {
    print "<B>$__{'Quality:'}</B> <SELECT name='quality' size='1'"
        ." onMouseOut=\"nd()\" onMouseOver=\"overlib('".js($__{help_genform_quality})."')\">"
        ."<OPTION value=''>$__{'All records'}</OPTION>"
        ."<OPTION value='1'".($QryParm->{'quality'} eq "1" ? " selected":"").">$__{'Valid records'}</OPTION>"
        ."<OPTION value='0'".($QryParm->{'quality'} eq "0" ? " selected":"").">$__{'Unvalid records'}</OPTION>"
        ."<SELECT>\n";
} else {
    print "<INPUT type=\"hidden\" name=\"quality\">";
}
if ($clientAuth > 1) {
    print "<INPUT type=\"checkbox\" name=\"trash\" value=\"1\"".($QryParm->{'trash'} ? " checked":"")
        ." onMouseOut=\"nd()\" onMouseOver=\"overlib('".js($__{help_show_trash})."')\">&nbsp;<B>$__{'Trash'}</B>";
} else {
    print "<INPUT type=\"hidden\" name=\"trash\">";
}
print "</TD><TD style=\"border:0;text-align:center\">";
print "<INPUT type=\"submit\" value=\"$__{'Display'}\">";
print "</TD></TR></TABLE></P></FORM>\n";

# -- sub menu
print "<H1 style=\"margin-bottom:6pt\">$title</H1>\n",
  "<DIV id='selbanner' style='background-color: #EEEEEE; padding: 5px; margin-bottom:10px'>",
  "<B>»»</B> [ <A href=\"/cgi-bin/showGRID.pl?grid=FORM.$form\"><B>Form</B></A>";
if (-d "$WEBOBS{ROOT_OUTG}/FORM.$form/$WEBOBS{PATH_OUTG_MAPS}") {
    print " | <B><A href=\"/cgi-bin/showOUTG.pl?grid=FORM.$form&ts=map\">$__{'Site map'}</A></B>";
}
print " | <A href=\"#lists\">$__{'Lists'}</A>",
      " | <A href=\"#constants\">$__{'Constants'}</A>",
      " | <A href=\"#formulas\">$__{'Formulas'}</A>",
      " | <A href=\"#download\">$__{'Download data'}</A> ]</DIV>\n";

# ---- Displaying data
#
my $header;
my $text;
my $csvTxt = qq(id);
my $dlm = '|'; # delimiter for CSV file is pipe: will be changed to comma or semicolon in postFormData.pl
my $edit;
my $delete;
my $nodelink;
my $aliasSite;
my $nameSite;

my @colnam;
my @colnam1;
my @colnam2;
my %coldelim;
my %colspan;
my %rowspan;

$csvTxt .= (isok($FORM{QUALITY_CHECK}) ? $dlm.qq(Quality) : "")
           .$dlm.($starting_date ? qq(Start Date).$dlm.qq(End Date) : qq(Sampling Date))
           .$dlm.qq(Node ID)
           .$dlm.qq(Site Alias: Name)
           .$dlm.qq(Operators);

# loop on fiedsets, cells, and fields
#   -> makes the full CSV header ($csvTxt)
#   -> constructs @colnam, @colnam1, @colnam2, %coldelim, %colspan, %rowspan
foreach my $fs (@fieldsets) {
    my $fs_name = $FORM{"$fs\_NAME"};
    my $showfs = ((!isok($FORM{$fs.'_TOGGLE'}) || $QryParm->{lc($fs)}) ? "1" : "0");
    if ($showfs) {
        push(@colnam, $fs);
        push(@colnam2, ''); # empty value for future column index (beginning of a fieldset)
    }
    my ($fscells,$fsdir) = split(/[, ]/,$FORM{"$fs\_CELLS"});
    # loop on cells in the fieldset
    for (my $i = 1; $i <= $fscells; $i++) {
        my @fields;
        my $fsc = sprintf("$fs\_C%02d",$i);
        my $fsc_name = $FORM{"$fsc\_NAME"};
        push(@colnam1, $fsc) if ($showfs && $fsc_name ne "");
        $rowspan{$fs} = 1;
        $rowspan{$fs}++ if ($fsc_name eq "");
        $colspan{$fsc} = 0;
        # loop on fields in the cell
        my @cellfields = split(/,/, $FORM{$fsc});
        for (my $j = 0; $j <= $#cellfields; $j++) {
            my $field = $cellfields[$j];
            my ($size, $default) = extract_type($FORM{$field."_TYPE"});
            if ($size ne "0" && ! ($field =~ /^OUTPUT/ && $FORM{$field."_TYPE"} =~ /^text/)) {
                push(@fields, $field);
                $colspan{$fs}++;
                $colspan{$fsc}++;
            }
            my $name_field = $FORM{"$field\_NAME"};
            my $unit_field = $FORM{"$field\_UNIT"};
            my $type_field = $FORM{"$field\_TYPE"};
            $unit_field = ($unit_field ne "" ? " ($unit_field)" : "");
            push(@colnam2, $field) if ($showfs);
            $name_field =~ s/<su[bp]>|<\/su[bp]>|\&[^;]*;//g; # removes HTML tags or characters
            if ($type_field !~ /^(image|shapefile)/) {
                if ($type_field eq "geoloc") {
                    my @gtitles = ("latitude", "longitude", "elevation", "northern_error", "eastern_error", "elevation_error");
                    my @gunits = ("decimal degrees", "decimal degrees", "decimal degrees", "meters", "meters", "meters", "meters");
                    my $tmp = join($dlm, map { "$name_field / ".$gtitles[$_]." ($gunits[$_])" } (0..$#gtitles));
                    $csvTxt .= $dlm.$tmp;
                } elsif ($type_field eq "udate" and isok($FORM{UDATE})) {
                    $csvTxt .= $dlm.$name_field." / yce_max".$dlm.$name_field." / yce_min";
                } else {
                    $csvTxt .= $dlm.$name_field.$unit_field;
                }
            }
            # the last field in the cell will have a right delimiter
            $coldelim{$field} = ($j == $#cellfields && $i < $fscells ? 1:0);
        }
    }
}
$csvTxt .= $dlm."Comment\n";

my $dur_max = 0;

# make the data table first
for (my $j = 0; $j <= $#rows; $j++) {
    my ($id, $trash, $quality, $site, $edate, $sdate, $opers, $rem, $ts0, $user) = @{$rows[$j]}[0..$ncol];

    # makes a hash of all fields values (input and output)
    my %fields;

    # stores input db rows and comptutes the completion
    my $comp = 0;
    for (my $i = 8; $i <= $#{$rows[$j]}; $i++) {
        $fields{$rownames[$i]} = $rows[$j][$i];
        $comp += 1 if ($rownames[$i] =~ /^input/ && $rows[$j][$i] ne "");
    }

    # adds duration
    my @dur = ("0", "0");

    # get start date and end date
    my $dbh = connectDbForms($formDB);
    my $colnames = join(', ', @columns_udate);
    my $stmt = qq(SELECT $colnames FROM $table_udate WHERE id = $edate);
    my @edate_vals = $dbh->selectrow_array($stmt);
    $edate = simplify_date($edate_vals[0], $edate_vals[1]);
    $edate = $edate_vals[2] ? sprintf "[ %.2e - %.2e ]", $edate_vals[3], $edate_vals[2] : $edate;

    if ($starting_date) {
        if ($sdate ne "") {
            my $stmt = qq(SELECT $colnames FROM $table_udate WHERE id = $sdate);
            my @sdate_vals = $dbh->selectrow_array($stmt);
            $sdate = simplify_date($sdate_vals[0], $sdate_vals[1]);
            $sdate = $sdate_vals[2] ? sprintf "[ %.2e - %.2e ]", $sdate_vals[3], $sdate_vals[2] : $sdate;
            @dur = date_duration($sdate_vals[1], $sdate_vals[0], $edate_vals[1], $edate_vals[0], $datetime_format);
            $dur_max = $dur[1] if ($dur[1] > $dur_max); 
        }
    }
    $dbh->disconnect();

    #$fields{DURATION} = ($dur[0] + $dur[1]) / 2; # uses the mean of possible durations
    $fields{duration} = $dur[0];
    # fills constants
    for my $i (1..$max_consts) {
        my $i0 = sprintf("%02d", $i);
        $fields{"const$i0"} = $FORM{"CONST$i0\_VALUE"};
    }

    # stores formulas
    foreach (@formulas) {
        my ($formula, $size, @x) = extract_formula($FORM{$_."_TYPE"});
        foreach (@x) {
            my $f = lc($_);
            $formula =~ s/$_/\$fields{$f}/g;
        }

        my $res = eval($formula);
        if ($res ne "") {
            $fields{lc($_)} = $res; # hidden formula
        } else {
            $fields{lc($_)} = "NaN";
        }
    }

    $aliasSite = $Ns{$site}{ALIAS} ? $Ns{$site}{ALIAS} : $site;
    $nameSite = $Ns{$site}{NAME} ? htmlspecialchars($Ns{$site}{NAME}) : "";

    my $nameNode = htmlspecialchars(getNodeString(node=>$site,style=>'html'));
    my $normSite = "FORM.$form.$site";
    if ($normSite ne "") {
        $nodelink = "<A href=\"/cgi-bin/$NODES{CGI_SHOW}?node=$normSite\"><B>$aliasSite</B></A>";
    } else {
        $nodelink = "$aliasSite";
    }
    my @operators = split(/,/,$opers);
    my @nameOper;
    my @namOper;
    foreach (@operators) {
        push(@nameOper, "<B>$_</B>: ".join('',userName($_)));
        push(@namOper, join('',userName($_)));
    }
    my $form_url = URI->new("/cgi-bin/formGENFORM.pl");
    $form_url->query_form('form' => $form, 'id' => $id, 'return_url' => $return_url, 'action' => 'edit');
    $edit = qq(<a href="$form_url"><img src="/icons/modif.png" title="Edit..." border=0></a>);
    $delete = qq(<img src="/icons/no.png" title="Delete..." onclick="checkRemove($id)">);

    $text .= "<TR".($trash == 1 ? " class=\"inTrash\"":(isok($FORM{QUALITY_CHECK}) && !$quality ? " class=\"badQuality\"" : "")).">";
    if ($clientAuth > 1) {
        $text .= "<TH nowrap>$edit</TH>";
    }
    # completion of data
    $text .= "<TD style='background-color:color-mix(in srgb, $comp_color ".100*$comp/$max_inputs."%, white 0%)' onMouseOut=\"nd()\" onMouseOver=\"overlib('$comp/$max_inputs inputs',CAPTION,'Data completion')\"><!--".sprintf("%03d",$comp)."--></TD>";
    if ($starting_date) {
        my $dur_str = ($dur[0] ne $dur[1] ? "$dur[0] $__{'to_num'} $dur[1]" : $dur[0]);
        $text .= "<TD nowrap>$sdate</TD><TD nowrap>$edate</TD><TD class=\"tdResult\">$dur_str</TD>";
    } else {
        $text .= "<TD nowrap>$edate</TD>";
    }
    $text .= "<TD nowrap align=center onMouseOut=\"nd()\" onmouseover=\"overlib('".js($nameNode)."',CAPTION,'node $site')\">$nodelink&nbsp;</TD>\n";
    $text .= "<TD align=center onMouseOut=\"nd()\" onmouseover=\"overlib('".js(join('<br>',@nameOper))."')\">".join(', ',@operators)."</TD>\n";
    $csvTxt .= "$id".(isok($FORM{QUALITY_CHECK}) ? $dlm.$quality : "").($starting_date ? $dlm.$sdate : "").$dlm.$edate.$dlm."$site".$dlm."$aliasSite: $nameSite".$dlm.join(', ',@namOper).$dlm;
    # loop on displayed fieldsets
    for my $fs (@fieldsets) {
        my $nb_fields = $colspan{$fs};
        $text .= "<TD class='fsdelim'></TD>" if ($nb_fields > 0 && (!isok($FORM{$fs.'_TOGGLE'}) || $QryParm->{lc($fs)})); # begin of fieldset
        my ($fscells,$fsdir) = split(/[, ]/,$FORM{"$fs\_CELLS"});
        # loop on cells in the fieldset
        for (my $i = 1; $i <= $fscells; $i++) {
            my @fields;
            my $fsc = sprintf("$fs\_C%02d",$i);
            my $fsc_name = $FORM{"$fsc\_NAME"};
            # loop on fields in the cell
            foreach my $Field (split(/,/, $FORM{$fsc})) {
                my $field = lc($Field);
                my $opt = "";
                my $val = $fields{$field};
                my $hlp = "";
                # --- input type = list
                if (defined $lists{$field}) {
                    if (ref $lists{$field}{$fields{$field}}) {
                        my %v = %{$lists{$field}{$fields{$field}}}; # list is always a HoH
                        $hlp = "<B>$fields{$field}</B>: ".($v{name} ? "$v{name} ($v{value})" : $v{value});
                        $val = "<IMG src=\"$v{icon}\">" if ($v{icon});
                        $csvTxt .= $val.$dlm;
                    } else {
                        $hlp = "<I>$__{'unknown key list!'}</I>" if ($val ne "");
                        $csvTxt .= $dlm;
                    }
                    $opt = "onMouseOut=\"nd()\" onMouseOver=\"overlib('".js($hlp)."')\"";
                }
                # --- input type = formula
                if (grep(/^$field$/i, @formulas)) {
                    $opt = " class=\"tdResult\" onMouseOut=\"nd()\" onMouseOver=\"overlib('".js($fullformulas{$field})."',CAPTION,'$field')\"";
                }
                # --- input/output threshold
                if (grep(/^$Field$/, @thresh) ) {
                    my @tv = split(/[, ]/,$FORM{$Field."_THRESHOLD"});
                    if (abs($fields{$field}) >= $tv[0] && abs($fields{$field}) < $tv[1]) {
                        $opt .= " style=\"background-color:$validity[1]\"";
                    } elsif (abs($fields{$field}) >= $tv[1]) {
                        $opt .= " style=\"background-color:$validity[2]\"";
                    }
                }
                # --- input type = image
                if ($FORM{$Field."_TYPE"} =~ /^image/) {
                    my $img_id = uc($form."/record".$id."/".$Field);
                    my @listeTarget = <"$WEBOBS{ROOT_DATA}/$PATH_FORMDOCS/$img_id"/*.*> ;
                    my $pathSource = "/data/$PATH_FORMDOCS/$img_id";
                    $val = "<table>";
                    foreach my $index (0..$#listeTarget) {
                        my $olmsg = "$__{'Click to enlarge'} ".($index+1)." / ".scalar(@listeTarget);
                        my ( $name, $path, $extension ) = fileparse ( $listeTarget[$index], '\..*' );
                        my $urn = "$pathSource/$PATH_SLIDES/$name$extension.jpg";
                        my $Turn = "$pathSource/$PATH_THUMBNAILS/$name$extension.jpg";
                        if ($index % $MAX_COLS == 0) { $val .= "<tr>"; }
                        $val .= $index+1 > $MAX_IMAGES ? qq(<td style="display:none;">) : "<td>";
                        $val .= "<img height=\"$THUMB_DISPLAYED_HEIGHT\" wolbset=SLIDES index=\"$index\" wolbsrc=\"$urn\" src=\"$Turn\" onMouseOver=\"overlib('".js($olmsg)."')\"></td>";
                        if ($index % $MAX_COLS + 1 == 0) { $val .= "</tr>"; }
                    }
                    $val .= "</table>";
                    if ($#listeTarget+1 > $MAX_IMAGES) { $val .= "<br><b>... </b><i>gallery limited to ".$MAX_IMAGES." images</i>"; }
                }
                # --- input type = shapefile
                elsif ($FORM{$Field."_TYPE"} =~ /^shapefile/) {
                    my $input_id = uc($form."/record".$id)."/".$Field;
                    my $shape_path = "$WEBOBS{ROOT_DATA}/$PATH_FORMDOCS/$input_id/shape.json";
                    my $status = ( -e "$shape_path" ? "yes" : "no" );
                    $val = qq(<a href="$form_url#$field\_shape">$status</a>);
                    $opt = " onMouseOut=\"nd()\" onmouseover=\"overlib('".js($__{'Click to edit'})."')\"";
                }
                # --- input type = checkbox
                elsif ($FORM{$Field."_TYPE"} =~ /^checkbox/) {
                    if ($val ne "") {
                        $val = $fields{$field} ? "&check;" : "";
                        $opt = " onMouseOut=\"nd()\" onmouseover=\"overlib('".js($__{'checked'})."')\"";
                    }
                    $csvTxt .= "$fields{$field}".$dlm;
                }
                # --- input type = geoloc
                elsif ($FORM{$Field."_TYPE"} eq "geoloc") {
                    $val = "";
                    my $dbh = connectDbForms($formDB);
                    my @gvals = map { "" } @columns_geoloc;
                    my @gunits = ("°N", "m", "°E", "m", "m", "m");
                    if ($fields{$field}) {
                        my $colnames = join(', ', @columns_geoloc);
                        my $stmt = qq(SELECT $colnames FROM $table_geoloc WHERE id = $fields{$field});
                        @gvals = $dbh->selectrow_array($stmt);
                    }
                    $dbh->disconnect();
                    my @gdisp = map { $gvals[$_] ? sprintf("%.2f", $gvals[$_]) : "" } (0, 2, 4);
                    $val .= join("", @gdisp) ? "(" . join(", ", @gdisp) . ")" : "";
                    my @gdisp = map { $gvals[$_] ? ucfirst(@columns_geoloc[$_])." = $gvals[$_] $gunits[$_]". ($gvals[$_+1] ? " &#177; $gvals[$_+1] $gunits[$_+1]" : "") : "" } (0, 2, 4);
                    $opt = join("<br>", @gdisp);
                    $opt = " onMouseOut=\"nd()\" onmouseover=\"overlib('".js($opt)."')\"";
                    my $tmp = join("$dlm", map { $gvals[$_] } (0, 2, 4, 1, 3, 5));
                    $csvTxt .= $tmp.$dlm;
                }
                # --- input type = datetime|udate
                elsif ($FORM{$Field."_TYPE"} =~ /^(datetime|udate)$/) {
                    my $dbh = connectDbForms($formDB);
                    my @uvals = map { "" } @columns_udate;
                    if ($fields{$field}) {
                        my $colnames = join(', ', @columns_udate);
                        my $stmt = qq(SELECT $colnames FROM $table_udate WHERE id = $fields{$field});
                        @uvals = $dbh->selectrow_array($stmt);
                    }
                    $dbh->disconnect();
                    my $date = simplify_date($uvals[0], $uvals[1]);
                    $val = $uvals[2] ? sprintf "[ %.2e - %.2e ]", $uvals[3], $uvals[2] : $date;
                    $opt = $uvals[2] ? sprintf "[ %e - %e ]", $uvals[3], $uvals[2] : $date;
                    $opt = " onMouseOut=\"nd()\" onmouseover=\"overlib('".js($opt)."')\"";
                    $csvTxt .= $uvals[2] ? $uvals[2].$dlm.$uvals[3].$dlm : $date.$dlm;
                }
                # --- input type = users
                elsif ($FORM{$Field."_TYPE"} =~ /^users/) {
                    my @uid = split(/[, ]+/,$val);
                    my @uname;
                    my @unam;
                    foreach (@uid) {
                        push(@uname, "<B>$_</B>: ".join('',userName($_)));
                        push(@unam, join('',userName($_)));
                    }
                    $val = join(', ',@uid);
                    $opt = " onMouseOut=\"nd()\" onmouseover=\"overlib('".js(join('<br>',@uname))."')\"";
                    $csvTxt .= "".join(", ",@unam)."".$dlm;
                }
            
                # right border for the last field in a cell
                $opt .= ($coldelim{$Field} ? " style='border-right: 2px solid #eeeeee;'":"");

                # italics for NaN
                $val = "<I>NaN</I>" if ($val eq "NaN");
                # rounds displayed value if numeric
                if ($val ne "" && $val =~ /^[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?$/) {
                    $val = roundsd($val, $disp_sigdig);
                }
                $text .= "<TD align=center $opt>$val</TD>\n" if (!isok($FORM{$fs.'_TOGGLE'}) || $QryParm->{lc($fs)});
                if ($FORM{$Field."_TYPE"} =~ /^numeric|^formula|^$/) {
                    $csvTxt .= "$fields{$field}".$dlm;
                }
                if ($FORM{$Field."_TYPE"} =~ /^text/) {
                    $csvTxt .= "$fields{$field}".$dlm;
                }
            }
        }
    }
    $csvTxt .= $rem."\n";
    my $remTxt = "<TD></TD>";
    if ($rem ne "") {
        $rem =~ s/'/\\'/g;
        $rem =~ s/"/&quot;/g;
        $remTxt = "<TD onMouseOut=\"nd()\" onMouseOver=\"overlib('".htmlspecialchars($rem,$re)."',CAPTION,'Observations $aliasSite')\"><IMG src=\"/icons/attention.gif\" border=0></TD>";
    }
    $text .= "<TD></TD>$remTxt</TR>\n";
}

# --- makes the table header
my $ci; # column index

# first row (fieldset names)
$header = "<TR><TH rowspan=3>";
if ($clientAuth > 1) {
    my $form_url = URI->new("/cgi-bin/formGENFORM.pl");
    $form_url->query_form('form' => $form, 'site' => $QryParm->{'node'}, 'return_url' => $return_url, 'action' => 'new');
    $header .= "<A href=\"$form_url\"><IMG src=\"/icons/new.png\" border=\"0\" title=\"$__{'Enter a new record'}\"></A>";
}
$header .= "<TH rowspan=3 width='${comp_width}px' onclick=\"sortTable('t1',0)\"><IMG src='/icons/sort_both.svg'></TH>\n";
if ($starting_date) {
    $header .= "<TH colspan=3>$__{'Sampling Interval'}";
    $ci = 4;
} else {
    $header .= "<TH rowspan=3 onclick=\"sortTable('t1',1)\"><IMG src='/icons/sort_both.svg'>$__{'Sampling Date'}";
    $ci = 2;
}
$header .= " <I>(UTC".sprintf("%+03d",$FORM{TZ}).")</I></TH>\n";
$header .= "<TH rowspan=3 onclick=\"sortTable('t1',$ci)\"><IMG src='/icons/sort_both.svg'>$__{'Site'}</TH>\n";
$ci++;
$header .= "<TH rowspan=3 onclick=\"sortTable('t1',$ci)\"><IMG src='/icons/sort_both.svg'>$__{'Oper'}</TH>\n";
foreach(@colnam) {
    $header .= "<TH rowspan=3 class='fsdelim'></TH><TH colspan=$colspan{$_} rowspan=$rowspan{$_}"
            . ($rowspan{$_} > 0 ? " style='border-bottom-width: 1px';":"").">"
            .$FORM{"$_\_NAME"}."</TH>\n";
}
$header .= "<TH rowspan=3 class='fsdelim'></TH><TH rowspan=3></TH></TR>\n"; # end with comment column

# second row (fieldset cell names)
$header .= "<TR>";
if ($starting_date) {
    $header .= "<TH rowspan=2 align=left onclick=\"sortTable('t1',1)\"><IMG src='/icons/sort_both.svg'>$__{'Start'}</TH>\n";
    $header .= "<TH rowspan=2 align=left onclick=\"sortTable('t1',2)\"><IMG src='/icons/sort_both.svg'>$__{'End'}</TH>\n";
    $header .= "<TH rowspan=2 align=right onclick=\"sortTable('t1',3)\"><IMG src='/icons/sort_both.svg'>$__{'Duration'}<BR>"
        ."(".($datetime_format eq "hms" ? $__{'d:HH:MM:SS'}:($datetime_format eq "hm" ? $__{'d:HH:MM'}:$__{'days'})).")</TH>";
}
foreach(@colnam1) {
    (my $fs = $_) =~ s/_C.*$//;
    $header .= "<TH "
            .($rowspan{$fs} > 0 ? " class='fscdelim'":"")
            ." style='border-top-width: 1px; border-bottom-width: 1px; font-size: 7pt' colspan=$colspan{$_}>".$FORM{"$_\_NAME"}."</TH>\n";
}
$header .= "</TR>\n";

# third row (field names)
foreach(@colnam2) {
    $ci++;
    my $name_field = $FORM{"$_\_NAME"};
    my $unit_field = $FORM{"$_\_UNIT"};
    $unit_field = ($unit_field ne "" ? " ($unit_field)" : "");
    $header .= "<TH onclick=\"sortTable('t1',$ci)\""
            .($coldelim{$_} ? " class='fscdelim'":"")
            ."><IMG src='/icons/sort_both.svg'>".htm2frac($name_field).$unit_field."</TH>\n" if ($_ ne "");
}
$header .= "</TR>\n";

# some debug info
if ($QryParm->{'debug'}) {
    my $env = qx(env);
    $env = join(', ', map {s/^([^=]*=)/<b>$1<\/b>/g; $_;} split(/\n/, $env));
    print("<H3>Debug</H3><UL>
    <LI>env: $env</LI>
    <LI>y1 = ".$QryParm->{'y1'}.", m1 = ".$QryParm->{'m1'}.", d1 = ".$QryParm->{'d1'}."</LI>
    <LI>startDate = $startDate, endDate = $endDate, default days = $FORM{DEFAULT_DAYS}</LI>
    <LI>Conf = ".join(',',sort keys %FORM)."</LI>
    <LI>Columns = ".join(',',@rownames)."</LI>
    <LI>Inputs/outputs = ".join(',',@inputoutputs)."</LI>
    <LI>Constants = $max_consts</LI>
    <LI>Formulas = ".join(',',@formulas)."</LI>
    <LI>Fieldsets = ".join(',',@fieldsets)."</LI>
    <LI>Column names = ".join(";", map { join(",", $_) } @colnam)."</LI>
    <LI>Column names 1 = ".join(";", map { join(",", $_) } @colnam1)."</LI>
    <LI>Column names 2 = ".join(";", map { join(",", $_) } @colnam2)."</LI>
    <LI>Colspan keys = ".join(";", map { "<B>$_</B>: ".join(",", $colspan{$_}) } sort keys %colspan)."</LI>
    <LI>Filter = $filter</LI>
    <LI>Operators = ".join(",",@OpersSelList)."</LI>
    <LI>Duration max = $dur_max</LI>
    </UL>\n");
}

push(@html,"<P>$__{'Genform code'}: <B class='code'>FORM.$form</B><BR>\n");
push(@html,"$__{'Date interval'} = <B>$delay $__{'days'}.</B><BR>\n");
push(@html,"$__{'Number of records'} = <B>".($#rows+1)."</B> / $nbData.</P>\n");

# displays all lists explicitely
my $listoflist = "<BR><BR><A name=\"lists\"></A><div class=\"drawer\"><div class=\"drawerh2\" >&nbsp;<img src=\"/icons/drawer.png\" onClick=\"toggledrawer('\#listID');\">&nbsp;&nbsp;";
$listoflist .= "$__{'Lists'}\n";
$listoflist .= "</div><div id=\"listID\"><BLOCKQUOTE><div style=\"display: flex; gap: 20px; align-items: flex-start;\">";
foreach my $i (sort keys %lists) {
    my %v = %{$lists{$i}};
    my @key = keys %v;
    my $nam;
    my @key2 = keys %{$v{$key[0]}};
    my @dict = grep { $_ =~ /^INPUT/ } @key2;
    $listoflist .= "<TABLE><TH></TH><TH>".$FORM{uc($i)."_NAME"}."</TH>"
                .((grep { $_ =~ /^icon$/ } @key2) ? "<TH></TH>":"")
                .(@dict ? join ("", map { "<TH>$_</TH>" } @dict):"")
                ."</TR>\n";
    foreach (sort @key) {
        my %l = %{$v{$_}};
        my $nam = ($l{name} ? $l{name}:$l{value});
        $listoflist .= "<TR><TH>$_</TH><TD>$nam</TD>"
                    .($l{icon} ? "<TD><IMG src=\"$l{icon}\"></TD>":"")
                    .(@dict ? join ("", map { "<TD>$l{$_}</TD>" } @dict):"")
                    ."</TR>\n";
    }
    $listoflist .= "</TABLE>\n";
}
$listoflist .= "</DIV></BLOCKQUOTE>\n</div></div>";

# displays all constants explicitely
my $listofconstant = "<BR><BR><A name=\"constants\"></A><div class=\"drawer\"><div class=\"drawerh2\" >&nbsp;<img src=\"/icons/drawer.png\" onClick=\"toggledrawer('\#constantID');\">&nbsp;&nbsp;";
$listofconstant .= "$__{'Constants'}\n";
$listofconstant .= "</div><div id=\"constantID\"><UL>";
for my $i (1..$max_consts) {
    my $i0 = sprintf("%02d", $i);
    my $name = $FORM{"CONST$i0\_NAME"};
    my $unit = $FORM{"CONST$i0\_UNIT"};
    my $val = $FORM{"CONST$i0\_VALUE"};
    $listofconstant .= "<LI><I>const$i0:</I> <B>$name</B> = $val $unit</I>\n";
}
$listofconstant .= "</UL>\n</div></div>";

# displays all formulas explicitely
my $listofformula = "<BR><BR><A name=\"formulas\"></A><div class=\"drawer\"><div class=\"drawerh2\" >&nbsp;<img src=\"/icons/drawer.png\" onClick=\"toggledrawer('\#formulaID');\">&nbsp;&nbsp;";
$listofformula .= "$__{'Formulas'}\n";
$listofformula .= "</div><div id=\"formulaID\"><UL>";
foreach my $f (@formulas) {
    $f = lc($f);
    $listofformula .= "<LI><I>$f:</I> $fullformulas{$f}</LI>\n";
}
$listofformula .= "</UL>\n</div></div>";

$csvTxt =~ s/'/&#39;/g; # escapes any single quote
push(@csv,$csvTxt);

push(@html,"<TABLE class=\"trData\" width=\"100%\" id=\"t1\"><THEAD>$header</THEAD>\n"
    ."<TBODY>$text</TBODY>".($text ne "" ? "\n$header\n" : "")."</TABLE>\n$listoflist\n$listofconstant\n$listofformula");
push(@html, qq(<hr><a name="download"></a><form action="/cgi-bin/postFormData.pl?form=$form" method="post">
<input type="submit" value="$__{'Download a CSV text file of these data'}">
<input type="checkbox" name="dlm" value=";" checked>&nbsp;$__{'Use semicolon as delimiter'}
<input type="hidden" name="form" value=$form>
<input type="hidden" name="csv" value='@csv'>
<span" title="$__{'Include associated form data (files, images,...)'}"><input type="checkbox" name="all">&nbsp;$__{'Include attached data files'}</span>
</form>));

print @html;
print "<style type=\"text/css\">
    #waiting { display: none; }
</style>\n
<BR>\n</BODY>\n</HTML>\n";

__END__

=pod

=head1 AUTHOR(S)

Lucas Dassin, François Beauducel, Jérôme Touvier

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
