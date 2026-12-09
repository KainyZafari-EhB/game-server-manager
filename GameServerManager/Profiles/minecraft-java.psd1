# Game profile: all game-specific knowledge lives here, as data.
# Image docs: https://docker-minecraft-server.readthedocs.io/
@{
    Id           = 'minecraft-java'
    DisplayName  = 'Minecraft (Java Edition)'
    # Shown in the web interface when choosing a game.
    Description  = 'Bouwen en overleven in een blokkenwereld. Spelers hebben Minecraft: Java Edition nodig (niet de Bedrock- of console-versie).'
    JoinHint     = 'Spelers kiezen Multiplayer, dan Direct Connect, en vullen het adres in.'
    # How to let friends join over the internet (Minecraft has no Server Code): docs/<file>,
    # also shown as a help page in the web interface.
    InternetGuide = 'minecraft-internet.md'
    Image        = 'itzg/minecraft-server:latest'
    DataPath     = '/data'
    Interactive  = $false

    Ports        = @(
        @{ Name = 'game'; ContainerPort = 25565; Protocol = 'tcp'; DefaultHostPort = 25565 }
    )

    Environment  = @{
        EULA        = 'TRUE'
        TYPE        = 'VANILLA'
        # Give memory the server no longer needs back to the computer: a check every minute when it
        # is quiet, and the heap shrinks when more than 30 % of it is free.
        JVM_XX_OPTS = '-XX:+UseG1GC -XX:G1PeriodicGCInterval=60000 -XX:MinHeapFreeRatio=10 -XX:MaxHeapFreeRatio=30'
    }

    # The server's memory (MemoryGB) is a hard limit. Java starts with a small heap (INIT_MEMORY) and
    # grows it when needed (MAX_MEMORY), leaving room under the limit for Java itself.
    JavaHeap     = @{ MaxEnv = 'MAX_MEMORY'; InitEnv = 'INIT_MEMORY' }

    # Minecraft has no join password; the whitelist below decides who may join.
    PasswordEnv  = $null

    # Whitelist (verified on a real server, also that it survives a restart): on/off and the
    # list are read from the files in the volume, so they show also while the server is
    # stopped. Changes go through the console, because Minecraft looks the name up at Mojang.
    Whitelist    = @{
        StateFile         = 'server.properties'
        StateKey          = 'white-list'
        ListFile          = 'whitelist.json'
        PlayerNamePattern = '^[A-Za-z0-9_]{3,16}$'
        On                = 'whitelist on'
        Off               = 'whitelist off'
        Add               = 'whitelist add {0}'
        Remove            = 'whitelist remove {0}'
        # e.g. "That player does not exist"
        ErrorPattern      = 'does not exist|Unknown|Incorrect'
    }

    MinResources = @{ MemoryGB = 2; CpuCores = 1; DiskGB = 5 }
    # Default limit for a new server: the most memory it may use (it takes what it needs up to this).
    RecommendedMemoryGB = 4

    # What a backup contains (relative to DataPath): the worlds and the config files.
    BackupPaths  = @('world', 'world_nether', 'world_the_end', 'server.properties',
                     'ops.json', 'whitelist.json', 'banned-players.json', 'banned-ips.json')

    # Example: [Server thread/INFO]: Done (12.345s)! For help, type "help"
    ReadyPattern = 'Done \(\d+[.,]\d+s\)! For help'

    # Commands are sent with: docker exec <container> rcon-cli <command>
    Console      = @{ Method = 'Exec'; Command = @('rcon-cli') }
    Commands     = @{
        Save    = 'save-all flush'
        SaveOff = 'save-off'
        SaveOn  = 'save-on'
        Say     = 'say {0}'
        Kick    = 'kick {0}'
        Give    = 'give {0} {1} {2}'
    }

    # Name lists for the action buttons. The item list comes from the server itself: Minecraft's data
    # generator writes the exact item registry (what /give accepts), en_us.json in the server jar has
    # the English names. Takes a few seconds; kept until the server starts again.
    Catalogs     = @{
        item = @{ Script = @'
J=$(ls /data/minecraft_server.*.jar 2>/dev/null | head -1)
[ -n "$J" ] || exit 0
V=${J#/data/minecraft_server.}; V=${V%.jar}
G=/tmp/gsm-catalog; rm -rf "$G"; mkdir -p "$G"
cd /tmp && java -Xmx512m -DbundlerMainClass=net.minecraft.data.Main -jar "$J" --reports --output "$G" > "$G/log" 2>&1 || { tail -5 "$G/log" >&2; exit 5; }
unzip -p "/data/versions/$V/server-$V.jar" assets/minecraft/lang/en_us.json > "$G/en.json" 2>/dev/null
python3 - "$G" <<'PY'
import json, os, sys
g = sys.argv[1]
items = json.load(open(os.path.join(g, 'reports', 'registries.json')))['minecraft:item']['entries']
try:
    names = json.load(open(os.path.join(g, 'en.json'), encoding='utf-8'))
except Exception:
    names = {}
for key in items:
    i = key.split(':', 1)[1]
    if i == 'air':
        continue
    n = names.get('item.minecraft.' + i) or names.get('block.minecraft.' + i) or i.replace('_', ' ').title()
    print(i + '\t' + n)
PY
rm -rf "$G"
'@ }
    }

    # Lines the server prints that the monitor turns into log entries (and Discord messages).
    # The first rule a line matches counts; Ignore leaves known harmless lines out.
    OutputAlerts = @(
        @{ Id = 'lag'; Level = 'WARNING'; Pattern = 'Can''t keep up!'
           Message = 'De server kan het niet bijhouden (overbelast), spelers merken vertraging. Meer geheugen of minder andere programma''s op de computer helpt' }
        @{ Id = 'error'; Level = 'ERROR'; Pattern = '/(ERROR|FATAL)\]:'; Message = 'De server meldt een fout' }
        @{ Id = 'warning'; Level = 'WARNING'; Pattern = '/WARN\]:'; Ignore = 'Ambiguity between arguments'; Message = 'De server geeft een waarschuwing' }
    )

    # Buttons in the web interface (Invoke-GameServerAction), sent through rcon-cli. Commands from
    # the server console are always allowed: no cheats setting needed (unlike Unturned).
    # Syntax of Minecraft Java 1.21 (checked on a real server).
    Actions      = @(
        @{ Id = 'give'; Group = 'Spelers'; Label = 'Item geven'
           Description = 'Geef een speler een item. Typ een paar letters van de Engelse naam (bv. diamond) en kies uit de lijst.'
           Template = 'give {player} {item} {amount}'
           Fields = @(
               @{ Name = 'player'; Label = 'Speler'; Type = 'player'; Placeholder = 'spelersnaam' }
               @{ Name = 'item'; Label = 'Item'; Type = 'catalog'; Catalog = 'item' }
               @{ Name = 'amount'; Label = 'Aantal'; Type = 'number'; Min = 1; Max = 640; Default = 1 }
           ) }
        @{ Id = 'gamemode'; Group = 'Spelers'; Label = 'Spelmodus'
           Description = 'Survival, creative (vrij bouwen en vliegen), adventure of toeschouwer.'
           Template = 'gamemode {mode} {player}'
           Fields = @(
               @{ Name = 'player'; Label = 'Speler'; Type = 'player'; Placeholder = 'spelersnaam' }
               @{ Name = 'mode'; Label = 'Modus'; Type = 'choice'; Options = @(
                   @{ Value = 'survival'; Label = 'Survival' }, @{ Value = 'creative'; Label = 'Creative' }, @{ Value = 'adventure'; Label = 'Adventure' }, @{ Value = 'spectator'; Label = 'Toeschouwer' }) }
           ) }
        @{ Id = 'heal'; Group = 'Spelers'; Label = 'Genezen'
           Description = 'Maakt een speler meteen weer gezond.'
           Template = 'effect give {player} minecraft:instant_health 1 10'
           Fields = @( @{ Name = 'player'; Label = 'Speler'; Type = 'player'; Placeholder = 'spelersnaam' } ) }
        @{ Id = 'feed'; Group = 'Spelers'; Label = 'Eten geven'
           Description = 'Vult de hongerbalk van een speler.'
           Template = 'effect give {player} minecraft:saturation 1 20'
           Fields = @( @{ Name = 'player'; Label = 'Speler'; Type = 'player'; Placeholder = 'spelersnaam' } ) }
        @{ Id = 'xp'; Group = 'Spelers'; Label = 'Levels geven'
           Description = 'Geef een speler ervaringslevels, bijvoorbeeld om te enchanten.'
           Template = 'xp add {player} {amount} levels'
           Fields = @(
               @{ Name = 'player'; Label = 'Speler'; Type = 'player'; Placeholder = 'spelersnaam' }
               @{ Name = 'amount'; Label = 'Levels'; Type = 'number'; Min = 1; Max = 1000; Default = 5 }
           ) }
        @{ Id = 'teleport'; Group = 'Spelers'; Label = 'Speler teleporteren'
           Description = 'Verplaats een speler naar een andere speler, of naar coördinaten (x y z).'
           Template = 'tp {player} {target}'
           Fields = @(
               @{ Name = 'player'; Label = 'Speler'; Type = 'player'; Placeholder = 'spelersnaam' }
               @{ Name = 'target'; Label = 'Naar (speler of x y z)'; Type = 'text'; Max = 64; Placeholder = 'bv. Steve of 0 80 0' }
           ) }
        @{ Id = 'day'; Group = 'Wereld'; Label = 'Dag'; Description = 'Maak het meteen dag.'; Template = 'time set day' }
        @{ Id = 'night'; Group = 'Wereld'; Label = 'Nacht'; Description = 'Maak het meteen nacht.'; Template = 'time set night' }
        @{ Id = 'weather'; Group = 'Wereld'; Label = 'Weer'
           Description = 'Zet het weer: helder, regen of onweer.'
           Template = 'weather {weather}'
           Fields = @(
               @{ Name = 'weather'; Label = 'Weer'; Type = 'choice'; Options = @(
                   @{ Value = 'clear'; Label = 'Helder' }, @{ Value = 'rain'; Label = 'Regen' }, @{ Value = 'thunder'; Label = 'Onweer' }) }
           ) }
        @{ Id = 'difficulty'; Group = 'Wereld'; Label = 'Moeilijkheid'
           Description = 'Vredig zet monsters uit; moeilijk maakt ze sterker.'
           Template = 'difficulty {level}'
           Fields = @(
               @{ Name = 'level'; Label = 'Moeilijkheid'; Type = 'choice'; Options = @(
                   @{ Value = 'peaceful'; Label = 'Vredig' }, @{ Value = 'easy'; Label = 'Makkelijk' }, @{ Value = 'normal'; Label = 'Normaal' }, @{ Value = 'hard'; Label = 'Moeilijk' }) }
           ) }
        @{ Id = 'save'; Group = 'Wereld'; Label = 'Nu opslaan'; Description = 'Slaat de wereld meteen op.'; Template = 'save-all' }
        @{ Id = 'players'; Group = 'Berichten'; Label = 'Wie is online?'; Description = 'Toon de spelers die nu verbonden zijn.'; Template = 'list' }
        @{ Id = 'say'; Group = 'Berichten'; Label = 'Bericht aan iedereen'
           Description = 'Zet een bericht in de chat van alle spelers.'
           Template = 'say {text}'
           Fields = @( @{ Name = 'text'; Label = 'Bericht'; Type = 'text'; Max = 200 } ) }
        @{ Id = 'kick'; Group = 'Beheer'; Label = 'Speler eruit zetten'
           Description = 'Verbreekt de verbinding; de speler kan daarna opnieuw verbinden.'
           Template = 'kick {player} {reason}'
           Fields = @(
               @{ Name = 'player'; Label = 'Speler'; Type = 'player'; Placeholder = 'spelersnaam' }
               @{ Name = 'reason'; Label = 'Reden'; Type = 'text'; Max = 100; Default = 'Gekickt door de beheerder' }
           ) }
        @{ Id = 'ban'; Group = 'Beheer'; Label = 'Speler verbannen'; Confirm = 'Deze speler verbannen?'
           Description = 'De speler kan niet meer verbinden, tot je de verbanning opheft.'
           Template = 'ban {player} {reason}'
           Fields = @(
               @{ Name = 'player'; Label = 'Speler'; Type = 'player'; Placeholder = 'spelersnaam' }
               @{ Name = 'reason'; Label = 'Reden'; Type = 'text'; Max = 100; Default = 'Verbannen door de beheerder' }
           ) }
        @{ Id = 'pardon'; Group = 'Beheer'; Label = 'Verbanning opheffen'
           Description = 'De speler mag weer verbinden.'
           Template = 'pardon {player}'
           Fields = @( @{ Name = 'player'; Label = 'Speler'; Type = 'player'; Placeholder = 'spelersnaam' } ) }
        @{ Id = 'op'; Group = 'Beheer'; Label = 'Beheerder maken'
           Description = 'De speler mag dan zelf commando''s gebruiken in de chat (/gamemode, /tp, ...).'
           Template = 'op {player}'
           Fields = @( @{ Name = 'player'; Label = 'Speler'; Type = 'player'; Placeholder = 'spelersnaam' } ) }
        @{ Id = 'deop'; Group = 'Beheer'; Label = 'Beheerder afnemen'
           Description = 'Neemt de beheerdersrechten weer af.'
           Template = 'deop {player}'
           Fields = @( @{ Name = 'player'; Label = 'Speler'; Type = 'player'; Placeholder = 'spelersnaam' } ) }
    )
}
