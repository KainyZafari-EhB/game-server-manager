# Game profile: all game-specific knowledge lives here, as data.
# Image docs: https://docker-minecraft-server.readthedocs.io/
@{
    Id           = 'minecraft-java'
    DisplayName  = 'Minecraft (Java Edition)'
    # Shown in the web interface when choosing a game.
    Description  = 'Bouwen en overleven in een blokkenwereld. Spelers hebben Minecraft: Java Edition nodig (niet de Bedrock- of console-versie).'
    JoinHint     = 'Spelers kiezen Multiplayer, dan Direct Connect, en vullen het adres in.'
    Image        = 'itzg/minecraft-server:latest'
    DataPath     = '/data'
    Interactive  = $false

    Ports        = @(
        @{ Name = 'game'; ContainerPort = 25565; Protocol = 'tcp'; DefaultHostPort = 25565 }
    )

    Environment  = @{
        EULA = 'TRUE'
        TYPE = 'VANILLA'
    }

    # Heap size passed to the JVM, filled with the server's memory in GB.
    MemoryEnv    = @{ Name = 'MEMORY'; Format = '{0}G' }

    # Minecraft has no join password (use a whitelist instead).
    PasswordEnv  = $null

    MinResources = @{ MemoryGB = 2; CpuCores = 1; DiskGB = 5 }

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
}
