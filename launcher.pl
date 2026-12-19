#!/usr/bin/perl
# ---------------------------------------------------------------------------
# Soda Desktop — local service
# Lists every app installed on this Mac with live status (running, background,
# stopped, CPU, memory) and lets the dashboard launch, quit or reveal apps.
# Runs on the stock macOS Perl: nothing to install. Listens on 127.0.0.1 only;
# no data leaves this machine.
#
#   perl launcher.pl          # run the service (normally started by launchd)
#   perl launcher.pl --list   # print the app/status table and exit
# ---------------------------------------------------------------------------
use strict;
use warnings;
use IO::Socket::INET;
use IO::Select;
use JSON::PP;
use Digest::MD5 qw(md5_hex);
use Encode qw(decode_utf8);
use File::Basename qw(dirname);
use File::Path qw(make_path);
use File::Spec;
use Cwd qw(abs_path);
use POSIX qw(WNOHANG);
use Errno;

binmode(STDERR, ':encoding(UTF-8)');
binmode(STDOUT, ':encoding(UTF-8)');
$| = 1;
$SIG{PIPE} = 'IGNORE';

my $PORT  = (($ENV{SD_PORT} // '') =~ /^(\d{2,5})$/) ? $1 : 8787;
my $BIND  = '127.0.0.1';
my $HOME  = $ENV{HOME} || (getpwuid($<))[7];
my $ROOT  = dirname(abs_path($0) // File::Spec->rel2abs($0));
my $ICONS = "$HOME/Library/Caches/SodaDesktop/icons";
my $STALE = 300;    # seconds before the app list is rescanned
make_path($ICONS);

my $HAS_AI = eval { require "$ROOT/ai_backend.pl"; 1 };
warn "AI OS backend unavailable: $@\n" unless $HAS_AI;

my @SCAN_DIRS = (
    '/Applications',
    '/System/Applications',
    '/System/Applications/Utilities',
    "$HOME/Applications",
);

my $TOKEN = do {
    open(my $r, '<:raw', '/dev/urandom') or die "urandom: $!";
    read($r, my $bytes, 16);
    close $r;
    unpack('H*', $bytes);
};

my $J = JSON::PP->new->utf8->canonical;
my (@APPS, %BY_ID, $SERVER, $HOSTNAME);
my $SCANNED_AT = 0;

sub log_msg { print STDERR '[' . scalar(localtime) . '] ', @_, "\n" }
sub dec     { my $s = shift; return defined $s ? decode_utf8($s) : '' }
sub sh      { my $cmd = shift; my $o = `$cmd 2>/dev/null`; return defined $o ? $o : '' }

# --------------------------------------------------------------- plist / exec
sub xml_unescape {
    my $s = shift;
    $s =~ s/&lt;/</g;
    $s =~ s/&gt;/>/g;
    $s =~ s/&quot;/"/g;
    $s =~ s/&apos;/'/g;
    $s =~ s/&#(\d+);/$1 < 128 ? chr($1) : "&#$1;"/ge;
    $s =~ s/&amp;/&/g;
    return $s;
}

sub read_plist {
    my ($file) = @_;
    return {} unless -f $file;
    my $xml = '';
    if (open(my $fh, '-|', '/usr/bin/plutil', '-convert', 'xml1', '-o', '-', $file)) {
        local $/;
        $xml = <$fh> // '';
        close $fh;
    }
    my %h;
    while ($xml =~ m{<key>([^<]+)</key>\s*<string>([^<]*)</string>}g) {
        $h{$1} = xml_unescape($2) unless exists $h{$1};
    }
    return \%h;
}

sub run_quiet {
    my @cmd = @_;
    my $pid = fork();
    return -1 unless defined $pid;
    if ($pid == 0) {
        open(STDIN,  '<', '/dev/null');
        open(STDOUT, '>', '/dev/null');
        open(STDERR, '>', '/dev/null');
        exec { $cmd[0] } @cmd or POSIX::_exit(127);
    }
    waitpid($pid, 0);
    return $? >> 8;
}

sub spawn_bg {    # fire-and-forget; reaped in the main loop
    my @cmd = @_;
    my $pid = fork();
    return 0 unless defined $pid;
    return 1 if $pid;
    open(STDIN,  '<', '/dev/null');
    open(STDOUT, '>', '/dev/null');
    open(STDERR, '>', '/dev/null');
    exec { $cmd[0] } @cmd or POSIX::_exit(127);
}

# ------------------------------------------------------------------ app scan
sub scan_apps {
    my (%seen, @apps);
    my $add = sub {
        my ($path, $top) = @_;
        my $real = abs_path($path) // $path;
        return if $seen{$real}++;
        my $plist = "$path/Contents/Info.plist";
        my $info  = read_plist($plist);
        (my $name = $path) =~ s{^.*/}{};
        $name =~ s/\.app$//;
        push @apps, {
            id       => substr(md5_hex($real), 0, 12),
            name     => $name,
            path     => $path,
            real     => $real,
            bundleId => $info->{CFBundleIdentifier} // '',
            version  => $info->{CFBundleShortVersionString} // $info->{CFBundleVersion} // '',
            iconFile => $info->{CFBundleIconFile} // '',
            lsCat    => $info->{LSApplicationCategoryType} // '',
            updated  => (stat($plist))[9] // 0,
            location => $top =~ m{^/System} ? 'system'
                      : index($top, $HOME) == 0 ? 'user' : 'applications',
        };
    };

    for my $dir (@SCAN_DIRS) {
        opendir(my $dh, $dir) or next;
        my @entries = sort grep { !/^\./ } readdir($dh);
        closedir $dh;
        for my $f (@entries) {
            my $p = "$dir/$f";
            if ($f =~ /\.app$/) { $add->($p, $dir) if -d $p; next; }
            # one level of sub-folders (Utilities, Adobe, Setapp, Chrome Apps...)
            next if $dir =~ m{^/System} || !-d $p || -l $p;
            opendir(my $sh, $p) or next;
            my @sub = sort grep { /\.app$/ } readdir($sh);
            closedir $sh;
            for my $g (@sub) { $add->("$p/$g", $dir) if -d "$p/$g" }
        }
    }

    @APPS       = sort { lc($a->{name}) cmp lc($b->{name}) } @apps;
    %BY_ID      = map { ($_->{id} => $_) } @APPS;
    $SCANNED_AT = time;
    log_msg('scanned ', scalar(@APPS), ' apps');
}

# --------------------------------------------------------------------- icons
sub icon_source {
    my ($app) = @_;
    my $res = "$app->{path}/Contents/Resources";
    my @cand;
    if (length $app->{iconFile}) {
        my $n = $app->{iconFile};
        $n .= '.icns' unless $n =~ /\.icns$/i;
        push @cand, $n;
    }
    push @cand, qw(AppIcon.icns app.icns icon.icns Icon.icns);
    for my $c (@cand) { return "$res/$c" if -f "$res/$c" }
    if (opendir(my $dh, $res)) {
        my @i = sort grep { /\.icns$/i } readdir($dh);
        closedir $dh;
        return "$res/$i[0]" if @i;
    }
    return;
}

sub ensure_icon {
    my ($app) = @_;
    my $out  = "$ICONS/$app->{id}.png";
    my $miss = "$out.none";
    return $out if -s $out && (stat($out))[9] >= $app->{updated};
    return      if -e $miss && (stat($miss))[9] >= $app->{updated};
    if (my $src = icon_source($app)) {
        my $tmp = "$out.$$.tmp.png";
        run_quiet('/usr/bin/sips', '-s', 'format', 'png', '-Z', '128', $src, '--out', $tmp);
        if (-s $tmp) { rename($tmp, $out); unlink $miss; return $out; }
        unlink $tmp;
    }
    if (open(my $m, '>', $miss)) { close $m }
    return;
}

sub prewarm_icons {    # background child converts icons so the first load is fast
    my $pid = fork();
    return if !defined $pid || $pid;
    close($SERVER) if $SERVER;
    $0 = 'sodadesktop-icons';
    eval { ensure_icon($_) for @APPS; 1 };
    POSIX::_exit(0);
}

# ------------------------------------------------------------------- status
sub proc_stats {
    my %s;
    open(my $fh, '-|', '/bin/ps', '-ax', '-o', 'pid=', '-o', 'pcpu=', '-o', 'rss=', '-o', 'comm=')
        or return \%s;
    while (my $line = <$fh>) {
        chomp $line;
        my ($pid, $cpu, $rss, $comm) = $line =~ /^\s*(\d+)\s+([\d.,]+)\s+(\d+)\s+(.+)$/ or next;
        next unless $comm =~ m{^(/.+?\.app)/};
        my $bundle = $1;
        $cpu =~ tr/,/./;
        my $e = $s{$bundle} ||= { cpu => 0, rss => 0, procs => 0, main => 0, pid => 0 };
        $e->{cpu} += $cpu;
        $e->{rss} += $rss;
        $e->{procs}++;
        if (index($comm, "$bundle/Contents/MacOS/") == 0) {
            $e->{main} = 1;
            $e->{pid} ||= $pid;
        }
    }
    close $fh;
    return \%s;
}

sub app_status {
    my ($app, $st) = @_;
    my $e = $st->{ $app->{path} } || $st->{ $app->{real} };
    return { state => 'stopped', cpu => 0, memMB => 0, procs => 0, pid => 0 } unless $e;
    return {
        state => $e->{main} ? 'running' : 'background',
        cpu   => 0 + sprintf('%.1f', $e->{cpu}),
        memMB => int($e->{rss} / 1024),
        procs => 0 + $e->{procs},
        pid   => 0 + $e->{pid},
    };
}

sub sys_stats {
    my %r;
    $r{cpus} = (sh('/usr/sbin/sysctl -n hw.ncpu') =~ /(\d+)/)[0] || 1;
    $r{cpus} += 0;
    my @la = grep { defined } (sh('/usr/sbin/sysctl -n vm.loadavg') =~ /([\d.]+)/g)[0 .. 2];
    $r{load}     = [ map { 0 + $_ } @la ];
    $r{memTotal} = 0 + ((sh('/usr/sbin/sysctl -n hw.memsize') =~ /(\d+)/)[0] // 0);

    my $vm = sh('/usr/bin/vm_stat');
    my ($pg) = $vm =~ /page size of (\d+) bytes/;
    $pg ||= 16384;
    my %p;
    while ($vm =~ /^(?:Pages )?([^:\n]+):\s+(\d+)/mg) { $p{ lc $1 } = $2 }
    my $appmem = defined $p{'anonymous pages'}
        ? ($p{'anonymous pages'} - ($p{purgeable} // 0))
        : ($p{active} // 0);
    $r{memUsed} = ($appmem + ($p{'wired down'} // 0) + ($p{'occupied by compressor'} // 0)) * $pg;

    my ($boot) = sh('/usr/sbin/sysctl -n kern.boottime') =~ /sec = (\d+)/;
    $r{uptime} = $boot ? time - $boot : 0;

    my @df = split /\n/, sh('/bin/df -k /System/Volumes/Data');
    @df = split /\n/, sh('/bin/df -k /') if @df < 2;
    if (@df >= 2) {
        my @f = split ' ', $df[-1];
        $r{diskTotal} = ($f[1] // 0) * 1024;
        $r{diskFree}  = ($f[3] // 0) * 1024;
    }

    my $b = sh('/usr/bin/pmset -g batt');
    if ($b =~ /(\d+)%;\s*([^;]+);/) { $r{battery} = 0 + $1; $r{batteryState} = $2; }

    $HOSTNAME //= dec((sh('/usr/sbin/scutil --get ComputerName') =~ /^(.+)$/m)[0] // 'This Mac');
    $r{host} = $HOSTNAME;
    $r{now}  = time;
    return \%r;
}

sub out_app {
    my ($app, $st) = @_;
    return {
        id          => $app->{id},
        name        => dec($app->{name}),
        path        => dec($app->{path}),
        bundleId    => dec($app->{bundleId}),
        version     => dec($app->{version}),
        appCategory => dec($app->{lsCat}),
        updated     => 0 + $app->{updated},
        location    => $app->{location},
        status      => app_status($app, $st),
    };
}

sub apps_payload {
    my $st = proc_stats();
    return { apps => [ map { out_app($_, $st) } @APPS ], system => sys_stats(), scannedAt => $SCANNED_AT };
}

sub status_payload {
    my $st = proc_stats();
    my %s  = map { ($_->{id} => app_status($_, $st)) } @APPS;
    return { statuses => \%s, system => sys_stats(), scannedAt => $SCANNED_AT, count => scalar(@APPS) };
}

# ------------------------------------------------------------------ actions
sub do_action {
    my ($action, $app) = @_;
    my $name = dec($app->{name});
    if ($action eq 'launch') {
        spawn_bg('/usr/bin/open', $app->{path});
        log_msg("launch $name");
        return { ok => JSON::PP::true, message => "Opening $name" };
    }
    if ($action eq 'reveal') {
        spawn_bg('/usr/bin/open', '-R', $app->{path});
        return { ok => JSON::PP::true, message => "Showing $name in Finder" };
    }
    if ($action eq 'quit') {
        my $st = app_status($app, proc_stats());
        return { ok => JSON::PP::false, message => "$name isn't running" } if $st->{state} eq 'stopped';
        return { ok => JSON::PP::false, message => "$name only has background helpers running" }
            if $st->{state} eq 'background';
        my $bid = $app->{bundleId};
        my $script;
        if ($bid =~ /^[A-Za-z0-9.\-_]+$/) {
            $script = qq{tell application id "$bid" to quit};
        } else {
            (my $n = $app->{name}) =~ s/(["\\])/\\$1/g;
            $script = qq{tell application "$n" to quit};
        }
        spawn_bg('/usr/bin/osascript', '-e', $script);    # graceful: apps can still ask to save
        log_msg("quit $name");
        return { ok => JSON::PP::true, message => "Asked $name to quit" };
    }
    return { ok => JSON::PP::false, message => 'Unknown action' };
}

# --------------------------------------------------------------------- HTTP
sub url_decode {
    my $s = shift // '';
    $s =~ tr/+/ /;
    $s =~ s/%([0-9A-Fa-f]{2})/chr(hex $1)/ge;
    return $s;
}

sub parse_request {
    my ($bufref) = @_;
    my $end = index($$bufref, "\r\n\r\n");
    return if $end < 0;
    my ($reqline, @hl) = split /\r\n/, substr($$bufref, 0, $end);
    my ($method, $target) = split ' ', ($reqline // '');
    return { bad => 1 } unless $method && $target;
    my %h;
    for (@hl) { $h{ lc $1 } = $2 if /^([^:]+):\s*(.*)$/ }
    my $len = $h{'content-length'} // 0;
    return { bad => 1 } if $len !~ /^\d+$/ || $len > 4_000_000;
    return if length($$bufref) < $end + 4 + $len;
    my ($path, $qs) = split /\?/, $target, 2;
    my %q;
    for (split /&/, $qs // '') { my ($k, $v) = split /=/, $_, 2; $q{ url_decode($k) } = url_decode($v) }
    return { method => uc $method, path => $path, query => \%q, headers => \%h,
             body => substr($$bufref, $end + 4, $len) };
}

my %REASON = (200 => 'OK', 204 => 'No Content', 400 => 'Bad Request', 403 => 'Forbidden',
              404 => 'Not Found', 500 => 'Internal Server Error');

sub send_resp {
    my ($fh, $code, $type, $body, $opt) = @_;
    $body //= '';
    $opt  //= {};
    my $hdr = "HTTP/1.1 $code " . ($REASON{$code} // 'OK') . "\r\n"
            . "Content-Type: $type\r\n"
            . 'Content-Length: ' . length($body) . "\r\n"
            . "Connection: close\r\n"
            . 'Cache-Control: ' . ($opt->{cache} // 'no-store') . "\r\n"
            . "X-Content-Type-Options: nosniff\r\nX-Frame-Options: DENY\r\nReferrer-Policy: no-referrer\r\n";
    $hdr .= "Content-Security-Policy: default-src 'self'; img-src 'self' data: blob:; style-src 'self' 'unsafe-inline'; "
          . "script-src 'self' 'unsafe-inline'; connect-src 'self'; frame-src 'self' blob: data:; frame-ancestors 'none'\r\n" if $opt->{csp};
    my $data = "$hdr\r\n$body";
    $fh->blocking(1);
    my $off = 0;
    while ($off < length $data) {
        my $w = syswrite($fh, $data, length($data) - $off, $off);
        last unless defined $w && $w > 0;
        $off += $w;
    }
    return;
}

sub send_json { my ($fh, $code, $obj) = @_; send_resp($fh, $code, 'application/json; charset=utf-8', $J->encode($obj)) }

sub serve_index {
    my ($fh) = @_;
    open(my $ih, '<:raw', "$ROOT/index.html")
        or return send_resp($fh, 500, 'text/plain', "index.html missing in $ROOT");
    local $/;
    my $html = <$ih>;
    close $ih;
    $html =~ s/__SD_TOKEN__/$TOKEN/g;
    return send_resp($fh, 200, 'text/html; charset=utf-8', $html, { csp => 1 });
}

sub handle {
    my ($fh, $r) = @_;
    return send_resp($fh, 400, 'text/plain', 'bad request') if $r->{bad};
    # Block DNS-rebinding: only answer requests addressed to this loopback port.
    my $host = $r->{headers}{host} // '';
    return send_resp($fh, 403, 'text/plain', 'forbidden') unless $host =~ /^(?:127\.0\.0\.1|localhost):\Q$PORT\E$/;

    my ($m, $p) = @{$r}{qw(method path)};
    return serve_index($fh) if $m eq 'GET' && ($p eq '/' || $p eq '/index.html');

    if ($HAS_AI && SodaAI::handle($fh, $r, $TOKEN, $ROOT, \&send_resp, \&send_json)) {
        return;
    }

    if ($m eq 'GET' && $p eq '/api/apps') {
        scan_apps() if $r->{query}{refresh} || time - $SCANNED_AT > $STALE;
        return send_json($fh, 200, apps_payload());
    }
    return send_json($fh, 200, status_payload()) if $m eq 'GET' && $p eq '/api/status';

    if ($m eq 'GET' && $p eq '/api/icon') {
        my $app  = $BY_ID{ $r->{query}{id} // '' };
        my $file = $app ? ensure_icon($app) : undef;
        if ($file && open(my $ih, '<:raw', $file)) {
            local $/;
            my $png = <$ih>;
            close $ih;
            return send_resp($fh, 200, 'image/png', $png, { cache => 'max-age=86400' });
        }
        return send_resp($fh, 404, 'text/plain', 'no icon', { cache => 'max-age=3600' });
    }
    return send_resp($fh, 204, 'text/plain', '') if $p eq '/favicon.ico';

    if ($m eq 'POST' && $p =~ m{^/api/(launch|quit|reveal)$}) {
        my $action = $1;
        # Custom header + per-boot token: other web pages can't trigger actions.
        return send_json($fh, 403, { ok => JSON::PP::false, message => 'bad token' })
            unless ($r->{headers}{'x-sd-token'} // '') eq $TOKEN;
        my $req = eval { $J->decode($r->{body} || '{}') } || {};
        my $app = $BY_ID{ (ref $req eq 'HASH' ? $req->{id} : undef) // '' }
            or return send_json($fh, 404, { ok => JSON::PP::false, message => 'Unknown app' });
        return send_json($fh, 200, do_action($action, $app));
    }
    return send_resp($fh, 404, 'text/plain', 'not found');
}

# ---------------------------------------------------------------------- main
if (($ARGV[0] // '') eq '--list') {
    scan_apps();
    my $st = proc_stats();
    for my $app (@APPS) {
        my $s = app_status($app, $st);
        printf "%-40s %-12s %-10s %6.1f%% %7d MB  %s\n", dec($app->{name}), dec($app->{version}),
            $s->{state}, $s->{cpu}, $s->{memMB}, dec($app->{bundleId});
    }
    exit 0;
}

scan_apps();
$SERVER = IO::Socket::INET->new(
    LocalAddr => $BIND, LocalPort => $PORT, Proto => 'tcp', Listen => 64, ReuseAddr => 1,
) or die "Soda Desktop: cannot listen on $BIND:$PORT ($!)\n";
$SERVER->blocking(0);
log_msg("Soda Desktop listening on http://$BIND:$PORT/");
prewarm_icons();

my $SEL = IO::Select->new($SERVER);
my (%BUF, %BORN);

sub drop_conn {
    my ($c) = @_;
    $SEL->remove($c);
    delete $BUF{"$c"};
    delete $BORN{"$c"};
    close($c);
}

while (1) {
    for my $fh ($SEL->can_read(1)) {
        if ($fh == $SERVER) {
            while (my $c = $SERVER->accept) {
                $c->blocking(0);
                $SEL->add($c);
                $BUF{"$c"}  = '';
                $BORN{"$c"} = time;
            }
            next;
        }
        my $n = sysread($fh, my $chunk, 65536);
        if (!defined $n) {
            next if $!{EAGAIN} || $!{EWOULDBLOCK} || $!{EINTR};
            drop_conn($fh);
            next;
        }
        if ($n == 0) { drop_conn($fh); next; }
        $BUF{"$fh"} .= $chunk;
        if (my $req = parse_request(\$BUF{"$fh"})) {
            eval { handle($fh, $req); 1 } or log_msg("error: $@");
            drop_conn($fh);
        } elsif (length($BUF{"$fh"}) > 4_100_000) {
            drop_conn($fh);
        }
    }
    my $now = time;
    for my $c ($SEL->handles) {
        next if $c == $SERVER;
        drop_conn($c) if $now - ($BORN{"$c"} // $now) > 30;    # idle/preconnect sockets
    }
    1 while waitpid(-1, WNOHANG) > 0;
}
