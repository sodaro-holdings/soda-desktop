# ---------------------------------------------------------------------------
# Soda-Desktop - AI Dev Dashboard backend module
# Zero-dependency Perl 5.30 module loaded by launcher.pl.
# Provides:
#   • Hardware & dev environment diagnostics (Intel/Apple Silicon, RAM, disk, tools)
#   • Ollama local & remote management (status, pull, delete, unload to free RAM)
#   • Google AI (Gemini API) proxy & model listing (API key stored 0600 server-side)
#   • Async AI chat & web/app builder (Ollama local, Ollama remote, Gemini)
#   • Claude Notes vault (indexes ~/Documents/Claude/, flags .icloud stubs, CRUD)
#   • Local Files & Git explorer/editor (gated by loopback + X-SD-Token)
#   • Async zsh Terminal runner (with working dir, timeout, cancel)
#   • Persistent config at ~/Library/Application Support/SodaDesktop/ai-os-config.json
# ---------------------------------------------------------------------------
package SodaAI;
use strict;
use warnings;
use JSON::PP;
use Encode qw(decode encode);
use File::Basename qw(dirname basename);
use File::Path qw(make_path);
use File::Spec;
use File::Temp qw(tempfile);
use Cwd qw(abs_path);
use Digest::MD5 qw(md5_hex);
use POSIX qw(setpgid _exit);
use Time::HiRes qw(time);
use Fcntl qw(:DEFAULT);

my $HOME      = $ENV{HOME} || (getpwuid($<))[7];
my $APP_DIR   = "$HOME/Library/Application Support/SodaDesktop";
my $PROFILES_DIR = "$APP_DIR/device-configs";
my $CFG_FILE  = "$APP_DIR/ai-os-config.json";
my $CACHE_DIR = "$HOME/Library/Caches/SodaDesktop";
my $JOBS_DIR  = "$CACHE_DIR/jobs";
my $LOGS_DIR  = "$HOME/Library/Logs/SodaDesktop";
my $DOCS_DIR  = "$HOME/Documents";
my $CLAUDE_DIR = "$DOCS_DIR/Claude";
my $CUSTOM_NOTES = "$CLAUDE_DIR/AI-Dev-OS-Notes";
my $HERMES_DIR = "$HOME/.hermes";
my $CURL      = -x '/usr/bin/curl' ? '/usr/bin/curl' : 'curl';

my $J = JSON::PP->new->utf8->canonical;
my $J_PRETTY = JSON::PP->new->utf8->canonical->pretty;

my $NOTES_CACHE = [];
my $NOTES_SCANNED_AT = 0;
my $SKILLS_CACHE = [];
my $SKILLS_BY_TOOL = {};
my $SKILLS_SCANNED_AT = 0;

make_path($APP_DIR, $JOBS_DIR, $LOGS_DIR);

# ------------------------------------------------------------------ helpers
sub dec_utf8 {
    my $s = shift;
    return '' unless defined $s;
    return $s if utf8::is_utf8($s);
    return decode('UTF-8', $s, Encode::FB_DEFAULT);
}

sub read_file_raw {
    my ($path, $max_bytes) = @_;
    open(my $fh, '<:raw', $path) or return;
    local $/;
    my $data = '';
    if (defined $max_bytes) {
        read($fh, $data, $max_bytes);
    } else {
        $data = <$fh> // '';
    }
    close $fh;
    return $data;
}

sub write_file_atomic {
    my ($path, $bytes, $mode) = @_;
    my $dir = dirname($path);
    make_path($dir) unless -d $dir;
    my $tmp = "$path.$$." . int(rand(1e9)) . '.tmp';
    open(my $fh, '>:raw', $tmp) or die "Cannot write $tmp: $!\n";
    print $fh $bytes;
    close $fh or do { unlink $tmp; die "Close failed $tmp: $!\n"; };
    chmod($mode, $tmp) if defined $mode;
    rename($tmp, $path) or do { unlink $tmp; die "Rename failed $path: $!\n"; };
    return 1;
}

sub expand_path {
    my ($p) = @_;
    $p //= '';
    $p =~ s/^\s+|\s+$//g;
    return $HOME if $p eq '~';
    $p =~ s{^~/}{$HOME/};
    return File::Spec->canonpath($p);
}

sub is_under_root {
    my ($path, $root) = @_;
    my $rr = abs_path($root) // File::Spec->rel2abs($root);
    $rr =~ s{/$}{};
    my $rp = abs_path($path);
    if (!defined $rp) {
        my $abs = File::Spec->rel2abs($path);
        my $par = abs_path(dirname($abs));
        return 0 unless defined $par;
        my $base = basename($abs);
        return 0 if $base eq '..' || $base eq '.';
        $rp = File::Spec->catfile($par, $base);
    }
    return 1 if $rp eq $rr;
    return index($rp, "$rr/") == 0;
}

sub check_path_allowed {
    my ($path, $cfg, $for_write) = @_;
    my $full = expand_path($path);
    return (1, $full) if $cfg->{workspace}{allowFullMachine};
    for my $r (@{ $cfg->{workspace}{roots} || [] }) {
        return (1, $full) if is_under_root($full, expand_path($r));
    }
    return (0, "Path is outside allowed workspace roots (enable Full Local Access in Settings to allow): $full");
}

sub cmd_out {
    my @cmd = @_;
    my $pid = open(my $fh, '-|');
    return '' unless defined $pid;
    if ($pid == 0) {
        open(STDERR, '>', '/dev/null');
        exec { $cmd[0] } @cmd or _exit(127);
    }
    local $/;
    my $out = <$fh> // '';
    close $fh;
    return dec_utf8($out);
}

sub which_bin {
    my ($name) = @_;
    for my $dir (split(/:/, ($ENV{PATH} // '')), '/usr/local/bin', '/opt/homebrew/bin', '/opt/local/bin', "$HOME/.local/bin", "$HOME/.bun/bin", "$HOME/.ollama/bin", "$HOME/.hermes/bin", "$HOME/.hermes/hermes-agent/.hermes/bin", "$HOME/.hermes/venv/bin") {
        next unless length $dir;
        my $cand = "$dir/$name";
        return $cand if -x $cand && !-d $cand;
    }
    return '';
}

sub is_binary_bytes {
    my ($b) = @_;
    return 0 unless defined $b && length $b;
    my $sample = substr($b, 0, 8192);
    return 1 if index($sample, "\x00") >= 0;
    return 0;
}

sub json_true  { return JSON::PP::true; }
sub json_false { return JSON::PP::false; }

# ------------------------------------------------------------------ device profiles
sub device_match_string {
    my ($arch_in, $mem_gb_in) = @_;
    my $arch = defined $arch_in ? $arch_in : cmd_out('/usr/bin/uname', '-m');
    $arch =~ s/\s+//g;
    $arch = 'x86_64' unless length $arch;
    my $mem_gb = $mem_gb_in;
    if (!defined $mem_gb) {
        my $mem = (cmd_out('/usr/sbin/sysctl', '-n', 'hw.memsize') =~ /(\d+)/)[0] || 0;
        $mem_gb = $mem / (1024 ** 3);
    }
    my $tier = ($mem_gb >= 24) ? '32gb' : ($mem_gb >= 12) ? '16gb' : '8gb';
    return "$arch-$tier";
}

sub device_profile_path {
    my ($match) = @_;
    return '' unless defined $match && $match =~ /^[A-Za-z0-9._-]+$/;
    for my $dir ($PROFILES_DIR, "$CLAUDE_DIR/Soda Desktop/device-configs") {
        my $f = "$dir/$match.json";
        return $f if -f $f;
    }
    return '';
}

sub load_device_profile {
    my ($match) = @_;
    $match ||= device_match_string();
    my $f = device_profile_path($match);
    return unless length $f;
    my $raw = read_file_raw($f);
    my $parsed = eval { $J->decode($raw) };
    return unless ref $parsed eq 'HASH';
    $parsed->{configFile} = $f;
    $parsed->{matchString} ||= $match;
    return $parsed;
}

sub list_device_profiles {
    my %seen;
    my @list;
    for my $dir ($PROFILES_DIR, "$CLAUDE_DIR/Soda Desktop/device-configs") {
        next unless -d $dir;
        opendir(my $dh, $dir) or next;
        for my $f (sort grep { /\.json$/ } readdir($dh)) {
            (my $id = $f) =~ s/\.json$//;
            next if $seen{$id}++;
            my $p = load_device_profile($id);
            next unless $p;
            push @list, {
                matchString => $p->{matchString} // $id,
                label       => $p->{label} // $id,
                description => $p->{description} // '',
                ollamaModel => $p->{ollama}{defaultModel} // '',
                hermesModel => $p->{hermes}{model} // '',
                configFile  => $p->{configFile} // "$dir/$f",
            };
        }
        closedir $dh;
    }
    return \@list;
}

sub save_device_profile {
    my ($match, $cfg) = @_;
    return (0, 'Invalid match string') unless defined $match && $match =~ /^[A-Za-z0-9._-]+$/;
    my $existing = load_device_profile($match) || {};
    my $profile = {
        matchString     => $match,
        label           => $existing->{label} || $match,
        description     => $existing->{description} || "Saved Soda Desktop profile for $match devices.",
        matchRules      => $existing->{matchRules} || {},
        ollama          => {
            localUrl     => $cfg->{ollama}{localUrl} // 'http://127.0.0.1:11434',
            activeTarget => $cfg->{ollama}{activeTarget} // 'local',
            defaultModel => $cfg->{ollama}{defaultModel} // '',
            numCtx       => 0 + ($cfg->{ollama}{numCtx} // 4096),
            numThread    => 0 + ($cfg->{ollama}{numThread} // 4),
            keepAlive    => $cfg->{ollama}{keepAlive} // '5m',
            temperature  => 0 + ($cfg->{ollama}{temperature} // 0.4),
        },
        hermes          => {
            endpointMode    => $cfg->{hermes}{endpointMode} // 'ollama-local',
            model           => $cfg->{hermes}{model} // '',
            contextLength   => 0 + ($cfg->{hermes}{contextLength} // 16384),
            gatewayUrl      => $cfg->{hermes}{gatewayUrl} // 'http://127.0.0.1:8642',
            gatewayEnabled  => $cfg->{hermes}{gatewayEnabled} ? json_true() : json_false(),
            updateCheck     => (exists $cfg->{hermes}{updateCheck} ? ($cfg->{hermes}{updateCheck} ? json_true() : json_false()) : json_true()),
            preUpdateBackup => $cfg->{hermes}{preUpdateBackup} ? json_true() : json_false(),
        },
        preferredModels => $existing->{preferredModels} || [ grep { length $_ } ($cfg->{ollama}{defaultModel} // '') ],
        retireModels    => $existing->{retireModels} || [],
    };
    my $bytes = $J_PRETTY->encode($profile);
    my @written;
    for my $dir ($PROFILES_DIR, "$CLAUDE_DIR/Soda Desktop/device-configs") {
        next if $dir =~ /^\Q$CLAUDE_DIR\E/ && !-d "$CLAUDE_DIR/Soda Desktop";
        make_path($dir);
        my $dest = "$dir/$match.json";
        write_file_atomic($dest, $bytes, 0644);
        push @written, $dest;
    }
    return (1, \@written, $profile);
}

# ------------------------------------------------------------------ config
sub default_config {
    my $cpu = cmd_out('/usr/sbin/sysctl', '-n', 'machdep.cpu.brand_string');
    $cpu =~ s/\s+/ /g; $cpu =~ s/^\s+|\s+$//g;
    my $cores = (cmd_out('/usr/sbin/sysctl', '-n', 'hw.physicalcpu') =~ /(\d+)/)[0] || 2;
    my $mem = (cmd_out('/usr/sbin/sysctl', '-n', 'hw.memsize') =~ /(\d+)/)[0] || 0;
    my $mem_gb = $mem / (1024 ** 3);
    my $arch = cmd_out('/usr/bin/uname', '-m'); $arch =~ s/\s+//g;
    my $is_intel = ($arch eq 'x86_64') ? 1 : 0;
    my $match = device_match_string($arch, $mem_gb);
    my $prof = load_device_profile($match);
    my $rec_threads = $cores > 1 ? $cores : 2;
    my $rec_ctx = ($mem_gb >= 24) ? 16384 : ($mem_gb >= 15) ? 8192 : 2048;
    my $rec_model = ($mem_gb >= 24 && !$is_intel) ? 'qwen3.8:27b' : ($mem_gb >= 15) ? ($is_intel ? 'qwen3.5:4b' : 'qwen3.5:9b') : 'qwen2.5-coder:1.5b';

    my $base = {
        deviceMatch => $match,
        ollama => {
            localUrl     => 'http://127.0.0.1:11434',
            remoteUrl    => '',
            activeTarget => 'local',
            defaultModel => $rec_model,
            numCtx       => 0 + $rec_ctx,
            numThread    => 0 + $rec_threads,
            keepAlive    => '5m',
            temperature  => 0.4,
        },
        hermes => {
            endpointMode   => 'ollama-local',
            customBaseUrl  => '',
            model          => $rec_model,
            contextLength  => ($mem_gb >= 24) ? 32768 : ($mem_gb >= 15) ? 16384 : 4096,
            gatewayUrl     => 'http://127.0.0.1:8642',
            gatewayEnabled => json_false(),
            gatewayKey     => '',
            updateCheck    => json_true(),
            preUpdateBackup => json_false(),
        },
        gemini => {
            apiKey       => '',
            model        => 'gemini-3.5-flash-lite',
            temperature  => 0.4,
            systemPrompt => "You are the AI assistant inside Soda-Desktop - AI Dev Dashboard running on your Mac. Help with web and application development, debugging, architecture, local Ollama setup, and organizing notes. When proposing a complete file to create or update, you may wrap it in a fenced block with a filename or use:\n<<<FILE_WRITE path=\"/path/to/file\">>>\n...content...\n<<<END>>>\nWhen suggesting a shell command for the user to review and run, you may use:\n<<<SHELL>>>\ncommand here\n<<<END>>>\nBe concise, practical, and accurate.",
        },
        muse => {
            apiKey      => '',
            baseUrl     => 'https://api.meta.ai/v1',
            model       => 'muse-spark-1.3',
            temperature => 0.4,
        },
        grok => {
            apiKey      => '',
            baseUrl     => 'https://api.x.ai/v1',
            model       => 'grok-4.7',
            temperature => 0.4,
        },
        openai => {
            apiKey      => '',
            baseUrl     => 'https://api.openai.com/v1',
            model       => 'gpt-6.2-sol',
            temperature => 0.4,
        },
        deepseek => {
            apiKey      => '',
            baseUrl     => 'https://api.deepseek.com',
            model       => 'deepseek-flash',
            temperature => 0.4,
        },
        copilot => {
            apiKey      => '',
            baseUrl     => '',
            model       => '',
            temperature => 0.4,
        },
        fcc => {
            apiKey      => '',
            baseUrl     => 'http://127.0.0.1:8082/v1',
            model       => 'nvidia_nim/nvidia/nemotron-3-ultra-550b-a55b',
            temperature => 0.4,
        },
        workspace => {
            allowFullMachine => json_true(),
            roots => [ $CLAUDE_DIR, $DOCS_DIR, "$DOCS_DIR/GitHub", "$DOCS_DIR/PandaOS", "$DOCS_DIR/Websites" ],
        },
    };
    if ($prof) {
        $base->{ollama} = deep_merge($base->{ollama}, $prof->{ollama}) if ref $prof->{ollama} eq 'HASH';
        $base->{hermes} = deep_merge($base->{hermes}, $prof->{hermes}) if ref $prof->{hermes} eq 'HASH';
    }
    return $base;
}

sub deep_merge {
    my ($base, $over) = @_;
    return $base unless ref $over eq 'HASH';
    my %out = %$base;
    for my $k (keys %$over) {
        if (ref $out{$k} eq 'HASH' && ref $over->{$k} eq 'HASH') {
            $out{$k} = deep_merge($out{$k}, $over->{$k});
        } else {
            $out{$k} = $over->{$k};
        }
    }
    return \%out;
}

sub load_config {
    my $def = default_config();
    return $def unless -f $CFG_FILE;
    my $raw = read_file_raw($CFG_FILE);
    my $parsed = eval { $J->decode($raw) };
    return $def unless ref $parsed eq 'HASH';
    return deep_merge($def, $parsed);
}

sub save_config {
    my ($cfg) = @_;
    write_file_atomic($CFG_FILE, $J_PRETTY->encode($cfg), 0600);
}

# ------------------------------------------------- OpenAI-compatible provider table
sub oai_compat_info {
    my ($p) = @_;
    my %d = (
        muse     => { label => 'Meta Muse',        baseUrl => 'https://api.meta.ai/v1',    model => 'muse-spark-1.3' },
        grok     => { label => 'xAI Grok',         baseUrl => 'https://api.x.ai/v1',       model => 'grok-4.7' },
        openai   => { label => 'ChatGPT (OpenAI)', baseUrl => 'https://api.openai.com/v1', model => 'gpt-6.2-sol', noTemperature => 1 },
        deepseek => { label => 'DeepSeek',         baseUrl => 'https://api.deepseek.com',  model => 'deepseek-flash' },
        copilot  => { label => 'Copilot',          baseUrl => '',                          model => '', keyOptional => 1, azureHeader => 1 },
        fcc      => { label => 'Free Claude Code (FCC)', baseUrl => 'http://127.0.0.1:8082/v1', model => 'nvidia_nim/nvidia/nemotron-3-ultra-550b-a55b', keyOptional => 1 },
    );
    return $d{$p // ''};
}

sub oai_auth_headers {
    my ($key, $info) = @_;
    return () unless length($key // '');
    return ("Authorization: Bearer $key", ($info && $info->{azureHeader}) ? ("api-key: $key") : ());
}

sub sanitize_config_for_client {
    my ($cfg) = @_;
    my $dots = "\x{2022}\x{2022}\x{2022}\x{2022}";
    my $key = $cfg->{gemini}{apiKey} // '';
    my $hint = length($key) >= 4 ? ($dots . substr($key, -4)) : (length($key) ? $dots : '');
    my $mkey = $cfg->{muse}{apiKey} // '';
    my $mhint = length($mkey) >= 4 ? ($dots . substr($mkey, -4)) : (length($mkey) ? $dots : '');
    my $xkey = $cfg->{grok}{apiKey} // '';
    my $xhint = length($xkey) >= 4 ? ($dots . substr($xkey, -4)) : (length($xkey) ? $dots : '');
    my %ext;
    for my $pv (qw(openai deepseek copilot fcc)) {
        my $i  = oai_compat_info($pv);
        my $ek = $cfg->{$pv}{apiKey} // '';
        $ext{$pv} = {
            hasKey      => length($ek) ? json_true() : json_false(),
            keyHint     => length($ek) >= 4 ? ($dots . substr($ek, -4)) : (length($ek) ? $dots : ''),
            baseUrl     => $cfg->{$pv}{baseUrl} // $i->{baseUrl},
            model       => $cfg->{$pv}{model} // $i->{model},
            temperature => 0 + ($cfg->{$pv}{temperature} // 0.4),
            keyOptional => $i->{keyOptional} ? json_true() : json_false(),
        };
    }
    my $gwk = $cfg->{hermes}{gatewayKey} // '';
    my $gwh = length($gwk) >= 4 ? ($dots . substr($gwk, -4)) : (length($gwk) ? $dots : '');
    return {
        ollama => $cfg->{ollama},
        hermes => {
            endpointMode    => $cfg->{hermes}{endpointMode} // 'ollama-local',
            customBaseUrl   => $cfg->{hermes}{customBaseUrl} // '',
            model           => $cfg->{hermes}{model} // $cfg->{ollama}{defaultModel} // 'qwen3.5:4b',
            contextLength   => 0 + ($cfg->{hermes}{contextLength} // 16384),
            gatewayUrl      => $cfg->{hermes}{gatewayUrl} // 'http://127.0.0.1:8642',
            gatewayEnabled  => $cfg->{hermes}{gatewayEnabled} ? json_true() : json_false(),
            hasGatewayKey   => length($gwk) ? json_true() : json_false(),
            gatewayKeyHint  => $gwh,
            updateCheck     => (exists $cfg->{hermes}{updateCheck} ? ($cfg->{hermes}{updateCheck} ? json_true() : json_false()) : json_true()),
            preUpdateBackup => $cfg->{hermes}{preUpdateBackup} ? json_true() : json_false(),
        },
        gemini => {
            hasKey       => length($key) ? json_true() : json_false(),
            keyHint      => $hint,
            model        => $cfg->{gemini}{model},
            temperature  => $cfg->{gemini}{temperature},
            systemPrompt => $cfg->{gemini}{systemPrompt},
        },
        muse => {
            hasKey      => length($mkey) ? json_true() : json_false(),
            keyHint     => $mhint,
            baseUrl     => $cfg->{muse}{baseUrl} // 'https://api.meta.ai/v1',
            model       => $cfg->{muse}{model} // 'muse-spark-1.3',
            temperature => 0 + ($cfg->{muse}{temperature} // 0.4),
        },
        grok => {
            hasKey      => length($xkey) ? json_true() : json_false(),
            keyHint     => $xhint,
            baseUrl     => $cfg->{grok}{baseUrl} // 'https://api.x.ai/v1',
            model       => $cfg->{grok}{model} // 'grok-4.7',
            temperature => 0 + ($cfg->{grok}{temperature} // 0.4),
        },
        %ext,
        workspace => {
            allowFullMachine => $cfg->{workspace}{allowFullMachine} ? json_true() : json_false(),
            roots            => $cfg->{workspace}{roots},
        },
        configPath => $CFG_FILE,
        notesDir   => $CUSTOM_NOTES,
        deviceMatch => $cfg->{deviceMatch} || device_match_string(),
    };
}

# ------------------------------------------------------------------ env / hw
sub recommended_models {
    my ($mem_gb, $is_intel) = @_;
    my @m;
    if ($mem_gb >= 24 && !$is_intel) {
        push @m, (
            {
                name => 'qwen3.8:27b', size => '~18 GB', role => 'Primary local reasoning, coding & Hermes agent',
                fit  => 'Best fit', source => 'Qwen 3.8',
                note => 'Flagship local model for 32 GB Apple Silicon unified memory.',
            },
            {
                name => 'qwen3-coder:30b', size => '~18 GB', role => 'Specialized agentic coding (MoE)',
                fit  => 'Great fit', source => 'Qwen Coder',
                note => 'Fast MoE coding model for multi-file edits and tool use.',
            },
            {
                name => 'gemma4:e4b', size => '~5 GB', role => 'Fast lightweight chat & multimodal',
                fit  => 'Best speed', source => 'Google Gemma 4',
                note => 'Ultra-responsive everyday assistant leaving plenty of RAM free.',
            },
            {
                name => 'hermes3:8b', size => '~4.7 GB', role => 'Compact Hermes 3 tool-calling',
                fit  => 'Best speed', source => 'Nous Research',
                note => 'Fast Nous Research agentic model for lightweight tasks.',
            },
        );
    } elsif ($mem_gb >= 15 && $is_intel) {
        push @m, (
            {
                name => 'qwen3.5:4b', size => '~3.3 GB', role => 'Primary fast reasoning, coding & Hermes agent',
                fit  => 'Best speed', source => 'Qwen 3.5',
                note => 'Fast multimodal + tool-calling model tuned for 16 GB Intel CPU-only Macs.',
            },
            {
                name => 'gemma4:e4b', size => '~5.5 GB', role => 'Multimodal edge assistant & reasoning',
                fit  => 'Best fit', source => 'Google Gemma 4',
                note => 'Compact Gemma 4 edge model with strong instruction following and headroom.',
            },
            {
                name => 'hermes3:8b', size => '~4.7 GB', role => 'Hermes 3 agent & tool-calling',
                fit  => 'Great fit', source => 'Nous Research',
                note => 'Dedicated Nous Research tool-calling model for local Hermes workflows.',
            },
            {
                name => 'gemma4:12b', size => '~8.0 GB', role => 'Deeper offline reasoning & agentic tasks',
                fit  => 'Heavier (CPU)', source => 'Google Gemma 4',
                note => 'High-capability 12B model; close heavy apps and unload when finished on 16 GB Intel.',
            },
        );
    } elsif ($mem_gb >= 15) {
        push @m, (
            {
                name => 'qwen3.5:9b', size => '~6.6 GB', role => 'General reasoning, vision & coding',
                fit  => 'Best fit', source => 'Qwen 3.5',
                note => 'Strong all-rounder for 16 GB Apple Silicon Macs.',
            },
            {
                name => 'gemma4:e4b', size => '~5.5 GB', role => 'Fast local multimodal assistant',
                fit  => 'Great fit', source => 'Google Gemma 4',
                note => 'Compact and capable local model.',
            },
            {
                name => 'hermes3:8b', size => '~4.7 GB', role => 'Hermes 3 agent & tool-calling',
                fit  => 'Great fit', source => 'Nous Research',
                note => 'Capable local Hermes agent model.',
            },
        );
    } else {
        push @m, (
            {
                name => 'gemma3:1b', size => '~0.8 GB', role => 'Ultra-light chat & notes',
                fit  => 'Best speed', source => 'Google open model',
                note => 'Runs smoothly on 8 GB Intel CPU.',
            },
            {
                name => 'qwen2.5-coder:1.5b', size => '~1.0 GB', role => 'Local code helper',
                fit  => 'Great fit', source => 'Qwen Coder',
                note => 'Snappy inline code & script edits offline.',
            },
            {
                name => 'hermes3:3b', size => '~2.0 GB', role => 'Hermes 3 agent & tool-calling',
                fit  => $is_intel ? 'Tight / slower' : 'Great fit', source => 'Nous Research',
                note => $is_intel ? 'Best local Hermes model for 8 GB RAM; CPU-only on Intel.' : 'Capable local Hermes agent model.',
            },
        );
    }
    return \@m;
}

sub env_diagnostics {
    my $cpu = cmd_out('/usr/sbin/sysctl', '-n', 'machdep.cpu.brand_string');
    $cpu =~ s/\s+/ /g; $cpu =~ s/^\s+|\s+$//g;
    my $arch = cmd_out('/usr/bin/uname', '-m'); $arch =~ s/\s+//g;
    my $os_ver = cmd_out('/usr/bin/sw_vers', '-productVersion'); $os_ver =~ s/\s+//g;
    my $os_major = ($os_ver =~ /^(\d+)/) ? $1 + 0 : 0;
    my $cores = (cmd_out('/usr/sbin/sysctl', '-n', 'hw.physicalcpu') =~ /(\d+)/)[0] || 1;
    my $threads = (cmd_out('/usr/sbin/sysctl', '-n', 'hw.logicalcpu') =~ /(\d+)/)[0] || $cores;
    my $mem_bytes = (cmd_out('/usr/sbin/sysctl', '-n', 'hw.memsize') =~ /(\d+)/)[0] || 0;
    my $mem_gb = 0 + sprintf('%.1f', $mem_bytes / (1024 ** 3));

    my @df = split /\n/, cmd_out('/bin/df', '-k', '/System/Volumes/Data');
    @df = split /\n/, cmd_out('/bin/df', '-k', '/') if @df < 2;
    my $disk_free_gb = 0;
    if (@df >= 2) {
        my @f = split ' ', $df[-1];
        $disk_free_gb = 0 + sprintf('%.1f', (($f[3] // 0) * 1024) / (1024 ** 3));
    }

    my %tools;
    for my $t (qw(ollama hermes fcc-server python3 perl git node npm bun brew port docker gcloud gemini claude codex curl)) {
        my $path = which_bin($t);
        $tools{$t} = { installed => length($path) ? json_true() : json_false(), path => $path };
    }
    my $ollama_ver = '';
    if ($tools{ollama}{installed}) {
        $ollama_ver = cmd_out($tools{ollama}{path}, '--version');
        $ollama_ver =~ s/\s+/ /g; $ollama_ver =~ s/^\s+|\s+$//g;
    }
    my $hermes_ver = '';
    if ($tools{hermes}{installed}) {
        $hermes_ver = cmd_out($tools{hermes}{path}, '--version');
        $hermes_ver =~ s/\s+/ /g; $hermes_ver =~ s/^\s+|\s+$//g;
    }

    my $is_intel = ($arch eq 'x86_64') ? 1 : 0;
    my @warnings;
    my @tips;
    push @warnings, "macOS $os_ver detected: the Ollama GUI app requires macOS 14+ (Sonoma), so use the standalone ollama-darwin CLI binary or a Remote Ollama URL."
        if $os_major > 0 && $os_major < 14 && !$tools{ollama}{installed};
    push @warnings, "Ollama binary is not installed on this Mac yet. Install ollama-darwin CLI or connect a Remote Ollama URL."
        unless $tools{ollama}{installed};
    push @tips, "CPU-only Intel + ${mem_gb} GB RAM: stick to 1B\x{2013}3B quantized models (e.g., gemma3:1b, qwen2.5-coder:1.5b, hermes3:3b) locally, and use Google AI (Gemini) or a remote Ubuntu Ollama host for heavy builds."
        if $is_intel && $mem_gb <= 10;
    push @tips, "CPU-only Intel + ${mem_gb} GB RAM: qwen3.5:4b and gemma4:e4b run fast locally with 8K context; unload larger models (12B) when idle to free RAM, or use Remote Ollama / Gemini for heavy builds."
        if $is_intel && $mem_gb > 10 && $mem_gb < 24;
    push @tips, "Compact disk budget (${disk_free_gb} GB free): keep local model pulls around 1\x{2013}2 GB each."
        if $disk_free_gb > 0 && $disk_free_gb < 40;
    push @tips, "Running standalone Ollama CLI on macOS $os_ver (GUI app requires macOS 14+; CLI works cleanly in CPU mode)."
        if $os_major > 0 && $os_major < 14 && $tools{ollama}{installed};

    return {
        hardware => {
            cpu        => $cpu || $arch,
            arch       => $arch,
            isIntel    => $is_intel ? json_true() : json_false(),
            osVersion  => $os_ver,
            osMajor    => $os_major,
            cores      => 0 + $cores,
            threads    => 0 + $threads,
            memGB      => $mem_gb,
            diskFreeGB => $disk_free_gb,
        },
        tools             => \%tools,
        ollamaVersion     => $ollama_ver,
        hermesVersion     => $hermes_ver,
        hermesDirExists   => (-d $HERMES_DIR) ? json_true() : json_false(),
        warnings          => \@warnings,
        tips              => \@tips,
        recommendedModels => recommended_models($mem_gb, $is_intel),
        ollamaAppPresent  => (-d '/Applications/Ollama.app') ? json_true() : json_false(),
        deviceProfile     => {
            matchString       => device_match_string($arch, $mem_gb),
            matched           => load_device_profile(device_match_string($arch, $mem_gb)) || undef,
            availableProfiles => list_device_profiles(),
        },
    };
}

# ------------------------------------------------------------------ curl HTTP
sub curl_json {
    my ($opt) = @_;
    # $opt: method, url, body_ref, headers (arrayref of "K: V"), timeout
    my $method  = $opt->{method} || 'GET';
    my $url     = $opt->{url} || '';
    my $timeout = $opt->{timeout} || 10;
    my $connect_to = $opt->{connect_timeout} || ($url =~ m{^https?://(?:127\.0\.0\.1|localhost)[:/]} ? 3 : 15);
    my $retries = defined $opt->{retries} ? $opt->{retries} : ($url =~ m{^https://} ? 1 : 0);
    my $headers = $opt->{headers} || [];

    return { ok => 0, status => 0, error => 'Invalid URL' }
        unless $url =~ m{^https?://};

    my ($body_fh, $body_file);
    if (defined $opt->{body_bytes}) {
        ($body_fh, $body_file) = tempfile('sdbodyXXXXXX', DIR => $CACHE_DIR, UNLINK => 0);
        binmode($body_fh, ':raw');
        print $body_fh $opt->{body_bytes};
        close $body_fh;
        chmod(0600, $body_file);
    }

    my ($out_fh, $out_file) = tempfile('sdoutXXXXXX', DIR => $CACHE_DIR, UNLINK => 0);
    close $out_fh;

    # Pass headers via curl --config - on stdin so API keys never appear in ps argv.
    my $cfg_txt = "url = \"" . _curl_esc($url) . "\"\n"
                . "request = \"" . _curl_esc($method) . "\"\n"
                . "silent\nshow-error\n"
                . "max-time = $timeout\n"
                . "connect-timeout = $connect_to\n"
                . "output = \"" . _curl_esc($out_file) . "\"\n"
                . "write-out = \"%{http_code}\"\n";
    for my $h (@$headers) {
        $cfg_txt .= "header = \"" . _curl_esc($h) . "\"\n";
    }
    if ($body_file) {
        $cfg_txt .= "data-binary = \"@" . _curl_esc($body_file) . "\"\n";
    }

    my ($code_fh, $code_file) = tempfile('sdcodeXXXXXX', DIR => $CACHE_DIR, UNLINK => 0);
    close $code_fh;
    my ($err_fh, $err_file) = tempfile('sderrXXXXXX', DIR => $CACHE_DIR, UNLINK => 0);
    close $err_fh;
    my ($in_fh, $in_file) = tempfile('sdcfgXXXXXX', DIR => $CACHE_DIR, UNLINK => 0);
    binmode($in_fh, ':raw');
    print $in_fh encode('UTF-8', $cfg_txt);
    close $in_fh;
    chmod(0600, $in_file);

    my ($exit, $http_code, $err_txt, $raw_body) = (0, 0, '', '');
    for my $attempt (0 .. $retries) {
        my $cpid = fork();
        if (!defined $cpid) {
            unlink($_) for grep { defined } ($body_file, $out_file, $code_file, $err_file, $in_file);
            return { ok => 0, status => 0, error => 'fork failed' };
        }
        if ($cpid == 0) {
            open(STDIN,  '<', $in_file) or _exit(126);
            open(STDOUT, '>', $code_file) or _exit(126);
            open(STDERR, '>', $err_file) or _exit(126);
            exec { $CURL } $CURL, '--config', '-' or _exit(127);
        }
        waitpid($cpid, 0);
        $exit = $? >> 8;
        $http_code = (read_file_raw($code_file) // '') =~ /(\d+)/ ? $1 + 0 : 0;
        $err_txt   = dec_utf8(read_file_raw($err_file) // ''); $err_txt =~ s/^\s+|\s+$//g;
        $raw_body  = read_file_raw($out_file) // '';
        last if $exit == 0 || ($exit != 6 && $exit != 28) || $attempt >= $retries;
        select(undef, undef, undef, 1.0);
    }

    unlink($_) for grep { defined } ($body_file, $out_file, $code_file, $err_file, $in_file);

    my $json = eval { $J->decode($raw_body) };
    if ($exit != 0) {
        return { ok => 0, status => $http_code, error => ($err_txt || "curl exit $exit"), raw => dec_utf8($raw_body) };
    }
    return {
        ok     => ($http_code >= 200 && $http_code < 300) ? 1 : 0,
        status => $http_code,
        json   => $json,
        raw    => dec_utf8($raw_body),
        error  => ($http_code >= 200 && $http_code < 300) ? '' : ($json && ref $json eq 'HASH' && $json->{error} ? (ref $json->{error} eq 'HASH' ? ($json->{error}{message} // "HTTP $http_code") : $json->{error}) : "HTTP $http_code"),
    };
}

sub _curl_esc {
    my ($s) = @_;
    $s =~ s/\\/\\\\/g;
    $s =~ s/"/\\"/g;
    $s =~ s/[\r\n]+/ /g;
    return $s;
}

sub normalize_ollama_url {
    my ($u) = @_;
    $u //= '';
    $u =~ s/^\s+|\s+$//g;
    $u =~ s{/+$}{};
    # Accept URLs pasted with trailing /v1 or /api (e.g. from Hermes/OpenAI docs)
    $u =~ s{/(?:v1|api)$}{}i;
    $u =~ s{/+$}{};
    # Add http:// if user entered bare host:port like 192.168.1.50:11434
    $u = "http://$u" if length($u) && $u !~ m{^https?://}i && $u =~ m{^[A-Za-z0-9.\-:\[\]]+$};
    return '' unless $u =~ m{^https?://[A-Za-z0-9.\-:\[\]]+$};
    return $u;
}

sub normalize_http_url {
    my ($u) = @_;
    $u //= '';
    $u =~ s/^\s+|\s+$//g;
    $u =~ s{/+$}{};
    $u = "http://$u" if length($u) && $u !~ m{^https?://}i && $u =~ m{^[A-Za-z0-9.\-:\[\]]+(?:/.*)?$};
    return '' unless $u =~ m{^https?://[A-Za-z0-9.\-:\[\]/_?=&%#]+$};
    return $u;
}

sub ollama_url_for {
    my ($cfg, $target) = @_;
    $target ||= $cfg->{ollama}{activeTarget} || 'local';
    my $raw = $target eq 'remote' ? ($cfg->{ollama}{remoteUrl} // '') : ($cfg->{ollama}{localUrl} // 'http://127.0.0.1:11434');
    return normalize_ollama_url($raw);
}

# ------------------------------------------------------------------ Ollama API
sub ollama_status {
    my ($cfg, $target, $override_url) = @_;
    $target ||= $cfg->{ollama}{activeTarget} || 'local';
    my $url = defined $override_url && length($override_url)
        ? normalize_ollama_url($override_url)
        : ollama_url_for($cfg, $target);
    my $bin = which_bin('ollama');
    return {
        target        => $target,
        url           => $url,
        openAiBaseUrl => $url ? "$url/v1" : '',
        installed     => length($bin) ? json_true() : json_false(),
        binaryPath    => $bin,
        reachable     => json_false(),
        error         => $url ? 'Invalid Ollama URL (use e.g. http://127.0.0.1:11434)' : 'No URL configured for this target',
        models        => [],
        running       => [],
        version       => '',
    } unless $url;

    my $ver = curl_json({ method => 'GET', url => "$url/api/version", timeout => 3 });
    my $openai_only = 0;
    if (!$ver->{ok}) {
        # Fallback probe: check OpenAI-compatible /v1/models (e.g. remote proxy)
        my $v1 = curl_json({ method => 'GET', url => "$url/v1/models", timeout => 3 });
        if (!$v1->{ok}) {
            return {
                target        => $target,
                url           => $url,
                openAiBaseUrl => "$url/v1",
                installed     => length($bin) ? json_true() : json_false(),
                binaryPath    => $bin,
                reachable     => json_false(),
                error         => $ver->{error} || 'Ollama unreachable',
                models        => [],
                running       => [],
                version       => '',
            };
        }
        $openai_only = 1;
        my @models;
        if (ref $v1->{json} eq 'HASH' && ref $v1->{json}{data} eq 'ARRAY') {
            for my $m (@{ $v1->{json}{data} }) {
                push @models, { name => $m->{id} // '', size => 0, modifiedAt => '', family => 'openai-v1', params => '', quant => '' };
            }
        }
        return {
            target        => $target,
            url           => $url,
            openAiBaseUrl => "$url/v1",
            installed     => length($bin) ? json_true() : json_false(),
            binaryPath    => $bin,
            reachable     => json_true(),
            version       => 'openai-compat',
            models        => \@models,
            running       => [],
            error         => '',
        };
    }

    my $tags = curl_json({ method => 'GET', url => "$url/api/tags", timeout => 4 });
    my $ps   = curl_json({ method => 'GET', url => "$url/api/ps", timeout => 3 });

    my @models;
    if ($tags->{ok} && ref $tags->{json} eq 'HASH' && ref $tags->{json}{models} eq 'ARRAY') {
        for my $m (@{ $tags->{json}{models} }) {
            push @models, {
                name       => $m->{name} // '',
                size       => 0 + ($m->{size} // 0),
                modifiedAt => $m->{modified_at} // '',
                family     => ($m->{details}{family} // ''),
                params     => ($m->{details}{parameter_size} // ''),
                quant      => ($m->{details}{quantization_level} // ''),
            };
        }
    }
    my @running;
    if ($ps->{ok} && ref $ps->{json} eq 'HASH' && ref $ps->{json}{models} eq 'ARRAY') {
        for my $m (@{ $ps->{json}{models} }) {
            push @running, {
                name      => $m->{name} // '',
                size      => 0 + ($m->{size} // 0),
                sizeVram  => 0 + ($m->{size_vram} // 0),
                expiresAt => $m->{expires_at} // '',
            };
        }
    }

    return {
        target        => $target,
        url           => $url,
        openAiBaseUrl => "$url/v1",
        installed     => length($bin) ? json_true() : json_false(),
        binaryPath    => $bin,
        reachable     => json_true(),
        version       => (ref $ver->{json} eq 'HASH' ? ($ver->{json}{version} // '') : ''),
        models        => \@models,
        running       => \@running,
        error         => '',
    };
}

# ------------------------------------------------------------------ Hermes Agent
sub hermes_endpoint_for {
    my ($cfg) = @_;
    my $mode = $cfg->{hermes}{endpointMode} || 'ollama-local';
    if ($mode eq 'gemini') {
        return ('https://generativelanguage.googleapis.com/v1beta/openai', 'gemini');
    }
    if ($mode eq 'muse') {
        return (normalize_http_url($cfg->{muse}{baseUrl} // 'https://api.meta.ai/v1'), 'muse');
    }
    if ($mode eq 'grok') {
        return (normalize_http_url($cfg->{grok}{baseUrl} // 'https://api.x.ai/v1'), 'grok');
    }
    if ($mode =~ /^(?:openai|deepseek|copilot|fcc)$/) {
        my $i = oai_compat_info($mode);
        return (normalize_http_url($cfg->{$mode}{baseUrl} // $i->{baseUrl}), $mode);
    }
    if ($mode eq 'custom') {
        my $u = normalize_http_url($cfg->{hermes}{customBaseUrl} // '');
        return ($u, 'custom');
    }
    my $target = $mode eq 'ollama-remote' ? 'remote' : 'local';
    my $base = ollama_url_for($cfg, $target);
    return ($base ? "$base/v1" : '', $mode);
}

sub hermes_local_git_version {
    my $repo = "$HERMES_DIR/hermes-agent";
    return ('', '') unless -d "$repo/.git";
    my $git = which_bin('git') || '/usr/bin/git';
    return ('', '') unless -x $git;
    my $tag = cmd_out($git, '-C', $repo, 'describe', '--tags', '--abbrev=0');
    $tag =~ s/^\s+|\s+$//g;
    my $head = cmd_out($git, '-C', $repo, 'rev-parse', '--short=8', 'HEAD');
    $head =~ s/^\s+|\s+$//g;
    return ($tag, $head);
}

sub hermes_update_info {
    my ($git_tag, $git_head) = hermes_local_git_version();
    my $f = "$HERMES_DIR/.update_check";
    return { available => json_false(), behind => 0, version => $git_tag, head => $git_head, target => '' } unless -f $f;
    my $raw = read_file_raw($f);
    my $j = eval { $J->decode($raw) };
    return { available => json_false(), behind => 0, version => $git_tag, head => $git_head, target => '' } unless ref $j eq 'HASH';
    my $behind = 0 + ($j->{behind} // 0);
    return {
        available => ($behind > 0) ? json_true() : json_false(),
        behind    => $behind,
        version   => ($j->{ver} || $git_tag),
        head      => substr($j->{head} || $git_head, 0, 8),
        target    => substr($j->{target} // '', 0, 8),
        checkedAt => 0 + ($j->{ts} // 0),
    };
}

sub hermes_live_config_summary {
    my $f = "$HERMES_DIR/config.yaml";
    return {} unless -f $f;
    my $raw = dec_utf8(read_file_raw($f) // '');
    my %info;
    if ($raw =~ /^model:\s*\n((?:(?:[ \t]+[^\n]*|[ \t]*)\n?)*)/m) {
        my $blk = $1;
        $info{defaultModel} = $1 if $blk =~ /^[ \t]+default:\s*["']?([^"'\n]+?)["']?\s*$/m;
        $info{provider}     = $1 if $blk =~ /^[ \t]+provider:\s*["']?([^"'\n]+?)["']?\s*$/m;
        $info{baseUrl}      = $1 if $blk =~ /^[ \t]+base_url:\s*["']?([^"'\n]+?)["']?\s*$/m;
    }
    if ($raw =~ /^updates:\s*\n((?:(?:[ \t]+[^\n]*|[ \t]*)\n?)*)/m) {
        my $blk = $1;
        $info{updateCheck}     = ($1 eq 'true') ? json_true() : json_false() if $blk =~ /^[ \t]+check:\s*(true|false)\s*$/m;
        $info{preUpdateBackup} = ($1 =~ /^(?:true|quick|full)$/i) ? json_true() : json_false() if $blk =~ /^[ \t]+pre_update_backup:\s*(true|false|quick|full|off)\s*$/mi;
    }
    return \%info;
}

sub hermes_status {
    my ($cfg) = @_;
    my $bin = which_bin('hermes');
    my $ver = '';
    if (length $bin) {
        $ver = cmd_out($bin, '--version');
        $ver =~ s/\s+/ /g; $ver =~ s/^\s+|\s+$//g;
    }
    my ($ep_url, $mode) = hermes_endpoint_for($cfg);
    my $ep_ok = 0;
    my $ep_err = '';
    if ($mode eq 'gemini') {
        $ep_ok = length($cfg->{gemini}{apiKey} // '') ? 1 : 0;
        $ep_err = $ep_ok ? '' : 'Add your Google AI (Gemini) API key in Settings';
    } elsif ($mode eq 'muse') {
        $ep_ok = length($cfg->{muse}{apiKey} // '') ? 1 : 0;
        $ep_err = $ep_ok ? '' : 'Add your Meta Muse API key in Settings';
    } elsif ($mode eq 'grok') {
        $ep_ok = length($cfg->{grok}{apiKey} // '') ? 1 : 0;
        $ep_err = $ep_ok ? '' : 'Add your xAI Grok API key in Settings';
    } elsif ($mode =~ /^(?:openai|deepseek|copilot|fcc)$/) {
        my $i = oai_compat_info($mode);
        if (!length $ep_url) {
            $ep_ok = 0; $ep_err = "Add the $i->{label} endpoint URL in Settings";
        } else {
            $ep_ok = ($i->{keyOptional} || length($cfg->{$mode}{apiKey} // '')) ? 1 : 0;
            $ep_err = $ep_ok ? '' : "Add your $i->{label} API key in Settings";
        }
    } elsif ($mode eq 'ollama-local' || $mode eq 'ollama-remote') {
        my $target = $mode eq 'ollama-remote' ? 'remote' : 'local';
        my $st = ollama_status($cfg, $target);
        $ep_ok = $st->{reachable} ? 1 : 0;
        $ep_err = $st->{error} // '';
    } elsif ($ep_url) {
        my $r = curl_json({ method => 'GET', url => "$ep_url/models", timeout => 3 });
        $ep_ok = $r->{ok} ? 1 : 0;
        $ep_err = $r->{error} // '';
    } else {
        $ep_err = 'No custom base URL configured';
    }

    my $gw_url = normalize_http_url($cfg->{hermes}{gatewayUrl} || 'http://127.0.0.1:8642');
    my $gw_up = 0;
    if ($gw_url) {
        my $g = curl_json({ method => 'GET', url => "$gw_url/health", timeout => 2 });
        $gw_up = ($g->{status} && $g->{status} > 0 && $g->{status} < 500) ? 1 : 0;
    }

    my $cfg_exists = (-f "$HERMES_DIR/config.yaml") ? 1 : 0;
    my $env_exists = (-f "$HERMES_DIR/.env") ? 1 : 0;
    return {
        installed        => length($bin) ? json_true() : json_false(),
        binaryPath       => $bin,
        version          => $ver,
        hermesDir        => $HERMES_DIR,
        dirExists        => (-d $HERMES_DIR) ? json_true() : json_false(),
        configExists     => $cfg_exists ? json_true() : json_false(),
        envExists        => $env_exists ? json_true() : json_false(),
        endpointMode     => $mode,
        endpointUrl      => $ep_url,
        endpointOk       => $ep_ok ? json_true() : json_false(),
        endpointError    => $ep_err,
        gatewayUrl       => $gw_url,
        gatewayReachable => $gw_up ? json_true() : json_false(),
        model            => $cfg->{hermes}{model} // $cfg->{ollama}{defaultModel} // 'qwen3.5:4b',
        contextLength    => 0 + ($cfg->{hermes}{contextLength} // 16384),
        update           => hermes_update_info(),
        liveConfig       => hermes_live_config_summary(),
    };
}

sub hermes_write_config {
    my ($cfg) = @_;
    make_path($HERMES_DIR);
    my ($ep_url, $mode) = hermes_endpoint_for($cfg);
    my $model = $cfg->{hermes}{model} // $cfg->{ollama}{defaultModel} // 'qwen3.5:4b';
    my $ctx   = int($cfg->{hermes}{contextLength} // 16384);
    my $gw_en = $cfg->{hermes}{gatewayEnabled} ? 'true' : 'false';
    my $upd_chk = (exists $cfg->{hermes}{updateCheck} ? ($cfg->{hermes}{updateCheck} ? 'true' : 'false') : 'true');
    my $upd_bak = $cfg->{hermes}{preUpdateBackup} ? 'quick' : 'off';
    my $provider_name = ($mode eq 'ollama-local' || $mode eq 'ollama-remote') ? 'ollama'
                      : $mode eq 'gemini' ? 'gemini' : 'custom';
    my $ollama_ctx = int($cfg->{ollama}{numCtx} // $ctx);

    my $cfg_path = "$HERMES_DIR/config.yaml";
    if (-f $cfg_path) {
        # Preserve existing Hermes v0.21+/v1.0+ config.yaml sections; back up and patch model + updates in-place.
        my $orig = dec_utf8(read_file_raw($cfg_path) // '');
        write_file_atomic("$cfg_path.bak", encode('UTF-8', $orig), 0600);
        my $patched = $orig;
        if ($patched =~ /^model:\s*\n((?:(?:[ \t]+[^\n]*|[ \t]*)\n?)*)/m) {
            my $blk = $1;
            if ($blk =~ /^[ \t]+default:/m) { $blk =~ s/^([ \t]+default:).*$/$1 $model/m; }
            else { $blk .= "  default: $model\n"; }
            $blk =~ s/^[ \t]+name:.*\n//mg;
            if ($blk =~ /^[ \t]+provider:/m) { $blk =~ s/^([ \t]+provider:).*$/$1 $provider_name/m; }
            else { $blk .= "  provider: $provider_name\n"; }
            if (length $ep_url) {
                if ($blk =~ /^[ \t]+base_url:/m) { $blk =~ s/^([ \t]+base_url:).*$/$1 $ep_url/m; }
                else { $blk .= "  base_url: $ep_url\n"; }
            }
            if ($blk =~ /^[ \t]+context_length:/m) { $blk =~ s/^([ \t]+context_length:).*$/$1 $ctx/m; }
            else { $blk .= "  context_length: $ctx\n"; }
            if ($provider_name eq 'ollama') {
                if ($blk =~ /^[ \t]+ollama_num_ctx:/m) { $blk =~ s/^([ \t]+ollama_num_ctx:).*$/$1 $ollama_ctx/m; }
                else { $blk .= "  ollama_num_ctx: $ollama_ctx\n"; }
            }
            $patched =~ s/^model:\s*\n(?:(?:[ \t]+[^\n]*|[ \t]*)\n?)*/"model:\n$blk"/me;
        }
        if ($patched =~ /^updates:\s*\n((?:(?:[ \t]+[^\n]*|[ \t]*)\n?)*)/m) {
            my $ublk = $1;
            if ($ublk =~ /^[ \t]+check:/m) { $ublk =~ s/^([ \t]+check:).*$/$1 $upd_chk/m; }
            else { $ublk .= "  check: $upd_chk\n"; }
            if ($ublk =~ /^[ \t]+pre_update_backup:/m) { $ublk =~ s/^([ \t]+pre_update_backup:).*$/$1 $upd_bak/m; }
            else { $ublk .= "  pre_update_backup: $upd_bak\n"; }
            $patched =~ s/^updates:\s*\n(?:(?:[ \t]+[^\n]*|[ \t]*)\n?)*/"updates:\n$ublk"/me;
        } else {
            $patched .= "\nupdates:\n  backup_keep: 5\n  check: $upd_chk\n  non_interactive_local_changes: stash\n  pre_update_backup: $upd_bak\n";
        }
        write_file_atomic($cfg_path, encode('UTF-8', $patched), 0600);
    } else {
        my $yaml = <<"YAML";
# Managed by Soda-Desktop - AI Dev Dashboard
model:
  api_key: ollama
  api_mode: chat_completions
  base_url: $ep_url
  default: $model
  provider: $provider_name
  context_length: $ctx
  ollama_num_ctx: $ollama_ctx
terminal:
  backend: local
updates:
  backup_keep: 5
  check: $upd_chk
  non_interactive_local_changes: stash
  pre_update_backup: $upd_bak
YAML
        write_file_atomic($cfg_path, encode('UTF-8', $yaml), 0600);
    }

    # Update ~/.hermes/.env preserving unrelated keys (never echo secret values).
    my %env;
    my @order;
    my $env_file = "$HERMES_DIR/.env";
    if (-f $env_file) {
        my $raw = dec_utf8(read_file_raw($env_file) // '');
        for my $line (split /\r?\n/, $raw) {
            if ($line =~ /^\s*([A-Za-z_][A-Za-z0-9_]*)=(.*)$/) {
                push @order, $1 unless exists $env{$1};
                $env{$1} = $2;
            }
        }
    }
    my $set_env = sub {
        my ($k, $v) = @_;
        push @order, $k unless exists $env{$k};
        $env{$k} = $v;
    };
    $set_env->('OPENAI_BASE_URL', $ep_url) if length $ep_url;
    if ($mode eq 'gemini' && length($cfg->{gemini}{apiKey} // '')) {
        $set_env->('GEMINI_API_KEY', $cfg->{gemini}{apiKey});
        $set_env->('OPENAI_API_KEY', $cfg->{gemini}{apiKey});
    } elsif ($mode eq 'muse' && length($cfg->{muse}{apiKey} // '')) {
        $set_env->('OPENAI_API_KEY', $cfg->{muse}{apiKey});
    } elsif ($mode eq 'grok' && length($cfg->{grok}{apiKey} // '')) {
        $set_env->('XAI_API_KEY', $cfg->{grok}{apiKey});
        $set_env->('OPENAI_API_KEY', $cfg->{grok}{apiKey});
    } elsif ($mode =~ /^(?:openai|deepseek|copilot|fcc)$/ && length($cfg->{$mode}{apiKey} // '')) {
        $set_env->('DEEPSEEK_API_KEY', $cfg->{deepseek}{apiKey}) if $mode eq 'deepseek';
        $set_env->('OPENAI_API_KEY', $cfg->{$mode}{apiKey});
    } elsif ($mode eq 'copilot' || $mode eq 'fcc') {
        $set_env->('OPENAI_API_KEY', 'none');
    } elsif ($mode eq 'ollama-local' || $mode eq 'ollama-remote') {
        $set_env->('OPENAI_API_KEY', 'ollama');
    }
    $set_env->('API_SERVER_ENABLED', $gw_en);
    if (length($cfg->{hermes}{gatewayKey} // '')) {
        $set_env->('API_SERVER_KEY', $cfg->{hermes}{gatewayKey});
    }
    my $out = "# Managed by Soda-Desktop - AI Dev Dashboard (mode 0600)\n";
    for my $k (@order) {
        $out .= "$k=$env{$k}\n";
    }
    write_file_atomic($env_file, encode('UTF-8', $out), 0600);
    return ("$HERMES_DIR/config.yaml", $env_file);
}

# ------------------------------------------------------------------ Gemini API
sub gemini_list_models {
    my ($cfg) = @_;
    my $key = $cfg->{gemini}{apiKey} // '';
    return { ok => json_false(), error => 'No Google AI (Gemini) API key saved yet. Add one in Settings.', models => [] }
        unless length $key;
    my $res = curl_json({
        method  => 'GET',
        url     => 'https://generativelanguage.googleapis.com/v1beta/models?pageSize=100',
        headers => [ "x-goog-api-key: $key" ],
        timeout => 15,
    });
    return { ok => json_false(), error => $res->{error} || 'Gemini API error', models => [] }
        unless $res->{ok} && ref $res->{json} eq 'HASH';
    my @models;
    for my $m (@{ $res->{json}{models} || [] }) {
        my @methods = @{ $m->{supportedGenerationMethods} || [] };
        next unless grep { $_ eq 'generateContent' } @methods;
        (my $id = $m->{name} // '') =~ s{^models/}{};
        next unless $id =~ /gemini/i;
        push @models, {
            id          => $id,
            displayName => $m->{displayName} // $id,
            description => $m->{description} // '',
            inputLimit  => 0 + ($m->{inputTokenLimit} // 0),
            outputLimit => 0 + ($m->{outputTokenLimit} // 0),
        };
    }
    @models = sort { $b->{id} cmp $a->{id} } @models;
    return { ok => json_true(), models => \@models, error => '' };
}

# ------------------------------------------------- OpenAI-compatible (Muse/Grok)
sub openai_compat_list_models {
    my ($base_url, $key, $label, $info) = @_;
    $base_url = normalize_http_url($base_url);
    return { ok => json_false(), error => "No $label API key saved yet. Add one in Settings.", models => [] }
        unless length($key // '') || ($info && $info->{keyOptional});
    return { ok => json_false(), error => "No valid $label base URL. Set it in Settings and Save.", models => [] }
        unless length $base_url;
    my $res = curl_json({
        method  => 'GET',
        url     => "$base_url/models",
        headers => [ oai_auth_headers($key, $info) ],
        timeout => 15,
    });
    return { ok => json_false(), error => $res->{error} || "$label API error", models => [] }
        unless $res->{ok} && ref $res->{json} eq 'HASH';
    my @models;
    for my $m (@{ $res->{json}{data} || [] }) {
        next unless ref $m eq 'HASH' && length($m->{id} // '');
        push @models, {
            id          => $m->{id},
            displayName => $m->{id},
            ownedBy     => $m->{owned_by} // '',
        };
    }
    @models = sort { $a->{id} cmp $b->{id} } @models;
    return { ok => json_true(), models => \@models, error => '' };
}

# ------------------------------------------------------------------ async jobs
sub new_job_id {
    return substr(md5_hex(time() . "$$" . rand()), 0, 12);
}

sub job_file { my ($id) = @_; return "$JOBS_DIR/$id.json"; }

sub write_job {
    my ($id, $obj) = @_;
    $obj->{id} = $id;
    $obj->{updatedAt} = time();
    write_file_atomic(job_file($id), $J->encode($obj), 0600);
}

sub read_job {
    my ($id) = @_;
    return unless $id =~ /^[a-f0-9]{12}$/;
    my $f = job_file($id);
    return unless -f $f;
    my $raw = read_file_raw($f);
    return eval { $J->decode($raw) };
}

sub spawn_job {
    my ($kind, $meta, $worker_fn) = @_;
    my $id = new_job_id();
    my $started = time();
    my $base = {
        id        => $id,
        kind      => $kind,
        status    => 'running',
        startedAt => $started,
        meta      => $meta || {},
    };
    write_job($id, $base);

    my $pid = fork();
    if (!defined $pid) {
        $base->{status} = 'error';
        $base->{error}  = 'Failed to fork worker process';
        write_job($id, $base);
        return $base;
    }
    if ($pid == 0) {
        eval { setpgid(0, 0) };
        $base->{pid} = $$;
        write_job($id, $base);
        my $res = eval { $worker_fn->($id, $base) };
        my $err = $@;
        if ($err) {
            write_job($id, {
                %$base,
                status     => 'error',
                error      => dec_utf8("$err"),
                finishedAt => time(),
                durationMs => int((time() - $started) * 1000),
            });
        } elsif (ref $res eq 'HASH') {
            write_job($id, {
                %$base,
                %$res,
                status     => ($res->{status} || 'done'),
                finishedAt => time(),
                durationMs => int((time() - $started) * 1000),
            });
        }
        _exit(0);
    }
    # Child writes its own pid immediately so parent never races with a fast completion.
    return $base;
}

sub kill_job {
    my ($id) = @_;
    my $job = read_job($id);
    return { ok => json_false(), error => 'Job not found' } unless $job;
    return { ok => json_true(), message => 'Job already finished' } unless ($job->{status} // '') eq 'running';
    if (my $pid = $job->{pid}) {
        kill('TERM', -$pid);
        select(undef, undef, undef, 0.25);
        kill('KILL', -$pid) if kill(0, $pid);
    }
    $job->{status}     = 'canceled';
    $job->{error}      = 'Canceled by user';
    $job->{finishedAt} = time();
    write_job($id, $job);
    return { ok => json_true(), message => 'Job canceled' };
}

sub prune_old_jobs {
    opendir(my $dh, $JOBS_DIR) or return;
    my $now = time();
    while (my $f = readdir($dh)) {
        next unless $f =~ /^[a-f0-9]{12}\.json$/;
        my $p = "$JOBS_DIR/$f";
        unlink $p if -f $p && ($now - (stat($p))[9]) > 3600;
    }
    closedir $dh;
}

# ------------------------------------------------------------------ Claude Notes
my %NOTE_EXT = map { $_ => 1 } qw(md txt html htm json sh command pl py js css csv conf yml yaml toml log);

sub note_category {
    my ($rel) = @_;
    return 'Custom Notes'    if $rel =~ m{^AI-Dev-OS-Notes/};
    return 'Soda Desktop'    if $rel =~ m{^Soda Desktop/};
    return 'Sodaro Control'  if $rel =~ m{^Sodaro Control/};
    return 'Personal Agent'  if $rel =~ m{^Build Personal Agent Materials/};
    return 'Design'          if $rel =~ m{^Claude Design Materials/};
    return 'DNS & Security'  if $rel =~ m{^dns-review/};
    return 'Deployment'      if $rel =~ m{^deploy/|DEPLOYMENT-PROCESS|deploy\.sh|update-all-sites|run-all-sites|ftp-}i;
    return 'SEO & A11y'      if $rel =~ m{^(?:seo|accessibility)/};
    return 'Themes'          if $rel =~ m{^themes/}i;
    return 'Playbooks'       if $rel =~ m{^playbooks/}i;
    return 'General';
}

sub ensure_starter_note {
    return unless -d $CLAUDE_DIR;
    return if -d $CUSTOM_NOTES;
    make_path($CUSTOM_NOTES);
    my $starter = <<'MD';
# Soda-Desktop - AI Dev Dashboard Notes

Welcome! This folder (`~/Documents/Claude/AI-Dev-OS-Notes/`) holds custom notes created inside Soda Desktop.

## Quick Setup Checklist
- **Local LLM (Ollama):** Open the **Ollama & Models** tab to check hardware compatibility, update Ollama or pull/refresh models, or point **Remote Ollama** at an Ubuntu/LAN machine.
- **Google AI (Gemini):** Open **Settings**, paste your Gemini API key (stored locally at `~/Library/Application Support/SodaDesktop/ai-os-config.json` with `0600` permissions), and choose your preferred Gemini model.
- **Web & App Building:** Open **AI Studio**, attach any Claude note or project file, toggle **Dev Tools**, and preview generated HTML/CSS/JS live.
- **Local Machine Access:** Use **Files** and **Terminal** directly from the dashboard (loopback-only `127.0.0.1` + per-session token auth).
MD
    eval { write_file_atomic("$CUSTOM_NOTES/Welcome-AI-Dev-OS.md", encode('UTF-8', $starter), 0644); };
}

sub scan_notes {
    my ($force) = @_;
    ensure_starter_note();
    return $NOTES_CACHE if !$force && @$NOTES_CACHE && (time() - $NOTES_SCANNED_AT) < 60;
    my @notes;
    return \@notes unless -d $CLAUDE_DIR;

    my $walk;
    $walk = sub {
        my ($dir, $depth) = @_;
        return if $depth > 4;
        opendir(my $dh, $dir) or return;
        my @entries = sort readdir($dh);
        closedir $dh;
        for my $name (@entries) {
            next if $name eq '.' || $name eq '..' || $name eq '.DS_Store';
            next if $name eq 'browser-profile' || $name eq 'node_modules' || $name eq '.git' || $name eq 'backup-before-ai-os' || $name eq 'site-backups';
            my $full = "$dir/$name";
            (my $rel = $full) =~ s{^\Q$CLAUDE_DIR\E/}{};

            # Skip huge date-stamped deploy snapshot trees except direct summary files
            next if $rel =~ m{^deploy/\d{4}-\d{2}-\d{2}/};

            if (-d $full && !-l $full) {
                $walk->($full, $depth + 1);
                next;
            }
            next unless -f $full;

            # Detect iCloud evicted stubs without triggering download
            my $is_icloud = 0;
            my $display_name = $name;
            if ($name =~ /^\.(.+)\.icloud$/) {
                $is_icloud = 1;
                $display_name = $1;
            }
            my ($ext) = $display_name =~ /\.([A-Za-z0-9]+)$/;
            $ext = lc($ext // '');
            next unless $NOTE_EXT{$ext} || $display_name =~ /^(?:README|CLAUDE|AGENTS|GEMINI|Dockerfile)$/i;

            my @st = stat($full);
            next if !$is_icloud && ($st[7] // 0) > 2_000_000; # skip multi-MB blobs
            (my $display_rel = $rel) =~ s{(^|/)\.[^/]+\.icloud$}{$1$display_name};
            push @notes, {
                path      => $full,
                rel       => $display_rel,
                name      => $display_name,
                category  => note_category($display_rel),
                ext       => $ext,
                size      => 0 + ($st[7] // 0),
                mtime     => 0 + ($st[9] // 0),
                cloudOnly => $is_icloud ? json_true() : json_false(),
                editable  => (!$is_icloud && $display_rel =~ m{^AI-Dev-OS-Notes/}) ? json_true() : json_false(),
            };
        }
    };
    $walk->($CLAUDE_DIR, 0);
    @notes = sort { ($b->{mtime} <=> $a->{mtime}) || (lc($a->{rel}) cmp lc($b->{rel})) } @notes;
    $NOTES_CACHE = \@notes;
    $NOTES_SCANNED_AT = time();
    return \@notes;
}

# ------------------------------------------------------------------ AI Skills
sub skill_roots {
    return (
        { id => 'universal',   label => 'Universal (~/.agents)',     dir => "$HOME/.agents/skills" },
        { id => 'claude',      label => 'Claude (~/.claude)',        dir => "$HOME/.claude/skills" },
        { id => 'hermes',      label => 'Hermes (~/.hermes)',        dir => "$HOME/.hermes/skills" },
        { id => 'codex',       label => 'Codex (~/.codex)',          dir => "$HOME/.codex/skills" },
        { id => 'antigravity', label => 'Antigravity (~/.gemini)',   dir => "$HOME/.gemini/antigravity/skills" },
    );
}

sub is_under_skill_root {
    my ($path) = @_;
    for my $r (skill_roots()) {
        return 1 if -d $r->{dir} && is_under_root($path, $r->{dir});
    }
    return 0;
}

sub parse_skill_meta {
    my ($file, $fallback_name) = @_;
    my $raw = dec_utf8(read_file_raw($file, 1600) // '');
    my ($name, $desc) = ($fallback_name, '');
    if ($raw =~ /\A---\s*\r?\n([\s\S]*?)\r?\n---/) {
        my $fm = $1;
        $name = $1 if $fm =~ /^name:\s*["']?([^"'\r\n]+?)["']?\s*$/m;
        $desc = $1 if $fm =~ /^description:\s*["']?([^"'\r\n]+?)["']?\s*$/m;
    }
    if (!length($desc) && $raw =~ /^#\s+(.+)$/m) {
        $desc = $1;
    }
    $desc =~ s/^\s+|\s+$//g;
    $desc = substr($desc, 0, 180) if length($desc) > 180;
    return ($name, $desc);
}

sub scan_skills {
    my ($force) = @_;
    return ($SKILLS_CACHE, $SKILLS_BY_TOOL)
        if !$force && @$SKILLS_CACHE && (time() - $SKILLS_SCANNED_AT) < 120;

    my %by_real;
    my %by_tool;
    my $walk;
    $walk = sub {
        my ($tool_id, $dir, $depth) = @_;
        return if $depth > 2 || !-d $dir;
        opendir(my $dh, $dir) or return;
        my @entries = readdir($dh);
        closedir $dh;
        for my $name (@entries) {
            next if $name =~ /^\./;
            my $full = "$dir/$name";
            next unless -d $full;
            my $sf = "$full/SKILL.md";
            if (-f $sf) {
                my $real = abs_path($sf) // $sf;
                $by_tool{$tool_id}++;
                if (exists $by_real{$real}) {
                    my $tlist = $by_real{$real}{tools};
                    push @$tlist, $tool_id unless grep { $_ eq $tool_id } @$tlist;
                } else {
                    my ($sname, $sdesc) = parse_skill_meta($sf, $name);
                    my $mtime = (stat($real))[9] // 0;
                    $by_real{$real} = {
                        id          => $name,
                        name        => $sname,
                        description => $sdesc,
                        path        => $real,
                        tools       => [$tool_id],
                        mtime       => 0 + $mtime,
                    };
                }
            } elsif (!-l $full && $depth < 2) {
                $walk->($tool_id, $full, $depth + 1);
            }
        }
    };

    for my $r (skill_roots()) {
        $by_tool{$r->{id}} = 0;
        $walk->($r->{id}, $r->{dir}, 0) if -d $r->{dir};
    }

    my @skills = sort { lc($a->{name}) cmp lc($b->{name}) } values %by_real;
    $SKILLS_CACHE = \@skills;
    $SKILLS_BY_TOOL = \%by_tool;
    $SKILLS_SCANNED_AT = time();
    return ($SKILLS_CACHE, $SKILLS_BY_TOOL);
}

# ------------------------------------------------------------------ Files & Git
sub git_info {
    my ($dir) = @_;
    return { isRepo => json_false() } unless -d $dir;
    my $git = which_bin('git');
    return { isRepo => json_false() } unless $git;
    my $top = cmd_out($git, '-C', $dir, 'rev-parse', '--show-toplevel');
    $top =~ s/\s+$//;
    return { isRepo => json_false() } unless length $top;
    my $branch = cmd_out($git, '-C', $dir, 'rev-parse', '--abbrev-ref', 'HEAD');
    $branch =~ s/\s+$//;
    my $status = cmd_out($git, '-C', $dir, 'status', '-sb');
    my $log = cmd_out($git, '-C', $dir, 'log', '-n', '6', '--oneline');
    return {
        isRepo => json_true(),
        root   => $top,
        branch => $branch,
        status => $status,
        log    => $log,
    };
}

sub list_directory {
    my ($dir) = @_;
    return { ok => json_false(), error => "Directory not found: $dir" } unless -d $dir;
    opendir(my $dh, $dir) or return { ok => json_false(), error => "Cannot read directory: $!" };
    my @items;
    while (my $name = readdir($dh)) {
        next if $name eq '.' || $name eq '..';
        my $full = File::Spec->catfile($dir, $name);
        my @st = lstat($full);
        my $is_link = -l $full ? 1 : 0;
        my $is_dir  = -d $full ? 1 : 0;
        my $is_icloud = ($name =~ /^\..+\.icloud$/) ? 1 : 0;
        push @items, {
            name      => dec_utf8($name),
            path      => dec_utf8($full),
            isDir     => $is_dir ? json_true() : json_false(),
            isLink    => $is_link ? json_true() : json_false(),
            cloudOnly => $is_icloud ? json_true() : json_false(),
            size      => 0 + ($st[7] // 0),
            mtime     => 0 + ($st[9] // 0),
        };
    }
    closedir $dh;
    @items = sort { ($b->{isDir} ? 1 : 0) <=> ($a->{isDir} ? 1 : 0) || lc($a->{name}) cmp lc($b->{name}) } @items;
    my $parent = dirname($dir);
    return {
        ok      => json_true(),
        path    => dec_utf8($dir),
        parent  => ($parent ne $dir) ? dec_utf8($parent) : '',
        items   => \@items,
        git     => git_info($dir),
        bookmarks => [
            { label => 'Claude Notes', path => $CLAUDE_DIR },
            { label => 'Custom Notes', path => $CUSTOM_NOTES },
            { label => 'Documents',    path => $DOCS_DIR },
            { label => 'GitHub',       path => "$DOCS_DIR/GitHub" },
            { label => 'PandaOS',      path => "$DOCS_DIR/PandaOS" },
            { label => 'Websites',     path => "$DOCS_DIR/Websites" },
            { label => 'Soda Desktop', path => "$CLAUDE_DIR/Soda Desktop" },
            { label => 'Home',         path => $HOME },
            { label => 'Root /',       path => '/' },
        ],
    };
}

# ------------------------------------------------------------------ Router
sub serve_static {
    my ($send_resp, $fh, $root, $name, $ctype) = @_;
    my $file = "$root/$name";
    my $data = read_file_raw($file);
    return $send_resp->($fh, 404, 'text/plain', "$name not found") unless defined $data;
    return $send_resp->($fh, 200, $ctype, $data, { cache => 'no-store' });
}

sub handle {
    my ($fh, $r, $token, $root, $send_resp, $send_json) = @_;
    my ($m, $p) = @{$r}{qw(method path)};

    # Static UI assets (public loopback only)
    return serve_static($send_resp, $fh, $root, 'ai-os.css', 'text/css; charset=utf-8')
        if $m eq 'GET' && $p eq '/ai-os.css';
    return serve_static($send_resp, $fh, $root, 'ai-os.js', 'application/javascript; charset=utf-8')
        if $m eq 'GET' && $p eq '/ai-os.js';

    # Check if this request belongs to SodaAI
    return 0 unless $p =~ m{^/api/(?:ai|ollama|gemini|muse|grok|openai|deepseek|copilot|fcc|hermes|device|skills|notes|files|shell|settings|jobs)(?:/|$)};

    # Require per-boot X-SD-Token on ALL AI OS API endpoints (read & write)
    unless (($r->{headers}{'x-sd-token'} // '') eq $token) {
        $send_json->($fh, 403, { ok => json_false(), error => 'bad token' });
        return 1;
    }

    prune_old_jobs();
    my $cfg = load_config();
    my $body = {};
    if ($m eq 'POST' && length($r->{body} // '')) {
        $body = eval { $J->decode($r->{body}) } || {};
        $body = {} unless ref $body eq 'HASH';
    }

    # --- Settings ---
    if ($m eq 'GET' && $p eq '/api/settings') {
        $send_json->($fh, 200, { ok => json_true(), settings => sanitize_config_for_client($cfg) });
        return 1;
    }
    if ($m eq 'POST' && $p eq '/api/settings') {
        if (ref $body->{ollama} eq 'HASH') {
            my $o = $body->{ollama};
            if (exists $o->{localUrl}) {
                my $u = normalize_ollama_url($o->{localUrl});
                $cfg->{ollama}{localUrl} = $u if length $u;
            }
            if (exists $o->{remoteUrl}) {
                my $raw = $o->{remoteUrl} // ''; $raw =~ s/^\s+|\s+$//g;
                $cfg->{ollama}{remoteUrl} = length($raw) ? (normalize_ollama_url($raw) || $cfg->{ollama}{remoteUrl}) : '';
            }
            $cfg->{ollama}{activeTarget} = ($o->{activeTarget} // '') eq 'remote' ? 'remote' : 'local'
                if exists $o->{activeTarget};
            $cfg->{ollama}{defaultModel} = $o->{defaultModel} if defined $o->{defaultModel} && $o->{defaultModel} =~ /^[A-Za-z0-9._:\/-]+$/;
            $cfg->{ollama}{numCtx} = int($o->{numCtx}) if defined $o->{numCtx} && $o->{numCtx} =~ /^\d+$/ && $o->{numCtx} >= 256 && $o->{numCtx} <= 131072;
            $cfg->{ollama}{numThread} = int($o->{numThread}) if defined $o->{numThread} && $o->{numThread} =~ /^\d+$/ && $o->{numThread} >= 1 && $o->{numThread} <= 64;
            $cfg->{ollama}{keepAlive} = $o->{keepAlive} if defined $o->{keepAlive} && $o->{keepAlive} =~ /^[A-Za-z0-9.-]{1,12}$/;
            $cfg->{ollama}{temperature} = 0 + $o->{temperature} if defined $o->{temperature} && $o->{temperature} =~ /^\d+(?:\.\d+)?$/ && $o->{temperature} <= 2;
        }
        if (ref $body->{hermes} eq 'HASH') {
            my $h = $body->{hermes};
            $cfg->{hermes}{endpointMode} = $h->{endpointMode}
                if defined $h->{endpointMode} && $h->{endpointMode} =~ /^(?:ollama-local|ollama-remote|gemini|muse|grok|openai|deepseek|copilot|fcc|custom)$/;
            if (exists $h->{customBaseUrl}) {
                my $raw = $h->{customBaseUrl} // ''; $raw =~ s/^\s+|\s+$//g;
                $cfg->{hermes}{customBaseUrl} = length($raw) ? (normalize_http_url($raw) || $cfg->{hermes}{customBaseUrl}) : '';
            }
            $cfg->{hermes}{model} = $h->{model} if defined $h->{model} && $h->{model} =~ /^[A-Za-z0-9._:\/-]+$/;
            $cfg->{hermes}{contextLength} = int($h->{contextLength})
                if defined $h->{contextLength} && $h->{contextLength} =~ /^\d+$/ && $h->{contextLength} >= 1024 && $h->{contextLength} <= 262144;
            if (exists $h->{gatewayUrl}) {
                my $u = normalize_http_url($h->{gatewayUrl});
                $cfg->{hermes}{gatewayUrl} = $u if length $u;
            }
            $cfg->{hermes}{gatewayEnabled} = $h->{gatewayEnabled} ? json_true() : json_false()
                if exists $h->{gatewayEnabled};
            $cfg->{hermes}{updateCheck} = $h->{updateCheck} ? json_true() : json_false()
                if exists $h->{updateCheck};
            $cfg->{hermes}{preUpdateBackup} = $h->{preUpdateBackup} ? json_true() : json_false()
                if exists $h->{preUpdateBackup};
            if ($h->{clearGatewayKey}) {
                $cfg->{hermes}{gatewayKey} = '';
            } elsif (defined $h->{gatewayKey} && length($h->{gatewayKey})) {
                (my $gk = $h->{gatewayKey}) =~ s/^\s+|\s+$//g;
                $cfg->{hermes}{gatewayKey} = $gk;
            }
        }
        if (ref $body->{gemini} eq 'HASH') {
            my $g = $body->{gemini};
            if ($g->{clearKey}) {
                $cfg->{gemini}{apiKey} = '';
            } elsif (defined $g->{apiKey} && length($g->{apiKey})) {
                (my $k = $g->{apiKey}) =~ s/^\s+|\s+$//g;
                $cfg->{gemini}{apiKey} = $k;
            }
            $cfg->{gemini}{model} = $g->{model} if defined $g->{model} && $g->{model} =~ /^[A-Za-z0-9._:-]+$/;
            $cfg->{gemini}{temperature} = 0 + $g->{temperature} if defined $g->{temperature} && $g->{temperature} =~ /^\d+(?:\.\d+)?$/ && $g->{temperature} <= 2;
            $cfg->{gemini}{systemPrompt} = $g->{systemPrompt} if defined $g->{systemPrompt};
        }
        for my $prov (qw(muse grok openai deepseek copilot fcc)) {
            next unless ref $body->{$prov} eq 'HASH';
            my $pv = $body->{$prov};
            if ($pv->{clearKey}) {
                $cfg->{$prov}{apiKey} = '';
            } elsif (defined $pv->{apiKey} && length($pv->{apiKey})) {
                (my $k = $pv->{apiKey}) =~ s/^\s+|\s+$//g;
                $cfg->{$prov}{apiKey} = $k;
            }
            if (exists $pv->{baseUrl}) {
                my $u = normalize_http_url($pv->{baseUrl});
                $cfg->{$prov}{baseUrl} = $u if length $u;
            }
            $cfg->{$prov}{model} = $pv->{model} if defined $pv->{model} && $pv->{model} =~ /^[A-Za-z0-9._:\/-]+$/;
            $cfg->{$prov}{temperature} = 0 + $pv->{temperature} if defined $pv->{temperature} && $pv->{temperature} =~ /^\d+(?:\.\d+)?$/ && $pv->{temperature} <= 2;
        }
        if (ref $body->{workspace} eq 'HASH') {
            my $w = $body->{workspace};
            $cfg->{workspace}{allowFullMachine} = $w->{allowFullMachine} ? json_true() : json_false()
                if exists $w->{allowFullMachine};
            if (ref $w->{roots} eq 'ARRAY') {
                my @clean = grep { length $_ } map { expand_path($_) } @{ $w->{roots} };
                $cfg->{workspace}{roots} = \@clean if @clean;
            }
        }
        save_config($cfg);
        $send_json->($fh, 200, { ok => json_true(), settings => sanitize_config_for_client($cfg), message => 'Settings saved' });
        return 1;
    }

    # --- Env Diagnostics ---
    if ($m eq 'GET' && $p eq '/api/ai/env') {
        $send_json->($fh, 200, { ok => json_true(), %{ env_diagnostics() } });
        return 1;
    }

    # --- Device Profiles (per-device-class configs) ---
    if ($m eq 'GET' && $p eq '/api/device/profiles') {
        my $match = device_match_string();
        $send_json->($fh, 200, {
            ok          => json_true(),
            matchString => $match,
            matched     => load_device_profile($match) || undef,
            profiles    => list_device_profiles(),
        });
        return 1;
    }
    if ($m eq 'POST' && $p eq '/api/device/apply-profile') {
        my $match = ($body->{matchString} // '') || device_match_string();
        my $prof = load_device_profile($match);
        unless ($prof) {
            $send_json->($fh, 404, { ok => json_false(), error => "No device profile found for '$match'" });
            return 1;
        }
        $cfg->{deviceMatch} = $prof->{matchString} || $match;
        $cfg->{ollama} = deep_merge($cfg->{ollama}, $prof->{ollama}) if ref $prof->{ollama} eq 'HASH';
        $cfg->{hermes} = deep_merge($cfg->{hermes}, $prof->{hermes}) if ref $prof->{hermes} eq 'HASH';
        save_config($cfg);
        my @written;
        if ($body->{writeHermes}) {
            @written = eval { hermes_write_config($cfg) };
        }
        $send_json->($fh, 200, {
            ok          => json_true(),
            matchString => $cfg->{deviceMatch},
            settings    => sanitize_config_for_client($cfg),
            written     => \@written,
            message     => "Applied device profile $cfg->{deviceMatch}",
        });
        return 1;
    }
    if ($m eq 'POST' && $p eq '/api/device/save-profile') {
        my $match = ($body->{matchString} // '') || device_match_string();
        my ($ok, $res, $prof) = save_device_profile($match, $cfg);
        unless ($ok) {
            $send_json->($fh, 400, { ok => json_false(), error => $res });
            return 1;
        }
        $send_json->($fh, 200, {
            ok          => json_true(),
            matchString => $match,
            written     => $res,
            profile     => $prof,
            message     => "Saved device profile $match",
        });
        return 1;
    }

    # --- Ollama ---
    if ($m eq 'GET' && $p eq '/api/ollama/status') {
        my $target = $r->{query}{target} || $cfg->{ollama}{activeTarget} || 'local';
        my $ovr = $r->{query}{url};
        $send_json->($fh, 200, ollama_status($cfg, $target, $ovr));
        return 1;
    }
    if ($m eq 'POST' && $p eq '/api/ollama/probe') {
        my $target = $body->{target} || $cfg->{ollama}{activeTarget} || 'local';
        my $url = $body->{url};
        $send_json->($fh, 200, ollama_status($cfg, $target, $url));
        return 1;
    }
    if ($m eq 'POST' && $p eq '/api/ollama/start') {
        my $bin = which_bin('ollama');
        if (-d '/Applications/Ollama.app') {
            if (fork() == 0) {
                open(STDIN, '<', '/dev/null'); open(STDOUT, '>', '/dev/null'); open(STDERR, '>', '/dev/null');
                exec('/usr/bin/open', '/Applications/Ollama.app') or _exit(127);
            }
            $send_json->($fh, 200, { ok => json_true(), message => 'Launching Ollama.app…' });
            return 1;
        }
        unless (length $bin) {
            $send_json->($fh, 200, { ok => json_false(), message => 'Ollama is not installed on this Mac yet. See macOS 13 / Ubuntu install options below.' });
            return 1;
        }
        my $log = "$LOGS_DIR/ollama.log";
        if (fork() == 0) {
            eval { setpgid(0, 0) };
            $ENV{OLLAMA_HOST} = '127.0.0.1:11434';
            $ENV{OLLAMA_NUM_PARALLEL} = '1';
            $ENV{OLLAMA_MAX_LOADED_MODELS} = '1';
            open(STDIN, '<', '/dev/null');
            open(STDOUT, '>>', $log);
            open(STDERR, '>&', \*STDOUT);
            exec { $bin } $bin, 'serve' or _exit(127);
        }
        $send_json->($fh, 200, { ok => json_true(), message => "Started ollama serve (logs: $log)" });
        return 1;
    }
    if ($m eq 'POST' && $p eq '/api/ollama/stop') {
        system('/usr/bin/pkill', '-x', 'ollama');
        $send_json->($fh, 200, { ok => json_true(), message => 'Sent stop signal to local ollama process' });
        return 1;
    }
    if ($m eq 'GET' && $p eq '/api/ollama/update-check') {
        my $bin = which_bin('ollama');
        my $local_ver = '';
        if (length $bin) {
            my $out = cmd_out($bin, '--version');
            $local_ver = $1 if $out =~ /(\d+\.\d+\.\d+)/;
        }
        my $rel = curl_json({
            method  => 'GET',
            url     => 'https://api.github.com/repos/ollama/ollama/releases/latest',
            headers => ['User-Agent: SodaDesktop', 'Accept: application/vnd.github+json'],
            timeout => 8,
        });
        my $latest = '';
        my $url = 'https://ollama.com/download/mac';
        if ($rel->{ok} && ref $rel->{json} eq 'HASH') {
            ($latest = $rel->{json}{tag_name} // '') =~ s/^v//;
            $url = $rel->{json}{html_url} || $url;
        }
        my $cached_zip = '';
        for my $z (sort { (stat($b))[9] <=> (stat($a))[9] } glob("$HOME/Library/Caches/ollama/updates/*/Ollama-darwin.zip")) {
            if (-f $z && -s $z) { $cached_zip = $z; last; }
        }
        my $has_upd = (length($local_ver) && length($latest) && $local_ver ne $latest) ? 1 : 0;
        $send_json->($fh, 200, {
            ok              => json_true(),
            localVersion    => $local_ver,
            latestVersion   => $latest,
            updateAvailable => $has_upd ? json_true() : json_false(),
            releaseUrl      => $url,
            ollamaApp       => (-d '/Applications/Ollama.app') ? json_true() : json_false(),
            cachedUpdate    => length($cached_zip) ? json_true() : json_false(),
            error           => $rel->{ok} ? '' : ($rel->{error} || 'Could not check GitHub releases'),
        });
        return 1;
    }
    if ($m eq 'POST' && $p eq '/api/ollama/update') {
        my $brew = which_bin('brew');
        my $job = spawn_job('ollama_update', {}, sub {
            my ($ofh, $ofile) = tempfile('sdolupXXXXXX', DIR => $CACHE_DIR, UNLINK => 0);
            close $ofh;
            my $cmd = '';
            if (length $brew && cmd_out($brew, 'list', '--cask', 'ollama') =~ /ollama/i) {
                $cmd = "$brew upgrade --cask ollama";
            } elsif (length $brew && cmd_out($brew, 'list', '--formula', 'ollama') =~ /ollama/i) {
                $cmd = "$brew upgrade ollama";
            } elsif (-d '/Applications/Ollama.app') {
                $cmd = <<'SH';
set -euo pipefail
CUR=$(/usr/local/bin/ollama --version 2>/dev/null | sed -nE 's/.*([0-9]+\.[0-9]+\.[0-9]+).*/\1/p' | head -n1 || true)
TAG=$(curl -fsSL -H "User-Agent: SodaDesktop" https://api.github.com/repos/ollama/ollama/releases/latest | sed -nE 's/.*"tag_name":[[:space:]]*"([^"]+)".*/\1/p' | head -n1)
VER="${TAG#v}"
echo "Current Ollama: ${CUR:-unknown} | Latest: ${VER:-unknown}"
if [ -n "$CUR" ] && [ -n "$VER" ] && [ "$CUR" = "$VER" ]; then
  echo "Ollama v$CUR is already up to date."
  exit 0
fi
ZIP=""
for Z in "$HOME"/Library/Caches/ollama/updates/*/Ollama-darwin.zip; do
  [ -f "$Z" ] || continue
  ZVER=$(unzip -p "$Z" Ollama.app/Contents/Info.plist 2>/dev/null | plutil -p - 2>/dev/null | sed -nE 's/.*"CFBundleShortVersionString" => "([^"]+)".*/\1/p' | head -n1 || true)
  if [ -n "$ZVER" ] && [ "$ZVER" = "$VER" ]; then ZIP="$Z"; break; fi
done
TMP=$(mktemp -d /tmp/sd-ollama-upd.XXXXXX)
trap 'rm -rf "$TMP"' EXIT
if [ -z "$ZIP" ]; then
  [ -n "$TAG" ] || { echo "Could not resolve latest Ollama release tag"; exit 1; }
  ZIP="$TMP/Ollama-darwin.zip"
  echo "Downloading Ollama $TAG..."
  curl -fL "https://github.com/ollama/ollama/releases/download/${TAG}/Ollama-darwin.zip" -o "$ZIP"
else
  echo "Using cached Ollama bundle: $ZIP"
fi
ditto -xk "$ZIP" "$TMP"
[ -d "$TMP/Ollama.app" ] || { echo "Ollama.app not found in archive"; exit 1; }
osascript -e 'tell application "Ollama" to quit' >/dev/null 2>&1 || true
sleep 2
pkill -x ollama >/dev/null 2>&1 || true
mv /Applications/Ollama.app "$TMP/Ollama.prev.app"
mv "$TMP/Ollama.app" /Applications/Ollama.app
open -a /Applications/Ollama.app
sleep 3
/usr/local/bin/ollama --version
SH
            } else {
                $cmd = 'curl -fsSL https://ollama.com/install.sh | sh';
            }
            my $spid = fork();
            if (!defined $spid) { unlink $ofile; return { status => 'error', error => 'fork failed' }; }
            if ($spid == 0) {
                eval { setpgid(0, 0) };
                open(STDIN, '<', '/dev/null');
                open(STDOUT, '>', $ofile);
                open(STDERR, '>&', \*STDOUT);
                exec('/bin/zsh', '-lc', $cmd) or _exit(127);
            }
            waitpid($spid, 0);
            my $exit = $? >> 8;
            my $out = read_file_raw($ofile, 262_144) // '';
            unlink $ofile;
            return { status => ($exit == 0 ? 'done' : 'error'), exitCode => 0 + $exit, output => dec_utf8($out), error => ($exit == 0 ? '' : "Exit $exit") };
        });
        $send_json->($fh, 200, { ok => json_true(), job => $job });
        return 1;
    }

    # --- Hermes Agent ---
    if ($m eq 'GET' && $p eq '/api/hermes/status') {
        $send_json->($fh, 200, { ok => json_true(), %{ hermes_status($cfg) } });
        return 1;
    }
    if ($m eq 'POST' && $p eq '/api/hermes/configure') {
        $cfg->{hermes}{endpointMode} = $body->{endpointMode}
            if defined $body->{endpointMode} && $body->{endpointMode} =~ /^(?:ollama-local|ollama-remote|gemini|muse|grok|openai|deepseek|copilot|fcc|custom)$/;
        if (exists $body->{customBaseUrl}) {
            my $raw = $body->{customBaseUrl} // ''; $raw =~ s/^\s+|\s+$//g;
            $cfg->{hermes}{customBaseUrl} = length($raw) ? (normalize_http_url($raw) || $cfg->{hermes}{customBaseUrl}) : '';
        }
        $cfg->{hermes}{model} = $body->{model} if defined $body->{model} && $body->{model} =~ /^[A-Za-z0-9._:\/-]+$/;
        $cfg->{hermes}{contextLength} = int($body->{contextLength})
            if defined $body->{contextLength} && $body->{contextLength} =~ /^\d+$/ && $body->{contextLength} >= 1024 && $body->{contextLength} <= 262144;
        if (exists $body->{gatewayUrl}) {
            my $u = normalize_http_url($body->{gatewayUrl});
            $cfg->{hermes}{gatewayUrl} = $u if length $u;
        }
        $cfg->{hermes}{gatewayEnabled} = $body->{gatewayEnabled} ? json_true() : json_false()
            if exists $body->{gatewayEnabled};
        $cfg->{hermes}{updateCheck} = $body->{updateCheck} ? json_true() : json_false()
            if exists $body->{updateCheck};
        $cfg->{hermes}{preUpdateBackup} = $body->{preUpdateBackup} ? json_true() : json_false()
            if exists $body->{preUpdateBackup};
        if ($body->{clearGatewayKey}) {
            $cfg->{hermes}{gatewayKey} = '';
        } elsif (defined $body->{gatewayKey} && length($body->{gatewayKey})) {
            (my $gk = $body->{gatewayKey}) =~ s/^\s+|\s+$//g;
            $cfg->{hermes}{gatewayKey} = $gk;
        }
        save_config($cfg);
        my @written;
        if ($body->{writeFiles}) {
            @written = eval { hermes_write_config($cfg) };
            if ($@) {
                $send_json->($fh, 500, { ok => json_false(), error => "Failed to write ~/.hermes config: $@" });
                return 1;
            }
        }
        $send_json->($fh, 200, {
            ok       => json_true(),
            settings => sanitize_config_for_client($cfg),
            hermes   => hermes_status($cfg),
            written  => \@written,
            message  => @written ? 'Saved & wrote ~/.hermes/config.yaml + .env' : 'Hermes settings saved',
        });
        return 1;
    }
    if ($m eq 'POST' && $p eq '/api/hermes/gateway/start') {
        my $bin = which_bin('hermes');
        unless (length $bin) {
            $send_json->($fh, 200, { ok => json_false(), message => 'Hermes CLI is not installed yet. Use the Install button on the Hermes tab.' });
            return 1;
        }
        my $log = "$LOGS_DIR/hermes-gateway.log";
        if (fork() == 0) {
            eval { setpgid(0, 0) };
            $ENV{HERMES_DISABLE_LAZY_INSTALLS} = '1';
            $ENV{API_SERVER_ENABLED} = 'true';
            $ENV{API_SERVER_KEY} = $cfg->{hermes}{gatewayKey} if length($cfg->{hermes}{gatewayKey} // '');
            open(STDIN, '<', '/dev/null');
            open(STDOUT, '>>', $log);
            open(STDERR, '>&', \*STDOUT);
            # Do not pass --listen 8642 here: API_SERVER_ENABLED binds 127.0.0.1:8642 itself
            exec { $bin } $bin, 'gateway', 'run', '--replace', '--accept-hooks' or _exit(127);
        }
        $send_json->($fh, 200, { ok => json_true(), message => "Starting Hermes gateway (logs: $log)" });
        return 1;
    }
    if ($m eq 'POST' && $p eq '/api/hermes/gateway/stop') {
        system('/usr/bin/pkill', '-f', 'hermes gateway');
        $send_json->($fh, 200, { ok => json_true(), message => 'Sent stop signal to Hermes gateway' });
        return 1;
    }
    if ($m eq 'GET' && $p eq '/api/hermes/update-check') {
        my $bin = which_bin('hermes');
        my ($git_tag, $git_head) = hermes_local_git_version();
        my $local_ver = '';
        if (length $bin) {
            my $out = cmd_out($bin, '--version');
            $local_ver = $1 if $out =~ /v?(\d+\.\d+\.\d+)/;
        }
        if (!length($local_ver) && length($git_tag)) {
            ($local_ver = $git_tag) =~ s/^v//;
        }
        my $rel = curl_json({
            method  => 'GET',
            url     => 'https://api.github.com/repos/NousResearch/hermes-agent/releases/latest',
            headers => ['User-Agent: SodaDesktop', 'Accept: application/vnd.github+json'],
            timeout => 8,
        });
        my $latest = '';
        my $url = 'https://github.com/NousResearch/hermes-agent/releases';
        if ($rel->{ok} && ref $rel->{json} eq 'HASH') {
            ($latest = $rel->{json}{tag_name} // '') =~ s/^v//;
            $url = $rel->{json}{html_url} || $url;
        }
        my $has_upd = (length($latest) && (!length($local_ver) || $local_ver ne $latest)) ? 1 : 0;
        $send_json->($fh, 200, {
            ok              => json_true(),
            localVersion    => $local_ver,
            latestVersion   => $latest,
            gitHead         => $git_head,
            updateAvailable => $has_upd ? json_true() : json_false(),
            releaseUrl      => $url,
            error           => $rel->{ok} ? '' : ($rel->{error} || 'Could not check GitHub releases'),
        });
        return 1;
    }
    if ($m eq 'POST' && $p eq '/api/hermes/install') {
        my $job = spawn_job('hermes_install', {}, sub {
            my ($ofh, $ofile) = tempfile('sdhminXXXXXX', DIR => $CACHE_DIR, UNLINK => 0);
            close $ofh;
            my $cmd = <<'SH';
set -eo pipefail
for D in "$HOME/pinokio/bin/miniforge" "/usr/local/opt/openssl@3" "/opt/homebrew/opt/openssl@3" "/opt/local"; do
  if [ -f "$D/include/openssl/ssl.h" ]; then
    export OPENSSL_DIR="$D"
    export OPENSSL_INCLUDE_DIR="$D/include"
    export OPENSSL_LIB_DIR="$D/lib"
    [ -d "$D/lib/pkgconfig" ] && export PKG_CONFIG_PATH="$D/lib/pkgconfig:${PKG_CONFIG_PATH:-}"
    break
  fi
done
curl -fsSL https://hermes-agent.nousresearch.com/install.sh | bash -s -- --channel stable --non-interactive --no-gateway-service
if [ -n "${OPENSSL_LIB_DIR:-}" ]; then
  for SO in "$HOME"/.hermes/installs/*/environments/*/venv/lib/python*/site-packages/cryptography/hazmat/bindings/_rust.abi3.so; do
    [ -f "$SO" ] && install_name_tool -add_rpath "$OPENSSL_LIB_DIR" "$SO" 2>/dev/null || true
  done
fi
SH
            my $spid = fork();
            if (!defined $spid) { unlink $ofile; return { status => 'error', error => 'fork failed' }; }
            if ($spid == 0) {
                eval { setpgid(0, 0) };
                $ENV{PATH} = "$HOME/.local/bin:$HOME/.hermes/bin:$HOME/.hermes/hermes-agent/.hermes/bin:/opt/local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin";
                open(STDIN, '<', '/dev/null');
                open(STDOUT, '>', $ofile);
                open(STDERR, '>&', \*STDOUT);
                exec('/bin/zsh', '-lc', $cmd) or _exit(127);
            }
            my $deadline = time() + 600;
            my $timed_out = 0;
            while (1) {
                my $rpid = waitpid($spid, POSIX::WNOHANG());
                last if $rpid == $spid || $rpid < 0;
                if (time() > $deadline) {
                    $timed_out = 1;
                    kill('TERM', -$spid);
                    select(undef, undef, undef, 0.3);
                    kill('KILL', -$spid) if kill(0, $spid);
                    waitpid($spid, 0);
                    last;
                }
                select(undef, undef, undef, 0.25);
            }
            my $exit = $timed_out ? 124 : ($? >> 8);
            my $out = read_file_raw($ofile, 524_288) // '';
            unlink $ofile;
            return {
                status   => ($exit == 0 ? 'done' : 'error'),
                exitCode => 0 + $exit,
                timedOut => $timed_out ? json_true() : json_false(),
                output   => dec_utf8($out),
                error    => ($exit == 0 ? '' : "Hermes installer exited with code $exit"),
            };
        });
        $send_json->($fh, 200, { ok => json_true(), job => $job });
        return 1;
    }
    if ($m eq 'POST' && $p eq '/api/hermes/update') {
        my $bin = which_bin('hermes');
        unless (length $bin) {
            $send_json->($fh, 400, { ok => json_false(), error => 'Hermes CLI is not installed yet. Click Install / Repair CLI first.' });
            return 1;
        }
        my $job = spawn_job('hermes_update', {}, sub {
            my ($ofh, $ofile) = tempfile('sdhmupXXXXXX', DIR => $CACHE_DIR, UNLINK => 0);
            close $ofh;
            my $spid = fork();
            if (!defined $spid) { unlink $ofile; return { status => 'error', error => 'fork failed' }; }
            if ($spid == 0) {
                eval { setpgid(0, 0) };
                $ENV{PATH} = "$HOME/.local/bin:$HOME/.hermes/bin:$HOME/.hermes/hermes-agent/.hermes/bin:/opt/local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin";
                for my $ossl ("$HOME/pinokio/bin/miniforge", '/usr/local/opt/openssl@3', '/opt/homebrew/opt/openssl@3', '/opt/local') {
                    if (-f "$ossl/include/openssl/ssl.h") {
                        $ENV{OPENSSL_DIR} = $ossl;
                        $ENV{OPENSSL_INCLUDE_DIR} = "$ossl/include";
                        $ENV{OPENSSL_LIB_DIR} = "$ossl/lib";
                        $ENV{PKG_CONFIG_PATH} = "$ossl/lib/pkgconfig" . (length($ENV{PKG_CONFIG_PATH} // '') ? ":$ENV{PKG_CONFIG_PATH}" : '') if -d "$ossl/lib/pkgconfig";
                        last;
                    }
                }
                open(STDIN, '<', '/dev/null');
                open(STDOUT, '>', $ofile);
                open(STDERR, '>&', \*STDOUT);
                my $ucmd = '"' . $bin . '" update; rc=$?; if [ $rc -eq 0 ] && [ -n "${OPENSSL_LIB_DIR:-}" ]; then for SO in "$HOME"/.hermes/installs/*/environments/*/venv/lib/python*/site-packages/cryptography/hazmat/bindings/_rust.abi3.so; do [ -f "$SO" ] && install_name_tool -add_rpath "$OPENSSL_LIB_DIR" "$SO" 2>/dev/null || true; done; fi; exit $rc';
                exec('/bin/zsh', '-lc', $ucmd) or _exit(127);
            }
            my $deadline = time() + 480;
            my $timed_out = 0;
            while (1) {
                my $rpid = waitpid($spid, POSIX::WNOHANG());
                last if $rpid == $spid || $rpid < 0;
                if (time() > $deadline) {
                    $timed_out = 1;
                    kill('TERM', -$spid);
                    select(undef, undef, undef, 0.3);
                    kill('KILL', -$spid) if kill(0, $spid);
                    waitpid($spid, 0);
                    last;
                }
                select(undef, undef, undef, 0.2);
            }
            my $exit = $timed_out ? 124 : ($? >> 8);
            my $out = read_file_raw($ofile, 524_288) // '';
            unlink $ofile;
            return {
                status   => ($exit == 0 ? 'done' : 'error'),
                exitCode => 0 + $exit,
                timedOut => $timed_out ? json_true() : json_false(),
                output   => dec_utf8($out),
                error    => ($exit == 0 ? '' : "hermes update exited with code $exit"),
            };
        });
        $send_json->($fh, 200, { ok => json_true(), job => $job });
        return 1;
    }
    if ($m eq 'POST' && $p eq '/api/hermes/run') {
        my $bin = which_bin('hermes');
        unless (length $bin) {
            $send_json->($fh, 400, { ok => json_false(), error => 'Hermes CLI is not installed yet.' });
            return 1;
        }
        my $prompt = $body->{prompt} // '';
        unless (length $prompt) {
            $send_json->($fh, 400, { ok => json_false(), error => 'Prompt is empty' });
            return 1;
        }
        my $cwd = expand_path($body->{cwd} || $CLAUDE_DIR);
        $cwd = $HOME unless -d $cwd;
        my $job = spawn_job('hermes_run', { prompt => substr($prompt, 0, 120), cwd => $cwd }, sub {
            my ($ofh, $ofile) = tempfile('sdhmXXXXXX', DIR => $CACHE_DIR, UNLINK => 0);
            close $ofh;
            my $spid = fork();
            if (!defined $spid) { unlink $ofile; return { status => 'error', error => 'fork failed' }; }
            if ($spid == 0) {
                eval { setpgid(0, 0) };
                $ENV{HERMES_DISABLE_LAZY_INSTALLS} = '1';
                chdir($cwd);
                open(STDIN, '<', '/dev/null');
                open(STDOUT, '>', $ofile);
                open(STDERR, '>&', \*STDOUT);
                exec { $bin } $bin, 'chat', '-q', $prompt or _exit(127);
            }
            my $deadline = time() + 180;
            my $timed_out = 0;
            while (1) {
                my $rpid = waitpid($spid, POSIX::WNOHANG());
                last if $rpid == $spid || $rpid < 0;
                if (time() > $deadline) {
                    $timed_out = 1;
                    kill('TERM', -$spid);
                    select(undef, undef, undef, 0.3);
                    kill('KILL', -$spid) if kill(0, $spid);
                    waitpid($spid, 0);
                    last;
                }
                select(undef, undef, undef, 0.15);
            }
            my $exit = $timed_out ? 124 : ($? >> 8);
            my $out = read_file_raw($ofile, 524_288) // '';
            unlink $ofile;
            return {
                status   => 'done',
                exitCode => 0 + $exit,
                timedOut => $timed_out ? json_true() : json_false(),
                output   => dec_utf8($out),
            };
        });
        $send_json->($fh, 200, { ok => json_true(), job => $job });
        return 1;
    }
    if ($m eq 'POST' && $p eq '/api/ollama/pull') {
        my $model = $body->{model} // '';
        my $target = $body->{target} || $cfg->{ollama}{activeTarget} || 'local';
        my $url = ollama_url_for($cfg, $target);
        unless ($model =~ /^[A-Za-z0-9._:\/-]+$/ && $url) {
            $send_json->($fh, 400, { ok => json_false(), error => 'Invalid model name or Ollama URL' });
            return 1;
        }
        my $job = spawn_job('ollama_pull', { model => $model, target => $target, url => $url }, sub {
            my $payload = $J->encode({ name => $model, stream => json_false() });
            my $res = curl_json({
                method     => 'POST',
                url        => "$url/api/pull",
                headers    => ['Content-Type: application/json'],
                body_bytes => $payload,
                timeout    => 1800,
            });
            return { status => 'error', error => $res->{error} || 'Pull failed' } unless $res->{ok};
            my $st = (ref $res->{json} eq 'HASH') ? ($res->{json}{status} // 'success') : 'success';
            return { status => 'done', output => "Pulled $model ($st)" };
        });
        $send_json->($fh, 200, { ok => json_true(), job => $job });
        return 1;
    }
    if ($m eq 'POST' && $p eq '/api/ollama/delete') {
        my $model = $body->{model} // '';
        my $target = $body->{target} || $cfg->{ollama}{activeTarget} || 'local';
        my $url = ollama_url_for($cfg, $target);
        unless ($model =~ /^[A-Za-z0-9._:\/-]+$/ && $url) {
            $send_json->($fh, 400, { ok => json_false(), error => 'Invalid model name or Ollama URL' });
            return 1;
        }
        my $res = curl_json({
            method     => 'DELETE',
            url        => "$url/api/delete",
            headers    => ['Content-Type: application/json'],
            body_bytes => $J->encode({ name => $model }),
            timeout    => 30,
        });
        $send_json->($fh, 200, { ok => $res->{ok} ? json_true() : json_false(), message => $res->{ok} ? "Deleted $model" : $res->{error} });
        return 1;
    }
    if ($m eq 'POST' && $p eq '/api/ollama/unload') {
        my $model = $body->{model} // '';
        my $target = $body->{target} || $cfg->{ollama}{activeTarget} || 'local';
        my $url = ollama_url_for($cfg, $target);
        unless ($model =~ /^[A-Za-z0-9._:\/-]+$/ && $url) {
            $send_json->($fh, 400, { ok => json_false(), error => 'Invalid model name or Ollama URL' });
            return 1;
        }
        my $res = curl_json({
            method     => 'POST',
            url        => "$url/api/generate",
            headers    => ['Content-Type: application/json'],
            body_bytes => $J->encode({ model => $model, prompt => '', keep_alive => 0, stream => json_false() }),
            timeout    => 20,
        });
        $send_json->($fh, 200, { ok => $res->{ok} ? json_true() : json_false(), message => $res->{ok} ? "Unloaded $model (RAM freed)" : $res->{error} });
        return 1;
    }

    # --- Gemini / Muse / Grok ---
    if ($m eq 'GET' && $p eq '/api/gemini/models') {
        $send_json->($fh, 200, gemini_list_models($cfg));
        return 1;
    }
    if ($m eq 'GET' && $p eq '/api/muse/models') {
        $send_json->($fh, 200, openai_compat_list_models($cfg->{muse}{baseUrl} // 'https://api.meta.ai/v1', $cfg->{muse}{apiKey} // '', 'Meta Muse'));
        return 1;
    }
    if ($m eq 'GET' && $p eq '/api/grok/models') {
        $send_json->($fh, 200, openai_compat_list_models($cfg->{grok}{baseUrl} // 'https://api.x.ai/v1', $cfg->{grok}{apiKey} // '', 'xAI Grok'));
        return 1;
    }
    if ($m eq 'GET' && $p =~ m{^/api/(openai|deepseek|copilot|fcc)/models$}) {
        my $pv = $1;
        my $i  = oai_compat_info($pv);
        $send_json->($fh, 200, openai_compat_list_models($cfg->{$pv}{baseUrl} // $i->{baseUrl}, $cfg->{$pv}{apiKey} // '', $i->{label}, $i));
        return 1;
    }
    if ($m eq 'GET' && $p eq '/api/fcc/status') {
        my $base = normalize_http_url($cfg->{fcc}{baseUrl} // 'http://127.0.0.1:8082/v1') || 'http://127.0.0.1:8082/v1';
        (my $admin = $base) =~ s{/v1$}{};
        my $bin = which_bin('fcc-server');
        my $app = (-d '/Applications/Free Claude Code.app' || -d "$HOME/Applications/Free Claude Code.app") ? 1 : 0;
        my $key = $cfg->{fcc}{apiKey} // '';
        my @hdrs = length($key) ? ("Authorization: Bearer $key") : ();
        my $res = curl_json({ method => 'GET', url => "$base/models", headers => \@hdrs, timeout => 3 });
        my @models;
        if ($res->{ok} && ref $res->{json} eq 'HASH' && ref $res->{json}{data} eq 'ARRAY') {
            for my $m (@{ $res->{json}{data} }) {
                push @models, $m->{id} if ref $m eq 'HASH' && length($m->{id} // '');
            }
        }
        my %fcc_env;
        my $env_path = "$HOME/.fcc/.env";
        if (-f $env_path) {
            my $raw = dec_utf8(read_file_raw($env_path) // '');
            for my $line (split /\r?\n/, $raw) {
                if ($line =~ /^\s*([A-Za-z_][A-Za-z0-9_]*)=(.*)$/) {
                    my ($k, $v) = ($1, $2);
                    $v =~ s/^\s+|\s+$//g;
                    $v =~ s/^["']|["']$//g;
                    $fcc_env{$k} = $v;
                }
            }
        }
        my %providers = (
            ollama      => (length($fcc_env{OLLAMA_BASE_URL} // '') || grep { /ollama\// } @models) ? json_true() : json_false(),
            gemini      => length($fcc_env{GEMINI_API_KEY} // '')      ? json_true() : json_false(),
            nvidia_nim  => length($fcc_env{NVIDIA_NIM_API_KEY} // '')  ? json_true() : json_false(),
            groq        => length($fcc_env{GROQ_API_KEY} // '')        ? json_true() : json_false(),
            cerebras    => length($fcc_env{CEREBRAS_API_KEY} // '')    ? json_true() : json_false(),
            openrouter  => length($fcc_env{OPENROUTER_API_KEY} // '')  ? json_true() : json_false(),
            sambanova   => length($fcc_env{SAMBANOVA_API_KEY} // '')   ? json_true() : json_false(),
            mistral     => length($fcc_env{MISTRAL_API_KEY} // '')     ? json_true() : json_false(),
            huggingface => length($fcc_env{HUGGINGFACE_API_KEY} // '') ? json_true() : json_false(),
            cohere      => length($fcc_env{COHERE_API_KEY} // '')      ? json_true() : json_false(),
        );
        $send_json->($fh, 200, {
            ok          => json_true(),
            installed   => (length($bin) || $app) ? json_true() : json_false(),
            binaryPath  => $bin,
            appPresent  => $app ? json_true() : json_false(),
            baseUrl     => $base,
            adminUrl    => $admin,
            reachable   => $res->{ok} ? json_true() : json_false(),
            modelCount  => scalar(@models),
            models      => \@models,
            activeModel => $fcc_env{MODEL} // '',
            fallbacks   => $fcc_env{MODEL_FALLBACKS} // '',
            providers   => \%providers,
            error       => $res->{ok} ? '' : ($res->{error} || 'FCC proxy not running on :8082'),
        });
        return 1;
    }
    if ($m eq 'POST' && $p eq '/api/fcc/autoconfig') {
        my $fcc_dir  = "$HOME/.fcc";
        my $env_path = "$fcc_dir/.env";
        make_path($fcc_dir);
        my (%env, @order);
        if (-f $env_path) {
            my $raw = dec_utf8(read_file_raw($env_path) // '');
            for my $line (split /\r?\n/, $raw) {
                if ($line =~ /^\s*([A-Za-z_][A-Za-z0-9_]*)=(.*)$/) {
                    push @order, $1 unless exists $env{$1};
                    $env{$1} = $2;
                }
            }
        }
        my $set_kv = sub {
            my ($k, $v) = @_;
            return unless defined $v && length $v;
            push @order, $k unless exists $env{$k};
            $env{$k} = $v;
        };
        # 1. Sync already-saved Soda Desktop API keys (never echoed back)
        my @synced;
        if (length($cfg->{gemini}{apiKey} // '')) {
            $set_kv->('GEMINI_API_KEY', $cfg->{gemini}{apiKey});
            push @synced, 'gemini';
        }
        if (length($cfg->{openai}{apiKey} // '')) {
            $set_kv->('OPENAI_API_KEY', $cfg->{openai}{apiKey});
            push @synced, 'openai';
        }
        if (length($cfg->{deepseek}{apiKey} // '')) {
            $set_kv->('DEEPSEEK_API_KEY', $cfg->{deepseek}{apiKey});
            push @synced, 'deepseek';
        }
        if (length($cfg->{grok}{apiKey} // '')) {
            $set_kv->('XAI_API_KEY', $cfg->{grok}{apiKey});
            push @synced, 'xai';
        }
        # 2. Apply any free-tier keys explicitly submitted in this request
        my %free_map = (
            nvidia_nim  => 'NVIDIA_NIM_API_KEY',
            groq        => 'GROQ_API_KEY',
            cerebras    => 'CEREBRAS_API_KEY',
            openrouter  => 'OPENROUTER_API_KEY',
            sambanova   => 'SAMBANOVA_API_KEY',
            mistral     => 'MISTRAL_API_KEY',
            huggingface => 'HUGGINGFACE_API_KEY',
            cohere      => 'COHERE_API_KEY',
            gemini      => 'GEMINI_API_KEY',
        );
        if (ref $body->{keys} eq 'HASH') {
            for my $k (sort keys %free_map) {
                my $val = $body->{keys}{$k} // '';
                $val =~ s/^\s+|\s+$//g;
                next unless length $val;
                $set_kv->($free_map{$k}, $val);
                push @synced, $k unless grep { $_ eq $k } @synced;
            }
        }
        # 3. Sync local Ollama URL & build automatic primary + fallback chain
        my $ol_url = ollama_url_for($cfg, 'local') || 'http://127.0.0.1:11434';
        $set_kv->('OLLAMA_BASE_URL', $ol_url);
        my $ol_model = $cfg->{ollama}{defaultModel} || 'qwen3.8:27b';
        my @chain;
        push @chain, 'nvidia_nim/nvidia/nemotron-3-ultra-550b-a55b' if length($env{NVIDIA_NIM_API_KEY} // '');
        push @chain, 'gemini/' . ($cfg->{gemini}{model} || 'gemini-3.5-flash-lite') if length($env{GEMINI_API_KEY} // '');
        push @chain, 'groq/llama-3.3-70b-versatile' if length($env{GROQ_API_KEY} // '');
        push @chain, 'cerebras/llama-3.3-70b' if length($env{CEREBRAS_API_KEY} // '');
        push @chain, 'openrouter/openrouter/free' if length($env{OPENROUTER_API_KEY} // '');
        push @chain, "ollama/$ol_model";
        my $primary = $chain[0];
        my $fallbacks = (@chain > 1) ? join(',', @chain[1 .. $#chain]) : '';
        $set_kv->('MODEL', $primary);
        $set_kv->('MODEL_FALLBACKS', $fallbacks) if length $fallbacks;

        my $out = "# Managed by Free Claude Code + Soda Desktop Auto-Config (mode 0600)\n";
        for my $k (@order) {
            $out .= "$k=$env{$k}\n";
        }
        write_file_atomic($env_path, encode('UTF-8', $out), 0600);

        # Update Soda Desktop's default FCC model to match
        $cfg->{fcc}{model} = $primary;
        save_config($cfg);

        # Restart fcc-server if running so it picks up the updated ~/.fcc/.env
        my $bin = which_bin('fcc-server');
        my $restarted = 0;
        if (length $bin) {
            system('/usr/bin/pkill', '-f', 'fcc-server');
            select(undef, undef, undef, 0.5);
            my $log = "$LOGS_DIR/fcc-server.log";
            if (fork() == 0) {
                eval { setpgid(0, 0) };
                open(STDIN, '<', '/dev/null');
                open(STDOUT, '>>', $log);
                open(STDERR, '>&', \*STDOUT);
                exec { $bin } $bin or _exit(127);
            }
            $restarted = 1;
        }
        $send_json->($fh, 200, {
            ok        => json_true(),
            synced    => \@synced,
            primary   => $primary,
            fallbacks => $fallbacks,
            restarted => $restarted ? json_true() : json_false(),
            message   => "Auto-configured FCC ($primary" . ($fallbacks ? " + fallbacks" : "") . ")",
        });
        return 1;
    }
    if ($m eq 'POST' && $p eq '/api/fcc/start') {
        if (-d '/Applications/Free Claude Code.app') {
            if (fork() == 0) {
                open(STDIN, '<', '/dev/null'); open(STDOUT, '>', '/dev/null'); open(STDERR, '>', '/dev/null');
                exec('/usr/bin/open', '/Applications/Free Claude Code.app') or _exit(127);
            }
            $send_json->($fh, 200, { ok => json_true(), message => 'Launching Free Claude Code.app…' });
            return 1;
        }
        my $bin = which_bin('fcc-server');
        unless (length $bin) {
            $send_json->($fh, 200, { ok => json_false(), message => 'Free Claude Code is not installed yet. Run the install command in Terminal.' });
            return 1;
        }
        my $log = "$LOGS_DIR/fcc-server.log";
        if (fork() == 0) {
            eval { setpgid(0, 0) };
            open(STDIN, '<', '/dev/null');
            open(STDOUT, '>>', $log);
            open(STDERR, '>&', \*STDOUT);
            exec { $bin } $bin or _exit(127);
        }
        $send_json->($fh, 200, { ok => json_true(), message => "Started fcc-server (logs: $log)" });
        return 1;
    }

    # --- Open a provider's web page in the default browser (fixed list only) ---
    if ($m eq 'POST' && $p eq '/api/ai/open-web') {
        my %web = (
            openai   => 'https://chatgpt.com/',
            deepseek => 'https://chat.deepseek.com/',
            copilot  => 'https://copilot.microsoft.com/',
            fcc      => 'http://127.0.0.1:8082/',
        );
        my $site = $body->{site} // '';
        my $url  = $web{$site};
        unless ($url) {
            $send_json->($fh, 400, { ok => json_false(), error => 'Unknown site' });
            return 1;
        }
        if (fork() == 0) {
            open(STDIN, '<', '/dev/null'); open(STDOUT, '>', '/dev/null'); open(STDERR, '>', '/dev/null');
            exec('/usr/bin/open', $url) or _exit(127);
        }
        $send_json->($fh, 200, { ok => json_true(), message => "Opening $url in your browser" });
        return 1;
    }

    # --- Unified AI Chat (async job) ---
    if ($m eq 'POST' && $p eq '/api/ai/chat') {
        my $provider = $body->{provider} || 'gemini';
        my $model    = $body->{model} || (
            $provider eq 'gemini' ? $cfg->{gemini}{model} :
            $provider eq 'muse'   ? $cfg->{muse}{model} :
            $provider eq 'grok'   ? $cfg->{grok}{model} :
            $provider =~ /^(?:openai|deepseek|copilot|fcc)$/ ? ($cfg->{$provider}{model} // oai_compat_info($provider)->{model}) :
            $cfg->{ollama}{defaultModel}
        );
        my $messages = ref $body->{messages} eq 'ARRAY' ? $body->{messages} : [];
        my $system   = defined $body->{system} ? $body->{system} : ($cfg->{gemini}{systemPrompt} // '');
        my $context_items = ref $body->{context} eq 'ARRAY' ? $body->{context} : [];
        my $dev_tools = $body->{devTools} ? 1 : 0;

        unless (@$messages) {
            $send_json->($fh, 400, { ok => json_false(), error => 'No messages provided' });
            return 1;
        }

        if ($dev_tools) {
            $system .= "\n\nLocal Dev Tools are enabled. Current workspace default: $CLAUDE_DIR. When the user asks to create/edit a file, output a block:\n<<<FILE_WRITE path=\"/absolute/path\">>>\nfile contents\n<<<END>>>\nWhen suggesting a shell command, output:\n<<<SHELL>>>\ncommand\n<<<END>>>\nThe user reviews and clicks Apply/Run inside Soda Desktop.";
        }
        if (@$context_items) {
            $system .= "\n\nAttached Context:";
            for my $ctx (@$context_items) {
                next unless ref $ctx eq 'HASH';
                my $lbl = $ctx->{label} // 'context';
                my $txt = substr($ctx->{content} // '', 0, 60000);
                $system .= "\n\n--- $lbl ---\n$txt\n--- end $lbl ---";
            }
        }

        my $job = spawn_job('ai_chat', { provider => $provider, model => $model }, sub {
            if ($provider eq 'gemini') {
                my $key = $cfg->{gemini}{apiKey} // '';
                return { status => 'error', error => 'No Google AI (Gemini) API key configured. Open Settings to add your key.' }
                    unless length $key;
                my @contents;
                for my $msg (@$messages) {
                    next unless ref $msg eq 'HASH';
                    my $role = ($msg->{role} // 'user') eq 'assistant' ? 'model' : 'user';
                    push @contents, { role => $role, parts => [ { text => ($msg->{content} // '') } ] };
                }
                my $req = {
                    contents => \@contents,
                    generationConfig => {
                        temperature => 0 + ($cfg->{gemini}{temperature} // 0.4),
                    },
                };
                $req->{system_instruction} = { parts => [ { text => $system } ] } if length $system;
                my $url = "https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent";
                my $res = curl_json({
                    method     => 'POST',
                    url        => $url,
                    headers    => [ 'Content-Type: application/json', "x-goog-api-key: $key" ],
                    body_bytes => $J->encode($req),
                    timeout    => 90,
                });
                return { status => 'error', error => $res->{error} || 'Gemini request failed' }
                    unless $res->{ok} && ref $res->{json} eq 'HASH';
                my $reply = '';
                my $cands = $res->{json}{candidates};
                if (ref $cands eq 'ARRAY' && @$cands) {
                    my $parts = $cands->[0]{content}{parts};
                    if (ref $parts eq 'ARRAY') {
                        $reply = join('', map { $_->{text} // '' } @$parts);
                    }
                }
                $reply = '(Empty response from Gemini)' unless length $reply;
                return { status => 'done', reply => $reply, provider => $provider, model => $model };
            }

            if ($provider =~ /^(?:muse|grok|openai|deepseek|copilot|fcc)$/) {
                my $info  = oai_compat_info($provider);
                my $label = $info->{label};
                my $key   = $cfg->{$provider}{apiKey} // '';
                my $base  = normalize_http_url($cfg->{$provider}{baseUrl} // $info->{baseUrl});
                return { status => 'error', error => "No $label API key configured. Open Settings to add your key." }
                    unless length($key) || $info->{keyOptional};
                return { status => 'error', error => "No valid $label base URL. Open Settings to set it." }
                    unless length $base;
                return { status => 'error', error => "No $label model set. Pick one in AI Studio or Settings." }
                    unless length($model // '');
                my @omsgs;
                push @omsgs, { role => 'system', content => $system } if length $system;
                for my $msg (@$messages) {
                    next unless ref $msg eq 'HASH';
                    my $role = ($msg->{role} // 'user');
                    $role = 'user' unless $role eq 'assistant' || $role eq 'system';
                    push @omsgs, { role => $role, content => ($msg->{content} // '') };
                }
                my $req = {
                    model       => $model,
                    messages    => \@omsgs,
                    temperature => 0 + ($cfg->{$provider}{temperature} // 0.4),
                    stream      => json_false(),
                };
                delete $req->{temperature} if $info->{noTemperature};
                my $res = curl_json({
                    method     => 'POST',
                    url        => "$base/chat/completions",
                    headers    => [ 'Content-Type: application/json', oai_auth_headers($key, $info) ],
                    body_bytes => $J->encode($req),
                    timeout    => 120,
                });
                return { status => 'error', error => $res->{error} || "$label request failed" }
                    unless $res->{ok} && ref $res->{json} eq 'HASH';
                my $reply = '';
                my $ch = $res->{json}{choices};
                if (ref $ch eq 'ARRAY' && @$ch) {
                    $reply = $ch->[0]{message}{content} // '';
                }
                $reply = "(Empty response from $label)" unless length $reply;
                return { status => 'done', reply => $reply, provider => $provider, model => $model };
            }

            # Ollama local or remote
            my $target = $provider eq 'ollama-remote' ? 'remote' : 'local';
            my $url = ollama_url_for($cfg, $target);
            return { status => 'error', error => "No Ollama URL configured for $target" } unless $url;

            my @omsgs;
            push @omsgs, { role => 'system', content => $system } if length $system;
            for my $msg (@$messages) {
                next unless ref $msg eq 'HASH';
                my $role = ($msg->{role} // 'user');
                $role = 'user' unless $role eq 'assistant' || $role eq 'system';
                push @omsgs, { role => $role, content => ($msg->{content} // '') };
            }
            my $req = {
                model      => $model,
                messages   => \@omsgs,
                stream     => json_false(),
                keep_alive => $cfg->{ollama}{keepAlive} // '5m',
                options    => {
                    num_ctx     => 0 + ($cfg->{ollama}{numCtx} // 2048),
                    num_thread  => 0 + ($cfg->{ollama}{numThread} // 2),
                    temperature => 0 + ($cfg->{ollama}{temperature} // 0.4),
                },
            };
            my $res = curl_json({
                method     => 'POST',
                url        => "$url/api/chat",
                headers    => ['Content-Type: application/json'],
                body_bytes => $J->encode($req),
                timeout    => 180,
            });
            return { status => 'error', error => $res->{error} || "Ollama ($target) failed" }
                unless $res->{ok} && ref $res->{json} eq 'HASH';
            my $reply = $res->{json}{message}{content} // $res->{json}{response} // '';
            $reply = '(Empty response from Ollama)' unless length $reply;
            return { status => 'done', reply => $reply, provider => $provider, model => $model };
        });
        $send_json->($fh, 200, { ok => json_true(), job => $job });
        return 1;
    }

    # --- Jobs ---
    if ($m eq 'GET' && $p =~ m{^/api/jobs/([a-f0-9]{12})$}) {
        my $job = read_job($1);
        unless ($job) {
            $send_json->($fh, 404, { ok => json_false(), error => 'Job not found' });
            return 1;
        }
        my %pub = %$job; delete $pub{pid};
        $send_json->($fh, 200, { ok => json_true(), job => \%pub });
        return 1;
    }
    if ($m eq 'POST' && $p =~ m{^/api/jobs/([a-f0-9]{12})/kill$}) {
        $send_json->($fh, 200, kill_job($1));
        return 1;
    }

    # --- Claude Notes ---
    if ($m eq 'GET' && $p eq '/api/notes/list') {
        my $all = scan_notes($r->{query}{refresh} ? 1 : 0);
        my $q = lc($r->{query}{q} // '');
        my $cat = $r->{query}{category} // '';
        my @out = grep {
            (!$cat || $cat eq 'all' || $_->{category} eq $cat) &&
            (!$q || index(lc($_->{rel}), $q) >= 0 || index(lc($_->{category}), $q) >= 0)
        } @$all;
        my %cats;
        $cats{ $_->{category} }++ for @$all;
        $send_json->($fh, 200, {
            ok         => json_true(),
            notes      => \@out,
            total      => scalar(@$all),
            categories => \%cats,
            notesDir   => $CUSTOM_NOTES,
        });
        return 1;
    }
    if ($m eq 'GET' && $p eq '/api/notes/read') {
        my $path = expand_path($r->{query}{path} // '');
        unless (is_under_root($path, $CLAUDE_DIR)) {
            $send_json->($fh, 403, { ok => json_false(), error => 'Note path must be inside ~/Documents/Claude/' });
            return 1;
        }
        if ($path =~ /\.icloud$/) {
            $send_json->($fh, 400, { ok => json_false(), error => 'This file is evicted to iCloud. Download it in Finder first.' });
            return 1;
        }
        my $raw = read_file_raw($path, 524_288);
        unless (defined $raw) {
            $send_json->($fh, 404, { ok => json_false(), error => 'Note not found' });
            return 1;
        }
        if (is_binary_bytes($raw)) {
            $send_json->($fh, 400, { ok => json_false(), error => 'Binary file cannot be previewed as text.' });
            return 1;
        }
        my $st_sz = (stat($path))[7] // length($raw);
        $send_json->($fh, 200, {
            ok        => json_true(),
            path      => $path,
            content   => dec_utf8($raw),
            truncated => ($st_sz > 524_288) ? json_true() : json_false(),
            size      => 0 + $st_sz,
        });
        return 1;
    }
    if ($m eq 'POST' && $p eq '/api/notes/save') {
        my $path = $body->{path} // '';
        my $content = $body->{content} // '';
        if (!length $path && length($body->{name} // '')) {
            (my $n = $body->{name}) =~ s{[^A-Za-z0-9._ -]}{}g;
            $n =~ s/\s+/-/g;
            $n .= '.md' unless $n =~ /\.(md|txt)$/i;
            $path = "$CUSTOM_NOTES/$n";
        }
        my ($ok, $res) = check_path_allowed($path, $cfg, 1);
        unless ($ok && is_under_root($res, $CLAUDE_DIR)) {
            $send_json->($fh, 403, { ok => json_false(), error => 'Notes can only be saved inside ~/Documents/Claude/' });
            return 1;
        }
        eval { write_file_atomic($res, encode('UTF-8', $content), 0644); };
        if ($@) {
            $send_json->($fh, 500, { ok => json_false(), error => "Save failed: $@" });
            return 1;
        }
        scan_notes(1);
        $send_json->($fh, 200, { ok => json_true(), path => $res, message => 'Note saved' });
        return 1;
    }

    # --- Local Files & Git ---
    if ($m eq 'GET' && $p eq '/api/files/list') {
        my $target = $r->{query}{path} || $CLAUDE_DIR;
        my ($ok, $full) = check_path_allowed($target, $cfg, 0);
        unless ($ok) {
            $send_json->($fh, 403, { ok => json_false(), error => $full });
            return 1;
        }
        $send_json->($fh, 200, list_directory($full));
        return 1;
    }
    if ($m eq 'GET' && $p eq '/api/files/read') {
        my ($ok, $full) = check_path_allowed($r->{query}{path} // '', $cfg, 0);
        unless ($ok) {
            $send_json->($fh, 403, { ok => json_false(), error => $full });
            return 1;
        }
        if ($full =~ /\.icloud$/) {
            $send_json->($fh, 400, { ok => json_false(), error => 'File is evicted to iCloud. Download it in Finder first.' });
            return 1;
        }
        my $raw = read_file_raw($full, 524_288);
        unless (defined $raw) {
            $send_json->($fh, 404, { ok => json_false(), error => 'File not found or unreadable' });
            return 1;
        }
        if (is_binary_bytes($raw)) {
            $send_json->($fh, 400, { ok => json_false(), error => 'Binary file cannot be edited as text.' });
            return 1;
        }
        my $st_sz = (stat($full))[7] // length($raw);
        $send_json->($fh, 200, {
            ok        => json_true(),
            path      => $full,
            content   => dec_utf8($raw),
            truncated => ($st_sz > 524_288) ? json_true() : json_false(),
            size      => 0 + $st_sz,
        });
        return 1;
    }
    if ($m eq 'POST' && $p eq '/api/files/write') {
        my ($ok, $full) = check_path_allowed($body->{path} // '', $cfg, 1);
        unless ($ok) {
            $send_json->($fh, 403, { ok => json_false(), error => $full });
            return 1;
        }
        eval { write_file_atomic($full, encode('UTF-8', $body->{content} // ''), undef); };
        if ($@) {
            $send_json->($fh, 500, { ok => json_false(), error => "Write failed: $@" });
            return 1;
        }
        $send_json->($fh, 200, { ok => json_true(), path => $full, message => 'Saved ' . basename($full) });
        return 1;
    }
    if ($m eq 'POST' && $p eq '/api/files/mkdir') {
        my ($ok, $full) = check_path_allowed($body->{path} // '', $cfg, 1);
        unless ($ok) {
            $send_json->($fh, 403, { ok => json_false(), error => $full });
            return 1;
        }
        eval { make_path($full); };
        if ($@) {
            $send_json->($fh, 500, { ok => json_false(), error => "mkdir failed: $@" });
            return 1;
        }
        $send_json->($fh, 200, { ok => json_true(), path => $full, message => 'Created folder' });
        return 1;
    }
    if ($m eq 'POST' && $p eq '/api/files/reveal') {
        my ($ok, $full) = check_path_allowed($body->{path} // '', $cfg, 0);
        unless ($ok && -e $full) {
            $send_json->($fh, 404, { ok => json_false(), error => 'Path not found or forbidden' });
            return 1;
        }
        if (fork() == 0) {
            open(STDIN, '<', '/dev/null'); open(STDOUT, '>', '/dev/null'); open(STDERR, '>', '/dev/null');
            exec('/usr/bin/open', '-R', $full) or _exit(127);
        }
        $send_json->($fh, 200, { ok => json_true(), message => 'Revealed in Finder' });
        return 1;
    }

    # --- Shell / Terminal (async job) ---
    if ($m eq 'POST' && $p eq '/api/shell/exec') {
        unless ($cfg->{workspace}{allowFullMachine}) {
            $send_json->($fh, 403, { ok => json_false(), error => 'Shell execution requires Full Local Access in Settings.' });
            return 1;
        }
        my $cmd = $body->{command} // '';
        my $cwd = expand_path($body->{cwd} || $CLAUDE_DIR);
        my $timeout = (defined $body->{timeout} && $body->{timeout} =~ /^\d+$/) ? int($body->{timeout}) : 120;
        $timeout = 600 if $timeout > 600;
        $timeout = 5 if $timeout < 5;
        unless (length $cmd) {
            $send_json->($fh, 400, { ok => json_false(), error => 'Empty command' });
            return 1;
        }
        $cwd = $HOME unless -d $cwd;
        my $job = spawn_job('shell', { command => $cmd, cwd => $cwd }, sub {
            my ($ofh, $ofile) = tempfile('sdshXXXXXX', DIR => $CACHE_DIR, UNLINK => 0);
            close $ofh;
            my $spid = fork();
            if (!defined $spid) { unlink $ofile; return { status => 'error', error => 'fork failed' }; }
            if ($spid == 0) {
                eval { setpgid(0, 0) };
                chdir($cwd);
                open(STDIN, '<', '/dev/null');
                open(STDOUT, '>', $ofile);
                open(STDERR, '>&', \*STDOUT);
                exec('/bin/zsh', '-lc', $cmd) or _exit(127);
            }
            my $deadline = time() + $timeout;
            my $timed_out = 0;
            while (1) {
                my $rpid = waitpid($spid, POSIX::WNOHANG());
                last if $rpid == $spid || $rpid < 0;
                if (time() > $deadline) {
                    $timed_out = 1;
                    kill('TERM', -$spid);
                    select(undef, undef, undef, 0.3);
                    kill('KILL', -$spid) if kill(0, $spid);
                    waitpid($spid, 0);
                    last;
                }
                select(undef, undef, undef, 0.1);
            }
            my $exit = $timed_out ? 124 : ($? >> 8);
            my $out = read_file_raw($ofile, 524_288) // '';
            unlink $ofile;
            return {
                status   => 'done',
                exitCode => 0 + $exit,
                timedOut => $timed_out ? json_true() : json_false(),
                output   => dec_utf8($out),
                cwd      => $cwd,
            };
        });
        $send_json->($fh, 200, { ok => json_true(), job => $job });
        return 1;
    }

    # --- AI Skills ---
    if ($m eq 'GET' && $p eq '/api/skills/list') {
        my ($all, $by_tool) = scan_skills($r->{query}{refresh} ? 1 : 0);
        my $q = lc($r->{query}{q} // '');
        my $tool = $r->{query}{tool} // '';
        my $limit = (defined $r->{query}{limit} && $r->{query}{limit} =~ /^\d+$/) ? int($r->{query}{limit}) : 150;
        $limit = 500 if $limit > 500;
        $limit = 20  if $limit < 20;
        my @matched = grep {
            (!$tool || $tool eq 'all' || grep { $_ eq $tool } @{ $_->{tools} || [] }) &&
            (!$q || index(lc($_->{name}), $q) >= 0 || index(lc($_->{id}), $q) >= 0 || index(lc($_->{description} // ''), $q) >= 0)
        } @$all;
        my $matched_count = scalar(@matched);
        my @slice = $matched_count > $limit ? @matched[0 .. $limit - 1] : @matched;
        $send_json->($fh, 200, {
            ok      => json_true(),
            total   => scalar(@$all),
            matched => $matched_count,
            byTool  => $by_tool,
            skills  => \@slice,
            npxPath => which_bin('npx'),
        });
        return 1;
    }
    if ($m eq 'GET' && $p eq '/api/skills/read') {
        my $path = expand_path($r->{query}{path} // '');
        unless (length($path) && is_under_skill_root($path) && $path =~ m{/SKILL\.md$}) {
            $send_json->($fh, 403, { ok => json_false(), error => 'Skill path must be a SKILL.md inside an AI skills directory' });
            return 1;
        }
        my $raw = read_file_raw($path, 524_288);
        unless (defined $raw) {
            $send_json->($fh, 404, { ok => json_false(), error => 'Skill file not found' });
            return 1;
        }
        $send_json->($fh, 200, {
            ok      => json_true(),
            path    => $path,
            content => dec_utf8($raw),
        });
        return 1;
    }
    if ($m eq 'POST' && $p eq '/api/skills/install') {
        my $pkg = $body->{package} // '';
        $pkg =~ s/^\s+|\s+$//g;
        unless ($pkg =~ m{^[A-Za-z0-9._:/@-]+$}) {
            $send_json->($fh, 400, { ok => json_false(), error => 'Invalid skill package (e.g. mukul975/Anthropic-Cybersecurity-Skills)' });
            return 1;
        }
        my $npx = which_bin('npx');
        unless (length $npx) {
            $send_json->($fh, 400, { ok => json_false(), error => 'npx not found in PATH. Install Node.js first.' });
            return 1;
        }
        my $job = spawn_job('skills_install', { package => $pkg }, sub {
            my ($ofh, $ofile) = tempfile('sdskXXXXXX', DIR => $CACHE_DIR, UNLINK => 0);
            close $ofh;
            my $spid = fork();
            if (!defined $spid) { unlink $ofile; return { status => 'error', error => 'fork failed' }; }
            if ($spid == 0) {
                eval { setpgid(0, 0) };
                open(STDIN, '<', '/dev/null');
                open(STDOUT, '>', $ofile);
                open(STDERR, '>&', \*STDOUT);
                exec { $npx } $npx, '-y', 'skills', 'add', $pkg, '-g', '--all', '--symlink' or _exit(127);
            }
            waitpid($spid, 0);
            my $exit = $? >> 8;
            my $out = read_file_raw($ofile, 262_144) // '';
            unlink $ofile;
            $SKILLS_SCANNED_AT = 0;
            return {
                status   => ($exit == 0 ? 'done' : 'error'),
                exitCode => 0 + $exit,
                output   => dec_utf8($out),
                error    => ($exit == 0 ? '' : "npx skills add exited with code $exit"),
            };
        });
        $send_json->($fh, 200, { ok => json_true(), job => $job });
        return 1;
    }
    if ($m eq 'POST' && $p eq '/api/skills/update') {
        my $npx = which_bin('npx');
        unless (length $npx) {
            $send_json->($fh, 400, { ok => json_false(), error => 'npx not found in PATH. Install Node.js first.' });
            return 1;
        }
        my $job = spawn_job('skills_update', {}, sub {
            my ($ofh, $ofile) = tempfile('sdskupXXXXXX', DIR => $CACHE_DIR, UNLINK => 0);
            close $ofh;
            my $spid = fork();
            if (!defined $spid) { unlink $ofile; return { status => 'error', error => 'fork failed' }; }
            if ($spid == 0) {
                eval { setpgid(0, 0) };
                open(STDIN, '<', '/dev/null');
                open(STDOUT, '>', $ofile);
                open(STDERR, '>&', \*STDOUT);
                exec { $npx } $npx, '-y', 'skills', 'update', '-g', '-y' or _exit(127);
            }
            waitpid($spid, 0);
            my $exit = $? >> 8;
            my $out = read_file_raw($ofile, 262_144) // '';
            unlink $ofile;
            $SKILLS_SCANNED_AT = 0;
            return {
                status   => ($exit == 0 ? 'done' : 'error'),
                exitCode => 0 + $exit,
                output   => dec_utf8($out),
                error    => ($exit == 0 ? '' : "npx skills update exited with code $exit"),
            };
        });
        $send_json->($fh, 200, { ok => json_true(), job => $job });
        return 1;
    }

    $send_json->($fh, 404, { ok => json_false(), error => "Unknown AI OS endpoint: $p" });
    return 1;
}

1;
