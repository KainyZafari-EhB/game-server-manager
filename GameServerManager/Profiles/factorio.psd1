# Game profile for Factorio (headless server). Everything here was checked on a real container.
# Image docs: https://github.com/factoriotools/factorio-docker
@{
    Id           = 'factorio'
    DisplayName  = 'Factorio'
    # Shown in the web interface when choosing a game.
    Description  = 'Fabrieken bouwen en automatiseren op een vreemde planeet, samen of alleen. Spelers hebben Factorio nodig (Steam of factorio.com).'
    JoinHint     = 'Spelers kiezen Multiplayer, dan Connect to address, en vullen het adres met de poort in (bijvoorbeeld 192.168.1.50:34197).'
    Image        = 'factoriotools/factorio:stable'
    DataPath     = '/factorio'
    Interactive  = $false

    # One UDP port for players. RCON (27015) is not published: commands go through docker exec.
    Ports        = @(
        @{ Name = 'game'; ContainerPort = 34197; Protocol = 'udp'; DefaultHostPort = 34197 }
    )

    # The image makes a new map on the first start and loads the newest save after that.
    Environment  = @{}
    MemoryEnv    = $null
    # The join password lives in config/server-settings.json (JSON, not a "key value" line).
    PasswordEnv  = $null

    MinResources = @{ MemoryGB = 1; CpuCores = 1; DiskGB = 2 }
    # Default limit for a new server: the most memory it may use (it takes what it needs up to this).
    RecommendedMemoryGB = 2

    # The map (saves), the settings including the RCON password (config) and the mods.
    BackupPaths  = @('saves', 'config', 'mods')

    # Example: Info ServerMultiplayerManager.cpp:809: updateTick(0) changing state from(CreatingGame) to(InGame)
    ReadyPattern = 'changing state from\(CreatingGame\) to\(InGame\)'
    StartupTimeoutSeconds = 180

    # The image has an RCON client: docker exec <container> rcon <command>. Text without a '/'
    # goes to the chat as <server>. On a normal stop (SIGTERM) Factorio saves the map itself.
    Console      = @{ Method = 'Exec'; Command = @('rcon') }
    Commands     = @{
        Save = '/server-save'
    }

    # Buttons in the web interface (Invoke-GameServerAction). Syntax from the server's own /help.
    # No /c (Lua) commands: those turn achievements off for the map for good.
    Actions      = @(
        @{ Id = 'players'; Group = 'Berichten'; Label = 'Wie is online?'; Description = 'Toon de spelers die nu verbonden zijn.'; Template = '/players online' }
        @{ Id = 'say'; Group = 'Berichten'; Label = 'Bericht aan iedereen'
           Description = 'Zet een bericht in de chat van alle spelers.'
           Template = '{text}'
           Fields = @( @{ Name = 'text'; Label = 'Bericht'; Type = 'text'; Max = 200 } ) }
        @{ Id = 'save'; Group = 'Wereld'; Label = 'Nu opslaan'; Description = 'Slaat de kaart meteen op.'; Template = '/server-save' }
        @{ Id = 'kick'; Group = 'Beheer'; Label = 'Speler eruit zetten'
           Description = 'Verbreekt de verbinding; de speler kan daarna opnieuw verbinden.'
           Template = '/kick {player} {reason}'
           Fields = @(
               @{ Name = 'player'; Label = 'Speler'; Type = 'player' }
               @{ Name = 'reason'; Label = 'Reden'; Type = 'text'; Max = 100; Default = 'Gekickt door de beheerder' }
           ) }
        @{ Id = 'ban'; Group = 'Beheer'; Label = 'Speler verbannen'; Confirm = 'Deze speler verbannen?'
           Description = 'De speler kan niet meer verbinden, tot je hem weer toelaat.'
           Template = '/ban {player} {reason}'
           Fields = @(
               @{ Name = 'player'; Label = 'Speler'; Type = 'player' }
               @{ Name = 'reason'; Label = 'Reden'; Type = 'text'; Max = 100; Default = 'Verbannen door de beheerder' }
           ) }
        @{ Id = 'unban'; Group = 'Beheer'; Label = 'Verbanning opheffen'
           Description = 'De speler mag weer verbinden.'
           Template = '/unban {player}'
           Fields = @( @{ Name = 'player'; Label = 'Speler'; Type = 'player' } ) }
        @{ Id = 'promote'; Group = 'Beheer'; Label = 'Beheerder maken'
           Description = 'De speler mag dan beheerderscommando''s in de chat gebruiken.'
           Template = '/promote {player}'
           Fields = @( @{ Name = 'player'; Label = 'Speler'; Type = 'player' } ) }
        @{ Id = 'demote'; Group = 'Beheer'; Label = 'Beheerder afnemen'
           Description = 'Neemt de beheerdersrechten weer af.'
           Template = '/demote {player}'
           Fields = @( @{ Name = 'player'; Label = 'Speler'; Type = 'player' } ) }
    )
}
