# Game profile for Unturned (Steam app 1110390).
# Image docs: https://github.com/ich777/docker-steamcmd-server/tree/unturned
@{
    Id           = 'unturned'
    DisplayName  = 'Unturned'
    # Shown in the web interface when choosing a game.
    Description  = 'Gratis zombie-overlevingsspel op Steam. Spelers hebben Unturned via Steam nodig.'
    JoinHint     = 'Spelers kiezen Play, dan Connect. Op hetzelfde netwerk vullen ze het adres en de poort hieronder in (op de pc van de server zelf: 127.0.0.1); via internet de Server Code (daarvoor is een Steam login token nodig).'
    # Lines the server prints that the monitor turns into log entries. Not every WARNING/ERROR:
    # Unturned prints hundreds of harmless ones (shaders, memory statistics) on a server without a GPU.
    OutputAlerts = @(
        @{ Id = 'exception'; Level = 'WARNING'; Pattern = '(?i)\b\w*Exception\b'; Message = 'De server meldt een fout in het spel (exception)' }
        @{ Id = 'memory'; Level = 'ERROR'; Pattern = '(?i)out of memory'; Message = 'De server heeft geen geheugen meer' }
    )

    # Step-by-step guide for friends outside the home network: docs/<file>, also a help page.
    InternetGuide = 'unturned-internet.md'
    Image        = 'ich777/steamcmd:unturned'
    DataPath     = '/serverdata/serverfiles'
    Interactive  = $false

    # Unturned uses one UDP port for players and the Steam query (A2S): verified with a query,
    # and in Internet mode the server only listens on this port (27016 stays unused).
    Ports        = @(
        # Two consecutive ports (official docs, "Port forwarding"): the first for server list
        # queries, the second for in-game traffic. Without the second, joining by IP starts and
        # then ends with "Lost connection to the server".
        @{ Name = 'game'; ContainerPort = 27015; Protocol = 'udp'; DefaultHostPort = 27015 }
        @{ Name = 'traffic'; ContainerPort = 27016; Protocol = 'udp'; FollowsPort = 'game'; Offset = 1 }
    )

    Environment  = @{
        GAME_ID     = '1110390'
        GAME_NAME   = 'unturned'
        # +InternetServer/Default is added by the wrapper below, at the END of the command line:
        # Unturned reads everything after '+InternetServer/' as the server id, and the image puts
        # '-port:... -sv' after GAME_PARAMS.
        GAME_PARAMS = '-pei -normal -nosync -pve'
        GAME_PORT   = '27015'
        VALIDATE    = ''
        ROCKET_MOD  = ''
    }

    MemoryEnv    = $null

    # Join password: line "Password <x>" in the server's Commands.dat.
    PasswordEnv  = $null
    PasswordFile = @{ Path = 'Servers/Default/Server/Commands.dat'; Key = 'Password' }

    # Steam Game Server Login Token (GSLT): line "GSLT <token>" in Commands.dat. Without it the
    # server says it "cannot be joined over the Internet" (verified in its log). Guide:
    # docs/unturned-gslt.md
    LoginTokenFile = @{ Path = 'Servers/Default/Server/Commands.dat'; Key = 'GSLT'; Guide = 'https://docs.smartlydressedgames.com/en/stable/servers/game-server-login-tokens.html' }

    # Players can join with this code (Connect Directly) without knowing the IP. Without a GSLT
    # the code changes on every start. Verified log line: "Server Code: 90297633548510233".
    ServerCodePattern = 'Server Code: (\d+)'
    # Verified: with a wrong token the server stops at "Waiting for Steam servers" and never
    # loads the map (not even for LAN players), logging this line.
    LoginTokenErrorPattern = '(GSLT\) is invalid)'

    # Healthcheck with the Steam server query (A2S_INFO) on the game port: the monitor asks it
    # every round, so a server that hangs (container runs, game does not answer) is noticed.
    # Verified: the query answers on the first port, also with a password set.
    Query        = @{ Protocol = 'A2S'; Port = 'game' }

    MinResources = @{ MemoryGB = 2; CpuCores = 1; DiskGB = 6 }
    # Default limit for a new server: the most memory it may use (it takes what it needs up to this).
    RecommendedMemoryGB = 4

    # Servers/Default/ holds the world (Level), players and config (Commands.dat).
    BackupPaths  = @('Servers')

    # Verified: last line once the map has loaded.
    ReadyPattern = 'Loading level: 100%'
    # First start downloads the game through SteamCMD (several GB).
    StartupTimeoutSeconds = 1800

    # The wrapper makes two changes to the image's start scripts (copies in /tmp):
    # 1. start-server.sh: '+InternetServer/Default' at the end of the command line, so the server
    #    runs as an Internet server (Server Code, GSLT) instead of a LAN-only server.
    # 2. start.sh: Unturned only reads console commands from a terminal (TTY), and the image runs
    #    the server in the background with stdin = /dev/null. The server now gets a terminal
    #    ('script') fed from the file /tmp/console.in.
    Entrypoint   = '/bin/bash'
    Command      = @('-c', 'sed ''s/ -sv$/ -sv +InternetServer\/Default/'' /opt/scripts/start-server.sh > /tmp/start-server.sh && chmod 755 /tmp/start-server.sh && sed ''s/^su .*start-server\.sh.* &$/touch \/tmp\/console.in; tail -n0 -F \/tmp\/console.in | script -qfec \x22su ${USER} -c \/tmp\/start-server.sh\x22 \/dev\/null \&/'' /opt/scripts/start.sh > /tmp/start.sh && exec bash /tmp/start.sh')

    # The game is downloaded and updated by SteamCMD inside the container at every start. That
    # update can fail without stopping the server (verified: Steam refuses anonymous logins the
    # manifest of an old build, "Access Denied", state 0x6), so the build is checked after a start
    # (Test-GameServerUpdate) and Update-GameServer puts that manifest aside before starting.
    # SteamCmd runs as User inside the container; AppId is the dedicated server's app.
    Steam        = @{ AppId = '1110390'; SteamCmd = '/serverdata/steamcmd/steamcmd.sh'; User = 'steam' }

    # SIGTERM kills the server without saving, so stopping types 'shutdown' first.
    StopCommand  = 'shutdown'

    # A command is appended to /tmp/console.in (docker exec, works from any host, no TTY needed).
    # The server answers in its log, which is read for WaitMilliseconds after sending.
    Console      = @{ Method = 'Exec'; Command = @('sh', '-c', 'set -f; echo $0 >> /tmp/console.in'); WaitMilliseconds = 1500 }
    # Printed when a save is done (verified); a backup waits for it before copying the files.
    SaveConfirmPattern = '(Successfully saved the game)'
    # Left out of the live output: thousands of lines about shaders while the map loads.
    OutputSkipPattern = 'Shader|subshaders'
    Commands     = @{
        Save = 'save'
        Say  = 'say {0}'
        Kick = 'kick {0}'
        Give = 'give {0}/{1}/{2}'
    }

    # Cheats (a "Cheats" line in Commands.dat) are needed for give, vehicle and experience.
    # The server only reads it at start ("Failed to enable cheats while running").
    CheatsFile   = @{ Path = 'Servers/Default/Server/Commands.dat'; Key = 'Cheats' }

    # Name lists for the action buttons, read from the game files: every folder under Path with
    # an English.dat ("Name ...") and a <folder>.dat ("ID ...") is one entry.
    Catalogs     = @{
        item    = @{ Path = 'Bundles/Items' }
        vehicle = @{ Path = 'Bundles/Vehicles' }
    }

    # Buttons in the web interface (Invoke-GameServerAction). {field} in Template is replaced by the
    # checked value. Syntax from the server's own "help" output, e.g. Give [Player]/[ItemID | Name]/[Amount].
    # Field types: player, text, number (Min/Max), choice (Options), catalog (Catalog).
    Actions      = @(
        @{ Id = 'give'; Group = 'Spelers'; Label = 'Item geven'; NeedsCheats = $true
           Description = 'Geef een speler een item, bijvoorbeeld wapens, eten of bouwmateriaal.'
           Template = 'give {player}/{item}/{amount}'
           Fields = @(
               @{ Name = 'player'; Label = 'Speler'; Type = 'player' }
               @{ Name = 'item'; Label = 'Item (naam of ID)'; Type = 'catalog'; Catalog = 'item' }
               @{ Name = 'amount'; Label = 'Aantal'; Type = 'number'; Min = 1; Max = 100; Default = 1 }
           ) }
        @{ Id = 'vehicle'; Group = 'Spelers'; Label = 'Voertuig geven'; NeedsCheats = $true
           Description = 'Zet een voertuig bij een speler neer.'
           Template = 'vehicle {player}/{vehicle}'
           Fields = @(
               @{ Name = 'player'; Label = 'Speler'; Type = 'player' }
               @{ Name = 'vehicle'; Label = 'Voertuig (naam of ID)'; Type = 'catalog'; Catalog = 'vehicle' }
           ) }
        @{ Id = 'experience'; Group = 'Spelers'; Label = 'Ervaring geven'; NeedsCheats = $true
           Description = 'Geef een speler ervaringspunten om vaardigheden mee te kopen.'
           Template = 'experience {player}/{amount}'
           Fields = @(
               @{ Name = 'player'; Label = 'Speler'; Type = 'player' }
               @{ Name = 'amount'; Label = 'Punten'; Type = 'number'; Min = 1; Max = 100000; Default = 100 }
           ) }
        @{ Id = 'teleport'; Group = 'Spelers'; Label = 'Speler teleporteren'
           Description = 'Verplaats een speler naar een andere speler of naar een plaats op de kaart.'
           Template = 'teleport {player}/{target}'
           Fields = @(
               @{ Name = 'player'; Label = 'Speler'; Type = 'player' }
               @{ Name = 'target'; Label = 'Naar (speler of plaats)'; Type = 'text'; Max = 64 }
           ) }
        @{ Id = 'day'; Group = 'Wereld'; Label = 'Dag'; Description = 'Maak het meteen dag.'; Template = 'day' }
        @{ Id = 'night'; Group = 'Wereld'; Label = 'Nacht'; Description = 'Maak het meteen nacht.'; Template = 'night' }
        @{ Id = 'airdrop'; Group = 'Wereld'; Label = 'Airdrop'; Description = 'Laat een vliegtuig een kist met spullen droppen.'; Template = 'airdrop' }
        @{ Id = 'weather'; Group = 'Wereld'; Label = 'Weer'
           Description = 'Start of stop regen of sneeuw.'
           Template = 'weather {weather}'
           Fields = @(
               @{ Name = 'weather'; Label = 'Weer'; Type = 'choice'; Options = @(
                   @{ Value = 'none'; Label = 'Helder' }, @{ Value = 'storm'; Label = 'Storm' }, @{ Value = 'blizzard'; Label = 'Sneeuwstorm' }) }
           ) }
        @{ Id = 'players'; Group = 'Berichten'; Label = 'Wie is online?'; Description = 'Toon de spelers die nu verbonden zijn.'; Template = 'players' }
        @{ Id = 'say'; Group = 'Berichten'; Label = 'Bericht aan iedereen'
           Description = 'Zet een bericht in de chat van alle spelers.'
           Template = 'say {text}'
           Fields = @( @{ Name = 'text'; Label = 'Bericht'; Type = 'text'; Max = 200 } ) }
        @{ Id = 'kick'; Group = 'Beheer'; Label = 'Speler eruit zetten'
           Description = 'Verbreekt de verbinding; de speler kan daarna opnieuw verbinden.'
           Template = 'kick {player}/{reason}'
           Fields = @(
               @{ Name = 'player'; Label = 'Speler'; Type = 'player' }
               @{ Name = 'reason'; Label = 'Reden'; Type = 'text'; Max = 100; Default = 'Gekickt door de beheerder' }
           ) }
        @{ Id = 'ban'; Group = 'Beheer'; Label = 'Speler verbannen'; Confirm = 'Deze speler verbannen?'
           Description = 'De speler kan een tijd lang niet meer verbinden.'
           Template = 'ban {player}/{reason}/{duration}'
           Fields = @(
               @{ Name = 'player'; Label = 'Speler'; Type = 'player' }
               @{ Name = 'reason'; Label = 'Reden'; Type = 'text'; Max = 100; Default = 'Verbannen door de beheerder' }
               @{ Name = 'duration'; Label = 'Hoe lang'; Type = 'choice'; Options = @(
                   @{ Value = '3600'; Label = '1 uur' }, @{ Value = '86400'; Label = '1 dag' }, @{ Value = '604800'; Label = '1 week' }, @{ Value = '31536000'; Label = '1 jaar' }) }
           ) }
        @{ Id = 'admin'; Group = 'Beheer'; Label = 'Beheerder maken'
           Description = 'De speler mag dan beheerderscommando''s in de chat gebruiken.'
           Template = 'admin {player}'
           Fields = @( @{ Name = 'player'; Label = 'Speler'; Type = 'player' } ) }
        @{ Id = 'unadmin'; Group = 'Beheer'; Label = 'Beheerder afnemen'
           Description = 'Neemt de beheerdersrechten weer af.'
           Template = 'unadmin {player}'
           Fields = @( @{ Name = 'player'; Label = 'Speler'; Type = 'player' } ) }
    )
}
